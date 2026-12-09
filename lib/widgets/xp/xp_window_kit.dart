import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../services/app_theme.dart';

/// Windows XP 拟物窗口共用件：市场 XP 下载弹窗（2026-12-01）先行
/// 落地、演员库导入 XP 弹窗（2026-12-02）复用——全 App 只有这一
/// 套 XP 皮，标题栏/窗框/分段绿条/银色按钮/文件图标都在这里，
/// 各弹窗只拼自己的内容，不各画一套。
///
/// 色板是 XP 拟物复刻专用常量，不走 AppColors 主题令牌（主题
/// 令牌表达不了拟物渐变与 XP 专有色，与 .exe 安装向导的 XP
/// 样式口径一致）。
///
/// 白边纪律（2026-12-01 用户令，凡人线安装向导同坑）：用本套件
/// 的弹窗不套 AlertDialog/Material 等带默认底色的外层容器，根
/// 节点只有 XP 窗体本体——米色底＋蓝色边框＋圆角＋阴影全部自绘
/// 画满自身边界；圆角之外透出的是 SmartDialog 半透明遮罩，深
/// 色/浅色主题下都不会漏出默认白底一圈。
abstract final class XpPalette {
  // 紫红 / 中国红整套色板生效时，XP 窗体跟着换同色系（用户令「弹窗也
  // 跟着换一样的颜色」）：窗框/标题栏/内容底/字色全走色板；没选色板时
  // 逐值保持 XP 原味米蓝。
  static BackgroundThemePalette? get _bg => activeBackgroundPalette();

  static Color get frameBlue => _bg?.cardBorder ?? const Color(0xFF0053E5);
  static Color get beige => _bg?.dialog ?? const Color(0xFFECE9D8);
  static Color get panel => _bg?.surfaceHigh ?? const Color(0xFFF3F1E7);
  static Color get panelBorder =>
      _bg?.cardBorder.withValues(alpha: 0.6) ?? const Color(0xFFACA899);
  static const buttonBorder = Color(0xFF716F64);

  /// 米底上的主文字（近黑，与米底对比约 14:1）与次级文字
  /// （深灰，对比约 6:1）——XP 弹窗正文/小字的唯二正选。
  /// 色板生效时换色板白字 / 浅色次级字（红底上对比 ≥5.9:1）。
  static Color get ink => _bg?.ink ?? const Color(0xFF1B1B18);
  static Color get inkSecondary => _bg?.muted ?? const Color(0xFF5A564A);

  /// 深底（调用方给壳传了深色 contentColor）上的主/次文字。
  static const inkOnDark = Color(0xFFFFFFFF);
  static const inkSecondaryOnDark = Color(0xB3FFFFFF);

  /// 米底上的图标强调色（深青）：原 moyiCyan 亮青是给深底的，
  /// 落米底对比只有约 1.9:1，描边图标勉强可见、细字必糊。
  /// 色板生效时换金色强调。
  static Color get iconAccent => _bg?.accent ?? const Color(0xFF0E7490);

  /// 米底/银按钮上的破坏性文字（深红）：原 Colors.redAccent
  /// 落银按钮对比约 2.6:1，属「看得见但费劲」。色板红底上深红
  /// 会被底色吞掉，换浅金并靠文案本身表意。
  static Color get destructiveInk => _bg?.accent ?? const Color(0xFF9E1B1B);

  /// 标题栏蓝渐变（XP 原味四段）；色板生效时换同色系渐变。
  static LinearGradient get titleGradient {
    final bg = _bg;
    if (bg != null) {
      return LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [bg.gradientTop, bg.dialog, bg.canvas, bg.canvas],
        stops: const [0, 0.45, 0.85, 1],
      );
    }
    return const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        Color(0xFF3C8DFF),
        Color(0xFF2B7FFF),
        Color(0xFF0053E5),
        Color(0xFF0053E5),
      ],
      stops: [0, 0.45, 0.85, 1],
    );
  }
}

/// XP 窗框：居中＋米色本体＋蓝框＋圆角＋阴影，画满自身边界。
class XpWindowFrame extends StatelessWidget {
  final Widget child;
  final double maxWidth;

  const XpWindowFrame({super.key, required this.child, this.maxWidth = 430});

