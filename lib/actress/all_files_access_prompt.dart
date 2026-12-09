import 'dart:async';

import 'package:flutter/material.dart';

import 'actress_mytv_bind.dart';
import 'actress_neon.dart';
import 'package:moyi/widgets/xp/xp_dialog.dart';

/// 会撞到「全部文件访问权限」的业务场景。
///
/// 防重复按场景分别记账：用户在 MYTV 绑定场景关掉提醒后，
/// 同一次前台会话里不会因为页面反复刷新再弹；之后若真的在
/// 数据库导入场景撞到权限拒绝，那是另一个明确动作，仍可提醒
/// 一次。场景只用于记账，不把权限判断散落到各页面。
enum AllFilesAccessPromptScene { mytvBind, databaseImport, externalLibrary }

/// 设置页打不开时给用户的手动路径。应用显示名与数据库管理页
/// 常驻入口的反馈文案保持一致。
const allFilesAccessManualPathZh = '系统设置 → 应用 → 魔蚁TV → 权限';

/// 弹窗是否应该出现（纯决策，单测覆盖）。
bool allFilesAccessPromptDecision({
  required bool isIOS,
  required bool granted,
  required bool alreadyShownForScene,
}) => !isIOS && !granted && !alreadyShownForScene;

/// 判断一段导入/读盘失败文案是否明确指向全部文件访问权限。
///
/// 只认权限拒绝的稳定签名与现行中文结论，不把普通文件损坏、
/// 文件不存在、空间不足等问题误报成权限问题。
bool isAllFilesAccessDeniedText(String? text) {
  if (text == null || text.isEmpty) return false;
  final lower = text.toLowerCase();
  if (lower.contains('permission denied') ||
      lower.contains('eacces') ||
      lower.contains('errno = 13') ||
      lower.contains('pathaccessexception')) {
    return true;
  }
  return text.contains('没有读取权限') ||
      text.contains('没有全部文件访问权限') ||
      text.contains('未授予全部文件访问权限') ||
      text.contains('缺所有文件访问权限') ||
      text.contains('缺少所有文件访问权限');
}

/// 判断一个原始异常是否明确是读文件权限被系统拒绝。
bool isAllFilesAccessDeniedError(Object error) =>
    isAllFilesAccessDeniedText(error.toString());

typedef AllFilesAccessChecker = Future<bool> Function();
typedef AllFilesAccessRequester = Future<bool> Function();
typedef AllFilesAccessPlatformChecker = bool Function();

/// 全部文件访问权限的主动提醒协调器。
///
/// 页面只报告「这里确实撞到了权限」，是否已授权、是否 iOS、
/// 本次前台会话同一场景是否已经提醒过，都在本处统一决策。
/// 静态单例的记账只活在当前进程/前台会话内，不落盘；每次真要
/// 弹之前仍重新查授权，已授予就永不再弹。
class AllFilesAccessPromptCoordinator {
  AllFilesAccessPromptCoordinator({
    AllFilesAccessChecker? hasAllFilesAccess,
    AllFilesAccessRequester? requestAllFilesAccess,
    AllFilesAccessPlatformChecker? isIOS,
  }) : _hasAllFilesAccess =
           hasAllFilesAccess ??
           (() => ActressMytvBind.instance.hasAllFilesAccess()),
       _requestAllFilesAccess =
           requestAllFilesAccess ??
           (() => ActressMytvBind.instance.requestPermission()),
       _isIOS = isIOS ?? (() => ActressMytvBind.instance.isIOSPlatform);

  static final AllFilesAccessPromptCoordinator instance =
      AllFilesAccessPromptCoordinator();

  final AllFilesAccessChecker _hasAllFilesAccess;
  final AllFilesAccessRequester _requestAllFilesAccess;
  final AllFilesAccessPlatformChecker _isIOS;

  final Set<AllFilesAccessPromptScene> _shownScenes =
      <AllFilesAccessPromptScene>{};
  var _dialogOpen = false;

