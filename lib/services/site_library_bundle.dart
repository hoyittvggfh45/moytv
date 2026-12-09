import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';

import '../actress/actress_database.dart' show SqfliteActressDatabase;
import '../actress/actress_db_import.dart';
import '../actress/actress_db_source.dart';
import '../actress/actress_magnet_library.dart';
import 'gzip_sniff.dart';
import 'import_debug_log.dart';
import 'import_memory_pragmas.dart';
import 'site_library.dart';
import 'sql_text_stream.dart';

/// 合并文件（bundle）分段导入器（2026-11-27 站点库续办批）：
/// 一份「凡人修仙站点.sql」装三段（site/actress/magnet），格式
/// 见 SEGMENT_SPEC.md 段格式规格 v1。导入算法照规格 §5：
/// 流式执行整文件进 staging 临时库 → 验整文件签名与清单
/// （不过全拒；数据库版本门已全拆，2026-11-28 用户令，
/// format_version 等版本字段只随清单留痕、不作比对）
/// → 逐段完整性校验（计数/payload/签名/代码哈希，坏段定位
/// 到段、但整库一体：一段不过整库不导）→ 逐段落位（actress
/// 剥前缀建段 .db 交女优库导入链；magnet 剥前缀建段 .db 交
/// 磁力并存合并链；site 段不落位、报「已跳过：站点已内置于
/// 软件」）。旧无前缀单段文件不走这里（服务层粗扫不到
/// bundle_manifest 字样时直接走现行单段路；粗扫误报时本类
/// staging 后查无 bundle_manifest 表、回 null 交回单段路）。
///
/// 落位三件都可注入（测试用假件）：段物化器、演员库落位、
/// 磁力落位。生产缺省实现在本文件下半段。

/// actress/magnet 段的标准索引（与女优库/磁力库源文件同款六条）：
/// 段物化只搬表不搬索引（生成器并段口径），落位前按此补建，
/// 与 .sql 直导（dump 自带 CREATE INDEX）与 .db 直导（文件
/// 自带）的结果对齐。索引是结构衍生物，不进段 payload。
const actressSegmentIndexDdl = <String>[
  'CREATE INDEX IF NOT EXISTS idx_va_c ON video_actress(cate_id)',
  'CREATE INDEX IF NOT EXISTS idx_va_v ON video_actress(vod_id)',
  'CREATE INDEX IF NOT EXISTS idx_vt_t ON video_tag(tag_name)',
  'CREATE INDEX IF NOT EXISTS idx_vt_v ON video_tag(vod_id)',
  'CREATE INDEX IF NOT EXISTS idx_ic_type ON index_categories(category_type)',
  'CREATE INDEX IF NOT EXISTS idx_vc_main ON video_category(main_category)',
];

/// UTF-8 字节序比较（与 site_library.dart 同口径，段 payload 的
/// T 行排序必须与生成器一致，不能用 Dart 默认字符串序）。
int compareUtf8Bytes(String a, String b) {
  final x = utf8.encode(a);
  final y = utf8.encode(b);
  final n = x.length < y.length ? x.length : y.length;
  for (var i = 0; i < n; i++) {
    if (x[i] != y[i]) return x[i] - y[i];
  }
  return x.length - y.length;
}

/// 规范序列化里一个值的文本形态（SEGMENT_SPEC §4）：NULL 记
/// \x00，其余按原样文本（整数十进制、文本原样；演员/磁力两段
/// 载荷表只有 TEXT/INTEGER 列，与生成器 Python str() 口径一致）。
String canonicalSegmentValue(Object? value) {
  if (value == null) return '\x00';
  if (value is Uint8List) return utf8.decode(value, allowMalformed: true);
  return '$value';
}

/// sha256 增量喂入的接收端（startChunkedConversion 的 Sink）。
class _Sha256DigestSink implements Sink<Digest> {
  Digest? _digest;

  Digest get digest => _digest!;

  @override
  void add(Digest data) => _digest = data;

  @override
  void close() {}
}

/// 规范表哈希的分页大小（行）：一页在内存里至多这么多行，
/// 胖行（作品正文/播放地址）一页约几 MB，手机内存量级内。
const _segmentHashPageSize = 1000;

/// 一张表的规范哈希：列按建表顺序、行按 rowid 顺序、值以
/// \x1f 分隔、行以 '\n' 分隔、UTF-8 取 sha256。
///
/// 流式口径（2026-11-28 导入闪退修复）：按 rowid 键集分页
/// 边读边增量喂 sha256，绝不整表载入、绝不拼整表大字符串。
/// 旧实现把整表查进内存再 join 成一整串：真表 videos
/// （449,339 行）桌面实测峰值内存 1,889.9MB，手机上演员段
/// 校验到这一张表必爆。增量喂入的字节流与旧实现 join 后的
/// 字节逐字一致，哈希值不变（黄金值回归对账）。
Future<String> computeSegmentTableSha256(
  SiteLibrarySqlExecutor executor,
  String table,
) async {
  final cols = await executor.query('PRAGMA table_info("$table")');
  final colNames = [for (final row in cols) '${row['name']}'];
  final select = colNames.map((c) => '"$c"').join(', ');
  final sink = _Sha256DigestSink();
  final input = sha256.startChunkedConversion(sink);
  var lastRowid = 0;
  var firstLine = true;
  var firstPage = true;
  while (true) {
    final rows = await executor.query(
      'SELECT rowid AS __seg_rid, $select FROM "$table" '
      '${firstPage ? '' : 'WHERE rowid > $lastRowid '}'
      'ORDER BY rowid LIMIT $_segmentHashPageSize',
    );
    if (rows.isEmpty) break;
    firstPage = false;
    for (final row in rows) {
      if (!firstLine) input.add(const <int>[0x0a]);
      firstLine = false;
      input.add(
        utf8.encode(
          colNames.map((c) => canonicalSegmentValue(row[c])).join('\x1f'),
        ),
      );
      final rid = row['__seg_rid'];
      if (rid is num) lastRowid = rid.toInt();
    }
    if (rows.length < _segmentHashPageSize) break;
  }
  input.close();
  return sink.digest.toString();
}

