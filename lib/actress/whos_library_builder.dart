import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';

import 'actress_db_export.dart';
import 'whos_crawl_settings.dart';
import 'whos_crawl_store.dart';
import 'whos_parse.dart';

/// 落库执行器抽象（与导入器 SqlImportExecutor 同款分工：生产
/// 用 sqflite，验证用 FFI 直绑 libsqlite3）。
abstract class WhosDbExecutor {
  Future<void> execute(String sql);
  Future<void> executeBatch(List<String> statements);
  Future<List<Map<String, Object?>>> query(
    String sql, [
    List<Object?>? arguments,
  ]);
  Future<void> close();
}

class SqfliteWhosDbExecutor implements WhosDbExecutor {
  SqfliteWhosDbExecutor(this._db);

  final Database _db;

  static Future<SqfliteWhosDbExecutor> open(String dbPath) async {
    final db = await openDatabase(dbPath, singleInstance: false);
    return SqfliteWhosDbExecutor(db);
  }

  @override
  Future<void> execute(String sql) => _db.execute(sql);

  @override
  Future<void> executeBatch(List<String> statements) async {
    final batch = _db.batch();
    for (final sql in statements) {
      batch.execute(sql);
    }
    await batch.commit(noResult: true);
  }

  @override
  Future<List<Map<String, Object?>>> query(
    String sql, [
    List<Object?>? arguments,
  ]) => _db.rawQuery(sql, arguments);

  @override
  Future<void> close() => _db.close();
}

typedef WhosDbExecutorFactory =
    Future<WhosDbExecutor> Function(String dbPath);
typedef WhosExportStoreFactory =
    Future<ActressExportStore> Function(String dbPath);

/// 一次并入的结果计数（新增/更新/跳过分开报，照同步规则）。
class WhosMergeResult {
  const WhosMergeResult({
    required this.ok,
    this.error,
    this.dbPath,
    this.sqlPath,
    this.videosAdded = 0,
    this.videosUpdated = 0,
    this.videosSkipped = 0,
    this.actressesAdded = 0,
    this.linksAdded = 0,
    this.rankingRows = 0,
    this.frameRows = 0,
    this.topicRows = 0,
    this.sqlExported = false,
  });

  final bool ok;
  final String? error;
  final String? dbPath;
  final String? sqlPath;
  final int videosAdded;
  final int videosUpdated;
  final int videosSkipped;
  final int actressesAdded;
  final int linksAdded;
  final int rankingRows;
  final int frameRows;
  final int topicRows;
  final bool sqlExported;

  String get summaryZh =>
      '作品新增 $videosAdded · 更新 $videosUpdated · 未变跳过 $videosSkipped'
      ' · 女优新增 $actressesAdded · 关联新增 $linksAdded';
}

/// 单库累积合并器：不管哪个模式爬的，事实都并进保存文件夹里
/// 同一个库文件（[WhosSavePath.dbFileName]），不按次/按分类
/// 另开文件。再爬不清库不覆盖——按 UPDATE_RULES 对键并入：
/// 番号（本库 type_name 恒「日本AV」，对键即（分类，番号））
/// 与播放链接都同、且其余字段也同 → 跳过；任一字段不同 →
/// 整行更新替换；新番号 → 追加；库里已有而本次没爬到的 →
/// 不动（越爬越全的累积库）。合并完把 .sql 随库重导、覆盖
/// 同一个 .sql 文件。
///
/// 标准六表 DDL 与现行女优库逐字同（列序同导入器
/// _standardTableDdl，只加 IF NOT EXISTS 适配累积打开）；
/// whos_* 附加表装排行/帧/专题/详情补面，女优库既有加载口
/// 只读它认的表，附加表不碍加载。
class WhosLibraryMerger {
  WhosLibraryMerger({
    required this.executorFactory,
    required this.exportStoreFactory,
  });

  final WhosDbExecutorFactory executorFactory;
  final WhosExportStoreFactory exportStoreFactory;

