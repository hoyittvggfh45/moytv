// 演员库移植垫片：网盘引擎单例工厂。装配与魔蚁
// core_bridge 的 _createCloudDriveEngine 同口径（同一份
// SharedPreferences 凭证存储、http 直连），全应用共用一个
// 引擎实例，目录/条目缓存才能接得上。

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'cloud_credential_store.dart';
import 'cloud_drive_engine.dart';
import 'cloud_drive_settings.dart';

class CloudDriveFactory {
  CloudDriveFactory._();

  static Future<CloudCredentialStore>? _storeFuture;
  static Future<CloudDriveEngine>? _engineFuture;

  static Future<CloudCredentialStore> credentialStore() {
    return _storeFuture ??= () async {
      final prefs = await SharedPreferences.getInstance();
      return CloudCredentialStore(prefs);
    }();
  }

  static Future<CloudDriveEngine> engine() {
    return _engineFuture ??= () async {
      final store = await credentialStore();
      await CloudDriveSettings.load();
      return CloudDriveEngine(
        credentialStore: store,
        httpClient: http.Client(),
        showSuspectedAds: () => CloudDriveSettings.showSuspectedAdVideosNow,
      );
    }();
  }
}
