// 挂载/外来库作品「后台补线」服务（2026-12-05 用户三令）：
//
// - 触发即转后台：详情页播放失败（或开页发现全线判死）只
//   往本服务入队一句就走，页面给一句中文状态即可离开——
//   任务挂在应用级单例上，不随详情页销毁取消（用户原话：
//   正常用户看见播不了就退出详情页了，补线不能停在失败页
//   等）。
// - 补到落盘：活线优先写进作品的覆盖层（MountedOverlay-
//   Store，本页本来的修复账），下次任何入口打开先读覆盖
//   层新线；赢家是 py 蜘蛛线（集 id 不是直链、写覆盖层会
//   喂坏下次起播）时退到服务内内存缓存并在结果里注明。
//   绝不改用户 .db 原文件。
// - 失败静默＋删线护栏：补不到不弹窗；只有被探活实证死
//   的线路（probeMountedLineDeath：404/410/域名不存在）
//   才走覆盖层摘除，没验实的（超时/抖动）只记失败账、下
//   次再试。作品、磁力线、其他线路都留着。
// - 治理：同一作品同时只跑一个（按「库路径|行键」单飞，
//   重复入队回同一期约）；全局并发上限（默认 2）；任务状
//   态只在内存里——App 被杀时未完成的任务自然消亡，下次
//   打开同作品失败会重新触发，不留僵尸。
// - 成功提醒：补成且无人当场盯着（入队时 watched 的详情
//   页已销毁）才往 completions 发一条，由提醒呈现器合并
//   成 2 秒自动关的浮层；同一作品只提醒一次，靠覆盖层
//   refillNoticeDone 标记压住。

import 'dart:async';

import 'actress_adapter_repository.dart';
import 'actress_online_detail.dart';
import 'actress_online_lines.dart';
import 'actress_online_parse.dart';
import 'actress_online_sources.dart';
import 'actress_play.dart';
import 'actress_py_lines.dart';
import 'mounted_library.dart';

/// 补线候选探活接缝（测试注入假源；生产走
/// [mountedDefaultRefillProbe]）。
typedef MountedRefillCandidateProbe =
    Future<List<ActressPlayCandidate>> Function(
      AppRepository repository,
      String code,
    );

/// 生产口径的补线探活：与演员库详情页同池——按线路行序
/// 并发查 Dart 在线源（行序表外的源如 18AV 按原序补末
/// 尾）＋py 快源（AVDB、MJV 按番号直达详情、没有搜索
/// 腿）；py 慢源（JavMenu/MemoJav 实测搜索 91–124 秒）
/// 与本地页同口径不进主竞速。命中取流成功才入选，整段
/// 耗时即测速值，回来按测速排「谁先验活谁先播」。
Future<List<ActressPlayCandidate>> mountedDefaultRefillProbe(
  AppRepository repository,
  String avId,
) async {
  final client = ActressOnlineClient();
  final dartById = <String, ActressOnlineSource>{
    for (final source in kActressLineSources) source.id: source,
  };
  const pyFastIds = <String>{'avdb', 'chaoliu'};
  final order = <String>[
    ...kActressLineDisplayOrder,
    for (final source in kActressLineSources)
      if (!kActressLineDisplayOrder.contains(source.id)) source.id,
  ];
  final futures = <Future<ActressPlayCandidate?>>[];
  for (final id in order) {
    final dart = dartById[id];
    if (dart != null) {
      futures.add(_probeOneDartSource(dart, avId, client));
    } else if (pyFastIds.contains(id)) {
      futures.add(_probeOnePySource(repository, id, avId));
    }
  }
  final results = await Future.wait(futures);
  return [for (final result in results) ?result];
}

Future<ActressPlayCandidate?> _probeOneDartSource(
  ActressOnlineSource source,
  String avId,
  ActressOnlineClient client,
) async {
  final watch = Stopwatch()..start();
  final List<OnlineVideoCard> cards;
  try {
    cards = await source.fetchCards(
      primaryId: source.defaultPrimaryId,
      secondaryId: source.defaultSecondaryId,
      query: avId,
      page: 1,
      fetch: client.get,
      postJsonFetch: client.postJson,
    );
  } catch (_) {
    return null;
  }
  try {
    OnlineVideoCard? hit;
    for (final card in cards) {
      if (actressOnlineCardMatches(source: source, card: card, code: avId)) {
        hit = card;
        break;
      }
    }
    if (hit == null) return null;
    final play = await source.resolvePlay(hit, fetch: client.get);
    if (play.streamUrl.trim().isEmpty) return null;
    final built = actressOnlinePlayDetail(source: source, card: hit, play: play);
    return ActressPlayCandidate(
      detail: built.detail,
      episodeIndex: 0,
      probeMs: watch.elapsedMilliseconds,
    );
  } catch (_) {
    return null;
  }
}

