// 轮播每小时轮换取样（2026-12-09 用户令「一小时轮流切换
// 视频显示到轮播里」）：同一小时内取样稳定（杀进程重进按
// 当前小时取样一致），跨小时换一批。纯函数、自带 PRNG，
// 不依赖平台 Random 的种子实现，跨进程结果一致。

/// 小时桶：本地时间整点为界的单调序号。
int hourlyBucket(DateTime now) =>
    now.millisecondsSinceEpoch ~/ Duration.millisecondsPerHour;

/// 按当前小时桶从 [pool] 确定性洗牌取前 [count] 个。
/// [salt] 区分不同轮播带（演员库/影视区各换各的批）。
/// pool 不足 count 时全取（顺序仍按本小时洗牌）。
List<T> hourlySample<T>(
  List<T> pool,
  int count, {
  DateTime? now,
  String salt = '',
}) {
  if (pool.isEmpty || count <= 0) return const [];
  final order = hourlyShuffledIndices(pool.length, now: now, salt: salt);
  return [for (final i in order.take(count)) pool[i]];
}

/// 本小时的确定性洗牌下标（Fisher-Yates + xorshift32）。
List<int> hourlyShuffledIndices(int length, {DateTime? now, String salt = ''}) {
  final indices = List<int>.generate(length, (i) => i);
  if (length < 2) return indices;
  var state = _seed(hourlyBucket(now ?? DateTime.now()), salt);
  int next() {
    // xorshift32，state 恒非 0。
    state ^= (state << 13) & 0xFFFFFFFF;
    state ^= state >> 17;
    state ^= (state << 5) & 0xFFFFFFFF;
    state &= 0xFFFFFFFF;
    return state;
  }

  for (var i = length - 1; i > 0; i--) {
    final j = next() % (i + 1);
    final tmp = indices[i];
    indices[i] = indices[j];
    indices[j] = tmp;
  }
  return indices;
}

int _seed(int bucket, String salt) {
  var hash = 0x811C9DC5;
  for (final unit in salt.codeUnits) {
    hash = ((hash ^ unit) * 0x01000193) & 0xFFFFFFFF;
  }
  var seed = (bucket * 0x9E3779B1 + hash) & 0xFFFFFFFF;
  // 再搅一轮，避免相邻小时种子只差常数导致洗牌相近。
  seed ^= seed >> 16;
  seed = (seed * 0x85EBCA6B) & 0xFFFFFFFF;
  seed ^= seed >> 13;
  return seed == 0 ? 0x2545F491 : seed;
}
