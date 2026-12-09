import 'dart:convert';

import 'actress_adapter_http.dart';
import 'actress_adapter_repository.dart';
import 'actress_av18_source.dart';
import 'actress_models.dart'
    show
        actressCanonicalCode,
        actressCodeAlnumKey,
        avCodeKeysOverlap,
        avCodesMatch;
import 'actress_online_parse.dart';

/// 演员库在线源（123AV / PH）的取数服务：Dart 直连站点页面，
/// 解析在 actress_online_parse.dart（与原合并网页两站适配器
/// 同口径），播放走 App 既有播放器链——点卡时现取播放地址，
/// 组装成 direct 直链集交给 pushPlayer（见 actress_online_view）。
///
/// 取数函数可注入（[ActressOnlineFetch]），测试/预览用假取数，
/// 不碰真网络；生产默认走 [ContentHttp]（应用内既有内容取数
/// 客户端，带全局网络档案/DNS 设置）。

/// 在线源取数函数：给地址与请求头，回网页文本；失败抛
/// [AppFailure]（文案已是中文人话，界面直接用）。
typedef ActressOnlineFetch =
    Future<String> Function(String url, Map<String, String> headers);

/// 在线源 JSON POST 取数函数（AV01 搜索接口用）：给地址、
/// 请求头与 JSON 体，回响应文本；失败抛 [AppFailure]。
typedef ActressOnlinePostJsonFetch =
    Future<String> Function(
      String url,
      Map<String, String> headers,
      Map<String, dynamic> body,
    );

/// 在线源统一 UA：与合并页取数口径一致的桌面 Chrome。
const actressOnlineUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
    'AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/122.0.0.0 Safari/537.36';

/// 默认取数客户端：包一层 [ContentHttp]，超时放宽到 25 秒
/// （两站页面较大，机房/移动网络慢时 10 秒容易误杀）。
class ActressOnlineClient {
  ActressOnlineClient([ContentHttp? http]) : _http = http ?? ContentHttp();

  final ContentHttp _http;

  Future<String> get(String url, Map<String, String> headers) =>
      _http.get(url, headers: headers, timeout: const Duration(seconds: 25));

  /// JSON POST（AV01 搜索接口）：超时同 get 放宽到 25 秒
  /// （该接口经本机出口实测约 15–20 秒才回）。
  Future<String> postJson(
    String url,
    Map<String, String> headers,
    Map<String, dynamic> body,
  ) => _http.postJson(
    url,
    body,
    headers: headers,
    timeout: const Duration(seconds: 25),
  );
}

/// 一次取流的结果：最终播放地址 + 播放请求头 + 详情信息。
class ActressOnlinePlay {
  const ActressOnlinePlay({
    required this.streamUrl,
    required this.headers,
    required this.detail,
  });

  final String streamUrl;

  /// 播放请求头（UA + Referer），经播放器的 direct 集透传
  /// （见 playback_loader 的 direct 分支）。
  final Map<String, String> headers;

  final OnlineDetailInfo detail;
}

/// 在线源定义：界面只认这套接口（页签、列表、取流）。
abstract class ActressOnlineSource {
  const ActressOnlineSource();

  /// 源 id（同时作 Drama.source）。
  String get id;

  /// 源切换条上的名字。
  String get label;

  /// 站点根地址。
  String get site;

  /// 一级页签：PH 是排序，123AV 是栏目。
  List<OnlineTabOption> get primaryTabs;

  /// 二级页签：只有 PH 有（分类）；123AV 为空。
  List<OnlineTabOption> get secondaryTabs;

  String get defaultPrimaryId;
  String get defaultSecondaryId;

  /// 懒查询：true 的源在线路区里默认不自动查、点「点击查
  /// 询」才查（重源/有盾源用，AvPlay 同口径）。
  bool get lazySearch => false;

  /// 页面请求头（列表/详情共用）。
  Map<String, String> get pageHeaders => {
    'User-Agent': actressOnlineUserAgent,
    'Referer': '$site/',
  };

