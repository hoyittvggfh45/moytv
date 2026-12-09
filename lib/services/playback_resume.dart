// 演员库移植垫片：续播位置统一判定照鸿蒙视界版（开头不到
// 5 秒等于没看、剩不到 5 秒等于看完，都不续播）。云端续播
// 合并是鸿蒙红果账号链，演员库不用，未搬。

import '../models/media_item.dart';
import 'player_history.dart';

class PlaybackResume {
  PlaybackResume._();

  static const int minResumeMs = 5000;
  static const int finishedRemainMs = 5000;

  static Duration? resumePositionForEpisode({
    required Map<String, dynamic>? saved,
    required List<Chapter> episodes,
    required int episodeIndex,
  }) {
    if (saved == null || episodes.isEmpty) return null;
    final index = resumeEpisodeIndex(saved, episodes);
    if (index == null || index != episodeIndex) return null;
    return resumePositionFromEntry(saved);
  }

  static ({int index, Duration? position}) shelfEntry({
    required Map<String, dynamic>? saved,
    required List<Chapter> episodes,
    required int fallbackIndex,
  }) {
    final index = resumeEpisodeIndex(saved, episodes);
    if (index == null) return (index: fallbackIndex, position: null);
    return (
      index: index,
      position: resumePositionForEpisode(
        saved: saved,
        episodes: episodes,
        episodeIndex: index,
      ),
    );
  }

  /// 单片作品的可续播位置：条目按作品键存、只有一条，集 id
  /// 是当次线路 id 会变，不做集匹配，只判位置本身。
  static Duration? resumePositionFromEntry(Map<String, dynamic>? saved) {
    if (saved == null) return null;
    final position = saved['position'];
    final duration = saved['duration'];
    final positionMs = position is num
        ? (position.toDouble() * 1000).round()
        : 0;
    final durationMs = duration is num
        ? (duration.toDouble() * 1000).round()
        : 0;
    if (positionMs < minResumeMs) return null;
    if (durationMs > 0 && positionMs >= durationMs) return null;
    if (durationMs > 0 && durationMs - positionMs <= finishedRemainMs) {
      return null;
    }
    return Duration(milliseconds: positionMs);
  }
}