/// actress/magnet 段 payload（SEGMENT_SPEC §4 的 T 行定义）：
/// 每张载荷表一行 `T|{原表名}|{行数}|{表哈希}`（表名去段前缀），
/// 全部行按 UTF-8 字节序排序、'\n' 连接取 sha256。
/// [prefixedTables] 是 staging 里的实际表名（带 seg_<段>_ 前缀）。
Future<String> computeBundleSegmentPayload(
  SiteLibrarySqlExecutor executor, {
  required String segment,
  required List<String> prefixedTables,
}) async {
  final prefix = 'seg_${segment}_';
  final lines = <String>[];
  for (final table in prefixedTables) {
    final bare = table.startsWith(prefix)
        ? table.substring(prefix.length)
        : table;
    final countRows = await executor.query(
      'SELECT COUNT(*) AS c FROM "$table"',
    );
    final count = (countRows.first['c'] as num?)?.toInt() ?? 0;
    final hash = await computeSegmentTableSha256(executor, table);
    lines.add('T|$bare|$count|$hash');
  }
  lines.sort(compareUtf8Bytes);
  return sha256.convert(utf8.encode(lines.join('\n'))).toString();
}

/// 整文件 payload：每个在场段一行 `SEG|{段}|{段 payload}`，
/// 排序连接取 sha256（SEGMENT_SPEC §2）。
String computeBundlePayloadSha256(Map<String, String> segmentPayloads) {
  final lines = [
    for (final entry in segmentPayloads.entries)
      'SEG|${entry.key}|${entry.value}',
  ];
  lines.sort(compareUtf8Bytes);
  return sha256.convert(utf8.encode(lines.join('\n'))).toString();
}

/// 段物化器：把 staging 库里 seg_<段>_ 的载荷表（不含段
/// manifest）剥前缀建成 [targetPath] 的独立 .db（表＋索引）。
abstract class SiteLibrarySegmentMaterializer {
  Future<void> materialize({
    required String stagingPath,
    required String segment,
    required String targetPath,
  });
}

/// sqflite 实现：新库 ATTACH staging 后逐表 CREATE（改名）＋
/// INSERT SELECT；索引按 staging 里的定义改名后重建。
class SqfliteSegmentMaterializer implements SiteLibrarySegmentMaterializer {
  const SqfliteSegmentMaterializer();

  @override
  Future<void> materialize({
    required String stagingPath,
    required String segment,
    required String targetPath,
  }) async {
    final target = File(targetPath);
    if (await target.exists()) await target.delete();
    await target.parent.create(recursive: true);
    final db = await openDatabase(targetPath, singleInstance: false);
    try {
      // 段物化是导入临时连接：内存纪律（缓存 32MB＋关映射）。
      await applyImportMemoryPragmas(db.execute);
      final escaped = stagingPath.replaceAll("'", "''");
      await db.execute("ATTACH DATABASE '$escaped' AS stage");
      try {
        final prefix = 'seg_${segment}_';
        final tables = await db.rawQuery(
          "SELECT name, sql FROM stage.sqlite_master "
          "WHERE type='table' AND name LIKE ? AND name <> ?",
          ['$prefix%', '${prefix}manifest'],
        );
        for (final row in tables) {
          final prefixed = '${row['name']}';
          final bare = prefixed.substring(prefix.length);
          await db.execute(
            _rewriteCreatedName('${row['sql']}', prefixed, bare),
          );
          await db.execute(
            'INSERT INTO "$bare" SELECT * FROM stage."$prefixed"',
          );
        }
        final indexes = await db.rawQuery(
          "SELECT name, sql, tbl_name FROM stage.sqlite_master "
          "WHERE type='index' AND sql IS NOT NULL AND tbl_name LIKE ?",
          ['$prefix%'],
        );
        for (final row in indexes) {
          final tbl = '${row['tbl_name']}';
          if (tbl == '${prefix}manifest') continue;
          final bare = tbl.substring(prefix.length);
          try {
            await db.execute(_rewriteIndexTable('${row['sql']}', tbl, bare));
          } catch (_) {
            // 索引重建失败不挡落位（查询退化为全表扫，功能在）。
          }
        }
      } finally {
        await db.execute('DETACH DATABASE stage');
      }
    } finally {
      await db.close();
    }
  }

  /// CREATE TABLE 语句里把被建表名从带前缀改成裸名（名字可能
  /// 带引号，也可能不带）。
  static String _rewriteCreatedName(
    String sql,
    String prefixed,
    String bare,
  ) {
    final pattern = RegExp(
      '(CREATE\\s+TABLE\\s+(?:IF\\s+NOT\\s+EXISTS\\s+)?)["\'\\[\\]]?'
      '${RegExp.escape(prefixed)}["\'\\[\\]]?',
      caseSensitive: false,
    );
    final out = sql.replaceFirstMapped(
      pattern,
      (m) => '${m.group(1)}"$bare"',
    );
    if (!out.contains('"$bare"')) {
      throw StateError('段表建表改名失败：$prefixed');
    }
    return out;
  }

