import 'package:flutter/foundation.dart';

/// 同屏预览播放器共享预算：首页 hero + 胶片轮播 + 列表封面预览
/// 合并计，总上限 [maxTotal]；hero 优先占 1 个，胶片带其次，
/// 封面预览用剩下的名额。
class PreviewPlayerBudget {
  PreviewPlayerBudget._();
  static final PreviewPlayerBudget instance = PreviewPlayerBudget._();

  static const int maxTotal = 3;

  /// hero 当前是否占着一个预览名额（0/1）。
  final ValueNotifier<int> heroActive = ValueNotifier<int>(0);

  /// 胶片带当前在播数量（各带上报，封面预览据此让名额）。
  final ValueNotifier<int> filmStripActive = ValueNotifier<int>(0);

  int get filmStripCap => maxTotal - heroActive.value;

  /// 封面预览可用名额：总上限扣 hero 与胶片带在播。
  int get coverCap {
    final cap = maxTotal - heroActive.value - filmStripActive.value;
    return cap < 0 ? 0 : cap;
  }

  void setHeroActive(bool active) {
    final value = active ? 1 : 0;
    if (heroActive.value != value) heroActive.value = value;
  }

  void setFilmStripActive(int count) {
    if (filmStripActive.value != count) filmStripActive.value = count;
  }

  @visibleForTesting
  void resetForTest() {
    heroActive.value = 0;
    filmStripActive.value = 0;
  }
}