  OnlineTabOption _pick(List<OnlineTabOption> tabs, String id) =>
      actressPickTab(tabs, id);

  /// 取一页卡片。[query] 非空时走搜索（页签不参与拼址，与站方
  /// 搜索口径一致）。取不到/解析为空回空列表，失败抛 AppFailure。
  /// [postJsonFetch] 只给需要 JSON POST 的源用（AV01 搜索
  /// 接口），不传时该源回落原网页路。
  Future<List<OnlineVideoCard>> fetchCards({
    required String primaryId,
    required String secondaryId,
    required String query,
    required int page,
    required ActressOnlineFetch fetch,
    ActressOnlinePostJsonFetch? postJsonFetch,
  });

  /// 点卡取流：打开详情页解析出播放地址；取不到抛 AppFailure。
  Future<ActressOnlinePlay> resolvePlay(
    OnlineVideoCard card, {
    required ActressOnlineFetch fetch,
  });

  /// 只拉详情页信息（剧照/演员/字段回填用，不取流）：作品
  /// 详情页开页后台调用；拉不到回 null，不抛。缺省实现回
  /// null（凡人基点符号恢复，2026-11-30 整搬批切片 3 graft：
  /// PH / 123AV 有各自覆写，AV01 / Jable / 18AV 走缺省）。
  Future<OnlineDetailInfo?> fetchInfo(
    OnlineVideoCard card, {
    required ActressOnlineFetch fetch,
  }) async => null;
}

/// PH（cn.pornhub.com）：一级排序 + 二级分类，详情页 flashvars
/// 里带 mediaDefinitions 签名 m3u8。
class PhActressSource extends ActressOnlineSource {
  const PhActressSource();

  @override
  String get id => 'ph';

  @override
  String get label => 'PH';

  @override
  String get site => phSite;

  @override
  List<OnlineTabOption> get primaryTabs => kPhSortTabs;

  @override
  List<OnlineTabOption> get secondaryTabs => kPhGenreCats;

  @override
  String get defaultPrimaryId => 'hot';

  @override
  String get defaultSecondaryId => 'all';

  @override
  Future<List<OnlineVideoCard>> fetchCards({
    required String primaryId,
    required String secondaryId,
    required String query,
    required int page,
    required ActressOnlineFetch fetch,
    ActressOnlinePostJsonFetch? postJsonFetch,
  }) async {
    final url = phListUrl(
      sortValue: _pick(primaryTabs, primaryId).value,
      catValue: _pick(secondaryTabs, secondaryId).value,
      query: query,
      page: page,
    );
    final String html;
    try {
      html = await fetch(url, pageHeaders);
    } on AppFailure catch (error) {
      // PH 对「查无此物」的番号回 404 模板页（2026-11-28 本机
      // 实拉实证：search=snos-444 回 404「没发现页面」、正文
      // 只有推荐位；search=japanese 回 200 正常结果）。搜索
      // 404 是站方在说「没有」，不是取数失败——按未找到回空
      // 表，不许标成搜索失败。浏览（无 query）的 404 照旧抛。
      if (query.trim().isNotEmpty && error.message.contains('404')) {
        return const [];
      }
      rethrow;
    }
    // PH 搜索查无此物回 404 模板页（正文全是推荐位）：判
    // 「未找到」回空表，不把推荐位冒充搜索结果。只在搜索
    // （query 非空）时判、只在 PH 源内判；浏览照旧解析。
    if (query.trim().isNotEmpty && phIsNotFoundPage(html)) {
      return const [];
    }
    return parsePhCards(html);
  }

  @override
  Future<ActressOnlinePlay> resolvePlay(
    OnlineVideoCard card, {
    required ActressOnlineFetch fetch,
  }) async {
    final html = await fetch(card.pageUrl, pageHeaders);
    final detail = parsePhDetail(html);
    final stream = extractPhStream(html);
    if (stream.isEmpty) {
      throw AppFailure('这个视频暂时取不到播放地址');
    }
    return ActressOnlinePlay(
      streamUrl: stream,
      headers: {
        'User-Agent': actressOnlineUserAgent,
        'Referer': '$site/',
      },
      detail: detail,
    );
  }

