// 演员库移植垫片：鸿蒙视界随包站点模块按需装回。魔蚁
// 内置站随包即在 SourceSite 站表里，contains 按站表判定，
// install 对已知站恒成功、未知站恒失败。

import '../models.dart';

class BuiltinSiteModules {
  BuiltinSiteModules._();

  static Future<void> load() async {}

  static bool contains(String siteId) => SourceSite.isKnown(siteId);

  static Future<bool> install(String siteId) async =>
      SourceSite.isKnown(siteId);
}