  @override
  Widget build(BuildContext context) {
    // 不给自己留外边距：窗体在父级可用宽度里画满（父级给多少就用多少，
    // 上限 maxWidth）。之前这里写死 horizontal: 20，套进 Dialog 后外面
    // 已经有一层 insetPadding，两圈叠起来在浅色页面上就是一圈「白边」，
    // 用户连着提了两次。边距统一交给调用方（Dialog 的 insetPadding）。
    //
    // 高度纪律（2026-12-03 用户令，截图里那个「白色透明框」）：这里原来
    // 是 Center——Center 在有界父约束下会想尽办法撑满，窗框自己虽然只
    // 占内容高，外层那层底板（Dialog 的 Material）却被撑到整屏，于是主题
    // 给 Dialog 配的那圈描边就在米色窗外面画出一个小半个屏幕的空框。
    // 改成 heightFactor:1，高度严格跟内容走，底板跟着窗体走。
    return Align(
      alignment: Alignment.center,
      heightFactor: 1,
      child: SizedBox(
        width: double.infinity,
        child: Container(
          constraints: BoxConstraints(maxWidth: maxWidth),
          decoration: BoxDecoration(
            color: XpPalette.beige,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: XpPalette.frameBlue, width: 2),
            boxShadow: const [
              BoxShadow(
                color: Color(0x66000000),
                blurRadius: 18,
                offset: Offset(0, 6),
              ),
            ],
          ),
          // 透明 Material：输入框、水波纹这些 Material 组件要求祖先里有
          // 一块「纸」，弹窗壳走的是裸 showDialog（没有 Dialog/Scaffold），
          // 缺了它在调试包里直接红屏（选源弹窗的搜索框就是这样）。透明
          // 类型不画任何底色，不会给窗框添白边；文本样式沿用外层，米色
          // 底上的深色字不会被主题改成白字。
          child: Material(
            type: MaterialType.transparency,
            textStyle: DefaultTextStyle.of(context).style,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(7),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// 表面明暗判定：给壳决定内容区该立浅底环境还是深底环境。
bool xpSurfaceIsDark(Color color) => color.computeLuminance() < 0.5;

/// XP 弹窗内容区的「文字环境」（2026-12-05 用户实报修复）：
///
/// 病根：XP 窗体底色是壳写死的米色，但内容里没写颜色的控件
/// （ListTile 默认字色、图标、输入框提示字、无样式 Text）会从
/// App 主题取色——深色主题下取到浅字，落米底看不见（用户截图
/// 里「导入站点」「温馨提示」两窗）。壳必须给内容区立一套与
/// 表面配对的环境：主题色板、文本主题、ListTile 主题、图标
/// 主题、输入框装饰主题、默认字色，一次配齐，内容控件不用
/// 各自操心自己在哪种主题里。
///
/// 够不着的部分（要在报告里说清）：子 widget 自己写死的
/// `TextStyle.color` 在 Flutter 样式解析里优先于一切祖先机制，
/// 任何壳都压不过——那类「按深底写的浅字」只能在调用点改掉
/// 写死色、让它回到本环境里来。
class XpSurfaceScope extends StatelessWidget {
  const XpSurfaceScope({
    super.key,
    required this.darkSurface,
    required this.child,
  });

  /// 内容表面是深色（调用方传了深色 contentColor）时为 true。
  final bool darkSurface;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context);
    final bg = activeBackgroundPalette();
    final main = bg?.ink ?? (darkSurface ? XpPalette.inkOnDark : XpPalette.ink);
    final secondary =
        bg?.muted ??
        (darkSurface ? XpPalette.inkSecondaryOnDark : XpPalette.inkSecondary);
    final scheme =
        ColorScheme.fromSeed(
          seedColor: XpPalette.frameBlue,
          brightness: bg != null
              ? (bg.dark ? Brightness.dark : Brightness.light)
              : (darkSurface ? Brightness.dark : Brightness.light),
        ).copyWith(
          onSurface: main,
          onSurfaceVariant: secondary,
          surface: bg?.dialog,
          primary: bg?.accent,
          onPrimary: bg?.onAccent,
        );
    final themed = base.copyWith(
      colorScheme: scheme,
      textTheme: base.textTheme.apply(bodyColor: main, displayColor: main),
      iconTheme: IconThemeData(color: main),
      listTileTheme: ListTileThemeData(textColor: main, iconColor: secondary),
      inputDecorationTheme: InputDecorationTheme(
        hintStyle: TextStyle(color: secondary),
        labelStyle: TextStyle(color: secondary),
        helperStyle: TextStyle(color: secondary),
      ),
    );
    return Theme(
      data: themed,
      child: DefaultTextStyle.merge(
        style: TextStyle(color: main),
        child: child,
      ),
    );
  }
}

/// XP 弹窗的宿主底板：透明、无描边、无阴影、不裁切。
///
/// 全局 `dialogTheme` 给所有 Dialog 都配了圆角 22＋一条描边（深色主题
/// 下是 #3A3860，落在紫底上就是一圈淡淡的白边）。XP 窗体自带蓝框，
/// 再套主题默认 Dialog，外面就多出一圈边框；底板高度又被撑到整屏，
/// 看起来就是一个「白色透明大框」罩在弹窗和页面内容上（用户 2026-12-03
/// 截图）。所有 XP 弹窗一律用这个宿主，把主题壳按死，只剩窗体本身。
class XpDialogHost extends StatelessWidget {
  final Widget child;
  final EdgeInsets? insetPadding;

  const XpDialogHost({super.key, required this.child, this.insetPadding});

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      elevation: 0,
      clipBehavior: Clip.none,
      insetPadding:
          insetPadding ??
          const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.zero,
        side: BorderSide.none,
      ),
      child: child,
    );
  }
}

