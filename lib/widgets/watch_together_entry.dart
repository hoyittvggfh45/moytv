import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/media_item.dart';
import '../pages/watch_room_page.dart';
import '../services/episode_source_cache.dart';
import '../watch_together/watch_room_session.dart';

/// 「一起看」入口：昵称 → 建房（可设密码）/ 填 6 位房号进房。
///
/// 与 `星辰 1.4.1` 的入口弹窗同一套交互：没有账号、没有服务器，
/// 房间就是一个 MQTT 主题，6 位房号即地址。
Future<void> openWatchTogether(
  BuildContext context, {
  required String title,
  required List<Chapter> eps,
  required int startIndex,
  Future<EpisodeSource> Function(Chapter episode)? resolver,
}) async {
  if (eps.isEmpty) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('目录还没加载好，先等目录出来再开房间')));
    return;
  }
  final resolve = resolver ?? _defaultResolver;
  final result = await showDialog<_RoomIntent>(
    context: context,
    builder: (context) => const _WatchTogetherDialog(),
  );
  if (result == null || !context.mounted) return;
  await Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => WatchRoomPage(
        roomId: result.roomId,
        nickname: result.nickname,
        isHost: result.isHost,
        password: result.password,
        title: title,
        eps: eps,
        startIndex: startIndex,
        resolver: resolve,
      ),
    ),
  );
}

Future<EpisodeSource> _defaultResolver(Chapter episode) async {
  // 魔蚁侧没有鸿蒙的 ApiClient 内容链；演员库入口恒传 resolver
  // （线路池取流），无 resolver 时如实报错不伪造地址。
  throw StateError('一起看需要调用方提供取流 resolver');
}

class _RoomIntent {
  const _RoomIntent({
    required this.roomId,
    required this.nickname,
    required this.isHost,
    this.password = '',
  });

  final String roomId;
  final String nickname;
  final bool isHost;
  final String password;
}

class _WatchTogetherDialog extends StatefulWidget {
  const _WatchTogetherDialog();

  @override
  State<_WatchTogetherDialog> createState() => _WatchTogetherDialogState();
}

class _WatchTogetherDialogState extends State<_WatchTogetherDialog> {
  /// 房主自己的房间号：第一次建出来后固定在本地，以后每次进来还是
  /// 这个号——朋友记住一次就能随时回来，不用每次重新报号。
  static const String _roomKey = 'watch_together_room_id';
  static const String _nicknameKey = 'watch_together_nickname';

  final TextEditingController _nickname = TextEditingController();
  final TextEditingController _roomCode = TextEditingController();
  final TextEditingController _password = TextEditingController();
  String? _hint;
  bool _joinMode = false;
  String _savedRoom = '';
  bool _restored = false;

  @override
  void initState() {
    super.initState();
    unawaited(_restore());
  }

  @override
  void dispose() {
    _nickname.dispose();
    _roomCode.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    String room = '';
    String name = '';
    try {
      final preferences = await SharedPreferences.getInstance();
      room = preferences.getString(_roomKey) ?? '';
      name = preferences.getString(_nicknameKey) ?? '';
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _savedRoom = room.length == 6 ? room : '';
      if (_nickname.text.isEmpty) _nickname.text = name;
      _restored = true;
    });
  }

  Future<void> _remember(String room) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(_roomKey, room);
      final name = _nickname.text.trim();
      if (name.isNotEmpty) {
        await preferences.setString(_nicknameKey, name);
      }
    } catch (_) {}
  }

  String get _name {
    final value = _nickname.text.trim();
    return value.isEmpty ? '房客' : value;
  }

  /// 建房：有存过的号就用存的，第一次才现生成，生成后立刻落盘。
  Future<void> _create() async {
    final room = _savedRoom.isNotEmpty ? _savedRoom : WatchRoomSession.newRoomId();
    await _remember(room);
    if (!mounted) return;
    Navigator.pop(
      context,
      _RoomIntent(
        roomId: room,
        nickname: _name,
        isHost: true,
        password: _password.text.trim(),
      ),
    );
  }

  /// 换一个房间号：只在用户明确要换时才换，换完照样记下来。
  Future<void> _rotateRoom() async {
    final room = WatchRoomSession.newRoomId();
    setState(() => _savedRoom = room);
    await _remember(room);
  }

  void _join() {
    final code = _roomCode.text.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      setState(() => _hint = '房号是 6 位数字，问一嘴房主');
      return;
    }
    final name = _nickname.text.trim();
    if (name.isNotEmpty) {
      unawaited(() async {
        try {
          final preferences = await SharedPreferences.getInstance();
          await preferences.setString(_nicknameKey, name);
        } catch (_) {}
      }());
    }
    Navigator.pop(
      context,
      _RoomIntent(
        roomId: code,
        nickname: _name,
        isHost: false,
        password: _password.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: const Color(0xFF120B20),
      title: const Text('一起看', style: TextStyle(fontSize: 16)),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (!_joinMode) ...<Widget>[
              TextField(
                controller: _nickname,
                decoration: const InputDecoration(
                  labelText: '昵称',
                  hintText: '房间里别人看到的名字',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _password,
                decoration: const InputDecoration(
                  labelText: '房间密码（可不填）',
                  hintText: '留空就是谁都能进',
                ),
              ),
              const SizedBox(height: 14),
              if (_restored && _savedRoom.isNotEmpty) ...<Widget>[
                // 固定房号：老用户进来直接看到自己的号，一键回房。
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E1233),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFF3A2A55)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      const Text(
                        '我的房间号（固定不变）',
                        style: TextStyle(fontSize: 11, color: Color(0xFF9C8FB5)),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _savedRoom,
                        key: const ValueKey('watch-together-saved-room'),
                        style: const TextStyle(
                          fontSize: 22,
                          letterSpacing: 5,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFFFF7AC0),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    key: const ValueKey('watch-together-enter-room'),
                    onPressed: _create,
                    child: Text('进我的房间 ${_savedRoom}'),
                  ),
                ),
                TextButton(
                  key: const ValueKey('watch-together-rotate-room'),
                  onPressed: _rotateRoom,
                  child: const Text('换一个房间号', style: TextStyle(fontSize: 12)),
                ),
              ] else
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: _restored ? _create : null,
                    child: const Text('新建房间'),
                  ),
                ),
              const SizedBox(height: 6),
              TextButton(
                onPressed: () => setState(() => _joinMode = true),
                child: const Text('我有房号，进别人的房间'),
              ),
            ] else ...<Widget>[
              TextField(
                controller: _nickname,
                decoration: const InputDecoration(labelText: '昵称'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _roomCode,
                keyboardType: TextInputType.number,
                maxLength: 6,
                decoration: const InputDecoration(
                  labelText: '6 位房号',
                  counterText: '',
                ),
              ),
              const SizedBox(height: 4),
              TextField(
                controller: _password,
                decoration: const InputDecoration(
                  labelText: '房间密码（房主设了才填）',
                ),
              ),
              if (_hint != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _hint!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFFFFB4D5),
                    ),
                  ),
                ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _join,
                  child: const Text('进房'),
                ),
              ),
              const SizedBox(height: 6),
              TextButton(
                onPressed: () => setState(() {
                  _joinMode = false;
                  _hint = null;
                }),
                child: const Text('改成自己建房'),
              ),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
      ],
    );
  }
}
