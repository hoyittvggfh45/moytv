// 挂载库播放链接「自动检测＋死链接自动删除＋删后回补」
// （2026-12-05 用户令：先令「死链接自动删除」，再追加
// 「检测删除之后要自动补链接」）。
//
// 触发：数据库管理里每个挂载库（及导入库）有「检测死链
// 接」入口；挂载成功后自动在后台跑一次。进度（已测/总
// 数、活/死/待复检）实时可见、可取消；上次结果按路径记
// 在 [DeadlinkCheckStore]，回到管理页还看得见。
//
// 死活判定（硬线，防误杀——删除是落库写操作，口径必须
// 比播放时提示严）：
// - 确定性死亡（可删）只有两类：HTTP 404/410、域名解析
//   不存在（DNS Failed host lookup）。
// - 超时、连接重置/被拒、TLS 错误、5xx、401/403（被盾/
//   鉴权）、其他状态码、m3u8 回 200 但正文无 #EXT（疑劫
//   持/错误页）、任何未预料异常——一律「待复检」，只计
//   数、永不删除。用户网络常抖，宁可漏删不许误删；全超
//   时时零删除零回补、不备份不动库（测试锁死）。
// - who's 老域名 v-proxy.imgcaches.cc 豁免：不探、不
//   删——它有「更换播放源码链接」一键续命路，删了就没
//   了；结果里单独一类「老域名可续命」展示并引导换域名。
// - 磁力与非 http(s) 值不探活、不在删除范围。
//
// 流程（五段，前四段不动库）：
// 1. 收集：按格式流式扫全库播放链接，先去重（AV 总库
//    36 万行去重后只有 1,267 条播放链接——绝不逐行测）。
// 2. 检测：并发探活（默认 6 路、同 host 起始间隔限速），
//    逐条记判定；死链只进内存里的确定死链集合。
// 3. 算无链作品：删掉死链后一部作品一条播放线都不剩
//    （磁力不算播放线），且它确有链接被删——才进回补名
//    单。老域名豁免作品不在此列（线还在、走换域名续命）。
// 4. 回补取线：按番号走在线补线链（与演员库详情页同一
//    套：planCrossSiteRows＋CrossSiteProbeService＋
//    repository.resolve），候选线逐条用同一探针探活，验
//    过才收（每部最多收 2 条）。
// 5. 写入：先整文件备份（复用换域名规格 .bak），再单个
//    事务里完成删＋补，任一步失败全回滚。
//
// 与详情页运行时补线的分工（2026-12-05 17:24 对齐）：
// 详情页那路是「打开时失败触发、补到的线落覆盖层
// （MountedOverlayStore）持久化、不改原库」——覆盖层是
// 临时修复账，读取时覆盖层优先（既有口径，本功能不碰
// 覆盖层）；本功能是「检测时批量补、写进原库」，自带整
// 库备份。两路同作品相遇时：读取仍以覆盖层为先；原库
// 被本功能补好后，覆盖层那条只是同线副本，不冲突。补
// 线口径两路一致：同一批在线源、同一探活服务、落库前
// 都必须探活验过。
//
// 开库一律 singleInstance: false 自开自关，不碰演员库
// 主连接（与换域名引擎同一纪律）。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'actress_adapter_repository.dart';
import 'actress_adapter_store.dart';
import 'actress_crosssite_probe.dart';
import 'actress_db_link_rewrite.dart';
import 'actress_foreign_db.dart';

/// 一条链接的探活结论。
enum LinkVerdict {
  /// 活：2xx/3xx（m3u8 还验了 #EXT）。
  alive,

  /// 确定性死亡：404/410 或域名解析不存在——只有这类可删。
  deadCertain,

  /// 待复检：超时/5xx/被盾/异常等一切不确定情形，永不删。
  recheck,

  /// who's 老域名豁免：不探不删，可走换域名续命。
  legacyExempt,

  /// 不探活：磁力与非 http(s) 值，不在删除范围。
  skipped,
}

/// 一次探活的结果（statusCode 仅 HTTP 情形有值）。
class LinkProbeOutcome {
  const LinkProbeOutcome(this.verdict, {this.statusCode});

  final LinkVerdict verdict;
  final int? statusCode;
}

/// 探针接缝（测试注入假探针；生产用 [defaultDeadlinkProbe]）。
typedef DeadlinkProber = Future<LinkProbeOutcome> Function(String url);

/// 默认探针：Range GET 只取首段，m3u8 取 playlist 本身
/// 验 #EXT。判定口径见文件头——只有 404/410 与域名解析
/// 不存在判 [LinkVerdict.deadCertain]，其余不确定情形一
/// 律 [LinkVerdict.recheck]。
Future<LinkProbeOutcome> defaultDeadlinkProbe(
  String url, {
  Duration timeout = const Duration(seconds: 6),
}) async {
  final text = url.trim();
  if (!text.startsWith('http://') && !text.startsWith('https://')) {
    return const LinkProbeOutcome(LinkVerdict.skipped);
  }
  final client = HttpClient();
  client.connectionTimeout = timeout;
  try {
    final request = await client.getUrl(Uri.parse(text)).timeout(timeout);
    request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-2047');
    final response = await request.close().timeout(timeout);
    final code = response.statusCode;
    if (code == 404 || code == 410) {
      await response.drain<void>().catchError((_) {});
      return LinkProbeOutcome(LinkVerdict.deadCertain, statusCode: code);
    }
    if (code >= 200 && code < 400) {
      if (text.contains('.m3u8')) {
        final bytes = <int>[];
        try {
          await for (final chunk in response.timeout(timeout)) {
            bytes.addAll(chunk);
            if (bytes.length >= 8192) break;
          }
        } catch (_) {
          return LinkProbeOutcome(LinkVerdict.recheck, statusCode: code);
        }
        final head = utf8.decode(
          bytes.take(512).toList(),
          allowMalformed: true,
        );
        return LinkProbeOutcome(
          head.contains('#EXT') ? LinkVerdict.alive : LinkVerdict.recheck,
          statusCode: code,
        );
      }
      await response.drain<void>().catchError((_) {});
      return LinkProbeOutcome(LinkVerdict.alive, statusCode: code);
    }
    await response.drain<void>().catchError((_) {});
    return LinkProbeOutcome(LinkVerdict.recheck, statusCode: code);
  } on SocketException catch (e) {
    return LinkProbeOutcome(deadlinkVerdictForError(e));
  } catch (e) {
    return LinkProbeOutcome(deadlinkVerdictForError(e));
  } finally {
    client.close(force: true);
  }
}

/// 异常→判定映射（判定硬线的异常半边）：只有域名解析
/// 不存在（dart:io 抛 SocketException 且 message 含
/// 'Failed host lookup'）是确定性死亡；其余 socket 错误
/// （连接重置/被拒/网络不通）、TLS 错误、超时与任何未
/// 预料异常一律待复检。单列成函数是为测试能合成异常
/// 喂进来锁口径——本机沙箱 DNS 通配解析、造不出真解
/// 析失败，真机行为以此映射为准。
LinkVerdict deadlinkVerdictForError(Object error) {
  if (error is SocketException &&
      error.message.contains('Failed host lookup')) {
    return LinkVerdict.deadCertain;
  }
  return LinkVerdict.recheck;
}

/// 一部作品在扫描阶段的链接面（流式产出，不整库驻留）。
class DeadlinkWorkLinks {
  const DeadlinkWorkLinks({
    required this.workKey,
    required this.code,
    required this.title,
    required this.playUrls,
    required this.hasMagnet,
    this.seed = const {},
  });

  /// 格式内稳定键（回补/删除定位用）。
  final String workKey;

  /// 番号（回补按它搜在线源；空＝没法补）。
  final String code;

  final String title;