  /// CREATE INDEX 语句里 ON 后面的表名改裸名。
  static String _rewriteIndexTable(String sql, String prefixed, String bare) {
    final pattern = RegExp(
      '(\\bON\\s+)["\'\\[\\]]?${RegExp.escape(prefixed)}["\'\\[\\]]?',
      caseSensitive: false,
    );
    return sql.replaceFirstMapped(pattern, (m) => '${m.group(1)}"$bare"');
  }
}

/// 演员库段落位：入参是物化好的段 .db 路径，回成败＋中文原因
/// ＋成功时的人话计数。
typedef SiteLibraryActressLander =
    Future<({bool ok, String? error, String? detail})> Function(
      String segmentDbPath,
    );

/// 磁力段落位：同上。
typedef SiteLibraryMagnetLander =
    Future<({bool ok, String? error, String? detail})> Function(
      String segmentDbPath,
    );

/// 生产演员库段落位：走女优库既有 .db 导入链（结构校验→先验
/// 后换进导入槽）。版本字段全程不设门（2026-11-28 版本门全
/// 拆）：段 manifest 与段 .db 自带的 schema_meta 版本字段只
/// 随记录留痕，段校验层与 .db 导入链都只做结构/完整性校验。
Future<({bool ok, String? error, String? detail})>
productionActressSegmentLander(String segmentDbPath) async {
  final outcome = await ActressDbImportService().importLocalFile(
    localPath: segmentDbPath,
    closeDatabase: () => SqfliteActressDatabase.instance.close(),
    // 来源名与磁力段落位同口径（整份文件的名字）：演员段导
    // 入尾段的磁力分类自动登记拿它给无分类作品的兜底片命
    // 名，两段口径一致才不会生出两个兜底片。
    sourceName: '凡人修仙站点.sql',
  );
  if (!outcome.ok) {
    return (
      ok: false,
      error: outcome.error ?? '演员库导入失败',
      detail: null,
    );
  }
  ActressDbSource.instance.notifyChanged();
  return (ok: true, error: null, detail: '作品 ${outcome.videos} 部');
}

/// 磁力合并目标库的标准空表（与磁力管理页同款）：导入槽还
/// 没有库文件时先建空目标再并。
const _magnetEmptyTargetDdl = <String>[
  'CREATE TABLE videos (vod_id TEXT PRIMARY KEY, title TEXT, pic_url TEXT, m3u8_url TEXT, vod_remarks TEXT, vod_pubdate TEXT, vod_area TEXT, vod_year TEXT, vod_content TEXT, vod_play_from TEXT, vod_play_url TEXT, type_name TEXT, created_at TEXT)',
  'CREATE TABLE actresses (cate_id TEXT PRIMARY KEY, name TEXT, avatar TEXT, created_at TEXT, sex TEXT, roster_id TEXT, claimed INTEGER)',
  'CREATE TABLE video_actress (vod_id TEXT, cate_id TEXT, PRIMARY KEY (vod_id, cate_id))',
  'CREATE TABLE video_play_urls (vod_id TEXT, play_url TEXT, play_from TEXT, PRIMARY KEY (vod_id, play_url))',
  'CREATE TABLE video_category (vod_id TEXT PRIMARY KEY, main_category TEXT)',
  'CREATE TABLE video_tag (vod_id TEXT, tag_name TEXT, PRIMARY KEY (vod_id, tag_name))',
];

/// 生产磁力段落位：先开导入槽目标库（没有先建标准空表），再
/// 走搬运后的 SqfliteMagnetLibraryStore.mergeFromStaging 并存
/// 合并（只新增不覆盖）。「段里有没有磁力线路」的先验已并进
/// mergeFromStaging 自身（无磁力回 ok:false＋中文原因），本
/// 函数把那条原因翻回原「已跳过」口径。
/// （2026-11-30 整搬批切片 2B 改接：旧
/// ActressMagnetLibraryStore.stagingIsMagnetLibrary /
/// ensureSchema / mergeStaging 已随火蚁版磁力库退役。）
Future<({bool ok, String? error, String? detail})>
productionMagnetSegmentLander(String segmentDbPath) async {
  final source = ActressDbSource.instance;
  final importedPath = await source.importedDbPath();
  if (importedPath.isEmpty) {
    return (ok: false, error: '导入落点不可用，磁力段没并入', detail: null);
  }
  final file = File(importedPath);
  final existed = file.existsSync() && file.lengthSync() > 0;
  if (!existed) await file.parent.create(recursive: true);
  try {
    await SqfliteActressDatabase.instance.close();
  } catch (_) {
    // 主库连接没开着：关失败不挡合并。
  }
  if (!existed) {
    // 目标库还不存在：先按标准空表建好主表再交给磁力存储
    // 合并（mergeFromStaging 只建登记表、不建主表）。本连接
    // 只为建表而开（用完即关）：按导入临时连接的内存纪律走
    // （缓存 32MB＋关映射）。
    final db = await openDatabase(importedPath, singleInstance: false);
    try {
      await applyImportMemoryPragmas(db.execute);
      for (final ddl in _magnetEmptyTargetDdl) {
        await db.execute(ddl);
      }
    } finally {
      await db.close();
    }
  }
  final store = await SqfliteMagnetLibraryStore.openPath(importedPath);
  try {
    final outcome = await store.mergeFromStaging(
      stagingPath: segmentDbPath,
      name: magnetLibraryNameOfFile(segmentDbPath),
      sourceName: '凡人修仙站点.sql',
    );
    if (!outcome.ok) {
      final error = outcome.error ?? '磁力合并失败';
      if (error.contains('没有磁力')) {
        return (ok: false, error: '磁力段里没有磁力链接，已跳过', detail: null);
      }
      return (ok: false, error: error, detail: null);
    }
    source.notifyChanged();
    return (
      ok: true,
      error: null,
      detail: '新增作品 ${outcome.addedWorks} 部、磁力线路 '
          '${outcome.addedPlayUrls} 条',
    );
  } finally {
    await store.close();
  }
}

