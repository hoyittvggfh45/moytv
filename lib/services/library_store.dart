// 演员库移植垫片：鸿蒙视界 LibraryStore（hive 书架/历史箱）
// 在演员库里只作 PlayerHistory 的历史条目存储。魔蚁侧用
// SharedPreferences 落同一形状条目（键 actress_player_history
// 前缀），读写口径与鸿蒙一致，不引入 hive 依赖。

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

abstract class ReaderStore {
  Future<Map<String, dynamic>?> historyEntry(String bookId);
  Future<void> addHistory(Map<String, dynamic> entry);
  Future<void> accumulateReadTime(String id, String kind, double seconds);
}

class LibraryStore implements ReaderStore {
  LibraryStore._();
  static final LibraryStore instance = LibraryStore._();

  static const _prefix = 'actress_player_history:';

  @override
  Future<Map<String, dynamic>?> historyEntry(String bookId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('$_prefix$bookId');
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> addHistory(Map<String, dynamic> entry) async {
    final id = entry['bookId']?.toString() ?? entry['id']?.toString() ?? '';
    if (id.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('$_prefix$id', jsonEncode(entry));
  }

  @override
  Future<void> accumulateReadTime(
    String id,
    String kind,
    double seconds,
  ) async {}
}

/// 鸿蒙版写守卫（身份/数据代次）；魔蚁无此概念，恒允许。
class ReadingDataWriteGuard {
  ReadingDataWriteGuard(this.store);
  final ReaderStore store;
  bool get canWriteHistory => true;
  bool get canWriteReadTime => true;
}