  @override
  Future<OnlineDetailInfo?> fetchInfo(
    OnlineVideoCard card, {
    required ActressOnlineFetch fetch,
  }) async {
    final html = await fetch(card.pageUrl, pageHeaders);
    if (html.isEmpty) return null;
    return parsePhDetail(html);
  }
}

/// 123AV（123av.com）：一级栏目页签；取址走详情页内联
/// player(JSON.parse(…)) 的集数 JSON（嵌入域名现读不写
/// 死），再走嵌入源 /stream 接口换 m3u8（2026-11-26 出口
/// 补验批全链实证）。
class Av123ActressSource extends ActressOnlineSource {
  const Av123ActressSource();

  @override
  String get id => 'av123';

  @override
  String get label => '123AV';

  @override
  String get site => av123Site;

  @override
  List<OnlineTabOption> get primaryTabs => kAv123Tabs;

  @override
  List<OnlineTabOption> get secondaryTabs => const [];

  @override
  String get defaultPrimaryId => 'recent';

  @override
  String get defaultSecondaryId => '';

  @override
  Future<List<OnlineVideoCard>> fetchCards({
    required String primaryId,
    required String secondaryId,
    required String query,
    required int page,
    required ActressOnlineFetch fetch,
    ActressOnlinePostJsonFetch? postJsonFetch,
  }) async {
    final url = av123ListUrl(
      path: _pick(primaryTabs, primaryId).value,
      query: query,
      page: page,
    );
    final html = await fetch(url, pageHeaders);
    return parseAv123Cards(html);
  }

  @override
  Future<ActressOnlinePlay> resolvePlay(
    OnlineVideoCard card, {
    required ActressOnlineFetch fetch,
  }) async {
    final html = await fetch(card.pageUrl, pageHeaders);
    final detail = parseAv123Detail(html);
    final embed = av123EmbedOf(html);
    if (embed.isEmpty) {
      throw AppFailure('这个视频暂时取不到播放地址');
    }
    final request = av123StreamRequest(embed);
    if (request == null) {
      // 嵌入地址不是 /e/ 形：本身就是媒体地址才直接用。
      if (embed.contains('.m3u8') || embed.contains('.mp4')) {
        return ActressOnlinePlay(
          streamUrl: embed,
          headers: {
            'User-Agent': actressOnlineUserAgent,
            'Referer': '$site/',
          },
          detail: detail,
        );
      }
      throw AppFailure('这个视频暂时取不到播放地址');
    }
    // 取流请求头 Referer 用嵌入页地址（补验批实证口径）；
    // 播放地址的 Referer 同用嵌入页地址。
    final text = await fetch(request.apiUrl, {
      'User-Agent': actressOnlineUserAgent,
      'Referer': embed,
    });
    final stream = extractAv123Stream(text);
    if (stream.isEmpty) {
      throw AppFailure('这个视频暂时取不到播放地址');
    }
    return ActressOnlinePlay(
      streamUrl: stream,
      headers: {
        'User-Agent': actressOnlineUserAgent,
        'Referer': embed,
      },
      detail: detail,
    );
  }

  @override
  Future<OnlineDetailInfo?> fetchInfo(
    OnlineVideoCard card, {
    required ActressOnlineFetch fetch,
  }) async {
    final html = await fetch(card.pageUrl, pageHeaders);
    if (html.isEmpty) return null;
    return parseAv123Detail(html);
  }
}

