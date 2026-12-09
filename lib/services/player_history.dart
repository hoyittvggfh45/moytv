// 演员库移植垫片：PlayerHistory 照鸿蒙视界版（写链串行化 +
// 卡死逃逸），存储走本树 LibraryStore 垫片。

import 'dart:async';

import '../models/media_item.dart';
import 'library_store.dart';

class PlayerHistory {
  static final _writes = Expando<Future<void>>('playback history writes');
  static const _stuckWriteEscape = Duration(seconds: 1);

  final ReaderStore store;
  PlayerHistory(this.store);

  Future<void> _chainHead() {
    final previous = _writes[store];
    if (previous == null) return Future<void>.value();
    return Future.any([
      previous,
      Zone.root.run(() => Future<void>.delayed(_stuckWriteEscape)),
    ]);
  }

  Future<Map<String, dynamic>?> load(String bookId) async {
    await _chainHead();
    return store.historyEntry(bookId);
  }

  Future<void> save(Map<String, dynamic> entry, {double watchedSeconds = 0}) {
    final snapshot = Map<String, dynamic>.from(entry);
    final write = _chainHead()
        .then((_) async {
          if (watchedSeconds > 0) {
            try {
              await store.accumulateReadTime(
                snapshot['id'] as String,
                snapshot['kind'] == 'manju' ? 'manju' : 'video',
                watchedSeconds,
              );
            } catch (_) {}
          }
          await store.addHistory(snapshot);
        })
        .catchError((Object _) {});
    _writes[store] = write;
    return write;
  }
}

/// Prefer the stable episode identity; older entries only stored an index.
int? resumeEpisodeIndex(Map<String, dynamic>? saved, List<Chapter> episodes) {
  final id = saved?['episodeId'] ?? saved?['chapterId'];
  if (id is String && id.isNotEmpty) {
    final index = episodes.indexWhere((episode) => episode.itemId == id);
    return index < 0 ? null : index;
  }
  final index = saved?['episode'];
  if (index is! num ||
      !index.isFinite ||
      index != index.truncateToDouble() ||
      index < 0 ||
      index >= episodes.length) {
    return null;
  }
  return index.toInt();
}
