/// 女优库数据库分发包口径（2026-12-05 在线导入对齐批，与凡人
/// 线逐字同值——同一个仓库、同一个包，两壳共用一份登记）。
///
/// 官方瘦身库（slim3）打成 data 类数据包上架插件仓库，数据库
/// 管理页点「在线导入」就后台下载＋自动导入，不再经 TG 拿文
/// 件、手动选文件。本文件只放常量：市场装载器与在线导入任务
/// （actress_db_market）共用，单独成文免得两边互相 import
/// 成环。
class ActressDbPackage {
  ActressDbPackage._();

  /// 数据包 id（与女优库索引数据包 com.fanren.plugin.data.
  /// actress_index 并列、类目分开：那个是「数据」，这个是
  /// 「数据库」）。
  static const String packageId = 'com.fanren.plugin.data.actress_db';

  /// 包内载荷文件名：slim3 的 .db.gz 原名（导入分发按 .db.gz
  /// 认库，名字不影响判定、留原名便于对账）。
  static const String payloadFileName = 'actress_library_slim.db.gz';

  /// 本包内库自报的 library_version（schema_meta）：「当前导入
  /// 的就是这一版」判定拿激活记录里的这个值与索引条目
  /// version 对照。
  static const String libraryVersion = '20261129slim3';
}
