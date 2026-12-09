/// 导入临时连接的内存纪律（2026-11-29 导入闪退修复批）。
///
/// 账本：千万行级合并库导入时，峰值由「页缓存 + 内存映射 +
/// 索引构建」三段构成。火蚁侧同型事故已定案：其导入临时连接
/// 开了 256MB 页缓存 + 256MB 内存映射，建索引段峰值冲过
/// 500MB 被鸿蒙容器杀进程，修法是缓存降 32MB + 关内存映射。
/// 凡人侧各导入临时连接此前只设 foreign_keys / synchronous，
/// 页缓存与内存映射全走 SQLite 缺省（缺省缓存约 2MB、映射
/// 缺省关），桌面实测整份导入峰值 233–244MB——真机被杀更可
/// 能落在提交换库段（旧实现整份拷贝在用库 + 拷贝中被杀留半
/// 份文件）。本口径把纪律钉死成显式值，防止任何一处临时连接
/// 日后被单独放大，也让建索引段的峰值上界可预期：
///
/// - `cache_size = -32768`：页缓存上限 32MB（负数 = KiB）；
/// - `mmap_size = 0`：关内存映射，临时库不吃映射额度。
///
/// 只许用在导入临时连接上。在用库的读连接有自己的定版口径
/// （actress_database 的 16MB 缓存 + 256MB 映射是读路径定
/// 版），不在本批范围。
Future<void> applyImportMemoryPragmas(
  Future<void> Function(String sql) execute,
) async {
  await execute('PRAGMA cache_size = -32768');
  await execute('PRAGMA mmap_size = 0');
}