  /// 播放链接（去重保序，只含 http(s)）。
  final List<String> playUrls;

  /// 有没有磁力线（磁力不算播放线，但影响删除落法）。
  final bool hasMagnet;

  /// 回补落行种子（格式私有：代表行字段等）。
  final Map<String, Object?> seed;
}

/// 一条回补线（已探活验过才进写入计划）。
class RefillLine {
  const RefillLine({required this.url, required this.source});

  final String url;

  /// 来源站名（回补账按它分布计数）。
  final String source;
}

/// 写入阶段的结果计数（格式处理器回给编排层）。
class DeadlinkWriteOutcome {
  const DeadlinkWriteOutcome({
    this.deletedLinksByColumn = const {},
    this.deletedRows = 0,
    this.refilledLinks = 0,
    this.refilledWorkKeys = const {},
  });

  /// 「表.列」→ 删掉的链接条数（整行删除与清格都计入
  /// 对应列；整行数另见 [deletedRows]）。
  final Map<String, int> deletedLinksByColumn;

  /// 整行被删的行数（results 无磁力死行＋丽影删空行）。
  final int deletedRows;

  /// 落库的回补线条数。
  final int refilledLinks;

  /// 真补上了线的作品键。
  final Set<String> refilledWorkKeys;
}

/// 格式处理器：一种库格式的扫描＋写入落法。实例按一次
/// 运行创建（持有指纹里的列集合）。
abstract class DeadlinkFormatHandler {
  String get formatName;

  /// 流式遍历全库作品的播放链接面（内部按 rowid 分批，
  /// 百万行量级也不整表驻留内存）。
  Future<void> scanWorks(
    Database db,
    Future<void> Function(DeadlinkWorkLinks work) onWork,
  );

  /// 在事务里一次做完：删死链 → 回补 → 收尾（丽影删空
  /// 行）。[deadUrls] 是确定死链集合；[refills] 是作品键
  /// →已验活的回补线；[linelessWorkKeys] 是删后无播放线
  /// 的作品键（收尾判读用）。
  Future<DeadlinkWriteOutcome> applyWrites(
    DatabaseExecutor txn, {
    required Set<String> deadUrls,
    required Map<String, List<RefillLine>> refills,
    required Set<String> linelessWorkKeys,
    Map<String, Map<String, Object?>> refillSeeds = const {},
  });
}

/// 按指纹选格式处理器：results → 丽影族 → 自家格式；
/// 都不命中回 null（调用方中文报不支持，不动库）。
DeadlinkFormatHandler? deadlinkHandlerFor(ForeignDbFingerprint fingerprint) {
  if (const CrawlerResultsAdapter().matches(fingerprint)) {
    return ResultsDeadlinkHandler(fingerprint);
  }
  if (const LiyingVideosAdapter().matches(fingerprint)) {
    return LiyingDeadlinkHandler(fingerprint);
  }
  if (OwnDeadlinkHandler.matchesFingerprint(fingerprint)) {
    return OwnDeadlinkHandler(fingerprint);
  }
  return null;
}

/// 链接所属 host（小写）；解不出回空串。
String deadlinkHostOf(String url) {
  final host = Uri.tryParse(url.trim())?.host ?? '';
  return host.toLowerCase();
}

/// 这条链接是不是 who's 老域名（豁免判读，编排层与回补
/// 候选过滤共用）。
bool isLegacyWhosLink(String url) =>
    deadlinkHostOf(url) == kWhosLegacyLinkHost;

// —— 爬虫成果库（results）落法 ——

/// results：作品＝按（番号, clean_title）去重的组（与
/// 适配器同口径）；播放线在 results.video_url 一行一
/// 条。删除落法：video_url 命中的死行——行里有磁力就只
/// 清空 video_url（磁力不在删除范围，行得留下），没磁
/// 力才整行删；作品全行删光才消失（自然结果，不另收
/// 尾）。回补落法：按代表行种子补一行新行（同去重键，
/// 适配器读回来是同一作品多一条活线，不产生重复作品；
/// 新行 id 大于代表行 MIN(id)，代表行与分类口径不变）。
class ResultsDeadlinkHandler implements DeadlinkFormatHandler {
  ResultsDeadlinkHandler(this._fingerprint);

  final ForeignDbFingerprint _fingerprint;

  @override
  String get formatName => '爬虫成果库';

  static const _codeKey = "COALESCE(NULLIF(TRIM(fanhao), ''), '')";
  static const _titleKey = "COALESCE(clean_title, '')";
  static const _batchSize = 500;

  static String _workKeyOf(String fanhao, String cleanTitle) =>
      '$fanhao\u0001$cleanTitle';

  @override
  Future<void> scanWorks(
    Database db,
    Future<void> Function(DeadlinkWorkLinks work) onWork,
  ) async {
    // 可选列容错：不同批次的成果库列集合略有出入，缺的
    // 列以 NULL 顶（种子落行时同样按真列过滤）。
    final available = _fingerprint.columnsOf('results');
    String colOrNull(String column) =>
        available.contains(column) ? column : 'NULL AS $column';
    final optional = [
      for (final column in ['main_cate', 'sub_cate', 'url', 'is_youma', 'time'])
        colOrNull(column),
    ].join(', ');
    var offset = 0;
    while (true) {
      final reps = await db.rawQuery(
        'SELECT wid, fanhao, clean_title, title, $optional FROM ('
        'SELECT MIN(id) AS wid, fanhao, clean_title, title, '
        '$optional FROM results '
        'GROUP BY $_codeKey, $_titleKey'
        ') ORDER BY wid ASC LIMIT ? OFFSET ?',
        [_batchSize, offset],
      );
      if (reps.isEmpty) return;
      offset += reps.length;
      final keys = <(String, String)>[
        for (final row in reps)
          (
            (row['fanhao']?.toString() ?? '').trim(),
            row['clean_title']?.toString() ?? '',
          ),
      ];
      final videosByKey = await _distinctValuesByKey(db, 'video_url', keys);
      final magnetsByKey = await _distinctValuesByKey(db, 'magnet_list', keys);
      for (var i = 0; i < reps.length; i++) {
        final row = reps[i];
        final key = keys[i];
        final urls = <String>[];
        final seen = <String>{};
        for (final raw in videosByKey[key] ?? const <String>[]) {
          final url = raw.trim();
          if (url.isEmpty) continue;
          if ((url.startsWith('http://') || url.startsWith('https://')) &&
              seen.add(url)) {
            urls.add(url);
          }
        }
        var hasMagnet = false;
        for (final cell in magnetsByKey[key] ?? const <String>[]) {
          if (parseCrawlerMagnetList(cell).isNotEmpty) {
            hasMagnet = true;
            break;
          }
        }
        await onWork(
          DeadlinkWorkLinks(
            workKey: _workKeyOf(key.$1, key.$2),
            code: key.$1,
            title: (row['title']?.toString() ?? '').trim(),
            playUrls: urls,
            hasMagnet: hasMagnet,
            seed: row,
          ),
        );
      }
      if (reps.length < _batchSize) return;
    }
  }

  /// 一批去重键的某列全部 DISTINCT 值（照适配器的查法：
  /// 按页键集合一次查回，不逐作品扫表）。
  Future<Map<(String, String), List<String>>> _distinctValuesByKey(
    Database db,
    String column,
    List<(String, String)> keys,
  ) async {
    if (keys.isEmpty) return const {};
    final placeholders = [for (final _ in keys) '(?, ?)'].join(', ');
    final rows = await db.rawQuery(
      'SELECT DISTINCT $_codeKey AS ck, $_titleKey AS tk, '
      '$column AS v FROM results '
      "WHERE $column IS NOT NULL AND TRIM($column) <> '' "
      'AND ($_codeKey, $_titleKey) IN (VALUES $placeholders)',
      [for (final key in keys) ...[key.$1, key.$2]],
    );
    final out = <(String, String), List<String>>{};
    for (final row in rows) {
      final key = (row['ck']?.toString() ?? '', row['tk']?.toString() ?? '');
      (out[key] ??= []).add(row['v']?.toString() ?? '');
    }
    return out;
  }

