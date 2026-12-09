import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'actress_mytv_bind.dart';

/// 演员库内部工作库文件名。文件名沿用老的 `女优库.db`，
/// 落点见 [actressWorkingDbPath]。
const actressWorkingDbFileName = '女优库.db';

/// 内部工作库路径：与导入落点**同一条路径**——直接委托
/// [ActressMytvBind.iosDbPath]（应用 documents 下 `actress/`
/// 子目录里的 `女优库.db`，导入槽 importedDbPath 的默认实现
/// 也是它），全仓只此一个路径来源，写读不许再分叉。
///
/// 存量迁移：旧口径下经列表页导入落在 documents/女优库.db
/// 的库，统一路径上没有非空文件而旧落点有非空文件时，一
/// 次性改名搬过去（同盘改名；失败不拦、照常返回统一路径，
/// 读库层按没导入处理、重导一次即落统一落点）。
Future<String> actressWorkingDbPath() async {
  final unified = await ActressMytvBind.instance.iosDbPath();
  try {
    final unifiedFile = File(unified);
    final unifiedOk =
        unifiedFile.existsSync() && unifiedFile.lengthSync() > 0;
    if (!unifiedOk) {
      Directory docs;
      try {
        docs = await getApplicationDocumentsDirectory();
      } catch (_) {
        docs = Directory.systemTemp;
      }
      final legacy = File(path.join(docs.path, actressWorkingDbFileName));
      if (legacy.existsSync() && legacy.lengthSync() > 0) {
        if (unifiedFile.existsSync()) await unifiedFile.delete();
        await legacy.rename(unified);
      }
    }
  } catch (_) {
    // 迁移失败不拦路径解析（见函数注释）。
  }
  return unified;
}
