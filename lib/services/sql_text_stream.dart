import 'dart:convert';

import 'package:flutter/services.dart';

import 'gbk_codec.dart';
import 'import_failure_record.dart';

/// SQL 文本的字节级切行解码（2026-11-28 导入解码修复批）。
///
/// 病根：导入链旧写法是 `字节流.transform(utf8.decoder)`——把
/// 解码交给运行时的分块解码器，默认它会自己攒住被块边界切开
/// 的半个汉字。桌面 VM 上确实如此、真文件全程无错；但真机
/// （鸿蒙容器里的安卓运行时）上同一份验好的文件在导入早期抛
/// `FormatException: Unexpected extension byte (at offset
/// 24576)`——偏移是 4096 的整数倍、两条产品线同签名，说明
/// 字节在块边界被切开后没被正确续上，下一块以汉字续字节开头
/// 就炸。运行时改不了，导入链不再依赖分块解码器：
///
/// 改走字节切行——换行字节 0x0A 永远不会出现在多字节 UTF-8
/// 字符内部（多字节字符的每个字节都 ≥ 0x80），所以先按字节
/// 找换行切出完整的一行字节、再对这一行单独 utf8.decode，
/// 无论上游块怎么切都切不坏汉字。行尾的 \r 剥掉（与
/// LineSplitter 对 \r\n 的处理一致）。内存里至多攒一行，
/// 流式口径不变（.dump 的行长有界；无换行的病态文件会攒整
/// 份，与旧 LineSplitter 的行为同级）。
///
/// 第二轮（2026-11-28）：逐行解码失败时抛 [SqlDecodeFailure]，
/// 带行号、行首在文件中的字节偏移、出错字节的文件偏移与出错
/// 点前后字节的十六进制，供 import_debug.log 定点——真机再
/// 失败时不用靠猜是哪一层、哪一段、哪个字节。
Stream<String> sqlTextLines(Stream<List<int>> bytes) async* {
  final pending = <int>[];
  var lineNumber = 0;
  var lineStartOffset = 0;
  var consumed = 0;
  // 编码态（2026-11-30 用户库实报：GBK 的 .sql 在第一条中文上整单判死）：
  // 整份文件要么全是合法 UTF-8，要么就是 GBK——ASCII 区间两种编码
  // 字节完全一致，所以只影响中文/符号，不影响 SQL 关键字、番号、
  // 地址。第一次解码失败就整库切 GBK，之后不再回头试 UTF-8。
  var gbkMode = false;
  var headChecked = false;

  String decodeLine(List<int> lineBytes) {
    var line = lineBytes;
    if (line.isNotEmpty && line.last == 0x0D) {
      line = line.sublist(0, line.length - 1);
    }
    if (gbkMode) return gbkDecode(line);
    try {
      return utf8.decode(line);
    } on FormatException {
      final gbk = gbkDecode(line);
      // 解得出干净中文 = 这份文件本来就是 GBK：整库切过去，
      // 后面每一行都按 GBK 走。解出来一片替换字符说明是真坏
      // 字节，仍走原来的定点报错，不拿乱码往下导。
      if (!gbk.contains('\uFFFD')) {
        gbkMode = true;
        return gbk;
      }
      return _decodeSqlLine(lineBytes, lineNumber, lineStartOffset);
    }
  }

  await for (final chunk in bytes) {
    var start = 0;
    if (!headChecked && chunk.isNotEmpty) {
      headChecked = true;
      // UTF-16 的 BOM 必须先认出来：按 UTF-8/GBK 硬解只会得到一片
      // 乱码，最后在「缺表」这种无关的报错上打转。直接给一句能被
      // 用户照做的中文。
      if (chunk.length >= 2 &&
          ((chunk[0] == 0xFF && chunk[1] == 0xFE) ||
              (chunk[0] == 0xFE && chunk[1] == 0xFF))) {
        throw const SqlUnsupportedEncoding(
          '文件是 UTF-16 编码，导入只收 UTF-8 或 GBK；请用编辑器另存为 UTF-8 后再导',
        );
      }
      // UTF-8 BOM：剥掉，否则它会粘在首条语句开头让建表语句认不出。
      if (chunk.length >= 3 &&
          chunk[0] == 0xEF &&
          chunk[1] == 0xBB &&
          chunk[2] == 0xBF) {
        start = 3;
      }
    }
    while (start < chunk.length) {
      final nl = chunk.indexOf(0x0A, start);
      if (nl < 0) break;
      if (nl > start) pending.addAll(chunk.sublist(start, nl));
      lineNumber++;
      yield decodeLine(pending);
      pending.clear();
      consumed += nl - start + 1;
      lineStartOffset = consumed;
      start = nl + 1;
    }
    if (start < chunk.length) {
      pending.addAll(chunk.sublist(start));
      consumed += chunk.length - start;
    }
  }
  if (pending.isNotEmpty) {
    lineNumber++;
    yield decodeLine(pending);
  }
}

