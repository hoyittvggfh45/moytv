import 'dart:convert';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

/// 演员库在线源（123AV / PH）的纯解析层：只吃网页文本、吐结构，
/// 不碰网络与界面。与演员库合并网页里两站适配器的取数口径逐条
/// 对齐（列表/详情/取流），合并页路线作废后逻辑搬到这里，改由
/// Dart 直连实现（见 actress_online_sources.dart）。
///
/// 本文件只依赖 dart:convert 与 package:html，方便离线拿真页面
/// 样本直接验解析。

/// 在线源的一个可点选项（排序页签 / 分类页签通用）：
/// [value] 的含义随源而定——PH 排序与分类都是查询串片段
/// （o=ht / c=111），123AV 页签是路径（/cn/recent）。
class OnlineTabOption {
  const OnlineTabOption({
    required this.id,
    required this.name,
    required this.value,
  });

  final String id;
  final String name;
  final String value;
}

/// 在线源列表里的一张视频卡。
class OnlineVideoCard {
  const OnlineVideoCard({
    required this.pageUrl,
    required this.title,
    this.cover = '',
    this.duration = '',
  });

  /// 详情页地址（取流要再打开它）。
  final String pageUrl;
  final String title;
  final String cover;

  /// 时长文案（如 12:34），站上没有就不带。
  final String duration;
}

/// 在线源详情页解析结果（标题/海报/演员/标签 + 剧照与信息
/// 字段）。剧照只认详情页里专设的剧照区（保守选择器），取不
/// 到就是空——不拿封面或推荐位图片冒充；日期/时长/厂商同理，
/// 页里有才带（2026-11-26 用户令：没有真数据不许编）。
class OnlineDetailInfo {
  const OnlineDetailInfo({
    required this.title,
    this.poster = '',
    this.actresses = const [],
    this.tags = const [],
    this.stills = const [],
    this.date = '',
    this.duration = '',
    this.maker = '',
  });

  final String title;
  final String poster;
  final List<String> actresses;
  final List<String> tags;

  /// 剧照（详情页剧照区的图），没有就是空。
  final List<String> stills;

  /// 发行/上传日期（页里有才带）。
  final String date;

  /// 时长文案（页里有才带）。
  final String duration;

  /// 制作商/片商（页里有才带；PH 无此概念，恒空）。
  final String maker;
}

String _txt(dom.Element? el) {
  if (el == null) return '';
  return el.text.replaceAll(RegExp(r'\s+'), ' ').trim();
}

String _absolutize(String site, String href) {
  if (href.startsWith('http')) return href;
  return '$site${href.startsWith('/') ? '' : '/'}$href';
}

/// 图片地址取值（与合并页 pickImg 同序）：懒加载属性优先，
/// data: 占位图跳过。
String _pickImg(dom.Element? img) {
  if (img == null) return '';
  for (final key in const [
    'data-src',
    'data-original',
    'data-lazy-src',
    'data-echo',
    'data-path',
    'src',
  ]) {
    final value = img.attributes[key] ?? '';
    if (value.isNotEmpty && !value.startsWith('data:')) return value;
  }
  return '';
}

// ---------------------------------------------------------------------------
// PH（cn.pornhub.com）
// ---------------------------------------------------------------------------

const phSite = 'https://cn.pornhub.com';

/// PH 一级页签 = 排序（value 是查询串片段 o=xx）。
const kPhSortTabs = <OnlineTabOption>[
  OnlineTabOption(id: 'hot', name: '热门', value: 'o=ht'),
  OnlineTabOption(id: 'new', name: '最新', value: 'o=mr'),
  OnlineTabOption(id: 'views', name: '最多观看', value: 'o=mv'),
  OnlineTabOption(id: 'rate', name: '最高评分', value: 'o=tr'),
  OnlineTabOption(id: 'week', name: '本周', value: 'o=mv&t=w'),
  OnlineTabOption(id: 'month', name: '本月', value: 'o=mv&t=m'),
  OnlineTabOption(id: 'long', name: '最长', value: 'o=lg'),
];

/// PH 二级页签 = 分类（value 是查询串片段 c=NN，ID 取自站内菜单）。
const kPhGenreCats = <OnlineTabOption>[
  OnlineTabOption(id: 'all', name: '全部', value: ''),
  OnlineTabOption(id: 'jp', name: '日本人', value: 'c=111'),
  OnlineTabOption(id: 'milf', name: '熟女', value: 'c=28'),
  OnlineTabOption(id: 'mom', name: '辣妈', value: 'c=29'),
  OnlineTabOption(id: 'les', name: '女同', value: 'c=27'),
  OnlineTabOption(id: 'anal', name: '爆菊', value: 'c=35'),
  OnlineTabOption(id: '3p', name: '3P', value: 'c=65'),
  OnlineTabOption(id: 'ebony', name: '黑人女', value: 'c=17'),
];