/// 段 .db 落位前处理（生产缺省）：actress/magnet 段按标准索引
/// 集补建索引（物化只搬表，见 actressSegmentIndexDdl 注释）。
Future<void> productionSegmentDbPostProcess(
  String segment,
  String segmentDbPath,
) async {
  if (segment != 'actress' && segment != 'magnet') return;
  final db = await openDatabase(segmentDbPath, singleInstance: false);
  try {
    // 建索引段是整条导入链的峰值段（火蚁同型事故正死在这
    // 一段）：先钉内存纪律（缓存 32MB＋关映射）再建索引。
    await applyImportMemoryPragmas(db.execute);
    for (final ddl in actressSegmentIndexDdl) {
      try {
        await db.execute(ddl);
      } catch (_) {
        // 缺表的那条跳过（段表不全时落位链自己会报错）。
      }
    }
  } finally {
    await db.close();
  }
}

/// 一段通过校验后的落位材料（段 manifest 的值）。
class _SegmentPlan {
  const _SegmentPlan({
    required this.segment,
    required this.formatVersion,
    required this.coreVersion,
    required this.libraryVersion,
    required this.rowCount,
    required this.payloadSha256,
    required this.signature,
    required this.tables,
  });

  final String segment;
  final String formatVersion;
  final String coreVersion;
  final String libraryVersion;
  final int rowCount;
  final String payloadSha256;
  final String signature;

  /// staging 里的载荷表名（带前缀，不含段 manifest）。
  final List<String> tables;
}

/// 合并文件分段导入器。staging 用独立临时文件
/// （`<库目录>/bundle_staging.db`），与站点库本体、女优库双槽
/// 都不相干；落位完成后 staging 与段 .db 临时文件一律清掉。
class SiteLibraryBundleImporter {
  SiteLibraryBundleImporter({
    this.batchSize = 1000,
    this.batchByteLimit = 512 * 1024,
    Future<SiteLibrarySqlExecutor> Function(String tempPath)?
    executorFactory,
    SiteLibrarySegmentMaterializer? materializer,
    SiteLibraryActressLander? actressLander,
    SiteLibraryMagnetLander? magnetLander,
    Future<void> Function(String segment, String segmentDbPath)?
    segmentDbPostProcess,
    this.decodedStreamWrapper,
  }) : _executorFactory =
           executorFactory ??
           ((tempPath) async {
             final db = await openDatabase(
               tempPath,
               singleInstance: false,
             );
             return SqfliteSiteLibraryExecutor(db);
           }),
       _materializer = materializer ?? const SqfliteSegmentMaterializer(),
       _actressLander = actressLander ?? productionActressSegmentLander,
       _magnetLander = magnetLander ?? productionMagnetSegmentLander,
       _segmentDbPostProcess =
           segmentDbPostProcess ?? productionSegmentDbPostProcess;

  final int batchSize;

  /// 攒批字节上限（UTF-8）：与女优库 SQL 导入同口径
  /// （2026-11-27 闪退修复批定版 512KB）。胖 INSERT（作品
  /// 正文/播放地址）按条数攒批会把单批载荷顶到几 MB，字节
  /// 上限把单批载荷封顶。
  final int batchByteLimit;

  final Future<SiteLibrarySqlExecutor> Function(String tempPath)
  _executorFactory;
  final SiteLibrarySegmentMaterializer _materializer;
  final SiteLibraryActressLander _actressLander;
  final SiteLibraryMagnetLander _magnetLander;
  final Future<void> Function(String segment, String segmentDbPath)
  _segmentDbPostProcess;

  /// 对抗测试注入缝（生产恒 null）：包住解压后的字节流，
  /// 模拟真机那种任意分块/分段交付。生产口径不经它。
  final Stream<List<int>> Function(Stream<List<int>> stream)?
  decodedStreamWrapper;

  /// 当前导入阶段（真机定点日志用，细到环节）：staging →
  /// 整文件校验 → 逐段校验 → 逐段落位，异常时按它记日志、
  /// 失败文案也带它。
  var _stage = 'staging';

  static const _knownSegments = ['site', 'actress', 'magnet'];

  /// 粗扫：文件里有没有 bundle_manifest 字样（流式、内容嗅探解压）。
  /// 只是路由提示——权威判定是 staging 后查 sqlite_master；
  /// 粗扫命中但查无此表时 importBundle 回 null 交回单段路。
  static Future<bool> mightBeBundle(String sqlPath) async {
    final file = File(sqlPath);
    if (!await file.exists()) return false;
    // 解压按内容嗅探不按扩展名（明文 .gz 直通，见 gzip_sniff.dart）。
    final stream = maybeGunzipStream(file.openRead());
    // 按字节找 ASCII 标记（不解码，2026-11-28 解码修复批：
    // 不再依赖运行时的分块 UTF-8 解码器）。
    final needle = utf8.encode('bundle_manifest');
    var tail = <int>[];
    await for (final chunk in stream) {
      final data = [...tail, ...chunk];
      outer:
      for (var i = 0; i + needle.length <= data.length; i++) {
        for (var j = 0; j < needle.length; j++) {
          if (data[i + j] != needle[j]) continue outer;
        }
        return true;
      }
      final keep = needle.length - 1;
      tail = data.length <= keep ? data : data.sublist(data.length - keep);
    }
    return false;
  }