/// XP 标题栏：蓝渐变＋白色粗体标题＋右上三键。最小化键给
/// [onMinimize] 就是真动作、不给是样式键（XP 原框同位）；最大化
/// 恒为样式键；红色关闭键接 [onClose]（各弹窗自定语义：下载＝
/// 取消下载、导入＝取消导入）。
class XpTitleBar extends StatelessWidget {
  final String title;
  final VoidCallback? onClose;
  final VoidCallback? onMinimize;
  final bool showMaximize;

  /// 出不出「─」最小化键（2027-01：调用方可整体关掉这一颗）。
  final bool showMinimize;
  final Key? minimizeButtonKey;
  final Key? closeButtonKey;

  const XpTitleBar({
    super.key,
    required this.title,
    this.onClose,
    this.onMinimize,
    this.showMaximize = true,
    this.showMinimize = true,
    this.minimizeButtonKey,
    this.closeButtonKey,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 34,
      decoration: BoxDecoration(gradient: XpPalette.titleGradient),
      child: Row(
        children: [
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 14.5,
                fontWeight: FontWeight.bold,
                shadows: [
                  Shadow(color: Color(0x80000000), offset: Offset(1, 1)),
                ],
              ),
            ),
          ),
          if (showMinimize)
            XpCaptionButton(
              glyph: XpCaptionGlyph.minimize,
              buttonKey: minimizeButtonKey,
              onTap: onMinimize,
            ),
          if (showMaximize)
            const XpCaptionButton(glyph: XpCaptionGlyph.maximize),
          XpCaptionButton(
            glyph: XpCaptionGlyph.close,
            isClose: true,
            buttonKey: closeButtonKey,
            onTap: onClose,
          ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }
}

enum XpCaptionGlyph { minimize, maximize, close }

/// 标题栏键位：统一 27px 槽宽、视觉键面 21px 居中；可点键热区
/// 占满槽宽与栏高（手机触控下限）。
class XpCaptionButton extends StatelessWidget {
  final XpCaptionGlyph glyph;
  final bool isClose;
  final VoidCallback? onTap;
  final Key? buttonKey;

  const XpCaptionButton({
    super.key,
    required this.glyph,
    this.isClose = false,
    this.onTap,
    this.buttonKey,
  });

  @override
  Widget build(BuildContext context) {
    final box = Container(
      width: 21,
      height: 21,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: isClose
              ? const [Color(0xFFF2A18E), Color(0xFFE2705A), Color(0xFFD3543F)]
              : const [Color(0xFF6FA8FF), Color(0xFF3B78F0), Color(0xFF2456D6)],
        ),
        borderRadius: BorderRadius.circular(3),
        border: Border.all(color: const Color(0xCCFFFFFF), width: 1),
      ),
      child: CustomPaint(painter: XpCaptionGlyphPainter(glyph)),
    );
    final slot = SizedBox(width: 27, height: 34, child: Center(child: box));
    if (onTap == null) return slot;
    return GestureDetector(
      key: buttonKey,
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: slot,
    );
  }
}

