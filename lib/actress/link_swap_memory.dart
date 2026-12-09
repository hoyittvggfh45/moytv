// 换域名记忆（2026-12-07 用户令「替换成功但 db 文件没保存新域名，
// 版本更新或卸载重做重新挂载又要换」）：
//
// 背景：who's 挂载库的换域名是「改文件」的活。只要改完的结果没跟着
// 文件一起活下来（比如挂载的是应用私有目录里的副本、或者用户重新
// 从 MYTV/db 再挂一次把副本覆盖回老库），用户就得一遍遍手换。
//
// 这里只做一件小事：把「上次换成哪个新域名」和「这份文件换完的
// 戳记（大小＋修改时间）」记在应用私有目录的一个小 JSON 里。
// - 换域名弹窗的默认新域名取这里（不用每次手打）。
// - 挂载/打开挂载库时，按戳记判断这份文件是否已经换过；没换过、
//   且库里还有老域名，就用记着的域名自动再换一次——用户重新挂载、
//   覆盖安装、重装后再挂，都不用再点一次。
//
// 口径：只记事实，不碰数据库本体；读不到/写不下不挡任何功能。
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../services/public_folder.dart';

/// 一份库换完域名的戳记。
class LinkSwapMark {
  const LinkSwapMark({
    required this.sizeBytes,
    required this.mtimeMs,
    required this.oldHost,
    required this.newHost,
    required this.atMs,
  });

  final int sizeBytes;
  final int mtimeMs;
  final String oldHost;
  final String newHost;
  final int atMs;

  bool matchesFile(int? size, int? mtime) =>
      size != null && mtime != null && size == sizeBytes && mtime == mtimeMs;

  Map<String, dynamic> toJson() => {
    's': sizeBytes,
    'm': mtimeMs,
    'o': oldHost,
    'n': newHost,
    'at': atMs,
  };

  factory LinkSwapMark.fromJson(Map<String, dynamic> json) => LinkSwapMark(
    sizeBytes: (json['s'] as num?)?.toInt() ?? 0,
    mtimeMs: (json['m'] as num?)?.toInt() ?? 0,
    oldHost: (json['o'] as String?) ?? '',
    newHost: (json['n'] as String?) ?? '',
    atMs: (json['at'] as num?)?.toInt() ?? 0,
  );
}

/// 换域名记忆存储（JSON 落应用私有文档目录，跟挂载登记同路数）。
class LinkSwapMemory {
  LinkSwapMemory({Future<Directory> Function()? directoryResolver})
    : _directoryResolver = directoryResolver ?? _defaultDirectory;

  static LinkSwapMemory instance = LinkSwapMemory();

  static Future<Directory> _defaultDirectory() =>
      getApplicationDocumentsDirectory();

  final Future<Directory> Function() _directoryResolver;

  String? _defaultHost;
  Map<String, LinkSwapMark> _marks = <String, LinkSwapMark>{};
  bool _loaded = false;

  /// 外部存储上的镜像（2026-12-07）：应用私有目录在**卸载重装**时会被
  /// 系统清掉，用户说的正是「卸载重做、重新挂载又要换」。所以再往
  /// 手机存储的 MYTV 目录写一份小镜像——那个目录随手机走、重装还在。
  /// 没有「所有文件访问权限」或目录不存在就跳过，不影响主存储。
  static const String mirrorFileName = '.hmtomato_link_swap.json';

  Future<Directory?> _mirrorDirectory() async {
    try {
      final root = await PublicFolder.publicRoot().timeout(
        const Duration(seconds: 5),
        onTimeout: () => '',
      );
      if (root.isEmpty) return null;
      final dir = Directory(p.join(root, 'MYTV'));
      if (!await dir.exists()) return null;
      return dir;
    } catch (_) {
      return null;
    }
  }

  Future<File?> _mirrorFile() async {
    final dir = await _mirrorDirectory();
    if (dir == null) return null;
    return File(p.join(dir.path, mirrorFileName));
  }