  @override
  Future<DeadlinkWriteOutcome> applyWrites(
    DatabaseExecutor txn, {
    required Set<String> deadUrls,
    required Map<String, List<RefillLine>> refills,
    required Set<String> linelessWorkKeys,
    Map<String, Map<String, Object?>> refillSeeds = const {},
  }) async {
    var deletedLinks = 0;
    var deletedRows = 0;
    if (deadUrls.isNotEmpty) {
      var lastRowId = 0;
      while (true) {
        final rows = await txn.rawQuery(
          'SELECT rowid AS __rid, video_url AS __v, '
          'magnet_list AS __m FROM results '
          "WHERE video_url IS NOT NULL AND TRIM(video_url) <> '' "
          'AND rowid > ? ORDER BY rowid LIMIT 2000',
          [lastRowId],
        );
        if (rows.isEmpty) break;
        for (final row in rows) {
          final rid = (row['__rid'] as num?)?.toInt();
          if (rid == null) continue;
          lastRowId = rid;
          final value = (row['__v']?.toString() ?? '').trim();
          if (!deadUrls.contains(value)) continue;
          final magnets = parseCrawlerMagnetList(row['__m']?.toString());
          if (magnets.isNotEmpty) {
            // 行里有磁力：磁力不在删除范围，只清播放列，
            // 行留下（作品靠磁力还找得回来）。
            await txn.rawUpdate(
              "UPDATE results SET video_url = '' WHERE rowid = ?",
              [rid],
            );
          } else {
            await txn.rawDelete('DELETE FROM results WHERE rowid = ?', [rid]);
            deletedRows++;
          }
          deletedLinks++;
        }
        if (rows.length < 2000) break;
      }
    }
    var refilledLinks = 0;
    final refilledKeys = <String>{};
    // 回补落行只用库里真有的列（不同批次的成果库列集合
    // 可能略有出入），种子取代表行原值。
    final available = _fingerprint.columnsOf('results');
    const insertable = [
      'url',
      'title',
      'clean_title',
      'fanhao',
      'main_cate',
      'sub_cate',
      'magnet_list',
      'video_url',
      'is_youma',
      'time',
    ];
    final columns = [
      for (final column in insertable)
        if (available.contains(column)) column,
    ];
    if (columns.contains('video_url')) {
      for (final entry in refills.entries) {
        final seed = refillSeeds[entry.key];
        if (seed == null) continue;
        for (final line in entry.value) {
          final values = <Object?>[
            for (final column in columns)
              if (column == 'video_url')
                line.url
              else if (column == 'magnet_list')
                '[]'
              else
                seed[column],
          ];
          await txn.rawInsert(
            'INSERT INTO results (${columns.join(', ')}) '
            'VALUES (${[for (final _ in columns) '?'].join(', ')})',
            values,
          );
          refilledLinks++;
        }
        if (entry.value.isNotEmpty) refilledKeys.add(entry.key);
      }
    }
    return DeadlinkWriteOutcome(
      deletedLinksByColumn: {'results.video_url': deletedLinks},
      deletedRows: deletedRows,
      refilledLinks: refilledLinks,
      refilledWorkKeys: refilledKeys,
    );
  }
}

// —— 丽影库族（videos 六列）落法 ——

/// 丽影族：vod_play_url 是打包串。删除落法：按集段删
/// 死段（原文段粒度保留活段原样），删空的行先留着等回
/// 补；回补落法：整字段回填打包串（每条回补线自成一路
/// $$$）；收尾：回补后仍空的行整行删（在此计数「无可
/// 用线路作品」消失数＝deletedRows）。
class LiyingDeadlinkHandler implements DeadlinkFormatHandler {
  LiyingDeadlinkHandler(ForeignDbFingerprint fingerprint);

  @override
  String get formatName => '丽影库族（苹果CMS六列）';

  static const _batchSize = 2000;

  @override
  Future<void> scanWorks(
    Database db,
    Future<void> Function(DeadlinkWorkLinks work) onWork,
  ) async {
    var lastRowId = 0;
    while (true) {
      final rows = await db.rawQuery(
        'SELECT rowid AS __rid, vod_id, vod_name, vod_play_url '
        'FROM videos WHERE rowid > ? ORDER BY rowid LIMIT ?',
        [lastRowId, _batchSize],
      );
      if (rows.isEmpty) return;
      for (final row in rows) {
        final rid = (row['__rid'] as num?)?.toInt();
        if (rid == null) continue;
        lastRowId = rid;
        final field = (row['vod_play_url']?.toString() ?? '').trim();
        await onWork(
          DeadlinkWorkLinks(
            workKey: '$rid',
            code: (row['vod_id']?.toString() ?? '').trim(),
            title: (row['vod_name']?.toString() ?? '').trim(),
            playUrls: parseLiyingPlayUrls(field),
            hasMagnet: false,
            seed: {'rowid': rid},
          ),
        );
      }
      if (rows.length < _batchSize) return;
    }
  }

  /// 从打包串里剔掉死链段：段粒度原文保留（集名/分隔符
  /// 原样），只丢 URL 命中的段；整路（$$$）丢空就整路
  /// 丢。回（新串, 剔掉的死链条数）；没动回 null。
  static (String, int)? stripDeadSegments(String field, Set<String> deadUrls) {
    var removed = 0;
    final keptSources = <String>[];
    for (final source in field.split(r'$$$')) {
      final keptSegments = <String>[];
      for (final segment in source.split('#')) {
        final url = _segmentUrl(segment);
        if (url != null && deadUrls.contains(url)) {
          removed++;
          continue;
        }
        keptSegments.add(segment);
      }
      if (keptSegments.isNotEmpty) keptSources.add(keptSegments.join('#'));
    }
    if (removed == 0) return null;
    return (keptSources.join(r'$$$'), removed);
  }

  /// 一段的 URL： 「名$址」取 $ 后，「裸址」取整段；非
  /// http(s) 段回 null（不探不删、原文保留）。
  static String? _segmentUrl(String segment) {
    var url = segment.trim();
    if (url.isEmpty) return null;
    final dollar = url.indexOf(r'$');
    if (dollar >= 0) url = url.substring(dollar + 1).trim();
    if (url.startsWith('http://') || url.startsWith('https://')) return url;
    return null;
  }

  /// 回补线打包：每条自成一路（$$$ 分隔），集名统一
  /// 「正片」（与适配器拆集口径相容，读回来是多条活线）。
  static String packRefillField(List<RefillLine> lines) =>
      [for (final line in lines) '正片\$${line.url}'].join(r'$$$');

