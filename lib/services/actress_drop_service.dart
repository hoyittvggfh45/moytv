/// 游戏爆女优男优系统（2026-11-27 定版方案、2026-11-29 用户
/// 令复活落进现行挂机游戏）：打怪/推图/爬塔/狩猎按概率掉
/// 「演员」，掉一位少一位，按共用库名册爆完为止，永不重复；
/// 爆到即自动入库（收藏集落盘），不需要再点确认领取。
///
/// 分工：概率管「何时掉」，队列管「掉谁」——
/// - 掉率：普通杀敌 [actressDropKillRate]、精英（爬塔）
///   [actressDropEliteRate]，另有连续未掉落保底（普通第
///   20 次、精英第 5 次击杀必掉，计数落盘跨重启保留）、
///   推图通关必掉（rollOnChapterClear
///   取队列下一位）、首领击杀必掉「绑定的那一位」
///   （rollOnBossBound，见 Boss 绑定）。
/// - 队列：掉落池 = 当前生效女优库演员表里「有作品」的那部分
///   （运行时从实际库读，ActressLibraryDbFallback 的 dropPool
///   op；作品数为 0 的不进池，2026-12-03 用户令，见
///   [ActressDropService.droppablePool]），按每位演员库里实际
///   存的作品数升序排（最少先爆、最多最后爆），同数按名字定序。队列是（库作品数, 已收藏集）的纯函数：
///   同一个库重启重算结果一字不差；收藏集落盘持久，已爆过
///   的从队列里剔除，换库也不会把爆过的人再爆一遍。Boss
///   绑定掉落与小怪随机掉落共用这一份收藏账，不双爆。
/// - 身份：名册的唯一键就是人名归一键（actressNameKey，与
///   名单/作品链同口径），收藏集按登记名存、按归一键对位。
///
/// Boss 绑定（2026-11-29 追加令）：Boss 绑定一位具体的演员
/// ——绑定者 = 队列序里第一位「有形象图」的未收藏者；形象
/// 图口径：有真人头像用真头像；没头像的（素人口径，库里
/// 没有单独的素人标记字段，无头像者即按此路走）用她本人
/// 作品的随机影片图；连带图作品都没有的，不入 Boss 人选
/// （掉落池里可留，出卡无图如实呈现）。打死 Boss 必爆绑
/// 定者；绑定者被别的路爆走/入库后，Boss 自动换绑下一位
/// 未收藏候选。每次绑定从怪身组里随机配一款身（人首蛇身/
/// 兽身/蛛身/蚁身等，见 game_boss_figure 的怪身表），同一
/// 次绑定内身与图都定死不闪烁，换绑可换身可重抽图。
///
/// 收藏只存 App 本地（SharedPreferences），女优库只读、绝
/// 不回写。界面只许显「已收集 N / 共 M」，不许露队列顺序
/// 与下一位是谁（Boss 绑定者是明牌——人头与名牌就挂在他
/// 身上，不在此限）。
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../actress/actress_library_db.dart';
import '../actress/actress_models.dart' show actressNameKey;
import 'cultivation.dart';

/// 普通杀敌掉率：5%（2026-11-30 提速：0.5% → 5%）。
const double actressDropKillRate = 0.05;

/// 精英杀敌掉率（爬塔）：30%（2026-11-30 提速：10% → 30%）。
const double actressDropEliteRate = 0.30;

/// 普通杀敌掉落保底：连续未掉落到第 20 次击杀时必掉
/// （计数落盘，见 ActressDropService.rollOnKill）。
const int actressDropKillPityLimit = 20;

/// 精英杀敌掉落保底：连续未掉落到第 5 次击杀时必掉。
const int actressDropElitePityLimit = 5;

/// 掉落池里的一位演员（队列元素）。
class ActressDropEntry {
  /// 登记名（库内原名，出卡/名牌/收藏对位都用它）。
  final String name;

  /// 真人头像地址（库里现成值，可空）。
  final String avatar;

  /// 性别（库里 sex 值：female/male/空）。
  final String sex;

