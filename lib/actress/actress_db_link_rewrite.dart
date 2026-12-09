// 数据库管理「更换播放源码链接」（一键换域名，2026-12-05
// 用户令）：who's 换域名后，旧库里的播放/封面/头像链接全指
// 着老域名打不开；在数据库管理页选库，把老域名的链接批量
// 换成新域名续命。
//
// 口径沿革（逐条照最新令）：
// - 14:24 初令：不许全库一键全换成一个域名（多域名库，如全
//   球丽影 7 个域名各是不同来源/CDN，全换会误伤全毁）。
// - 14:37 定版收窄：替换源**锁定 who's 老域名
//   [kWhosLegacyLinkHost] 一个**——域名清单里其他域名只展
//   示、不给替换入口，从根上杜绝误伤别家 CDN（streamfastpro、
//   eemmhh01 等一字不动）。库里没有这个老域名＝这个库不用
//   换，界面中文明示。
// - 字段覆盖＝所有含该老域名的列：不靠登记列名猜，盘点时
//   全表全列扫含 :// 的值抽 host 计数，播放列、封面列、头
//   像列以及任何其他 URL 列都自动覆盖（治「换完还残留 1
//   条」）；替换只动含老域名的行、只换 host（scheme/路径/
//   参数原样），按列报数。
// - 默认新域名＝在线库现用 [kWhosCurrentLinkHost]，用户可改。
//
// 安全底盘：执行前整文件备份（同目录 .bak，改坏能还原）；
// 改动在单个事务里完成，中途失败全回滚；先只读盘点确认老
// 域名在场才备份与动笔。外来库适配（actress_foreign_db
// .dart）的只读口径不受影响——换域名是独立的写操作功能。
// 本文件所有开库一律 singleInstance: false 自开自关，绝不
// 碰演员库主连接的共享句柄（2026-11-28 database_closed
// 实证口径，见 actress_database.dart _openDbAt 注释）。

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:sqflite/sqflite.dart';

import 'actress_foreign_db.dart';
import 'link_swap_memory.dart';
import '../services/sql_text_stream.dart' show importFailureZh;

/// who's 老播放域名：本功能唯一允许的替换源（14:37 定版）。
const String kWhosLegacyLinkHost = 'v-proxy.imgcaches.cc';

/// 在线库现用域名：新域名输入框的默认值（用户可改）。
const String kWhosCurrentLinkHost = 'v.hersav.me';

/// 一处链接列（表名＋列名，均为库内原始名）。
class LinkColumnRef {
  const LinkColumnRef(this.table, this.column);

  final String table;
  final String column;

  String get label => '$table.$column';
}

/// 盘点出的一种域名：它出现在哪些列、各列多少行（同一行
/// 同一列里出现多次只算一行——「条数」口径＝会被改动的行
/// 数，与替换计数同口径）。
class LinkDomainStat {
  const LinkDomainStat({required this.host, required this.rowsByColumn});

  /// 小写域名（不含端口）。
  final String host;

  /// 列（LinkColumnRef.label）→ 含该域名的行数。
  final Map<String, int> rowsByColumn;

  int get totalRows => rowsByColumn.values.fold(0, (sum, n) => sum + n);
}

/// 一次换域名的结果：只报这次换的域名与各字段条数。
class LinkHostSwapOutcome {
  const LinkHostSwapOutcome({
    required this.oldHost,
    required this.newHost,
    required this.changedByColumn,
    required this.backupPath,
    required this.needed,
    this.residualRows = -1,
    this.errorZh,
  });

  final String oldHost;
  final String newHost;

  /// 列 → 实际改动的行数（顺序同扫描发现的列序）。
  final Map<String, int> changedByColumn;

  /// 执行前的整库备份文件路径；没执行（库里没有老域名）
  /// 时为 null。
  final String? backupPath;

  /// 库里有没有老域名（false＝这个库不用换，未动笔未备份）。
  final bool needed;

  /// 换完关库复核：库里还残留多少行含老域名的链接。
  /// 0＝确实写进库了；-1＝没法复核（开不了库等）。
  final int residualRows;