/// 标题栏三键字形（白线自绘，避免字体缺字形）。
class XpCaptionGlyphPainter extends CustomPainter {
  final XpCaptionGlyph glyph;
  const XpCaptionGlyphPainter(this.glyph);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white
      ..strokeWidth = 1.7
      ..strokeCap = StrokeCap.square;
    final cx = size.width / 2;
    final cy = size.height / 2;
    switch (glyph) {
      case XpCaptionGlyph.minimize:
        canvas.drawRect(
          Rect.fromLTWH(cx - 4, size.height - 7, 8, 2.4),
          Paint()..color = Colors.white,
        );
      case XpCaptionGlyph.maximize:
        final r = Rect.fromCenter(center: Offset(cx, cy), width: 9, height: 9);
        canvas.drawRect(r, paint..style = PaintingStyle.stroke);
        canvas.drawLine(
          Offset(r.left, r.top + 2.4),
          Offset(r.right, r.top + 2.4),
          paint,
        );
      case XpCaptionGlyph.close:
        canvas.drawLine(
          Offset(cx - 4.4, cy - 4.4),
          Offset(cx + 4.4, cy + 4.4),
          paint,
        );
        canvas.drawLine(
          Offset(cx + 4.4, cy - 4.4),
          Offset(cx - 4.4, cy + 4.4),
          paint,
        );
    }
  }

  @override
  bool shouldRepaint(XpCaptionGlyphPainter old) => old.glyph != glyph;
}

/// 内嵌凹面板（状态文字与进度条的托盘）：米白底＋灰边＋底部
/// 一道白色高光（凹感）。
class XpInsetPanel extends StatelessWidget {
  final Widget child;

  const XpInsetPanel({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: XpPalette.panel,
        borderRadius: BorderRadius.circular(2),
        border: Border.all(color: XpPalette.panelBorder),
        boxShadow: const [
          BoxShadow(color: Color(0xFFFFFFFF), offset: Offset(0, 1)),
        ],
      ),
      child: child,
    );
  }
}

/// 银色 XP 按钮（底部「取消」同款）。
class XpSilverButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  final double width;

  /// 高度与字号（插件卡片这类窄格子用小的，默认值给弹窗底部大按钮）。
  final double height;
  final double fontSize;

  /// 置灰不可点（已经按过的按钮用，文字变灰、点击不响应）。
  final bool enabled;
  final Key? buttonKey;

  const XpSilverButton({
    super.key,
    required this.label,
    required this.onTap,
    this.width = 116,
    this.height = 34,
    this.fontSize = 14,
    this.buttonKey,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: buttonKey,
      behavior: HitTestBehavior.opaque,
      onTap: enabled ? onTap : null,
      child: Opacity(
        opacity: enabled ? 1 : 0.62,
        child: Container(
          width: width,
          height: height,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
            // 九档主题时按钮走色板 surfaceHigh→surface，不再白底；
            // 默认档保留 XP 银白渐变。
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: activeBackgroundPalette() == null
                  ? const [
                      Color(0xFFFCFCF9),
                      Color(0xFFF1EEE3),
                      Color(0xFFDFDACB),
                    ]
                  : [
                      activeBackgroundPalette()!.surfaceHigh,
                      activeBackgroundPalette()!.surface,
                    ],
            ),
            borderRadius: BorderRadius.circular(3),
            border: Border.all(color: XpPalette.buttonBorder),
          ),
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: enabled ? XpPalette.ink : XpPalette.inkSecondary,
              fontSize: fontSize,
            ),
          ),
        ),
      ),
    );
  }
}

/// XP 分段绿进度条：凹轨＋等宽绿块（块数按真实比例）；
/// fraction 为 null（总量未知）只画空轨——不做跑马灯假动画。
class XpSegmentedProgress extends StatelessWidget {
  final double? fraction;
  final double height;

  const XpSegmentedProgress({
    super.key,
    required this.fraction,
    this.height = 17,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      width: double.infinity,
      child: CustomPaint(painter: XpSegmentedProgressPainter(fraction)),
    );
  }
}