  /// 导入合并文件。不是合并文件（staging 后无 bundle_manifest
  /// 表）回 null，调用方走单段路。整文件层失败（清单/签名）
  /// 回 ok=false 的结果、任何段都不落位；段层失败只进该段的
  /// segmentResults。
  Future<SiteLibraryImportOutcome?> importBundle({
    required String sqlPath,
    required String siteDbPath,
    required String workDir,
    required void Function(SiteLibraryProgress) onProgress,
    bool Function()? isCancelled,
  }) async {
    final sqlFile = File(sqlPath);
    if (!await sqlFile.exists() || await sqlFile.length() == 0) {
      return const SiteLibraryImportOutcome(
        ok: false,
        error: '选中的文件不存在或为空',
      );
    }
    _stage = 'staging（整文件流式执行进临时库）';
    await ImportDebugLog.reset('三库合并文件 $sqlPath');
    try {
      await Directory(workDir).create(recursive: true);
    } catch (_) {}
    final stagingPath = '$workDir/bundle_staging.db';
    final stagingFile = File(stagingPath);
    try {
      if (await stagingFile.exists()) await stagingFile.delete();
    } catch (_) {
      return const SiteLibraryImportOutcome(
        ok: false,
        error: '临时库文件删不掉，请先确认没有别的导入在跑',
      );
    }
    SiteLibrarySqlExecutor? executor;
    try {
      executor = await _executorFactory(stagingPath);
      await _stageFile(
        executor: executor,
        sqlFile: sqlFile,
        sqlPath: sqlPath,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );
      void checkCancelled() {
        if (isCancelled != null && isCancelled()) {
          throw SiteLibraryImportCancelled();
        }
      }

      checkCancelled();
      final hasBundle = await _tableExists(executor, 'bundle_manifest');
      if (!hasBundle) return null;

      onProgress(
        SiteLibraryProgress(
          phase: '正在校验',
          statements: 0,
          bytesRead: await sqlFile.length(),
          totalBytes: await sqlFile.length(),
        ),
      );

      _stage = '整文件校验（清单/签名）';
      // ---- 整文件层：清单/格式/整签，不过全拒 ----
      // 数据库版本门已全拆（2026-11-28 用户令）：整文件与
      // 段层的 format_version/core_version 等版本字段只随
      // 清单留痕、不作任何比对；整文件层只剩清单形态＋整
      // payload＋整签名校验，段层只做完整性校验（计数/
      // payload/签名/代码哈希），坏在哪段报哪段。
      final bundleRows = await executor.query(
        'SELECT bundle_format, format_version, core_version, '
        'bundle_version, segments, payload_sha256, signature '
        'FROM bundle_manifest WHERE id=1',
      );
      if (bundleRows.isEmpty) {
        return const SiteLibraryImportOutcome(
          ok: false,
          error: '合并文件缺整文件清单（bundle_manifest），已整份拒收',
        );
      }
      final bundle = bundleRows.first;
      if ('${bundle['bundle_format']}' != 'fanren_bundle') {
        return const SiteLibraryImportOutcome(
          ok: false,
          error: '合并文件清单不对（不是凡人修仙合并文件），已整份拒收',
        );
      }
      final bundleVersion = '${bundle['bundle_version'] ?? ''}';
      final segmentNames = '${bundle['segments'] ?? ''}'
          .split(',')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      if (segmentNames.isEmpty) {
        return const SiteLibraryImportOutcome(
          ok: false,
          error: '合并文件没写明含哪几段，已整份拒收',
        );
      }
      for (final seg in segmentNames) {
        if (!_knownSegments.contains(seg)) {
          return SiteLibraryImportOutcome(
            ok: false,
            error: '合并文件含不认识的段「$seg」，已整份拒收',
          );
        }
        if (!await _tableExists(executor, 'seg_${seg}_manifest')) {
          return SiteLibraryImportOutcome(
            ok: false,
            error: '合并文件缺 $seg 段清单，已整份拒收',
          );
        }
      }
      // 段 manifest 先读出来算整文件 payload（缺一段都算不出，
      // 上面已挡）。
      final plans = <String, _SegmentPlan>{};
      final declaredPayloads = <String, String>{};
      for (final seg in segmentNames) {
        final rows = await executor.query(
          'SELECT segment, format_version, core_version, '
          'library_version, row_count, payload_sha256, signature '
          'FROM seg_${seg}_manifest WHERE id=1',
        );
        if (rows.isEmpty) {
          return SiteLibraryImportOutcome(
            ok: false,
            error: '合并文件缺 $seg 段清单行，已整份拒收',
          );
        }
        final row = rows.first;
        final tables = await _segmentTables(executor, seg);
        plans[seg] = _SegmentPlan(
          segment: seg,
          formatVersion: '${row['format_version'] ?? ''}',
          coreVersion: '${row['core_version'] ?? ''}',
          libraryVersion: '${row['library_version'] ?? ''}',
          rowCount: (row['row_count'] as num?)?.toInt() ?? -1,
          payloadSha256: '${row['payload_sha256'] ?? ''}',
          signature: '${row['signature'] ?? ''}',
          tables: tables,
        );
        declaredPayloads[seg] = '${row['payload_sha256'] ?? ''}';
      }
      final bundlePayload = computeBundlePayloadSha256(declaredPayloads);
      if (bundlePayload != '${bundle['payload_sha256']}') {
        return const SiteLibraryImportOutcome(
          ok: false,
          error: '整文件内容哈希对不上，已整份拒收（文件可能被改过）',
        );
      }
      final bundleSignature = '${bundle['signature'] ?? ''}';
      if (bundleSignature.isEmpty ||
          bundleSignature != computeSiteLibrarySignature(bundlePayload)) {
        return const SiteLibraryImportOutcome(
          ok: false,
          error: '整文件签名不对，已整份拒收',
        );
      }
      // 版本字段不设门（2026-11-28 用户令：数据库版本彻底
      // 取消）：bundle_manifest 的 format_version/core_version
      // 带什么值、缺不缺，都不拒收，只随清单留痕；整文件层
      // 只剩清单形态＋payload/签名完整性校验。

      // ---- 逐段完整性校验：坏段定位到段，但整库一体 ----
      // 一份数据库、一次激活：任何一段完整性不过，整库不
      // 导入、不落位任何一段（旧库原样不动）；全部段过完
      // 才逐段落位。段结果照实回报（哪段坏、哪段本身是好
      // 的），页面按整库口径汇总，不再三段三种命运。
      final verified = <String, _SegmentPlan>{};
      final results = <String, SiteLibrarySegmentResult>{};
      String? firstRejection;
      for (final seg in segmentNames) {
        final plan = plans[seg]!;
        final label =
            SiteLibrarySegmentResult(segment: seg, ok: false).segmentLabel;
        _stage = '$label段校验';
        final rejection = await _verifySegment(executor, plan);
        if (rejection != null) {
          firstRejection ??= rejection;
          await ImportDebugLog.record(
            stage: _stage,
            error: rejection,
          );
          results[seg] = SiteLibrarySegmentResult(
            segment: seg,
            ok: false,
            error: rejection,
          );
        } else {
          verified[seg] = plan;
        }
      }
      if (firstRejection != null) {
        for (final seg in verified.keys) {
          results[seg] = SiteLibrarySegmentResult(
            segment: seg,
            ok: false,
            error: '本段完整性已通过，但整库校验未通过，没有导入',
          );
        }
        final ordered = [
          for (final seg in segmentNames)
            if (results[seg] != null) results[seg]!,
        ];
        return SiteLibraryImportOutcome(
          ok: false,
          error: '数据库校验未通过，没有导入：$firstRejection',
          segmentResults: ordered,
        );
      }

      // ---- 逐段落位（actress → magnet；site 段跳过） ----
      // 站点已回包内置（2026-11-28 用户令：取消整套激活方案、
      // 内置站点直接显示）：site 段只做完整性校验、不再落位
      // 站点库，段结果报「已跳过」；actress/magnet 两段照常
      // 落位。
      await executor.close();
      executor = null;
      for (final seg in _knownSegments) {
        final plan = verified[seg];
        if (plan == null) continue;
        checkCancelled();
        final label =
            SiteLibrarySegmentResult(segment: seg, ok: false).segmentLabel;
        _stage = '$label段落位';
        onProgress(
          SiteLibraryProgress(
            phase: '正在落位',
            statements: 0,
            bytesRead: await sqlFile.length(),
            totalBytes: await sqlFile.length(),
          ),
        );
        final result = seg == 'site'
            ? const SiteLibrarySegmentResult(
                segment: 'site',
                ok: true,
                detail: '已跳过：站点已内置于软件',
              )
            : await _landSegment(
                stagingPath: stagingPath,
                workDir: workDir,
                plan: plan,
              );
        results[seg] = result;
        if (!result.ok) {
          await ImportDebugLog.record(
            stage: _stage,
            error: result.error ?? '落位失败',
          );
        }
      }
      final ordered = [
        for (final seg in segmentNames)
          if (results[seg] != null) results[seg]!,
      ];
      final allLanded = ordered.every((r) => r.ok);
      if (!allLanded) {
        final firstError = ordered
            .map((r) => r.error)
            .firstWhere((e) => e != null, orElse: () => null);
        return SiteLibraryImportOutcome(
          ok: false,
          error: '数据库落位未完成：${firstError ?? '未知原因'}',
          segmentResults: ordered,
        );
      }
      return SiteLibraryImportOutcome(
        ok: true,
        libraryVersion: bundleVersion,
        segmentResults: ordered,
      );
    } on SiteLibraryImportCancelled {
      return const SiteLibraryImportOutcome(
        ok: false,
        error: '已取消，数据库未改动',
      );
    } catch (e, stack) {
      await ImportDebugLog.record(stage: _stage, error: e, stack: stack);
      return SiteLibraryImportOutcome(
        ok: false,
        error: '导入失败（$_stage）：${importFailureZh(e)}',
      );
    } finally {
      try {
        await executor?.close();
      } catch (_) {}
      try {
        if (await stagingFile.exists()) await stagingFile.delete();
      } catch (_) {}
    }
  }

