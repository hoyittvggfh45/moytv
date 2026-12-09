// 演员库移植垫片：追剧书架。鸿蒙视界 ShelfStore 是 hive
// 书架箱；魔蚁侧用 SharedPreferences 存同一键形
// （kind:id → MediaItem JSON），演员库详情页的追剧按钮
// 读写口径一致。书架页消费不在本次移植范围，条目已落盘。

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/media_item.dart';

class ShelfStore {
  ShelfStore._() {
    _load();
  }
  static final ShelfStore instance = ShelfStore._();

  static const _prefsKey = 'actress_shelf_items';
  final _revision = ValueNotifier<int>(0);
  final Map<String, Map<String, dynamic>> _items = {};
  var _ready = false;

  ValueListenable<int> get listenable => _revision;
  bool get isReady => _ready;

  static String keyOf(MediaItem item) => '${item.kind}:${item.id}';

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((key, value) {
            if (value is Map) {
              _items[key.toString()] = Map<String, dynamic>.from(value);
            }
          });
        }
      }
    } catch (_) {}
    _ready = true;
    _revision.value++;
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, jsonEncode(_items));
  }

  bool contains(String kind, String id) => _items.containsKey('$kind:$id');
  bool containsItem(MediaItem item) => _items.containsKey(keyOf(item));

  List<Map<String, dynamic>> get items =>
      List.unmodifiable(_items.values);

  Future<bool> toggle(MediaItem item) async {
    final key = keyOf(item);
    final bool added;
    if (_items.containsKey(key)) {
      _items.remove(key);
      added = false;
    } else {
      _items[key] = {
        'id': item.id,
        'seriesId': item.seriesId,
        'title': item.title,
        'cover': item.cover,
        'author': item.author,
        'badge': item.badge,
        'ep': item.ep,
        'kind': item.kind,
        'source': item.source,
      };
      added = true;
    }
    await _persist();
    _revision.value++;
    return added;
  }
}