  @override
  Future<DeadlinkWriteOutcome> applyWrites(
    DatabaseExecutor txn, {
    required Set<String> deadUrls,
    required Map<String, List<RefillLine>> refills,
    required Set<String> linelessWorkKeys,
    Map<String, Map<String, Object?>> refillSeeds = const {},
  }) async {
    var deletedLinks = 0;
    var deletedRows = 0;
    var refilledLinks = 0;
    final refilledKeys = <String>{};
    var lastRowId = 0;
    while (true) {
      final rows = await txn.rawQuery(
        'SELECT rowid AS __rid, vod_play_url AS __v FROM videos '
        'WHERE rowid > ? ORDER BY rowid LIMIT ?',
        [lastRowId, _batchSize],
      );
      if (rows.isEmpty) break;
      for (final row in rows) {
        final rid = (row['__rid'] as num?)?.toInt();
        if (rid == null) continue;
        lastRowId = rid;
        final workKey = '$rid';
        final field = (row['__v']?.toString() ?? '').trim();
        if (field.isEmpty) {
          // 本来就没有播放串的行不在本功能范围（不是死链
          // 删空的），不收尾它。
          continue;
        }
        final stripped = stripDeadSegments(field, deadUrls);
        if (stripped == null) continue;
        deletedLinks += stripped.$2;
        final rest = stripped.$1.trim();
        if (rest.isNotEmpty) {
          await txn.rawUpdate(
            'UPDATE videos SET vod_play_url = ? WHERE rowid = ?',
            [rest, rid],
          );
          continue;
        }
        // 删空了：先看回补，回补没接住才整行删（收尾）。
        final refill = refills[workKey];
        if (refill != null && refill.isNotEmpty) {
          await txn.rawUpdate(
            'UPDATE videos SET vod_play_url = ? WHERE rowid = ?',
            [packRefillField(refill), rid],
          );
          refilledLinks += refill.length;
          refilledKeys.add(workKey);
        } else {
          await txn.rawDelete('DELETE FROM videos WHERE rowid = ?', [rid]);
          deletedRows++;
        }
      }
      if (rows.length < _batchSize) break;
    }
    return DeadlinkWriteOutcome(
      deletedLinksByColumn: {'videos.vod_play_url': deletedLinks},
      deletedRows: deletedRows,
      refilledLinks: refilledLinks,
      refilledWorkKeys: refilledKeys,
    );
  }
}

// —— 自家格式落法 ——

/// 自家格式（女优库 videos+actresses / 合并库
/// schema_meta）：播放地址以 video_play_urls 表为准，
/// videos.m3u8_url、videos.vod_play_url 兜底。删除落
/// 法：地址表删死行；m3u8_url 命中死链清空；vod_play_
/// url 打包串按段删（同丽影落法）。作品行本身永不删
/// （那是作品，不是链接）。回补落法：有地址表就补行
/// （play_from 记来源站名）；没地址表且 m3u8_url 空时
/// 写 m3u8_url（只写第一条）。
class OwnDeadlinkHandler implements DeadlinkFormatHandler {
  OwnDeadlinkHandler(this._fingerprint);

  final ForeignDbFingerprint _fingerprint;

  @override
  String get formatName => '自家格式库';

  static const _batchSize = 1000;

  /// 站点库（station_meta）不碰：那是站源库、不是演员
  /// 库作品库，本功能明示不支持。
  static bool matchesFingerprint(ForeignDbFingerprint fingerprint) {
    if (fingerprint.hasTable('station_meta')) return false;
    final own =
        (fingerprint.hasTable('videos') &&
            fingerprint.hasTable('actresses')) ||
        fingerprint.hasTable('schema_meta');
    if (!own) return false;
    return fingerprint.columnsOf('videos').contains('vod_id');
  }

  bool get _hasPlayTable => _fingerprint.hasTable('video_play_urls');

  @override
  Future<void> scanWorks(
    Database db,
    Future<void> Function(DeadlinkWorkLinks work) onWork,
  ) async {
    var lastRowId = 0;
    while (true) {
      final rows = await db.rawQuery(
        'SELECT rowid AS __rid, vod_id, title, m3u8_url, '
        'vod_play_url FROM videos WHERE rowid > ? '
        'ORDER BY rowid LIMIT ?',
        [lastRowId, _batchSize],
      );
      if (rows.isEmpty) return;
      final ids = [
        for (final row in rows) row['vod_id']?.toString() ?? '',
      ];
      final tableUrls = _hasPlayTable
          ? await _playTableUrls(db, ids)
          : const <String, List<String>>{};
      for (final row in rows) {
        final rid = (row['__rid'] as num?)?.toInt();
        if (rid == null) continue;
        lastRowId = rid;
        final vodId = row['vod_id']?.toString() ?? '';
        final urls = <String>[];
        final seen = <String>{};
        var hasMagnet = false;
        void add(String raw) {
          final url = raw.trim();
          if (url.isEmpty) return;
          if (url.toLowerCase().startsWith('magnet:')) {
            hasMagnet = true;
            return;
          }
          if ((url.startsWith('http://') || url.startsWith('https://')) &&
              seen.add(url)) {
            urls.add(url);
          }
        }

        for (final url in tableUrls[vodId] ?? const <String>[]) {
          add(url);
        }
        add(row['m3u8_url']?.toString() ?? '');
        for (final url in parseLiyingPlayUrls(
          row['vod_play_url']?.toString(),
        )) {
          add(url);
        }
        await onWork(
          DeadlinkWorkLinks(
            workKey: vodId,
            code: vodId.trim(),
            title: (row['title']?.toString() ?? '').trim(),
            playUrls: urls,
            hasMagnet: hasMagnet,
            seed: {'vod_id': vodId},
          ),
        );
      }
      if (rows.length < _batchSize) return;
    }
  }

  Future<Map<String, List<String>>> _playTableUrls(
    Database db,
    List<String> vodIds,
  ) async {
    final ids = vodIds.where((id) => id.isNotEmpty).toList();
    if (ids.isEmpty) return const {};
    final placeholders = [for (final _ in ids) '?'].join(', ');
    final rows = await db.rawQuery(
      'SELECT vod_id, play_url FROM video_play_urls '
      'WHERE vod_id IN ($placeholders) ORDER BY rowid',
      ids,
    );
    final out = <String, List<String>>{};
    for (final row in rows) {
      (out[row['vod_id']?.toString() ?? ''] ??= []).add(
        row['play_url']?.toString() ?? '',
      );
    }
    return out;
  }

  @override
  Future<DeadlinkWriteOutcome> applyWrites(
    DatabaseExecutor txn, {
    required Set<String> deadUrls,
    required Map<String, List<RefillLine>> refills,
    required Set<String> linelessWorkKeys,
    Map<String, Map<String, Object?>> refillSeeds = const {},
  }) async {
    final byColumn = <String, int>{};
    void bump(String column, int n) {
      if (n > 0) byColumn[column] = (byColumn[column] ?? 0) + n;
    }

    if (deadUrls.isNotEmpty) {
      if (_hasPlayTable) {
        var lastRowId = 0;
        while (true) {
          final rows = await txn.rawQuery(
            'SELECT rowid AS __rid, play_url AS __v '
            'FROM video_play_urls WHERE rowid > ? '
            'ORDER BY rowid LIMIT ?',
            [lastRowId, _batchSize],
          );
          if (rows.isEmpty) break;
          for (final row in rows) {
            final rid = (row['__rid'] as num?)?.toInt();
            if (rid == null) continue;
            lastRowId = rid;
            final value = (row['__v']?.toString() ?? '').trim();
            if (!deadUrls.contains(value)) continue;
            await txn.rawDelete(
              'DELETE FROM video_play_urls WHERE rowid = ?',
              [rid],
            );
            bump('video_play_urls.play_url', 1);
          }
          if (rows.length < _batchSize) break;
        }
      }
      var lastRowId = 0;
      while (true) {
        final rows = await txn.rawQuery(
          'SELECT rowid AS __rid, m3u8_url AS __m, '
          'vod_play_url AS __v FROM videos WHERE rowid > ? '
          'ORDER BY rowid LIMIT ?',
          [lastRowId, _batchSize],
        );
        if (rows.isEmpty) break;
        for (final row in rows) {
          final rid = (row['__rid'] as num?)?.toInt();
          if (rid == null) continue;
          lastRowId = rid;
          final m3u8 = (row['__m']?.toString() ?? '').trim();
          if (m3u8.isNotEmpty && deadUrls.contains(m3u8)) {
            await txn.rawUpdate(
              "UPDATE videos SET m3u8_url = '' WHERE rowid = ?",
              [rid],
            );
            bump('videos.m3u8_url', 1);
          }
          final field = (row['__v']?.toString() ?? '').trim();
          if (field.isNotEmpty) {
            final stripped = LiyingDeadlinkHandler.stripDeadSegments(
              field,
              deadUrls,
            );
            if (stripped != null) {
              await txn.rawUpdate(
                'UPDATE videos SET vod_play_url = ? WHERE rowid = ?',
                [stripped.$1, rid],
              );
              bump('videos.vod_play_url', stripped.$2);
            }
          }
        }
        if (rows.length < _batchSize) break;
      }
    }
    var refilledLinks = 0;
    final refilledKeys = <String>{};
    for (final entry in refills.entries) {
      if (entry.value.isEmpty) continue;
      final vodId = entry.key;
      if (_hasPlayTable) {
        for (final line in entry.value) {
          await txn.rawInsert(
            'INSERT INTO video_play_urls (vod_id, play_url, '
            'play_from) VALUES (?, ?, ?)',
            [vodId, line.url, line.source],
          );
          refilledLinks++;
        }
        refilledKeys.add(vodId);
      } else {
        // 没地址表：只在 m3u8_url 空着时写第一条，不覆盖
        // 还活着的兜底线。
        final changed = await txn.rawUpdate(
          "UPDATE videos SET m3u8_url = ? WHERE vod_id = ? "
          "AND (m3u8_url IS NULL OR TRIM(m3u8_url) = '')",
          [entry.value.first.url, vodId],
        );
        if (changed > 0) {
          refilledLinks++;
          refilledKeys.add(vodId);
        }
      }
    }
    return DeadlinkWriteOutcome(
      deletedLinksByColumn: byColumn,
      deletedRows: 0,
      refilledLinks: refilledLinks,
      refilledWorkKeys: refilledKeys,
    );
  }
}

