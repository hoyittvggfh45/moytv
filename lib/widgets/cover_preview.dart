import 'dart:async';

import 'package:flutter/material.dart';

import '../services/film_strip_preview_preferences.dart';
import '../services/native_player.dart';
import '../services/preview_player_budget.dart';
import 'film_strip/film_strip_preview.dart'
    show FilmStripSource, kFilmStripPreviewLoop, kFilmStripResolveTimeout;

/// 封面预览取流：回可直接交给 NativePlayer 的地址，失败回 null。
typedef CoverPreviewResolver = Future<FilmStripSource?> Function();

/// 可见比例达到此值才算候选（卡片大半在屏内）。
const double kCoverPreviewMinRatio = 0.6;

/// 停留多久才起播：快速滑动路过的卡不取流，防请求风暴（弱网降级）。
const Duration kCoverPreviewDwell = Duration(milliseconds: 600);

/// 取流失败冷却：同一 id 冷却期内不再试，留封面。
const Duration kCoverPreviewFailCooldown = Duration(minutes: 5);

/// 候选挑选（纯函数，可单测）：可见比例 ≥[kCoverPreviewMinRatio]
/// 且停留够久的，按比例降序（同比例停留久的先）取前 [cap] 个。
List<String> coverPreviewPickedIds({
  required Map<String, ({double ratio, Duration dwell})> candidates,
  required int cap,
}) {
  if (cap <= 0) return const [];
  final eligible = [
    for (final entry in candidates.entries)
      if (entry.value.ratio >= kCoverPreviewMinRatio &&
          entry.value.dwell >= kCoverPreviewDwell)
        entry,
  ]..sort((a, b) {
      final byRatio = b.value.ratio.compareTo(a.value.ratio);
      return byRatio != 0
          ? byRatio
          : b.value.dwell.compareTo(a.value.dwell);
    });
  return [for (final entry in eligible.take(cap)) entry.key];
}

/// 全局封面预览协调：所有视频列表卡片共用一个名额池，
/// 同屏并发与 hero/胶片带合并计 ≤[PreviewPlayerBudget.maxTotal]，
/// hero 与胶片带优先，封面预览用剩下的名额。
class CoverPreviewCoordinator {
  CoverPreviewCoordinator._();
  static final CoverPreviewCoordinator instance = CoverPreviewCoordinator._();

  final _entries = <String, _CoverPreviewEntry>{};
  final _failedAt = <String, DateTime>{};
  Timer? _pollTimer;

  void _register(String id, _CoverPreviewEntry entry) {
    _entries[id] = entry;
    _pollTimer ??= Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => _sync(),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
  }

  void _unregister(String id, _CoverPreviewEntry entry) {
    if (_entries[id] == entry) _entries.remove(id);
    if (_entries.isEmpty) {
      _pollTimer?.cancel();
      _pollTimer = null;
    }
    _sync();
  }

  void _markFailed(String id) => _failedAt[id] = DateTime.now();

  bool _inCooldown(String id) {
    final at = _failedAt[id];
    return at != null &&
        DateTime.now().difference(at) < kCoverPreviewFailCooldown;
  }

  void _sync() {
    if (_entries.isEmpty) return;
    final now = DateTime.now();
    final candidates = <String, ({double ratio, Duration dwell})>{};
    for (final entry in _entries.entries) {
      final ratio = entry.value.visibleRatio();
      entry.value.noteRatio(ratio, now);
      candidates[entry.key] = (
        ratio: ratio,
        dwell: entry.value.dwell(now),
      );
    }
    final picked = coverPreviewPickedIds(
      candidates: candidates,
      cap: PreviewPlayerBudget.instance.coverCap,
    ).toSet();
    for (final entry in _entries.entries) {
      final want =
          picked.contains(entry.key) && !_inCooldown(entry.key);
      entry.value.setWanted(want);
    }
  }

  @visibleForTesting
  void resetForTest() {
    _entries.clear();
    _failedAt.clear();
    _pollTimer?.cancel();
    _pollTimer = null;
  }
}

abstract class _CoverPreviewEntry {
  double visibleRatio();
  void noteRatio(double ratio, DateTime now);
  Duration dwell(DateTime now);
  void setWanted(bool wanted);
}

/// 封面预览层：叠在封面图上，协调器给名额时卡内静音播片头
/// （10 秒回卷循环），滚出/离页/切后台/关开关立即停播释放，
/// 取流失败留封面并进冷却。成人卡同样预览（门禁在进区层）。
class CoverPreviewLayer extends StatefulWidget {
  const CoverPreviewLayer({
    super.key,
    required this.previewId,
    required this.resolve,
  });

  /// 全局唯一 id（站+作品），协调与失败冷却按它记账。
  final String previewId;
  final CoverPreviewResolver resolve;

  @override
  State<CoverPreviewLayer> createState() => _CoverPreviewLayerState();
}

