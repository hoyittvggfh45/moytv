// 演员库移植垫片：插件市场索引层照鸿蒙视界版（条目/排序/
// 索引装载与缓存）；市场安装分发是宿主市场页的事，演员库
// 在线数据库导入只读索引，未搬安装路。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';



/// 插件市场（鸿蒙口径的市场界面 + 凡人自己的落地方式）。
///
/// 市场索引只有一个来源：凡人/火蚁共用的 apk 插件仓库
/// `fanren-apk-plugins`，条目是 FXPK（fxp1）包或 `.idjplugin` 文本包。
/// 安装不另起运行时——把包里的载荷翻译成本树已有的东西：
///
/// - py 载荷（`assets/stations/py/*.py`）→ [SourceRegistry.addPyImport]，
///   装完即进站点列表，直接能选源、能播放（Python 桥在本包内已具备）。
/// - jar 载荷（`assets/stations/jars/*.jar`）→ 落盘到包目录后经
///   [SourceRegistry.addJarImportFromFile] 登记成本地 jar 站，装完
///   同样进站点列表（JarBridge 吃本地路径，内置 jar 同口径）。
/// - `.idjplugin`（JSON 脚本包）→ idj 插件仓库，装完由 idj 运行时接管。
/// - 直播/模块载荷：本树没有对应消费端，条目级判定就给中文原因，
///   不让用户下载完才撞墙，更不装完假活。
///
/// 索引缓存落 SharedPreferences，断网时用上一次的；下载按条目 sha256
/// 校验，哈希不符拒装（损坏包不落盘）。

/// 市场索引地址（单一来源，与插件仓库同仓）。
const String kPluginMarketIndexUrl =
    'https://raw.githubusercontent.com/hoyittvggfh45/fanren-apk-plugins/main/index.json';

/// GitHub 加速前缀候选：直连失败按顺序重试（与市场同口径）。
const List<String> kPluginMarketProxies = <String>[
  'https://gh-proxy.com/',
  'https://gh-proxy.playdreamer.cn/',
];

/// FXPK 条目的载荷形态（pluginId 结构段）：一站一包口径
/// `com.fanren.plugin.<形态>.<canon>`，形态段就是包内站行 kind
/// 的条目级投影（py/jar/live/module/hiker/idj/data…）。结构
/// 对不上（无 plugin 锚点或锚后无段）返回空串。市场判定据此
/// 看形态，不再只看仓库类目猜——与兄弟线 market_compat 同一
/// 取法，判定与分发同源。
String fxpKindOfPluginId(String pluginId) {
  final segments = pluginId.split('.');
  final anchor = segments.indexOf('plugin');
  if (anchor < 0 || anchor + 1 >= segments.length) return '';
  return segments[anchor + 1].trim();
}

/// 市场里的一个插件条目。
class MarketPluginEntry {
  const MarketPluginEntry({
    required this.pluginId,
    required this.name,
    required this.version,
    required this.url,
    required this.format,
    required this.sha256,
    required this.size,
    required this.stations,
    required this.category,
    required this.updatedAt,
  });

  final String pluginId;
  final String name;
  final String version;
  final String url;
  final String format;
  final String sha256;
  final int size;
  final int stations;

  /// 仓库分类（影视 / 直播 / 听书 / 短剧 / 模块 / idj / app / env …）。
  final String category;
  final String updatedAt;

  /// FXPK 二进制包（市场里的 `.exe` 分发名）。
  bool get isFxp => format == 'fxp1' || url.endsWith('.exe');

  /// 站点合集包（sitemod，2026-12-08 影视站点剥离批）：一个 zip，里面是
  /// `sites.json`（内置站点模块包，形如 `{formatVersion, sites:[…]}`）＋
  /// `site_library.sql.gz`（站点库转储，带原签名）。装完影视区站点直接回来。
  /// 内置核心包（内核类条目，2026-12-09 定版）：sitemod 形态
  /// （sites.json 全量内置模块＋站点库），装上内置站全开、
  /// 卸载回空壳（只番茄红果）。认类目「内核」或 pluginId
  /// 尾段 core。
  bool get isCorePackage =>
      category == '内核' ||
      pluginId.split('.').last == 'core' ||
      format == 'core';