  /// 这一份跑失败时的中文原因（成功或不用换时为 null）。
  final String? errorZh;

  int get totalChanged => changedByColumn.values.fold(0, (sum, n) => sum + n);
}

/// 链接 host 形态：scheme://[userinfo@]host[:port]，host
/// 至少含一个点（公网域名/IP 的实际形态）；盘点与替换共
/// 用同一条正则，保证「数出来的条数」与「能改的行」严格
/// 同口径。userinfo 段不许跨 `/`，免得把路径里的 @ 误认
/// 成 userinfo。
final RegExp _linkHostPattern = RegExp(
  r'(https?)://(?:[^@\s/:]+(?::[^@\s/]*)?@)?'
  r'([A-Za-z0-9](?:[A-Za-z0-9\-]*[A-Za-z0-9])?'
  r'(?:\.[A-Za-z0-9](?:[A-Za-z0-9\-]*[A-Za-z0-9])?)+)'
  r'(?::(\d{1,5}))?',
  caseSensitive: false,
);

/// 从一格值里抽出全部 http(s) 链接的 host（小写、去重保
/// 序）。磁力、相对地址、纯文本抽不出（回空），与替换口径
/// 一致：抽不出的值永远不会被改。
List<String> extractHttpHosts(String cell) {
  if (!cell.contains('://')) return const [];
  final out = <String>[];
  final seen = <String>{};
  for (final match in _linkHostPattern.allMatches(cell)) {
    final host = match.group(2)!.toLowerCase();
    if (seen.add(host)) out.add(host);
  }
  return out;
}

/// 把一格值里 [oldHost] 的链接换成 [newHost]：命中后整段
/// authority 换新——只换 host 本体、**老端口不保留**（新域
/// 名不带端口，老端口是老源站的、带过去没意义，与鸿蒙影
/// 视定版同口径）；scheme（含大小写）、userinfo、路径、查
/// 询、片段、多链接格里的分隔符与其他域名全部原样。变体
/// 形态照样命中：大写 host、域名后带空格、无路径整段就是
/// 域名、一字段多集（用户实测「残留 1 条」的根因正是这
/// 些变体，字面替换会漏）。没有可换处回 null（＝不改）。
String? rewriteCellLinkHost(
  String cell, {
  required String oldHost,
  required String newHost,
}) {
  if (!cell.contains('://')) return null;
  final old = oldHost.toLowerCase();
  final pattern = RegExp(
    '((?:https?)://)((?:[^@\\s/:]+(?::[^@\\s/]*)?@)?)'
    '${RegExp.escape(old)}(?::\\d{1,5})?'
    r'(?![A-Za-z0-9\-.:])',
    caseSensitive: false,
  );
  var changed = false;
  final result = cell.replaceAllMapped(pattern, (match) {
    changed = true;
    return '${match.group(1)}${match.group(2)}$newHost';
  });
  return changed ? result : null;
}

/// 用户填的新域名归一：接受裸域名（example.com）或完整
/// 地址（https://example.com/任何路径——只取 host）。输
/// 入里带了端口也只取 host：新域名不带端口（定版口径，
/// 见 [rewriteCellLinkHost]）。回 null＝输入不是一个能用
/// 的域名（空、含空格、怪 scheme、端口非法等）。
String? parseNewHostInput(String raw) {
  var text = raw.trim();
  if (text.isEmpty || text.contains(RegExp(r'\s'))) return null;
  final lower = text.toLowerCase();
  if (lower.startsWith('https://')) {
    text = text.substring(8);
  } else if (lower.startsWith('http://')) {
    text = text.substring(7);
  } else if (text.contains('://')) {
    return null;
  }
  final cut = text.indexOf(RegExp(r'[/?#]'));
  if (cut >= 0) text = text.substring(0, cut);
  if (text.isEmpty) return null;
  var host = text;
  final colon = text.lastIndexOf(':');
  if (colon >= 0) {
    final port = int.tryParse(text.substring(colon + 1));
    if (port == null || port <= 0 || port > 65535) return null;
    host = text.substring(0, colon);
  }
  host = host.toLowerCase();
  final valid = RegExp(
    r'^[a-z0-9]([a-z0-9\-]*[a-z0-9])?'
    r'(\.[a-z0-9]([a-z0-9\-]*[a-z0-9])?)+$',
  ).hasMatch(host);
  return valid ? host : null;
}