class _CoverPreviewLayerState extends State<CoverPreviewLayer>
    with WidgetsBindingObserver
    implements _CoverPreviewEntry {
  NativePlayer? _player;
  Timer? _loopTimer;
  bool _resolving = false;
  bool _wanted = false;
  bool _appActive = true;
  int _generation = 0;
  DateTime? _visibleSince;

  bool get _enabled =>
      FilmStripPreviewPreferences.instance.loaded &&
      FilmStripPreviewPreferences.instance.enabled.value;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    FilmStripPreviewPreferences.instance.load().then((_) {
      if (mounted) CoverPreviewCoordinator.instance._sync();
    });
    FilmStripPreviewPreferences.instance.enabled.addListener(_onSwitch);
    PreviewPlayerBudget.instance.heroActive.addListener(_onBudget);
    PreviewPlayerBudget.instance.filmStripActive.addListener(_onBudget);
    CoverPreviewCoordinator.instance._register(widget.previewId, this);
  }

  @override
  void didUpdateWidget(CoverPreviewLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.previewId != widget.previewId) {
      CoverPreviewCoordinator.instance._unregister(oldWidget.previewId, this);
      _stop();
      _visibleSince = null;
      CoverPreviewCoordinator.instance._register(widget.previewId, this);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appActive = state == AppLifecycleState.resumed;
    if (!_appActive) {
      _stop();
    } else {
      CoverPreviewCoordinator.instance._sync();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!TickerMode.valuesOf(context).enabled) {
      _stop();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) CoverPreviewCoordinator.instance._sync();
      });
    }
  }

  void _onSwitch() {
    if (!_enabled) _stop();
    CoverPreviewCoordinator.instance._sync();
  }

  void _onBudget() => CoverPreviewCoordinator.instance._sync();

  @override
  double visibleRatio() {
    if (!mounted || !_enabled || !_appActive) return 0;
    if (!TickerMode.valuesOf(context).enabled) return 0;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || box.size.isEmpty) return 0;
    final topLeft = box.localToGlobal(Offset.zero);
    final rect = topLeft & box.size;
    final viewport = Offset.zero & MediaQuery.sizeOf(context);
    final visible = rect.intersect(viewport);
    if (visible.isEmpty) return 0;
    return (visible.width * visible.height) /
        (rect.width * rect.height);
  }

  @override
  void noteRatio(double ratio, DateTime now) {
    if (ratio >= kCoverPreviewMinRatio) {
      _visibleSince ??= now;
    } else {
      _visibleSince = null;
    }
  }

  @override
  Duration dwell(DateTime now) =>
      _visibleSince == null ? Duration.zero : now.difference(_visibleSince!);

  @override
  void setWanted(bool wanted) {
    if (wanted == _wanted && (wanted || _player == null)) return;
    _wanted = wanted;
    if (wanted) {
      if (_player == null && !_resolving) unawaited(_start());
    } else {
      _stop();
    }
  }

  Future<void> _start() async {
    final generation = ++_generation;
    _resolving = true;
    try {
      final source = await widget.resolve().timeout(kFilmStripResolveTimeout);
      if (!mounted || generation != _generation || !_wanted) return;
      if (source == null || source.url.isEmpty) {
        CoverPreviewCoordinator.instance._markFailed(widget.previewId);
        return;
      }
      final player = NativePlayer(preview: true);
      _player = player;
      await player.create(source.url, source.keyHex);
      if (!mounted || generation != _generation || !_wanted) {
        _stop();
        return;
      }
      await player.setVolume(0);
      await player.play();
      _loopTimer = Timer.periodic(kFilmStripPreviewLoop, (_) {
        unawaited(player.seek(Duration.zero).catchError((_) {}));
      });
      if (mounted) setState(() {});
    } catch (_) {
      CoverPreviewCoordinator.instance._markFailed(widget.previewId);
      _stop();
    } finally {
      _resolving = false;
    }
  }

  void _stop() {
    _generation++;
    _loopTimer?.cancel();
    _loopTimer = null;
    final player = _player;
    _player = null;
    if (player != null) unawaited(player.dispose().catchError((_) {}));
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    FilmStripPreviewPreferences.instance.enabled.removeListener(_onSwitch);
    PreviewPlayerBudget.instance.heroActive.removeListener(_onBudget);
    PreviewPlayerBudget.instance.filmStripActive.removeListener(_onBudget);
    CoverPreviewCoordinator.instance._unregister(widget.previewId, this);
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final textureId = _player?.textureId;
    if (textureId == null) return const SizedBox.expand();
    return IgnorePointer(
      child: AnimatedOpacity(
        opacity: 1,
        duration: const Duration(milliseconds: 350),
        child: FittedBox(
          fit: BoxFit.cover,
          clipBehavior: Clip.hardEdge,
          child: SizedBox(
            width: 160,
            height: 90,
            child: Texture(textureId: textureId),
          ),
        ),
      ),
    );
  }
}