/// AV01（www.av01.media）：2026-11-26 六源扩线新写 Dart
/// 源，照 AvPlay 反编译的 Av01Parser/Av01UrlUtils 落。
/// 2026-11-28 补接：搜索改走 AvPlay 的接口路（POST
/// /api/v1/videos/search，见 [av01SearchApiUrl]）——原搜
/// 索页扫 /video/{id}/{slug} 的网页路抓到的是纯 JS 应用
/// 壳、零链接，结构性搜不到；取流先按主清单规范地址
/// （/api/v1/videos/{id}/manifest/master.m3u8）直验是清
/// 单才用，验不过退详情页三关校验（canonical 的 id/slug
/// 一致、h1 归一以 slug 开头）后取 <source src> 的主清单。
/// 凭证流：取流前先走一遍地理接口 getGeoData（带 ttl 缓
/// 存，失败不挡取流）——AvPlay 的第二步 requestCdnAccess
/// 向服务端换 access_token、播放时只给 customers.iw01.xyz
/// 域名的请求加 access_token 查询参；详情页渲染出的主清
/// 单在 www.av01.media 域名上、不吃这个 token。换凭证的
/// 接口地址在反编译里没还原出来（jadx 对 Av01Service 该
/// 方法解码失败），不编造端点，卡点记在
/// REPORT_actress_online6.md。
class Av01ActressSource extends ActressOnlineSource {
  const Av01ActressSource();

  @override
  String get id => 'av01';

  @override
  String get label => 'AV01';

  @override
  String get site => av01Site;

  @override
  List<OnlineTabOption> get primaryTabs =>
      const [OnlineTabOption(id: 'search', name: '搜索', value: '')];

  @override
  List<OnlineTabOption> get secondaryTabs => const [];

  @override
  String get defaultPrimaryId => 'search';

  @override
  String get defaultSecondaryId => '';

  /// 地理缓存（getGeoData，照 Av01Service 的 cachedGeo +
  /// ttl 口径）：（拉取时刻、ttl 秒）。
  static (DateTime, int)? _geoCache;

  Future<void> _warmGeo(ActressOnlineFetch fetch) async {
    final cached = _geoCache;
    if (cached != null &&
        DateTime.now().difference(cached.$1).inSeconds < cached.$2) {
      return;
    }
    try {
      final text = await fetch(av01GeoUrl(), pageHeaders);
      final decoded = jsonDecode(text);
      var ttl = 300;
      if (decoded is Map && decoded['ttl'] is num) {
        ttl = (decoded['ttl'] as num).toInt();
      }
      _geoCache = (DateTime.now(), ttl);
    } catch (_) {
      // 地理只是凭证流的前置，拉不到不挡页面路径取流。
    }
  }

  @override
  Future<List<OnlineVideoCard>> fetchCards({
    required String primaryId,
    required String secondaryId,
    required String query,
    required int page,
    required ActressOnlineFetch fetch,
    ActressOnlinePostJsonFetch? postJsonFetch,
  }) async {
    final code = query.trim();
    if (code.isEmpty) return const [];
    // 搜索走接口路（2026-11-28 补接，AvPlay searchVersions
    // 同路）：POST /api/v1/videos/search 回 JSON，dvd_id 命
    // 中番号才认。原来的搜索页是纯 JS 应用壳、纯 HTTP 抓回
    // 零个 /video/ 链接，结构性搜不到任何东西（真机上就是
    // 「AV01 搜索失败/未找到」的根）。没给 postJsonFetch 的
    // 调用方（旧测试/预览）才回落网页路。
    if (postJsonFetch != null) {
      final text = await postJsonFetch(
        av01SearchApiUrl(),
        pageHeaders,
        av01SearchRequestBody(code),
      );
      if (actressPageLooksChallenged(text)) {
        throw AppFailure('AV01 被站点人机校验拦住，请稍后重试');
      }
      try {
        return parseAv01ApiSearchCards(text, code);
      } on FormatException {
        throw AppFailure('AV01 搜索接口返回异常，请稍后重试');
      }
    }
    final html = await fetch(av01SearchUrl(code), pageHeaders);
    if (actressPageLooksChallenged(html)) {
      throw AppFailure('AV01 被站点人机校验拦住，请稍后重试');
    }
    return parseAv01SearchCards(html, code);
  }

