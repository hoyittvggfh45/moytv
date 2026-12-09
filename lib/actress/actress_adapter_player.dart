// 适配层（回移植版）：pushPlayer 直接走魔蚁宿主播放器路由
// （lib/player_picker.dart，guo/xigua 双播放器 + 换线/重试
// 回调全接线，比鸿蒙视界适配层更完整）。
//
// resumeScopeId：魔蚁断点按 drama id 存（LocalStore.watched
// + resumeStartForScope），调用方已把起播秒数算进
// initialPosition，本参数只收下保持签名兼容。
// playerFactory：魔蚁整页播放器不接受 NativePlayer 注入
// （内嵌播放器 actress_inline_player 仍可注入），只收下
// 保持签名兼容，整页播放走宿主播放器。

import 'package:flutter/material.dart';

import '../player_picker.dart' as host;
import '../services/native_player.dart' show NativePlayer;
import 'actress_adapter_models.dart' show DramaDetail;
import 'actress_adapter_repository.dart' show AppRepository;
import 'actress_adapter_store.dart' show LocalStore;

Future<T?> pushPlayer<T>(
  BuildContext context, {
  required DramaDetail detail,
  required int initialIndex,
  required AppRepository repository,
  required LocalStore store,
  double initialPosition = 0,
  String? resumeScopeId,
  void Function(BuildContext)? onPlaybackExhausted,
  Future<bool> Function(BuildContext)? onRetryProbe,
  NativePlayer Function()? playerFactory,
}) => host.pushPlayer<T>(
  context,
  detail: detail,
  initialIndex: initialIndex,
  repository: repository,
  store: store,
  initialPosition: initialPosition,
  onPlaybackExhausted: onPlaybackExhausted,
  onRetryProbe: onRetryProbe,
);