// —— 回补取线（在线补线链的批量面） ——

/// 按番号取回补候选线（接缝：测试注入假源；生产用
/// [CrossSiteRefillSource]）。候选只是「站上搜到的线」，
/// 编排层还要逐条探活验过才落库。
abstract class DeadlinkRefillSource {
  Future<List<RefillLine>> fetchByCode(String code);
}

/// 没有在线源可用时的空源（回补全数记补不到，不假造）。
class UnavailableRefillSource implements DeadlinkRefillSource {
  const UnavailableRefillSource();

  @override
  Future<List<RefillLine>> fetchByCode(String code) async => const [];
}

/// 在线补线链回补源：与演员库详情页同一套——计划由
/// LocalStore 可见站现算（planCrossSiteRows），探活走
/// CrossSiteProbeService（searchAcross＋detail），取址
/// 走 repository.resolve。批量场景的两点收窄（口径差
/// 异在此明示）：只探非懒查的快源（慢站/盾站不占批量
/// 名额）；单站超时与总预算比详情页短（15s/30s/30s——
/// 详情页是单片等待、批量是整库长跑，预算必须有界）。
class CrossSiteRefillSource implements DeadlinkRefillSource {
  CrossSiteRefillSource({required this.repository, this.service});

  final AppRepository repository;

  /// 探活服务（测试注入；默认按批量预算现造）。
  final CrossSiteProbeService? service;

  @override
  Future<List<RefillLine>> fetchByCode(String code) async {
    List<CrossSiteRowPlan> plans;
    try {
      final store = LocalStore.instance;
      plans = planCrossSiteRows(
        sites: store.visibleSources,
        siteVisible: store.siteVisible,
      );
    } catch (_) {
      return const [];
    }
    final targets = [
      for (final plan in plans)
        if (plan.siteId != null && !plan.provider.lazy) plan,
    ];
    if (targets.isEmpty) return const [];
    final probe = service ??
        CrossSiteProbeService(
          repository: repository,
          perSiteTimeout: const Duration(seconds: 15),
          slowTimeout: const Duration(seconds: 30),
          eagerBudget: const Duration(seconds: 30),
          concurrency: 4,
        );
    final found = <(CrossSiteVersion, CrossSiteLine, String)>[];
    await probe.probePlans(
      targets,
      code,
      onResult: (result) {
        if (result.status != CrossSiteProbeStatus.found) return;
        for (final version in result.versions) {
          for (final line in version.lines) {
            found.add((version, line, result.provider.name));
          }
        }
      },
    );
    final out = <RefillLine>[];
    final seen = <String>{};
    for (final (version, line, sourceName) in found.take(8)) {
      final episodes = version.detail.episodes;
      if (line.episodeIndex < 0 || line.episodeIndex >= episodes.length) {
        continue;
      }
      try {
        final plan = await repository.resolve(
          version.detail.drama,
          episodes[line.episodeIndex],
        );
        final url = plan.url.trim();
        if (url.isEmpty) continue;
        if (!url.startsWith('http://') && !url.startsWith('https://')) {
          continue;
        }
        if (seen.add(url)) out.add(RefillLine(url: url, source: sourceName));
      } catch (_) {
        // 这一条解不出址，换下一条，不拖垮整部作品。
      }
    }
    return out;
  }
}

// —— 报告与进度 ——

/// 一次检测的进度（界面实时展示）。
class DeadlinkProgress {
  const DeadlinkProgress({
    required this.phase,
    this.tested = 0,
    this.total = 0,
    this.alive = 0,
    this.dead = 0,
    this.recheck = 0,
    this.legacy = 0,
  });

  /// 阶段中文名：收集链接/检测中/补线中/写入中/完成。
  final String phase;
  final int tested;
  final int total;
  final int alive;
  final int dead;
  final int recheck;
  final int legacy;
}

/// 一次检测＋删除＋回补的完整账（界面报告与落盘记录共
/// 用一份）。
class DeadlinkReport {
  const DeadlinkReport({
    required this.dbPath,
    required this.atMs,
    required this.formatName,
    required this.totalWorks,
    required this.totalLinks,
    required this.alive,
    required this.deadCertain,
    required this.recheck,
    required this.legacyExempt,
    required this.skippedNonHttp,
    required this.deletedLinksByColumn,
    required this.deletedRows,
    required this.refillTargets,
    required this.refilledWorks,
    required this.refillFailedWorks,
    required this.refilledLines,
    required this.refillBySource,
    required this.backupPath,
    required this.cancelled,
    this.errorText = '',
  });

  final String dbPath;
  final int atMs;
  final String formatName;

  /// 扫到的作品数、去重后的播放链接总数。
  final int totalWorks;
  final int totalLinks;

  /// 判定分布（按去重链接计）：活/确定死/待复检/老域名
  /// 豁免/不探（磁力与非 http 值，按出现作品计一行一值
  /// 的口径见编排层注释）。
  final int alive;
  final int deadCertain;
  final int recheck;
  final int legacyExempt;
  final int skippedNonHttp;

  /// 删除账：按「表.列」的链接条数＋整行删除数。
  final Map<String, int> deletedLinksByColumn;
  final int deletedRows;

  /// 回补账：待补作品/补成作品/补不到作品/落库线数/按
  /// 来源站分布（线数口径）。
  final int refillTargets;
  final int refilledWorks;
  final int refillFailedWorks;
  final int refilledLines;
  final Map<String, int> refillBySource;

  /// 整库备份路径；没动库（零删除零回补/被取消/出错）
  /// 时为 null。
  final String? backupPath;

  final bool cancelled;

  /// 失败时的中文原因（成功为空）。
  final String errorText;

  int get totalDeletedLinks =>
      deletedLinksByColumn.values.fold(0, (sum, n) => sum + n);

  bool get ok => errorText.isEmpty && !cancelled;

