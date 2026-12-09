import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;

import 'whos_parse.dart';

/// 一键爬取的工作区存储（断点层）：全部中间数据落 JSONL 文件，
/// 形态照现行脚本 data/ 目录——记录文件本身就是断点依据
/// （页数据在＝该页已完成），另配 *_done 标记文件记「取页成功」
/// 事件（哪怕该页解出 0 条记录也算完成，与失败严格分开）。
///
/// 铁律（HANDOVER 11.1）：取页失败绝不写标记。所有 append 都在
/// 取页成功后才调，写完 flush 落盘；App 被杀/重启后重新 open
/// 即恢复全部断点，接着爬。
///
/// 标记与模式/范围的关系：标记记的是**事实**（哪页取过、哪条
/// 详情取过），与「哪个模式让它取的」无关——模式/范围只决定
/// 一次运行生成哪些任务、进度总量按哪段算、完成判定按哪段算
/// （见服务层）。所以换模式不会串账：没取过的页在任何模式下
/// 都是没取过，取过的页数据逐字相同、复用不算错记。
class WhosCrawlStore {
  WhosCrawlStore(this.workDir);

  final Directory workDir;

  // 完成事实集（open 时从文件重建）。
  final Set<int> videoPagesDone = {};
  final Set<String> detailCodesDone = {};
  final Set<int> actressIndexPagesDone = {};
  final Set<String> actressPagesDone = {}; // 'name|page'
  final Set<String> rankingDone = {}; // 'sub|period'
  final Set<String> framesDone = {}; // 'dimSlug|page'
  final Set<String> topicsDone = {}; // 'cat|page'
  final Set<String> spiderPagesDone = {}; // 'site|category|page'

  /// 已发现的总量（索引总页数、各维度/分类最大页数），落
  /// meta.json 持久化，重启不用重探第一页。
  int? actressIndexTotalPages;
  final Map<String, int> framesMaxPages = {};
  final Map<String, int> topicsMaxPages = {};

  File _file(String name) => File(path.join(workDir.path, name));

  static String actressPageKey(String name, int page) => '$name|$page';
  static String rankingKey(String sub, String period) => '$sub|$period';
  static String frameKey(String dimSlug, int page) => '$dimSlug|$page';
  static String topicKey(String cat, int page) => '$cat|$page';
  static String spiderPageKey(String site, String category, int page) =>
      '$site|$category|$page';

  Future<void> open() async {
    await workDir.create(recursive: true);
    await _loadMarkers();
    await _loadMeta();
  }

  Future<void> _loadMarkers() async {
    await _forEachLine('videos_done.jsonl', (j) {
      final p = (j['page'] as num?)?.toInt();
      if (p != null) videoPagesDone.add(p);
    });
    await _forEachLine('detail_done.jsonl', (j) {
      final c = '${j['code'] ?? ''}';
      if (c.isNotEmpty) detailCodesDone.add(c);
    });
    await _forEachLine('actress_index_done.jsonl', (j) {
      final p = (j['page'] as num?)?.toInt();
      if (p != null) actressIndexPagesDone.add(p);
    });
    await _forEachLine('actress_done.jsonl', (j) {
      final name = '${j['actress'] ?? ''}';
      final p = (j['page'] as num?)?.toInt();
      if (name.isNotEmpty && p != null) {
        actressPagesDone.add(actressPageKey(name, p));
      }
    });
    await _forEachLine('ranking_done.jsonl', (j) {
      final sub = '${j['sub'] ?? ''}';
      final per = '${j['period'] ?? ''}';
      if (sub.isNotEmpty && per.isNotEmpty) {
        rankingDone.add(rankingKey(sub, per));
      }
    });
    await _forEachLine('frames_done.jsonl', (j) {
      final dim = '${j['dim'] ?? ''}';
      final p = (j['page'] as num?)?.toInt();
      if (p != null) framesDone.add(frameKey(dim, p));
    });
    await _forEachLine('topics_done.jsonl', (j) {
      final cat = '${j['cat'] ?? ''}';
      final p = (j['page'] as num?)?.toInt();
      if (p != null) topicsDone.add(topicKey(cat, p));
    });
    await _forEachLine('spider_videos_done.jsonl', (j) {
      final site = '${j['site'] ?? ''}';
      final cat = '${j['category'] ?? ''}';
      final p = (j['page'] as num?)?.toInt();
      if (site.isNotEmpty && p != null) {
        spiderPagesDone.add(spiderPageKey(site, cat, p));
      }
    });
  }

