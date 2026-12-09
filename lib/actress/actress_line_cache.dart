import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'actress_adapter_models.dart';
import 'actress_models.dart';

/// 跨站搜线线路缓存（2026-11-29 用户定版）：详情页跨站搜线
/// 找到的线路，**播放成功后自动保存**，下次打开同一作品直
/// 接用保存的线路、不再重新搜。
///
/// 存储口径：
/// - 独立小存储（SharedPreferences 一个键的 JSON），**不写
///   进导入的合并库本体**——用户重导库不会把缓存冲掉，删库
///   也不连带删缓存；
/// - 按番号归一键（[normalizeAvCode]）存，一部作品多源各存
///   一份（按来源 id 一源一份、后成功覆盖先成功）；
/// - 读取按速度序：带实测耗时的按耗时升序（上次最快的那
///   家排第一），没测过的垫底、再按上次成功时间倒序；
/// - 容量封顶（作品数 / 每作品线路数 / 每线路集数都有上限，
///   作品按最近使用淘汰），不许无限长；
/// - 全部操作吞错：缓存读不到/写不进只当没有缓存，绝不挡
///   详情页与播放。
///
/// 集的存法是把 Episode 的原始字段（经 JSON 可编码清洗后）
/// 整份存下，重建时与原候选详情逐字同形——direct 直链、
/// 请求头、解析标记都原样带回，播放语义与搜到时一字不差。

/// 缓存里的一集：标题 + 播放地址 + 原始字段（重建 Episode 用）。
class CachedLineEpisode {
  const CachedLineEpisode({
    required this.title,
    required this.url,
    required this.raw,
  });

  final String title;

  /// 播放地址（Episode.id）。
  final String url;

  /// 清洗后的 Episode 原始字段（只含 JSON 可编码值）。
  final Map<String, dynamic> raw;

  Map<String, dynamic> toJson() => {
    'title': title,
    'url': url,
    'raw': raw,
  };

  factory CachedLineEpisode.fromJson(Map<String, dynamic> json) =>
      CachedLineEpisode(
        title: json['title'] as String? ?? '',
        url: json['url'] as String? ?? '',
        raw: json['raw'] is Map
            ? Map<String, dynamic>.from(json['raw'] as Map)
            : const {},
      );
}

/// 缓存里的一条线路：一个来源在一部作品上的一整份候选详情。
///
/// 【两形合并，2026-11-30 整搬批切片 3】凡人基点形（单地址
/// [url]＋[headers]，详情页搜线池落盘）与火蚁形（整份候选
/// 详情 [dramaId]＋[episodes]）并存于同一个类、同一个缓存
/// 文件：两形的字段都落盘、都可读回；一条线路至少要有一形
/// 有内容（url 非空或 episodes 非空）才算有效。凡人存量缓存
/// （只有 url/headers 的老条目）照常读回，不迁移不丢弃。
class CachedActressLine {
  const CachedActressLine({
    required this.sourceId,
    required this.sourceLabel,
    this.url = '',
    this.headers = const {},
    this.dramaId = '',
    this.episodes = const [],
    required this.savedAtMs,
    required this.lastSuccessAtMs,
    this.probeMs = 0,
  });

  /// 来源 id（候选详情 drama.source：站点 id 或在线源 id）。
  final String sourceId;

  /// 来源展示名（存时按当时的站点表解析，读时直接展示）。
  final String sourceLabel;

  /// 播放地址（凡人形：ActressPlayTarget.url，单地址直存）。
  final String url;

  /// 播放请求头（凡人形：ActressPlayTarget.headers）。
  final Map<String, String> headers;

  /// 候选详情的剧目 id（重建详情时原样带回，观看记录键不漂）。
  final String dramaId;

  final List<CachedLineEpisode> episodes;

  /// 首次保存时间（毫秒）。
  final int savedAtMs;

  /// 最近一次播放成功时间（毫秒）：读取排序与优先级的依据。
  final int lastSuccessAtMs;

  /// 最近一次实测响应耗时（毫秒，探活+预检口径，见
  /// ActressPlayCandidate.probeMs）：读取按它排速度序——
  /// 下次打开同作品先试上次最快的那家（2026-11-29 用户
  /// 令：测速结果进缓存）。0 = 没测过（老缓存/未测速来源），
  /// 排序垫底、同为没测过的再按最近成功时间排。
  final int probeMs;