  static const standardDdl = <String>[
    'CREATE TABLE IF NOT EXISTS videos (vod_id TEXT PRIMARY KEY, title TEXT, pic_url TEXT, m3u8_url TEXT, vod_remarks TEXT, vod_pubdate TEXT, vod_area TEXT, vod_year TEXT, vod_content TEXT, vod_play_from TEXT, vod_play_url TEXT, type_name TEXT, created_at TEXT)',
    'CREATE TABLE IF NOT EXISTS actresses (cate_id TEXT PRIMARY KEY, name TEXT, avatar TEXT, created_at TEXT, sex TEXT, roster_id TEXT, claimed INTEGER)',
    'CREATE TABLE IF NOT EXISTS video_actress (vod_id TEXT, cate_id TEXT, PRIMARY KEY (vod_id, cate_id))',
    'CREATE TABLE IF NOT EXISTS video_play_urls (vod_id TEXT, play_url TEXT, play_from TEXT, PRIMARY KEY (vod_id, play_url))',
    'CREATE TABLE IF NOT EXISTS video_category (vod_id TEXT PRIMARY KEY, main_category TEXT)',
    'CREATE TABLE IF NOT EXISTS video_tag (vod_id TEXT, tag_name TEXT, PRIMARY KEY (vod_id, tag_name))',
  ];

  static const extraDdl = <String>[
    'CREATE TABLE IF NOT EXISTS whos_detail (code TEXT PRIMARY KEY, rating TEXT, duration TEXT, pubdate TEXT, year TEXT, play_url TEXT)',
    'CREATE TABLE IF NOT EXISTS whos_ranking (sub TEXT, period TEXT, rank_no INTEGER, kind TEXT, code TEXT, frame_id TEXT, img TEXT, name TEXT, pic TEXT, title TEXT)',
    'CREATE INDEX IF NOT EXISTS idx_whos_ranking_board ON whos_ranking (sub, period, rank_no)',
    'CREATE TABLE IF NOT EXISTS whos_frames (frame_id TEXT, dim_slug TEXT, page INTEGER, img TEXT, time_sec INTEGER, cap TEXT, code TEXT, PRIMARY KEY (frame_id, dim_slug))',
    'CREATE TABLE IF NOT EXISTS whos_frame_tags (dim_slug TEXT, tag TEXT, href TEXT, PRIMARY KEY (dim_slug, tag, href))',
    'CREATE TABLE IF NOT EXISTS whos_topics (topic_id TEXT PRIMARY KEY, cat TEXT, title TEXT, pic TEXT, page INTEGER)',
    'CREATE TABLE IF NOT EXISTS whos_topic_videos (topic_id TEXT, code TEXT, PRIMARY KEY (topic_id, code))',
    'CREATE TABLE IF NOT EXISTS whos_actress_meta (name TEXT PRIMARY KEY, works_count INTEGER)',
    'CREATE TABLE IF NOT EXISTS whos_crawl_meta (key TEXT PRIMARY KEY, value TEXT)',
  ];

  /// 简介模板（HANDOVER 第六节定版口径）。
  static String contentFor(String code, String title) =>
      '<p>这是一部来自 <strong>日本AV</strong> 分类的作品，番号：<strong>$code</strong>，标题为：<br><strong>$title</strong></p>';