class XpSegmentedProgressPainter extends CustomPainter {
  final double? fraction;
  const XpSegmentedProgressPainter(this.fraction);

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    // 凹轨：白底＋灰边
    canvas.drawRect(rect, Paint()..color = const Color(0xFFFFFFFF));
    canvas.drawRect(
      rect.deflate(0.5),
      Paint()
        ..color = const Color(0xFF8F8A7A)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    final f = fraction;
    if (f == null || f <= 0) return;
    const inset = 2.0;
    const blockW = 9.0;
    const gap = 2.0;
    final innerW = size.width - inset * 2;
    final innerH = size.height - inset * 2;
    if (innerH <= 0) return;
    final maxBlocks = (innerW + gap) ~/ (blockW + gap);
    if (maxBlocks <= 0) return;
    var blocks = (f.clamp(0, 1) * maxBlocks).floor();
    if (f > 0 && blocks == 0) blocks = 1;
    if (blocks > maxBlocks) blocks = maxBlocks;
    final shader = const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        Color(0xFFC4F0A8),
        Color(0xFF8FE06B),
        Color(0xFF54C84A),
        Color(0xFF8FE06B),
      ],
      stops: [0, 0.45, 0.55, 1],
    ).createShader(Rect.fromLTWH(0, inset, size.width, innerH));
    final paint = Paint()..shader = shader;
    for (var i = 0; i < blocks; i++) {
      final x = inset + i * (blockW + gap);
      canvas.drawRect(Rect.fromLTWH(x, inset, blockW, innerH), paint);
    }
  }

  @override
  bool shouldRepaint(XpSegmentedProgressPainter old) =>
      old.fraction != fraction;
}

