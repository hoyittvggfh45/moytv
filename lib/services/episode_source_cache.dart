// 演员库移植垫片：EpisodeSource/EpisodeVariant 值类照
// 鸿蒙视界版（一起看房间取流 + fixad 去广告包裹用）；
// 取源缓存本体是鸿蒙播放页机制，演员库不用，未搬。

import 'player_tracks.dart';

class EpisodeVariant {
  final String name;
  final String url;
  final String keyHex;
  final int height;

  const EpisodeVariant({
    required this.name,
    required this.url,
    required this.keyHex,
    required this.height,
  });
}

class EpisodeSource {
  final String url;
  final String keyHex;
  final List<EpisodeVariant> variants;
  final bool? vertical;
  final List<ExternalSubtitle> subs;
  final Map<String, String> headers;
  final String originalUrl;
  final bool forceMpv;

  const EpisodeSource(
    this.url, [
    this.keyHex = '',
    this.variants = const [],
    this.vertical,
    this.subs = const [],
    this.headers = const {},
    this.originalUrl = '',
    this.forceMpv = false,
  ]);

  EpisodeSource withVariant(EpisodeVariant variant) => EpisodeSource(
    variant.url,
    variant.keyHex,
    variants,
    vertical,
    subs,
    headers,
    originalUrl,
    forceMpv,
  );

  EpisodeSource withSubs(List<ExternalSubtitle> next) => EpisodeSource(
    url,
    keyHex,
    variants,
    vertical,
    next,
    headers,
    originalUrl,
    forceMpv,
  );

  factory EpisodeSource.fromResponse(Map<String, dynamic> response) {
    final data = response['data'] is Map
        ? Map<String, dynamic>.from(response['data'] as Map)
        : response;
    final rawUrl = (data['video_url'] ?? data['main_url'] ?? '')
        .toString()
        .trim();
    if (rawUrl.isEmpty) throw StateError('获取播放地址失败');
    final variants = <EpisodeVariant>[];
    final rawVariants = data['variants'];
    if (rawVariants is List) {
      for (final row in rawVariants) {
        if (row is! Map) continue;
        final name = '${row['name']}'.trim();
        final raw = '${row['url'] ?? ''}'.trim();
        if (name.isEmpty || raw.isEmpty) continue;
        variants.add(
          EpisodeVariant(
            name: name,
            url: raw,
            keyHex: '${row['key_hex'] ?? ''}'.trim(),
            height: int.tryParse('${row['height'] ?? ''}') ?? 0,
          ),
        );
      }
    }
    final rawHeaders = data['headers'];
    final headers = <String, String>{};
    if (rawHeaders is Map) {
      rawHeaders.forEach((key, value) {
        if (value != null) headers[key.toString()] = value.toString();
      });
    }
    return EpisodeSource(
      rawUrl,
      (data['key_hex'] ?? '').toString().trim(),
      variants,
      null,
      const [],
      headers,
    );
  }
}