/// py 快源探活：走 py 链现行探活（按番号直达详情＋解析
/// 首集），三态里只有 found 入选；候选的详情就是蜘蛛详
/// 情，起播时经仓储 resolve 按其自家 drama 取址（与作品
/// 详情页播 py 线同一路）。
Future<ActressPlayCandidate?> _probeOnePySource(
  AppRepository repository,
  String sourceId,
  String avId,
) async {
  final watch = Stopwatch()..start();
  try {
    final (status, hit) = await actressPyLineProbe(
      repository: repository,
      sourceId: sourceId,
      code: avId,
    );
    if (status != ActressPyLineProbeStatus.found || hit == null) {
      return null;
    }
    if (hit.detail.episodes.isEmpty) return null;
    return ActressPlayCandidate(
      detail: hit.detail,
      episodeIndex: 0,
      probeMs: watch.elapsedMilliseconds,
    );
  } catch (_) {
    return null;
  }
}

/// 一次后台补线的结果（成功才有 candidates/winner；失败
/// 时 removedLines 记摘掉了哪些实证死的线）。
class MountedRefillOutcome {
  const MountedRefillOutcome({
    required this.key,
    required this.mountPath,
    required this.mountName,
    required this.item,
    required this.code,
    required this.success,
    this.candidates = const [],
    this.winner,
    this.persistedToOverlay = false,
    this.removedLines = const [],
  });

  /// 单飞键＝覆盖层键（库路径|行键）。
  final String key;
  final String mountPath;
  final String mountName;
  final MountedLibraryItem item;
  final String code;
  final bool success;

  /// 全部候选（按测速排序），含赢家。
  final List<ActressPlayCandidate> candidates;

  /// 最快的一条（自动起播用）。
  final ActressPlayCandidate? winner;

  /// 活线是否落进了覆盖层（false＝赢家不是直链、只进
  /// 内存缓存，本会话有效）。
  final bool persistedToOverlay;

  /// 失败时被实证死摘掉的线路（进覆盖层删线账的那些）。
  final List<MountedRemovedLine> removedLines;
}

class _RefillTask {
  _RefillTask({
    required this.mountPath,
    required this.mountName,
    required this.item,
    required this.code,
    required this.failedUrl,
    required this.watched,
  });

  final String mountPath;
  final String mountName;
  final MountedLibraryItem item;
  final String code;
  final String? failedUrl;
  bool watched;
  final Completer<MountedRefillOutcome?> completer =
      Completer<MountedRefillOutcome?>();

  String get key => MountedOverlayStore.keyOf(mountPath, item.rowKey);
}

/// 后台补线服务（应用级单例，见文件头治理口径）。
class MountedLineRefillService {
  MountedLineRefillService({
    MountedOverlayStore? overlayStore,
    MountedRefillCandidateProbe? candidateProbe,
    MountedLineDeathProbe? deathProbe,
    AppRepository? repository,
    this.maxConcurrent = 2,
  }) : _overlayStore = overlayStore ?? MountedOverlayStore.instance,
       _candidateProbe = candidateProbe ?? mountedDefaultRefillProbe,
       _deathProbe = deathProbe ?? probeMountedLineDeath,
       _repository = repository ?? actressSharedRepository;

  static final MountedLineRefillService instance = MountedLineRefillService();

  final MountedOverlayStore _overlayStore;
  final MountedRefillCandidateProbe _candidateProbe;
  final MountedLineDeathProbe _deathProbe;
  final AppRepository _repository;
  final int maxConcurrent;

  final Map<String, _RefillTask> _tasks = <String, _RefillTask>{};
  final List<_RefillTask> _queue = <_RefillTask>[];
  int _running = 0;