  Future<bool> _tableExists(
    SiteLibrarySqlExecutor executor,
    String table,
  ) async {
    final rows = await executor.query(
      "SELECT name FROM sqlite_master WHERE type='table' "
      "AND name='$table'",
    );
    return rows.isNotEmpty;
  }

  /// staging 里一段的载荷表（带前缀、排除段 manifest 自身）。
  Future<List<String>> _segmentTables(
    SiteLibrarySqlExecutor executor,
    String segment,
  ) async {
    final prefix = 'seg_${segment}_';
    final rows = await executor.query(
      "SELECT name FROM sqlite_master WHERE type='table' "
      "AND name LIKE '$prefix%'",
    );
    final tables = [
      for (final row in rows)
        if ('${row['name']}' != '${prefix}manifest') '${row['name']}',
    ];
    tables.sort();
    return tables;
  }

  /// 逐段完整性：行数对账 → payload 重算 → 签名（站点段另
  /// 含代码逐行哈希）。过关回 null，不过回中文拒因（写明
  /// 段名）。版本字段在段层只作记录、不设门（见文件头）。
  Future<String?> _verifySegment(
    SiteLibrarySqlExecutor executor,
    _SegmentPlan plan,
  ) async {
    final seg = plan.segment;
    final label = SiteLibrarySegmentResult(segment: seg, ok: false).segmentLabel;
    var actualRows = 0;
    for (final table in plan.tables) {
      final rows = await executor.query(
        'SELECT COUNT(*) AS c FROM "$table"',
      );
      actualRows += (rows.first['c'] as num?)?.toInt() ?? 0;
    }
    if (actualRows != plan.rowCount) {
      return '$label段行数对不上：清单写 ${plan.rowCount}、实际 $actualRows，'
          '已拒收这一段';
    }
    final String payload;
    if (seg == 'site') {
      payload = await _siteSegmentPayload(executor, plan);
      // 代码逐行哈希（与单段路同尺）：code_text 与 code_sha256
      // 对不上＝段被动过。按 rowid 分页逐行验（2026-11-28
      // 流式口径：不把全段代码一次性查进内存）。
      var codeLastRowid = 0;
      var codeFirstPage = true;
      while (true) {
        final codeRows = await executor.query(
          'SELECT rowid AS __seg_rid, site_id, code_sha256, code_text '
          'FROM seg_site_station_code '
          '${codeFirstPage ? '' : 'WHERE rowid > $codeLastRowid '}'
          'ORDER BY rowid LIMIT 200',
        );
        if (codeRows.isEmpty) break;
        codeFirstPage = false;
        for (final row in codeRows) {
          final rid = row['__seg_rid'];
          if (rid is num) codeLastRowid = rid.toInt();
          final codeText = row['code_text'];
          if (codeText == null) continue;
          final actual = sha256.convert(utf8.encode('$codeText')).toString();
          if (actual != '${row['code_sha256']}') {
            return '站点库段代码哈希对不上：${row['site_id']}，已拒收这一段';
          }
        }
        if (codeRows.length < 200) break;
      }
    } else {
      payload = await computeBundleSegmentPayload(
        executor,
        segment: seg,
        prefixedTables: plan.tables,
      );
    }
    if (payload != plan.payloadSha256) {
      return '$label段内容哈希对不上，已拒收这一段（文件可能被改过）';
    }
    if (plan.signature.isEmpty ||
        plan.signature != computeSiteLibrarySignature(payload)) {
      return '$label段签名不对，已拒收这一段';
    }
    // 段清单里的 format_version/core_version 只作记录，不
    // 参与任何判定（2026-11-28 用户令：数据库版本门全拆，
    // 整文件层同样不比对版本字段）。
    return null;
  }