  bool hasShownForScene(AllFilesAccessPromptScene scene) =>
      _shownScenes.contains(scene);

  /// 在一个已确认撞到权限的场景尝试提醒。
  ///
  /// 返回 true 表示弹窗确实展示过；授权已授予、iOS、同场景已
  /// 提醒或已有同类弹窗打开时返回 false。场景在真正打开弹窗
  /// 前就记账，避免页面刷新/状态监听并发触发第二张弹窗。
  Future<bool> maybeShow(
    BuildContext context, {
    required AllFilesAccessPromptScene scene,
  }) async {
    if (_dialogOpen) return false;
    if (_isIOS()) return false;

    bool granted;
    try {
      granted = await _hasAllFilesAccess();
    } catch (_) {
      granted = false;
    }
    if (!allFilesAccessPromptDecision(
      isIOS: false,
      granted: granted,
      alreadyShownForScene: _shownScenes.contains(scene),
    )) {
      return false;
    }
    if (!context.mounted) return false;

    _shownScenes.add(scene);
    _dialogOpen = true;
    try {
      await showDialog<void>(
        context: context,
        builder: (_) => AllFilesAccessPromptDialog(
          requestPermission: _requestAllFilesAccess,
        ),
      );
      return true;
    } finally {
      _dialogOpen = false;
    }
  }

  /// 仅供测试重置进程内记账。
  void resetForTest() {
    _shownScenes.clear();
    _dialogOpen = false;
  }
}

/// 统一的全部文件访问权限提醒弹窗。
///
/// 主按钮文案固定为「获取全部文件权限」，点击走注入的
/// [requestPermission]（生产即 ActressMytvBind.requestPermission）。
/// 设置页打开后关闭弹窗；打不开时不关闭、不静默，弹窗内补出
/// 可照着操作的手动路径。
class AllFilesAccessPromptDialog extends StatefulWidget {
  const AllFilesAccessPromptDialog({
    super.key,
    required this.requestPermission,
  });

  final AllFilesAccessRequester requestPermission;

  @override
  State<AllFilesAccessPromptDialog> createState() =>
      _AllFilesAccessPromptDialogState();
}

class _AllFilesAccessPromptDialogState
    extends State<AllFilesAccessPromptDialog> {
  var _requesting = false;
  var _showManualPath = false;

  Future<void> _requestPermission() async {
    if (_requesting) return;
    setState(() => _requesting = true);
    bool opened;
    try {
      opened = await widget.requestPermission();
    } catch (_) {
      opened = false;
    }
    if (!mounted) return;
    if (opened) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _requesting = false;
      _showManualPath = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    return XpAlertDialog(
      key: const ValueKey('all-files-access-prompt'),
      backgroundColor: Neon.surface,
      title: Text(
        '需要所有文件访问权限',
        style: TextStyle(color: Neon.text, fontSize: 16),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '读取 MYTV/db 里的数据库、导入数据库文件时，需要先给本应用'
            '「所有文件访问权限」。开启后，放在 MYTV/db 的女优库和待导入'
            '文件才能被直接读取。',
            style: TextStyle(color: Neon.textDim, fontSize: 13, height: 1.45),
          ),
          if (_showManualPath) ...[
            const SizedBox(height: 12),
            Text(
              '系统设置页没有自动打开，请手动前往：\n'
              '$allFilesAccessManualPathZh，开启「所有文件访问权限」后返回。',
              key: ValueKey('all-files-access-manual-path'),
              style: TextStyle(color: Neon.pink, fontSize: 12.5, height: 1.45),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey('all-files-access-dismiss'),
          onPressed: _requesting ? null : () => Navigator.of(context).pop(),
          child: const Text('暂不'),
        ),
        FilledButton(
          key: const ValueKey('all-files-access-grant'),
          onPressed: _requesting ? null : _requestPermission,
          child: const Text('获取全部文件权限'),
        ),
      ],
    );
  }
}
