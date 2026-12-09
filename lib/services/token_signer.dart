import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart' show Hmac, sha256;
import 'package:http/http.dart' as http;

/// 短签名 HLS token 的自动续签（javrate / avking 这套 CDN 用的形态）。
///
/// 现象：播放地址带 `?token=…&expires=…&token_path=…`，`expires` 只有
/// 30 秒——实测同一地址 30 秒内取分片 200（真视频数据），45 秒后取同
/// 一片回 403。官方播放器内部有个 TokenManager，每 ≤20 秒打一次签名
/// 接口换新 token，再用新 token 发每个分片请求，它根本不靠地址里那枚
/// token 播到底。
///
/// 壳里做不到「每 30 秒重跑一次取址规则」：一次规则解析要 2~3 秒，
/// 半分钟卡一下没法看。所以改成规则把签名材料塞在地址尾巴上
/// （`#fqtoken=…`），由本地代理直接打签名接口换 token（实测一次
/// ~100ms），发分片前把 token 换上。规则不用改逻辑，代理不用认站点。
class TokenSigner {
  TokenSigner({
    required this.api,
    required this.sessionId,
    required this.movieId,
    required this.guidId,
    required this.secret,
    required this.issuedAt,
    required this.pageUrl,
  });

  /// 地址尾巴上的标记：`<地址>#fqtoken=<参数>`。
  static const String fragmentKey = 'fqtoken';

  /// 签名接口地址（POST JSON）。
  final String api;
  final String sessionId;
  final String movieId;
  final String guidId;

  /// base64 形态的签名密钥，直接当 HMAC 的 key 字节用（UTF-8）。
  final String secret;
  final int issuedAt;

  /// 播放页地址（签名接口要校验来源，原样回传）。
  final String pageUrl;

  /// 这枚 token 最多用到「还有几秒过期」就提前换新的。
  static const int refreshAheadSeconds = 10;

  String? _query;
  int _expires = 0;
  Future<String?>? _inflight;

  /// 地址里有没有带续签材料。
  static bool hasDescriptor(String url) =>
      url.contains('#$fragmentKey=') || url.contains('&$fragmentKey=');

  /// 从地址里拆出签��器，并把尾巴上的标记去掉。
  ///
  /// 没有标记、或参数不全时返回 null（地址原样交回，不当成错误）。
  static ({TokenSigner signer, String url})? parse(String url) {
    var marker = -1;
    final hash = url.indexOf('#$fragmentKey=');
    if (hash >= 0) {
      marker = hash;
    } else {
      final amp = url.indexOf('&$fragmentKey=');
      if (amp >= 0) marker = amp;
    }
    if (marker < 0) return null;
    final clean = url.substring(0, marker);
    final prefixLen = (url[marker] == '#')
        ? '#$fragmentKey='.length
        : '&$fragmentKey='.length;
    final tail = url.substring(marker + prefixLen);
    final cut = tail.indexOf('#');
    final raw = cut >= 0 ? tail.substring(0, cut) : tail;
    String decoded;
    try {
      decoded = Uri.decodeComponent(raw);
    } catch (_) {
      return null;
    }
    final parts = decoded.split('|');
    if (parts.length < 7) return null;
    final issued = int.tryParse(parts[5]);
    if (issued == null) return null;
    if (parts[0].isEmpty ||
        parts[1].isEmpty ||
        parts[2].isEmpty ||
        parts[3].isEmpty ||
        parts[4].isEmpty) {
      return null;
    }
    return (
      signer: TokenSigner(
        api: parts[0],
        sessionId: parts[1],
        movieId: parts[2],
        guidId: parts[3],
        secret: parts[4],
        issuedAt: issued,
        pageUrl: parts[6],
      ),
      url: clean,
    );
  }

  static const List<String> _managedKeys = ['token', 'expires', 'token_path'];

  /// 把 [tokenQuery] 换到 [url] 上：只替换 token / expires / token_path，
  /// 路径与其它查询参数（vid 之类）原样保留。
  static String applyQuery(String url, String tokenQuery) {
    if (tokenQuery.isEmpty) return url;
    final base = url.split('#').first;
    final qIndex = base.indexOf('?');
    final path = qIndex >= 0 ? base.substring(0, qIndex) : base;
    final existing = qIndex >= 0 ? base.substring(qIndex + 1) : '';
    final kept = existing
        .split('&')
        .where((pair) => pair.isNotEmpty)
        .where(
          (pair) => !_managedKeys.any(
            (key) => pair == key || pair.startsWith('$key='),
          ),
        )
        .toList();
    final merged = kept.isEmpty ? tokenQuery : '${kept.join('&')}&$tokenQuery';
    return '$path?$merged';
  }

  /// 取一枚当前可用的 token 查询串；换不到回 null（调用方保持原地址）。
  Future<String?> tokenQuery({bool force = false}) async {
    if (!force && !_needsRefresh()) return _query;
    final running = _inflight;
    if (running != null) return running;
    final future = _refresh();
    _inflight = future;
    try {
      return await future;
    } finally {
      if (identical(_inflight, future)) _inflight = null;
    }
  }

  bool _needsRefresh() {
    if (_query == null) return true;
    if (_expires == 0) return false;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return _expires - now <= refreshAheadSeconds;
  }

  /// 这一枚 token 还剩几秒（没有时回 -1）。
  int get secondsLeft {
    if (_expires == 0) return -1;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return _expires - now;
  }

  Future<String?> _refresh() async {
    final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final message = '$movieId|$ts|$sessionId';
    final digest = Hmac(sha256, utf8.encode(secret)).convert(utf8.encode(message));
    final signature = base64.encode(digest.bytes);
    final payload = jsonEncode({
      'sessionId': sessionId,
      'movieId': movieId,
      'guidId': guidId,
      'apiSecretIssuedAt': issuedAt,
      'timestamp': ts,
      'url': pageUrl,
      'signature': signature,
    });
    try {
      final res = await http
          .post(
            Uri.parse(api),
            headers: const {
              'content-type': 'application/json',
              'accept': 'application/json',
            },
            body: payload,
          )
          .timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) return _query;
      final decoded = jsonDecode(res.body);
      final data = decoded is Map ? decoded['data'] : null;
      if (data is! Map) return _query;
      final token = data['token'];
      final path = data['tokenPath'];
      final expires = data['expires'];
      if (token is! String || path is! String || token.isEmpty) return _query;
      final exp = expires is int
          ? expires
          : int.tryParse('${expires ?? ''}') ?? 0;
      _expires = exp;
      _query = 'token=$token&expires=$exp&token_path=$path';
      return _query;
    } catch (_) {
      return _query;
    }
  }
}