/// PH 列表地址：浏览走 /video（分类 + 排序 + 页码拼查询串），
/// 搜索走 /video/search?search=。
String phListUrl({
  required String sortValue,
  required String catValue,
  required String query,
  required int page,
}) {
  final kw = query.trim();
  if (kw.isNotEmpty) {
    // PH 搜索对大小写不敏感、且服务端会把大写关键词 301 跳到
    // 小写地址（2026-11-27 实测 search=OFJE-712 → 301 →
    // search=ofje-712）：直接用小写发，省一跳重定向——PH 链路
    // 本来就慢，多一跳容易吃满 25 秒取数预算落「搜索失败」。
    final base =
        '$phSite/video/search?search=${Uri.encodeQueryComponent(kw.toLowerCase())}';
    return page > 1 ? '$base&page=$page' : base;
  }
  final qs = <String>[
    if (catValue.isNotEmpty) catValue,
    if (sortValue.isNotEmpty) sortValue,
    if (page > 1) 'page=$page',
  ];
  return '$phSite/video${qs.isEmpty ? '' : '?${qs.join('&')}'}';
}

bool _isPhVideoUrl(String href) => href.contains('view_video.php?viewkey=');

/// PH 列表卡片：带 viewkey 的链接里有缩略图的才算卡（与合并页
/// parseCards 同口径），按详情地址去重。
/// PH 查无此物时的 404 模板页签名：HTTP 404、标题「没发现
/// 页面」、正文全是推荐位（凡人基点 graft，整搬批测试处
/// 置：移植版解析丢了这道判读，现补回并接回 PH 搜索）。
/// 这是「未找到」不是取数失败——判读只认 <title> 签名、只
/// 在 PH 源内用，不动全局 HTTP 口径。
bool phIsNotFoundPage(String htmlText) {
  final match = RegExp(
    r'<title[^>]*>(.*?)</title>',
    dotAll: true,
    caseSensitive: false,
  ).firstMatch(htmlText);
  final title = match?.group(1) ?? '';
  return title.contains('没发现页面') || title.contains('Page Not Found');
}

List<OnlineVideoCard> parsePhCards(String htmlText) {
  final doc = html_parser.parse(htmlText);
  final out = <OnlineVideoCard>[];
  final seen = <String>{};
  for (final a in doc.querySelectorAll('a[href*="view_video.php?viewkey="]')) {
    var href = a.attributes['href'] ?? '';
    if (!_isPhVideoUrl(href)) continue;
    href = _absolutize(phSite, href);
    if (!seen.add(href)) continue;
    final img = a.querySelector('img');
    if (img == null) continue; // 只要带缩略图的卡片链接
    var pic = a.attributes['data-poster'] ?? img.attributes['src'] ?? '';
    if (pic.isEmpty || pic.startsWith('data:')) {
      pic = img.attributes['data-path'] ?? '';
    }
    var duration = '';
    final box = a.parent;
    if (box != null) {
      duration = _txt(box.querySelector('.duration .time, .duration'));
    }
    final title = img.attributes['alt'] ?? a.attributes['title'] ?? '';
    out.add(
      OnlineVideoCard(pageUrl: href, title: title, cover: pic, duration: duration),
    );
  }
  return out;
}

/// PH 详情：og 标题/海报 + 演员（pornstar/model 链接）+ 标签链接。
OnlineDetailInfo parsePhDetail(String htmlText) {
  final doc = html_parser.parse(htmlText);
  String og(String property) =>
      doc.querySelector('meta[property="$property"]')?.attributes['content'] ??
      '';
  var title = og('og:title').replaceAll(
    RegExp(r'\s*-\s*Pornhub[^-]*$', caseSensitive: false),
    '',
  );
  if (title.isEmpty) title = _txt(doc.querySelector('h1'));
  final poster = og('og:image');
  final models = <String>[];
  for (final a in doc.querySelectorAll(
    'a[href*="/pornstar/"], a[href*="/model/"]',
  )) {
    final name = _txt(a);
    if (name.isEmpty || name.length > 24) continue;
    if (!models.contains(name)) models.add(name);
  }
  final tags = <String>[];
  for (final a in doc.querySelectorAll(
    'a[href*="/video?c="], a[href*="/video/search?search="]',
  )) {
    final name = _txt(a);
    if (name.isEmpty || name.length > 16) continue;
    if (!tags.contains(name)) tags.add(name);
  }
  // 剧照：只认专设的剧照容器（.screenshots / #screenshots），
  // 没有这个区就空——推荐位与封面不冒充剧照（2026-11-26 令）。
  final stills = <String>[];
  for (final img in doc.querySelectorAll(
    '.screenshots img, #screenshots img',
  )) {
    final pic = _pickImg(img);
    if (pic.isEmpty || pic == poster) continue;
    if (!stills.contains(pic)) stills.add(pic);
  }
  // 日期：JSON-LD 的 datePublished 优先（页里有才带）。
  var date = '';
  final dm = RegExp(
    r'"datePublished"\s*:\s*"([0-9]{4}-[0-9]{2}-[0-9]{2})',
  ).firstMatch(htmlText);
  if (dm != null) date = dm.group(1)!;
  // 时长：flashvars 的 video_duration（秒）→ 分钟文案。
  var duration = '';
  final vm = RegExp(r'"video_duration"\s*:\s*"?(\d+)').firstMatch(htmlText);
  if (vm != null) {
    final seconds = int.tryParse(vm.group(1)!) ?? 0;
    if (seconds >= 60) {
      duration = '${(seconds / 60).round()} 分钟';
    } else if (seconds > 0) {
      duration = '$seconds 秒';
    }
  }
  return OnlineDetailInfo(
    title: title,
    poster: poster,
    actresses: models.take(6).toList(),
    tags: tags.take(20).toList(),
    stills: stills.take(24).toList(),
    date: date,
    duration: duration,
  );
}