  Future<void> _loadMeta() async {
    final f = _file('meta.json');
    if (!await f.exists()) return;
    try {
      final decoded = jsonDecode(await f.readAsString());
      if (decoded is! Map) return;
      actressIndexTotalPages = (decoded['actressIndexTotalPages'] as num?)
          ?.toInt();
      final fm = decoded['framesMaxPages'];
      if (fm is Map) {
        for (final e in fm.entries) {
          final v = (e.value as num?)?.toInt();
          if (v != null) framesMaxPages['${e.key}'] = v;
        }
      }
      final tm = decoded['topicsMaxPages'];
      if (tm is Map) {
        for (final e in tm.entries) {
          final v = (e.value as num?)?.toInt();
          if (v != null) topicsMaxPages['${e.key}'] = v;
        }
      }
    } catch (_) {
      // meta 损坏不挡爬取：总量重探即可。
    }
  }

  Future<void> saveMeta() async {
    final f = _file('meta.json');
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(
      jsonEncode({
        'actressIndexTotalPages': actressIndexTotalPages,
        'framesMaxPages': framesMaxPages,
        'topicsMaxPages': topicsMaxPages,
      }),
      flush: true,
    );
    await tmp.rename(f.path);
  }

  Future<void> _forEachLine(
    String name,
    void Function(Map<String, Object?> json) onLine,
  ) async {
    final f = _file(name);
    if (!await f.exists()) return;
    final lines = f
        .openRead()
        .transform(utf8.decoder)
        .transform(const LineSplitter());
    await for (final line in lines) {
      final t = line.trim();
      if (t.isEmpty) continue;
      try {
        final decoded = jsonDecode(t);
        if (decoded is Map) {
          onLine(decoded.cast<String, Object?>());
        }
      } catch (_) {
        // 半行/坏行跳过（写入被打断的尾巴），不整文件作废。
      }
    }
  }

  /// 追加一组 JSON 行并 flush（一个任务单位一批写完）。
  Future<void> _appendLines(String name, List<Map<String, Object?>> rows) async {
    if (rows.isEmpty) return;
    final f = _file(name);
    final sink = f.openWrite(mode: FileMode.append);
    for (final row in rows) {
      sink.writeln(jsonEncode(row));
    }
    await sink.flush();
    await sink.close();
  }

  Future<void> _appendMarker(String name, Map<String, Object?> marker) =>
      _appendLines(name, [marker]);

  // ---- 视频列表 ----

  Future<void> appendVideoPage(int page, List<WhosVideoRecord> records) async {
    await _appendLines('videos.jsonl', [
      for (final r in records) r.toJson(),
    ]);
    await _appendMarker('videos_done.jsonl', {'page': page});
    videoPagesDone.add(page);
  }

  Stream<WhosVideoRecord> streamVideos() async* {
    final f = _file('videos.jsonl');
    if (!await f.exists()) return;
    await for (final line in _lines(f)) {
      final j = _tryJson(line);
      if (j != null) yield WhosVideoRecord.fromJson(j);
    }
  }

  // ---- 详情 ----

  Future<void> appendDetail(WhosDetailRecord record) async {
    await _appendLines('detail.jsonl', [record.toJson()]);
    await _appendMarker('detail_done.jsonl', {'code': record.code});
    detailCodesDone.add(record.code);
  }

  Stream<WhosDetailRecord> streamDetails() async* {
    final f = _file('detail.jsonl');
    if (!await f.exists()) return;
    await for (final line in _lines(f)) {
      final j = _tryJson(line);
      if (j != null) yield WhosDetailRecord.fromJson(j);
    }
  }

  // ---- 演员索引 ----

  Future<void> appendActressIndexPage(
    int page,
    List<WhosActressEntry> entries,
  ) async {
    await _appendLines('actress_index.jsonl', [
      for (final e in entries) e.toJson(),
    ]);
    await _appendMarker('actress_index_done.jsonl', {'page': page});
    actressIndexPagesDone.add(page);
  }