  /// 界面一句话摘要（管理页条目行展示）。
  String get summaryZh {
    if (errorText.isNotEmpty) return '检测没跑成：$errorText';
    if (cancelled) return '检测已取消（没动库）';
    final parts = <String>[
      '活 $alive',
      '删 $totalDeletedLinks',
      '待复检 $recheck',
      if (legacyExempt > 0) '老域名可续命 $legacyExempt',
      if (refillTargets > 0) '补回 $refilledWorks/$refillTargets',
    ];
    return parts.join(' · ');
  }

  /// 完整中文报告（弹窗正文）。
  String get fullReportZh {
    final name = p.basename(dbPath);
    if (errorText.isNotEmpty) return '「$name」检测没跑成：$errorText';
    if (cancelled) return '「$name」的死链接检测已取消，没有动库。';
    final buffer = StringBuffer()
      ..writeln('「$name」（$formatName）检测完成：')
      ..writeln(
        '全库 $totalWorks 部作品、播放链接去重后 $totalLinks 条：'
        '活 $alive、确定失效 $deadCertain、待复检 $recheck'
        '${legacyExempt > 0 ? '、who\'s 老域名豁免 $legacyExempt' : ''}。',
      );
    if (totalDeletedLinks > 0 || deletedRows > 0) {
      final columns = deletedLinksByColumn.entries
          .map((e) => '${e.key} ${e.value} 条')
          .join('、');
      buffer.writeln(
        '已删除死链接 $totalDeletedLinks 条（$columns）'
        '${deletedRows > 0 ? '，其中整行删除 $deletedRows 行' : ''}。',
      );
    } else {
      buffer.writeln('没有删任何链接。');
    }
    if (refillTargets > 0) {
      buffer.writeln(
        '删后无播放线的作品 $refillTargets 部：补回 $refilledWorks 部'
        '（$refilledLines 条线），补不到 $refillFailedWorks 部。',
      );
      if (refillBySource.isNotEmpty) {
        buffer.writeln(
          '补入来源：${refillBySource.entries.map((e) => '${e.key} ${e.value} 条').join('、')}。',
        );
      }
    }
    if (legacyExempt > 0) {
      buffer.writeln(
        'who\'s 老域名（v-proxy.imgcaches.cc）的链接没有删：'
        '它能用「更换播放源码链接」一键续命，删了就没了。',
      );
    }
    if (recheck > 0) {
      buffer.writeln('待复检的链接只是这次没验实（超时/对方忙/被拦），没有删，以后重测再定。');
    }
    if (backupPath != null) {
      buffer.writeln('动库前的整库备份在：$backupPath');
    }
    return buffer.toString().trimRight();
  }

  Map<String, dynamic> toJson() => {
    'p': dbPath,
    'at': atMs,
    'fmt': formatName,
    'works': totalWorks,
    'links': totalLinks,
    'alive': alive,
    'dead': deadCertain,
    'recheck': recheck,
    'legacy': legacyExempt,
    'skipped': skippedNonHttp,
    'delCols': deletedLinksByColumn,
    'delRows': deletedRows,
    'rfT': refillTargets,
    'rfW': refilledWorks,
    'rfF': refillFailedWorks,
    'rfL': refilledLines,
    'rfSrc': refillBySource,
    'bak': backupPath,
    'cancelled': cancelled,
    'err': errorText,
  };

  factory DeadlinkReport.fromJson(Map<String, dynamic> json) {
    Map<String, int> intMap(Object? raw) => {
      if (raw is Map)
        for (final entry in raw.entries)
          entry.key.toString(): (entry.value as num?)?.toInt() ?? 0,
    };
    return DeadlinkReport(
      dbPath: (json['p'] as String?) ?? '',
      atMs: (json['at'] as num?)?.toInt() ?? 0,
      formatName: (json['fmt'] as String?) ?? '',
      totalWorks: (json['works'] as num?)?.toInt() ?? 0,
      totalLinks: (json['links'] as num?)?.toInt() ?? 0,
      alive: (json['alive'] as num?)?.toInt() ?? 0,
      deadCertain: (json['dead'] as num?)?.toInt() ?? 0,
      recheck: (json['recheck'] as num?)?.toInt() ?? 0,
      legacyExempt: (json['legacy'] as num?)?.toInt() ?? 0,
      skippedNonHttp: (json['skipped'] as num?)?.toInt() ?? 0,
      deletedLinksByColumn: intMap(json['delCols']),
      deletedRows: (json['delRows'] as num?)?.toInt() ?? 0,
      refillTargets: (json['rfT'] as num?)?.toInt() ?? 0,
      refilledWorks: (json['rfW'] as num?)?.toInt() ?? 0,
      refillFailedWorks: (json['rfF'] as num?)?.toInt() ?? 0,
      refilledLines: (json['rfL'] as num?)?.toInt() ?? 0,
      refillBySource: intMap(json['rfSrc']),
      backupPath: json['bak'] as String?,
      cancelled: json['cancelled'] == true,
      errorText: (json['err'] as String?) ?? '',
    );
  }
}

// —— 编排服务 ——

/// 开库接缝（测试注入真 SQLite 假件；生产走 sqflite）。
typedef DeadlinkDbOpener = Future<Database> Function(
  String path, {
  required bool readOnly,
});

Future<Database> _defaultDeadlinkOpener(
  String path, {
  required bool readOnly,
}) => openDatabase(path, readOnly: readOnly, singleInstance: false);

/// 同 host 起始间隔限速：同步预订开始时刻（无 await，
/// 单 isolate 天然原子），等到点再发。
class _PerHostThrottle {
  _PerHostThrottle(this.interval);

  final Duration interval;
  final Map<String, DateTime> _nextFree = {};

  Future<void> waitTurn(String host) async {
    final now = DateTime.now();
    final free = _nextFree[host];
    final start = (free != null && free.isAfter(now)) ? free : now;
    _nextFree[host] = start.add(interval);
    final delay = start.difference(now);
    if (delay > Duration.zero) await Future<void>.delayed(delay);
  }
}

/// 检测＋删除＋回补编排（见文件头五段流程）。
class DeadlinkPurgeService {
  DeadlinkPurgeService({
    DeadlinkProber? prober,
    DeadlinkRefillSource? refillSource,
    DeadlinkDbOpener? opener,
    this.concurrency = 6,
    this.hostMinInterval = const Duration(milliseconds: 200),
    this.maxRefillLinesPerWork = 2,
    this.maxRefillCandidatesPerWork = 6,
  }) : prober = prober ?? defaultDeadlinkProbe,
       refillSource = refillSource ?? const UnavailableRefillSource(),
       opener = opener ?? _defaultDeadlinkOpener;

  final DeadlinkProber prober;
  final DeadlinkRefillSource refillSource;
  final DeadlinkDbOpener opener;
  final int concurrency;
  final Duration hostMinInterval;

  /// 每部作品最多落几条回补线（一条活线即达标，留一条
  /// 冗余封顶 2 条，不把原库塞成多线库）。
  final int maxRefillLinesPerWork;

  /// 每部作品最多验几条候选（候选按来源优先序来，验过
  /// 即收，验满即止）。
  final int maxRefillCandidatesPerWork;