/// PH 取流：详情页 flashvars 里的 mediaDefinitions——quality 是
/// 数组的那条是 master 播放列表，其次取最高画质 m3u8，再退 mp4；
/// flashvars 解不出时全文找 m3u8（与合并页 extractStream 同序）。
String extractPhStream(String raw) {
  if (raw.isEmpty) return '';
  String clean(String u) => u.replaceAll('\\/', '/').replaceAll('&amp;', '&');
  final fvMatch =
      RegExp(
        r'var\s+flashvars_\d+\s*=\s*(\{[\s\S]*?\});\s*\n',
      ).firstMatch(raw) ??
      RegExp(r'var\s+flashvars_\d+\s*=\s*(\{[\s\S]*?\});').firstMatch(raw);
  if (fvMatch != null) {
    try {
      final fv = jsonDecode(fvMatch.group(1)!);
      if (fv is Map) {
        final defs = fv['mediaDefinitions'];
        if (defs is List) {
          var master = '';
          var best = '';
          var bestQ = -1;
          var mp4 = '';
          var mp4Q = -1;
          for (final row in defs) {
            if (row is! Map) continue;
            final urlRaw = row['videoUrl']?.toString() ?? '';
            if (urlRaw.isEmpty) continue;
            final u = clean(urlRaw);
            final quality = row['quality'];
            if (u.contains('.m3u8')) {
              if (quality is List) {
                if (master.isEmpty) master = u;
              } else {
                final q = int.tryParse(quality?.toString() ?? '') ?? 0;
                if (q > bestQ) {
                  bestQ = q;
                  best = u;
                }
              }
            } else if (u.contains('.mp4')) {
              final q = int.tryParse(quality?.toString() ?? '') ?? 0;
              if (q > mp4Q) {
                mp4Q = q;
                mp4 = u;
              }
            }
          }
          if (master.isNotEmpty) return master;
          if (best.isNotEmpty) return best;
          if (mp4.isNotEmpty) return mp4;
        }
      }
    } catch (_) {
      // flashvars 不是规整 JSON 时走下面的全文兜底。
    }
  }
  final un = raw.replaceAll(RegExp(r'\\+/'), '/');
  final m =
      RegExp(
        'https?://[^"\'\\s]+?/master\\.m3u8[^"\'\\s]*',
        caseSensitive: false,
      ).firstMatch(un) ??
      RegExp(
        'https?://[^"\'\\s]+?\\.m3u8[^"\'\\s]*',
        caseSensitive: false,
      ).firstMatch(un);
  return m?.group(0) ?? '';
}

// ---------------------------------------------------------------------------
// 123AV（123av.com）
// ---------------------------------------------------------------------------

const av123Site = 'https://123av.com';

/// 123AV 页签 = 站内栏目路径。
const kAv123Tabs = <OnlineTabOption>[
  OnlineTabOption(id: 'recent', name: '最新', value: '/cn/recent'),
  OnlineTabOption(id: 'hot', name: '热门', value: '/cn/hot'),
  OnlineTabOption(id: 'new', name: '新片', value: '/cn/new'),
  OnlineTabOption(id: 'cen', name: '有码', value: '/cn/censored'),
  OnlineTabOption(id: 'uncen', name: '无码', value: '/cn/uncensored'),
  OnlineTabOption(id: 'leak', name: '无码流出', value: '/cn/uncensored-leaked'),
];

/// 123AV 列表地址：浏览走栏目路径 + page 参数，搜索走 /cn/search?q=。
String av123ListUrl({
  required String path,
  required String query,
  required int page,
}) {
  final kw = query.trim();
  if (kw.isNotEmpty) {
    final base = '$av123Site/cn/search?q=${Uri.encodeQueryComponent(kw)}';
    return page > 1 ? '$base&page=$page' : base;
  }
  var url = '$av123Site$path';
  if (page > 1) url += '${url.contains('?') ? '&' : '?'}page=$page';
  return url;
}

final _av123VideoPath = RegExp(r'/v/[a-z0-9-]+', caseSensitive: false);