/// 库格式中文名（弹窗展示用）：口径同 actress_foreign_db
/// 的指纹判定——自家格式优先、外来适配命中记格式名、都
/// 不命中记未识别。只用于显示，不决定能不能换（能不能换
/// 只看库里有没有老域名）。
String linkDbFormatName(ForeignDbFingerprint fingerprint) {
  if (isOwnLibraryFingerprint(fingerprint)) return '自家格式库';
  final adapter = foreignAdapterFor(fingerprint);
  if (adapter != null) return adapter.formatName;
  return '未识别格式';
}

/// 换域名引擎：盘点（只读）＋执行（先备份、单事务逐列换）。
class ActressDbLinkRewriter {
  const ActressDbLinkRewriter();

  static const _batchSize = 2000;

  /// 备份文件名：原名＋.bak（已存在同名备份时加时间戳，
  /// 不覆盖旧备份）。
  static Future<String> backupLibraryFile(String dbPath) async {
    final source = File(dbPath);
    var candidate = '$dbPath.bak';
    if (await File(candidate).exists()) {
      final stamp = DateTime.now()
          .toIso8601String()
          .replaceAll(RegExp(r'[:.]'), '-');
      candidate = '$dbPath.$stamp.bak';
    }
    await source.copy(candidate);
    return candidate;
  }

  /// 只读盘点一份库的全部链接域名（按路径开只读库、扫完
  /// 关库）。排序：who's 老域名在前，其余按条数多在前。
  Future<List<LinkDomainStat>> scanByPath(String dbPath) async {
    final db = await openDatabase(dbPath, readOnly: true, singleInstance: false);
    try {
      return await scan(db);
    } finally {
      await db.close();
    }
  }

  /// 在已打开的库上盘点：全表全列分批扫含 :// 的值，逐
  /// 格抽 host 计数。单列扫不动（WITHOUT ROWID 表等）跳
  /// 过该列，不挡整份盘点。
  Future<List<LinkDomainStat>> scan(Database db) async {
    final byHost = await _scanAll(db);
    final stats = [
      for (final entry in byHost.entries)
        LinkDomainStat(
          host: entry.key,
          rowsByColumn: {
            for (final column in entry.value.entries)
              column.key.label: column.value,
          },
        ),
    ];
    stats.sort((a, b) {
      final aLegacy = a.host == kWhosLegacyLinkHost ? 0 : 1;
      final bLegacy = b.host == kWhosLegacyLinkHost ? 0 : 1;
      if (aLegacy != bLegacy) return aLegacy - bLegacy;
      final byCount = b.totalRows.compareTo(a.totalRows);
      return byCount != 0 ? byCount : a.host.compareTo(b.host);
    });
    return stats;
  }

  /// 盘点内核：域名 → 列 → 行数（列用 [LinkColumnRef] 原
  /// 对象，不经字符串标签往返，免得表名带点时拆错）。
  Future<Map<String, Map<LinkColumnRef, int>>> _scanAll(Database db) async {
    final fingerprint = await ForeignDbFingerprint.read(db);
    final byHost = <String, Map<LinkColumnRef, int>>{};
    for (final table in fingerprint.tableNames) {
      for (final column in fingerprint.tables[table]!) {
        final ref = LinkColumnRef(table, column);
        try {
          await _scanColumn(db, table, column, (host) {
            final perColumn = byHost[host] ??= <LinkColumnRef, int>{};
            perColumn[ref] = (perColumn[ref] ?? 0) + 1;
          });
        } catch (_) {
          // 这一列扫不动就跳过：盘点是展示＋定列用，缺一列
          // 也比整份功能不可用强；执行阶段只动盘点命中的列。
        }
      }
    }
    return byHost;
  }

