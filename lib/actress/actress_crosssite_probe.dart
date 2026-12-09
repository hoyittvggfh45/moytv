import 'dart:async';

import '../services/source_registry.dart' show SourceRegistry;
import 'actress_adapter_repository.dart';
import 'actress_adapter_models.dart';
import 'actress_models.dart' show actressCanonicalCode, avCodesMatch;

/// 跨站选线路：详情页按番号向多家站源探活，平台→版本→线路三级。
/// 规格见 ~/workspace/moyi_crosssite_probe/SPEC.md：只复用魔蚁现有源
/// 体系（searchAcross + detail），不另写解析器；只探可见站；无番号
/// 的片不显示；探活失败只标状态，绝不挡本源线路与海报播放。

/// 番号提取：只认“字母+数字”结构的番号，返回归一化形式 `前缀-数字`
/// （如 HMN-927、FC2-PPV-1234567、1PONDO-102726）。找不到返回 null。
///
/// 标题里可接受无分隔符的写法（如 SSIS123）；站源 id 里只认带分隔符
/// 的写法，避免把网址、哈希里的字母数字串误认成番号。
/// 本体不剥渠道序号前缀（001HMNF-071 提出 001HMNF-071 全形）：
/// 它是展示/种子口径，且 259LUXU、1PONDO 等真数字厂牌靠它
/// 保全形；前缀互认全在比对层（[crossSiteHitMatches] 的等价
/// 键交集档），与火蚁侧同题批口径一致。
String? extractAvId({
  required String title,
  String id = '',
  String sourceId = '',
}) {
  for (final entry in [(title, false), (id, true), (sourceId, true)]) {
    final found = _extractAvIdFromText(entry.$1, requireSeparator: entry.$2);
    if (found != null) return found;
  }
  return null;
}

/// 标题里常见的非番号词：遇到这些前缀不认作番号。
const _avIdStopPrefixes = {
  'EP',
  'HD',
  'SD',
  'UHD',
  'FHD',
  'TV',
  'PV',
  'MV',
  'CD',
  'DVD',
  'BD',
  'AV',
  'ID',
  'URL',
  'MP',
};

String? _extractAvIdFromText(String text, {required bool requireSeparator}) {
  if (text.isEmpty) return null;
  // FC2-PPV-1234567：先认全形，避免只截到 PPV-1234567。
  final fc2 = RegExp(
    r'fc2[-\s_]?ppv[-\s_]?(\d{5,7})',
    caseSensitive: false,
  ).allMatches(text);
  for (final match in fc2) {
    if (_hasCleanBounds(text, match)) {
      return 'FC2-PPV-${match.group(1)}';
    }
  }
  // 渠道序号前缀形：003T28-276（0XX 序号 + 含数字的品牌
  // 头 T28 + 尾号）——digitLeading 的「数字后跟 2+ 字母」
  // 认不出品牌头只一个字母的这种；归一剥序号后是
  // T28-276，与 actressCanonicalCode 同口径（2026-11-30
  // 自查：JavDB 番号原串直提必须认得出，否则跨站查找拿
  // 原串搜必空——火蚁 003T28-276 实报同款）。
  final serialPrefixed = RegExp(
    r'(0\d{2}[a-z]\d{1,3})[-\s_](\d{2,7})',
    caseSensitive: false,
  ).allMatches(text);
  for (final match in serialPrefixed) {
    if (!_hasCleanBounds(text, match)) continue;
    if (requireSeparator && !_matchHasSeparator(match)) continue;
    return actressCanonicalCode('${match.group(1)}-${match.group(2)}');
  }
  // 数字开头：1PONDO-102726、259LUXU-1234、10MUSUME-123456。
  final digitLeading = RegExp(
    r'(\d{1,4}[a-z]{2,6})[-\s_]?(\d{2,7})',
    caseSensitive: false,
  ).allMatches(text);
  for (final match in digitLeading) {
    if (!_hasCleanBounds(text, match)) continue;
    final prefix = match.group(1)!.toUpperCase();
    final number = match.group(2)!;
    if (requireSeparator && !_matchHasSeparator(match)) continue;
    // 2 位尾护栏（见标准形注释）：无分隔符不认。
    if (number.length == 2 && !_matchHasSeparator(match)) continue;
    return '$prefix-$number';
  }
  // 混合厂牌形：T28-276（单字母＋数字的厂牌头＋尾号）。
  // 标准形要求字母段 2–7 位、数字开头形要求数字后跟 2+
  // 字母，T28 这种字母数字交错的厂牌两边都不收——提取返
  // null 会让详情页挂线在提取处直接早退、搜线根本不启
  // 动（2026-11-30 火蚁 003T28-276 实报根因定版，凡人同
  // 步补档）。分隔符必备：压扁形 T28276 切分不唯一、不
  // 猜。编码标记 x264/x265/h264/h265 同形，停用排除。
  final mixedBrand = RegExp(
    r'([a-z]\d{1,3})[-\s_](\d{2,7})',
    caseSensitive: false,
  ).allMatches(text);
  for (final match in mixedBrand) {
    if (!_hasCleanBounds(text, match)) continue;
    final head = match.group(1)!.toUpperCase();
    if (const {'X264', 'X265', 'H264', 'H265'}.contains(head)) {
      continue;
    }
    return actressCanonicalCode('$head-${match.group(2)}');
  }
  // 标准形：SSIS-123、HMN-927、SIRO-1234、CWPBD-07。
  // 数字尾下限 2 位（2026-11-29 与火蚁同题对齐：CWPBD-07/09
  // 这类两位数字番号 3 位下限时提不出）；护栏：尾数只有 2 位
  // 时必须带分隔符（CWPBD-07 认、CWPBD07 不认）——连写 2 位
  // 尾与普通词/哈希片段同形，宁漏不误提；另有停用前缀表与
  // 两端干净边界兜底。Tokyo-hot 的 n 系列（n0999：单字母＋
  // 数字）不在本语法内（字母段至少 2 位），提不出、更不会
  // 误截成 HOT-0999（HOT 与数字之间隔着 n，凑不成一段）。
  final standard = RegExp(
    r'([a-z]{2,7})[-\s_]?(\d{2,7})',
    caseSensitive: false,
  ).allMatches(text);
  for (final match in standard) {
    if (!_hasCleanBounds(text, match)) continue;
    final prefix = match.group(1)!.toUpperCase();
    if (_avIdStopPrefixes.contains(prefix)) continue;
    final number = match.group(2)!;
    if (requireSeparator && !_matchHasSeparator(match)) continue;
    if (number.length == 2 && !_matchHasSeparator(match)) continue;
    return '$prefix-$number';
  }
  return null;
}