/// 123AV 番号：/v/{slug} 的 slug 规整成 ABC-123 形（取不出就回
/// slug 大写），与合并页 codeOf 同口径。
String av123CodeOf(String url) {
  final m = RegExp(
    r'/v/([a-z0-9-]+)',
    caseSensitive: false,
  ).firstMatch(url);
  final slug = m?.group(1) ?? '';
  final mm = RegExp(r'^([a-z]+)-?(\d+)', caseSensitive: false).firstMatch(slug);
  if (mm != null) return '${mm.group(1)}-${mm.group(2)}'.toUpperCase();
  return slug.toUpperCase();
}

/// 123AV 列表卡片：.card/.featured 盒子里的 /v/ 链接（与合并页
/// parseCards 同口径），按详情地址去重；标题取不出时用番号顶。
List<OnlineVideoCard> parseAv123Cards(String htmlText) {
  final doc = html_parser.parse(htmlText);
  final out = <OnlineVideoCard>[];
  final seen = <String>{};
  for (final box in doc.querySelectorAll('.card, .featured')) {
    final a = box.querySelector(
      'a.card__cover[href], a.featured__link[href], a[href*="/v/"]',
    );
    if (a == null) continue;
    var href = (a.attributes['href'] ?? '').split('#').first;
    if (!_av123VideoPath.hasMatch(href)) continue;
    href = _absolutize(av123Site, href);
    if (!seen.add(href)) continue;
    final img = box.querySelector('img.card__img, img.featured__img, img');
    final pic = _pickImg(img);
    final label = box.querySelector('.card__dur, .featured__dur');
    final titleEl = box.querySelector('.featured__title, .card__title, h2, h3');
    var title = _txt(titleEl);
    if (title.isEmpty) title = a.attributes['title'] ?? '';
    if (title.isEmpty) title = img?.attributes['alt'] ?? '';
    if (title.isEmpty) title = av123CodeOf(href);
    out.add(
      OnlineVideoCard(
        pageUrl: href,
        title: title,
        cover: pic,
        duration: _txt(label),
      ),
    );
  }
  return out;
}

/// 123AV 详情：h1 标题、海报（播放器 poster 参数优先，其次站内
/// 图床图片）、演员（/actresses/ 链接）、标签（/genres/、/tag/）。
OnlineDetailInfo parseAv123Detail(String htmlText) {
  final doc = html_parser.parse(htmlText);
  var title = _txt(doc.querySelector('h1'));
  if (title.isEmpty) title = _txt(doc.querySelector('.watch__title'));
  var poster = '';
  final pm = RegExp(r'poster=([^"&\\]+)').firstMatch(htmlText);
  if (pm != null) {
    final rawPoster = pm.group(1)!;
    try {
      poster = Uri.decodeComponent(rawPoster);
    } catch (_) {
      poster = rawPoster;
    }
  }
  if (poster.isEmpty) {
    poster =
        doc.querySelector('img[src*="icdn.123av"]')?.attributes['src'] ?? '';
  }
  final models = <String>[];
  for (final a in doc.querySelectorAll('a[href*="/actresses/"]')) {
    final href = a.attributes['href'] ?? '';
    if (!RegExp(r'/actresses/[^/]').hasMatch(href)) continue;
    final name = _txt(a);
    if (name.isEmpty) continue;
    if (!models.contains(name)) models.add(name);
  }
  final tags = <String>[];
  for (final a in doc.querySelectorAll(
    'a[href*="/genres/"], a[href*="/tag/"]',
  )) {
    final href = a.attributes['href'] ?? '';
    if (!RegExp(r'/(genres|tag)/[^/]').hasMatch(href)) continue;
    final name = _txt(a);
    if (name.isEmpty || name.length > 16) continue;
    if (!tags.contains(name)) tags.add(name);
  }
  // 剧照：只认预览图区（preview-images / sample-images 等专设
  // 容器），没有就空——封面不冒充剧照（2026-11-26 令）。本机
  // 出口未恢复、未经真页验证；取不到时详情页整区不显示。
  final stills = <String>[];
  for (final img in doc.querySelectorAll(
    '.preview-images img, .sample-images img, .previews img, .preview img',
  )) {
    final pic = _pickImg(img);
    if (pic.isEmpty || pic == poster) continue;
    if (!stills.contains(pic)) stills.add(pic);
  }
  // 信息字段：详情页正文里的标签行（中英标签都认），
  // 页里没有就空、不编。
  final bodyText = _txt(doc.querySelector('body'));
  String after(List<String> labels, String pattern) {
    for (final label in labels) {
      final m = RegExp('$label\\s*[:：]\\s*($pattern)').firstMatch(bodyText);
      if (m != null) return m.group(1)!.trim();
    }
    return '';
  }

  final date = after(
    ['发布日期', '发行日期', 'Release Date', 'Released'],
    r'[0-9]{4}-[0-9]{2}-[0-9]{2}',
  );
  final duration = after(
    ['长度', '时长', 'Duration'],
    r'[0-9]+\s*分钟|[0-9]+\s*min',
  );
  final maker = after(
    ['制作商', '片商', 'Maker', 'Studio'],
    r'[^\s，,、]{2,30}',
  );
  return OnlineDetailInfo(
    title: title,
    poster: poster,
    actresses: models.take(8).toList(),
    tags: tags.take(20).toList(),
    stills: stills.take(24).toList(),
    date: date,
    duration: duration,
    maker: maker,
  );
}