  /// 跑一次完整流程。取消（[isCancelled] 回 true）只停
  /// 在写入之前：没进写入段就绝不动库。
  Future<DeadlinkReport> run(
    String dbPath, {
    void Function(DeadlinkProgress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final atMs = DateTime.now().millisecondsSinceEpoch;
    DeadlinkReport fail(String error) => DeadlinkReport(
      dbPath: dbPath,
      atMs: atMs,
      formatName: '',
      totalWorks: 0,
      totalLinks: 0,
      alive: 0,
      deadCertain: 0,
      recheck: 0,
      legacyExempt: 0,
      skippedNonHttp: 0,
      deletedLinksByColumn: const {},
      deletedRows: 0,
      refillTargets: 0,
      refilledWorks: 0,
      refillFailedWorks: 0,
      refilledLines: 0,
      refillBySource: const {},
      backupPath: null,
      cancelled: false,
      errorText: error,
    );
    if (!await File(dbPath).exists()) return fail('文件找不到了');
    bool cancelled() => isCancelled?.call() ?? false;

    // —— 第 1 段：收集（只读开库、指纹选格式、流式扫） ——
    Database? db;
    try {
      db = await opener(dbPath, readOnly: true);
    } catch (_) {
      return fail('这个文件打不开');
    }
    try {
      final fingerprint = await ForeignDbFingerprint.read(db);
      final handler = deadlinkHandlerFor(fingerprint);
      if (handler == null) {
        return fail(
          '这个库的格式暂时不支持死链接检测'
          '（只支持自家格式库、爬虫成果库、丽影族库）',
        );
      }
      onProgress?.call(const DeadlinkProgress(phase: '收集链接'));
      final uniqueLinks = <String>{};
      final legacyLinks = <String>{};
      var skippedNonHttp = 0;
      var totalWorks = 0;
      await handler.scanWorks(db, (work) async {
        totalWorks++;
        if (work.hasMagnet) skippedNonHttp++;
        for (final url in work.playUrls) {
          if (isLegacyWhosLink(url)) {
            legacyLinks.add(url);
          } else {
            uniqueLinks.add(url);
          }
        }
      });
      final probeTargets = uniqueLinks.toList();

      // —— 第 2 段：检测（并发＋同 host 限速） ——
      var tested = 0;
      var alive = 0;
      var recheck = 0;
      final deadUrls = <String>{};
      final throttle = _PerHostThrottle(hostMinInterval);
      var nextIndex = 0;
      Future<void> probeWorker() async {
        while (true) {
          if (cancelled()) return;
          if (nextIndex >= probeTargets.length) return;
          final url = probeTargets[nextIndex++];
          await throttle.waitTurn(deadlinkHostOf(url));
          if (cancelled()) return;
          final outcome = await prober(url);
          tested++;
          switch (outcome.verdict) {
            case LinkVerdict.alive:
              alive++;
            case LinkVerdict.deadCertain:
              deadUrls.add(url);
            case LinkVerdict.recheck:
            case LinkVerdict.skipped:
              // skipped 在探针层只会来自非 http 值（收集段
              // 已滤），兜底按待复检计，永不删。
              recheck++;
            case LinkVerdict.legacyExempt:
              recheck++;
          }
          onProgress?.call(
            DeadlinkProgress(
              phase: '检测中',
              tested: tested,
              total: probeTargets.length,
              alive: alive,
              dead: deadUrls.length,
              recheck: recheck,
              legacy: legacyLinks.length,
            ),
          );
        }
      }

      final workerCount = probeTargets.isEmpty
          ? 0
          : (concurrency < probeTargets.length
                ? concurrency
                : probeTargets.length);
      if (workerCount > 0) {
        await Future.wait([
          for (var i = 0; i < workerCount; i++) probeWorker(),
        ]);
      }
      if (cancelled()) {
        return _cancelledReport(
          dbPath: dbPath,
          atMs: atMs,
          formatName: handler.formatName,
          totalWorks: totalWorks,
          totalLinks: probeTargets.length + legacyLinks.length,
          alive: alive,
          dead: deadUrls.length,
          recheck: recheck,
          legacy: legacyLinks.length,
          skippedNonHttp: skippedNonHttp,
        );
      }

      // —— 第 3 段：算无链作品（重扫一遍，按死链集合推算） ——
      final lineless = <DeadlinkWorkLinks>[];
      if (deadUrls.isNotEmpty) {
        await handler.scanWorks(db, (work) async {
          if (work.playUrls.isEmpty) return;
          var deletedHere = 0;
          var remaining = 0;
          for (final url in work.playUrls) {
            if (deadUrls.contains(url)) {
              deletedHere++;
            } else {
              remaining++;
            }
          }
          if (deletedHere > 0 && remaining == 0) lineless.add(work);
        });
      }
      await db.close();
      db = null;

      // —— 第 4 段：回补取线（候选逐条探活验过才收） ——
      final refills = <String, List<RefillLine>>{};
      final refillBySource = <String, int>{};
      var refillFailed = 0;
      if (lineless.isNotEmpty) {
        onProgress?.call(
          DeadlinkProgress(
            phase: '补线中',
            tested: 0,
            total: lineless.length,
            alive: alive,
            dead: deadUrls.length,
            recheck: recheck,
            legacy: legacyLinks.length,
          ),
        );
        var refillDone = 0;
        for (final work in lineless) {
          if (cancelled()) break;
          refillDone++;
          onProgress?.call(
            DeadlinkProgress(
              phase: '补线中',
              tested: refillDone,
              total: lineless.length,
              alive: alive,
              dead: deadUrls.length,
              recheck: recheck,
              legacy: legacyLinks.length,
            ),
          );
          if (work.code.isEmpty) {
            refillFailed++;
            continue;
          }
          List<RefillLine> candidates;
          try {
            candidates = await refillSource.fetchByCode(work.code);
          } catch (_) {
            candidates = const [];
          }
          final accepted = <RefillLine>[];
          final seenCandidate = <String>{};
          for (final candidate in candidates) {
            if (accepted.length >= maxRefillLinesPerWork) break;
            if (seenCandidate.length >= maxRefillCandidatesPerWork) break;
            final url = candidate.url.trim();
            if (url.isEmpty || !seenCandidate.add(url)) continue;
            if (deadUrls.contains(url) || isLegacyWhosLink(url)) continue;
            final outcome = await prober(url);
            if (outcome.verdict != LinkVerdict.alive) continue;
            accepted.add(RefillLine(url: url, source: candidate.source));
            refillBySource[candidate.source] =
                (refillBySource[candidate.source] ?? 0) + 1;
          }
          if (accepted.isEmpty) {
            refillFailed++;
          } else {
            refills[work.workKey] = accepted;
          }
        }
      }
      if (cancelled()) {
        return _cancelledReport(
          dbPath: dbPath,
          atMs: atMs,
          formatName: handler.formatName,
          totalWorks: totalWorks,
          totalLinks: probeTargets.length + legacyLinks.length,
          alive: alive,
          dead: deadUrls.length,
          recheck: recheck,
          legacy: legacyLinks.length,
          skippedNonHttp: skippedNonHttp,
        );
      }

      // —— 第 5 段：写入（先备份、单事务删＋补） ——
      DeadlinkWriteOutcome? outcome;
      String? backupPath;
      if (deadUrls.isNotEmpty || refills.isNotEmpty) {
        onProgress?.call(
          DeadlinkProgress(
            phase: '写入中',
            tested: probeTargets.length,
            total: probeTargets.length,
            alive: alive,
            dead: deadUrls.length,
            recheck: recheck,
            legacy: legacyLinks.length,
          ),
        );
        backupPath = await ActressDbLinkRewriter.backupLibraryFile(dbPath);
        final writeDb = await opener(dbPath, readOnly: false);
        try {
          await writeDb.execute('PRAGMA busy_timeout = 5000');
          outcome = await writeDb.transaction(
            (txn) => handler.applyWrites(
              txn,
              deadUrls: deadUrls,
              refills: refills,
              linelessWorkKeys: {for (final work in lineless) work.workKey},
              refillSeeds: {
                for (final work in lineless) work.workKey: work.seed,
              },
            ),
          );
        } finally {
          await writeDb.close();
        }
      }
      onProgress?.call(
        DeadlinkProgress(
          phase: '完成',
          tested: probeTargets.length,
          total: probeTargets.length,
          alive: alive,
          dead: deadUrls.length,
          recheck: recheck,
          legacy: legacyLinks.length,
        ),
      );
      return DeadlinkReport(
        dbPath: dbPath,
        atMs: atMs,
        formatName: handler.formatName,
        totalWorks: totalWorks,
        totalLinks: probeTargets.length + legacyLinks.length,
        alive: alive,
        deadCertain: deadUrls.length,
        recheck: recheck,
        legacyExempt: legacyLinks.length,
        skippedNonHttp: skippedNonHttp,
        deletedLinksByColumn: outcome?.deletedLinksByColumn ?? const {},
        deletedRows: outcome?.deletedRows ?? 0,
        refillTargets: lineless.length,
        refilledWorks: outcome?.refilledWorkKeys.length ?? 0,
        refillFailedWorks: refillFailed,
        refilledLines: outcome?.refilledLinks ?? 0,
        refillBySource: refillBySource,
        backupPath: backupPath,
        cancelled: false,
      );
    } catch (_) {
      // 异常原文可能带英文 SQL 细节，不上界面：统一中文
      // 说明（库在事务里，写失败已全回滚、备份还在）。
      return fail('检测过程中出错了，库没有改动（备份文件保留着）');
    } finally {
      await db?.close().catchError((_) {});
    }
  }

  DeadlinkReport _cancelledReport({
    required String dbPath,
    required int atMs,
    required String formatName,
    required int totalWorks,
    required int totalLinks,
    required int alive,
    required int dead,
    required int recheck,
    required int legacy,
    required int skippedNonHttp,
  }) => DeadlinkReport(
    dbPath: dbPath,
    atMs: atMs,
    formatName: formatName,
    totalWorks: totalWorks,
    totalLinks: totalLinks,
    alive: alive,
    deadCertain: dead,
    recheck: recheck,
    legacyExempt: legacy,
    skippedNonHttp: skippedNonHttp,
    deletedLinksByColumn: const {},
    deletedRows: 0,
    refillTargets: 0,
    refilledWorks: 0,
    refillFailedWorks: 0,
    refilledLines: 0,
    refillBySource: const {},
    backupPath: null,
    cancelled: true,
  );
}

// —— 上次结果存储 ——

/// 每个库上次检测结果的小存储（JSON 落应用私有目录，
/// 与挂载登记同路数）：回到管理页条目上还看得见时间与
/// 三数。落不下不挡功能。
class DeadlinkCheckStore {
  DeadlinkCheckStore({Future<Directory> Function()? directoryResolver})
    : _directoryResolver = directoryResolver ?? _defaultDirectory;

  static final DeadlinkCheckStore instance = DeadlinkCheckStore();

  static Future<Directory> _defaultDirectory() =>
      getApplicationDocumentsDirectory();

  final Future<Directory> Function() _directoryResolver;

  Map<String, DeadlinkReport>? _cache;

  Future<File> _file() async {
    final dir = await _directoryResolver();
    return File(p.join(dir.path, 'deadlink_check_results.json'));
  }

  Future<Map<String, DeadlinkReport>> readAll() async {
    final cached = _cache;
    if (cached != null) return cached;
    var out = <String, DeadlinkReport>{};
    try {
      final file = await _file();
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map<String, dynamic>) {
          out = {
            for (final entry in decoded.entries)
              if (entry.value is Map<String, dynamic>)
                entry.key: DeadlinkReport.fromJson(
                  entry.value as Map<String, dynamic>,
                ),
          };
        }
      }
    } catch (_) {
      out = <String, DeadlinkReport>{};
    }
    _cache = out;
    return out;
  }