  Future<WhosMergeResult> merge({
    required WhosCrawlStore store,
    required String saveDir,
    required String scopeLabel,
    void Function(int done, int total)? onProgress,
    bool Function()? isCancelled,
    // 实时写入（用户 2026-12-05 令）：爬取中途的增量并入只写
    // .db、不重导 .sql（全量导出贵、且中途导出的也不是终态）；
    // 只有收尾那次并入才连 .sql 一起重导。
    bool exportSql = true,
  }) async {
    final dbPath = WhosSavePath.dbPathOf(saveDir);
    final sqlPath = WhosSavePath.sqlPathOf(saveDir);
    WhosDbExecutor? executor;
    try {
      await Directory(saveDir).create(recursive: true);
      executor = await executorFactory(dbPath);
      for (final ddl in [...standardDdl, ...extraDdl]) {
        await executor.execute(ddl);
      }

      // ---- 候选作品：列表事实去重（同番号先到先得，照脚本
      // merge 口径），详情补面叠上。 ----
      final videos = <String, WhosVideoRecord>{};
      await for (final record in store.streamVideos()) {
        videos.putIfAbsent(record.code, () => record);
      }
      final details = <String, WhosDetailRecord>{};
      await for (final detail in store.streamDetails()) {
        details[detail.code] = detail;
      }
      final roster = await store.loadActressRoster();
      final rosterByName = {for (final e in roster) e.name: e};

      // 演员对子：番号 → 女优名集合（保首次出现序）。
      final actressesByCode = <String, List<String>>{};
      await for (final pair in store.streamPairs()) {
        final list = actressesByCode.putIfAbsent(pair.code, () => []);
        if (!list.contains(pair.actress)) list.add(pair.actress);
      }

      // ---- 库里现状（对键合并的旧值侧）。 ----
      final existing = <String, Map<String, Object?>>{};
      for (final row in await executor.query(
        'SELECT vod_id, title, pic_url, m3u8_url, vod_pubdate, vod_year, '
        'vod_play_url FROM videos',
      )) {
        existing['${row['vod_id']}'] = row;
      }
      final existingActresses = <String>{};
      for (final row in await executor.query('SELECT name FROM actresses')) {
        existingActresses.add('${row['name']}');
      }

      final total =
          videos.length + roster.length + actressesByCode.length + 32;
      var done = 0;
      void tick(int n) {
        done += n;
        onProgress?.call(done, total);
      }

      var added = 0, updated = 0, skipped = 0;
      final nowIso = DateTime.now().toIso8601String();
      final videoBatch = <String>[];
      final urlBatch = <String>[];
      final categoryBatch = <String>[];
      final tagBatch = <String>[];
      final detailBatch = <String>[];
      final knownCodes = <String>{...existing.keys};

      Future<void> flushVideoTables() async {
        if (videoBatch.isNotEmpty) {
          await executor!.executeBatch(videoBatch);
          videoBatch.clear();
        }
        if (urlBatch.isNotEmpty) {
          await executor!.executeBatch(urlBatch);
          urlBatch.clear();
        }
        if (categoryBatch.isNotEmpty) {
          await executor!.executeBatch(categoryBatch);
          categoryBatch.clear();
        }
        if (tagBatch.isNotEmpty) {
          await executor!.executeBatch(tagBatch);
          tagBatch.clear();
        }
        if (detailBatch.isNotEmpty) {
          await executor!.executeBatch(detailBatch);
          detailBatch.clear();
        }
      }

      for (final entry in videos.entries) {
        if (isCancelled != null && isCancelled()) {
          await flushVideoTables();
          return WhosMergeResult(
            ok: false,
            error: '落库已取消：已并入的部分留在库里，下次继续爬会自动补齐。',
            dbPath: dbPath,
            videosAdded: added,
            videosUpdated: updated,
            videosSkipped: skipped,
          );
        }
        final code = entry.key;
        final record = entry.value;
        final detail = details[code];
        final title = (detail != null && detail.title.isNotEmpty)
            ? detail.title
            : record.title;
        final pic = (detail != null && detail.pic.isNotEmpty)
            ? detail.pic
            : record.pic;
        // 播放地址以列表页拼装为准（封面 hash 直拼，HANDOVER
        // 定版口径）；详情页的 <source> 只存 whos_detail 备查，
        // 列表拼装缺失时才拿它兜底。
        final m3u8 = record.m3u8.isNotEmpty
            ? record.m3u8
            : (detail?.playUrl ?? '');
        final pubdate = detail?.pubdate ?? '';
        final year = detail?.year ?? '';
        final playUrl = '正片\$$m3u8';
        final old = existing[code];
        if (old != null &&
            '${old['title']}' == title &&
            '${old['pic_url']}' == pic &&
            '${old['m3u8_url']}' == m3u8 &&
            '${old['vod_pubdate']}' == pubdate &&
            '${old['vod_year']}' == year &&
            '${old['vod_play_url']}' == playUrl) {
          skipped++;
          tick(1);
          continue;
        }
        final isNew = old == null;
        videoBatch.add(
          'INSERT OR REPLACE INTO videos (vod_id, title, pic_url, m3u8_url, '
          'vod_remarks, vod_pubdate, vod_area, vod_year, vod_content, '
          'vod_play_from, vod_play_url, type_name, created_at) VALUES '
          '(${_q(code)}, ${_q(title)}, ${_q(pic)}, ${_q(m3u8)}, '
          "${_q('高清')}, ${_q(pubdate)}, ${_q('日本')}, ${_q(year)}, "
          '${_q(contentFor(code, title))}, ${_q('whos')}, ${_q(playUrl)}, '
          "${_q('日本AV')}, ${_q(nowIso)})",
        );
        // 播放地址换了：旧地址行先清再登记（同 from 只留现行一条）。
        urlBatch.add(
          'DELETE FROM video_play_urls WHERE vod_id = ${_q(code)} '
          "AND play_from = 'whos'",
        );
        urlBatch.add(
          'INSERT OR IGNORE INTO video_play_urls (vod_id, play_url, play_from) '
          'VALUES (${_q(code)}, ${_q(m3u8)}, ${_q('whos')})',
        );
        categoryBatch.add(
          'INSERT OR REPLACE INTO video_category (vod_id, main_category) '
          'VALUES (${_q(code)}, ${_q('日本AV')})',
        );
        if (detail != null) {
          tagBatch.add('DELETE FROM video_tag WHERE vod_id = ${_q(code)}');
          for (final tag in detail.tags) {
            tagBatch.add(
              'INSERT OR IGNORE INTO video_tag (vod_id, tag_name) '
              'VALUES (${_q(code)}, ${_q(tag)})',
            );
          }
          detailBatch.add(
            'INSERT OR REPLACE INTO whos_detail (code, rating, duration, '
            'pubdate, year, play_url) VALUES (${_q(code)}, '
            '${_q(detail.rating)}, ${_q(detail.duration)}, '
            '${_q(detail.pubdate)}, ${_q(detail.year)}, '
            '${_q(detail.playUrl)})',
          );
        }
        knownCodes.add(code);
        if (isNew) {
          added++;
        } else {
          updated++;
        }
        tick(1);
        if (videoBatch.length >= 4000) await flushVideoTables();
      }
      await flushVideoTables();

      // ---- 女优：名册 upsert（cate_id 用名字本身，与读库层
      // 名→cate_id 兜底口径一致）；对子里出现而名册没有的
      // 名字也补登记（头像留空）。 ----
      var actressesAdded = 0;
      final actressBatch = <String>[];
      final metaBatch = <String>[];
      final allNames = <String>{
        ...rosterByName.keys,
        for (final list in actressesByCode.values) ...list,
      };
      for (final name in allNames) {
        final entry = rosterByName[name];
        final avatar = entry?.pic ?? '';
        actressBatch.add(
          'INSERT INTO actresses (cate_id, name, avatar, created_at, sex, '
          'roster_id, claimed) VALUES (${_q(name)}, ${_q(name)}, '
          '${_q(avatar)}, ${_q(nowIso)}, ${_q('')}, ${_q('')}, 0) '
          'ON CONFLICT(cate_id) DO UPDATE SET avatar = '
          "CASE WHEN excluded.avatar <> '' THEN excluded.avatar "
          'ELSE actresses.avatar END',
        );
        if (entry != null) {
          metaBatch.add(
            'INSERT OR REPLACE INTO whos_actress_meta (name, works_count) '
            'VALUES (${_q(name)}, ${entry.count})',
          );
        }
        if (!existingActresses.contains(name)) actressesAdded++;
        tick(1);
      }
      if (actressBatch.isNotEmpty) {
        await executor.executeBatch(actressBatch);
      }
      if (metaBatch.isNotEmpty) await executor.executeBatch(metaBatch);

      // ---- 番号↔女优关联：只挂库里真有的作品。 ----
      var linksAdded = 0;
      final linkBatch = <String>[];
      for (final entry in actressesByCode.entries) {
        if (!knownCodes.contains(entry.key)) continue;
        for (final name in entry.value) {
          linkBatch.add(
            'INSERT OR IGNORE INTO video_actress (vod_id, cate_id) '
            'VALUES (${_q(entry.key)}, ${_q(name)})',
          );
          linksAdded++;
        }
        tick(1);
      }
      if (linkBatch.isNotEmpty) await executor.executeBatch(linkBatch);

      // ---- 排行榜：本次爬到的子榜×周期整段替换（榜是时点
      // 快照，旧榜行留着会串期），没爬到的段不动。 ----
      var rankingRows = 0;
      if (store.rankingDone.isNotEmpty) {
        final byBoard = <String, List<WhosRankingRecord>>{};
        await for (final record in store.streamRanking()) {
          byBoard
              .putIfAbsent('${record.sub}|${record.period}', () => [])
              .add(record);
        }
        final rankBatch = <String>[];
        for (final key in store.rankingDone) {
          final parts = key.split('|');
          if (parts.length != 2) continue;
          rankBatch.add(
            'DELETE FROM whos_ranking WHERE sub = ${_q(parts[0])} '
            'AND period = ${_q(parts[1])}',
          );
          for (final r in byBoard[key] ?? const <WhosRankingRecord>[]) {
            rankBatch.add(
              'INSERT INTO whos_ranking (sub, period, rank_no, kind, code, '
              'frame_id, img, name, pic, title) VALUES (${_q(r.sub)}, '
              '${_q(r.period)}, ${r.rankNo}, ${_q(r.kind)}, ${_q(r.code)}, '
              '${_q(r.frameId)}, ${_q(r.img)}, ${_q(r.name)}, ${_q(r.pic)}, '
              '${_q(r.title)})',
            );
            rankingRows++;
          }
        }
        if (rankBatch.isNotEmpty) await executor.executeBatch(rankBatch);
      }
      tick(8);

      // ---- 帧：按（帧 id，维度）upsert；标签清单 IGNORE。 ----
      var frameRows = 0;
      final frameBatch = <String>[];
      await for (final frame in store.streamFrames()) {
        frameBatch.add(
          'INSERT OR REPLACE INTO whos_frames (frame_id, dim_slug, page, '
          'img, time_sec, cap, code) VALUES (${_q(frame.frameId)}, '
          '${_q(frame.dimSlug)}, ${frame.page}, ${_q(frame.img)}, '
          '${frame.timeSec ?? 'NULL'}, ${_q(frame.cap)}, ${_q(frame.code)})',
        );
        frameRows++;
        if (frameBatch.length >= 4000) {
          await executor.executeBatch(frameBatch);
          frameBatch.clear();
        }
      }
      if (frameBatch.isNotEmpty) await executor.executeBatch(frameBatch);
      final frameTagBatch = <String>[];
      await for (final tag in store.streamFrameTags()) {
        frameTagBatch.add(
          'INSERT OR IGNORE INTO whos_frame_tags (dim_slug, tag, href) '
          'VALUES (${_q(tag.dim)}, ${_q(tag.tag)}, ${_q(tag.href)})',
        );
      }
      if (frameTagBatch.isNotEmpty) {
        await executor.executeBatch(frameTagBatch);
      }
      tick(8);

      // ---- 专题：专题 upsert、专题-视频关联 IGNORE。 ----
      var topicRows = 0;
      final topicBatch = <String>[];
      await for (final topic in store.streamTopics()) {
        topicBatch.add(
          'INSERT OR REPLACE INTO whos_topics (topic_id, cat, title, pic, '
          'page) VALUES (${_q(topic.topicId)}, ${_q(topic.cat)}, '
          '${_q(topic.title)}, ${_q(topic.pic)}, ${topic.page})',
        );
        topicRows++;
      }
      if (topicBatch.isNotEmpty) await executor.executeBatch(topicBatch);
      final topicVideoBatch = <String>[];
      await for (final v in store.streamTopicVideos()) {
        topicVideoBatch.add(
          'INSERT OR IGNORE INTO whos_topic_videos (topic_id, code) '
          'VALUES (${_q(v.topicId)}, ${_q(v.code)})',
        );
      }
      if (topicVideoBatch.isNotEmpty) {
        await executor.executeBatch(topicVideoBatch);
      }
      tick(8);

      // ---- 合并元信息（范围口径留痕：这库是累积库，本次并入
      // 的范围只记在 meta，不改变库的整体范围）。 ----
      await executor.executeBatch([
        'INSERT OR REPLACE INTO whos_crawl_meta (key, value) VALUES '
            "('last_merge_at', ${_q(nowIso)})",
        'INSERT OR REPLACE INTO whos_crawl_meta (key, value) VALUES '
            "('last_merge_scope', ${_q(scopeLabel)})",
        'INSERT OR REPLACE INTO whos_crawl_meta (key, value) VALUES '
            "('library_kind', 'whos_cumulative')",
      ]);
      tick(8);
      onProgress?.call(total, total);

      await executor.close();
      executor = null;

      // ---- .sql 随库重导：先导到 .part 再换名覆盖同一个
      // 文件，导一半崩了不留截断的 .sql 当现行。实时写入的
      // 中途并入（exportSql=false）跳过这步，不算失败。 ----
      var sqlExported = false;
      String? sqlError;
      ActressExportStore? exportStore;
      try {
        if (!exportSql) {
          return WhosMergeResult(
            ok: true,
            dbPath: dbPath,
            videosAdded: added,
            videosUpdated: updated,
            videosSkipped: skipped,
            actressesAdded: actressesAdded,
            linksAdded: linksAdded,
            rankingRows: rankingRows,
            frameRows: frameRows,
            topicRows: topicRows,
          );
        }
        exportStore = await exportStoreFactory(dbPath);
        final partPath = '$sqlPath.part';
        final partFile = File(partPath);
        if (await partFile.exists()) await partFile.delete();
        final exported = await ActressDbExporter().exportSql(
          store: exportStore,
          outPath: partPath,
          compressed: false,
          isCancelled: isCancelled,
        );
        if (exported.ok) {
          final sqlFile = File(sqlPath);
          if (await sqlFile.exists()) await sqlFile.delete();
          await partFile.rename(sqlPath);
          sqlExported = true;
        } else {
          sqlError = exported.error;
          if (await partFile.exists()) await partFile.delete();
        }
      } catch (e) {
        sqlError = e.toString().split('\n').first;
      } finally {
        await exportStore?.close();
      }

      return WhosMergeResult(
        ok: true,
        error: sqlExported
            ? null
            : '库已并入，但 .sql 重导失败：${sqlError ?? '未知原因'}（.db 是现行库，下次爬取会再重导）',
        dbPath: dbPath,
        sqlPath: sqlExported ? sqlPath : null,
        videosAdded: added,
        videosUpdated: updated,
        videosSkipped: skipped,
        actressesAdded: actressesAdded,
        linksAdded: linksAdded,
        rankingRows: rankingRows,
        frameRows: frameRows,
        topicRows: topicRows,
        sqlExported: sqlExported,
      );
    } catch (e) {
      return WhosMergeResult(
        ok: false,
        error: '落库失败：${e.toString().split('\n').first}',
        dbPath: dbPath,
        sqlPath: sqlPath,
      );
    } finally {
      await executor?.close();
    }
  }

  /// SQL 字面量（与导入器 _q 同口径：单引号翻倍）。
  static String _q(String value) => "'${value.replaceAll("'", "''")}'";
}

/// 生产工厂：sqflite 打开累积库。
Future<WhosDbExecutor> sqfliteWhosDbExecutorFactory(String dbPath) =>
    SqfliteWhosDbExecutor.open(dbPath);

/// 生产工厂：.sql 导出读口（树内现行导出存储）。
Future<ActressExportStore> sqfliteWhosExportStoreFactory(String dbPath) =>
    SqfliteActressExportStore.openPath(dbPath);

String whosDbPathIn(String saveDir) => path.join(saveDir, WhosSavePath.dbFileName);