  Future<void> _scanColumn(
    DatabaseExecutor db,
    String table,
    String column,
    void Function(String host) onHost,
  ) async {
    final t = table.replaceAll('"', '""');
    final c = column.replaceAll('"', '""');
    var lastRowId = 0;
    while (true) {
      final rows = await db.rawQuery(
        'SELECT rowid AS __rid, "$c" AS __v FROM "$t" '
        'WHERE "$c" LIKE \'%://%\' AND rowid > ? '
        'ORDER BY rowid LIMIT ?',
        [lastRowId, _batchSize],
      );
      if (rows.isEmpty) return;
      for (final row in rows) {
        lastRowId = (row['__rid'] as num?)?.toInt() ?? lastRowId;
        final value = row['__v']?.toString() ?? '';
        for (final host in extractHttpHosts(value)) {
          onHost(host);
        }
      }
      if (rows.length < _batchSize) return;
    }
  }

  /// 本功能的定版入口：把库里的 who's 老域名
  /// [kWhosLegacyLinkHost] 换成用户填的新域名。
  Future<LinkHostSwapOutcome> swapWhosLegacyHost({
    required String dbPath,
    required String newHostInput,
  }) => swapHost(
    dbPath: dbPath,
    oldHost: kWhosLegacyLinkHost,
    newHostInput: newHostInput,
  );