/// 匹配两端不能紧贴字母或数字，避免从长串里截一段误认。
bool _hasCleanBounds(String text, RegExpMatch match) {
  if (match.start > 0 && _isAlphanumeric(text.codeUnitAt(match.start - 1))) {
    return false;
  }
  if (match.end < text.length && _isAlphanumeric(text.codeUnitAt(match.end))) {
    return false;
  }
  return true;
}

bool _isAlphanumeric(int code) =>
    (code >= 0x30 && code <= 0x39) ||
    (code >= 0x41 && code <= 0x5A) ||
    (code >= 0x61 && code <= 0x7A);

bool _matchHasSeparator(RegExpMatch match) {
  final text = match.group(0)!;
  return text.contains('-') || text.contains('_') || text.contains(' ');
}

/// 搜索命中是否与番号同一部片：两档判定——
/// ①旧口径：标题或 id 里含番号核心（去分隔符比对）；
/// ②等价键交集档：命中侧能提出番号（[extractAvId]）且与目标
/// 番号键集合有交集（[avCodesMatch]）——目标带渠道序号前缀
/// （001hmnf-071）、命中是正番号（hmnf-071）时①不成立、靠
/// ②认亲；反之亦然。近似番号两档都不认，不串片。
bool crossSiteHitMatches({
  required String title,
  required String id,
  required String avId,
}) {
  final core = avId.replaceAll('-', '').toUpperCase();
  String norm(String value) =>
      value.toUpperCase().replaceAll(RegExp(r'[-_\s]'), '');
  if (norm(title).contains(core) || norm(id).contains(core)) {
    return true;
  }
  for (final text in [title, id]) {
    final found = extractAvId(title: text);
    if (found != null && avCodesMatch(found, avId)) return true;
  }
  return false;
}

/// 版本名：命中标题/id 里含番号的那段代号（如 HMN-927-LADA），
/// 找不到代号时回落番号本身。
String crossSiteVersionLabel({
  required String title,
  required String id,
  required String avId,
}) {
  final core = avId.replaceAll('-', '').toUpperCase();
  for (final text in [title, id]) {
    final token = _codeTokenContaining(text, core);
    if (token != null) return token;
  }
  return avId;
}

