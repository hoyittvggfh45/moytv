import 'dart:async';
import 'dart:io';

/// gzip 内容嗅探解压（2026-12-01 站点装载永败修复批）。
///
/// 病根：CI 打包（aapt 系）会把 `.gz` 资产解压摊平进 APK——条目
/// 改名去 `.gz`、字节变明文，但 AssetManifest 里的键名不变。
/// 此前各读取点按扩展名/写死套 `gzip.decoder`，真机上拿到明文
/// 字节再解压必然抛错，装载链永败（站点「看得见点不开」）。
/// 改按内容认：头两字节是 gzip 魔数（RFC 1952 的 1F 8B）才
/// 解压，否则按明文直通——仓库里的真 .gz、被打包摊平的明文、
/// 用户导的真 .gz 三种形态都不再押打包行为。
///
/// 同口径先例：live_epg 的 XMLTV 解码、actress_db_kind 的女优
/// 库识别，都是先看魔数再决定解压。

/// 字节头是否为 gzip 魔数（1F 8B）。不足两字节按否处理。
bool hasGzipMagic(List<int> bytes) =>
    bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b;

/// 字节版嗅探解压：是 gzip 才解压，否则原样返回入参。
List<int> maybeGunzipBytes(List<int> bytes) =>
    hasGzipMagic(bytes) ? gzip.decode(bytes) : bytes;

/// 流版嗅探解压：先攒够头两字节判魔数，是 gzip 才把整流套上
/// `gzip.decoder`，明文流原样直通。源流的错误照常向下游抛。
Stream<List<int>> maybeGunzipStream(Stream<List<int>> source) async* {
  final iterator = StreamIterator(source);
  final head = <List<int>>[];
  var headLength = 0;
  try {
    while (headLength < 2 && await iterator.moveNext()) {
      head.add(iterator.current);
      headLength += iterator.current.length;
    }
    Stream<List<int>> replay() async* {
      for (final chunk in head) {
        yield chunk;
      }
      while (await iterator.moveNext()) {
        yield iterator.current;
      }
    }

    // 只取头两字节判魔数：首块可能就是整份资产（几十 MB），
    // 不整块摊平拷贝。
    final firstTwo = <int>[];
    for (final chunk in head) {
      for (final byte in chunk) {
        if (firstTwo.length >= 2) break;
        firstTwo.add(byte);
      }
      if (firstTwo.length >= 2) break;
    }
    if (hasGzipMagic(firstTwo)) {
      yield* replay().transform(gzip.decoder);
    } else {
      yield* replay();
    }
  } finally {
    await iterator.cancel();
  }
}