  Map<String, dynamic> toJson() => {
    'sourceId': sourceId,
    'sourceLabel': sourceLabel,
    'url': url,
    'headers': headers,
    'dramaId': dramaId,
    'savedAtMs': savedAtMs,
    'lastSuccessAtMs': lastSuccessAtMs,
    'probeMs': probeMs,
    'episodes': [for (final episode in episodes) episode.toJson()],
  };

  factory CachedActressLine.fromJson(Map<String, dynamic> json) =>
      CachedActressLine(
        // 旧 id 拼写归一（凡人基点 dart-123av/dart-pornhub → 现行
        // dart-av123/dart-ph）：存量缓存读回即认现行源名，不与搜线
        // 同源重复入池、覆盖/删除也对得上。
        sourceId: switch (json['sourceId'] as String? ?? '') {
          'dart-123av' || '123av' => 'dart-av123',
          'dart-pornhub' || 'pornhub' => 'dart-ph',
          final id => id,
        },
        sourceLabel: json['sourceLabel'] as String? ?? '',
        url: json['url'] as String? ?? '',
        headers: json['headers'] is Map
            ? {
                for (final entry in (json['headers'] as Map).entries)
                  entry.key.toString(): entry.value.toString(),
              }
            : const {},
        dramaId: json['dramaId'] as String? ?? '',
        savedAtMs: json['savedAtMs'] as int? ?? 0,
        lastSuccessAtMs: json['lastSuccessAtMs'] as int? ?? 0,
        probeMs: json['probeMs'] as int? ?? 0,
        episodes: [
          for (final row in json['episodes'] as List? ?? const [])
            if (row is Map)
              CachedLineEpisode.fromJson(Map<String, dynamic>.from(row)),
        ],
      );

  /// 重建成候选详情：剧目身份用存下的来源与 id，显示字段
  /// （标题/封面/简介）由详情页接入时按页面那份合并（见
  /// DetailScreen 的接入落点），这里只带作品番号标签。
  DramaDetail toDramaDetail({required String code}) {
    final drama = Drama(
      id: dramaId.isNotEmpty ? dramaId : '$sourceId:$code',
      source: sourceId,
      sourceId: dramaId.isNotEmpty ? dramaId : code,
      title: code,
      tags: [code],
    );
    return DramaDetail(drama, [
      for (var i = 0; i < episodes.length; i++)
        Episode(
          episodes[i].raw.isNotEmpty
              ? episodes[i].raw
              : {'id': episodes[i].url, 'title': episodes[i].title},
          i + 1,
        ),
    ]);
  }
}

/// Episode 原始字段的 JSON 可编码清洗：只留字符串/数字/
/// 布尔/空与由它们组成的列表、字典，其余（函数、对象等）
/// 一律丢弃——存不下的字段本来也带不回，丢了不假装。
Object? _jsonSafe(Object? value) {
  if (value == null || value is String || value is num || value is bool) {
    return value;
  }
  if (value is List) {
    return [for (final item in value) _jsonSafe(item)];
  }
  if (value is Map) {
    final out = <String, dynamic>{};
    for (final entry in value.entries) {
      final key = entry.key.toString();
      out[key] = _jsonSafe(entry.value);
    }
    return out;
  }
  return null;
}

/// 从一份候选详情组装缓存线路：只收有真地址的集，集数封顶。
/// [probeMs] 是这条线路的实测耗时（探活+预检），有就带上，
/// 供下次打开按速度序优先试最快的那家。
CachedActressLine cachedLineFromDetail({
  required DramaDetail detail,
  required String sourceId,
  required String sourceLabel,
  required int nowMs,
  int maxEpisodes = ActressLineCache.maxEpisodesPerLine,
  int? probeMs,
}) {
  final episodes = <CachedLineEpisode>[];
  for (final episode in detail.episodes) {
    if (episode.id.trim().isEmpty) continue;
    final raw = <String, dynamic>{};
    for (final entry in episode.raw.entries) {
      raw[entry.key] = _jsonSafe(entry.value);
    }
    raw['id'] = episode.id;
    if (!raw.containsKey('title')) raw['title'] = episode.title;
    episodes.add(
      CachedLineEpisode(title: episode.title, url: episode.id, raw: raw),
    );
    if (episodes.length >= maxEpisodes) break;
  }
  return CachedActressLine(
    sourceId: sourceId,
    sourceLabel: sourceLabel,
    dramaId: detail.drama.id,
    episodes: episodes,
    savedAtMs: nowMs,
    lastSuccessAtMs: nowMs,
    probeMs: probeMs ?? 0,
  );
}