  /// 执行：只换 [oldHost] 一个域名、其余域名一字不动。
  ///
  /// **替换源在数据层锁死**（与鸿蒙影视定版同口径，不只靠
  /// 界面挡）：不点名 [oldHost] 时默认只换 who's 老域名；
  /// 点名任何别家域名直接中文拒绝、一行不动库。
  ///
  /// 流程：锁校验 → 归一新域名（不对抛 FormatException
  /// 中文）→ 只读盘点定列（老域名不在场回 needed=false，
  /// 不备份不动笔）→ 整文件备份 → 改写在单个事务内逐列
  /// 完成，任一步失败全回滚、原库保持原样。
  Future<LinkHostSwapOutcome> swapHost({
    required String dbPath,
    String oldHost = kWhosLegacyLinkHost,
    required String newHostInput,
  }) async {
    final old = oldHost.toLowerCase();
    if (old != kWhosLegacyLinkHost) {
      throw FormatException(
        '只换 who\'s 老域名 $kWhosLegacyLinkHost，'
        '其他域名是别家来源、不能换',
      );
    }
    final newHost = parseNewHostInput(newHostInput);
    if (newHost == null) {
      throw const FormatException('新域名不对：填域名本身就行（如 v.hersav.me）');
    }
    if (newHost == old) {
      throw const FormatException('新域名和旧域名一样，不用换');
    }
    final probe = await openDatabase(dbPath, readOnly: true, singleInstance: false);
    Map<LinkColumnRef, int> legacyColumns;
    try {
      legacyColumns = (await _scanAll(probe))[old] ?? const {};
    } finally {
      await probe.close();
    }
    if (legacyColumns.isEmpty) {
      // 库里没有老域名：也记一笔戳记，免得下次打开挂载库又白扫一遍
      // 整个文件（大库上这一趟不便宜）。
      try {
        await LinkSwapMemory.instance.recordSwap(
          dbPath: dbPath,
          oldHost: old,
          newHost: newHost,
        );
      } catch (_) {
        // 记忆落不下不影响结果。
      }
      return LinkHostSwapOutcome(
        oldHost: old,
        newHost: newHost,
        changedByColumn: const {},
        backupPath: null,
        needed: false,
      );
    }
    final targets = legacyColumns.keys.toList();
    final backupPath = await backupLibraryFile(dbPath);
    final db = await openDatabase(dbPath, singleInstance: false);
    Map<String, int> changed = const {};
    try {
      await db.execute('PRAGMA busy_timeout = 5000');
      // 开写之前先把这个库从 WAL 切回 DELETE（2026-12-07）：
      // WAL 库写进去的数据先在 -wal 里，主库文件还是老内容；只要
      // 这份 -wal 没并回去（进程被杀、文件被拷走、重装后只剩 .db），
      // 用户看到的就是「换成功了但文件里还是老域名」。切回 DELETE
      // 后写入直接落在主库文件上，一个文件自包含，没有侧车可丢。
      // 切不动（被别的连接占着）也不打断，后面提交完再并一次。
      try {
        await db.rawQuery('PRAGMA journal_mode=DELETE');
      } catch (_) {
        // 占着就先按原模式写，收尾时再并。
      }
      changed = <String, int>{};
      final changedMap = changed;
      await db.transaction((txn) async {
        for (final target in targets) {
          changedMap[target.label] = await _rewriteColumn(
            txn,
            target,
            oldHost: old,
            newHost: newHost,
          );
        }
      });
      // 真落盘（2026-12-07 用户令「替换成功但 db 文件没保存新域名」）：
      // 光 checkpoint 不够——WAL 库的数据在 -wal 里、主库文件还是
      // 老内容；只要这份 -wal 跟着丢了（杀进程、拷文件、重装、把
      // 老库重新挂载覆盖回来），用户看到的就是「又变回老域名」。
      // 所以这里收尾两步：先把 WAL 并回主库，再把日志模式改成
      // DELETE（一个文件自包含、没有侧车文件可丢）。
      await _flushToMainFile(db);
    } finally {
      await db.close();
    }
    // 关库后再核一眼侧车文件：-wal 里还留着内容就是没并回主库，
    // 再开一次并掉（真机上别的连接占着库时 checkpoint 会失败，
    // 这正是「文件里还是老域名」的典型现场）。
    await _settleSidecarFiles(dbPath);
    // 复核：关库后只读再数一遍老域名，返回 0 才算真写进去。
    var residual = -1;
    try {
      residual = await countHostRows(dbPath, old);
    } catch (_) {
      residual = -1;
    }
    // 复核没过（还残留老域名）就再补一次刀：重开写库、重扫重写、
    // 再强制落盘，然后重新数。用户报的正是「界面说换好了、文件
    // 里还是老域名」，不能只报成功不较真。
    if (residual > 0) {
      try {
        final repaired = await _repairPass(
          dbPath: dbPath,
          oldHost: old,
          newHost: newHost,
        );
        for (final entry in repaired.entries) {
          changed[entry.key] = (changed[entry.key] ?? 0) + entry.value;
        }
        residual = await countHostRows(dbPath, old);
      } catch (_) {
        // 补刀失败就按原来的残留数如实报，不假装成功。
      }
    }
    if (residual == 0) {
      // 只有复核确认写进文件了才记戳记：下次挂载/覆盖安装/重装
      // 再挂同一份库，自动按记忆的域名补齐，不再让用户手换。
      try {
        await LinkSwapMemory.instance.recordSwap(
          dbPath: dbPath,
          oldHost: old,
          newHost: newHost,
        );
      } catch (_) {
        // 记忆落不下不挡换域名本身。
      }
    }
    return LinkHostSwapOutcome(
      oldHost: old,
      newHost: newHost,
      changedByColumn: changed,
      backupPath: backupPath,
      needed: true,
      residualRows: residual,
    );
  }

  /// 把已提交的数据真正并回主库文件，并让文件自包含。
  ///
  /// 顺序：先 `wal_checkpoint(TRUNCATE)`（把 -wal 内容并进主库、
  /// 清空 -wal），再在还是 WAL 时切 `journal_mode=DELETE`（改的是
  /// 库文件头，之后这个 .db 就是一个独立文件，没有 -wal/-shm 可丢）。
  /// 任何一步不支持/正忙都吞掉——事务已经提交，这里只是把「能不
  /// 能活过拷文件/重装」这件事做扎实，不让收尾报错盖掉换域名的结果。
  Future<void> _flushToMainFile(Database db) async {
    try {
      await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    } catch (_) {
      // 不是 WAL 库：没有 -wal 可并，直接下一步。
    }
    String mode = '';
    try {
      final rows = await db.rawQuery('PRAGMA journal_mode');
      if (rows.isNotEmpty) {
        final values = rows.first.values;
        mode = values.isEmpty
            ? ''
            : (values.first?.toString() ?? '').toLowerCase();
      }
    } catch (_) {
      mode = '';
    }
    if (mode == 'wal') {
      try {
        await db.rawQuery('PRAGMA journal_mode=DELETE');
      } catch (_) {
        // 切不动（只读/正忙）：至少已完成 checkpoint。
      }
    }
  }

