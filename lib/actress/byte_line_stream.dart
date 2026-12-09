import 'dart:async';
import 'dart:convert';

/// 把字节流按换行字节（0x0A）切成行、逐行完整解码成文本行。
///
/// 为什么不用流式 Utf8Decoder＋LineSplitter（2026-11-28 导入解码
/// 边界 bug 修复）：流式解码器靠内部状态跨块续接多字节字符，整
/// 条链的正确性押在「解码状态在任意分块边界都不丢失」上。真机
/// 实报（魔蚁女优库导入、修仙合并库导入）：解压后的字节流在
/// 30720 字节的段边界上解码状态一旦丢失，下一段以多字节字符的
/// 续字节开头，立刻抛 FormatException: Unexpected extension
/// byte（魔蚁实报偏移 61440＝30720×2，恰是母本解压流里第一个
/// 落在汉字中间的 30720 边界；文件本身经多方复验完好）。
///
/// 本实现把切分放在字节层：UTF-8 里 0x0A 绝不出现在多字节字符
/// 内部（续字节都是 0x80–0xBF、首字节 ≥0xC2），所以按 0x0A 切
/// 出的每一行字节必然是完整字符序列，逐行一次性解码不依赖任
/// 何跨块状态——上游流怎么分块、分段、暂停恢复，都切不坏字。
/// 行尾的 \r（\r\n 行尾）与 LineSplitter 口径一致，不进行文；
/// 与 LineSplitter 的唯一差别是不把孤 \r 当行分隔符（sqlite
/// .dump 恒为 \n 行尾，库文件不受影响）。
///
/// 行内容损坏（真坏字节）时逐行解码照样抛 FormatException，
/// 由调用方按文件损坏口径处理，与旧链的失败面一致。流结束时
/// 残留的最后一行（无换行结尾）照常吐出；以 \n 结尾则不吐空行。
Stream<String> byteLines(Stream<List<int>> source) async* {
  final pending = <int>[];
  await for (final chunk in source) {
    var start = 0;
    while (start < chunk.length) {
      final nl = chunk.indexOf(0x0A, start);
      if (nl < 0) break;
      if (pending.isEmpty) {
        yield _decodeLineBytes(chunk, start, nl);
      } else {
        pending.addAll(chunk.sublist(start, nl));
        yield _decodeLineBytes(pending, 0, pending.length);
        pending.clear();
      }
      start = nl + 1;
    }
    if (start < chunk.length) pending.addAll(chunk.sublist(start));
  }
  if (pending.isNotEmpty) {
    yield _decodeLineBytes(pending, 0, pending.length);
  }
}

String _decodeLineBytes(List<int> bytes, int start, int end) {
  if (end > start && bytes[end - 1] == 0x0D) end--;
  if (start == 0 && end == bytes.length) return utf8.decode(bytes);
  return utf8.decode(bytes.sublist(start, end));
}
