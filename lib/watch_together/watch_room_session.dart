import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'mqtt_ws_client.dart';

/// 「一起看」房间会话：MQTT 主题即房间。
///
/// 协议照 `星辰 1.4.1` 提取出来的那套原样复刻（不是另造一套）：
///   xc/room/{房号}/msg          房间广播（聊天 / 播放控制 / K歌）
///   xc/room/{房号}/p/{client}   在线状态（retain，断线由遗嘱置 off）
///   xc/room/{房号}/state        房主完整状态（retain）
/// 房主每 3 秒广播 sync；客人位置差 > 1500ms 才校正。
class WatchRoomSession {
  WatchRoomSession({
    required this.roomId,
    required this.nickname,
    required this.isHost,
    this.password = '',
  }) : clientId = _newClientId();

  /// 公共 broker，连不上按顺序换下一个（最多换 3 次，同 dg6.a()）。
  static const List<String> brokers = <String>[
    'wss://broker.hivemq.com:8884/mqtt',
    'wss://test.mosquitto.org:8081/mqtt',
    'wss://xc-watch-relay.1372659842.workers.dev/mqtt',
  ];

  final String roomId;
  final String nickname;
  final bool isHost;
  final String password;
  final String clientId;

  MqttWsClient? _client;
  StreamSubscription<MqttMessage>? _sub;
  Timer? _reconnectTimer;
  bool _closing = false;
  int _brokerIndex = 0;

  /// 在线成员：clientId → (昵称, 是否房主)。
  final Map<String, WatchRoomMember> members = <String, WatchRoomMember>{};

  String get msgTopic => 'xc/room/$roomId/msg';
  String get presenceTopic => 'xc/room/$roomId/p/$clientId';
  String get stateTopic => 'xc/room/$roomId/state';

  /// 房主当前状态缓存：客人重连或新人进房时用它补一帧。
  RoomPlayState? hostState;

  bool get connected => _client?.isConnected ?? false;

  void Function(bool connected)? onConnectionChanged;
  void Function(List<WatchRoomMember> members)? onMembersChanged;
  void Function(RoomChat chat)? onChat;
  void Function(RoomPlayCommand command)? onPlay;
  void Function(int positionMs)? onSeek;
  void Function(int positionMs)? onPause;
  void Function(int positionMs)? onResume;
  void Function(RoomSync sync)? onSync;
  void Function(RoomPlayState state)? onState;

  /// 有人进房 / 重连，想要一帧当前状态（房主侧顺手补一帧）。
  void Function()? onNeedState;

  /// 客人说「这一帧放不出来，给我个新地址」。
  void Function()? onUrlFail;

  /// 房主下线（关页/断网/退房）：客人侧收到后不再跟播，自己接着播。
  void Function(WatchRoomMember member)? onHostLeft;

  static String _newClientId() {
    final random = Random.secure();
    final value = random.nextInt(0xFFFFFF) * 0xFFFFFF +
        random.nextInt(0xFFFFFF);
    final hex = (value & 0xFFFFFFFFFFFF).toRadixString(16);
    return 'xc$hex';
  }

  static String newRoomId() {
    final random = Random.secure();
    return '${100000 + random.nextInt(900000)}';
  }

  /// 依次尝试 broker，任意一个 CONNACK 成功就算连上。
  Future<bool> connect() async {
    _closing = false;
    for (var attempt = 0; attempt < brokers.length; attempt++) {
      final uri = brokers[(_brokerIndex + attempt) % brokers.length];
      final client = MqttWsClient(
        brokerUri: uri,
        clientId: clientId,
        willTopic: presenceTopic,
        willPayload: jsonEncode(<String, dynamic>{
          'name': nickname,
          'host': isHost,
          'on': false,
        }),
      );
      final ok = await client.connect();
      if (!ok) {
        await client.close();
        continue;
      }
      _brokerIndex = (_brokerIndex + attempt) % brokers.length;
      _client = client;
      client.onDisconnected = notifyDisconnected;
      _sub = client.messages.listen(_onMessage);
      client.subscribe(<String>[msgTopic, 'xc/room/$roomId/p/+', stateTopic]);
      _publishPresence(true);
      onConnectionChanged?.call(true);
      return true;
    }
    onConnectionChanged?.call(false);
    // 一次都没连上（弱网/地区限制）也排重连，别让房间死在首屏。
    _scheduleReconnect();
    return false;
  }

