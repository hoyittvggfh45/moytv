import 'dart:convert';

/// whos.tv 页面解析层：纯函数，逐个移植现行脚本（whos2.py /
/// whos_actress.py / crawl.py 的 whos 段），正则与阈值照
/// HANDOVER 第十一节原样。解析不取页、不落盘，可单测。
///
/// 番号字符集必须带下划线（老番号 050610_828，漏了整页 0 条，
/// 2026-11-22 踩过的坑）。

/// 视频列表一条（/videos 卡片解出）。
class WhosVideoRecord {
  const WhosVideoRecord({
    required this.code,
    required this.title,
    required this.pic,
    required this.hash,
    required this.m3u8,
    required this.page,
    this.detailUrl = '',
  });

  final String code;
  final String title;
  final String pic;
  final String hash;
  final String m3u8;
  final int page;

  /// 详情页地址（蜘蛛站给的原始详情地址；站方没给就是空串，
  /// 不拿列表地址硬拼一个假的）。
  final String detailUrl;

  Map<String, Object?> toJson() => {
    'code': code,
    'title': title,
    'pic': pic,
    'hash': hash,
    'm3u8': m3u8,
    'page': page,
    'detailUrl': detailUrl,
  };

  static WhosVideoRecord fromJson(Map<String, Object?> json) {
    return WhosVideoRecord(
      code: '${json['code'] ?? ''}',
      title: '${json['title'] ?? ''}',
      pic: '${json['pic'] ?? ''}',
      hash: '${json['hash'] ?? ''}',
      m3u8: '${json['m3u8'] ?? ''}',
      page: (json['page'] as num?)?.toInt() ?? 0,
      detailUrl: '${json['detailUrl'] ?? ''}',
    );
  }
}

/// 详情页补全一条。
class WhosDetailRecord {
  const WhosDetailRecord({
    required this.code,
    required this.title,
    required this.pic,
    required this.pubdate,
    required this.year,
    required this.tags,
    required this.duration,
    required this.rating,
    required this.playUrl,
  });

  final String code;

  /// 详情页 h1 标题（去掉开头番号）；取不到时调用方用列表标题。
  final String title;

  /// data-thumbnail / og:image；取不到为空（调用方用列表封面）。
  final String pic;
  final String pubdate;
  final String year;
  final List<String> tags;
  final String duration;
  final String rating;

  /// 详情页里的 <source> m3u8（没有就空，播放地址以列表拼装为准）。
  final String playUrl;

  Map<String, Object?> toJson() => {
    'code': code,
    'title': title,
    'pic': pic,
    'pubdate': pubdate,
    'year': year,
    'tags': tags,
    'duration': duration,
    'rating': rating,
    'playUrl': playUrl,
  };

  static WhosDetailRecord fromJson(Map<String, Object?> json) {
    final tags = json['tags'];
    return WhosDetailRecord(
      code: '${json['code'] ?? ''}',
      title: '${json['title'] ?? ''}',
      pic: '${json['pic'] ?? ''}',
      pubdate: '${json['pubdate'] ?? ''}',
      year: '${json['year'] ?? ''}',
      tags: tags is List ? [for (final t in tags) '$t'] : const [],
      duration: '${json['duration'] ?? ''}',
      rating: '${json['rating'] ?? ''}',
      playUrl: '${json['playUrl'] ?? ''}',
    );
  }
}

/// 演员索引一条（/actresses 卡片）。
class WhosActressEntry {
  const WhosActressEntry({
    required this.name,
    required this.count,
    required this.pic,
    required this.page,
  });

  /// href 里的原始片段（站方已 URL 编码的形态，照脚本原样存，
  /// 拼演员页 URL 时再 quote 一次——不要先 decode，脚本实证能通）。
  final String name;

  /// 站方作品数。
  final int count;
  final String pic;
  final int page;

  Map<String, Object?> toJson() => {
    'name': name,
    'count': count,
    'pic': pic,
    'page': page,
  };