  /// 库里实际存的作品数（队列排序依据；-1 = 未知）。
  final int workCount;

  /// 本人作品封面候选（只给没头像的人凑，出自她名下作品，
  /// 最多 8 张；有头像的人为空）。
  final List<String> workImages;

  const ActressDropEntry({
    required this.name,
    this.avatar = '',
    this.sex = '',
    this.workCount = 0,
    this.workImages = const [],
  });

  /// 名册唯一键（人名归一键）。
  String get key => actressNameKey(name);

  /// 有真人头像。
  bool get hasRealAvatar => avatar.isNotEmpty;

  /// 有本人作品图可顶形象图（素人路）。
  bool get hasWorkImage => workImages.isNotEmpty;

  /// 能当 Boss：有真头像，或有本人作品图。
  bool get bossEligible => hasRealAvatar || hasWorkImage;
}

/// 形象图来源路（出卡/Boss 人头共用一套判定）。
enum ActressDropImageKind {
  /// 本人真人头像。
  realAvatar,

  /// 本人作品影片图（素人路）。
  workImage,

  /// 无图（不编造，出卡按无图口径如实呈现）。
  none,
}

/// 一次形象图判定结果。
class ActressDropImage {
  final String url;
  final ActressDropImageKind kind;

  const ActressDropImage(this.url, this.kind);

  static const none = ActressDropImage('', ActressDropImageKind.none);
}

/// 掉落池来源（生产走真库，测试注入夹具）。
/// 返回 null = 库不可用（没导入/打不开），与「空名册」分开。
abstract class ActressDropPoolSource {
  Future<List<ActressDropEntry>?> loadPool();
}

/// 真库池来源：走演员库只读桥的 dropPool op（实际作品数现算）。
class DbActressDropPoolSource implements ActressDropPoolSource {
  DbActressDropPoolSource([ActressLibraryDbFallback? fallback])
    : _fallback = fallback ?? ActressLibraryDbFallback.shared;

  final ActressLibraryDbFallback _fallback;

  @override
  Future<List<ActressDropEntry>?> loadPool() async {
    final result = await _fallback.handle({'op': 'dropPool'});
    if (result['ok'] != true) return null;
    return [
      for (final row in (result['pool'] as List? ?? const []))
        ActressDropEntry(
          name: (row as Map)['name']?.toString() ?? '',
          avatar: row['avatar']?.toString() ?? '',
          sex: row['sex']?.toString() ?? '',
          workCount: (row['count'] as num?)?.toInt() ?? 0,
          workImages: [
            for (final img in (row['images'] as List? ?? const []))
              img?.toString() ?? '',
          ].where((img) => img.isNotEmpty).toList(),
        ),
    ]..removeWhere((entry) => entry.name.isEmpty);
  }
}

/// 爆女优男优服务：掉率判定、队列推进、收藏落盘、Boss 绑定。
class ActressDropService extends ChangeNotifier {
  ActressDropService._();

  static final ActressDropService instance = ActressDropService._();

  /// 测试用：注入池来源与随机源。
  @visibleForTesting
  factory ActressDropService.forTest({
    required ActressDropPoolSource source,
    math.Random? random,
  }) {
    final service = ActressDropService._();
    service._source = source;
    if (random != null) service._random = random;
    return service;
  }

  /// 测试用：给单例注入池来源与随机源并重置。
  @visibleForTesting
  void configureForTest({
    ActressDropPoolSource? source,
    math.Random? random,
  }) {
    if (source != null) _source = source;
    if (random != null) _random = random;
    _initFuture = null;
    _initialized = false;
    _poolLoaded = false;
    _pool = const [];
    _sortedQueue = const [];
    _collectedOrder.clear();
    _collectedKeys.clear();
    _bossBodyIndex = null;
    _bossHeadMemo = null;
    _cardImageMemo.clear();
    _killMissStreak = 0;
    _eliteMissStreak = 0;
    totalDrops = 0;
  }

  static const _collectedKey = 'actress_drop_collected';
  static const _totalDropsKey = 'actress_drop_total_drops';

