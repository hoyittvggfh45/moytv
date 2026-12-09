// 演员库移植垫片：鸿蒙视界 SourceRegistry 在演员库里的
// 用量只有 clientFor / installBuiltinSite / syncSqlSites。
// 魔蚁站表在 SourceSite 注册表里：已知站（内置/导入/自定义/
// 网盘）才给客户端，未知 id 回 null（跨站探活按站失败，
// 与鸿蒙口径一致）。

import '../models.dart';
import 'drama_site_content.dart';

enum ContentType { video, mixed, drama, novel, audio, comic }

class SourceRegistry {
  SourceRegistry._();
  static final SourceRegistry instance = SourceRegistry._();

  Future<DramaSiteContentClient?> clientFor(String siteId) async {
    if (siteId.isEmpty) return null;
    if (!SourceSite.isKnown(siteId)) return null;
    final imported = SourceSite.importedSites[siteId];
    if (imported != null && imported.importType == 'py') {
      return PyDramaSiteClient(siteId);
    }
    return RepositoryDramaSiteClient(siteId);
  }

  /// 魔蚁内置站随包即在站表里，无需按需装回；已知站即成功。
  Future<void> installBuiltinSite(String siteId) async {}

  /// SQL 站同步是鸿蒙站库机制；魔蚁导入站由宿主登记表维护。
  Future<void> syncSqlSites() async {}
}

/// py 导入站客户端标记类（whos 爬取据此做依赖自检）：
/// 行为与普通仓储客户端一致，pyPath 指向导入蜘蛛文件。
class PyDramaSiteClient extends RepositoryDramaSiteClient {
  PyDramaSiteClient(super.siteId);
  String get pyPath => SourceSite.importedPyFiles[siteId] ?? '';
}