typedef LineCacheRead = Future<String?> Function();
typedef LineCacheWrite = Future<void> Function(String value);

/// 线路缓存本体：后端可注入（测试用内存后端），生产走
/// SharedPreferences。所有公开方法串行执行、全部吞错。
class ActressLineCache {
  ActressLineCache({LineCacheRead? read, LineCacheWrite? write, this.clock})
    : _read = read ?? _prefsRead,
      _write = write ?? _prefsWrite;

  static const storageKey = 'actress_line_cache_v1';

  /// 容量封顶：最多存这么多部作品（按最近成功/使用淘汰）。
  static const maxWorks = 200;

  /// 一部作品最多存这么多家来源的线路。
  static const maxLinesPerWork = 4;

  /// 一条线路最多存这么多集。
  static const maxEpisodesPerLine = 30;

  final LineCacheRead _read;
  final LineCacheWrite _write;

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

  /// 整份缓存的内存形态：order 是作品键的最近使用序（新在前）。
  ({List<String> order, Map<String, List<CachedActressLine>> works})
  _decode(String? raw) {
    if (raw == null || raw.isEmpty) return (order: [], works: {});
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return (order: [], works: {});
      final works = <String, List<CachedActressLine>>{};
      final rawWorks = json['works'];
      if (rawWorks is Map) {
        for (final entry in rawWorks.entries) {
          final key = entry.key.toString();
          final rows = entry.value;
          if (rows is! List) continue;
          works[key] = [
            for (final row in rows)
              if (row is Map)
                CachedActressLine.fromJson(Map<String, dynamic>.from(row)),
          ]..removeWhere(
            (line) => line.episodes.isEmpty && line.url.trim().isEmpty,
          );
          if (works[key]!.isEmpty) works.remove(key);
        }
      }
      final order = <String>[
        for (final key in json['order'] as List? ?? const [])
          if (key is String && works.containsKey(key)) key,
        for (final key in works.keys)
          if (!(json['order'] as List? ?? const []).contains(key)) key,
      ];
      return (order: order, works: works);
    } catch (_) {
      return (order: [], works: {});
    }
  }

  String _encode(List<String> order, Map<String, List<CachedActressLine>> works) {
    return jsonEncode({
      'order': order,
      'works': {
        for (final entry in works.entries)
          entry.key: [for (final line in entry.value) line.toJson()],
      },
    });
  }

  /// 速度序比较：测过的按耗时升序（最快在前），没测过的
  /// （probeMs=0）垫底；同档再按最近成功时间倒序。
  static int _speedOrder(CachedActressLine a, CachedActressLine b) {
    final aMs = a.probeMs > 0 ? a.probeMs : 1 << 62;
    final bMs = b.probeMs > 0 ? b.probeMs : 1 << 62;
    if (aMs != bMs) return aMs.compareTo(bMs);
    return b.lastSuccessAtMs.compareTo(a.lastSuccessAtMs);
  }

  /// 读一部作品的缓存线路：按速度序（上次实测最快的排第
  /// 一，没测过的垫底、再按最近成功时间排）。没有/读坏回
  /// 空表。
  Future<List<CachedActressLine>> linesFor(String code) async {
    // 键 = canonicalAvCodeKey(番号)（2026-11-29 起：序号前缀形与
    // 正番号共用同一键；此前 normalizeAvCode 键的正番号存量条目
    // 键值不变、照常命中）。
    final key = canonicalAvCodeKey(code);
    if (key.isEmpty) return const [];
    return _serialized(() async {
      try {
        final data = _decode(await _read());
        final lines = [...(data.works[key] ?? const <CachedActressLine>[])];
        lines.sort(_speedOrder);
        return lines;
      } catch (_) {
        return const <CachedActressLine>[];
      }
    });
  }

  /// 记一次播放成功：同作品同来源覆盖旧的那份（新地址、
  /// 新集表），成功时间刷新、作品提到最近使用序最前；超
  /// 容量的作品按最近使用淘汰。
  Future<void> recordSuccess(String code, CachedActressLine line) =>
      _upsert(code, line, success: true);

  /// 记一条备选线路（2026-11-29 用户令：进详情页就后台搜
  /// 线备好）：候选已过探活+预检验活、带实测耗时，但还没
  /// 真播过——只登记地址与测速，**不冒充播放成功**（成功
  /// 时间不刷新，已有成功记录的时间与测速都不被它冲掉）。
  /// 详情页拿它当播中换线的备选与下次打开的速度序依据；
  /// 真播成功后走 [recordSuccess] 正式转正。
  Future<void> recordPrepared(String code, CachedActressLine line) =>
      _upsert(code, line, success: false);

  Future<void> _upsert(
    String code,
    CachedActressLine line, {
    required bool success,
  }) async {
    final key = canonicalAvCodeKey(code);
    if (key.isEmpty || (line.episodes.isEmpty && line.url.trim().isEmpty)) {
      return;
    }
    await _serialized(() async {
      try {
        final data = _decode(await _read());
        final works = data.works;
        final lines = [...(works[key] ?? const <CachedActressLine>[])];
        final existing = lines.indexWhere(
          (row) => row.sourceId == line.sourceId,
        );
        final old = existing >= 0 ? lines[existing] : null;
        final merged = CachedActressLine(
          sourceId: line.sourceId,
          sourceLabel: line.sourceLabel,
          // 两形都带回：新线没给的那形保留旧值，不互相冲掉。
          url: line.url.isNotEmpty ? line.url : (old?.url ?? ''),
          headers: line.headers.isNotEmpty
              ? line.headers
              : (old?.headers ?? const {}),
          dramaId: line.dramaId,
          episodes: line.episodes,
          savedAtMs:
              old?.savedAtMs ??
              (line.savedAtMs == 0 ? _nowMs : line.savedAtMs),
          // 备选登记不刷新成功时间：没播过就是没播过，已有
          // 的成功时间更不许被一条备选冲掉。
          lastSuccessAtMs: success ? _nowMs : (old?.lastSuccessAtMs ?? 0),
          // 测速以新测为准；这次没测（0）就保留上次测的值。
          probeMs: line.probeMs > 0 ? line.probeMs : (old?.probeMs ?? 0),
        );
        if (existing >= 0) {
          lines[existing] = merged;
        } else {
          lines.add(merged);
        }
        // 封顶淘汰序：先按最近成功（备选的成功时间是 0、
        // 天然先被淘汰），同档按速度序——与改版前的纯成功
        // 时间序兼容（全没测速时结果一致）。
        lines.sort((a, b) {
          final bySuccess = b.lastSuccessAtMs.compareTo(a.lastSuccessAtMs);
          return bySuccess != 0 ? bySuccess : _speedOrder(a, b);
        });
        works[key] = lines.take(maxLinesPerWork).toList();
        final order = success
            ? [key, ...data.order.where((row) => row != key)]
            : data.order.contains(key)
            ? data.order
            : [...data.order, key];
        for (final stale in order.skip(maxWorks)) {
          works.remove(stale);
        }
        await _write(_encode(order.take(maxWorks).toList(), works));
      } catch (_) {
        // 缓存写不进不挡播放。
      }
    });
  }

  /// 删掉一部作品某来源的缓存线路（点播失败确认是死线时
  /// 用）：删完该作品没有线路了就整部移出。
  Future<void> removeLine(String code, String sourceId) async {
    final key = canonicalAvCodeKey(code);
    if (key.isEmpty) return;
    await _serialized(() async {
      try {
        final data = _decode(await _read());
        final lines = data.works[key];
        if (lines == null) return;
        lines.removeWhere((row) => row.sourceId == sourceId);
        if (lines.isEmpty) {
          data.works.remove(key);
          data.order.remove(key);
        }
        await _write(_encode(data.order, data.works));
      } catch (_) {
        // 删不掉不挡回落搜线。
      }
    });
  }
}