  /// py 赢家等写不进覆盖层的活线（会话级）：键同单飞键，
  /// 详情页重开时先查这里再认原线（落盘优先、本缓存兜底）。
  final Map<String, List<ActressPlayCandidate>> memoryLines =
      <String, List<ActressPlayCandidate>>{};

  final StreamController<MountedRefillOutcome> _completions =
      StreamController<MountedRefillOutcome>.broadcast();

  /// 补成且需要提醒的完成事件（失败永不发；当场有人盯着
  /// 的、已提醒过的也不发——判定在任务收尾处）。
  Stream<MountedRefillOutcome> get completions => _completions.stream;

  /// 入队一场补线。同作品已有任务在跑/排队时回同一期约
  /// （单飞）；[watched] 表示有详情页正盯着这场补线（它会
  /// 自己应用结果），页面销毁时须调 [unwatch] 交还，任务
  /// 本身不取消。[failedUrl] 是刚播死的那条线（失败删线
  /// 的首要核查对象；不传则核查全部在线线路）。
  Future<MountedRefillOutcome?> enqueue({
    required String mountPath,
    required String mountName,
    required MountedLibraryItem item,
    required String code,
    String? failedUrl,
    bool watched = false,
  }) {
    final key = MountedOverlayStore.keyOf(mountPath, item.rowKey);
    final existing = _tasks[key];
    if (existing != null) {
      if (watched) existing.watched = true;
      return existing.completer.future;
    }
    final task = _RefillTask(
      mountPath: mountPath,
      mountName: mountName,
      item: item,
      code: code,
      failedUrl: failedUrl,
      watched: watched,
    );
    _tasks[key] = task;
    _queue.add(task);
    _pump();
    return task.completer.future;
  }

  /// 盯着这场补线的页面销毁了：任务照跑，只是收尾时按
  /// 「无人盯着」处理（该落盘落盘、该提醒提醒）。
  void unwatch(String mountPath, String rowKey) {
    final task = _tasks[MountedOverlayStore.keyOf(mountPath, rowKey)];
    if (task != null) task.watched = false;
  }

  bool isRunning(String mountPath, String rowKey) =>
      _tasks.containsKey(MountedOverlayStore.keyOf(mountPath, rowKey));

  void _pump() {
    while (_running < maxConcurrent && _queue.isNotEmpty) {
      final task = _queue.removeAt(0);
      _running++;
      unawaited(
        _run(task).whenComplete(() {
          _running--;
          _tasks.remove(task.key);
          _pump();
        }),
      );
    }
  }

  Future<void> _run(_RefillTask task) async {
    MountedRefillOutcome? outcome;
    try {
      outcome = await _execute(task);
    } catch (_) {
      outcome = null;
    }
    if (!task.completer.isCompleted) task.completer.complete(outcome);
    // 提醒判定：成功＋收尾时无人盯着＋这部作品没提醒过，
    // 才发完成事件给呈现器；失败永不发（静默收尾）。
    if (outcome != null && outcome.success && !task.watched) {
      MountedRowOverlay? overlay;
      try {
        overlay = await _overlayStore.read(task.mountPath, task.item.rowKey);
      } catch (_) {
        overlay = null;
      }
      if (overlay?.refillNoticeDone != true) {
        _completions.add(outcome);
      }
    }
  }

  Future<MountedRefillOutcome> _execute(_RefillTask task) async {
    final code = task.code.trim();
    List<ActressPlayCandidate> candidates = const [];
    if (code.isNotEmpty) {
      try {
        candidates = await _candidateProbe(_repository, code);
      } catch (_) {
        candidates = const [];
      }
    }
    final sorted = [...candidates]
      ..sort((a, b) => (a.probeMs ?? 1 << 30).compareTo(b.probeMs ?? 1 << 30));
    if (sorted.isNotEmpty) {
      return _succeed(task, sorted);
    }
    return _fail(task);
  }

