// 数据库导入进度窗（2026-12-03 按用户给的设计图做的 XP 版）：
//
// 标题栏「正在导入数据库」＋文件名行（文件夹图标）＋「文件 → 硬盘」
// 的搬运示意＋凹面板里的三段文案（正在导入 / 已处理 N 条语句 /
// 估计剩余时间）＋分段绿进度条＋银色「取消」。
//
// 这个窗不是页面内嵌的进度条：任务一开跑就自动弹出，任务结束
// （成功 / 失败 / 取消）自己关掉。窗上的取消直接置服务的取消标志，
// 关窗按钮与「取消」同义。
//
// 2026-12-03 二次修（用户报「无法取消」「文件没从左到右飘」）：
// ① 原来取消按钮和「任务结束后自动关窗」共用一个 _closing 标志，
//    点了取消之后 _closing 已经是 true，任务真停下来时反而不关窗，
//    窗上那行数字就那么冻着——看着就是「取消没反应」。现在两个
//    标志分开：_cancelTapped 只管按钮，_popScheduled 只管关窗；
//    而且点了取消立刻把面板文案换成「正在取消…」，按钮变灰，用户
//    一按就有反馈。
// ② 搬运示意原来是一张静态自绘图，现在真做动画：一个小文件（带
//    折角的白页）沿虚线从左往右飞进硬盘，飞到尾巴淡出、硬盘指示灯
//    亮一下，循环播放；进度停止更新时动画也不会说谎（只有 running 才跑）。
//
// 2026-12-07 修：① 落点图标由地球换成硬盘（数据落本机）；
// ② 标题栏「—」最小化接上真动作：任务由进程级 ImportJobService
// 持有，窗收起后导入照跑，主界面留一条迷你任务条随时点回来。

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../actress/import_job_service.dart';
import 'xp_window_kit.dart';

/// 把秒数写成「X 分 Y 秒」/「Y 秒」。
String formatImportEta(int? seconds) {
  if (seconds == null || seconds <= 0) return '——';
  if (seconds < 60) return '$seconds 秒';
  final m = seconds ~/ 60;
  final s = seconds % 60;
  return s == 0 ? '$m 分' : '$m 分 $s 秒';
}

/// 按剩余比例估剩余时间；进度未知（fraction 为 null/0）回 null。
int? estimateImportRemaining({
  required Duration elapsed,
  required double? fraction,
}) {
  final f = fraction;
  if (f == null || f <= 0.001 || f >= 1) return null;
  if (elapsed.inMilliseconds <= 0) return null;
  final total = elapsed.inMilliseconds / f;
  final rest = (total - elapsed.inMilliseconds) / 1000;
  if (rest.isNaN || rest.isInfinite || rest < 0) return null;
  return rest.round();
}

/// 自动弹出的导入进度窗。挂在管理页上，任务 running 时显示。
class XpImportProgressDialog extends StatefulWidget {
  const XpImportProgressDialog({
    super.key,
    required this.job,
    required this.onCancel,
    this.fileName,
    this.onMinimize,
  });

  /// 进程级任务状态（ImportJobService.state）。
  final ValueListenable<ImportJobState> job;

  /// 用户点「取消」/关窗：调服务取消（幂等）。
  final VoidCallback onCancel;

  /// 列表里选中的文件名（任务状态里没有时用它兜底）。
  final String? fileName;

  /// 点标题栏「—」：收起窗口但不停任务（调用方负责记住最小化状态、
  /// 并在主界面留一条可点回来的迷你任务条）。为空时该键只是样式键。
  final VoidCallback? onMinimize;

  @override
  State<XpImportProgressDialog> createState() => _XpImportProgressDialogState();
}

