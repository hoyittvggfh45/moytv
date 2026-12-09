import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 胶片轮播预览开关（影视区 + 演员库共用一个，2026-12-08 用户令）。
///
/// 默认开：分类导航上方胶片带自动滚动、可见卡静音预览播放。
/// 关：胶片带变静态海报带（不自动滚动、不取流预览，可手拖），
/// 不整条隐藏——位置与版式保持，用户仍能点卡进详情。
class FilmStripPreviewPreferences {
  FilmStripPreviewPreferences._();

  static final FilmStripPreviewPreferences instance =
      FilmStripPreviewPreferences._();

  static const _key = 'film_strip_preview_enabled';

  final ValueNotifier<bool> enabled = ValueNotifier<bool>(true);

  bool _loaded = false;

  /// 偏好读完才算数：读盘前不预览，避免关了开关还闪播一轮。
  bool get loaded => _loaded;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final sp = await SharedPreferences.getInstance();
      enabled.value = sp.getBool(_key) ?? true;
    } catch (_) {
      // 偏好读坏按默认开，不挡胶片带。
    }
  }

  @visibleForTesting
  void resetForTest() {
    _loaded = false;
    enabled.value = true;
  }

  Future<void> set(bool value) async {
    enabled.value = value;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setBool(_key, value);
    } catch (_) {
      // 本会话值已生效，仅持久化失败。
    }
  }
}
