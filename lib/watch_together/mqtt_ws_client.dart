import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 最小 MQTT 3.1.1 over WebSocket 客户端。
///
/// 来源：`星辰 1.4.1` 的「一起看」是手写 MQTT 报文（pu3/ff6/ou3），
/// 不用 Paho。这里按同一套报文口径重写：CONNECT（带遗嘱 + clean
/// session）、SUBSCRIBE(QoS1)、PUBLISH(QoS1，可 retain)、PUBACK、
/// PINGREQ/PINGRESP、DISCONNECT。够跑房间，不追求做通用客户端。
class MqttWsClient {
  MqttWsClient({
    required this.brokerUri,
    required this.clientId,
    this.keepAliveSeconds = 30,
    this.willTopic,
    this.willPayload,
  });

  final String brokerUri;
  final String clientId;
  final int keepAliveSeconds;
  final String? willTopic;
  final String? willPayload;

  WebSocket? _socket;
  Timer? _pingTimer;
  Timer? _connectTimeout;
  Completer<bool>? _connAck;
  final List<int> _incoming = <int>[];
  int _packetId = 1;
  bool _closed = false;

  final StreamController<MqttMessage> _messages =
      StreamController<MqttMessage>.broadcast();

  /// 链路自己断了（不是我们 close 的）：由房间会话排重连。
  void Function()? onDisconnected;

  /// 收到的 PUBLISH（主题 + 正文）。
  Stream<MqttMessage> get messages => _messages.stream;

  bool get isConnected => _socket != null;

  /// 建连并等 CONNACK：30 秒内没回包按失败处理（同 dg6 的超时口径）。
  Future<bool> connect() async {
    _closed = false;
    try {
      // broker 只认 `mqtt` 子协议；不带这个头有的 broker 会直接
      // 断握手，或按文本帧回，帧解析就全乱。
      final socket = await WebSocket.connect(
        brokerUri,
        protocols: const <String>['mqtt'],
      ).timeout(const Duration(seconds: 20));
      socket.pingInterval = const Duration(seconds: 20);
      _socket = socket;
      socket.listen(
        _onData,
        onError: (Object _) => _teardown(),
        onDone: _teardown,
        cancelOnError: false,
      );
      final ack = Completer<bool>();
      _connAck = ack;
      socket.add(_connectPacket());
      _connectTimeout = Timer(const Duration(seconds: 30), () {
        if (!ack.isCompleted) ack.complete(false);
      });
      final ok = await ack.future;
      _connectTimeout?.cancel();
      _connectTimeout = null;
      _connAck = null;
      if (!ok) {
        _teardown();
        return false;
      }
      _startPing();
      return true;
    } catch (_) {
      _teardown();
      return false;
    }
  }

  /// 订阅一组主题（QoS1，一次 SUBSCRIBE 报文）。
  void subscribe(List<String> topics) {
    final socket = _socket;
    if (socket == null || topics.isEmpty) return;
    final body = BytesBuilder();
    final id = _nextPacketId();
    body.add(<int>[(id >> 8) & 0xFF, id & 0xFF]);
    for (final topic in topics) {
      body.add(_encodeString(topic));
      body.addByte(0x01); // 请求 QoS1
    }
    socket.add(_withFixedHeader(0x82, body.toBytes()));
  }

  /// 发布一条消息；[retain] 用于房间状态和在线状态这类需要留在
  /// broker 上的主题（协议里只有这两类用 retain）。
  void publish(String topic, String payload, {bool retain = false}) {
    final socket = _socket;
    if (socket == null) return;
    final body = BytesBuilder();
    body.add(_encodeString(topic));
    final id = _nextPacketId();
    body.add(<int>[(id >> 8) & 0xFF, id & 0xFF]);
    body.add(utf8.encode(payload));
    socket.add(_withFixedHeader(retain ? 0x33 : 0x32, body.toBytes()));
  }

  Future<void> close() async {
    _closed = true;
    _pingTimer?.cancel();
    _connectTimeout?.cancel();
    final socket = _socket;
    _socket = null;
    if (socket != null) {
      try {
        socket.add(<int>[0xE0, 0x00]);
        await socket.close();
      } catch (_) {
        // 已断开，忽略。
      }
    }
    if (!_messages.isClosed) await _messages.close();
  }

  // ---------------- 内部 ----------------

  int _nextPacketId() {
    _packetId = _packetId >= 0xFFFF ? 1 : _packetId + 1;
    return _packetId;
  }