  void _scheduleReconnect() {
    if (_closing) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 4), () async {
      if (_closing) return;
      final ok = await connect();
      if (ok && isHost && hostState != null) {
        sendState(hostState!);
      }
    });
  }

  Future<void> leave() async {
    _closing = true;
    _reconnectTimer?.cancel();
    if (connected) {
      _publishMessage(<String, dynamic>{
        't': 'bye',
        'from': clientId,
        'name': nickname,
      });
      _publishPresence(false);
    }
    await _sub?.cancel();
    _sub = null;
    await _client?.close();
    _client = null;
    onConnectionChanged?.call(false);
  }

  void _publishPresence(bool online) {
    _client?.publish(
      presenceTopic,
      jsonEncode(<String, dynamic>{
        'name': nickname,
        'host': isHost,
        'on': online,
      }),
      retain: true,
    );
  }

  void _publishMessage(Map<String, dynamic> message) {
    final payload = <String, dynamic>{
      'from': clientId,
      'name': nickname,
      ...message,
    };
    _client?.publish(msgTopic, jsonEncode(payload));
  }

  // ---------------- 对外的发送口 ----------------

  void sendChat(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    _publishMessage(<String, dynamic>{'t': 'chat', 'text': trimmed});
  }

  void sendPlay({
    required String url,
    required String title,
    required int positionMs,
    required Map<String, String> headers,
    int? episodeIndex,
  }) {
    hostState = RoomPlayState(
      url: url,
      title: title,
      positionMs: positionMs,
      playing: true,
      headers: headers,
      episodeIndex: episodeIndex,
      password: password,
    );
    _publishMessage(<String, dynamic>{
      't': 'play',
      'url': url,
      'title': title,
      'pos': positionMs,
      'headers': headers,
      'index': ?episodeIndex,
    });
    sendState(hostState!);
  }

  void sendState(RoomPlayState state) {
    hostState = state;
    _client?.publish(
      stateTopic,
      jsonEncode(<String, dynamic>{
        'url': state.url,
        'title': state.title,
        'pos': state.positionMs,
        'playing': state.playing,
        'pwd': state.password,
        'headers': state.headers,
        if (state.episodeIndex != null) 'index': state.episodeIndex,
      }),
      retain: true,
    );
  }

  void sendSeek(int positionMs) {
    _publishMessage(<String, dynamic>{'t': 'seek', 'pos': positionMs});
    _touchState(positionMs, hostState?.playing ?? true);
  }

  void sendPause(int positionMs) {
    _publishMessage(<String, dynamic>{'t': 'pause', 'pos': positionMs});
    _touchState(positionMs, false);
  }

  void sendResume(int positionMs) {
    _publishMessage(<String, dynamic>{'t': 'resume', 'pos': positionMs});
    _touchState(positionMs, true);
  }

  /// 房主每 3 秒一次的心跳：位置 + 状态 + 当前集。
  void sendSync({
    required int positionMs,
    required bool playing,
  }) {
    final state = hostState;
    if (state == null) return;
    _publishMessage(<String, dynamic>{
      't': 'sync',
      'url': state.url,
      'pos': positionMs,
      'playing': playing,
      'ts': DateTime.now().millisecondsSinceEpoch,
      if (state.episodeIndex != null) 'index': state.episodeIndex,
    });
    _touchState(positionMs, playing, publish: false);
  }

  void requestState() {
    _publishMessage(<String, dynamic>{'t': 'needstate'});
  }

  /// 客人：这一帧放不出来，向房主要新地址（房主会重新取流）。
  void sendUrlFail() {
    _publishMessage(<String, dynamic>{'t': 'urlfail'});
  }

  /// 房主：把当前状态原样再推一遍（客人重连 / 要地址时用）。
  void resendState() {
    final state = hostState;
    if (state != null) sendState(state);
  }

  void _touchState(int positionMs, bool playing, {bool publish = true}) {
    final state = hostState;
    if (state == null) return;
    hostState = state.copyWith(positionMs: positionMs, playing: playing);
    if (publish) sendState(hostState!);
  }

  // ---------------- 收包分发 ----------------

  void _onMessage(MqttMessage message) {
    final topic = message.topic;
    if (topic.startsWith('xc/room/$roomId/p/')) {
      _onPresence(topic.substring('xc/room/$roomId/p/'.length), message.payload);
      return;
    }
    if (topic == stateTopic) {
      final decoded = _decodeObject(message.payload);
      if (decoded == null) return;
      final state = RoomPlayState(
        url: (decoded['url'] ?? '').toString(),
        title: (decoded['title'] ?? '').toString(),
        positionMs: _asInt(decoded['pos']),
        playing: decoded['playing'] == true,
        headers: _asHeaders(decoded['headers']),
        episodeIndex: decoded['index'] is num
            ? (decoded['index'] as num).toInt()
            : null,
        password: (decoded['pwd'] ?? '').toString(),
      );
      if (state.url.isNotEmpty) onState?.call(state);
      return;
    }
    if (topic != msgTopic) return;
    final decoded = _decodeObject(message.payload);
    if (decoded == null) return;
    final from = (decoded['from'] ?? '').toString();
    if (from == clientId) return; // 自己的回声直接丢（协议口径）
    final name = (decoded['name'] ?? '').toString();
    final type = (decoded['t'] ?? '').toString();
    switch (type) {
      case 'join':
        onChat?.call(RoomChat(name: '系统', text: '$name 进房了', system: true));
        if (isHost) sendSync(positionMs: 0, playing: true);
        break;
      case 'bye':
        onChat?.call(RoomChat(name: '系统', text: '$name 离开房间', system: true));
        break;
      case 'chat':
        onChat?.call(
          RoomChat(name: name, text: (decoded['text'] ?? '').toString()),
        );
        break;
      case 'play':
        onPlay?.call(
          RoomPlayCommand(
            url: (decoded['url'] ?? '').toString(),
            title: (decoded['title'] ?? '').toString(),
            positionMs: _asInt(decoded['pos']),
            headers: _asHeaders(decoded['headers']),
            episodeIndex: decoded['index'] is num
                ? (decoded['index'] as num).toInt()
                : null,
          ),
        );
        break;
      case 'seek':
        onSeek?.call(_asInt(decoded['pos']));
        break;
      case 'pause':
        onPause?.call(_asInt(decoded['pos']));
        break;
      case 'resume':
        onResume?.call(_asInt(decoded['pos']));
        break;
      case 'sync':
        onSync?.call(
          RoomSync(
            url: (decoded['url'] ?? '').toString(),
            positionMs: _asInt(decoded['pos']),
            playing: decoded['playing'] == true,
            episodeIndex: decoded['index'] is num
                ? (decoded['index'] as num).toInt()
                : null,
          ),
        );
        break;
      case 'needstate':
        // 新人进房 / 重连：把 retain 的那一帧再推一遍就够，不必重新取流。
        if (isHost && hostState != null) sendState(hostState!);
        onNeedState?.call();
        break;
      // 客人播不动要新地址：不同客户端叫法不一样（needurl / urlfail /
      // reload / refresh），统一进同一个口，房主那边重新取流再推。
      case 'needurl':
      case 'urlfail':
      case 'reload':
      case 'refresh':
        if (isHost) onUrlFail?.call();
        break;
      default:
        break;
    }
  }

  void _onPresence(String rawClientId, String payload) {
    final decoded = _decodeObject(payload);
    if (decoded == null) return;
    final online = decoded['on'] == true;
    final previous = members[rawClientId];
    if (!online) {
      members.remove(rawClientId);
      // 房主自己退出（不是本机）：通知页面切成「自己播」。
      // 房主关 App / 断网时 broker 的遗嘱（will）也会把这条置 off。
      if (previous != null && previous.isHost && rawClientId != clientId) {
        onHostLeft?.call(previous);
      }
    } else {
      members[rawClientId] = WatchRoomMember(
        clientId: rawClientId,
        name: (decoded['name'] ?? '').toString(),
        isHost: decoded['host'] == true,
      );
    }
    final list = members.values.toList()
      ..sort((a, b) {
        if (a.isHost != b.isHost) return a.isHost ? -1 : 1;
        return a.name.compareTo(b.name);
      });
    onMembersChanged?.call(list);
  }

  static Map<String, dynamic>? _decodeObject(String payload) {
    try {
      final decoded = jsonDecode(payload);
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry('$k', v));
      }
    } catch (_) {
      // 非 JSON 的消息（别的客户端串台）直接忽略。
    }
    return null;
  }

  static int _asInt(Object? value) {
    if (value is num) return value.toInt();
    return int.tryParse('$value') ?? 0;
  }

  static Map<String, String> _asHeaders(Object? value) {
    if (value is Map) {
      return <String, String>{
        for (final entry in value.entries) '${entry.key}': '${entry.value}',
      };
    }
    return const <String, String>{};
  }

  /// 由页面在链路异常时调用，排队重连。
  void notifyDisconnected() {
    onConnectionChanged?.call(false);
    _scheduleReconnect();
  }

  @override
  String toString() => 'WatchRoom($roomId, $nickname)';
}