  @override
  Future<ActressOnlinePlay> resolvePlay(
    OnlineVideoCard card, {
    required ActressOnlineFetch fetch,
  }) async {
    await _warmGeo(fetch);
    final videoId = av01VideoIdOf(card.pageUrl);
    // 取流主路：主清单规范地址直验（AvPlay isAv01Master
    // ManifestFor 的规范形）。2026-11-28 本机实拉 id 219798
    // 回 200 真 HLS 主清单——先按地址取回验明是清单才用，
    // 验不过再退详情页解析路，不拿没验过的地址充数。
    if (videoId != null) {
      try {
        final manifestText = await fetch(
          av01ManifestUrl(videoId),
          pageHeaders,
        );
        if (manifestText.trimLeft().startsWith('#EXTM3U')) {
          return ActressOnlinePlay(
            streamUrl: av01ManifestUrl(videoId),
            headers: {
              'User-Agent': actressOnlineUserAgent,
              'Referer': '$site/',
            },
            detail: OnlineDetailInfo(title: card.title),
          );
        }
      } catch (_) {
        // 主清单直验失败，退详情页解析路。
      }
    }
    final html = await fetch(card.pageUrl, pageHeaders);
    if (actressPageLooksChallenged(html)) {
      throw AppFailure('AV01 被站点人机校验拦住，请稍后重试');
    }
    final parsed = parseAv01DetailManifest(html, card.pageUrl);
    if (parsed == null) {
      throw AppFailure('这个视频暂时取不到播放地址');
    }
    return ActressOnlinePlay(
      streamUrl: parsed.manifest,
      headers: {
        'User-Agent': actressOnlineUserAgent,
        'Referer': '$site/',
      },
      detail: OnlineDetailInfo(
        title: parsed.title.isNotEmpty ? parsed.title : card.title,
      ),
    );
  }
}

/// Jable（jable.tv）：2026-11-26 六源扩线新写 Dart 源，
/// 照 AvPlay 反编译的 JableParser 落——搜索页
/// /search/{番号大写}/ 扫 /videos/{slug}、slug 与番号相
/// 等才认；详情页正则取 hlsUrl 的 m3u8。站有盾：纯 HTTP
/// 撞挑战页时如实标查询失败（AvPlay 走 WebView 挑战，我
/// 们不网页内播，播放层另有壳级嗅探兜底）；默认懒查询。
class JableActressSource extends ActressOnlineSource {
  const JableActressSource();

  @override
  String get id => 'jable';

  @override
  String get label => 'Jable';

  @override
  String get site => jableSite;

  @override
  bool get lazySearch => true;

  @override
  List<OnlineTabOption> get primaryTabs =>
      const [OnlineTabOption(id: 'search', name: '搜索', value: '')];

  @override
  List<OnlineTabOption> get secondaryTabs => const [];

  @override
  String get defaultPrimaryId => 'search';

  @override
  String get defaultSecondaryId => '';

  @override
  Future<List<OnlineVideoCard>> fetchCards({
    required String primaryId,
    required String secondaryId,
    required String query,
    required int page,
    required ActressOnlineFetch fetch,
    ActressOnlinePostJsonFetch? postJsonFetch,
  }) async {
    final code = query.trim();
    if (code.isEmpty) return const [];
    final html = await fetch(jableSearchUrl(code), pageHeaders);
    if (actressPageLooksChallenged(html)) {
      throw AppFailure('Jable 被站点人机校验拦住，请稍后重试');
    }
    return parseJableSearchCards(html, code);
  }