  /// 候选集转挂载集（覆盖层落盘的形态）；任一集不是直链
  /// 就整组不可落盘（py 蜘蛛 id 混进去会喂坏下次起播）。
  List<MountedPlayEpisode>? _directEpisodes(ActressPlayCandidate candidate) {
    final episodes = [
      for (final episode in candidate.detail.episodes)
        MountedPlayEpisode(
          name: episode.title,
          url: episode.id,
          sourceLabel: candidate.detail.drama.source,
        ),
    ].where((episode) => episode.url.trim().isNotEmpty).toList();
    if (episodes.isEmpty) return null;
    final allDirect = episodes.every(
      (episode) =>
          episode.url.startsWith('http://') ||
          episode.url.startsWith('https://'),
    );
    return allDirect ? episodes : null;
  }

  Future<MountedRefillOutcome> _succeed(
    _RefillTask task,
    List<ActressPlayCandidate> sorted,
  ) async {
    final winner = sorted.first;
    // 落盘赢家：最快的直链候选（赢家本身是直链就用赢家）。
    List<MountedPlayEpisode>? persistEpisodes;
    for (final candidate in sorted) {
      persistEpisodes = _directEpisodes(candidate);
      if (persistEpisodes != null) break;
    }
    var persisted = false;
    final current =
        await _overlayStore.read(task.mountPath, task.item.rowKey) ??
        const MountedRowOverlay();
    if (persistEpisodes != null) {
      await _overlayStore.write(
        task.mountPath,
        task.item.rowKey,
        current.copyWith(playEpisodes: persistEpisodes, code: task.code),
      );
      persisted = true;
    } else {
      // 写不进覆盖层（赢家是 py 线）：退到会话内存缓存，
      // 本次会话内重开同作品仍能用上（报告里有注明）。
      memoryLines[task.key] = sorted;
    }
    return MountedRefillOutcome(
      key: task.key,
      mountPath: task.mountPath,
      mountName: task.mountName,
      item: task.item,
      code: task.code,
      success: true,
      candidates: sorted,
      winner: winner,
      persistedToOverlay: persisted,
    );
  }

  Future<MountedRefillOutcome> _fail(_RefillTask task) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final current =
        await _overlayStore.read(task.mountPath, task.item.rowKey) ??
        const MountedRowOverlay();
    final effective = task.item.withOverlay(current);
    final episodes = effective.episodes;
    // 核查对象：刚播死的那条优先，没指明就查全部在线线
    // 路。磁力线不在核查内（删的只是实证死的在线线路）。
    final targets = <MountedPlayEpisode>[];
    final failedUrl = (task.failedUrl ?? '').trim();
    if (failedUrl.isNotEmpty) {
      for (final episode in episodes) {
        if (!episode.isMagnet && episode.url.trim() == failedUrl) {
          targets.add(episode);
        }
      }
    }
    if (targets.isEmpty) {
      for (final episode in episodes) {
        if (!episode.isMagnet) targets.add(episode);
      }
    }
    final removed = <MountedRemovedLine>[];
    for (final episode in targets) {
      final verdict = await _deathProbe(episode.url).catchError(
        (_) => const MountedLineDeathVerdict(
          MountedLineDeathKind.unconfirmed,
          '探活异常，没验实',
        ),
      );
      if (verdict.isConfirmedDead) {
        removed.add((url: episode.url, basis: verdict.basis, atMs: now));
      }
    }
    var next = current.copyWith(lastRefillFailAtMs: now);
    if (removed.isNotEmpty) {
      final removedUrls = {for (final row in removed) row.url};
      next = next.copyWith(
        playEpisodes: [
          for (final episode in episodes)
            if (!removedUrls.contains(episode.url)) episode,
        ],
        removedLines: [...current.removedLines, ...removed],
      );
    }
    await _overlayStore.write(task.mountPath, task.item.rowKey, next);
    return MountedRefillOutcome(
      key: task.key,
      mountPath: task.mountPath,
      mountName: task.mountName,
      item: task.item,
      code: task.code,
      success: false,
      removedLines: removed,
    );
  }

  /// 记「这部作品的补好提醒已经给过用户」：呈现器展示完
  /// 调一次；详情页当场亲见补好也调一次（用户已经知道，
  /// 不再弹）。
  Future<void> markNoticeDone(String mountPath, String rowKey) async {
    final current =
        await _overlayStore.read(mountPath, rowKey) ??
        const MountedRowOverlay();
    if (current.refillNoticeDone) return;
    await _overlayStore.write(
      mountPath,
      rowKey,
      current.copyWith(refillNoticeDone: true),
    );
  }
}
