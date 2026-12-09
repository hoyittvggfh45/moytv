import 'package:flutter/material.dart';

import 'xp_window_kit.dart';

/// XP 风格通用对话框（2026-12-02 用户令：「所有弹窗都要按照 XP 系统那种弹窗」）。
///
/// 与 [AlertDialog] 参数兼容（title/content/actions/scrollable/insetPadding
/// 等），把任意既有 `AlertDialog(...)` 直接换成 `XpAlertDialog(...)` 即可——
/// 外观换成 XP 窗体：蓝色渐变标题栏（标题取 `title` 的文本）＋米色窗体＋
/// 直角边框＋底部银色按钮组（原 actions 保留，只把按钮主题压成 XP 样式，
/// 因此调色板归一、点击回调/自动化 key 全部不动）。
///
/// 内容区文字环境由壳统一立（[XpSurfaceScope] 浅底配深字）：内容里
/// 没写颜色的控件一律落深字。内容里**写死**的颜色壳压不过（Flutter
/// 样式解析如此），所以调用点不许再按深底写浅字——那是 2026-12-05
/// 「白字落米底」实报的根源，写死浅色的调用点已逐个清掉。
class XpAlertDialog extends StatelessWidget {
  const XpAlertDialog({
    super.key,
    this.title,
    this.content,
    this.actions,
    this.actionsAlignment,
    this.actionsPadding,
    this.contentPadding,
    this.titlePadding,
    this.insetPadding,
    this.constraints,
    this.scrollable = false,
    this.backgroundColor,
    this.elevation,
    this.shape,
    this.alignment,
    this.titleTextStyle,
    this.contentTextStyle,
    this.onClose,
    this.onMinimize,
    this.showMinimize = true,
    this.closeButtonKey,
    this.minimizeButtonKey,
  });

  final Widget? title;
  final Widget? content;
  final List<Widget>? actions;
  final MainAxisAlignment? actionsAlignment;

  /// 与 AlertDialog.constraints 同名同义（调用点已有该参数）
  final BoxConstraints? constraints;
  final EdgeInsetsGeometry? actionsPadding;
  final EdgeInsetsGeometry? contentPadding;
  final EdgeInsetsGeometry? titlePadding;
  final EdgeInsets? insetPadding;
  final bool scrollable;

  /// XP 皮固定色，保留参数只为调用点零改动（传了也不生效，避免花脸）
  final Color? backgroundColor;
  final double? elevation;
  final ShapeBorder? shape;
  final AlignmentGeometry? alignment;
  final TextStyle? titleTextStyle;
  final TextStyle? contentTextStyle;

  /// 标题栏右上角两键（2027-01 用户实报「点了没反应」修复）：
  /// 之前壳压根没给 [XpTitleBar] 传回调，两颗键画着却全是死键。
  /// 现在默认：关闭 = 关掉本弹窗；最小化 = 把本弹窗收起（同一
  /// 效果，XP 里「─」就是把窗收走），调用方要给后台任务留活口
  /// 就自己传 [onMinimize]（收起窗、任务照跑）。
  final VoidCallback? onClose;
  final VoidCallback? onMinimize;

  /// 出不出「─」最小化键（默认出，且默认能点）。
  final bool showMinimize;
  final Key? closeButtonKey;
  final Key? minimizeButtonKey;

  /// 标题栏文字：`title` 是纯 Text 时取它的 data，否则用「提示」。
  /// （XP 标题栏必须有字，塞整块 widget 进标题栏会花掉。）
  String get _titleText {
    final t = title;
    if (t is Text && (t.data?.isNotEmpty ?? false)) return t.data!;
    if (t is Text && t.textSpan != null) {
      final plain = t.textSpan!.toPlainText();
      if (plain.isNotEmpty) return plain;
    }
    return '提示';
  }

  bool get _hasTitle => title != null;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return XpDialogHost(
      insetPadding:
          insetPadding ??
          const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 430,
          maxHeight: media.size.height - 80,
        ),
        child: XpWindowFrame(
          child: XpSurfaceScope(
            darkSurface: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                XpTitleBar(
                  title: _hasTitle ? _titleText : '提示',
                  showMaximize: false,
                  showMinimize: showMinimize,
                  closeButtonKey: closeButtonKey,
                  minimizeButtonKey: minimizeButtonKey,
                  onClose: onClose ?? () => Navigator.of(context).maybePop(),
                  onMinimize: onMinimize ??
                      () => Navigator.of(context).maybePop(),
                ),
                Flexible(
                  child: Padding(
                    padding:
                        contentPadding ??
                        const EdgeInsets.fromLTRB(18, 16, 18, 8),
                    child: scrollable
                        ? SingleChildScrollView(child: _body())
                        : _body(),
                  ),
                ),
                if (actions != null && actions!.isNotEmpty)
                  Padding(
                    padding:
                        actionsPadding ??
                        const EdgeInsets.fromLTRB(14, 4, 14, 14),
                    child: _actionRow(context),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _body() {
    final c = content;
    if (c == null) return const SizedBox.shrink();
    return DefaultTextStyle.merge(
      style:
          contentTextStyle ??
          TextStyle(color: XpPalette.ink, fontSize: 14.5, height: 1.35),
      child: c,
    );
  }

  /// 按钮组：原 actions 不动，只把按钮主题压成 XP 银灰（直角、黑字、细边），
  /// 这样回调、key、autofocus、自动化绑定全部照旧生效。
  Widget _actionRow(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final xpTheme = Theme.of(context).copyWith(
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: Colors.black,
          backgroundColor: const Color(0xFFD6D0C4),
          shape: const RoundedRectangleBorder(
            side: BorderSide(color: Color(0xFF8F8A7A)),
            borderRadius: BorderRadius.all(Radius.circular(3)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          textStyle: const TextStyle(fontSize: 13.5),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          foregroundColor: Colors.black,
          backgroundColor: const Color(0xFFE4DFD3),
          shape: const RoundedRectangleBorder(
            side: BorderSide(color: Color(0xFF8F8A7A)),
            borderRadius: BorderRadius.all(Radius.circular(3)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          textStyle: const TextStyle(fontSize: 13.5),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: Colors.black,
          side: const BorderSide(color: Color(0xFF8F8A7A)),
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(3)),
          ),
        ),
      ),
      colorScheme: scheme.copyWith(primary: const Color(0xFF0A246A)),
    );
    return Theme(
      data: xpTheme,
      child: Row(
        mainAxisAlignment: actionsAlignment ?? MainAxisAlignment.end,
        children: [
          for (var i = 0; i < actions!.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            actions![i],
          ],
        ],
      ),
    );
  }
}