  bool get isSiteModule =>
      !isFxp &&
      (isCorePackage ||
          format == 'sitemod' ||
          url.endsWith('.sitemod.zip') ||
          fxpKindOfPluginId(pluginId) == 'sitemod');

  /// 文本插件包（`.idjplugin`）。
  bool get isIdj => !isFxp && !isSiteModule;

  /// FXPK 包的载荷形态（见 [fxpKindOfPluginId]）；idj 文本包
  /// 不是 FXPK、返回空串。
  String get fxpKind => isFxp ? fxpKindOfPluginId(pluginId) : '';

  /// 本树能不能真的用上：判定看包内形态——py 站点包与 jar 站点
  /// 包都有完整分发路（py 登记、jar 落盘＋登记），idj 文本包由
  /// idj 运行时接管；其余形态没有消费端，条目级就判不可装并给
  /// 原因，不许类目对得上就假绿放行、让用户下载完才撞墙。
  bool get installable {
    if (isSiteModule) return true;
    if (isIdj) return true;
    return switch (fxpKind) {
      'py' => const {'影视', '听书', '短剧', '小说', '漫画'}.contains(category),
      'jar' => true,
      // 海阔规则包：载荷进海阔仓库，站表零回落同路。
      'hiker' => true,
      _ => false,
    };
  }

  /// 给人看的不支持原因（可装的条目返回空串）。
  String get unsupportedReason {
    if (installable) return '';
    return switch (fxpKind) {
      'live' => '直播包需要在「直播源管理」里导入 m3u，市场这里不代装',
      'module' => '这是模块包（演员库/海阔），本版没有对应页面',
      'idj' => '包里是 JS 载荷，本版暂不支持随包 JS 插件',
      _ => switch (category) {
        '直播' => '直播包需要在「直播源管理」里导入 m3u，市场这里不代装',
        '模块' => '这是模块包（演员库/海阔），本版没有对应页面',
        'app' || 'env' => '这是运行时组件包，不是站点插件',
        _ => '这类插件本版没有对应的运行入口',
      },
    };
  }

  static MarketPluginEntry? fromJson(Map<String, dynamic> raw) {
    final id = '${raw['pluginId'] ?? raw['id'] ?? ''}'.trim();
    final url = '${raw['url'] ?? ''}'.trim();
    if (id.isEmpty || url.isEmpty) return null;
    return MarketPluginEntry(
      pluginId: id,
      name: '${raw['name'] ?? id}'.trim(),
      version: '${raw['version'] ?? ''}'.trim(),
      url: url,
      format: '${raw['format'] ?? ''}'.trim(),
      sha256: '${raw['sha256'] ?? ''}'.trim().toLowerCase(),
      size: raw['size'] is num ? (raw['size'] as num).toInt() : 0,
      stations: raw['stations'] is num ? (raw['stations'] as num).toInt() : 0,
      category: '${raw['category'] ?? ''}'.trim(),
      updatedAt: '${raw['updatedAt'] ?? ''}'.trim(),
    );
  }
}

/// 「新」标签的近期窗口：updatedAt 在最近这么多天内算新上架/新更新
/// （游戏商城口径，2026-12-09 用户令）。
const int kMarketNewWindowDays = 14;

/// 解析条目 updatedAt（`2026-12-09` 或完整 ISO 时间）；解析不了返回
/// null，排序时沉底、不打「新」标签，不拿坏日期冒充新。
DateTime? marketUpdatedAtOf(MarketPluginEntry entry) {
  final raw = entry.updatedAt.trim();
  if (raw.isEmpty) return null;
  return DateTime.tryParse(raw.replaceFirst(' ', 'T'));
}

