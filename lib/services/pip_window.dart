import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'platform_channel.dart';
import 'player_preferences.dart';

/// 系统画中画的窗口比例（分子/分母，原生 Rational 直接用）。
class PipAspect {
  const PipAspect(this.numerator, this.denominator);

  final int numerator;
  final int denominator;

  @override
  bool operator ==(Object other) =>
      other is PipAspect &&
      other.numerator == numerator &&
      other.denominator == denominator;

  @override
  int get hashCode => Object.hash(numerator, denominator);

  @override
  String toString() => 'PipAspect($numerator/$denominator)';
}

/// 系统允许的画中画比例区间约为 0.418–2.391，这里收紧到参照实现
/// （Yumilo 逆向助手类）的 0.42–2.38，进窗参数永远合法。
const double pipMinAspectRatio = 0.42;
const double pipMaxAspectRatio = 2.38;

/// 尺寸未知时的兜底比例 ≈16:9（与参照实现一致的 1777/1000）。
const PipAspect pipFallbackAspect = PipAspect(1777, 1000);

/// 按视频真实尺寸算画中画比例：宽高任一非法（未出画/未知）退兜底，
/// 极端比例（超长竖视频/超宽横视频）夹进系统允许区间。
PipAspect pipAspectFor(int videoWidth, int videoHeight) {
  if (videoWidth <= 0 || videoHeight <= 0) return pipFallbackAspect;
  final ratio = (videoWidth / videoHeight).clamp(
    pipMinAspectRatio,
    pipMaxAspectRatio,
  );
  return PipAspect((ratio * 1000).toInt(), 1000);
}

/// 进窗结果：页面据此给中文反馈，英文异常原文不上屏。
enum PipEnterOutcome {
  /// 已进窗（系统随后发模式变化事件，页面收控件）。
  entered,

  /// 设备/系统不支持系统画中画。
  unsupported,

  /// 画中画权限被系统关掉，需引导用户去设置开启。
  permissionDenied,

  /// 其它失败（系统拒绝进窗等）。
  failed,
}

/// 系统画中画服务（通道 `fqapp/pip`，原生侧 PipPlugin）。
///
/// 与 #24 的应用自绘悬浮窗（FloatingVideoService）是两套机制：这里
/// 走系统 PiP——窗口由系统管理，按 Home 自动进窗、点小窗展开回全屏
/// 都是系统行为。播放页在小窗里还是同一个播放器，进出窗不重建、
/// 不丢进度（清单 configChanges 已覆盖尺寸变化，见工地报告）。
class PipWindowService {
  PipWindowService._() {
    unawaited(
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onPipModeChanged') {
          inPipMode.value = call.arguments == true;
        }
        return null;
      }),
    );
  }

  static final PipWindowService instance = PipWindowService._();

  static const _channel = AppMethodChannel('fqapp/pip');

  /// 当前是否处于系统画中画：原生模式变化事件驱动。播放页据此
  /// 收起全部控件只留画面，出窗后自动恢复。
  final ValueNotifier<bool> inPipMode = ValueNotifier<bool>(false);

  bool? _supported;

  /// 本机是否支持系统画中画（系统版本 + 设备特性）。首次查询后
  /// 缓存；通道缺失（非安卓/测试）按不支持处理。
  Future<bool> isSupported() async {
    final cached = _supported;
    if (cached != null) return cached;
    try {
      _supported = await _channel.invokeMethod<bool>('isSupported') ?? false;
    } on MissingPluginException {
      _supported = false;
    } on PlatformException {
      _supported = false;
    }
    return _supported!;
  }

  /// 画中画权限状态串（原生口径）：allowed / denied / unsupported /
  /// unknown。仅供页面与诊断使用，进窗本身也会在原生侧再查一次。
  Future<String> permissionState() async {
    try {
      return await _channel.invokeMethod<String>('permissionState') ??
          'unknown';
    } on MissingPluginException {
      return 'unsupported';
    } on PlatformException {
      return 'unknown';
    }
  }

  /// 手动进窗：比例按当前视频真实尺寸算（未知退 16:9 兜底）。
  Future<PipEnterOutcome> enterPip({
    required int videoWidth,
    required int videoHeight,
  }) async {
    if (!await isSupported()) return PipEnterOutcome.unsupported;
    try {
      final code = await _channel.invokeMethod<String>(
        'enterPip',
        _params(videoWidth, videoHeight, playbackActive: true),
      );
      return switch (code) {
        'entered' => PipEnterOutcome.entered,
        'denied' => PipEnterOutcome.permissionDenied,
        'unsupported' => PipEnterOutcome.unsupported,
        _ => PipEnterOutcome.failed,
      };
    } on MissingPluginException {
      return PipEnterOutcome.unsupported;
    } on PlatformException {
      return PipEnterOutcome.failed;
    }
  }

  /// 把最新参数（比例 + 自动进窗开关 + 播放态）同步给原生：API 31+
  /// 的按 Home 自动进窗靠系统持有的这份参数，API 26–30 靠原生在
  /// onUserLeaveHint 时读这份参数手动进窗。播放页 5 秒心跳与起播时
  /// 各调一次即可，失败静默（手动进窗时会重新带参）。
  Future<void> updateParams({
    required int videoWidth,
    required int videoHeight,
    required bool playbackActive,
  }) async {
    try {
      await _channel.invokeMethod<void>(
        'updateParams',
        _params(videoWidth, videoHeight, playbackActive: playbackActive),
      );
    } on MissingPluginException {
      // 非安卓/通道未注册：无参数可同步。
    } on PlatformException {
      // 同步失败不打断播放。
    }
  }

  /// 打开画中画权限设置页（原生优先直达 PiP 权限页，打不开退应用
  /// 详情页）。返回是否成功打开。
  Future<bool> openPermissionSettings() async {
    try {
      return await _channel.invokeMethod<bool>('openPermissionSettings') ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Map<String, Object> _params(
    int videoWidth,
    int videoHeight, {
    required bool playbackActive,
  }) {
    final aspect = pipAspectFor(videoWidth, videoHeight);
    return <String, Object>{
      'aspectNum': aspect.numerator,
      'aspectDen': aspect.denominator,
      'autoEnter': PlayerPreferences.pipAutoEnter.value,
      'playbackActive': playbackActive,
    };
  }

  /// 小窗按钮显隐的纯判定（播放页/内嵌播放器共用，可单测）：
  /// 支持 + 有播放器 + 正在播 + 无错误 + 不在小窗中才摆。
  static bool buttonVisible({
    required bool supported,
    required bool hasPlayer,
    required bool playing,
    required bool hasError,
    required bool inPip,
  }) => supported && hasPlayer && playing && !hasError && !inPip;

  // —— 用户可见文案（全中文，页面直接取用） ——

  static const String unsupportedMessage = '这台设备不支持画中画小窗';
  static const String notPlayingMessage = '播放开始后可用画中画小窗';
  static const String failedMessage = '未能进入画中画小窗，请在系统设置里检查「画中画」权限是否已开启';
  static const String permissionGuideTitle = '需要开启画中画权限';
  static const String permissionGuideBody =
      '系统未开启本应用的「画中画」权限（部分手机在“特殊应用权限”或“应用管理 → 画中画”中开启，与“悬浮窗”权限不是同一个）。开启后，再点一次画中画小窗。';

  /// 测试重置：清支持缓存与模式位。
  @visibleForTesting
  void resetForTest() {
    _supported = null;
    inPipMode.value = false;
  }
}