String? _codeTokenContaining(String text, String core) {
  final tokens = RegExp(
    r'[A-Za-z0-9]+(?:[-_][A-Za-z0-9]+)+|[A-Za-z]+\d+',
  ).allMatches(text);
  for (final match in tokens) {
    final raw = match.group(0)!;
    final norm = raw.toUpperCase().replaceAll(RegExp(r'[-_]'), '');
    if (!norm.contains(core)) continue;
    return raw.toUpperCase().replaceAll('_', '-');
  }
  return null;
}

/// 跨站探活的一家平台：一行对应一个站源（[siteIds] 只有一项时
/// 取首项；无源平台 [siteIds] 为空，界面显示“未接入”）。
class CrossSiteProvider {
  const CrossSiteProvider({
    required this.id,
    required this.name,
    required this.siteIds,
    required this.lazy,
  });

  final String id;
  final String name;
  final List<String> siteIds;

  /// 懒查：慢站/盾站与超出自动探活上限的站，点一下才查。
  final bool lazy;
}

/// 探活优先序：老牌番号站先探（与旧固定 6 家同一顺序），再按
/// 🔞名、其余站的顺序探。MissAV 四个镜像 id 都在表里——新模型
/// 下它们是四个独立站源、各占一行，不再是同一行的回落链。
const crossSitePrioritySiteIds = <String>[
  'javmenu',
  'avdb',
  'memojav',
  'chaoliu',
  'jar:zakatv:zakav01',
  'jar:missav30:ZakaMissav',
  'jar:missav30:ZakaMissavOff',
  'jar:zakatv:ZakaMirror',
  'jar:missav30:missavt',
  'jar:zakatv:ZakaJable',
];

/// JavDB 详情页「在线平台」六家（数据层常量）：前四家非懒
/// 查、MissAV 与 Jable 懒查（盾站/慢站口径与
/// [crossSiteLazySiteIds] 一致）。
const javdbOnlineProviders = <CrossSiteProvider>[
  CrossSiteProvider(id: 'avdb', name: 'AVDB', siteIds: ['avdb'], lazy: false),
  CrossSiteProvider(
    id: 'javmenu',
    name: 'JavMenu',
    siteIds: ['javmenu'],
    lazy: false,
  ),
  CrossSiteProvider(
    id: 'av01',
    name: 'AV01',
    siteIds: ['jar:zakatv:zakav01'],
    lazy: false,
  ),
  CrossSiteProvider(
    id: 'memojav',
    name: 'MemoJav',
    siteIds: ['memojav'],
    lazy: false,
  ),
  CrossSiteProvider(
    id: 'missav',
    name: 'MissAV',
    siteIds: ['jar:missav30:ZakaMissav'],
    lazy: true,
  ),
  CrossSiteProvider(
    id: 'jable',
    name: 'Jable',
    siteIds: ['jar:zakatv:ZakaJable'],
    lazy: true,
  ),
];

/// 演员库兜底站序（用户令）：MJV 一家优先——jar、py、Go 槽；18AV
/// 双生站（与 MJV 同系统、同一内容库）作同库替补排在 MJV 之后；
/// 其余站再后。id 口径与站源表一致：jar 站为 `jar:zakatv:<key>`，
/// MissAV 三站已挪到 `jar:missav30:<key>`（2026-11-19）。
/// MJV 域名口径（2026-11-30 演员库站点更新批更正）：Dart
/// 层域名表在 actress_py_bridge.dart 的 kMjvDomains
/// （mjv015 主 + 011/008/006/005 轮换，照火蚁 chaoliu 蜘
/// 蛛 DOMAINS 序）；本表的 'v_mjv011' 是站源 id（Go 槽的
/// 既有站名），不是域名表、不随域名轮换改名。
/// 演员库点卡探查与番号补封面都按此序先查兜底站。
const actressFallbackSiteIds = <String>[
  'jar:zakatv:ZakaMjv011',
  'chaoliu',
  'v_mjv011',
  'jar:zakatv:av18avmcg',
  'jar:zakatv:av18av',
];

/// 女优库点播先探 MissAV 主站（2026-11-21，修 UMSO-660 点播不到）：
/// MissAV 是最全的 JAV 库；兜底 MJV/18AV 没有的番号（如 PRESTIGE
/// 的 UMSO-660）多半只有它有，只探主站，不探 Off/missavt 镜像。
/// 仍留在 [crossSiteLazySiteIds] 里（跨站行显示口径不变），只在
/// 女优库点播链里提前一波探——不能直接塞进兜底波（兜底波内并行
/// 等全部在途跑完，MissAV 有盾、慢，会拖慢 MJV 命中的常见情况）。
const actressMissavFirstSiteId = 'jar:missav30:ZakaMissav';