/// 文件夹＋纸页图标（XP 复制框左上同款构图，自绘矢量）。
class XpFileIconPainter extends CustomPainter {
  const XpFileIconPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    // 纸页（左后）：白纸＋灰线＋折角
    final paper = Path()
      ..moveTo(w * 0.06, h * 0.30)
      ..lineTo(w * 0.34, h * 0.14)
      ..lineTo(w * 0.50, h * 0.30)
      ..lineTo(w * 0.44, h * 0.78)
      ..lineTo(w * 0.12, h * 0.86)
      ..close();
    canvas.drawPath(paper, Paint()..color = const Color(0xFFFDFDFD));
    canvas.drawPath(
      paper,
      Paint()
        ..color = const Color(0xFF8A94A6)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
    final linePaint = Paint()
      ..color = const Color(0xFFB9C2CE)
      ..strokeWidth = 1.4;
    for (var i = 0; i < 3; i++) {
      final y = h * (0.42 + i * 0.12);
      canvas.drawLine(Offset(w * 0.16, y), Offset(w * 0.40, y), linePaint);
    }
    // 文件夹（右前）：后板＋前板（金黄渐变近似为双色）
    final back = RRect.fromRectAndRadius(
      Rect.fromLTWH(w * 0.30, h * 0.22, w * 0.62, h * 0.58),
      const Radius.circular(3),
    );
    canvas.drawRRect(back, Paint()..color = const Color(0xFFEFC26B));
    // 文件夹背板凸耳
    final tab = RRect.fromRectAndRadius(
      Rect.fromLTWH(w * 0.30, h * 0.14, w * 0.26, h * 0.12),
      const Radius.circular(3),
    );
    canvas.drawRRect(tab, Paint()..color = const Color(0xFFEFC26B));
    final front = RRect.fromRectAndRadius(
      Rect.fromLTWH(w * 0.26, h * 0.34, w * 0.66, h * 0.52),
      const Radius.circular(3),
    );
    canvas.drawRRect(front, Paint()..color = const Color(0xFFF7D774));
    canvas.drawRRect(
      front,
      Paint()
        ..color = const Color(0xFFC79A3B)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
  }

  @override
  bool shouldRepaint(XpFileIconPainter old) => false;
}

/// 单张纸页（飞文件动画用）：把纸页画进 [rect]（白纸＋折角＋
/// 灰色文字线，与 [XpFileIconPainter] 里的纸页同一画法）。
void paintXpPaperIcon(Canvas canvas, Rect rect) {
  final w = rect.width;
  final h = rect.height;
  final paper = Path()
    ..moveTo(rect.left + w * 0.10, rect.top + h * 0.06)
    ..lineTo(rect.left + w * 0.66, rect.top + h * 0.06)
    ..lineTo(rect.left + w * 0.90, rect.top + h * 0.26)
    ..lineTo(rect.left + w * 0.90, rect.top + h * 0.94)
    ..lineTo(rect.left + w * 0.10, rect.top + h * 0.94)
    ..close();
  canvas.drawPath(paper, Paint()..color = const Color(0xFFFDFDFD));
  canvas.drawPath(
    paper,
    Paint()
      ..color = const Color(0xFF8A94A6)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2,
  );
  // 折角
  final fold = Path()
    ..moveTo(rect.left + w * 0.66, rect.top + h * 0.06)
    ..lineTo(rect.left + w * 0.66, rect.top + h * 0.26)
    ..lineTo(rect.left + w * 0.90, rect.top + h * 0.26)
    ..close();
  canvas.drawPath(fold, Paint()..color = const Color(0xFFD9E2EC));
  final linePaint = Paint()
    ..color = const Color(0xFFB9C2CE)
    ..strokeWidth = 1.4;
  for (var i = 0; i < 3; i++) {
    final y = rect.top + h * (0.42 + i * 0.14);
    canvas.drawLine(
      Offset(rect.left + w * 0.24, y),
      Offset(rect.left + w * 0.76, y),
      linePaint,
    );
  }
}

/// 地球图标（自绘矢量：蓝球＋经纬线＋绿色陆地块），飞文件的
/// 落点与最小化小条共用。
void paintXpGlobeIcon(Canvas canvas, Rect rect) {
  final center = rect.center;
  final radius = rect.shortestSide / 2 - 1;
  if (radius <= 2) return;
  final circle = Rect.fromCircle(center: center, radius: radius);
  // 海洋：浅蓝球体＋左上高光
  canvas.drawCircle(center, radius, Paint()..color = const Color(0xFF7EC3F2));
  canvas.save();
  canvas.clipPath(Path()..addOval(circle));
  // 陆地：几块绿色椭圆（示意，不求地理准确）
  final land = Paint()..color = const Color(0xFF58B368);
  canvas.drawOval(
    Rect.fromCenter(
      center: center + Offset(-radius * 0.38, -radius * 0.30),
      width: radius * 0.85,
      height: radius * 0.55,
    ),
    land,
  );
  canvas.drawOval(
    Rect.fromCenter(
      center: center + Offset(radius * 0.42, -radius * 0.05),
      width: radius * 0.7,
      height: radius * 0.5,
    ),
    land,
  );
  canvas.drawOval(
    Rect.fromCenter(
      center: center + Offset(radius * 0.05, radius * 0.48),
      width: radius * 0.8,
      height: radius * 0.5,
    ),
    land,
  );
  canvas.drawOval(
    Rect.fromCenter(
      center: center + Offset(-radius * 0.45, -radius * 0.52),
      width: radius * 0.7,
      height: radius * 0.45,
    ),
    Paint()..color = const Color(0xFFBFE6FF),
  );
  canvas.restore();
  // 经线（两条椭圆弧）＋纬线（两条弦）
  final grid = Paint()
    ..color = const Color(0xFF2B6CB0)
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.1;
  canvas.drawOval(
    Rect.fromCenter(center: center, width: radius * 0.9, height: radius * 2),
    grid,
  );
  canvas.drawOval(
    Rect.fromCenter(center: center, width: radius * 1.5, height: radius * 2),
    grid,
  );
  for (final dy in [-0.45, 0.45]) {
    final y = center.dy + radius * dy;
    final halfChord = radius * math.sqrt(1 - dy * dy);
    canvas.drawLine(
      Offset(center.dx - halfChord, y),
      Offset(center.dx + halfChord, y),
      grid,
    );
  }
  // 球体描边
  canvas.drawCircle(
    center,
    radius,
    Paint()
      ..color = const Color(0xFF1D5FA8)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4,
  );
}

/// 地球图标画笔（小条/动画区静态落点用）。
class XpGlobeIconPainter extends CustomPainter {
  const XpGlobeIconPainter();

  @override
  void paint(Canvas canvas, Size size) {
    paintXpGlobeIcon(canvas, Offset.zero & size);
  }

