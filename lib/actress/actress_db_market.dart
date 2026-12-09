import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../services/fxp/plugin_market_store.dart';
import '../services/site_library.dart';
import 'actress_db_import.dart';
import 'actress_db_package.dart';
import 'actress_db_source.dart';
import 'import_job_service.dart';

/// 女优库数据库在线导入（2026-12-05 用户令：各壳按凡人口径
/// 对齐）：官方瘦身库打成 data 数据包上架插件仓库（与插件市
/// 场同一份 index.json），数据库管理页点「在线导入」→ 后台
/// 下载 → sha256 校验 → 流式抽出库文件 → 汇入现行统一导入
/// 分发（[UnifiedImportDispatch]，与手动选文件导入同一条链、
/// 同一套校验、同一个导入库槽、同一本激活账），导完演员库
/// 即刻可用。
///
/// 任务本体走 [ImportJobService] 进程级单例：与手动导入同
/// 一台后台任务机——关窗、切页、退到后台都不中断，完成有
/// 前台服务提示，失败/取消不伤现行库（下载只写临时文件、
/// 校验不过直接删；导入尾段本身是先验后换）。
///
/// 「边下边导」口径说清：二进制库文件下完才能开（半截即
/// 损坏），不做真流式写入；用户体感就是点一下、进度走完、
/// 库已在位。
///
/// 范围硬线（与凡人 2026-12-03 划界一致）：本路只管官方瘦
/// 身库这一条分发，落账只进「导入库」槽；本地挂载的外部库
/// （mounted_library 那套）一字不碰。

/// 仓库索引里数据库包的一条（管理页在线行要展示与发起的
/// 全部字段；url 已按索引地址 resolve 成绝对地址）。
class ActressDbOnlineEntry {
  const ActressDbOnlineEntry({
    required this.name,
    required this.version,
    required this.url,
    required this.sha256,
    required this.size,
  });

  final String name;
  final String version;
  final Uri url;

  /// 索引登记的整包 sha256（小写；缺登记时为空串＝不验整包，
  /// 载荷段哈希在抽取时照验）。
  final String sha256;

  /// 索引登记的整包字节数（0＝未登记，不验大小）。
  final int size;

  /// 市场条目 → 在线条目：相对地址以索引地址为基 resolve
  /// （与市场下载同一口径）。
  factory ActressDbOnlineEntry.fromMarket(MarketPluginEntry entry) {
    final base = Uri.parse(kPluginMarketIndexUrl);
    return ActressDbOnlineEntry(
      name: entry.name,
      version: entry.version,
      url: base.resolve(entry.url),
      sha256: entry.sha256,
      size: entry.size,
    );
  }
}

/// 下载字节流提供者（测试注入假流；生产走 HTTP 流式下载）。
typedef DbPackageChunkFetcher = Stream<List<int>> Function(Uri uri);

class _DbJobCancelled implements Exception {
  const _DbJobCancelled();
}

/// FXPK 头里一条 data 载荷的定位（绝对偏移 + 长度 + 登记哈希）。
class _DataPayloadRef {
  const _DataPayloadRef({
    required this.offset,
    required this.length,
    required this.sha256,
  });

  final int offset;
  final int length;
  final String sha256;
}

/// sha256 增量喂入的接收端（与 site_library_bundle 同款小件）。
class _Sha256DigestSink implements Sink<Digest> {
  Digest? _digest;

  Digest get digest => _digest!;

  @override
  void add(Digest data) => _digest = data;

  @override
  void close() {}
}

class ActressDbMarketImport {
  ActressDbMarketImport._();

  /// 工作目录名（应用支持目录下）：下载与抽取的临时文件都
  /// 落这里，任务结束清干净，不碰任何正式库文件。
  static const workDirName = 'db_market_import';

  /// 生产下载：HTTP 流式拉取（不整包进内存——80MB 级包走
  /// bodyBytes 会把整包驻留两份）。直连失败按市场同一组加
  /// 速前缀重试（只在还没吐出任何字节时换下一路，半截流
  /// 失败直接整单失败）。状态码不对直接中文失败。
  static Stream<List<int>> _httpChunks(Uri uri) async* {
    final candidates = <String>[
      uri.toString(),
      for (final proxy in kPluginMarketProxies) '$proxy$uri',
    ];
    Object? lastError;
    for (final candidate in candidates) {
      final client = http.Client();
      var yielded = false;
      try {
        final response = await client.send(
          http.Request('GET', Uri.parse(candidate)),
        );
        if (response.statusCode != 200) {
          lastError = FormatException(
            '数据库包下载失败（HTTP ${response.statusCode}），现有数据库没变',
          );
          continue;
        }
        await for (final chunk in response.stream) {
          yielded = true;
          yield chunk;
        }
        return;
      } catch (e) {
        // 已经吐过字节的流失败：整单作废，不换路重下（消费
        // 方已按错序写入，换路只会把文件写坏、靠哈希兜底
        // 也是白下一遍）。
        if (yielded) rethrow;
        lastError = e;
      } finally {
        client.close();
      }
    }
    throw lastError ??
        const FormatException('数据库包下载失败，现有数据库没变');
  }