/// 慢站/盾站：永远懒查，不占自动探活名额（旧模型同口径）。
const crossSiteLazySiteIds = <String>{
  'jar:missav30:ZakaMissav',
  'jar:missav30:ZakaMissavOff',
  'jar:zakatv:ZakaMirror',
  'jar:missav30:missavt',
  'jar:zakatv:ZakaJable',
};

/// 自动探活上限：超出名额的可见站只显示“点击查询”行，点一下才探。
const crossSiteEagerCap = 24;

/// 尚无源的平台：源没到之前行状态保持“未接入”，绝不伪造已接入。
/// （AVDB、MemoJav 的 py 源已于 2026-11-14 注册进树，两家已接通，
/// 不再列在这里；此表留给将来其他无源平台。）
const crossSiteUnconnectedProviders = <CrossSiteProvider>[];

/// 一行探活计划：[siteId] 为 null 表示该平台在魔蚁里没有对应站源
/// （显示“未接入”）；站源存在但被用户藏起来的平台不在计划里，
/// 整行不显示（只探可见站，与全局搜索、轮播混成人站同一口径）。
class CrossSiteRowPlan {
  const CrossSiteRowPlan({required this.provider, this.siteId});

  final CrossSiteProvider provider;
  final String? siteId;
}

/// 从可见站源表里排出探活计划：只取视频区站源（py、jar、Go 核站
/// 都在站源表里），去掉网盘站源（`cloud:` 前缀，见
/// CloudDriveEngine.isCloudSource 的同一约定）与当前正在看的站
/// （跨站线路只取“其他站点”），再按优先序/🔞名/其余站排序；
/// 慢站与超出 [eagerCap] 名额的站标懒查；无源平台行（如有）附在末尾。
List<CrossSiteRowPlan> planCrossSiteRows({
  required List<SourceSite> sites,
  required bool Function(String siteId) siteVisible,
  String currentSourceId = '',
  int eagerCap = crossSiteEagerCap,
}) {
  final candidates = <SourceSite>[];
  for (final site in sites) {
    if (!site.isVideoSection) continue;
    if (site.id.startsWith('cloud:')) continue;
    if (site.id == currentSourceId) continue;
    if (!siteVisible(site.id)) continue;
    candidates.add(site);
  }
  final priority = <String, int>{
    for (var i = 0; i < crossSitePrioritySiteIds.length; i++)
      crossSitePrioritySiteIds[i]: i,
  };
  int tier(SourceSite site) {
    if (priority.containsKey(site.id)) return 0;
    if (site.name.contains('🔞')) return 1;
    return 2;
  }

  final indexed = [
    for (var i = 0; i < candidates.length; i++) (i, candidates[i]),
  ];
  indexed.sort((a, b) {
    final tierA = tier(a.$2);
    final tierB = tier(b.$2);
    if (tierA != tierB) return tierA - tierB;
    if (tierA == 0) {
      return priority[a.$2.id]! - priority[b.$2.id]!;
    }
    return a.$1 - b.$1;
  });
  final ordered = [for (final entry in indexed) entry.$2];
  final plans = <CrossSiteRowPlan>[];
  var eagerUsed = 0;
  for (final site in ordered) {
    final lazy =
        crossSiteLazySiteIds.contains(site.id) || eagerUsed >= eagerCap;
    if (!lazy) eagerUsed++;
    plans.add(
      CrossSiteRowPlan(
        provider: CrossSiteProvider(
          id: site.id,
          name: site.name,
          siteIds: [site.id],
          lazy: lazy,
        ),
        siteId: site.id,
      ),
    );
  }
  for (final provider in crossSiteUnconnectedProviders) {
    plans.add(CrossSiteRowPlan(provider: provider));
  }
  return plans;
}

/// 展示排序：探到线路的行置顶、按探活耗时从快到慢（排第一的即
/// “推荐”）；其余行保持计划顺序。只推荐不自动播。
List<CrossSiteRowPlan> sortCrossSitePlansForDisplay(
  List<CrossSiteRowPlan> plans,
  Map<String, CrossSiteProbeResult> results,
) {
  final found = <CrossSiteRowPlan>[];
  final rest = <CrossSiteRowPlan>[];
  for (final plan in plans) {
    final result = results[plan.provider.id];
    if (result?.status == CrossSiteProbeStatus.found) {
      found.add(plan);
    } else {
      rest.add(plan);
    }
  }
  found.sort(
    (a, b) => results[a.provider.id]!.latency.compareTo(
      results[b.provider.id]!.latency,
    ),
  );
  return [...found, ...rest];
}