/// JS 单引号字符串解转义（123AV 内联 player 数据用）：反
/// 斜杠 + 任意字符 → 该字符本身，\uXXXX → 对应码点。解完
/// 的文本是标准 JSON，再走 jsonDecode（2026-11-26 出口补
/// 验批实拉样本验证过此解法）。
String av123JsUnescape(String input) {
  final out = StringBuffer();
  var i = 0;
  while (i < input.length) {
    final ch = input[i];
    if (ch == '\\' && i + 1 < input.length) {
      final next = input[i + 1];
      if (next == 'u' && i + 5 < input.length) {
        final hex = input.substring(i + 2, i + 6);
        final code = int.tryParse(hex, radix: 16);
        if (code != null &&
            RegExp(r'^[0-9a-fA-F]{4}$').hasMatch(hex)) {
          out.writeCharCode(code);
          i += 6;
          continue;
        }
      }
      out.write(next);
      i += 2;
      continue;
    }
    out.write(ch);
    i++;
  }
  return out.toString();
}

/// 123AV 集数列表：集数/取址数据不在 iframe 里，在详情页
/// 内联脚本 `player(JSON.parse('…转义JSON…'), 标题id, 番号,
/// …)` 的第一个参数里（2026-11-26 出口补验批全链实证：
/// 主列表 200 → 变体 4819 分片约 4.0 小时全长 → 首分片
/// Range 206、首字节 0x47）。先解转义再解析 JSON；数组本
/// 体或 {episodes:[...]} 都认。每集带 number/name/url，
/// url 是嵌入页地址（域名会轮换——实证时已由 javplayer
/// 轮换成 sadie-shop.site——绝不写死、从这里现读）。
List<({int number, String name, String url})> av123EpisodesOf(String raw) {
  if (raw.isEmpty) return const [];
  const marker = "player(JSON.parse('";
  final start = raw.indexOf(marker);
  if (start < 0) return const [];
  final contentStart = start + marker.length;
  var end = raw.indexOf("'),", contentStart);
  if (end < 0) end = raw.indexOf("')", contentStart);
  if (end < 0) return const [];
  try {
    final decoded = jsonDecode(
      av123JsUnescape(raw.substring(contentStart, end)),
    );
    final List<dynamic> rows;
    if (decoded is List) {
      rows = decoded;
    } else if (decoded is Map && decoded['episodes'] is List) {
      rows = decoded['episodes'] as List;
    } else {
      return const [];
    }
    final episodes = <({int number, String name, String url})>[];
    for (final row in rows) {
      if (row is! Map) continue;
      final url = (row['url'] ?? '').toString().trim();
      if (url.isEmpty) continue;
      episodes.add((
        number: row['number'] is num
            ? (row['number'] as num).toInt()
            : int.tryParse((row['number'] ?? '').toString()) ??
                  episodes.length + 1,
        name: (row['name'] ?? '').toString(),
        url: url.replaceAll('&amp;', '&'),
      ));
    }
    return episodes;
  } catch (_) {
    return const [];
  }
}

/// 123AV 播放器嵌入地址：内联 player JSON 第一集的 url
/// （主路，域名现读不写死）；抠不到再退任意域名的 /e/{id}
/// 地址正则（容忍反斜杠转义、连同查询串一起取——取流接口
/// 要原样转发这些参数）。
String av123EmbedOf(String raw) {
  if (raw.isEmpty) return '';
  final episodes = av123EpisodesOf(raw);
  if (episodes.isNotEmpty) return episodes.first.url;
  final m = RegExp(
    r'https?:[\\/]+[a-z0-9.-]+[\\/]+e[\\/]+[A-Za-z0-9_-]+(?:\?[^"'
    r"'\s\\<>]*)?",
    caseSensitive: false,
  ).firstMatch(raw);
  if (m != null) {
    return m.group(0)!.replaceAll('\\', '').replaceAll('&amp;', '&');
  }
  return '';
}

/// 嵌入取流接口：id 取自 /e/{id}，接口 = 嵌入源 +
/// '/stream?' + 原查询串 + '&id=' + id（嵌入页 JS 包写明
/// 的取流方式，补验批实证回 JSON 取 media.stream）。不要
/// 再找播放器 iframe。嵌入地址不是 /e/ 形时回 null。
({String apiUrl, String origin})? av123StreamRequest(String embed) {
  final m = RegExp(
    r'^(https?://[^/]+)/e/([A-Za-z0-9_-]+)',
    caseSensitive: false,
  ).firstMatch(embed);
  if (m == null) return null;
  final origin = m.group(1)!;
  final id = m.group(2)!;
  var qs = '';
  final qi = embed.indexOf('?');
  if (qi >= 0) qs = embed.substring(qi + 1);
  final api =
      '$origin/stream?${qs.isNotEmpty ? '$qs&' : ''}id=${Uri.encodeQueryComponent(id)}';
  return (apiUrl: api, origin: origin);
}