  /// 保底计数落盘键：普通/精英各自的「连续未掉落击杀数」。
  static const _killMissStreakKey = 'actress_drop_kill_miss_streak';
  static const _eliteMissStreakKey = 'actress_drop_elite_miss_streak';

  ActressDropPoolSource _source = DbActressDropPoolSource();
  math.Random _random = math.Random();

  Future<void>? _initFuture;
  bool _initialized = false;
  bool _poolLoaded = false;
  List<ActressDropEntry> _pool = const [];

  /// 已排序的掉落队列（池重读时才重算，roll 时不重排）。
  List<ActressDropEntry> _sortedQueue = const [];

  /// 已收藏名单（爆出顺序，存登记名）：落盘的权威顺序。
  final List<String> _collectedOrder = <String>[];

  /// 已收藏归一键集（对位判定用）。
  final Set<String> _collectedKeys = <String>{};

  /// 当前 Boss 绑定的配身序号（绑定者归一键 -> 怪身表下标）：
  /// 绑定一换就重抽，绑定不变恒定（不闪烁换身）。
  String? _bossBodyKey;
  int? _bossBodyIndex;

  /// 当前 Boss 人头图备忘（绑定者归一键 -> 图）：一次绑定内
  /// 定一张，换绑重抽。
  String? _bossHeadKey;
  ActressDropImage? _bossHeadMemo;

  /// 出卡图备忘（归一键 -> 图）：一次掉落定一张，卡片重建
  /// 不换图；同一人不会二爆，备忘天然只用一次。
  final Map<String, ActressDropImage> _cardImageMemo = {};

  /// 累计掉落次数（与已收藏数恒等，留作对账）。
  int totalDrops = 0;

  /// 保底计数：普通/精英各自连续未掉落的击杀数（落盘，
  /// 跨重启保留；任一路径真掉落后两路一起清零）。
  int _killMissStreak = 0;
  int _eliteMissStreak = 0;

  /// 测试用：当前普通保底计数。
  @visibleForTesting
  int get killMissStreakForTest => _killMissStreak;

  /// 测试用：当前精英保底计数。
  @visibleForTesting
  int get eliteMissStreakForTest => _eliteMissStreak;

