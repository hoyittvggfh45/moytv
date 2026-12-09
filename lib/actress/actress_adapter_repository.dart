// 适配层（回移植版）：AppRepository 直接用魔蚁宿主原类
// （lib/core_bridge.dart，鸿蒙视界适配层本就是它的子集 +
// actressPan115Gateway 一口）；115 网关抽象与生产实现保留
// 鸿蒙版，引擎走魔蚁 CloudDriveFactory 单例。
//
// actressPan115Gateway 一口在魔蚁侧不挂在 AppRepository 上
// （宿主仓储没有这个方法），改由 actress_online_detail 的
// actressPan115GatewayOf 在生产仓储时构造 MoyiPan115Gateway。

import 'package:shared_preferences/shared_preferences.dart';

import '../cloud_drive/cloud_115_offline.dart'
    show Pan115OfflineTask, pan115FileForCode;
import '../cloud_drive/cloud_drive_factory.dart' show CloudDriveFactory;
import '../cloud_drive/cloud_drive_types.dart' show CloudDriveFile;
import '../cloud_drive/cloud_providers.dart' show CloudDirectLink;

export '../core_bridge.dart' show AppFailure, AppRepository, NativeRepository;

import '../core_bridge.dart' show AppRepository, NativeRepository;

/// 后台补线等无入口仓储的服务用的共享生产仓储（懒建单例，
/// 与鸿蒙视界 XiuxianAppRepository.shared 同口径）。
AppRepository get actressSharedRepository =>
    _actressSharedRepository ??= NativeRepository();
AppRepository? _actressSharedRepository;

/// 演员库详情页用的 115 网关（火蚁 Pan115Gateway 同签名同
/// 语义）：登录态/搜文件/取直链/离线提交与任务/本地已提交
/// 记录。所有方法失败都兜底成安全值（未登录同款处理），
/// 页面据此决定显隐，绝不抛错挡页。
///
/// 鸿蒙侧类型原在火蚁 cloud_115_offline.dart 里随网关一同定
/// 义；抽象落本适配层，actress_magnet_play /
/// actress_magnet_enrich 从本文件取。
abstract class Pan115Gateway {
  Future<bool> isLoggedIn();
  Future<CloudDriveFile?> findFileByCode(String code);
  Future<CloudDirectLink?> directLink(CloudDriveFile file);
  Future<List<Pan115OfflineTask>> listOfflineTasks();
  Future<bool> submitOffline(String url);
  Future<Set<String>> submittedHashes();
  Future<void> recordSubmitted(String hash);
}

/// 生产网关：走魔蚁网盘引擎单例（[CloudDriveFactory]），
/// 登录态与取链全部复用既有 115 链（引擎 pan115LoggedIn /
/// searchPan115Files / pan115DirectLink / pan115OfflineClient），
/// 不另起登录——与鸿蒙视界同口径。
class MoyiPan115Gateway implements Pan115Gateway {
  /// 本地已提交记录键（infohash 集合）：与火蚁同键，自动离
  /// 线去重第一道。
  static const submittedPrefsKey = 'actress_pan115_submitted_hashes';

  @override
  Future<bool> isLoggedIn() async {
    try {
      return (await CloudDriveFactory.engine()).pan115LoggedIn;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<CloudDriveFile?> findFileByCode(String code) async {
    try {
      final files = await (await CloudDriveFactory.engine())
          .searchPan115Files(code);
      return pan115FileForCode(files, code);
    } catch (_) {
      return null;
    }
  }

  /// 直链内存缓存（照火蚁口径：按文件 pickcode 键、TTL
  /// 10 分钟，取过的链短时内复用、过期重取）。
  final _linkCache = <String, (CloudDirectLink, DateTime)>{};
  static const _linkTtl = Duration(minutes: 10);

  @override
  Future<CloudDirectLink?> directLink(CloudDriveFile file) async {
    final pickcode = file.extra['pickcode'] ?? '';
    final key = pickcode.isNotEmpty ? pickcode : file.id;
    final cached = _linkCache[key];
    if (cached != null && DateTime.now().difference(cached.$2) < _linkTtl) {
      return cached.$1;
    }
    try {
      final link = await (await CloudDriveFactory.engine())
          .pan115DirectLink(file);
      if (key.isNotEmpty) {
        _linkCache[key] = (link, DateTime.now());
      }
      return link;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<Pan115OfflineTask>> listOfflineTasks() async {
    try {
      final client = (await CloudDriveFactory.engine())
          .pan115OfflineClient();
      if (client == null) return const [];
      return await client.listTasks();
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<bool> submitOffline(String url) async {
    try {
      final client = (await CloudDriveFactory.engine())
          .pan115OfflineClient();
      if (client == null) return false;
      return (await client.submitOffline(url)).ok;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<Set<String>> submittedHashes() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return (prefs.getStringList(submittedPrefsKey) ?? const []).toSet();
    } catch (_) {
      return const {};
    }
  }

  @override
  Future<void> recordSubmitted(String hash) async {
    if (hash.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final current = (prefs.getStringList(submittedPrefsKey) ?? const [])
          .toSet();
      if (current.add(hash)) {
        await prefs.setStringList(submittedPrefsKey, current.toList());
      }
    } catch (_) {
      // 记录失败不挡提交流程（任务列表去重还在）。
    }
  }
}