class WatchRoomMember {
  const WatchRoomMember({
    required this.clientId,
    required this.name,
    required this.isHost,
  });

  final String clientId;
  final String name;
  final bool isHost;
}

class RoomChat {
  const RoomChat({required this.name, required this.text, this.system = false});

  final String name;
  final String text;
  final bool system;
}

class RoomPlayCommand {
  const RoomPlayCommand({
    required this.url,
    required this.title,
    required this.positionMs,
    required this.headers,
    this.episodeIndex,
  });

  final String url;
  final String title;
  final int positionMs;
  final Map<String, String> headers;
  final int? episodeIndex;
}

class RoomSync {
  const RoomSync({
    required this.url,
    required this.positionMs,
    required this.playing,
    this.episodeIndex,
  });

  final String url;
  final int positionMs;
  final bool playing;
  final int? episodeIndex;
}

class RoomPlayState {
  const RoomPlayState({
    required this.url,
    required this.title,
    required this.positionMs,
    required this.playing,
    required this.headers,
    this.episodeIndex,
    this.password = '',
  });

  final String url;
  final String title;
  final int positionMs;
  final bool playing;
  final Map<String, String> headers;
  final int? episodeIndex;
  final String password;

  RoomPlayState copyWith({int? positionMs, bool? playing}) => RoomPlayState(
    url: url,
    title: title,
    positionMs: positionMs ?? this.positionMs,
    playing: playing ?? this.playing,
    headers: headers,
    episodeIndex: episodeIndex,
    password: password,
  );
}
