import 'actress_adapter_repository.dart';
import 'actress_crosssite_probe.dart';

// 凡人基点 py 桥（ActressPyBridge 与 MissAV/潮流页签源）整搬
// 后拆居 actress_py_bridge.dart，此处转发保持消费方导入不变。
export 'actress_py_bridge.dart';
import 'actress_adapter_models.dart';
import '../services/py_bridge.dart';
import 'actress_models.dart';
import 'actress_online_sources.dart' show actressCodeKey;

/// py 复用在线源（2026-11-26 六源扩线口径修正）：AVDB、
/// JavMenu、MemoJav、MJV 四源在组装树里已有现成 py 站
/// 源（avdb.py / javmenu.py / memojav.py / chaoliu.py），
/// 不新写 Dart 取流，直接复用既有 py 蜘蛛链做在线线路
/// 查询——与 who's py 链同路子：按番号走仓库
/// searchProgress（蜘蛛 searchContent）→ detail
/// （detailContent）→ resolve（playerContent，parse=0
/// 直链 + dict 头）。状态如实回填线路区/竞速。
/// 第四槽位 2026-11-30 演员库站点更新批起由 MJV 顶替
/// MissAV（照火蚁现行换法：演员库走 MJV；MissAV 的名册/
/// 分类框架/详情页竞速 B 路不动，见本批报告）。
class ActressPyLineSource {
  const ActressPyLineSource({
    required this.id,
    required this.label,
    this.lazy = false,
  });

  /// 蜘蛛 key（同时是 Drama.source / 站点 id）。
  final String id;

  /// 线路区显示名。
  final String label;

  /// 懒查询：默认不自动查、点「点击查询」才查（重源用）。
  final bool lazy;
}

/// py 复用线路表（顺序按 AvPlay「在线播放」页签的提及序：
/// AVDB、JavMenu、MemoJav、MJV——第四位原是 MissAV，
/// 2026-11-30 演员库站点更新批起由 MJV 顶替该槽位，显
/// 示名照火蚁口径 'MJV'、站点/蜘蛛 id 是 'chaoliu'）。
const kActressPyLineSources = <ActressPyLineSource>[
  ActressPyLineSource(id: 'avdb', label: 'AVDB'),
  ActressPyLineSource(id: 'javmenu', label: 'JavMenu'),
  ActressPyLineSource(id: 'memojav', label: 'MemoJav'),
  ActressPyLineSource(id: 'chaoliu', label: 'MJV', lazy: true),
];

/// 竞速里走 py 链的四路（2026-11-30 演员库站点更新批起
/// 加 MJV：chaoliu 蜘蛛按番号直达解析，与探活同口径走
/// [actressPyLineProbe]；MissAV 不在此列：女优页竞速已有
/// who's/MissAV 直达详情的 B 路，不重复查、B 路保留）。
const kActressPyRaceSourceIds = <String>[
  'avdb',
  'javmenu',
  'memojav',
  'chaoliu',
];

/// 慢源表（2026-11-29 渐进接入批）：javmenu、memojav 按番
/// 号实搜耗时 91–124 秒（上一批蜘蛛实拉实证），远超跨站探
/// 活单站 10 秒与竞速链总预算 45 秒——在那两条短预算链里
/// 它们必然被超时误杀成「未找到」，资源明明有（SSIS-001
/// 在 javmenu 实搜 23 命中）。这两家只在自动接入/在线播放
/// 区这一路单独放长时限后台探（见 [kActressSlowPyLineTimeout]），
/// 不动跨站探活与竞速链的既有预算。
///
/// chaoliu（MJV）不进慢源表（2026-11-30 站点更新批核
/// 实）：慢源口径针对的是「走蜘蛛 search 的源」——chaoliu
/// 在 py 线路探活里与 MissAV 同形态、不走搜索，是按番号
/// 直达详情（detail 吃 code_<番号>、蜘蛛内部先查索引
/// buckets，见 [actressPyLineProbe] 与 ActressPyBridge.
/// playChaoliuIndex 的既有生产路径），没有 91–124 秒的
/// 搜索腿可放长；它唯一走搜索的现拉线（playChaoliuLive，
/// 整链约 45 秒）在桥上自带独立超时预算、不经本探活。
/// 与火蚁慢源表（同为 javmenu/memojav 两家）一致。
const kActressSlowPyLineSourceIds = <String>{'javmenu', 'memojav'};

/// 慢源在自动接入/在线播放区的探活总时限：覆盖实测最慢的
/// 124 秒还留余量。只用在这一路（详情页慢源后台探活与在线
/// 播放区 py 行），超时按 failed 论（标「搜索失败」），不
/// 许拖到无限等、也不许冒充未找到。
const kActressSlowPyLineTimeout = Duration(seconds: 150);

bool actressIsSlowPyLineSource(String sourceId) =>
    kActressSlowPyLineSourceIds.contains(sourceId);

/// 一次 py 链命中的全套：命中的剧目、详情（集的 id 是蜘蛛
/// 播放 id）、已解析的播放计划（直链 + 头）。
class ActressPyLineHit {
  const ActressPyLineHit({
    required this.drama,
    required this.detail,
    required this.plan,
  });

  final Drama drama;
  final DramaDetail detail;
  final PlaybackPlan plan;
}

/// py 链探活三态：found 有可播线路；empty 搜索/详情/
/// 解析都跑通了但真没有（对不上番号、无集数、只有解析型
/// 计划）；failed 是某一步抛错（网络/蜘蛛异常）——线路区
/// 必须分开显示，不许把 failed 装成「未找到」（2026-11-28
/// 用户令）。
enum ActressPyLineProbeStatus { found, empty, failed }