  Uint8List _connectPacket() {
    final body = BytesBuilder();
    body.add(_encodeString('MQTT'));
    body.addByte(0x04); // 协议版本 3.1.1
    // 0x26 = willRetain(bit5) + willFlag(bit2) + cleanSession(bit1)
    body.addByte(0x26);
    body.add(<int>[(keepAliveSeconds >> 8) & 0xFF, keepAliveSeconds & 0xFF]);
    body.add(_encodeString(clientId));
    final topic = willTopic ?? '';
    final payload = willPayload ?? '';
    if (topic.isNotEmpty) {
      body.add(_encodeString(topic));
      body.add(_encodeString(payload));
    }
    return _withFixedHeader(0x10, body.toBytes());
  }

  Uint8List _withFixedHeader(int header, List<int> body) {
    final out = BytesBuilder();
    out.addByte(header);
    out.add(_encodeRemainingLength(body.length));
    out.add(body);
    return out.toBytes();
  }

  static List<int> _encodeRemainingLength(int length) {
    final out = <int>[];
    var value = length;
    do {
      var digit = value % 128;
      value = value ~/ 128;
      if (value > 0) digit |= 0x80;
      out.add(digit);
    } while (value > 0);
    return out;
  }

  static List<int> _encodeString(String text) {
    final bytes = utf8.encode(text);
    return <int>[(bytes.length >> 8) & 0xFF, bytes.length & 0xFF, ...bytes];
  }

  void _startPing() {
    _pingTimer?.cancel();
    _pingTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      final socket = _socket;
      if (socket == null) return;
      try {
        socket.add(<int>[0xC0, 0x00]);
      } catch (_) {
        _teardown();
      }
    });
  }

  void _onData(Object? data) {
    if (data is String) {
      _incoming.addAll(utf8.encode(data));
    } else if (data is List<int>) {
      _incoming.addAll(data);
    } else if (data is Uint8List) {
      _incoming.addAll(data);
    }
    _drainIncoming();
  }

  /// 按 MQTT 固定头逐帧解析；半包留在缓冲里等下一块数据。
  void _drainIncoming() {
    var offset = 0;
    while (_incoming.length - offset >= 2) {
      final header = _incoming[offset];
      var multiplier = 1;
      var length = 0;
      var cursor = offset + 1;
      var complete = false;
      while (cursor < _incoming.length) {
        final digit = _incoming[cursor];
        length += (digit & 0x7F) * multiplier;
        multiplier *= 128;
        cursor++;
        if ((digit & 0x80) == 0) {
          complete = true;
          break;
        }
      }
      if (!complete) break;
      if (_incoming.length - cursor < length) break;
      final body = _incoming.sublist(cursor, cursor + length);
      offset = cursor + length;
      _handlePacket(header, body);
    }
    if (offset > 0) _incoming.removeRange(0, offset);
  }

  void _handlePacket(int header, List<int> body) {
    final type = header >> 4;
    switch (type) {
      case 2: // CONNACK
        final ok = body.length >= 2 && body[1] == 0;
        final ack = _connAck;
        if (ack != null && !ack.isCompleted) ack.complete(ok);
        break;
      case 3: // PUBLISH
        _handlePublish(header, body);
        break;
      case 4: // PUBACK
        break;
      case 9: // SUBACK
        break;
      case 13: // PINGRESP
        break;
      default:
        break;
    }
  }

  void _handlePublish(int header, List<int> body) {
    final qos = (header >> 1) & 0x03;
    if (body.length < 2) return;
    final topicLength = (body[0] << 8) | body[1];
    if (body.length < 2 + topicLength) return;
    final topic = utf8.decode(body.sublist(2, 2 + topicLength), allowMalformed: true);
    var cursor = 2 + topicLength;
    int? packetId;
    if (qos > 0) {
      if (body.length < cursor + 2) return;
      packetId = (body[cursor] << 8) | body[cursor + 1];
      cursor += 2;
    }
    final payload = utf8.decode(body.sublist(cursor), allowMalformed: true);
    if (qos == 1 && packetId != null) {
      final socket = _socket;
      try {
        socket?.add(<int>[0x40, 0x02, (packetId >> 8) & 0xFF, packetId & 0xFF]);
      } catch (_) {
        // ACK 发不出去就等重连，不影响已收消息。
      }
    }
    if (!_messages.isClosed) {
      _messages.add(MqttMessage(topic: topic, payload: payload));
    }
  }

  void _teardown() {
    _pingTimer?.cancel();
    _pingTimer = null;
    final hadSocket = _socket != null;
    _socket = null;
    if (!_closed && hadSocket) {
      onDisconnected?.call();
    }
    final ack = _connAck;
    if (ack != null && !ack.isCompleted) ack.complete(false);
    if (!_closed && !_messages.isClosed) {
      // 断线由上层（房间会话）决定重连，这里只标记。
    }
  }
}

class MqttMessage {
  const MqttMessage({required this.topic, required this.payload});

  final String topic;
  final String payload;
}