  @override
  bool shouldRepaint(XpGlobeIconPainter old) => false;
}

/// XP 风格硬盘图标：侧视硬盘盒（上盖斜面＋正面凹槽＋绿色指示灯）。
///
/// 2026-12-07 用户令：导入弹窗搬运示意右边原来是地球，改成硬盘——
/// 数据是落到本机硬盘上，不是传到网上。画法与 [XpFileIconPainter]
/// 同口径（自绘矢量、1px 深描边、柔和渐变），落到 [rect] 里自适应。
/// [active] 为真时指示灯点亮并带一圈光晕（文件落进硬盘那一刻）。
void paintXpDiskIcon(Canvas canvas, Rect rect, {bool active = false}) {
  final w = rect.width;
  final h = rect.height;
  double x(double k) => rect.left + w * k;
  double y(double k) => rect.top + h * k;

  // 投影：贴地的一层软阴影，让它坐在那儿而不是飘着。
  canvas.drawOval(
    Rect.fromCenter(
      center: Offset(x(0.5), y(0.94)),
      width: w * 0.82,
      height: h * 0.14,
    ),
    Paint()..color = const Color(0x33000000),
  );

  final top = y(0.34);
  final bodyTop = top + h * 0.05;
  final bodyRect = Rect.fromLTWH(x(0.04), bodyTop, w * 0.92, h * 0.52);

  // 上盖斜面（3D 感：后窄前宽的梯形，比正面亮一档）。
  final lid = Path()
    ..moveTo(x(0.04), bodyTop + h * 0.02)
    ..lineTo(x(0.12), y(0.16))
    ..lineTo(x(0.88), y(0.16))
    ..lineTo(x(0.96), bodyTop + h * 0.02)
    ..close();
  canvas.drawPath(
    lid,
    Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFFFFFFFF), Color(0xFFE2E2E2)],
      ).createShader(lid.getBounds()),
  );
  canvas.drawPath(
    lid,
    Paint()
      ..color = const Color(0xFF6E6E6E)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1,
  );

  // 盒体正面：银灰渐变（上亮下暗，XP 金属面板）。
  final body = RRect.fromRectAndRadius(bodyRect, Radius.circular(w * 0.05));
  canvas.drawRRect(
    body,
    Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFFFBFBFB), Color(0xFFE4E4E4), Color(0xFFCFCFCF)],
        stops: [0.0, 0.55, 1.0],
      ).createShader(bodyRect),
  );
  canvas.drawRRect(
    body,
    Paint()
      ..color = const Color(0xFF6E6E6E)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1,
  );

  // 正面凹槽（内嵌面板）：暗底＋内阴影，看着是凹进去的。
  final slotRect = Rect.fromLTWH(
    x(0.12),
    bodyTop + h * 0.11,
    w * 0.58,
    h * 0.24,
  );
  final slot = RRect.fromRectAndRadius(slotRect, Radius.circular(w * 0.025));
  canvas.drawRRect(slot, Paint()..color = const Color(0xFFC4CAD1));
  canvas.drawRRect(
    slot,
    Paint()
      ..color = const Color(0xFF8D959E)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0,
  );
  // 凹槽下沿的一道亮线：内阴影的反光边。
  canvas.drawLine(
    Offset(slotRect.left + w * 0.03, slotRect.bottom + 1),
    Offset(slotRect.right - w * 0.03, slotRect.bottom + 1),
    Paint()
      ..color = const Color(0xFFFFFFFF)
      ..strokeWidth = 1.0,
  );

  // 指示灯：绿的才像在工作，[active] 时点亮并加光晕。
  final led = Offset(x(0.82), bodyTop + h * 0.23);
  final ledR = w * 0.055;
  if (active) {
    canvas.drawCircle(
      led,
      ledR * 2.4,
      Paint()..color = const Color(0x5533DD55),
    );
  }
  canvas.drawCircle(
    led,
    ledR,
    Paint()..color = active ? const Color(0xFF52E052) : const Color(0xFF86A886),
  );
  canvas.drawCircle(
    led,
    ledR,
    Paint()
      ..color = active ? const Color(0xFF177A2C) : const Color(0xFF5D7A5D)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.9,
  );

  // 右下两颗小铆钉，别让面板空着（XP 机箱同款细节）。
  final rivet = Paint()..color = const Color(0xFFA9AFB6);
  for (final kx in [0.76, 0.88]) {
    canvas.drawCircle(Offset(x(kx), bodyTop + h * 0.42), w * 0.017, rivet);
  }
}

/// 硬盘图标画笔（搬运示意落点 / 迷你条用）。
class XpDiskIconPainter extends CustomPainter {
  const XpDiskIconPainter({this.active = false});

  /// 指示灯是否点亮（文件正往里落 / 任务正在跑）。
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    paintXpDiskIcon(canvas, Offset.zero & size, active: active);
  }

  @override
  bool shouldRepaint(XpDiskIconPainter old) => old.active != active;
}