/// 一条可播线路：某版本详情里同一线路名（flag）下的首集。
class CrossSiteLine {
  const CrossSiteLine({required this.label, required this.episodeIndex});

  final String label;
  final int episodeIndex;
}

/// 一个版本：一次搜索命中取详情后的全部线路。
class CrossSiteVersion {
  const CrossSiteVersion({
    required this.label,
    required this.detail,
    required this.lines,
  });

  final String label;
  final DramaDetail detail;
  final List<CrossSiteLine> lines;
}

enum CrossSiteProbeStatus {
  /// 懒查平台尚未点按。
  lazy,

  /// 正在探活。
  probing,

  /// 探到可播线路。
  found,

  /// 已探活，无此片的线路（标 ×）。
  empty,

  /// 探活失败/超时（标 ×，点按重试；不弹错、不挡主链）。
  failed,

  /// 魔蚁里没有该平台的对应站源（显示“未接入”）。
  unavailable,
}

class CrossSiteProbeResult {
  const CrossSiteProbeResult({
    required this.provider,
    required this.siteId,
    required this.status,
    this.versions = const [],
    this.latency = Duration.zero,
  });

  final CrossSiteProvider provider;
  final String siteId;
  final CrossSiteProbeStatus status;
  final List<CrossSiteVersion> versions;

  /// 本次探活耗时（搜索 + 详情）：展示排序里“响应快的在前”的依据。
  final Duration latency;
}

/// 详情集按线路名（episode raw 的 flag，jar/py 详情都带）分组，
/// 每组取首集作为该线路的起播集；无 flag 信息时整部片算一条“正片”。
List<CrossSiteLine> crossSiteLinesOf(DramaDetail detail) {
  final lines = <CrossSiteLine>[];
  final seen = <String>{};
  for (var i = 0; i < detail.episodes.length; i++) {
    final flag = (detail.episodes[i].raw['flag'] as String? ?? '').trim();
    final label = flag.isEmpty ? '正片' : flag;
    if (seen.add(label)) {
      lines.add(CrossSiteLine(label: label, episodeIndex: i));
    }
  }
  return lines;
}

/// 跨站探活服务：只走 [AppRepository] 现有接口（searchAcross +
/// detail），不另写解析器。单站超时 + 总预算双重兜底，任何失败
/// 都只落到 failed 状态，不抛错到界面；结果带耗时供排序。
class CrossSiteProbeService {
  CrossSiteProbeService({
    required this.repository,
    this.perSiteTimeout = const Duration(seconds: 20),
    this.eagerBudget = const Duration(seconds: 60),
    this.concurrency = 4,
    this.maxVersions = 3,
    this.slowTimeout = const Duration(seconds: 150),
    Future<bool> Function(String siteId)? clientAvailable,
  }) : clientAvailable = clientAvailable ?? _registryClientAvailable;

  final AppRepository repository;
  final Duration perSiteTimeout;

  /// 慢源探活超时：JavMenu / MemoJav 按番号实搜要 90–120 秒，
  /// 用普通超时会被误杀（火蚁实证 SSIS-001 在 JavMenu 实有
  /// 23 命中、按 20 秒超时全丢）。这两家单独放长到 150 秒：
  /// 快源先回先用，慢源回来再追加线路；没回来之前行保持
  /// probing（界面「查询中」），不许标未找到/失败。
  final Duration slowTimeout;

  /// 慢源站 id（直写 seed_ 与裸 id 两种形态都认）。
  static const slowProbeSiteIds = <String>{
    'seed_javmenu',
    'seed_memojav',
    'javmenu',
    'memojav',
  };

  /// 某站本次探活的实际超时（慢源走 [slowTimeout]）。
  Duration timeoutFor(String siteId) =>
      slowProbeSiteIds.contains(siteId) ? slowTimeout : perSiteTimeout;

  /// 起探前判站客户端在否（注入缝：测试可换假判据）：站根本没
  /// 接入（注册表里取不到客户端）时探活直接判 unavailable
  /// （未接入），不再让 searchAcross 按站静默回空、冒充
  /// 「未找到」。生产判据走 SourceRegistry.clientFor。
  final Future<bool> Function(String siteId) clientAvailable;