  @override
  Future<ActressOnlinePlay> resolvePlay(
    OnlineVideoCard card, {
    required ActressOnlineFetch fetch,
  }) async {
    final html = await fetch(card.pageUrl, pageHeaders);
    if (actressPageLooksChallenged(html)) {
      throw AppFailure('Jable 被站点人机校验拦住，请稍后重试');
    }
    final stream = extractJableHls(html);
    if (stream.isEmpty) {
      throw AppFailure('这个视频暂时取不到播放地址');
    }
    return ActressOnlinePlay(
      streamUrl: stream,
      headers: {
        'User-Agent': actressOnlineUserAgent,
        'Referer': '$site/',
      },
      detail: OnlineDetailInfo(title: card.title),
    );
  }
}

/// 全部在线源（源切换条顺序：123AV 在前、PH 在后，与用户令
/// 「把123和ph加进去」的提及顺序一致）。这两个是可浏览的
/// 源（nvku 源切换条用）；线路/竞速用的全集见
/// [kActressLineSources]。
const kActressOnlineSources = <ActressOnlineSource>[
  Av123ActressSource(),
  PhActressSource(),
];

/// 线路/竞速全集（2026-11-26 六源扩线）：可浏览两源 +
/// AV01 + Jable（新写 Dart）；另外四个 py 复用源
/// （AVDB/JavMenu/MemoJav/MissAV）不在这张表里，走
/// actress_py_lines.dart 的 py 链线路表。
const kActressLineSources = <ActressOnlineSource>[
  Av123ActressSource(),
  PhActressSource(),
  Av01ActressSource(),
  JableActressSource(),
  // 凡人独有源 18AV（与 MJV 同系统）保留并入线路全集
  // （整搬对账 #9）；MJV 走 py 线路，不在此表。
  Av18ActressSource(),
];

/// 按 id 取在线源；取不到回 null（'' 是女优库本体，不是在线源）。
/// 先查可浏览源表，再查线路全集（18AV 这类只竞速不浏览的
/// 源也要按 id 取得到——凡人基点 byId 语义，整搬批补回）。
ActressOnlineSource? actressOnlineSourceById(String id) {
  // 旧 id 拼写兼容（凡人基点 '123av'/'pornhub' → 移植版
  // 'av123'/'ph'）：缓存与深链里可能存有旧拼写，统一在此
  // 收口，别让调用方各认一半。
  final normalized = switch (id) {
    '123av' => 'av123',
    'pornhub' => 'ph',
    _ => id,
  };
  for (final source in kActressOnlineSources) {
    if (source.id == normalized) return source;
  }
  for (final source in kActressLineSources) {
    if (source.id == normalized) return source;
  }
  return null;
}

/// 按 id 选页签，选不到回第一项（各源 fetchCards 共用）。
/// （凡人基点符号恢复，2026-11-30 整搬批切片 3 graft。）
OnlineTabOption actressPickTab(List<OnlineTabOption> tabs, String id) =>
    tabs.firstWhere((row) => row.id == id, orElse: () => tabs.first);

/// 从一段文本里提取 JAV 番号（详情页补全链的钥匙）：
/// FC2 系优先，其次「字母+分隔+数字」，再「渠道前缀连写」，
/// 最后「字母数字连写」整词。提取不到回 null（不硬凑，年份/
/// 时长这类数字不算）。返回值一律过 [actressCanonicalCode]
/// 定形为规范形（大写、单连字符、渠道序号前缀已剥）。
/// （凡人基点符号恢复，2026-11-30 整搬批切片 3 graft。）
String? actressExtractCode(String text) {
  if (text.trim().isEmpty) return null;
  final fc2 = RegExp(
    r'FC2(?:[- ]?PPV)?[- ]?\d{5,7}',
    caseSensitive: false,
  ).firstMatch(text);
  if (fc2 != null) return actressCanonicalCode(fc2.group(0)!);
  final separated = RegExp(
    r'[A-Za-z]{2,8}[- ]\d{2,7}(?![\d])',
  ).firstMatch(text);
  if (separated != null) {
    return actressCanonicalCode(separated.group(0)!);
  }
  final prefixedJoined = RegExp(
    r'(?:^|[^A-Za-z0-9])(0\d{2}[A-Za-z]{2,8}\d{2,7})(?![A-Za-z0-9])',
  ).firstMatch(text);
  if (prefixedJoined != null) {
    return actressCanonicalCode(prefixedJoined.group(1)!);
  }
  final joined = RegExp(
    r'(?:^|[^A-Za-z0-9])([A-Za-z]{2,8}\d{2,7})(?![A-Za-z0-9])',
  ).firstMatch(text);
  if (joined != null) return actressCanonicalCode(joined.group(1)!);
  return null;
}