  /// 把可能残留的 -wal 内容并回主库（最多试三次，每次 250ms）。
  /// 没有 -wal 或已经清空就立刻返回——正常路径上零开销。
  Future<void> _settleSidecarFiles(String dbPath) async {
    final wal = File('$dbPath-wal');
    for (var attempt = 0; attempt < 3; attempt++) {
      var pending = false;
      try {
        pending = await wal.exists() && await wal.length() > 0;
      } catch (_) {
        pending = false;
      }
      if (!pending) return;
      Database? db;
      try {
        db = await openDatabase(dbPath, singleInstance: false);
        await db.execute('PRAGMA busy_timeout = 5000');
        await _flushToMainFile(db);
      } catch (_) {
        // 库还被占着：等一会儿再来一次。
      } finally {
        try {
          await db?.close();
        } catch (_) {}
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
  }

  /// 复核没过时再补一次刀：重开写库，把还带老域名的列重写一遍，
  /// 再强制落盘。返回这次各列又改了多少行。
  Future<Map<String, int>> _repairPass({
    required String dbPath,
    required String oldHost,
    required String newHost,
  }) async {
    final result = <String, int>{};
    final db = await openDatabase(dbPath, singleInstance: false);
    try {
      await db.execute('PRAGMA busy_timeout = 5000');
      final remaining = (await _scanAll(db))[oldHost.toLowerCase()] ?? const {};
      if (remaining.isEmpty) return result;
      await db.transaction((txn) async {
        for (final target in remaining.keys) {
          result[target.label] = await _rewriteColumn(
            txn,
            target,
            oldHost: oldHost,
            newHost: newHost,
          );
        }
      });
      await _flushToMainFile(db);
    } finally {
      await db.close();
    }
    return result;
  }

  /// 文件里还有没有老域名的字节（不动 SQL、不建连接，几百 MB 的
  /// 库也是顺序读一遍）。用来在「挂载/打开」时先做一次极便宜的判
  /// 定：没命中就绝不去开写连接。
  Future<bool> fileHasLegacyHost(String dbPath) async {
    final needle = ascii.encode(kWhosLegacyLinkHost.toLowerCase());
    final file = File(dbPath);
    RandomAccessFile? raf;
    try {
      if (!await file.exists()) return false;
      raf = await file.open();
      const chunk = 1 << 20;
      var carry = Uint8List(0);
      while (true) {
        final buffer = await raf.read(chunk);
        if (buffer.isEmpty) return false;
        final data = Uint8List(carry.length + buffer.length)
          ..setAll(0, carry)
          ..setAll(carry.length, buffer);
        final lower = Uint8List(data.length);
        for (var i = 0; i < data.length; i++) {
          final b = data[i];
          lower[i] = (b >= 0x41 && b <= 0x5A) ? b + 0x20 : b;
        }
        if (_indexOfBytes(lower, needle) >= 0) return true;
        final keep = needle.length - 1;
        carry = keep <= 0 || data.length < keep
            ? Uint8List(0)
            : Uint8List.fromList(
                data.sublist(data.length - keep, data.length),
              );
      }
    } catch (_) {
      // 读不动（被占用/权限）：按「可能有」处理，交给后面真正的换域名去判。
      return true;
    } finally {
      try {
        await raf?.close();
      } catch (_) {}
    }
  }

  static int _indexOfBytes(Uint8List haystack, Uint8List needle) {
    if (needle.isEmpty) return 0;
    final limit = haystack.length - needle.length;
    outer:
    for (var i = 0; i <= limit; i++) {
      if (haystack[i] != needle[0]) continue;
      for (var j = 1; j < needle.length; j++) {
        if (haystack[i + j] != needle[j]) continue outer;
      }
      return i;
    }
    return -1;
  }

  /// 自动补换（2026-12-07 用户令）：挂载库/打开挂载库时调一次。
  ///
  /// 干三件事：
  /// 1. 文件戳记跟上次换完的记号一致 → 已经换过，什么都不做（不再全表扫）；
  /// 2. 戳记不符、但文件里连老域名的字节都没有 → 记个戳记后走人；
  /// 3. 文件里还有老域名 → 用记忆里的新域名（或传入的）自动换一次。
  ///
  /// 返回 null 表示「不用动」；返回结果表示真跑了一次换域名。
  /// 记忆里没有新域名时同样回 null（用户还没手动换过，不去猜域名）。
  Future<LinkHostSwapOutcome?> autoReapplyIfNeeded({
    required String dbPath,
    String? newHostInput,
  }) async {
    final file = File(dbPath);
    if (!await file.exists()) return null;
    String? host = parseNewHostInput(newHostInput ?? '');
    if (host == null) {
      try {
        host = await LinkSwapMemory.instance.defaultNewHost();
      } catch (_) {
        host = null;
      }
    }
    host = host == null ? null : parseNewHostInput(host);
    if (host == null || host == kWhosLegacyLinkHost) return null;
    // ① 换过的记号对得上文件当前状态：已经换过了，省掉一次全库判断。
    try {
      final mark = await LinkSwapMemory.instance.markFor(dbPath);
      if (mark != null && mark.newHost == host) {
        final stat = await file.stat();
        if (mark.matchesFile(
          stat.size,
          stat.modified.millisecondsSinceEpoch,
        )) {
          return null;
        }
      }
    } catch (_) {
      // 记忆读不到不影响继续判。
    }
    // ② 文件里根本没有老域名：记一笔就返回。
    if (!await fileHasLegacyHost(dbPath)) {
      try {
        await LinkSwapMemory.instance.recordSwap(
          dbPath: dbPath,
          oldHost: kWhosLegacyLinkHost,
          newHost: host,
        );
      } catch (_) {}
      return null;
    }
    final outcome = await swapWhosLegacyHost(
      dbPath: dbPath,
      newHostInput: host,
    );
    return outcome.needed ? outcome : null;
  }

  /// 一列的替换：**先一条 SQL 批量换，再逐行收尾**。
  ///
  /// 2027-02 用户令：231 万条的库原来是一条一条 SELECT＋
  /// UPDATE，跨平台通道要走几百万趟，跑几十分钟；用户等不
  /// 及离开界面、进程被系统收掉，事务回滚＝白干，这就是他
  /// 说的「没实时保存、下次打开又要重新换」。改成 set-based：
  ///
  /// 1. 快路径：一条 `UPDATE … REPLACE()` 把整列里原样的老
  ///    域名换掉（SQLite 的 LIKE 对 ASCII 大小写不敏感，正好
  ///    用来圈行）。231 万行从几百万次往返降到一条语句。
  /// 2. 慢路径：大小写变体、带端口、userinfo、一格多链接这
  ///    类快路径覆盖不到的形态，仍走逐格正则（此时残行已极
  ///    少，不再拖垮整体），保证「残留 0 条」的老定版口径。
  ///
  /// 快路径是整串替换，理论上会把 `v-proxy.imgcaches.cc` 当
  /// 前缀拼在别家域名前的怪值一起换掉——这种值实际不存在
  /// （它是 CDN 的子域，不会被别人当父域用），换来的是几十
  /// 倍的提速，值得。
  Future<int> _rewriteColumn(
    DatabaseExecutor db,
    LinkColumnRef target, {
    required String oldHost,
    required String newHost,
  }) async {
    final t = target.table.replaceAll('"', '""');
    final c = target.column.replaceAll('"', '""');
    final old = oldHost.toLowerCase();
    var count = 0;
    try {
      // 带老端口的行（`old:8443`）不走快路径：整串 REPLACE 只会
      // 换掉域名、把老端口留在原地（定版口径是「老端口不保留」），
      // 而换完老域名已不在、慢路径也再捞不到它。这类行一律留给
      // 慢路径的整段 authority 替换。
      count += await db.rawUpdate(
        'UPDATE "$t" SET "$c" = REPLACE("$c", ?, ?) '
        'WHERE "$c" LIKE ? AND "$c" NOT LIKE ?',
        [old, newHost, '%$old%', '%$old:%'],
      );
    } catch (_) {
      // 这一列不能整列写（视图/无 rowid 等）就全靠下面的逐
      // 行收尾，别把整份任务带崩。
    }
    var lastRowId = 0;
    while (true) {
      final rows = await db.rawQuery(
        'SELECT rowid AS __rid, "$c" AS __v FROM "$t" '
        'WHERE "$c" LIKE ? AND rowid > ? '
        'ORDER BY rowid LIMIT ?',
        ['%$old%', lastRowId, _batchSize],
      );
      if (rows.isEmpty) return count;
      for (final row in rows) {
        final rid = (row['__rid'] as num?)?.toInt();
        if (rid == null) continue;
        lastRowId = rid;
        final value = row['__v']?.toString() ?? '';
        final rewritten = rewriteCellLinkHost(
          value,
          oldHost: oldHost,
          newHost: newHost,
        );
        if (rewritten == null) continue;
        count += await db.rawUpdate(
          'UPDATE "$t" SET "$c" = ? WHERE rowid = ?',
          [rewritten, rid],
        );
      }
      if (rows.length < _batchSize) return count;
    }
  }

  /// 复核用：数一份库里还残留多少行含 [host] 的链接（只读，
  /// SQL 计数，231 万行也是秒级）。换完必跑一次，返回 0 才
  /// 算「真写进库了」。
  Future<int> countHostRows(String dbPath, String host) async {
    final db = await openDatabase(dbPath, readOnly: true, singleInstance: false);
    try {
      final fingerprint = await ForeignDbFingerprint.read(db);
      final old = host.toLowerCase();
      var total = 0;
      for (final table in fingerprint.tableNames) {
        for (final column in fingerprint.tables[table]!) {
          final t = table.replaceAll('"', '""');
          final c = column.replaceAll('"', '""');
          try {
            final rows = await db.rawQuery(
              'SELECT COUNT(*) AS __n FROM "$t" WHERE "$c" LIKE ?',
              ['%$old%'],
            );
            total += (rows.isEmpty ? 0 : (rows.first['__n'] as num?)?.toInt() ?? 0);
          } catch (_) {
            // 这一列数不动不算残留。
          }
        }
      }
      return total;
    } finally {
      await db.close();
    }
  }

  /// 批量：一次把多份库里的 who's 老域名全换掉（2027-02
  /// 用户令「挂载的 db 一键修复、批量快速更换」）。逐份串行
  /// 跑（写库本来就是单事务的活，并发会互相踩备份），一份
  /// 出错不影响后面，每份的结果都带回来汇总。
  Future<List<LinkHostSwapOutcome>> swapAllWhosLegacy({
    required List<String> dbPaths,
    required String newHostInput,
    void Function(int done, int total, String dbPath)? onProgress,
  }) async {
    final out = <LinkHostSwapOutcome>[];
    for (var i = 0; i < dbPaths.length; i++) {
      final path = dbPaths[i];
      onProgress?.call(i, dbPaths.length, path);
      try {
        out.add(
          await swapWhosLegacyHost(
            dbPath: path,
            newHostInput: newHostInput,
          ),
        );
      } catch (e) {
        out.add(
          LinkHostSwapOutcome(
            oldHost: kWhosLegacyLinkHost,
            newHost: newHostInput.trim().toLowerCase(),
            changedByColumn: const {},
            backupPath: null,
            needed: false,
            errorZh: importFailureZh(e),
          ),
        );
      }
    }
    onProgress?.call(dbPaths.length, dbPaths.length, '');
    return out;
  }

}

  /// 只读探一份库的格式中文名（弹窗标题行展示用）。
Future<String> probeLinkDbFormatName(String dbPath) async {
  final db = await openDatabase(dbPath, readOnly: true, singleInstance: false);
  try {
    return linkDbFormatName(await ForeignDbFingerprint.read(db));
  } finally {
    await db.close();
  }
}