  /// 在线条目装载（数据库管理页「在线数据库」行用）：拉仓
  /// 库索引（与插件市场同一份、同一缓存与加速口径）、按包
  /// id 找数据库包条目；仓库里没这一条回 null（页面给中文
  /// 提示）。网络失败抛给调用方接住给提示，本地导入不受
  /// 影响。
  static Future<ActressDbOnlineEntry?> loadOnlineEntry({
    Future<List<MarketPluginEntry>> Function()? entriesLoader,
  }) async {
    final entries = await (entriesLoader ??
        () => PluginMarketStore.instance.load(refresh: true))();
    for (final entry in entries) {
      if (entry.pluginId == ActressDbPackage.packageId) {
        return ActressDbOnlineEntry.fromMarket(entry);
      }
    }
    return null;
  }

  /// 发起一次在线下载导入任务。已在跑（任何导入任务）时
  /// [ImportJobService.start] 回 false、状态机不动，调用方
  /// 看现有任务进度即可。本 future 在任务落终局时才完成，
  /// 界面侧 unawaited 发起、靠状态订阅看进度。
  static Future<bool> start({
    required ActressDbOnlineEntry entry,
    ImportJobService? jobService,
    UnifiedImportDispatch? dispatch,
    DbPackageChunkFetcher? chunkFetcher,
    Future<Directory> Function()? workDirectoryProvider,
  }) {
    final service = jobService ?? ImportJobService.instance;
    final effectiveDispatch =
        dispatch ??
        UnifiedImportDispatch(
          source: ActressDbSource.instance,
          importService: ActressDbImportService(
            source: ActressDbSource.instance,
          ),
          siteLibrary: SiteLibraryService.instance,
        );
    return service.start(
      sourceName: entry.name,
      runner:
          (onProgress, isCancelled) => _run(
            sourceName: entry.name,
            sourceUri: entry.url,
            expectedSha256: entry.sha256,
            expectedSize: entry.size,
            dispatch: effectiveDispatch,
            chunkFetcher: chunkFetcher ?? _httpChunks,
            workDirectoryProvider:
                workDirectoryProvider ?? getApplicationSupportDirectory,
            onProgress: onProgress,
            isCancelled: isCancelled,
          ),
    );
  }