  /// 测试用：预置保底计数（模拟已经连着多次没掉），同步落盘。
  @visibleForTesting
  Future<void> setMissStreaksForTest({int kill = 0, int elite = 0}) async {
    _killMissStreak = kill;
    _eliteMissStreak = elite;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setInt(_killMissStreakKey, kill);
      await sp.setInt(_eliteMissStreakKey, elite);
    } catch (_) {}
  }

  /// 初始化是否跑完（池读没读到都算跑完）。
  bool get initialized => _initialized;

  /// 池是否已从库里读到（没读到 = 库不可用，掉落暂停）。
  bool get poolLoaded => _poolLoaded;

  /// 池总数（掉落池人数，运行时读，不写死）：可掉落的 + 改口径
  /// 之前已经爆到的（老收藏里作品数为 0 的那批人不进掉落池，
  /// 但也不能让「已收集」越过总数）。
  int get poolTotal {
    if (!_poolLoaded) return _pool.length;
    final droppableKeys = {for (final entry in _sortedQueue) entry.key};
    var legacy = 0;
    for (final key in _collectedKeys) {
      if (!droppableKeys.contains(key)) legacy++;
    }
    return _sortedQueue.length + legacy;
  }

  /// 已收藏数。
  int get collectedCount => _collectedKeys.length;

  /// 池已爆完（读到池且队列已空）。
  bool get poolExhausted =>
      _poolLoaded && _sortedQueue.isNotEmpty && remainingCount == 0;

  /// 队列里还没爆的人数（只数掉落池里能爆的）。
  int get remainingCount => _sortedQueue
      .where((entry) => !_collectedKeys.contains(entry.key))
      .length;

  /// 有真人头像的人数（Boss 人选池的一部分，报告/对账用）。
  int get realAvatarCount => _pool.where((e) => e.hasRealAvatar).length;

  /// 能当 Boss 的人数（有真头像 + 有本人作品图）。
  int get bossCandidateCount => _pool.where((e) => e.bossEligible).length;

  /// 进度文案：「已收集 N / 共 M」；池没读到时只显已收藏数。
  String get progressLabel =>
      _poolLoaded ? '已收集 $collectedCount / 共 $poolTotal' : '已收集 $collectedCount';

  /// 是否已爆到（按登记名或任意同键拼写判定）。
  bool isCollected(String name) =>
      _collectedKeys.contains(actressNameKey(name));

  /// 已收藏名单（爆出顺序，登记名）。
  List<String> get collectedNames => List.unmodifiable(_collectedOrder);

  /// 队列下一位（内部用，界面不许显）。池没读到/已爆完为空。
  ActressDropEntry? get _nextInQueue {
    for (final entry in _sortedQueue) {
      if (!_collectedKeys.contains(entry.key)) return entry;
    }
    return null;
  }

  /// 当前 Boss 绑定者：队列序里第一位未收藏且能当 Boss 的人。
  /// 绑定是（池, 收藏集）的纯函数——绑定者入库后自动换绑
  /// 下一位，重启重算一字不差。
  ActressDropEntry? get bossBinding {
    if (!_poolLoaded) return null;
    for (final entry in _sortedQueue) {
      if (entry.bossEligible && !_collectedKeys.contains(entry.key)) {
        return entry;
      }
    }
    return null;
  }

  /// 当前 Boss 的配身序号（怪身表下标）：绑定不变恒定，
  /// 换绑重抽。没有绑定时为空。
  int? get bossBodyIndex {
    final binding = bossBinding;
    if (binding == null) return null;
    if (_bossBodyKey != binding.key || _bossBodyIndex == null) {
      _bossBodyKey = binding.key;
      // 怪身组规模由 game_boss_figure 的怪身表定（4 款）；
      // 服务只管出序号，表外序号由呈现层取余兜底。
      _bossBodyIndex = _random.nextInt(bossBodyVariants);
    }
    return _bossBodyIndex;
  }

  /// 怪身组规模（与 game_boss_figure 的 gameBossBodies 对齐）。
  static const int bossBodyVariants = 4;

  /// 形象图判定（纯函数，可单测）：有真头像用真头像；没头
  /// 像有本人作品图就随机抽一张（素人路）；都没有回无图。
  /// [pick] 只在抽作品图时用，注入便于测试定序。
  static ActressDropImage resolveImage(
    ActressDropEntry entry, {
    int Function(int max)? pick,
  }) {
    if (entry.hasRealAvatar) {
      return ActressDropImage(entry.avatar, ActressDropImageKind.realAvatar);
    }
    if (entry.hasWorkImage) {
      final choose = pick ?? math.Random().nextInt;
      final url = entry.workImages[choose(entry.workImages.length)];
      return ActressDropImage(url, ActressDropImageKind.workImage);
    }
    return ActressDropImage.none;
  }

  /// 当前 Boss 的人头图：一次绑定内定一张（备忘），换绑重抽。
  ActressDropImage? get bossHeadImage {
    final binding = bossBinding;
    if (binding == null) return null;
    if (_bossHeadKey != binding.key || _bossHeadMemo == null) {
      _bossHeadKey = binding.key;
      _bossHeadMemo = resolveImage(
        binding,
        pick: _random.nextInt,
      );
    }
    return _bossHeadMemo;
  }

  /// 掉落出卡图：掉落那一刻定一张（备忘），卡片重建不换图。
  ActressDropImage cardImageFor(ActressDropEntry entry) {
    return _cardImageMemo.putIfAbsent(
      entry.key,
      () => resolveImage(entry, pick: _random.nextInt),
    );
  }

  /// 收藏视图用的图（名单口径，稳定不随机）：真头像优先，
  /// 没头像用本人作品图第一张，都没有为空（无图如实呈现）。
  static String collectedImageUrl(ActressDropEntry entry) {
    if (entry.hasRealAvatar) return entry.avatar;
    if (entry.hasWorkImage) return entry.workImages.first;
    return '';
  }

  /// 掉落池过滤（2026-12-03 用户令「作品 0 的不爆」）：库里
  /// 一部作品都没有的人不进掉落队列——Boss 绑定、小怪随机、
  /// 推图必掉三条路都走这份队列，一并生效。
  /// 作品数未知（-1，库没给计数表）不算 0，照旧可爆；整池都
  /// 被滤空（老库算不出作品数）时退回全池，不让游戏卡死。
  static List<ActressDropEntry> droppablePool(List<ActressDropEntry> pool) {
    final kept = [
      for (final entry in pool)
        if (entry.workCount != 0) entry,
    ];
    return kept.isEmpty ? pool : kept;
  }

  /// 掉落队列排序：（作品数升序, 名字升序）——纯函数，同一个
  /// 库每次算出来一字不差，重启不重排、不跳人。
  static List<ActressDropEntry> sortQueue(List<ActressDropEntry> pool) {
    return [...pool]..sort((a, b) {
      final byCount = a.workCount.compareTo(b.workCount);
      return byCount != 0 ? byCount : a.name.compareTo(b.name);
    });
  }

  /// 已收藏演员的池条目（收藏页拿头像/作品数用）：按爆出
  /// 顺序，最新爆的在前。池没读到时只有名字（作品数 -1 表
  /// 示未知，界面别拿 -1 当真数显）。
  List<ActressDropEntry> get collectedEntries {
    final byKey = {for (final entry in _pool) entry.key: entry};
    return [
      for (final name in _collectedOrder.reversed)
        byKey[actressNameKey(name)] ??
            ActressDropEntry(name: name, workCount: -1),
    ];
  }

  Future<void> ensureInitialized() => _initFuture ??= _load();

  Future<void> _load() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final saved = sp.getStringList(_collectedKey) ?? const [];
      _collectedOrder
        ..clear()
        ..addAll(saved.where((name) => name.isNotEmpty));
      _collectedKeys
        ..clear()
        ..addAll(_collectedOrder.map(actressNameKey));
      totalDrops = sp.getInt(_totalDropsKey) ?? _collectedOrder.length;
      _killMissStreak = sp.getInt(_killMissStreakKey) ?? 0;
      _eliteMissStreak = sp.getInt(_eliteMissStreakKey) ?? 0;
    } catch (_) {
      // 读盘失败退化为空收藏，不拖住游戏与演员库。
    }
    await reloadPool();
    _initialized = true;
    notifyListeners();
  }

  /// （重）读掉落池：换库后调，队列按新库作品数重算，
  /// 已收藏集不动（爆过的人永不再爆）。来源回 null（库不
  /// 可用）时池标未读到，掉落暂停、不报错。
  Future<void> reloadPool() async {
    try {
      final pool = await _source.loadPool();
      if (pool == null) {
        _poolLoaded = false;
        _pool = const [];
        _sortedQueue = const [];
      } else {
        _pool = pool;
        _sortedQueue = sortQueue(droppablePool(pool));
        _poolLoaded = true;
      }
    } catch (_) {
      _poolLoaded = false;
    }
    notifyListeners();
  }

  /// 普通杀敌 roll：按 [actressDropKillRate] 判定；
  /// 爬塔按精英率 [actressDropEliteRate]。
  ///
  /// 保底：普通/精英各自维护「连续未掉落击杀数」（落盘、
  /// 跨重启保留）——计数已攒到上限前一位（普通 19、精英
  /// 4）时，本次（第 20 / 第 5 次）击杀必掉，不再掷概率；
  /// 概率未中计数 +1，任一路径真掉落后两路计数清零（见
  /// [_collect]）。池没读到时直接回 null，不计数不消耗；
  /// 计数读写失败只吞错，不拖垮掉落主流程。
  Future<ActressDropEntry?> rollOnKill({bool elite = false}) async {
    await ensureInitialized();
    if (!_poolLoaded) return null;
    final limit = elite ? actressDropElitePityLimit : actressDropKillPityLimit;
    final streak = elite ? _eliteMissStreak : _killMissStreak;
    if (streak >= limit - 1) return _dropNext();
    final rate = elite ? actressDropEliteRate : actressDropKillRate;
    if (_random.nextDouble() < rate) return _dropNext();
    await _bumpMissStreak(elite: elite);
    return null;
  }

  /// 保底计数 +1 并落盘（失败只吞错）。
  Future<void> _bumpMissStreak({required bool elite}) async {
    if (elite) {
      _eliteMissStreak++;
    } else {
      _killMissStreak++;
    }
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setInt(
        elite ? _eliteMissStreakKey : _killMissStreakKey,
        elite ? _eliteMissStreak : _killMissStreak,
      );
    } catch (_) {}
  }

  /// 掉落成功后两路保底计数清零并落盘（失败只吞错）。
  Future<void> _resetMissStreaks() async {
    if (_killMissStreak == 0 && _eliteMissStreak == 0) return;
    _killMissStreak = 0;
    _eliteMissStreak = 0;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setInt(_killMissStreakKey, 0);
      await sp.setInt(_eliteMissStreakKey, 0);
    } catch (_) {}
  }

  /// 推图通关：必掉队列下一位（池空/未读到除外）。
  Future<ActressDropEntry?> rollOnChapterClear() async {
    await ensureInitialized();
    if (!_poolLoaded) return null;
    return _dropNext();
  }

  /// 首领击杀：必掉当前绑定的那一位（没绑定除外）。
  /// 绑定的就是明牌那位，不走队列随机。
  Future<ActressDropEntry?> rollOnBossBound() async {
    await ensureInitialized();
    if (!_poolLoaded) return null;
    final binding = bossBinding;
    if (binding == null) return null;
    return _collect(binding);
  }

  /// 从队列头取下一位、记进收藏集并落盘。队列空返回 null。
  Future<ActressDropEntry?> _dropNext() async {
    final next = _nextInQueue;
    if (next == null) return null;
    return _collect(next);
  }

  /// 把一位记进收藏集并落盘（自动入库）：掉落即收藏，
  /// 不需要任何确认动作。已收藏的重复调用直接回原条目外
  /// 的 null（不双爆、不重复记账）。新人入库同时给修为
  /// 入账（2026-11-29 燃料更换：境界推进由收藏驱动，
  /// 每入库 1 人 +actressCollectionXpPerPerson 修为；
  /// 入账失败不拖垮掉落本身）。
  Future<ActressDropEntry?> _collect(ActressDropEntry entry) async {
    if (_collectedKeys.contains(entry.key)) return null;
    _collectedKeys.add(entry.key);
    _collectedOrder.add(entry.name);
    totalDrops++;
    // 出卡图在掉落这一刻定死。
    cardImageFor(entry);
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setStringList(_collectedKey, _collectedOrder);
      await sp.setInt(_totalDropsKey, totalDrops);
    } catch (_) {}
    // 真掉落（新人入库）→ 保底计数清零。
    await _resetMissStreaks();
    try {
      await CultivationService.instance.addActressCollected();
    } catch (_) {}
    return entry;
  }

  /// 测试用：清掉内存与落盘的收藏数据。
  @visibleForTesting
  Future<void> resetForTest() async {
    _initFuture = null;
    _initialized = false;
    _poolLoaded = false;
    _pool = const [];
    _sortedQueue = const [];
    _collectedOrder.clear();
    _collectedKeys.clear();
    _bossBodyKey = null;
    _bossBodyIndex = null;
    _bossHeadKey = null;
    _bossHeadMemo = null;
    _cardImageMemo.clear();
    _killMissStreak = 0;
    _eliteMissStreak = 0;
    totalDrops = 0;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.remove(_collectedKey);
      await sp.remove(_totalDropsKey);
      await sp.remove(_killMissStreakKey);
      await sp.remove(_eliteMissStreakKey);
    } catch (_) {}
  }
}