/// 文件编码是导入器收不了的那一种（目前只有 UTF-16）：带一句
/// 用户能照着做的中文，不带英文异常类名——清洗函数会原样保留
/// 中文整句。
class SqlUnsupportedEncoding implements Exception {
  const SqlUnsupportedEncoding(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 逐行 UTF-8 解码失败（第二轮新增）：仍是 FormatException，
/// 既有的中文化映射照常命中；额外携带定点信息。
class SqlDecodeFailure implements FormatException {
  SqlDecodeFailure({
    required this.message,
    required this.lineNumber,
    required this.lineStartOffset,
    required this.offset,
    required this.contextHex,
  });

  @override
  final String message;

  /// 第几行（从 1 数）。
  final int lineNumber;

  /// 这一行第一个字节在文件（解压后字节流）中的偏移。
  final int lineStartOffset;

  /// 出错字节在文件（解压后字节流）中的偏移。
  @override
  final int offset;

  /// 出错点前后各 32 字节的十六进制（空格分隔）。
  final String contextHex;

  @override
  dynamic get source => null;

  @override
  String toString() =>
      'SqlDecodeFailure: $message (at line $lineNumber, '
      'file offset $offset)';
}

String _decodeSqlLine(List<int> lineBytes, int lineNumber, int lineStart) {
  var bytes = lineBytes;
  if (bytes.isNotEmpty && bytes.last == 0x0D) {
    bytes = bytes.sublist(0, bytes.length - 1);
  }
  try {
    return utf8.decode(bytes);
  } on FormatException catch (e) {
    final at = (e.offset ?? 0).clamp(0, bytes.length);
    final from = (at - 32).clamp(0, bytes.length);
    final to = (at + 32).clamp(0, bytes.length);
    final hex = [
      for (var i = from; i < to; i++)
        bytes[i].toRadixString(16).padLeft(2, '0'),
    ].join(' ');
    throw SqlDecodeFailure(
      message: e.message,
      lineNumber: lineNumber,
      lineStartOffset: lineStart,
      offset: lineStart + at,
      contextHex: hex,
    );
  }
}

/// 导入失败给用户看的中文原因：解码类异常（FormatException，
/// 如 UTF-8 解码失败）统一转成中文说法，原始英文异常只由
/// 调用方另行记日志，不许再甩到用户脸上；其它异常一律过
/// [sanitizeImportFailureReason] 同一套清洗——认得出的英文
/// 异常类（文件系统/SQLite 等）换成中文说法、定版中文文案
/// 剥掉异常类名前缀后保留、整句无中文的回总括句。
///
/// 旧实现只特判 FormatException，其余异常 `toString()` 首行
/// 原样透传（还带着 `Bad state:` 这类英文前缀）：系统版本
/// 差异下导入链拿到的空值强取异常（`Null check operator
/// used on a null value`，火蚁侧同签名实报）、通道
/// PlatformException、sqflite DatabaseException 都能直达
/// 界面，2026-11-29 强取点专查批在此收口到清洗函数一处。
String importFailureZh(Object error) {
  if (error is FormatException) {
    return '文件内容有损坏或编码不对，导入已停止（现有数据库没有改动）';
  }
  // 通道异常先脱壳：PlatformException 的 toString 带着英文
  // 包装壳（`PlatformException(code, message, …)`），整串过
  // 清洗会因消息里带中文而被当成定版文案整串透传——只取
  // 消息本体再清洗（消息为空回总括句）。
  final text = sanitizeImportFailureReason(
    error is PlatformException
        ? (error.message ?? '')
        : error.toString(),
  );
  // 清洗的总括句自带「导入失败」开头，而调用方多在前面再拼
  // 阶段前缀（「导入失败（女优库导入）：」之类），原样拼会
  // 叠词；换成不带主语的说法，拼到任何前缀后都通顺。
  if (text == '导入失败，现有数据库没有改动') {
    return '出错了，现有数据库没有改动';
  }
  return text;
}