  /// site 段 payload：沿单段口径（S/C/A/M parts），数据读
  /// seg_site_ 前缀表，M 行用段 manifest 的版本三字段。
  Future<String> _siteSegmentPayload(
    SiteLibrarySqlExecutor executor,
    _SegmentPlan plan,
  ) async {
    final stationRows = await executor.query(
      'SELECT site_id, kind, name FROM seg_site_stations',
    );
    final codeRows = await executor.query(
      'SELECT site_id, code_sha256 FROM seg_site_station_code',
    );
    final assetRows = await executor.query(
      'SELECT asset_id, md5 FROM seg_site_station_assets',
    );
    return computeSiteLibraryPayloadSha256(
      stations: [
        for (final row in stationRows)
          (
            siteId: '${row['site_id']}',
            kind: '${row['kind']}',
            name: '${row['name']}',
          ),
      ],
      codes: [
        for (final row in codeRows)
          (siteId: '${row['site_id']}', codeSha256: '${row['code_sha256']}'),
      ],
      assets: [
        for (final row in assetRows)
          (assetId: '${row['asset_id']}', md5: '${row['md5']}'),
      ],
      manifest: (
        formatVersion: plan.formatVersion,
        coreVersion: plan.coreVersion,
        libraryVersion: plan.libraryVersion,
      ),
    );
  }