/// 一张在线卡的番号（全源统一提取，2026-11-27）：提取顺序：
/// 源自有坐标（123AV 地址、18AV 地址尾段 slug）→ 卡 id 的
/// 尾段（py 桥卡 id 形如 ctype#num#slug 或番号本身）→ 标题
/// 扫描。（凡人基点符号恢复，2026-11-30 整搬批切片 3 graft；
/// PH 源 id 兼容搬运后的 'ph' 与基点的 'pornhub' 两形。）
String actressOnlineCardCode(
  ActressOnlineSource source,
  OnlineVideoCard card,
) {
  if (source.id == '123av' || source.id == 'av123') {
    return av123CodeOf(card.pageUrl);
  }
  if (source.id == 'av18') {
    final slug = card.pageUrl.split('/').last.replaceAll('.html', '');
    if (slug.isNotEmpty) return slug.toUpperCase();
    return '';
  }
  if (source.id == 'pornhub' || source.id == 'ph') {
    // PH 没有番号体系、详情地址是 viewkey（字母数字串会被
    // 连写式误判），只认标题里明写的番号。
    return actressExtractCode(card.title) ?? '';
  }
  final idTail = card.pageUrl
      .split('#')
      .last
      .split('/')
      .last
      .replaceAll('.html', '');
  final fromId =
      actressExtractCode(idTail) ?? actressExtractCode(card.pageUrl);
  if (fromId != null) return fromId;
  return actressExtractCode(card.title) ?? '';
}

/// 番号字母数字键（规范形派生、保留前导零，见
/// [actressCodeAlnumKey]）：123AV/PH 搜索命中判定用。
/// 空番号不参与匹配（返回空串，调用方按未找到处理）。
/// （凡人基点符号恢复，2026-11-30 整搬批切片 3 graft。）
String actressCodeKey(String code) => actressCodeAlnumKey(code);

/// 一张在线卡是否就是这部片：
/// - 123AV：详情页地址里的番号与目标番号走等价键集合交集
///   （[avCodesMatch]：渠道前缀、分隔符、数字尾零宽都收敛，
///   001HMNF-071 与 HMNF-071 算同一部，近似番号不串片）；
/// - PH：没有番号体系，标题里能提出番号时先走交集判定，
///   提不出才回落「标题包含目标番号（归一化后）」的旧口径——
///   对不上不算找到，不拿别的片充数（2026-11-26 用户令）。
/// （凡人基点符号恢复，2026-11-30 整搬批切片 3 graft。）
bool actressOnlineCardMatches({
  required ActressOnlineSource source,
  required OnlineVideoCard card,
  required String code,
}) {
  final target = actressCodeKey(code);
  if (target.isEmpty) return false;
  if (source.id == '123av') {
    return avCodesMatch(av123CodeOf(card.pageUrl), code);
  }
  if (source.id == 'av18') {
    return av18CardMatches(card, code);
  }
  if (source.id == 'av01') {
    // AV01：slug 命中番号（相等或带 '-' 后缀，Av01Parser
    // 的 isAv01CandidateMatch 口径，火蚁版判定并入）。
    return av01CandidateMatches(code, av01SlugOf(card.pageUrl));
  }
  if (source.id == 'jable') {
    return avCodeKeysOverlap(jableSlugOf(card.pageUrl), code);
  }
  final fromTitle = actressExtractCode(card.title);
  if (fromTitle != null) return avCodesMatch(fromTitle, code);
  return actressCodeKey(card.title).contains(target);
}
