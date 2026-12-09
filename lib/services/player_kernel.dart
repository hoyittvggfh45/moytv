import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

/// 测试覆写平台判定（生产恒为 null，勿在业务代码里赋值）。
@visibleForTesting
bool? debugPlatformIsAndroidOverride;

/// 播放器内核（多内核批＋第三内核批，与火蚁三核同构）：EXO 是
/// 自研原生通道的 ExoPlayer（现行默认，全部既有播放面都走它）；
/// MPV 是 media_kit 的 libmpv（安卓包带 media_kit_libs_android_
/// video，与火蚁同版本同路线）；MDK 是 fvp 的 libmdk，播放面走
/// 官方 video_player 接口、由 fvp 在 MDK 页首次打开时注册接管。
///
/// 选择只影响全屏播放页的起播路由（见 KernelPlayerPage）：内嵌
/// 预览、直播、听书仍走 EXO 通道，能力差见第三内核批报告。本
/// 文件只放纯逻辑（枚举、解析、生效判定），存取在
/// [PlayerPreferences] 里按 pipAutoEnter 的同款内存同步读口径落盘。
enum PlaybackKernel {
  exo('exo', 'EXO', '系统原生内核，功能最全，默认使用'),
  mpv('mpv', 'MPV', '字幕格式支持更全（.sub／VobSub 可直接显示）'),
  mdk('mdk', 'MDK', '高性能硬解内核，部分格式比 EXO 更能播');

  const PlaybackKernel(this.id, this.label, this.description);

  final String id;
  final String label;
  final String description;

  static PlaybackKernel parse(String? value) => PlaybackKernel.values
      .firstWhere((k) => k.id == value, orElse: () => PlaybackKernel.exo);
}

/// 实际生效的内核：只有安卓端才按用户选择走 MPV／MDK；桌面端
/// 播放链形态不同（既有 media_kit 路径不在本批路由内）、其余
/// 平台一律维持 EXO 路径，不被这个偏好惊扰。
PlaybackKernel effectivePlaybackKernel(
  PlaybackKernel selected, {
  bool? isAndroid,
}) {
  final android =
      isAndroid ?? debugPlatformIsAndroidOverride ?? Platform.isAndroid;
  if (!android) return PlaybackKernel.exo;
  return selected;
}