  /// 一段落位（actress/magnet；site 段不走这里，落位已取消、
  /// 在 importBundle 里直接报「已跳过」）。物化→补索引→交
  /// 各自落位链。失败回该段的拒因，已落位的别段不回滚（各
  /// 段独立、与规格口径一致）。
  Future<SiteLibrarySegmentResult> _landSegment({
    required String stagingPath,
    required String workDir,
    required _SegmentPlan plan,
  }) async {
    final seg = plan.segment;
    try {
      final segmentDbPath = '$workDir/segment_$seg.db';
      await _materializer.materialize(
        stagingPath: stagingPath,
        segment: seg,
        targetPath: segmentDbPath,
      );
      try {
        await _segmentDbPostProcess(seg, segmentDbPath);
        final landed = seg == 'actress'
            ? await _actressLander(segmentDbPath)
            : await _magnetLander(segmentDbPath);
        return SiteLibrarySegmentResult(
          segment: seg,
          ok: landed.ok,
          error: landed.error,
          detail: landed.detail,
        );
      } finally {
        try {
          await File(segmentDbPath).delete();
        } catch (_) {}
      }
    } catch (e) {
      return SiteLibrarySegmentResult(
        segment: seg,
        ok: false,
        error: '${SiteLibrarySegmentResult(segment: seg, ok: false).segmentLabel}'
            '段落位失败：${e.toString().split('\n').first}',
      );
    }
  }

  /// 流式执行整文件进 staging（与单段导入器同款分批/过滤口径：
  /// BEGIN/COMMIT 跳过、统计语句过滤、INSERT 攒批）。
  Future<void> _stageFile({
    required SiteLibrarySqlExecutor executor,
    required File sqlFile,
    required String sqlPath,
    required void Function(SiteLibraryProgress) onProgress,
    bool Function()? isCancelled,
  }) async {
    await executor.execute('PRAGMA foreign_keys=OFF');
    // 导入期关掉落盘同步（2026-11-28 继承女优库 SQL 导入
    // 闪退修复批口径）：staging 是临时库，每批提交不再等一次
    // 物理落盘同步，导入时长大幅缩短；这是连接级设置、不写
    // 进库文件，落位后的成品库仍是标准设置。
    await executor.execute('PRAGMA synchronous=OFF');
    // 导入临时连接内存纪律（缓存 32MB＋关映射）。
    await applyImportMemoryPragmas(executor.execute);
    final totalBytes = await sqlFile.length();
    var statements = 0;
    var bytesRead = 0;
    var lastReportedBytes = 0;
    final splitter = SiteLibrarySqlSplitter();
    final pendingInserts = <String>[];
    var pendingBytes = 0;

    Future<void> flushInserts() async {
      if (pendingInserts.isEmpty) return;
      final batch = List<String>.of(pendingInserts);
      pendingInserts.clear();
      pendingBytes = 0;
      try {
        await executor.executeBatch(batch);
      } catch (_) {
        // 批是单事务、失败整批回滚，重执行同一批是安全的：
        // 等 300ms 用同一批重试一次（与女优库导入同口径），
        // 瞬时 I/O 抖动不该让整单作废；再失败才按原路报错。
        await Future<void>.delayed(const Duration(milliseconds: 300));
        await executor.executeBatch(batch);
      }
      statements += batch.length;
      onProgress(
        SiteLibraryProgress(
          phase: '正在导入',
          statements: statements,
          bytesRead: bytesRead,
          totalBytes: totalBytes,
        ),
      );
    }

    void checkCancelled() {
      if (isCancelled != null && isCancelled()) {
        throw SiteLibraryImportCancelled();
      }
    }

    // 解压按内容嗅探不按扩展名（明文 .gz 直通，见 gzip_sniff.dart）。
    Stream<List<int>> byteStream = maybeGunzipStream(sqlFile.openRead());
    final wrapper = decodedStreamWrapper;
    if (wrapper != null) byteStream = wrapper(byteStream);
    final lines = sqlTextLines(
      byteStream.map((chunk) {
        bytesRead += chunk.length;
        return chunk;
      }),
    );
    await for (final line in lines) {
      checkCancelled();
      for (final statement in splitter.addLine(line)) {
        final head = _statementHead(statement);
        if (head == 'BEGIN' || head == 'COMMIT') continue;
        if (_isStatisticsStatement(statement, head)) continue;
        if (head == 'INSERT') {
          pendingInserts.add(statement);
          pendingBytes += utf8.encode(statement).length;
          if (pendingInserts.length >= batchSize ||
              pendingBytes >= batchByteLimit) {
            await flushInserts();
            checkCancelled();
          }
        } else {
          await flushInserts();
          await executor.execute(statement);
          statements++;
        }
      }
      if (bytesRead - lastReportedBytes >= 1024 * 1024) {
        lastReportedBytes = bytesRead;
        onProgress(
          SiteLibraryProgress(
            phase: '正在导入',
            statements: statements,
            bytesRead: bytesRead,
            totalBytes: totalBytes,
          ),
        );
      }
    }
    final tail = splitter.flush();
    if (tail != null) {
      final head = _statementHead(tail);
      if (head != 'BEGIN' &&
          head != 'COMMIT' &&
          !_isStatisticsStatement(tail, head)) {
        if (head == 'INSERT') {
          pendingInserts.add(tail);
        } else {
          await executor.execute(tail);
          statements++;
        }
      }
    }
    await flushInserts();
    checkCancelled();
  }

  static bool _isStatisticsStatement(String statement, String head) {
    if (head == 'ANALYZE') return true;
    if (head != 'INSERT') return false;
    return RegExp(
      r'''^\s*INSERT\s+INTO\s+["'\[\`]?\s*sqlite_stat1\b''',
      caseSensitive: false,
    ).hasMatch(statement);
  }

  static String _statementHead(String statement) {
    final text = statement.trimLeft().replaceFirst(RegExp(r';\s*$'), '');
    final end = text.indexOf(RegExp(r'\s|\('));
    return (end < 0 ? text : text.substring(0, end)).toUpperCase();
  }
}
