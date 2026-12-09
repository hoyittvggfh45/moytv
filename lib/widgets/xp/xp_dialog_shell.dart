import 'package:flutter/material.dart';

import '../../services/app_theme.dart';
import 'xp_window_kit.dart';

/// 给「自绘弹窗」套 XP 外壳的通用件。
///
/// 与 [XpAlertDialog] 分工：那个用于 `AlertDialog(...)` 直换；这个用于
/// 本来就是自绘布局的弹窗（选站、站点宫格、播放器菜单、登录框这些），
/// 只换外壳、内部布局一个字不动——
///
/// ```
/// XP 蓝渐变标题栏 + 米色窗框
/// ┌───────────────────────────────┐
/// │ <原内容区，底色沿用调用方给的色> │
/// └───────────────────────────────┘
/// ```
///
/// 内容区之所以可以指定底色：[contentColor] 缺省是 XP 米色；原弹窗如果
/// 是深色面板＋浅色字（本 App 大多数是），传它原来的底色进来，字照样
/// 看得清，不会变成「米底白字」。
class XpDialogShell extends StatelessWidget {
  const XpDialogShell({
    super.key,
    required this.title,
    required this.child,
    this.maxWidth = 520,
    this.maxHeight,
    this.contentColor,
    this.onClose,
  });

  final String title;
  final Widget child;
  final double maxWidth;

  /// 整窗最大高度；null = 跟随内容。
  final double? maxHeight;

  /// 内容区底色；null = 不铺底色（内容自带背景）。
  final Color? contentColor;

  /// 右上角 ✕ 的行为；缺省关闭当前路由。
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    // 内容区文字环境跟 contentColor 的明暗配对：深底立深底环境
    // （浅字）、浅底/不铺底（透出窗框米色）立浅底环境（深字）。
    // 没写颜色的内容控件从此有配对的环境可吃，不再漏进 App 主题
    // 的字色（深色主题下浅字落米底就是这么来的）。
    // 紫红 / 中国红色板：调用方传的旧深紫 / 米色底一律换色板 dialog，
    // 弹窗跟着主题走，不留旧色。
    final bgPalette = activeBackgroundPalette();
    final effectiveColor =
        bgPalette != null &&
            (contentColor == null ||
                contentColor == const Color(0xFF1A0F3C) ||
                contentColor == const Color(0xFFECE9D8))
        ? bgPalette.dialog
        : contentColor;
    final darkSurface =
        effectiveColor != null && xpSurfaceIsDark(effectiveColor);
    Widget body = XpSurfaceScope(darkSurface: darkSurface, child: child);
    if (effectiveColor != null) {
      // 用 Material 铺底色而不是 Container/ColoredBox：内容区里
      // 的 ListTile（主题模式 / 皮肤 / 变速引擎等单选弹窗）把
      // 背景与水波纹画在最近的 Material 祖先上，中间夹一层
      // ColoredBox 会把它们盖住（框架断言 ListTile background
      // color or ink splashes may be invisible）。Material 同色
      // 铺底，视觉不变，水波纹回到内容区表面。
      body = Material(color: effectiveColor, child: body);
    }
    if (maxHeight != null) {
      body = ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight!),
        child: body,
      );
    }
    return Center(
      child: XpWindowFrame(
        maxWidth: maxWidth,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            XpTitleBar(
              title: title,
              showMaximize: false,
              onClose: onClose ?? () => Navigator.of(context).maybePop(),
            ),
            Flexible(child: body),
          ],
        ),
      ),
    );
  }
}

/// `SimpleDialog(...)` 的 XP 皮替身：参数同名同义，只把外壳换成 XP
/// 窗体、正文强制深色（米底白字会看不清），点击行为一律不动。
class XpSimpleDialog extends StatelessWidget {
  const XpSimpleDialog({
    super.key,
    this.title,
    required this.children,
    this.backgroundColor,
    this.contentPadding,
  });

  final Widget? title;
  final List<Widget> children;
  final Color? backgroundColor;
  final EdgeInsetsGeometry? contentPadding;

  String get _titleText {
    final t = title;
    if (t is Text && (t.data?.isNotEmpty ?? false)) return t.data!;
    return '提示';
  }

  @override
  Widget build(BuildContext context) {
    final surface = backgroundColor ?? XpPalette.beige;
    return XpDialogShell(
      title: _titleText,
      maxWidth: 420,
      contentColor: surface,
      child: SingleChildScrollView(
        child: Padding(
          padding: contentPadding ?? const EdgeInsets.symmetric(vertical: 8),
          child: DefaultTextStyle.merge(
            // 默认字色跟表面明暗配对（深底给浅字、米底给深字）；
            // XpDialogShell 里的 XpSurfaceScope 还会再兜一层环境。
            style: TextStyle(
              color: xpSurfaceIsDark(surface)
                  ? XpPalette.inkOnDark
                  : XpPalette.ink,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      ),
    );
  }
}