  Future<DeadlinkReport?> read(String dbPath) async =>
      (await readAll())[dbPath];

  Future<void> save(DeadlinkReport report) async {
    final all = await readAll();
    all[report.dbPath] = report;
    _cache = all;
    try {
      final file = await _file();
      await file.writeAsString(
        jsonEncode({for (final e in all.entries) e.key: e.value.toJson()}),
      );
    } catch (_) {
      // 落不下不挡功能：本次会话内缓存仍有效。
    }
  }
}

// —— 后台检测中心（挂载自动跑＋管理页进度共用） ——

/// 一次检测会话：进度/运行态用 ValueNotifier 暴露给管
/// 理页条目；取消只置旗，编排层在写入前收手。
class DeadlinkCheckSession {
  DeadlinkCheckSession._(this.path);

  final String path;
  final ValueNotifier<DeadlinkProgress?> progress = ValueNotifier(null);
  final ValueNotifier<bool> running = ValueNotifier(false);
  Future<DeadlinkReport>? future;
  bool _cancelRequested = false;

  bool get cancelRequested => _cancelRequested;

  void cancel() => _cancelRequested = true;
}

/// 后台检测中心：同一库同时只跑一份；挂载成功后的自动
/// 检测与管理页手动检测都从这里起。跑完把报告存进
/// [DeadlinkCheckStore]。
class DeadlinkCheckCenter {
  DeadlinkCheckCenter({
    DeadlinkPurgeService Function(AppRepository? repository)? serviceFactory,
    DeadlinkCheckStore? store,
  }) : _serviceFactory = serviceFactory,
       _store = store ?? DeadlinkCheckStore.instance;

  static final DeadlinkCheckCenter instance = DeadlinkCheckCenter();

  final DeadlinkPurgeService Function(AppRepository? repository)?
  _serviceFactory;
  final DeadlinkCheckStore _store;
  final Map<String, DeadlinkCheckSession> _sessions = {};

  /// 结果存储（管理页读上次结果用，与跑检测时存的同一份）。
  DeadlinkCheckStore get store => _store;

  /// 会话表版本号：每次起新会话 +1，界面据此重新挂监听
  /// （挂载自动检测的会话不是界面起的，界面要能跟上）。
  final ValueNotifier<int> sessionsVersion = ValueNotifier(0);

  DeadlinkCheckSession? sessionFor(String path) => _sessions[path];

  DeadlinkPurgeService _buildService(AppRepository? repository) {
    final factory = _serviceFactory;
    if (factory != null) return factory(repository);
    return DeadlinkPurgeService(
      refillSource: repository == null
          ? const UnavailableRefillSource()
          : CrossSiteRefillSource(repository: repository),
    );
  }

  /// 起一次检测（已在跑就回现有会话）。[repository] 有
  /// 值时回补走在线补线链；没有就只检测＋删除（回补记
  /// 补不到）。
  DeadlinkCheckSession start(String path, {AppRepository? repository}) {
    final existing = _sessions[path];
    if (existing != null && existing.running.value) return existing;
    final session = DeadlinkCheckSession._(path);
    _sessions[path] = session;
    sessionsVersion.value++;
    session.running.value = true;
    final service = _buildService(repository);
    session.future =
        service
            .run(
              path,
              onProgress: (progress) => session.progress.value = progress,
              isCancelled: () => session._cancelRequested,
            )
            .then(
              (report) async {
                await _store.save(report);
                return report;
              },
              // 编排层本身不抛错（出错落报告），这里是最后
              // 一道兜底：绝不让后台检测的异常变成未捕获
              // 错误——出错也落一份中文报告。
              onError: (Object _) {
                return DeadlinkReport(
                  dbPath: path,
                  atMs: DateTime.now().millisecondsSinceEpoch,
                  formatName: '',
                  totalWorks: 0,
                  totalLinks: 0,
                  alive: 0,
                  deadCertain: 0,
                  recheck: 0,
                  legacyExempt: 0,
                  skippedNonHttp: 0,
                  deletedLinksByColumn: const {},
                  deletedRows: 0,
                  refillTargets: 0,
                  refilledWorks: 0,
                  refillFailedWorks: 0,
                  refilledLines: 0,
                  refillBySource: const {},
                  backupPath: null,
                  cancelled: false,
                  errorText: '检测没跑成，请稍后再试',
                );
              },
            )
            .whenComplete(() => session.running.value = false);
    return session;
  }
}
