import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'actress_adapter_models.dart';
import 'actress_models.dart';

/// 作品预约线路（2026-11-30 用户令：详情页预约切线，参照
/// Yumilo「点候选＝预约、当前线播不了自动切过去」）：用户
/// 给一部作品预先指定一条备选线路，播放中当前线路判死时
/// 它第一顺位切入，没有预约才走现行速度序/到达序。
///
/// 存储口径（与线路缓存 [ActressLineCache] 同一套纪律）：
/// - 独立小存储（SharedPreferences 一个键的 JSON），不写
///   进导入的合并库本体，也不混进断点层（resumePoints）；
/// - 按番号归一键（[canonicalAvCodeKey]）存，一部作品只记
///   一条预约（来源 id + 展示名 + 保存时间）；
/// - 用户级偏好：换集不丢、播完不自动清，只有用户自己更
///   换/取消才变；容量封顶按保存时间淘汰最旧的；
/// - 全部操作吞错：读不到/写不进只当没预约，绝不挡详情
///   页与播放。
class ReservedActressLine {
  const ReservedActressLine({
    required this.sourceId,
    required this.sourceLabel,
    required this.savedAtMs,
  });

  /// 预约线路的来源 id（与详情页线路块的来源口径一致：
  /// 详情 drama.source / 追加线路的 codeLineSource / 点卡
  /// 链已验活线路的 drama.source 同一命名空间）。
  final String sourceId;

  /// 来源展示名（存时按当时的站点表解析，读时直接展示）。
  final String sourceLabel;

  /// 保存时间（毫秒）：容量淘汰按它排。
  final int savedAtMs;

  Map<String, dynamic> toJson() => {
    'sourceId': sourceId,
    'sourceLabel': sourceLabel,
    'savedAtMs': savedAtMs,
  };

  factory ReservedActressLine.fromJson(Map<String, dynamic> json) =>
      ReservedActressLine(
        sourceId: json['sourceId'] as String? ?? '',
        sourceLabel: json['sourceLabel'] as String? ?? '',
        savedAtMs: json['savedAtMs'] as int? ?? 0,
      );
}

typedef LineReservationRead = Future<String?> Function();
typedef LineReservationWrite = Future<void> Function(String value);

/// 预约线路存储本体：后端可注入（测试用内存后端），生产
/// 走 SharedPreferences。所有公开方法串行执行、全部吞错。
class ActressLineReservation {
  ActressLineReservation({
    LineReservationRead? read,
    LineReservationWrite? write,
    this.clock,
  }) : _read = read ?? _prefsRead,
       _write = write ?? _prefsWrite;

  static const storageKey = 'actress_line_reservation_v1';

  /// 容量封顶：最多记这么多部作品的预约（按保存时间淘汰
  /// 最旧的），不许无限长。
  static const maxWorks = 200;

  final LineReservationRead _read;
  final LineReservationWrite _write;

  /// 时间源（测试可注入假时钟）；为空用系统时间。
  final DateTime Function()? clock;

  Future<void> _tail = Future.value();

  static Future<String?> _prefsRead() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(storageKey);
  }

  static Future<void> _prefsWrite(String value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(storageKey, value);
  }

  int get _nowMs => (clock?.call() ?? DateTime.now()).millisecondsSinceEpoch;

  Future<T> _serialized<T>(Future<T> Function() action) {
    final run = _tail.then((_) => action());
    _tail = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  Map<String, ReservedActressLine> _decode(String? raw) {
    if (raw == null || raw.isEmpty) return {};
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return {};
      final works = <String, ReservedActressLine>{};
      final rawWorks = json['works'];
      if (rawWorks is Map) {
        for (final entry in rawWorks.entries) {
          final value = entry.value;
          if (value is! Map) continue;
          final line = ReservedActressLine.fromJson(
            Map<String, dynamic>.from(value),
          );
          if (line.sourceId.isEmpty) continue;
          works[entry.key.toString()] = line;
        }
      }
      return works;
    } catch (_) {
      return {};
    }
  }

  String _encode(Map<String, ReservedActressLine> works) {
    return jsonEncode({
      'works': {
        for (final entry in works.entries) entry.key: entry.value.toJson(),
      },
    });
  }

  /// 读一部作品的预约：没有/读坏回 null。
  Future<ReservedActressLine?> reservationFor(String code) async {
    final key = canonicalAvCodeKey(code);
    if (key.isEmpty) return null;
    return _serialized(() async {
      try {
        return _decode(await _read())[key];
      } catch (_) {
        return null;
      }
    });
  }

  /// 记/改一部作品的预约（同作品覆盖旧的那条）。
  Future<void> reserve(
    String code, {
    required String sourceId,
    required String sourceLabel,
  }) async {
    final key = canonicalAvCodeKey(code);
    if (key.isEmpty || sourceId.isEmpty) return;
    await _serialized(() async {
      try {
        final works = _decode(await _read());
        works[key] = ReservedActressLine(
          sourceId: sourceId,
          sourceLabel: sourceLabel.isNotEmpty ? sourceLabel : sourceId,
          savedAtMs: _nowMs,
        );
        if (works.length > maxWorks) {
          final byAge = works.entries.toList()
            ..sort((a, b) => a.value.savedAtMs.compareTo(b.value.savedAtMs));
          for (final stale in byAge.take(works.length - maxWorks)) {
            works.remove(stale.key);
          }
        }
        await _write(_encode(works));
      } catch (_) {
        // 写不进不挡详情页：本次设置当没存上，界面按存储
        // 回读结果呈现，不假装成功。
      }
    });
  }

  /// 取消一部作品的预约（没记过就是空操作）。
  Future<void> clear(String code) async {
    final key = canonicalAvCodeKey(code);
    if (key.isEmpty) return;
    await _serialized(() async {
      try {
        final works = _decode(await _read());
        if (works.remove(key) == null) return;
        await _write(_encode(works));
      } catch (_) {
        // 删不掉不挡页面。
      }
    });
  }
}

/// 已验活线路里挑预约线路（女优页点卡链换线共用口径）：
/// 来源对上、播放地址没试过的第一条下标；预约没设、来源
/// 对不上、或对上的都试过了，返回 -1，调用方走原顺序。
/// [urlOf] 取一条线路的播放地址（与调用方的已试判定同
/// 一口径）。
int reservedVerifiedLineIndex(
  List<DramaDetail> lines, {
  required String reservedSource,
  required Set<String> triedUrls,
  required String Function(DramaDetail line) urlOf,
}) {
  if (reservedSource.isEmpty) return -1;
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].drama.source != reservedSource) continue;
    final url = urlOf(lines[i]);
    if (url.isEmpty || triedUrls.contains(url)) continue;
    return i;
  }
  return -1;
}