  static WhosActressEntry fromJson(Map<String, Object?> json) {
    return WhosActressEntry(
      name: '${json['name'] ?? ''}',
      count: (json['count'] as num?)?.toInt() ?? 0,
      pic: '${json['pic'] ?? ''}',
      page: (json['page'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 帧探索一条。
class WhosFrameRecord {
  const WhosFrameRecord({
    required this.frameId,
    required this.img,
    required this.timeSec,
    required this.cap,
    required this.code,
    required this.dimSlug,
    required this.page,
  });

  final String frameId;
  final String img;
  final int? timeSec;
  final String cap;

  /// 从帧标题猜出的所属番号（猜不出为空）。
  final String code;
  final String dimSlug;
  final int page;

  Map<String, Object?> toJson() => {
    'frame_id': frameId,
    'img': img,
    'time': timeSec,
    'cap': cap,
    'code': code,
    'dim': dimSlug,
    'page': page,
  };

  static WhosFrameRecord fromJson(Map<String, Object?> json) {
    return WhosFrameRecord(
      frameId: '${json['frame_id'] ?? ''}',
      img: '${json['img'] ?? ''}',
      timeSec: (json['time'] as num?)?.toInt(),
      cap: '${json['cap'] ?? ''}',
      code: '${json['code'] ?? ''}',
      dimSlug: '${json['dim'] ?? ''}',
      page: (json['page'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 专题一条（列表页卡片）。
class WhosTopicRecord {
  const WhosTopicRecord({
    required this.topicId,
    required this.title,
    required this.pic,
    required this.cat,
    required this.page,
  });

  final String topicId;
  final String title;
  final String pic;

  /// 专题分类 slug（'' = 全部）。
  final String cat;
  final int page;

  Map<String, Object?> toJson() => {
    'topic_id': topicId,
    'title': title,
    'pic': pic,
    'cat': cat,
    'page': page,
  };

  static WhosTopicRecord fromJson(Map<String, Object?> json) {
    return WhosTopicRecord(
      topicId: '${json['topic_id'] ?? ''}',
      title: '${json['title'] ?? ''}',
      pic: '${json['pic'] ?? ''}',
      cat: '${json['cat'] ?? ''}',
      page: (json['page'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 排行榜一条（rankNo 是榜内序号，1 起）。
class WhosRankingRecord {
  const WhosRankingRecord({
    required this.sub,
    required this.period,
    required this.rankNo,
    required this.kind,
    required this.code,
    required this.frameId,
    required this.img,
    required this.name,
    required this.pic,
    required this.title,
  });

  /// frame / video / actress（子榜 slug）。
  final String sub;

  /// 24h / 7d / 30d / total。
  final String period;
  final int rankNo;

  /// frame / video / actress（行种类，与 sub 同口径）。
  final String kind;
  final String code;
  final String frameId;
  final String img;
  final String name;
  final String pic;
  final String title;

  Map<String, Object?> toJson() => {
    'sub': sub,
    'period': period,
    'rank': rankNo,
    'kind': kind,
    'code': code,
    'frame_id': frameId,
    'img': img,
    'name': name,
    'pic': pic,
    'title': title,
  };

  static WhosRankingRecord fromJson(Map<String, Object?> json) {
    return WhosRankingRecord(
      sub: '${json['sub'] ?? ''}',
      period: '${json['period'] ?? ''}',
      rankNo: (json['rank'] as num?)?.toInt() ?? 0,
      kind: '${json['kind'] ?? ''}',
      code: '${json['code'] ?? ''}',
      frameId: '${json['frame_id'] ?? ''}',
      img: '${json['img'] ?? ''}',
      name: '${json['name'] ?? ''}',
      pic: '${json['pic'] ?? ''}',
      title: '${json['title'] ?? ''}',
    );
  }
}

// ---------------------------------------------------------------------------
// 封面密文解码（whos2.py dec_cover）
// ---------------------------------------------------------------------------

final _coverHashRe = RegExp(r'/images/av/([0-9a-f]{32})\.jpg');

/// 密文 hex → 封面 URL：末字节是 XOR 密钥，其余逐字节 XOR 后
/// UTF-8 解码。解不出/解出串里没有封面 hash 时回 null（该卡跳过）。
({String pic, String hash})? decodeCover(String hexCipher) {
  final t = hexCipher.trim();
  if (t.length < 4 || t.length.isOdd) return null;
  final bytes = <int>[];
  for (var i = 0; i < t.length; i += 2) {
    final b = int.tryParse(t.substring(i, i + 2), radix: 16);
    if (b == null) return null;
    bytes.add(b);
  }
  if (bytes.length < 2) return null;
  final key = bytes.last;
  final plain = [for (final b in bytes.take(bytes.length - 1)) b ^ key];
  final String pic;
  try {
    pic = utf8.decode(plain);
  } catch (_) {
    return null;
  }
  final m = _coverHashRe.firstMatch(pic);
  if (m == null) return null;
  return (pic: pic, hash: m.group(1)!);
}

/// 播放地址拼装：封面 hash 直接拼，不取详情页（实测 200 +
/// #EXTM3U，HANDOVER 11.2）。
String whosM3u8ForHash(String hash) =>
    'https://v.hersav.me/$hash/$hash.m3u8';

// ---------------------------------------------------------------------------
// 视频列表页（whos2.py parse_cards）
// ---------------------------------------------------------------------------

final _cardRe = RegExp(
  r'href="/videos/([a-z0-9_-]+)"[^>]*>.*?data-cover-src="([0-9a-f]+)"[^>]*alt="([^"]*)"',
  dotAll: true,
);

/// 解析 /videos 列表页（第 [page] 页）：卡片三组（番号/密文/
/// 标题），密文解不出封面的卡跳过。
List<WhosVideoRecord> parseVideoListPage(String source, {required int page}) {
  final out = <WhosVideoRecord>[];
  for (final m in _cardRe.allMatches(source)) {
    final decoded = decodeCover(m.group(2)!);
    if (decoded == null) continue;
    out.add(
      WhosVideoRecord(
        code: m.group(1)!,
        title: m.group(3)!.trim(),
        pic: decoded.pic,
        hash: decoded.hash,
        m3u8: whosM3u8ForHash(decoded.hash),
        page: page,
      ),
    );
  }
  return out;
}

// ---------------------------------------------------------------------------
// 详情页（crawl.py whos_detail_one + WHOS_GUIDE 第三节）
// ---------------------------------------------------------------------------

final _sourceRe = RegExp(r'<source[^>]+src="([^"]+\.m3u8[^"]*)"');
final _anyM3u8Re = RegExp(r'(https?://[^\s"'
    r"'"
    r'>]+?\.m3u8[^\s"'
    r"'"
    r'>]*)');
final _h1Re = RegExp(r'<h1[^>]*>([\s\S]*?)</h1>');
final _tagStripRe = RegExp(r'<[^>]+>');
final _thumbRe = RegExp(r'data-thumbnail="([^"]+)"');
final _ogImageRe = RegExp(r'property="og:image"\s+content="([^"]+)"');
final _durationRe = RegExp(r'时长：</span>\s*<span>([^<]*)</span>');
final _dateRe = RegExp(r'发行日期</span>\s*<span>([^<]*)</span>');
final _ratingAriaRe = RegExp(r'aria-label="评分\s*([\d.]+)"');
final _ratingSpanRe = RegExp(r'评分</span>\s*<span>([\d.]+)</span>');
final _tagAnchorRe = RegExp(r'<a[^>]+href="[^"]+"[^>]*>\s*([^<]{1,24})\s*</a>');

/// 解析详情页。标题/封面取不到时用 [fallbackTitle]/[fallbackPic]
/// （列表页的值）兜底，照指南第三节口径。
WhosDetailRecord parseDetailPage(
  String source, {
  required String code,
  String fallbackTitle = '',
  String fallbackPic = '',
}) {
  var play = '';
  final sm = _sourceRe.firstMatch(source) ?? _anyM3u8Re.firstMatch(source);
  if (sm != null) play = sm.group(1)!;

  var title = '';
  final h1 = _h1Re.firstMatch(source);
  if (h1 != null) {
    title = h1.group(1)!.replaceAll(_tagStripRe, '').trim();
    // 去掉开头的番号与分隔符（照 whos_detail_one）。
    final prefix = RegExp(
      r'^\s*' + RegExp.escape(code) + r'\s*[:：\-–—|]*',
      caseSensitive: false,
    );
    title = title.replaceFirst(prefix, '').trim();
  }
  if (title.isEmpty) title = fallbackTitle;

  var pic = '';
  final tm = _thumbRe.firstMatch(source) ?? _ogImageRe.firstMatch(source);
  if (tm != null) pic = tm.group(1)!;
  if (pic.isEmpty) pic = fallbackPic;

  var duration = '';
  final dm = _durationRe.firstMatch(source);
  if (dm != null) duration = dm.group(1)!.trim();

  var date = '';
  final ym = _dateRe.firstMatch(source);
  if (ym != null) date = ym.group(1)!.trim();
  final year = date.length >= 4 && int.tryParse(date.substring(0, 4)) != null
      ? date.substring(0, 4)
      : '';

  // 标签：「标签</h3>」后 2000 字符内的链接文本，去重保序。
  final tags = <String>[];
  final ti = source.indexOf('标签</h3>');
  if (ti > 0) {
    final window = source.substring(
      ti,
      ti + 2000 > source.length ? source.length : ti + 2000,
    );
    for (final m in _tagAnchorRe.allMatches(window)) {
      final text = m.group(1)!.replaceAll(_tagStripRe, '').trim();
      if (text.isNotEmpty && !tags.contains(text)) tags.add(text);
    }
  }

  var rating = '';
  final rm = _ratingAriaRe.firstMatch(source) ?? _ratingSpanRe.firstMatch(source);
  if (rm != null) rating = rm.group(1)!;

  return WhosDetailRecord(
    code: code,
    title: title,
    pic: pic,
    pubdate: date,
    year: year,
    tags: tags,
    duration: duration,
    rating: rating,
    playUrl: play,
  );
}

// ---------------------------------------------------------------------------
// 演员索引与演员页（whos_actress.py）
// ---------------------------------------------------------------------------

final _actressIndexNameRe = RegExp(r'href="/actresses/([^"/]+)/frames"');
final _actressCountRe = RegExp(r'title="([\d,]+) 部作品"');
final _actressPicRe = RegExp(
  r'src="(https://v\.hersav\.me/actress/avatar/[^"]+)"',
);
final _actressIndexPageRe = RegExp(r'href="/actresses/page-(\d+)"');
final _videoCodeRe = RegExp(r'href="/videos/([a-z0-9_-]+)"');

/// 解析演员索引页：名字匹配后往后 4000 字符窗口内找作品数与
/// 头像（照 whos_actress.py index 步）。
List<WhosActressEntry> parseActressIndexPage(
  String source, {
  required int page,
}) {
  final out = <WhosActressEntry>[];
  for (final m in _actressIndexNameRe.allMatches(source)) {
    final end = m.end;
    final window = source.substring(
      end,
      end + 4000 > source.length ? source.length : end + 4000,
    );
    var count = 0;
    final cm = _actressCountRe.firstMatch(window);
    if (cm != null) {
      count = int.tryParse(cm.group(1)!.replaceAll(',', '')) ?? 0;
    }
    var pic = '';
    final pm = _actressPicRe.firstMatch(window);
    if (pm != null) pic = pm.group(1)!;
    out.add(
      WhosActressEntry(name: m.group(1)!, count: count, pic: pic, page: page),
    );
  }
  return out;
}

/// 索引总页数：第一页里全部 page-N 取最大（实测 1343）。
int actressIndexTotalPages(String firstPageSource) {
  var maxPage = 1;
  for (final m in _actressIndexPageRe.allMatches(firstPageSource)) {
    final n = int.tryParse(m.group(1)!) ?? 1;
    if (n > maxPage) maxPage = n;
  }
  return maxPage;
}

/// 演员页取番号：页内去重排序（照 whos_actress.py crawl 步）。
List<String> parseActressPageCodes(String source) {
  final codes = <String>{};
  for (final m in _videoCodeRe.allMatches(source)) {
    codes.add(m.group(1)!);
  }
  return codes.toList()..sort();
}

// ---------------------------------------------------------------------------
// 排行榜（crawl.py list_whos_ranking 的解析段）
// ---------------------------------------------------------------------------

/// 窗口式视频卡解析（crawl.py whos_parse_videos）：以每个
/// /videos/<code> 链接为窗口起点切段，段内取封面（密文解码或
/// img 直链）、标题、评分。排行榜影片榜用它（列表页用
/// [parseVideoListPage] 的 whos2 口径）。
List<({String code, String title, String pic, String rating})>
parseVideoCardsWindow(String source) {
  final wins = <({int pos, String code})>[];
  final winRe = RegExp(r'href="/videos/([^"/\?#]+)"');
  for (final m in winRe.allMatches(source)) {
    wins.add((pos: m.start, code: m.group(1)!.toLowerCase()));
  }
  final out = <({String code, String title, String pic, String rating})>[];
  final seen = <String>{};
  final codeShape = RegExp(r'^[a-z0-9][a-z0-9_.-]{1,80}$');
  final pageShape = RegExp(r'^page(-\d+)?$');
  for (var i = 0; i < wins.length; i++) {
    final code = wins[i].code;
    if (seen.contains(code) ||
        !codeShape.hasMatch(code) ||
        code == 'recommendations' ||
        pageShape.hasMatch(code)) {
      continue;
    }
    seen.add(code);
    final start = wins[i].pos;
    final end = i + 1 < wins.length
        ? wins[i + 1].pos
        : (start + 6000 > source.length ? source.length : start + 6000);
    final seg = source.substring(start, end);
    var pic = '';
    final cm = RegExp(r'data-cover-src="([0-9a-fA-F]{16,})"').firstMatch(seg);
    if (cm != null) {
      pic = decodeCover(cm.group(1)!)?.pic ?? '';
    }
    if (pic.isEmpty) {
      final im = RegExp(r'<img[^>]+src="(https?://[^"]+)"').firstMatch(seg);
      if (im != null && !im.group(1)!.contains('video_frames')) {
        pic = im.group(1)!;
      }
    }
    var title = '';
    final tm =
        RegExp(
              r'<h3[^>]*class="[^"]*line-clamp-2[^"]*"[^>]*>([\s\S]*?)</h3>',
            ).firstMatch(seg) ??
            RegExp(
              r'<p[^>]*class="[^"]*leading-snug[^"]*"[^>]*>([\s\S]*?)</p>',
            ).firstMatch(seg);
    if (tm != null) {
      title = tm.group(1)!.replaceAll(_tagStripRe, '').trim();
    } else {
      final am = RegExp(r'<img[^>]+alt="([^"]{2,})"').firstMatch(seg);
      if (am != null) title = am.group(1)!.trim();
    }
    var rating = '';
    final rm = RegExp(
      r'text-xs font-semibold">\s*([\d.]+)\s*<',
    ).firstMatch(seg);
    if (rm != null) rating = rm.group(1)!;
    if (pic.isNotEmpty || title.isNotEmpty) {
      out.add((code: code, title: title, pic: pic, rating: rating));
    }
  }
  return out;
}

/// 演员卡解析（crawl.py whos_parse_actresses）：排行榜演员榜用。
List<({String name, String pic, String rating, String works})>
parseActressCards(String source) {
  final wins = <({int pos, String name})>[];
  for (final m in _actressIndexNameRe.allMatches(source)) {
    wins.add((pos: m.start, name: m.group(1)!));
  }
  final out = <({String name, String pic, String rating, String works})>[];
  final seen = <String>{};
  for (var i = 0; i < wins.length; i++) {
    final name = wins[i].name;
    if (seen.contains(name) || name == 'frames') continue;
    seen.add(name);
    final start = wins[i].pos;
    final end = i + 1 < wins.length
        ? wins[i + 1].pos
        : (start + 6000 > source.length ? source.length : start + 6000);
    final seg = source.substring(start, end);
    var pic = '';
    final pm = RegExp(
      r'<img[^>]+src="(https://v\.hersav\.me/actress[^"]+)"',
    ).firstMatch(seg);
    if (pm != null) pic = pm.group(1)!;
    var rating = '';
    final rm = _ratingAriaRe.firstMatch(seg);
    if (rm != null) rating = rm.group(1)!;
    var works = '';
    final wm = RegExp(r'([\d,]+)\s*部作品').firstMatch(seg);
    if (wm != null) works = wm.group(1)!;
    if (pic.isNotEmpty || rating.isNotEmpty || works.isNotEmpty) {
      out.add((name: name, pic: pic, rating: rating, works: works));
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// 帧探索（crawl.py whos_parse_frames + guess_code）
// ---------------------------------------------------------------------------

final _frameLinkRe = RegExp(r'href="/frames/(\d+)"');

/// 从帧标题猜番号（crawl.py guess_code）。
String guessFrameCode(String cap) {
  final s = cap.trim();
  final head = RegExp(
    r'^([A-Za-z]{2,6}-?\d{2,6}(?:-[a-z0-9]+)*)\s',
  ).firstMatch(s);
  if (head != null) return head.group(1)!.toLowerCase();
  final any = RegExp(
    r'(FC2[-_ ]?PPV[-_ ]?\d{4,}|[A-Za-z]{2,6}[-_]\d{2,5}(?:[-_][A-Za-z0-9]+)*)',
  ).firstMatch(s);
  if (any == null) return '';
  return any.group(0)!.toLowerCase().replaceAll('_', '-').replaceAll(' ', '-');
}

/// 解析帧列表页（某一维度第 [page] 页）。
List<WhosFrameRecord> parseFramesPage(
  String source, {
  required String dimSlug,
  required int page,
}) {
  final wins = <({int pos, String id})>[];
  for (final m in _frameLinkRe.allMatches(source)) {
    wins.add((pos: m.start, id: m.group(1)!));
  }
  final out = <WhosFrameRecord>[];
  final seen = <String>{};
  for (var i = 0; i < wins.length; i++) {
    final fid = wins[i].id;
    if (seen.contains(fid)) continue;
    seen.add(fid);
    final start = wins[i].pos;
    final end = i + 1 < wins.length
        ? wins[i + 1].pos
        : (start + 6000 > source.length ? source.length : start + 6000);
    final seg = source.substring(start, end);
    var img = '';
    final im =
        RegExp(r'<img[^>]+src="(https?://f\.hersav\.me[^"]+)"').firstMatch(seg) ??
            RegExp(
              r'<img[^>]+src="(https?://[^"]*video_frames[^"]+)"',
            ).firstMatch(seg) ??
            RegExp(r'data-frame-image="(https?://[^"]+)"').firstMatch(seg);
    if (im != null) img = im.group(1)!;
    int? timeSec;
    final tm = RegExp(r'data-frame-time="(\d+)"').firstMatch(seg);
    if (tm != null) timeSec = int.tryParse(tm.group(1)!);
    var cap = '';
    final cm =
        RegExp(r'data-frame-title="([^"]*)"').firstMatch(seg) ??
            RegExp(r'alt="([^"]{2,})"').firstMatch(seg);
    if (cm != null) cap = cm.group(1)!.trim();
    if (img.isEmpty) continue;
    out.add(
      WhosFrameRecord(
        frameId: fid,
        img: img,
        timeSec: timeSec,
        cap: cap,
        code: guessFrameCode(cap),
        dimSlug: dimSlug,
        page: page,
      ),
    );
  }
  return out;
}

/// 帧维度总页数：页内 /frames.../page-N 取最大。
int framesMaxPage(String source) {
  var maxPage = 1;
  for (final m in RegExp(r'/frames[^"]*?/page-(\d+)').allMatches(source)) {
    final n = int.tryParse(m.group(1)!) ?? 1;
    if (n > maxPage) maxPage = n;
  }
  return maxPage;
}

/// 帧维度页里的标签清单：指向 /frames/ 的非分页、非维度链接
/// （标签筛选链接），取（文本, href）去重。页面结构若无此形态
/// 回空清单，不硬凑。
List<({String tag, String href})> parseFrameTags(String source) {
  final out = <({String tag, String href})>[];
  final seen = <String>{};
  final re = RegExp(r'<a[^>]+href="(/frames/[^"]+)"[^>]*>([\s\S]*?)</a>');
  for (final m in re.allMatches(source)) {
    final href = m.group(1)!;
    if (href.contains('/page-') ||
        href.startsWith('/frames/type-') ||
        RegExp(r'^/frames/\d+$').hasMatch(href)) {
      continue;
    }
    final text = m.group(2)!.replaceAll(_tagStripRe, '').trim();
    if (text.isEmpty || text.length > 24) continue;
    final key = '$text|$href';
    if (seen.add(key)) out.add((tag: text, href: href));
  }
  return out;
}

// ---------------------------------------------------------------------------
// 专题（crawl.py whos_parse_topics）
// ---------------------------------------------------------------------------

/// 解析专题列表页（某一分类第 [page] 页）。
List<WhosTopicRecord> parseTopicsPage(
  String source, {
  required String cat,
  required int page,
}) {
  final wins = <({int pos, String id})>[];
  for (final m in RegExp(r'href="/topics/details/(\d+)"').allMatches(source)) {
    wins.add((pos: m.start, id: m.group(1)!));
  }
  final out = <WhosTopicRecord>[];
  final seen = <String>{};
  for (var i = 0; i < wins.length; i++) {
    final tid = wins[i].id;
    if (seen.contains(tid)) continue;
    seen.add(tid);
    final start = wins[i].pos;
    final end = i + 1 < wins.length
        ? wins[i + 1].pos
        : (start + 6000 > source.length ? source.length : start + 6000);
    final seg = source.substring(start, end);
    var pic = '';
    final pm = RegExp(r'<img[^>]+src="(https?://[^"]+)"').firstMatch(seg);
    if (pm != null) pic = pm.group(1)!;
    var title = '';
    final tm = RegExp(r'<h3[^>]*>([\s\S]*?)</h3>').firstMatch(seg);
    if (tm != null) title = tm.group(1)!.replaceAll(_tagStripRe, '').trim();
    if (title.isEmpty) continue;
    out.add(
      WhosTopicRecord(topicId: tid, title: title, pic: pic, cat: cat, page: page),
    );
  }
  return out;
}

/// 专题分类总页数：页内 /topics.../page-N 取最大。
int topicsMaxPage(String source) {
  var maxPage = 1;
  for (final m in RegExp(r'/topics[^"]*?/page-(\d+)').allMatches(source)) {
    final n = int.tryParse(m.group(1)!) ?? 1;
    if (n > maxPage) maxPage = n;
  }
  return maxPage;
}

/// 专题详情页里的视频番号（去重保序、小写，照脚本 codes 口径）。
List<String> parseTopicDetailCodes(String source) {
  final out = <String>[];
  final seen = <String>{};
  for (final m in RegExp(r'href="/videos/([^"/]+)"').allMatches(source)) {
    final code = m.group(1)!.toLowerCase();
    if (seen.add(code)) out.add(code);
  }
  return out;
}