class _XpImportProgressDialogState extends State<XpImportProgressDialog>
    with SingleTickerProviderStateMixin {
  /// 起跑时刻：算剩余时间用（进度是线性的，按已用时间折算）。
  final Stopwatch _watch = Stopwatch()..start();
  Timer? _ticker;
  ImportJobState _state = const ImportJobState();

  /// 用户按过「取消」：按钮变灰、面板文案换「正在取消…」。
  bool _cancelTapped = false;

  /// 已经排上「任务终局后自动关窗」：只排一次，避免重复 pop。
  bool _popScheduled = false;

  /// 「文件 → 地球」搬运示意的循环动画（0→1 一个文件飞一趟）。
  late final AnimationController _transfer;

  @override
  void initState() {
    super.initState();
    _state = widget.job.value;
    widget.job.addListener(_onJob);
    _transfer = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    )..repeat();
    // 每秒刷一次：剩余时间要靠时间流逝更新，进度事件本身不密集。
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _transfer.dispose();
    widget.job.removeListener(_onJob);
    super.dispose();
  }

  void _onJob() {
    if (!mounted) return;
    final next = widget.job.value;
    setState(() => _state = next);
    // 任务走到终局：窗自己退场（不留一个停住的进度条挡着页面）。
    // 注意这里不再受「点过取消」影响——正是那个共用标志让取消后
    // 的窗关不掉。
    if (next.phase != ImportJobPhase.running) {
      _transfer.stop();
      if (!_popScheduled) {
        _popScheduled = true;
        // 让终局闪一下再关，用户能看见结果。
        Timer(const Duration(milliseconds: 450), () {
          if (mounted) {
            // 用 pop 而不是 maybePop：本窗外层是 PopScope(canPop: false)
            // （不许返回键/点外面误关），maybePop 会被它挡下来，
            // 结果就是任务收尾了窗还挂着。
            Navigator.of(context).pop();
          }
        });
      }
    }
  }

  /// 最小化：任务照跑，只是把窗收起来。点了取消/任务已终局时不再
  /// 响应——那时窗本来就要关，没有「收起来接着跑」这回事。
  void _minimize() {
    if (_cancelTapped || _state.phase != ImportJobPhase.running) return;
    widget.onMinimize?.call();
    // 自己收起：调用方只记「最小化过」，pop 由窗自己做，别让每个
    // 调用点各写一遍。收起来以后任务终局不再重复 pop（_popScheduled）。
    _popScheduled = true;
    _transfer.stop();
    Navigator.of(context).pop();
  }

  void _cancel() {
    if (_cancelTapped) return;
    // 立刻给反馈：文案换「正在取消…」、按钮置灰。导入器在批间隙
    // 检查标志，通常几百毫秒内收尾。
    setState(() => _cancelTapped = true);
    widget.onCancel();
  }

  @override
  Widget build(BuildContext context) {
    final progress = _state.progress;
    final statements = progress?.statements ?? 0;
    final fraction = progress?.fraction;
    final eta = estimateImportRemaining(
      elapsed: _watch.elapsed,
      fraction: fraction,
    );
    final name = (_state.sourceName ?? widget.fileName ?? '').trim();
    final fileName = name.isEmpty ? '数据库文件' : name;
    // 点了取消后剩余时间已经没意义，别让它继续倒数骗人。
    final etaText = _cancelTapped ? '——' : formatImportEta(eta);
    final phaseText = _cancelTapped
        ? '正在取消，等当前这一批写完就停…'
        : (progress?.phaseLabel.isNotEmpty == true
              ? progress!.phaseLabel
              : '正在导入');

    return XpDialogHost(
      child: PopScope(
        canPop: false,
        child: XpWindowFrame(
          maxWidth: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              XpTitleBar(
                title: '正在导入数据库',
                onClose: _cancel,
                onMinimize: widget.onMinimize == null ? null : _minimize,
                minimizeButtonKey: const ValueKey('xp-import-minimize'),
                closeButtonKey: const ValueKey('xp-import-close'),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 文件名行：文件夹图标 + 名字（长了截断）
                    Row(
                      children: [
                        SizedBox(
                          width: 20,
                          height: 20,
                          child: CustomPaint(painter: XpFileIconPainter()),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            fileName,
                            key: const ValueKey('xp-import-file-name'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: Color(0xFF1A1A1A),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    // 搬运示意：文件夹 →(虚点)→ 地球，小文件沿虚线
                    // 从左往右飞过去（用户要的那个动画）。
                    SizedBox(
                      key: const ValueKey('xp-import-transfer'),
                      height: 46,
                      child: AnimatedBuilder(
                        animation: _transfer,
                        builder: (context, _) => CustomPaint(
                          painter: _TransferPainter(progress: _transfer.value),
                          child: const SizedBox.expand(),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    XpInsetPanel(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            phaseText,
                            key: const ValueKey('xp-import-phase'),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF1A1A1A),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '已处理 $statements 条语句',
                            key: const ValueKey('xp-import-statements'),
                            style: const TextStyle(
                              fontSize: 12,
                              color: Color(0xFF333333),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '估计剩余时间 $etaText',
                            key: const ValueKey('xp-import-eta'),
                            style: const TextStyle(
                              fontSize: 12,
                              color: Color(0xFF333333),
                            ),
                          ),
                          const SizedBox(height: 10),
                          XpSegmentedProgress(fraction: fraction),
                          const SizedBox(height: 12),
                          Align(
                            alignment: Alignment.centerRight,
                            child: XpSilverButton(
                              label: _cancelTapped ? '正在取消…' : '取消',
                              // 已经按过就不再响应：反复点没有意义，
                              // 只会让人以为按钮坏了。
                              onTap: _cancelTapped ? () {} : _cancel,
                              enabled: !_cancelTapped,
                              buttonKey: const ValueKey('xp-import-cancel'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 「文件夹 → 硬盘」的搬运示意（纯自绘：左边文件夹、中间一排虚线
/// 箭头、右边本机硬盘）＋一个沿虚线飞过去的小文件。
///
/// [progress] 为 0→1 的一趟：0 刚从文件夹出来、1 落进硬盘。末段
/// 淡出并缩小，硬盘在接住那一刻点亮指示灯，接着下一趟。
class _TransferPainter extends CustomPainter {
  _TransferPainter({required this.progress});

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final leftCx = size.width * 0.22;
    final rightCx = size.width * 0.78;

    // 文件夹
    final folder = Paint()..color = const Color(0xFFE8B84B);
    final folderEdge = Paint()
      ..color = const Color(0xFF8A6A18)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final fRect = Rect.fromLTWH(leftCx - 17, cy - 12, 34, 24);
    canvas.drawRect(fRect, folder);
    canvas.drawRect(fRect, folderEdge);
    canvas.drawRect(Rect.fromLTWH(leftCx - 17, cy - 16, 15, 5), folder);
    canvas.drawRect(Rect.fromLTWH(leftCx - 17, cy - 16, 15, 5), folderEdge);

    // 落点：本机硬盘（2026-12-07 用户令，原来是地球——数据落到硬盘
    // 上，不是传到网上）。文件落进那一刻指示灯点亮。
    final hx = rightCx;
    final arrived = progress > 0.86;
    paintXpDiskIcon(
      canvas,
      Rect.fromCenter(center: Offset(hx, cy + 1), width: 40, height: 34),
      active: arrived,
    );

    // 中间虚线
    final dash = Paint()
      ..color = const Color(0xFF716F64)
      ..strokeWidth = 1.2;
    final from = leftCx + 24;
    final to = hx - 28;
    for (var x = from; x < to; x += 8) {
      canvas.drawLine(Offset(x, cy), Offset(x + 4, cy), dash);
    }
    // 箭头
    final path = Path()
      ..moveTo(to - 2, cy - 5)
      ..lineTo(to + 6, cy)
      ..lineTo(to - 2, cy + 5);
    canvas.drawPath(
      path,
      Paint()
        ..color = const Color(0xFF716F64)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4,
    );

    // 飞过去的文件：沿虚线走，末段淡出、略缩，落地时地球已亮。
    final flight = progress.clamp(0.0, 1.0);
    final x = from + (to - from - 6) * flight;
    // 起落各留一小段淡入淡出，避免突然冒出来/突然消失。
    final fade = flight < 0.12
        ? flight / 0.12
        : (flight > 0.88 ? (1 - flight) / 0.12 : 1.0);
    final scale = 1.0 - 0.25 * (flight > 0.7 ? (flight - 0.7) / 0.3 : 0.0);
    // 轻微上下浮动，看着像"飘"而不是沿导轨平移。
    final y = cy - 2 - 3 * (1 - (2 * flight - 1) * (2 * flight - 1));
    _paintPage(canvas, Offset(x, y), scale, fade.clamp(0.0, 1.0));
  }

  /// 一张带折角的小白页（24×28 基准），[alpha] 控透明度。
  void _paintPage(Canvas canvas, Offset c, double scale, double alpha) {
    if (alpha <= 0) return;
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.scale(scale, scale);
    final w = 13.0;
    final h = 16.0;
    final body = Rect.fromCenter(center: Offset.zero, width: w, height: h);
    final paper = Paint()..color = Colors.white.withValues(alpha: alpha);
    final edge = Paint()
      ..color = const Color(0xFF4A4A4A).withValues(alpha: alpha)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    // 折角：右上角切一刀
    final fold = 4.0;
    final path = Path()
      ..moveTo(body.left, body.top)
      ..lineTo(body.right - fold, body.top)
      ..lineTo(body.right, body.top + fold)
      ..lineTo(body.right, body.bottom)
      ..lineTo(body.left, body.bottom)
      ..close();
    canvas.drawPath(path, paper);
    canvas.drawPath(path, edge);
    // 折角的小三角
    canvas.drawPath(
      Path()
        ..moveTo(body.right - fold, body.top)
        ..lineTo(body.right - fold, body.top + fold)
        ..lineTo(body.right, body.top + fold),
      edge,
    );
    // 两行字（示意这是"文件"）
    canvas.drawLine(
      Offset(body.left + 2.5, body.top + 6),
      Offset(body.right - 3, body.top + 6),
      edge..strokeWidth = 0.8,
    );
    canvas.drawLine(
      Offset(body.left + 2.5, body.top + 9),
      Offset(body.right - 5, body.top + 9),
      edge,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _TransferPainter oldDelegate) =>
      oldDelegate.progress != progress;
}
