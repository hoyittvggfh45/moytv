/// 拖动调进度的统一映射（用户 2026-12-09 报障：拖一下就到头）。
///
/// 旧口径把手指的**绝对位置**映射到整集时间轴：按在屏幕右侧起手，
/// 一动就跳到结尾附近；长片里横滑几十像素就是几十分钟。新口径一律
/// **相对位移**：以起手时的播放位置为原点，横滑整屏宽最多 ±90 秒
/// （短片按总时长一半封顶），进度条拖动则手指离条越远增益越小
/// （精细拖动），松手才真正 seek、拖动中只预览。
library;

/// 横滑整屏宽对应的秒数上限。
const double kSwipeSeekFullWidthSeconds = 90;

/// 横滑快进目标：[start] 为起手位置，[dx] 为相对起手的横向位移像素，
/// [width] 为手势面宽度。结果夹在 [0, duration]。
Duration swipeSeekTarget({
  required Duration start,
  required double dx,
  required double width,
  required Duration duration,
}) {
  if (width <= 0 || duration <= Duration.zero) return start;
  final totalSeconds = duration.inMilliseconds / 1000;
  // 短片整屏滑过半集就够了，避免一滑到头；下限 10 秒保手感。
  var span = totalSeconds / 2;
  if (span > kSwipeSeekFullWidthSeconds) span = kSwipeSeekFullWidthSeconds;
  if (span < 10) span = totalSeconds < 10 ? totalSeconds : 10;
  final deltaMs = dx / width * span * 1000;
  final targetMs = (start.inMilliseconds + deltaMs)
      .clamp(0.0, duration.inMilliseconds.toDouble())
      .round();
  return Duration(milliseconds: targetMs);
}

/// 进度条相对拖动的目标比例：[origin] 为起手比例，[dx]/[width] 为
/// 横向位移比例，[dy] 为手指离进度条的纵向距离——离得越远增益越小
/// （24px 内 1:1，约 184px 处降到 0.08），长片也能精细定位。
double seekBarDragValue({
  required double origin,
  required double dx,
  required double width,
  double dy = 0,
}) {
  if (width <= 0) return origin.clamp(0.0, 1.0);
  final away = dy.abs();
  final gain = away <= 24 ? 1.0 : (1 - (away - 24) / 160).clamp(0.08, 1.0);
  return (origin + dx / width * gain).clamp(0.0, 1.0);
}