/// 页面是不是人机校验/盾页（CF 挑战页特征词）：是盾页时按
/// 「查询失败」如实回状态，不按「未找到」糊弄（AvPlay 对
/// MissAV/Jable 撞盾也是转挑战页处理，我们纯 HTTP 拿不到
/// 就如实标失败，播放层另有壳级嗅探兜底）。
bool actressPageLooksChallenged(String html) {
  if (html.isEmpty) return false;
  final lower = html.toLowerCase();
  return lower.contains('just a moment') ||
      lower.contains('challenges.cloudflare.com') ||
      lower.contains('cf-challenge') ||
      lower.contains('attention required') ||
      lower.contains('checking your browser');
}

// AV01（www.av01.media）：以下函数照 AvPlay 反编译的
// Av01Parser / Av01UrlUtils 逐条移植（API_MAP 第 4 节）。

const av01Site = 'https://www.av01.media';

/// AV01 语言路径段：AvPlay 按界面语言取 cn/tw/en，我们固定
/// cn（简体）。
const av01LangSegment = 'cn';

/// slug 规整（toAv01Slug）：去首尾空 → 小写 → 空白/下划线
/// 串换 '-' → 连 '-' 合并 → 去首尾 '-'。
String av01SlugForm(String value) {
  var out = value.trim().toLowerCase();
  out = out.replaceAll(RegExp(r'[\s_]+'), '-');
  out = out.replaceAll(RegExp(r'-+'), '-');
  out = out.replaceAll(RegExp(r'^-+|-+$'), '');
  return out;
}

/// 番号归一（normalizeAv01Code）：小写后只留字母数字。
String av01NormalizeCode(String value) => value
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9]'), '');

/// 从 AV01 地址里取视频 id：路径段里 'video' 段的下一段是
/// 数字才认（extractAv01VideoId）。
int? av01VideoIdOf(String url) {
  final clean = url.split('?').first.split('#').first;
  final segments = clean.split('/');
  for (var i = 0; i + 1 < segments.length; i++) {
    if (segments[i].toLowerCase() == 'video') {
      return int.tryParse(segments[i + 1]);
    }
  }
  return null;
}

/// 从 AV01 地址里取 slug：最后一个路径段（extractAv01Slug）。
String av01SlugOf(String url) {
  var clean = url.split('?').first.split('#').first;
  while (clean.endsWith('/')) {
    clean = clean.substring(0, clean.length - 1);
  }
  final idx = clean.lastIndexOf('/');
  return idx >= 0 ? clean.substring(idx + 1) : clean;
}

/// 候选是否命中番号（isAv01CandidateMatch）：slug 规整后相
/// 等，或候选 slug 以「番号 slug + '-'」开头（带后缀的版本
/// 也算同一部）。
bool av01CandidateMatches(String code, String slug) {
  final target = av01SlugForm(code);
  final candidate = av01SlugForm(slug);
  if (target.isEmpty || candidate.isEmpty) return false;
  return candidate == target || candidate.startsWith('$target-');
}

/// AV01 搜索页地址（av01SearchPageUrl）。注意：搜索页是纯
/// JS 应用壳，纯 HTTP 抓回来没有任何 /video/ 链接（2026-11-28
/// 实拉 7KB 壳页实证），搜索必须走下面的接口路，此地址只留
/// 作对照。
String av01SearchUrl(String code) =>
    '$av01Site/$av01LangSegment/search?q=${Uri.encodeQueryComponent(code.trim())}';

/// AV01 搜索接口地址（av01SearchApiUrl，AvPlay 的
/// searchVersions 走 postApiResponse 的同一条）：POST
/// {站根}/api/v1/videos/search?lang=cn&include_facets=true。
/// 2026-11-28 本机实拉 SNOS-444 回 200、56KB，首条命中
/// id 219798、dvd_id 与番号逐字对上；GET 同址回 400，不通。
String av01SearchApiUrl() =>
    '$av01Site/api/v1/videos/search?lang=$av01LangSegment&include_facets=true';

/// AV01 搜索接口请求体（Av01SearchRequest{query, pagination
/// {page, limit}} 的 JSON 形）。
Map<String, dynamic> av01SearchRequestBody(String code, {int limit = 10}) => {
  'query': code.trim(),
  'pagination': {'page': 1, 'limit': limit},
};

/// AV01 详情页地址（av01DetailUrl）：{站根}/{lang}/video/
/// {id}/{dvd_id 的 slug 形}。
String av01DetailUrl(int videoId, String dvdId) =>
    '$av01Site/$av01LangSegment/video/$videoId/${av01SlugForm(dvdId)}';