  Future<File> _file() async {
    final dir = await _directoryResolver();
    return File(p.join(dir.path, 'link_swap_memory.json'));
  }

  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final file = await _file();
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return;
      final host = decoded['h'];
      if (host is String && host.isNotEmpty) _defaultHost = host;
      final marks = decoded['m'];
      if (marks is Map) {
        final out = <String, LinkSwapMark>{};
        marks.forEach((key, value) {
          if (key is String && value is Map) {
            out[key] = LinkSwapMark.fromJson(
              value.map((k, v) => MapEntry(k.toString(), v)),
            );
          }
        });
        _marks = out;
      }
    } catch (_) {
      // 读不到按没有记忆处理，不挡功能。
    }
    await _absorbMirror();
  }

  /// 把外部镜像里、私有目录没有的条目补进来（不覆盖本次已有的）。
  Future<void> _absorbMirror() async {
    try {
      final mirror = await _mirrorFile();
      if (mirror == null || !await mirror.exists()) return;
      final decoded = jsonDecode(await mirror.readAsString());
      if (decoded is! Map) return;
      final host = decoded['h'];
      if (_defaultHost == null && host is String && host.isNotEmpty) {
        _defaultHost = host;
      }
      final marks = decoded['m'];
      if (marks is Map) {
        marks.forEach((key, value) {
          if (key is String && value is Map && !_marks.containsKey(key)) {
            _marks[key] = LinkSwapMark.fromJson(
              value.map((k, v) => MapEntry(k.toString(), v)),
            );
          }
        });
      }
    } catch (_) {
      // 镜像读不到（没权限/文件坏了）就当没有。
    }
  }

  Future<void> _save() async {
    final payload = jsonEncode({
      'h': _defaultHost ?? '',
      'm': {
        for (final entry in _marks.entries) entry.key: entry.value.toJson(),
      },
    });
    try {
      final file = await _file();
      await file.writeAsString(payload);
    } catch (_) {
      // 落不下不挡功能：本次会话内内存里仍有效。
    }
    // 外部镜像：卸载重装后靠它把「上次换成的域名」接回来。
    try {
      final mirror = await _mirrorFile();
      if (mirror != null) await mirror.writeAsString(payload);
    } catch (_) {
      // 没权限/目录不在：跳过，不影响私有目录那份。
    }
  }

  /// 上次用过的新域名（没有记忆时回 null）。
  Future<String?> defaultNewHost() async {
    await _ensureLoaded();
    return _defaultHost;
  }

  /// 记住用户这次填的新域名，下次弹窗默认填它。
  Future<void> rememberDefaultHost(String host) async {
    final value = host.trim().toLowerCase();
    if (value.isEmpty) return;
    await _ensureLoaded();
    _defaultHost = value;
    await _save();
  }

  Future<LinkSwapMark?> markFor(String dbPath) async {
    await _ensureLoaded();
    return _marks[dbPath];
  }

  /// 记一份库换完的戳记（大小/修改时间取换完当下的文件状态）。
  Future<void> recordSwap({
    required String dbPath,
    required String oldHost,
    required String newHost,
  }) async {
    await _ensureLoaded();
    int size = 0;
    int mtime = 0;
    try {
      final stat = await File(dbPath).stat();
      size = stat.size;
      mtime = stat.modified.millisecondsSinceEpoch;
    } catch (_) {
      // 取不到戳记就记 0：下次会再核一次，只是省不下那一次扫描。
    }
    _marks[dbPath] = LinkSwapMark(
      sizeBytes: size,
      mtimeMs: mtime,
      oldHost: oldHost.toLowerCase(),
      newHost: newHost.toLowerCase(),
      atMs: DateTime.now().millisecondsSinceEpoch,
    );
    _defaultHost = newHost.toLowerCase();
    await _save();
  }

  /// 清掉一份库的戳记（文件被换掉/删掉时用）。
  Future<void> clearMark(String dbPath) async {
    await _ensureLoaded();
    if (_marks.remove(dbPath) == null) return;
    await _save();
  }
}
