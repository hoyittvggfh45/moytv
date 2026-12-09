import 'dart:io';

/// 流式拷贝取消（导入加固批）：拷贝被 [copyFileStreaming] 的
/// isCancelled 喊停时抛这个，调用方按「已取消」收尾（区别于
/// 真失败，不落失败记录）。
class StreamCopyCancelled implements Exception {
  const StreamCopyCancelled();

  @override
  String toString() => 'StreamCopyCancelled';
}

/// 分块流式拷贝：整文件不进内存，进度按已拷字节增量回调，
/// 每块之间查一次取消；失败/取消都删半截目标文件，目标不留
/// 半成品。回实际拷贝的字节数。
///
/// 导入链里大文件（GB 级 .db）落槽专用：dart:io 的
/// [File.copy] 没有进度也没有取消，长拷贝在界面上就是无声
/// 卡死，低内存机型上更分不清是慢还是死。
Future<int> copyFileStreaming(
  File source,
  File dest, {
  void Function(int copiedBytes)? onProgressBytes,
  bool Function()? isCancelled,
}) async {
  await dest.parent.create(recursive: true);
  final sink = dest.openWrite();
  var copied = 0;
  try {
    await for (final chunk in source.openRead()) {
      if (isCancelled?.call() ?? false) {
        throw const StreamCopyCancelled();
      }
      // 块大小由平台流决定（64KB 量级），驻留内存有界；进度
      // 按实际增量逐块回调。
      sink.add(chunk);
      copied += chunk.length;
      onProgressBytes?.call(copied);
    }
    await sink.flush();
  } catch (_) {
    try {
      await sink.close();
    } catch (_) {}
    try {
      if (dest.existsSync()) await dest.delete();
    } catch (_) {}
    rethrow;
  }
  await sink.close();
  return copied;
}