/// AV01 主清单地址（AvPlay 的 isAv01MasterManifestFor 认的
/// 规范形）：{站根}/api/v1/videos/{id}/manifest/master.m3u8。
/// 2026-11-28 本机实拉 id 219798 回 200、452B 真 HLS 主清单
/// （多档 variant），www 域名上不吃 CDN 凭证 token。
String av01ManifestUrl(int videoId) =>
    '$av01Site/api/v1/videos/$videoId/manifest/master.m3u8';

/// AV01 搜索接口回包解析：{"videos":[{id, dvd_id, title,
/// seo_titles:{cn}, title_translations:{cn}, …}]}。只留
/// dvd_id 命中番号的候选（[av01CandidateMatches] 口径），
/// 按 id 去重，最多 8 条；回包不是这个形状回空表（接口异
/// 常由调用方按失败处理，不在这里吞）。
List<OnlineVideoCard> parseAv01ApiSearchCards(String text, String code) {
  if (text.trim().isEmpty) return const [];
  final decoded = jsonDecode(text);
  if (decoded is! Map) return const [];
  final videos = decoded['videos'];
  if (videos is! List) return const [];
  final seen = <int>{};
  final cards = <OnlineVideoCard>[];
  for (final raw in videos) {
    if (raw is! Map) continue;
    final id = raw['id'];
    final dvdId = (raw['dvd_id'] ?? '').toString().trim();
    if (id is! num || dvdId.isEmpty) continue;
    if (!av01CandidateMatches(code, dvdId)) continue;
    if (!seen.add(id.toInt())) continue;
    final seo = raw['seo_titles'];
    final translations = raw['title_translations'];
    var title = '';
    if (seo is Map && (seo['cn'] ?? '').toString().trim().isNotEmpty) {
      title = seo['cn'].toString().trim();
    } else if (translations is Map &&
        (translations['cn'] ?? '').toString().trim().isNotEmpty) {
      title = translations['cn'].toString().trim();
    } else {
      title = (raw['title'] ?? '').toString().trim();
    }
    cards.add(
      OnlineVideoCard(
        pageUrl: av01DetailUrl(id.toInt(), dvdId),
        title: title.isEmpty ? dvdId : title,
      ),
    );
    if (cards.length >= 8) break;
  }
  return cards;
}

/// AV01 地理接口地址（av01GeoApiUrl）：GET 回
/// {token_v2, expires, ip, ttl, country}，凭证流的第一步。
String av01GeoUrl() => '$av01Site/edge/geo.js?json';

/// AV01 搜索页解析（parseSearchVersionsFromHtml）：扫
/// a[href*=/video/]，地址补绝对、取得到视频 id、slug 命中
/// 番号才留；按详情页地址去重，最多 8 条。
List<OnlineVideoCard> parseAv01SearchCards(String html, String code) {
  if (html.isEmpty) return const [];
  final doc = html_parser.parse(html);
  final seen = <String>{};
  final cards = <OnlineVideoCard>[];
  for (final a in doc.querySelectorAll('a[href*="/video/"]')) {
    final href = (a.attributes['href'] ?? '').trim();
    if (href.isEmpty) continue;
    final absolute = _absolutize(av01Site, href);
    if (av01VideoIdOf(absolute) == null) continue;
    final slug = av01SlugOf(absolute);
    if (!av01CandidateMatches(code, slug)) continue;
    if (!seen.add(absolute)) continue;
    cards.add(OnlineVideoCard(pageUrl: absolute, title: slug));
    if (cards.length >= 8) break;
  }
  return cards;
}

/// 是不是这部片的主清单（isAv01MasterManifestFor）：地址
/// （去 # 后）以 {站根}/api/v1/videos/{id}/manifest/
/// master.m3u8 开头、且去查询串后路径与之全等。
bool av01IsMasterManifest(String url, int videoId) {
  final expected = '$av01Site/api/v1/videos/$videoId/manifest/master.m3u8';
  final noFragment = url.split('#').first;
  if (!noFragment.toLowerCase().startsWith(expected.toLowerCase())) {
    return false;
  }
  return noFragment.split('?').first.toLowerCase() ==
      expected.toLowerCase();
}

/// AV01 详情页校验 + 取主清单（validateDetailPage）：期望
/// id/slug 从详情页地址取；页里 canonical 的 id/slug 必须
/// 一致、h1 归一后必须以 slug 归一开头，三关全过后取第一
/// 条命中主清单规则的 source[src]（补绝对）。任一关不过
/// 回 null（AvPlay 回 Pending，我们按未找到处理）。
({String title, String manifest})? parseAv01DetailManifest(
  String html,
  String pageUrl,
) {
  final videoId = av01VideoIdOf(pageUrl);
  if (videoId == null) return null;
  final slug = av01SlugOf(pageUrl);
  if (html.trim().isEmpty) return null;
  final doc = html_parser.parse(html);
  final canonical =
      doc.querySelector('link[rel="canonical"]')?.attributes['href'] ?? '';
  if (canonical.trim().isEmpty) return null;
  if (av01VideoIdOf(canonical) != videoId) return null;
  if (av01SlugOf(canonical).toLowerCase() != slug.toLowerCase()) {
    return null;
  }
  final h1 = doc.querySelector('h1')?.text.trim() ?? '';
  if (h1.isEmpty ||
      !av01NormalizeCode(h1).startsWith(av01NormalizeCode(slug))) {
    return null;
  }
  for (final source in doc.querySelectorAll('source[src]')) {
    final src = (source.attributes['src'] ?? '').trim();
    if (src.isEmpty) continue;
    final absolute = _absolutize(av01Site, src);
    if (av01IsMasterManifest(absolute, videoId)) {
      return (title: h1, manifest: absolute);
    }
  }
  return null;
}