  static Future<bool> _registryClientAvailable(String siteId) async =>
      await SourceRegistry.instance.clientFor(siteId) != null;

  /// 自动探活波次的总预算：预算耗尽时尚未起跑的计划不再起跑，
  /// 调用方将其改走懒查（“点击查询”）；已起跑的探活跑到单站
  /// 超时为止，结果照常交付。
  final Duration eagerBudget;

  /// 探活并发上限：工作池式起跑，避免对全部可见站同时 burst。
  final int concurrency;
  final int maxVersions;

  Future<CrossSiteProbeResult> probeProvider(
    CrossSiteProvider provider,
    String siteId,
    String avId,
  ) async {
    final stopwatch = Stopwatch()..start();
    // 未接入判据（2026-11-28 补接）：客户端取不到 = 这家站压
    // 根没接进来，直接判 unavailable，与「搜过没有」（empty）
    // 和「搜索失败」（failed）三分。判据本身出错不挡探活：
    // 照常往下探，探不通自有 failed 兜底。
    try {
      if (!await clientAvailable(siteId)) {
        return CrossSiteProbeResult(
          provider: provider,
          siteId: siteId,
          status: CrossSiteProbeStatus.unavailable,
          latency: stopwatch.elapsed,
        );
      }
    } catch (_) {
      // 判据出错：继续探活。
    }
    try {
      final result = await _probe(
        provider,
        siteId,
        avId,
      ).timeout(timeoutFor(siteId));
      return CrossSiteProbeResult(
        provider: result.provider,
        siteId: result.siteId,
        status: result.status,
        versions: result.versions,
        latency: stopwatch.elapsed,
      );
    } on TimeoutException {
      return CrossSiteProbeResult(
        provider: provider,
        siteId: siteId,
        status: CrossSiteProbeStatus.failed,
        latency: stopwatch.elapsed,
      );
    } catch (_) {
      return CrossSiteProbeResult(
        provider: provider,
        siteId: siteId,
        status: CrossSiteProbeStatus.failed,
        latency: stopwatch.elapsed,
      );
    }
  }

  /// 流式探活一批计划：工作池按 [concurrency] 起跑，每家探完立刻
  /// 调 [onResult]（界面逐行刷新、推荐随之浮现）；预算耗尽时尚未
  /// 起跑的计划直接跳过（不调 [onResult]），调用方改走懒查。
  /// 无源计划（siteId 为空）不探活。
  Future<void> probePlans(
    List<CrossSiteRowPlan> plans,
    String avId, {
    required void Function(CrossSiteProbeResult result) onResult,
  }) async {
    final targets = plans.where((plan) => plan.siteId != null).toList();
    if (targets.isEmpty) return;
    final deadline = DateTime.now().add(eagerBudget);
    var next = 0;
    Future<void> worker() async {
      while (true) {
        if (next >= targets.length) return;
        if (DateTime.now().isAfter(deadline)) return;
        final plan = targets[next++];
        final result = await probeProvider(plan.provider, plan.siteId!, avId);
        onResult(result);
      }
    }

    final workers = concurrency < targets.length ? concurrency : targets.length;
    await Future.wait([for (var i = 0; i < workers; i++) worker()]);
  }

  Future<CrossSiteProbeResult> _probe(
    CrossSiteProvider provider,
    String siteId,
    String avId,
  ) async {
    final page = await repository.searchAcross([siteId], avId);
    final hits = page.items
        .where(
          (drama) =>
              crossSiteHitMatches(title: drama.title, id: drama.id, avId: avId),
        )
        .take(maxVersions)
        .toList();
    final versions = <CrossSiteVersion>[];
    for (final hit in hits) {
      try {
        final detail = await repository.detail(hit);
        final lines = crossSiteLinesOf(detail);
        if (lines.isEmpty) continue;
        versions.add(
          CrossSiteVersion(
            label: crossSiteVersionLabel(
              title: hit.title,
              id: hit.id,
              avId: avId,
            ),
            detail: detail,
            lines: lines,
          ),
        );
      } catch (_) {
        // 某个命中取详情失败，换下一个命中，不拖垮整家平台。
      }
    }
    return CrossSiteProbeResult(
      provider: provider,
      siteId: siteId,
      status: versions.isEmpty
          ? CrossSiteProbeStatus.empty
          : CrossSiteProbeStatus.found,
      versions: versions,
    );
  }
}
