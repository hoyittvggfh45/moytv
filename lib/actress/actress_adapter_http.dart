// 适配层（回移植版）：HTTP / 验活直接用魔蚁宿主原件
// （lib/content_http.dart + lib/feed_playability.dart，鸿蒙
// 视界适配层本就是这两件的子集）；过盾判定保留鸿蒙版纯
// 特征判定（不碰海阔层，判定为挑战时调用方按“取不到”处理）。

export '../content_http.dart'
    show
        ContentHttp,
        ContentResponse,
        contentTimeout,
        contentUserAgent,
        decodeContentBytes;
export '../feed_playability.dart'
    show FeedProbeFetch, FeedProbeResponse, feedProbePlayable, probeStreamHead;

/// 挑战判定结果。
class HaikuoShieldVerdict {
  const HaikuoShieldVerdict._(this.blocked, this.reason);

  /// 被盾挡住（需要解一次）。
  final bool blocked;

  /// 判定依据，只用于日志/调试，不影响业务。
  final String reason;

  static const pass = HaikuoShieldVerdict._(false, '');
  static const challenge = HaikuoShieldVerdict._(true, 'cf-mitigated');
  static const challengeBody = HaikuoShieldVerdict._(true, 'challenge-body');
}

/// 判定一次响应是不是「被盾挡住」，而不是站点真返回 403/503。
/// 只认通用特征，避免把正常的鉴权失败、下架、限流误判成挑战。
HaikuoShieldVerdict haikuoShieldCheck({
  required int status,
  required Map<String, List<String>> headers,
  required String body,
}) {
  // 1) CF 直接标注了本次响应是挑战（最可靠，不看正文）。
  for (final key in const ['cf-mitigated', 'cf-mitigated-type']) {
    final raw = headers[key];
    if (raw == null) continue;
    final value = raw.join(',').toLowerCase();
    if (value.contains('challenge') || value.contains('managed')) {
      return HaikuoShieldVerdict.challenge;
    }
  }
  // 2) 正文特征。只在 4xx/5xx 上看，2xx 的正文里出现这些词多半是
  //    站方自己的说明文字，不能动。
  if (status < 400) return HaikuoShieldVerdict.pass;
  final head = body.length > 32768 ? body.substring(0, 32768) : body;
  if (head.isEmpty) return HaikuoShieldVerdict.pass;
  final lower = head.toLowerCase();
  const markers = <String>[
    'just a moment',
    '/cdn-cgi/challenge-platform',
    'challenge-platform/h/',
    'cf-chl',
    '_cf_chl_opt',
    'verifying you are human',
    'checking your browser',
    'enable javascript and cookies to continue',
    'cf-browser-verification',
    // CDN 层的硬化拦截（不是挑战页，同样需要真实会话来过）：
    'cloudflare protection detected',
    'cf-error-details',
    'error 1020',
  ];
  for (final marker in markers) {
    if (lower.contains(marker)) return HaikuoShieldVerdict.challengeBody;
  }
  // 3) CF 的 JSON 错误体（如 1020 防火墙规则）也会给 challenge 提示。
  final server = headers['server']?.join(',').toLowerCase() ?? '';
  if (status == 503 && server.contains('cloudflare')) {
    return HaikuoShieldVerdict.challengeBody;
  }
  return HaikuoShieldVerdict.pass;
}

/// 直接从代理响应的统一结构里判定挑战，省得每个调用点各写一遍。
HaikuoShieldVerdict haikuoShieldVerdictOf(Map<String, dynamic> result) {
  final code = (result['code'] as num?)?.toInt() ?? 0;
  final body = '${result['body'] ?? ''}';
  final map = <String, List<String>>{};
  final raw = result['headers'];
  if (raw is Map) {
    raw.forEach((key, value) {
      map['$key'.toLowerCase()] =
          value is List ? [for (final e in value) '$e'] : ['$value'];
    });
  }
  return haikuoShieldCheck(status: code, headers: map, body: body);
}

/// 判断一个已拿到的页面正文是不是「真内容」（解盾成功），而不是
/// 还在挑战页上。同样只认通用特征。
bool haikuoShieldLooksSolved(String html) {
  if (html.isEmpty) return false;
  final lower = html.toLowerCase();
  const markers = <String>[
    '/cdn-cgi/challenge-platform',
    'just a moment',
    'verifying you are human',
    'checking your browser',
    'cf-browser-verification',
    '_cf_chl_opt',
  ];
  for (final marker in markers) {
    if (lower.contains(marker)) return false;
  }
  return html.length > 800;
}