  static Future<ImportJobOutcome> _run({
    required String sourceName,
    required Uri sourceUri,
    required String expectedSha256,
    required int expectedSize,
    required UnifiedImportDispatch dispatch,
    required DbPackageChunkFetcher chunkFetcher,
    required Future<Directory> Function() workDirectoryProvider,
    required void Function(ImportJobProgress) onProgress,
    required bool Function() isCancelled,
  }) async {
    final support = await workDirectoryProvider();
    final workDir = Directory('${support.path}/$workDirName');
    await workDir.create(recursive: true);
    final partFile = File('${workDir.path}/package.part');
    final packageFile = File('${workDir.path}/package.exe');
    final payloadFile = File(
      '${workDir.path}/${ActressDbPackage.payloadFileName}',
    );
    // 上一轮残件先清（进程被杀时 finally 跑不到）：只清本工
    // 作目录，正式库不在这里。
    for (final file in [partFile, packageFile, payloadFile]) {
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
    try {
      // ---- 1) 流式下载（边下边算 sha256，下完即验） ----
      onProgress(
        const ImportJobProgress(
          kind: 'download',
          phaseLabel: '正在下载数据库',
          statements: 0,
          fraction: 0,
        ),
      );
      final total = expectedSize;
      var received = 0;
      final hashSink = _Sha256DigestSink();
      final hashInput = sha256.startChunkedConversion(hashSink);
      final out = await partFile.openWrite();
      try {
        await for (final chunk in chunkFetcher(sourceUri).timeout(
          const Duration(seconds: 120),
        )) {
          if (isCancelled()) throw const _DbJobCancelled();
          out.add(chunk);
          hashInput.add(chunk);
          received += chunk.length;
          onProgress(
            ImportJobProgress(
              kind: 'download',
              phaseLabel: '正在下载数据库',
              statements: received,
              fraction: total > 0
                  ? (received / total * 0.8).clamp(0, 0.8)
                  : 0,
            ),
          );
        }
      } finally {
        await out.close();
      }
      if (isCancelled()) throw const _DbJobCancelled();
      hashInput.close();
      final digest = hashSink.digest.toString();
      if (total > 0 && received != total) {
        throw const FormatException('数据库包没下完整，现有数据库没变，可以稍后重试');
      }
      if (expectedSha256.isNotEmpty && digest != expectedSha256) {
        throw const FormatException(
          '下载内容校验没通过（和仓库登记对不上），现有数据库没变，可以稍后重试',
        );
      }
      await partFile.rename(packageFile.path);

      // ---- 2) 流式抽出库文件（按 FXPK 头登记偏移分段拷） ----
      onProgress(
        const ImportJobProgress(
          kind: 'download',
          phaseLabel: '正在准备数据库文件',
          statements: 0,
          fraction: 0.82,
        ),
      );
      await _extractPayload(
        packageFile: packageFile,
        payloadFile: payloadFile,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );
      if (isCancelled()) throw const _DbJobCancelled();

      // ---- 3) 汇入现行统一导入分发（同一校验/落盘/激活账） ----
      final outcome = await dispatch.run(
        path: payloadFile.path,
        sourceName: sourceName,
        deleteAfter: true,
        onProgress: (progress) {
          onProgress(
            ImportJobProgress(
              kind: progress.kind,
              phaseLabel: progress.phaseLabel,
              statements: progress.statements,
              fraction: 0.9 + progress.fraction.clamp(0, 1) * 0.1,
            ),
          );
        },
        isCancelled: isCancelled,
      );
      return outcome;
    } on _DbJobCancelled {
      return const ImportJobOutcome(
        ok: false,
        error: '下载已取消，现有数据库没变',
      );
    } on FormatException catch (e) {
      return ImportJobOutcome(ok: false, error: e.message);
    } catch (_) {
      return const ImportJobOutcome(
        ok: false,
        error: '下载或导入失败，现有数据库没变，可以稍后重试',
      );
    } finally {
      // 临时件一律清：半截下载、整包、（分发没删掉时的）载荷。
      for (final file in [partFile, packageFile, payloadFile]) {
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {}
      }
    }
  }

  /// 读 FXPK 头（魔数 + 头长 + 头 JSON）定位 data 载荷，再按
  /// 登记偏移流式拷出并验载荷 sha256。整包不进内存（市场装
  /// 载器的 parseFxpPackage 是全内存解析，80MB 包不走它）。
  static Future<void> _extractPayload({
    required File packageFile,
    required File payloadFile,
    required void Function(ImportJobProgress) onProgress,
    required bool Function() isCancelled,
  }) async {
    final fileLength = await packageFile.length();
    final raf = await packageFile.open();
    try {
      if (fileLength < 10) {
        throw const FormatException('数据库包文件不完整，现有数据库没变');
      }
      final head = await _readExact(raf, 10);
      if (head[0] != 0x46 || head[1] != 0x58 || head[2] != 0x50 ||
          head[3] != 0x4B) {
        throw const FormatException('下载到的不是数据库包文件，现有数据库没变');
      }
      final headerLength =
          head[6] | (head[7] << 8) | (head[8] << 16) | (head[9] << 24);
      if (headerLength <= 0 || 10 + headerLength > fileLength) {
        throw const FormatException('数据库包文件不完整，现有数据库没变');
      }
      final headerBytes = await _readExact(raf, headerLength);
      final Object? header = jsonDecode(utf8.decode(headerBytes));
      if (header is! Map) {
        throw const FormatException('数据库包清单损坏，现有数据库没变');
      }
      _DataPayloadRef? ref;
      final payloads = header['payloads'];
      if (payloads is List) {
        for (final raw in payloads) {
          if (raw is! Map) continue;
          if ('${raw['type'] ?? ''}' == 'data' &&
              '${raw['name'] ?? ''}' == ActressDbPackage.payloadFileName) {
            ref = _DataPayloadRef(
              offset: (raw['offset'] as num?)?.toInt() ?? -1,
              length: (raw['length'] as num?)?.toInt() ?? -1,
              sha256: '${raw['sha256'] ?? ''}'.toLowerCase(),
            );
            break;
          }
        }
      }
      if (ref == null || ref.offset < 0 || ref.length <= 0 ||
          ref.offset + ref.length > fileLength) {
        throw const FormatException('数据库包里没有数据库文件，现有数据库没变');
      }
      await raf.setPosition(ref.offset);
      final hashSink = _Sha256DigestSink();
      final hashInput = sha256.startChunkedConversion(hashSink);
      final out = await payloadFile.openWrite();
      var copied = 0;
      try {
        var remaining = ref.length;
        while (remaining > 0) {
          if (isCancelled()) throw const _DbJobCancelled();
          final want = remaining > 1048576 ? 1048576 : remaining;
          final chunk = await raf.read(want);
          if (chunk.isEmpty) {
            throw const FormatException('数据库包文件不完整，现有数据库没变');
          }
          out.add(chunk);
          hashInput.add(chunk);
          copied += chunk.length;
          remaining -= chunk.length;
          onProgress(
            ImportJobProgress(
              kind: 'download',
              phaseLabel: '正在准备数据库文件',
              statements: copied,
              fraction: 0.82 + (copied / ref.length) * 0.08,
            ),
          );
        }
      } finally {
        await out.close();
      }
      hashInput.close();
      if (hashSink.digest.toString() != ref.sha256) {
        throw const FormatException('数据库文件校验没通过，现有数据库没变');
      }
    } finally {
      await raf.close();
    }
  }

  /// RandomAccessFile.read 可能短读，循环读满 [count] 字节。
  static Future<List<int>> _readExact(RandomAccessFile raf, int count) async {
    final buffer = <int>[];
    while (buffer.length < count) {
      final chunk = await raf.read(count - buffer.length);
      if (chunk.isEmpty) break;
      buffer.addAll(chunk);
    }
    return buffer;
  }
}