  /// 演员名册：索引全量去重（按 name 先到先得，照脚本口径）。
  Future<List<WhosActressEntry>> loadActressRoster() async {
    final byName = <String, WhosActressEntry>{};
    final f = _file('actress_index.jsonl');
    if (await f.exists()) {
      await for (final line in _lines(f)) {
        final j = _tryJson(line);
        if (j == null) continue;
        final entry = WhosActressEntry.fromJson(j);
        if (entry.name.isNotEmpty) byName.putIfAbsent(entry.name, () => entry);
      }
    }
    return byName.values.toList();
  }

  // ---- 演员页（番号↔演员对子） ----

  Future<void> appendActressPage(
    String actress,
    int page,
    List<String> codes,
  ) async {
    await _appendLines('actress_pairs.jsonl', [
      for (final code in codes) {'actress': actress, 'code': code},
    ]);
    await _appendMarker('actress_done.jsonl', {
      'actress': actress,
      'page': page,
      'n': codes.length,
    });
    actressPagesDone.add(actressPageKey(actress, page));
  }

  Stream<({String actress, String code})> streamPairs() async* {
    final f = _file('actress_pairs.jsonl');
    if (!await f.exists()) return;
    await for (final line in _lines(f)) {
      final j = _tryJson(line);
      if (j == null) continue;
      final actress = '${j['actress'] ?? ''}';
      final code = '${j['code'] ?? ''}';
      if (actress.isNotEmpty && code.isNotEmpty) {
        yield (actress: actress, code: code);
      }
    }
  }

  // ---- 排行榜 ----

  Future<void> appendRanking(
    String sub,
    String period,
    List<WhosRankingRecord> records,
  ) async {
    await _appendLines('ranking.jsonl', [for (final r in records) r.toJson()]);
    await _appendMarker('ranking_done.jsonl', {'sub': sub, 'period': period});
    rankingDone.add(rankingKey(sub, period));
  }

  Stream<WhosRankingRecord> streamRanking() async* {
    final f = _file('ranking.jsonl');
    if (!await f.exists()) return;
    await for (final line in _lines(f)) {
      final j = _tryJson(line);
      if (j != null) yield WhosRankingRecord.fromJson(j);
    }
  }

  // ---- 帧探索 ----

  Future<void> appendFramesPage(
    String dimSlug,
    int page,
    List<WhosFrameRecord> records,
    List<({String tag, String href})> tags,
  ) async {
    await _appendLines('frames.jsonl', [for (final r in records) r.toJson()]);
    if (tags.isNotEmpty) {
      await _appendLines('frame_tags.jsonl', [
        for (final t in tags) {'dim': dimSlug, 'tag': t.tag, 'href': t.href},
      ]);
    }
    await _appendMarker('frames_done.jsonl', {'dim': dimSlug, 'page': page});
    framesDone.add(frameKey(dimSlug, page));
  }

  Stream<WhosFrameRecord> streamFrames() async* {
    final f = _file('frames.jsonl');
    if (!await f.exists()) return;
    await for (final line in _lines(f)) {
      final j = _tryJson(line);
      if (j != null) yield WhosFrameRecord.fromJson(j);
    }
  }

  Stream<({String dim, String tag, String href})> streamFrameTags() async* {
    final f = _file('frame_tags.jsonl');
    if (!await f.exists()) return;
    await for (final line in _lines(f)) {
      final j = _tryJson(line);
      if (j == null) continue;
      yield (
        dim: '${j['dim'] ?? ''}',
        tag: '${j['tag'] ?? ''}',
        href: '${j['href'] ?? ''}',
      );
    }
  }

  // ---- 专题 ----

  Future<void> appendTopicsPage(
    String cat,
    int page,
    List<WhosTopicRecord> topics,
    List<({String topicId, String code})> topicVideos,
  ) async {
    await _appendLines('topics.jsonl', [for (final t in topics) t.toJson()]);
    if (topicVideos.isNotEmpty) {
      await _appendLines('topic_videos.jsonl', [
        for (final v in topicVideos) {'topic_id': v.topicId, 'code': v.code},
      ]);
    }
    await _appendMarker('topics_done.jsonl', {'cat': cat, 'page': page});
    topicsDone.add(topicKey(cat, page));
  }