// Jable（jable.tv）：照 AvPlay 反编译的 JableParser 移植。

const jableSite = 'https://jable.tv';

/// Jable 番号规整：去空、'_' 换 '-'、大写（discover 用它
/// 拼搜索页地址，search 用它比 slug）。
String jableCodeForm(String code) =>
    code.trim().replaceAll('_', '-').toUpperCase();

/// Jable 搜索页地址：https://jable.tv/search/{番号}/。
String jableSearchUrl(String code) =>
    '$jableSite/search/${jableCodeForm(code)}/';

/// 从 Jable 地址里取 /videos/{slug} 的 slug。
String jableSlugOf(String url) {
  final m = RegExp(
    r'/videos/([a-z0-9-]+)',
    caseSensitive: false,
  ).firstMatch(url);
  return m?.group(1) ?? '';
}

/// Jable 搜索页解析（JableParser.search）：扫
/// a[href*=/videos/]，slug 与番号规整后**相等**才认（不认
/// 前缀近似），详情页地址统一拼
/// https://jable.tv/videos/{slug小写}/；按地址去重。
List<OnlineVideoCard> parseJableSearchCards(String html, String code) {
  if (html.isEmpty) return const [];
  final target = jableCodeForm(code);
  if (target.isEmpty) return const [];
  final doc = html_parser.parse(html);
  final seen = <String>{};
  final cards = <OnlineVideoCard>[];
  for (final a in doc.querySelectorAll('a[href*="/videos/"]')) {
    final href = (a.attributes['href'] ?? '').trim();
    if (href.isEmpty) continue;
    final slug = jableSlugOf(href);
    if (slug.isEmpty || slug.toUpperCase() != target) continue;
    final pageUrl = '$jableSite/videos/${slug.toLowerCase()}/';
    if (!seen.add(pageUrl)) continue;
    cards.add(OnlineVideoCard(pageUrl: pageUrl, title: slug.toUpperCase()));
  }
  return cards;
}

/// Jable 详情页取流（JableParser.extractHlsUrl）：先把
/// `\/` 还原成 `/`，再正则取 hlsUrl = 'https://….m3u8'；
/// 只认 https 且路径以 .m3u8 结尾。
String extractJableHls(String html) {
  if (html.isEmpty) return '';
  final unescaped = html.replaceAll(r'\/', '/');
  final m = RegExp(
    r"""hlsUrl\s*=\s*['"](https://[^'"\s<>]+\.m3u8(?:\?[^'"\s<>]*)?)['"]""",
    caseSensitive: false,
  ).firstMatch(unescaped);
  if (m == null) return '';
  final url = m.group(1)!;
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'https') return '';
  if (!uri.path.toLowerCase().endsWith('.m3u8')) return '';
  return url;
}

/// 取流接口回包里取播放地址：真回包是 JSON
/// {"status":"ok","media":{"stream":"…m3u8","vtt":"…"}}，
/// 先按 JSON 取 media.stream（其次顶层 stream/file）；解不
/// 出再退正则：stream 字段优先，其次 file/url/src/hls，
/// 再退全文第一个 m3u8。
String extractAv123Stream(String text) {
  if (text.isEmpty) return '';
  try {
    final decoded = jsonDecode(text);
    if (decoded is Map) {
      final media = decoded['media'];
      if (media is Map) {
        final stream = (media['stream'] ?? '').toString();
        if (stream.isNotEmpty) return stream;
      }
      for (final key in const ['stream', 'file']) {
        final value = (decoded[key] ?? '').toString();
        if (value.isNotEmpty) return value;
      }
      return '';
    }
  } catch (_) {
    // 非 JSON 回包走下面的正则兜底。
  }
  final un = text.replaceAll(RegExp(r'\\+/'), '/');
  final m =
      RegExp(r'"stream"\s*:\s*"(https?:[^"]+)"', caseSensitive: false)
          .firstMatch(un) ??
      RegExp(
        r'"(?:file|url|src|hls)"\s*:\s*"(https?:[^"]+)"',
        caseSensitive: false,
      ).firstMatch(un) ??
      RegExp(
        'https?://[^"\'\\s]+\\.m3u8[^"\'\\s]*',
        caseSensitive: false,
      ).firstMatch(un);
  if (m == null) return '';
  return m.groupCount >= 1 && m.group(1) != null ? m.group(1)! : m.group(0)!;
}