/// 版本号比较：按点分段逐段比数字（`1.0.34` > `1.0.9`），段内
/// 非数字后缀忽略；比不出的段按 0。返回正数表示 [a] 更新。
int compareMarketVersions(String a, String b) {
  List<int> parts(String v) => v
      .trim()
      .replaceFirst(RegExp(r'^[vV]'), '')
      .split('.')
      .map((s) => int.tryParse(RegExp(r'^\d+').firstMatch(s)?.group(0) ?? '') ?? 0)
      .toList();
  final pa = parts(a);
  final pb = parts(b);
  for (var i = 0; i < pa.length || i < pb.length; i++) {
    final x = i < pa.length ? pa[i] : 0;
    final y = i < pb.length ? pb[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

/// 已装且市场有更新版（可更新）。[installedVersion] 为空（未装）
/// 或与市场版相同/更新都不算。
bool marketHasUpdate(MarketPluginEntry entry, String? installedVersion) {
  final installed = (installedVersion ?? '').trim();
  if (installed.isEmpty || entry.version.trim().isEmpty) return false;
  return compareMarketVersions(entry.version, installed) > 0;
}

/// 是否打绿色「新」标签：已装可更新，或 updatedAt 在近期窗口内
/// （含今天；未来日期按新算，索引时钟偏差不惩罚条目）。
bool marketIsNew(
  MarketPluginEntry entry, {
  String? installedVersion,
  DateTime? now,
}) {
  if (marketHasUpdate(entry, installedVersion)) return true;
  final updated = marketUpdatedAtOf(entry);
  if (updated == null) return false;
  final today = now ?? DateTime.now();
  final cutoff = DateTime(today.year, today.month, today.day)
      .subtract(const Duration(days: kMarketNewWindowDays));
  return !updated.isBefore(cutoff);
}

/// 市场列表排序（置顶口径）：已装可更新的置顶，其余按 updatedAt
/// 最近更新在前；无日期沉底，同日按名称稳定排。分类筛选/搜索
/// 之后再排，分类内同口径。索引没有置顶字段，靠客户端排。
List<MarketPluginEntry> sortMarketEntries(
  Iterable<MarketPluginEntry> entries, {
  Map<String, String> installed = const {},
}) {
  final list = entries.toList();
  list.sort((a, b) {
    final ua = marketHasUpdate(a, installed[a.pluginId]);
    final ub = marketHasUpdate(b, installed[b.pluginId]);
    if (ua != ub) return ua ? -1 : 1;
    final da = marketUpdatedAtOf(a);
    final db = marketUpdatedAtOf(b);
    if (da == null && db == null) return a.name.compareTo(b.name);
    if (da == null) return 1;
    if (db == null) return -1;
    final byDate = db.compareTo(da);
    return byDate != 0 ? byDate : a.name.compareTo(b.name);
  });
  return list;
}

/// 安装结果（界面据此给中文文案，不露技术原文）。
class MarketInstallOutcome {
  const MarketInstallOutcome({
    required this.ok,
    required this.message,
    this.addedSites = 0,
  });

  final bool ok;
  final String message;
  final int addedSites;
}

/// 安装进度回调：0..1 + 阶段文案。
typedef MarketProgress = void Function(double value, String label);

/// 市场数据层。
class PluginMarketStore {
  PluginMarketStore._();

  static final PluginMarketStore instance = PluginMarketStore._();

  static const String _cacheKey = 'fxp_market_cache_v1';
  static const String _installedKey = 'fxp_market_installed_v1';

  /// 合集/核心包装进来的模块 id 账：pluginId → [模块 id]，
  /// 卸载时按账删模块（随包内置模块只关模式不删文件）。
  static const String _siteModuleIdsKey = 'fxp_market_sitemod_ids_v1';

  /// 海阔包装进来的规则 id 账：pluginId → [规则 id]。
  static const String _hikerIdsKey = 'fxp_market_hiker_ids_v1';

  Future<Map<String, List<String>>> _readIdLedger(String key) async {
    try {
      final raw = (await _prefs).getString(key);
      if (raw == null || raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map(
          (k, v) => MapEntry('$k', [
            if (v is List)
              for (final item in v) '$item',
          ]),
        );
      }
    } catch (_) {}
    return {};
  }

  Future<void> _writeIdLedger(
    String key,
    Map<String, List<String>> value,
  ) async {
    try {
      await (await _prefs).setString(key, jsonEncode(value));
    } catch (_) {}
  }

  /// 测试注入：非空时下载走它代替真实 HTTP。
  @visibleForTesting
  static Future<List<int>?> Function(MarketPluginEntry entry)?
  downloadBytesForTest;

  List<MarketPluginEntry> _entries = const <MarketPluginEntry>[];
  String _indexName = '';
  bool _loading = false;

  List<MarketPluginEntry> get entries => _entries;
  String get indexName => _indexName;
  bool get loading => _loading;

  Future<SharedPreferences> get _prefs => SharedPreferences.getInstance();

  /// 已装记录：pluginId → 装上的版本。
  Future<Map<String, String>> installedVersions() async {
    final prefs = await _prefs;
    final raw = prefs.getString(_installedKey);
    if (raw == null || raw.isEmpty) return <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry('$k', '$v'));
      }
    } catch (_) {
      // 记录损坏当没装过：界面会重新给「安装」，不会卡在假已装。
    }
    return <String, String>{};
  }

  Future<void> _writeInstalled(Map<String, String> value) async {
    final prefs = await _prefs;
    await prefs.setString(_installedKey, jsonEncode(value));
  }

  /// 读索引：优先缓存，[refresh] 时走网络；网络失败回退缓存。
  Future<List<MarketPluginEntry>> load({bool refresh = false}) async {
    if (_loading) return _entries;
    _loading = true;
    try {
      final prefs = await _prefs;
      if (!refresh) {
        final cached = prefs.getString(_cacheKey);
        if (cached != null && cached.isNotEmpty) {
          final parsed = _parseIndexText(cached);
          if (parsed != null) {
            _entries = parsed.plugins;
            _indexName = parsed.name;
            return _entries;
          }
        }
      }
      final text = await _fetchIndexText();
      if (text != null) {
        final parsed = _parseIndexText(text);
        if (parsed != null) {
          _entries = parsed.plugins;
          _indexName = parsed.name;
          await prefs.setString(_cacheKey, text);
          return _entries;
        }
      }
      final cached = prefs.getString(_cacheKey);
      if (cached != null && cached.isNotEmpty) {
        final parsed = _parseIndexText(cached);
        if (parsed != null) {
          _entries = parsed.plugins;
          _indexName = parsed.name;
          return _entries;
        }
      }
      return _entries;
    } finally {
      _loading = false;
    }
  }

  ({String name, List<MarketPluginEntry> plugins})? _parseIndexText(
    String text,
  ) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map) return null;
      final rows = decoded['plugins'];
      if (rows is! List) return null;
      final plugins = <MarketPluginEntry>[];
      for (final row in rows) {
        if (row is! Map) continue;
        final entry = MarketPluginEntry.fromJson(
          Map<String, dynamic>.from(row),
        );
        if (entry != null) plugins.add(entry);
      }
      return (name: '${decoded['name'] ?? '插件市场'}', plugins: plugins);
    } catch (_) {
      return null;
    }
  }

  Future<String?> _fetchIndexText() async {
    for (final url in <String>[
      kPluginMarketIndexUrl,
      for (final proxy in kPluginMarketProxies) '$proxy$kPluginMarketIndexUrl',
    ]) {
      try {
        final res = await http
            .get(Uri.parse(url))
            .timeout(const Duration(seconds: 20));
        if (res.statusCode == 200 && res.body.length > 64) return res.body;
      } catch (_) {
        // 换下一个前缀，直连失败才用加速。
      }
    }
    return null;
  }

}