  Stream<WhosTopicRecord> streamTopics() async* {
    final f = _file('topics.jsonl');
    if (!await f.exists()) return;
    await for (final line in _lines(f)) {
      final j = _tryJson(line);
      if (j != null) yield WhosTopicRecord.fromJson(j);
    }
  }

  Stream<({String topicId, String code})> streamTopicVideos() async* {
    final f = _file('topic_videos.jsonl');
    if (!await f.exists()) return;
    await for (final line in _lines(f)) {
      final j = _tryJson(line);
      if (j == null) continue;
      final tid = '${j['topic_id'] ?? ''}';
      final code = '${j['code'] ?? ''}';
      if (tid.isNotEmpty && code.isNotEmpty) {
        yield (topicId: tid, code: code);
      }
    }
  }

  // ---- 蜘蛛站作品（2026-12-04 引擎补令）：经蜘蛛接口取数
  // 的站与 whos 本站分开暂存——记录带站 id 与分类，vod_id
  // 在落库时拼成「站id:站内id」防跨站撞键，来源如实记
  // 站 id，不许混进 whos 的 videos.jsonl 冒充 whos 数据。 ----

  Future<void> appendSpiderVideoPage({
    required String siteId,
    required String categoryId,
    required String categoryName,
    required int page,
    required List<WhosVideoRecord> records,
  }) async {
    await _appendLines('spider_videos.jsonl', [
      for (final r in records)
        {
          ...r.toJson(),
          'site': siteId,
          'category': categoryId,
          'categoryName': categoryName,
        },
    ]);
    await _appendMarker('spider_videos_done.jsonl', {
      'site': siteId,
      'category': categoryId,
      'page': page,
    });
    spiderPagesDone.add(spiderPageKey(siteId, categoryId, page));
  }

  Stream<
    ({
      String siteId,
      String categoryId,
      String categoryName,
      WhosVideoRecord record,
    })
  >
  streamSpiderVideos() async* {
    final f = _file('spider_videos.jsonl');
    if (!await f.exists()) return;
    await for (final line in _lines(f)) {
      final j = _tryJson(line);
      if (j == null) continue;
      yield (
        siteId: '${j['site'] ?? ''}',
        categoryId: '${j['category'] ?? ''}',
        categoryName: '${j['categoryName'] ?? ''}',
        record: WhosVideoRecord.fromJson(j),
      );
    }
  }

  Stream<String> _lines(File f) {
    return f
        .openRead()
        .transform(utf8.decoder)
        .transform(const LineSplitter());
  }

  Map<String, Object?>? _tryJson(String line) {
    final t = line.trim();
    if (t.isEmpty) return null;
    try {
      final decoded = jsonDecode(t);
      return decoded is Map ? decoded.cast<String, Object?>() : null;
    } catch (_) {
      return null;
    }
  }

  /// 工作区是否有可续跑的数据（任一记录/标记文件存在且非空）。
  Future<bool> hasWork() async {
    for (final name in const [
      'videos.jsonl',
      'actress_index.jsonl',
      'actress_pairs.jsonl',
      'ranking.jsonl',
      'frames.jsonl',
      'topics.jsonl',
      'spider_videos.jsonl',
    ]) {
      final f = _file(name);
      if (await f.exists() && await f.length() > 0) return true;
    }
    return false;
  }

  /// 清空全部工作区（用户在窗口里明确点「重新开始」才调；
  /// 正常取消/失败绝不清——断点就是靠它续跑）。
  Future<void> clearAll() async {
    if (await workDir.exists()) {
      await workDir.delete(recursive: true);
    }
    await workDir.create(recursive: true);
    videoPagesDone.clear();
    detailCodesDone.clear();
    actressIndexPagesDone.clear();
    actressPagesDone.clear();
    rankingDone.clear();
    framesDone.clear();
    topicsDone.clear();
    spiderPagesDone.clear();
    actressIndexTotalPages = null;
    framesMaxPages.clear();
    topicsMaxPages.clear();
  }
}