/// 按番号在 py 链里探一条可播线路（[actressPyLineHit] 的
/// 三态版）：
/// - MissAV 特殊：蜘蛛按番号直达详情（detailContent 吃番
///   号本身，与女优页竞速 B 路同口径），不走搜索；
/// - MJV 特殊（2026-11-30 演员库站点更新批）：chaoliu 蜘
///   蛛按番号直达详情（detailContent 吃 'code_<番号>'、回
///   一集「正片$jpcode:<番号>」，resolve 时蜘蛛内部按番号
///   解址），同样不走搜索——与 ActressPyBridge.
///   playChaoliuIndex 的既有生产路径同一入口；
/// - 其余三源：先 searchProgress 按番号搜，标题或 id 归一
///   后含番号才认命中（对不上不算找到、不拿别片充数），
///   再 detail + resolve 首集；
/// - resolve 出解析型计划（needsParse）或空地址都算没查
///   到（线路只认 parse=0 真直链，与全壳口径一致）；
/// - 任一步抛错回 failed + null，不编线路。
/// - [timeout]：整段探活（搜+详情+解析）的总时限，超时按
///   failed 论；不传时不限时（既有调用方口径不变）。慢源在
///   自动接入/在线播放区传 [kActressSlowPyLineTimeout]。
Future<(ActressPyLineProbeStatus, ActressPyLineHit?)> actressPyLineProbe({
  required AppRepository repository,
  required String sourceId,
  required String code,
  Duration? timeout,
}) {
  Future<(ActressPyLineProbeStatus, ActressPyLineHit?)> run() =>
      _actressPyLineProbeRun(
        repository: repository,
        sourceId: sourceId,
        code: code,
      );
  if (timeout == null) return run();
  // 长时限探活（慢源）除了整段总时限，还要把桥单步时限同
  // 步放长到同一量级：javmenu/memojav 单次 searchContent
  // 本身实测 91–124 秒，只放总时限会被桥默认 70 秒单步硬
  // 顶先掐断、还连带 dispose 蜘蛛（2026-11-29 搜索腿修复
  // 批）。区作用域只罩住本探活的异步链：同链的 search/
  // detail/resolve 三步都吃长值，链外一切调用（含并发的
  // 快源探活与竞速）仍是默认 70 秒。
  return PyBridge.withStepTimeout(timeout, run).timeout(
    timeout,
    onTimeout: () => (ActressPyLineProbeStatus.failed, null),
  );
}

Future<(ActressPyLineProbeStatus, ActressPyLineHit?)>
_actressPyLineProbeRun({
  required AppRepository repository,
  required String sourceId,
  required String code,
}) async {
  final target = actressCodeKey(code);
  if (target.isEmpty) return (ActressPyLineProbeStatus.empty, null);
  try {
    Drama? drama;
    if (sourceId == 'missav') {
      drama = Drama(id: code.trim(), source: 'missav', title: code.trim());
    } else if (sourceId == 'chaoliu') {
      drama = Drama(
        id: 'code_${code.trim()}',
        source: 'chaoliu',
        title: code.trim(),
      );
    } else {
      final page = await repository.searchProgress(sourceId, code.trim());
      for (final item in page.items) {
        // 序号前缀兼容（2026-11-29）：旧包含判定之外，标题/id
        // 提出来的番号与目标等价键集合有交集也认。
        final hitCode = extractAvId(title: item.title, id: item.id);
        if (actressCodeKey(item.title).contains(target) ||
            actressCodeKey(item.id).contains(target) ||
            (hitCode != null && avCodeKeysOverlap(hitCode, code))) {
          drama = item;
          break;
        }
      }
      if (drama == null) return (ActressPyLineProbeStatus.empty, null);
    }
    final detail = await repository.detail(drama);
    if (detail.episodes.isEmpty) {
      return (ActressPyLineProbeStatus.empty, null);
    }
    final plan = await repository.resolve(drama, detail.episodes.first);
    if (plan.needsParse || plan.url.trim().isEmpty) {
      return (ActressPyLineProbeStatus.empty, null);
    }
    return (
      ActressPyLineProbeStatus.found,
      ActressPyLineHit(drama: drama, detail: detail, plan: plan),
    );
  } catch (_) {
    return (ActressPyLineProbeStatus.failed, null);
  }
}

/// 按番号在 py 链里查一条可播线路：探活的兼容包装，命中
/// 回全套、其余（真没有/失败）一律回 null，不抛错、不编
/// 线路。需要区分失败与没有的调用方用 [actressPyLineProbe]。
Future<ActressPyLineHit?> actressPyLineHit({
  required AppRepository repository,
  required String sourceId,
  required String code,
  Duration? timeout,
}) async {
  final (_, hit) = await actressPyLineProbe(
    repository: repository,
    sourceId: sourceId,
    code: code,
    timeout: timeout,
  );
  return hit;
}

/// py 命中转直链详情（线路区点播用，形状与
/// actressOnlinePlayDetail 一致：direct 集 + 播放头，交给
/// 正式播放器起播）。
DramaDetail actressPyLineDetail({
  required ActressPyLineSource source,
  required String code,
  required ActressPyLineHit hit,
}) {
  final title = hit.drama.title.isNotEmpty ? hit.drama.title : code;
  final drama = Drama(
    id: hit.drama.id,
    source: source.id,
    sourceId: hit.drama.id,
    title: title,
    cover: hit.drama.cover,
    tags: [code],
  );
  return DramaDetail(
    drama,
    [
      Episode({
        'id': hit.plan.url,
        'title': '正片',
        'direct': true,
        'headers': hit.plan.headers,
      }, 1),
    ],
    backdrop: hit.drama.cover,
  );
}
