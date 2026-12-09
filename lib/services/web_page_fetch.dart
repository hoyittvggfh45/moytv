import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// 网页引擎取页：给程序化客户端过不去的指纹门站点用（目前只有伍果）。
/// 原理是真浏览器指纹：把地址放进系统 WebView 里跑 JS，再把渲染后的
/// 整页 HTML 拿回来，交给原有解析逻辑。WebView 必须挂在界面树里才能
/// 加载，所以取页时往全局导航的 Overlay 里插一个 1 像素的离屏页，
/// 取完即摘掉，不跳转、不打扰当前页面。
/// 主树在启动时用 [bind] 把导航键交过来；没绑定时取页直接报错，
/// 不静默回落到会被 403 的程序化请求。
class WebViewPageFetcher {
  WebViewPageFetcher._();

  static GlobalKey<NavigatorState>? _navigatorKey;

  static void bind(GlobalKey<NavigatorState> key) {
    _navigatorKey = key;
  }

  static Future<String> fetch(String url) async {
    final overlay = _navigatorKey?.currentState?.overlay;
    if (overlay == null) {
      throw StateError('网页引擎未就绪');
    }
    try {
      return await _fetchWithOverlay(overlay, url);
    } on MissingPluginException {
      throw StateError('当前平台不支持网页引擎');
    }
  }

  static Future<String> _fetchWithOverlay(OverlayState overlay, String url) async {
    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted);
    final loaded = Completer<void>();
    Object? loadError;
    controller.setNavigationDelegate(
      NavigationDelegate(
        onPageFinished: (_) {
          if (!loaded.isCompleted) loaded.complete();
        },
        onWebResourceError: (error) {
          loadError ??= StateError('网页加载失败：${error.description}');
          if (!loaded.isCompleted) loaded.complete();
        },
      ),
    );
    await controller.loadRequest(Uri.parse(url));
    final entry = OverlayEntry(
      builder: (_) => Positioned(
        left: -10,
        top: -10,
        width: 1,
        height: 1,
        child: WebViewWidget(controller: controller),
      ),
    );
    overlay.insert(entry);
    try {
      await loaded.future.timeout(
        const Duration(seconds: 30),
        onTimeout: () {
          throw StateError('网页加载超时：$url');
        },
      );
      if (loadError != null) throw loadError!;
      final result = await controller.runJavaScriptReturningResult(
        'document.documentElement.outerHTML',
      );
      if (result is! String || result.isEmpty) {
        throw StateError('网页未返回内容');
      }
      // Android 侧字符串结果可能包一层 JSON 引号，做一次还原。
      if (result.length >= 2 &&
          result.startsWith('"') &&
          result.endsWith('"')) {
        try {
          final decoded = jsonDecode(result);
          if (decoded is String && decoded.isNotEmpty) return decoded;
        } catch (_) {
          // 不是 JSON 编码，原样返回。
        }
      }
      return result;
    } finally {
      entry.remove();
    }
  }

  /// 站根地址（ccTLD 前的短名也算得出来）：会话同源判断用。
  static String originOf(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return '';
    return '${uri.scheme}://${uri.host}';
  }
}

/// 同源会话取页：给「只有真浏览器能过」的站点批量取页用。
///
/// whos.tv 挂 Cloudflare 托管挑战，纯 HTTP 客户端（含各类代取站）
/// 一律拿不到真页——2026-12-08 实测：validator.nu 回 502、
/// validator.w3.org 自己也取不到、直连回 403 挑战页。系统 WebView
/// 是真 Chrome 指纹，能过。
///
/// 做法：首次把站根装进 1 像素离屏 WebView 等挑战过去；之后每一页
/// 都在该页上下文里 fetch（同源、自动带 cookie、指纹一致），只回
/// 文本不重载整页——比逐页 loadRequest 快一个数量级，也不必每页
/// 重过一次挑战。挑战 cookie 过期（长爬常见）会自己重过一遍。
class WebViewSiteSession {
  WebViewSiteSession({
    required this.origin,
    this.challengeWait = const Duration(seconds: 45),
    this.pageTimeout = const Duration(seconds: 30),
  });

  /// 站根（如 `https://whos.tv`）；会话页就装它。
  final String origin;

  /// 等挑战通过的最长时间。
  final Duration challengeWait;

  /// 单页 fetch 的最长时间。
  final Duration pageTimeout;

  WebViewController? _controller;
  OverlayEntry? _entry;
  bool _ready = false;
  Future<bool>? _warming;
  DateTime? _warmFailUntil;

  /// 挑战页特征（标题/正文片段）：命中就是还没过。
  static const _challengeMarks = <String>[
    'Just a moment',
    'Checking your browser',
    'Verify you are human',
    'Attention Required',
    'cf-browser-verification',
  ];

  static bool looksChallenged(String text) {
    for (final mark in _challengeMarks) {
      if (text.contains(mark)) return true;
    }
    return false;
  }

  /// 取一页 HTML；过不了挑战/超时回 null（调用方据此留断点，
  /// 绝不当成「这页没数据」写完成标记）。
  Future<String?> fetchPage(String url, {required int minLength}) async {
    if (!await _ensureReady()) return null;
    final html = await _fetchOnce(url, minLength: minLength);
    if (html != null) return html;
    // 挑战 cookie 过期或被刷掉：重过一次再取（长爬必遇）。
    _ready = false;
    if (!await _ensureReady()) return null;
    return _fetchOnce(url, minLength: minLength);
  }

  /// 会话是否已过挑战（界面提示用）。
  bool get isReady => _ready;

  Future<bool> _ensureReady() {
    if (_ready) return Future.value(true);
    // 刚过不去挑战：先别每页都重等一遍（一页白等 45 秒会把整轮
    // 爬取拖成龟速），歇一会儿再试。
    final failUntil = _warmFailUntil;
    if (failUntil != null && DateTime.now().isBefore(failUntil)) {
      return Future.value(false);
    }
    return _warming ??= _warmUp().whenComplete(() => _warming = null);
  }

  Future<bool> _warmUp() async {
    final overlay = WebViewPageFetcher._navigatorKey?.currentState?.overlay;
    if (overlay == null) return false;
    await _disposeWebView();
    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted);
    final loaded = Completer<void>();
    controller.setNavigationDelegate(
      NavigationDelegate(
        onPageFinished: (_) {
          if (!loaded.isCompleted) loaded.complete();
        },
        onWebResourceError: (_) {
          if (!loaded.isCompleted) loaded.complete();
        },
      ),
    );
    _controller = controller;
    final entry = OverlayEntry(
      builder: (_) => Positioned(
        left: -10,
        top: -10,
        width: 1,
        height: 1,
        child: WebViewWidget(controller: controller),
      ),
    );
    overlay.insert(entry);
    _entry = entry;
    try {
      await controller.loadRequest(Uri.parse(origin));
    } catch (_) {
      // 加载失败也往下走：挑战页同样会触发 onPageFinished，
      // 真结果由下面的轮询判定。
    }
    try {
      await loaded.future.timeout(challengeWait, onTimeout: () {});
    } catch (_) {}
    final deadline = DateTime.now().add(challengeWait);
    while (DateTime.now().isBefore(deadline)) {
      final probe = await _probePage();
      // 真页面才有足够正文；刚加载完的空壳/挑战页都继续等。
      if (probe != null &&
          probe.length >= 200 &&
          !looksChallenged(probe)) {
        _ready = true;
        _warmFailUntil = null;
        return true;
      }
      await Future<void>.delayed(const Duration(milliseconds: 700));
    }
    _warmFailUntil = DateTime.now().add(const Duration(minutes: 3));
    return false;
  }

  /// 读标题＋正文开头，判断挑战过没过。
  Future<String?> _probePage() async {
    const js =
        '(() => { const t = document.title || "";'
        ' const b = document.body ? (document.body.innerText || "") : "";'
        ' return t + "|" + b.slice(0, 400); })()';
    final raw = await _runJs(js);
    return raw;
  }

  Future<String?> _fetchOnce(String url, {required int minLength}) async {
    final controller = _controller;
    if (controller == null) return null;
    try {
      await controller.runJavaScript(
        'window.__zakaHtml = null;'
        'fetch(${jsonEncode(url)}, {credentials: "include",'
        ' headers: {"Accept": "text/html,application/xhtml+xml"}})'
        '.then(r => r.text()).then(t => { window.__zakaHtml = t; })'
        '.catch(e => { window.__zakaHtml = "__ERR__" + e; });',
      );
    } catch (_) {
      return null;
    }
    final deadline = DateTime.now().add(pageTimeout);
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      final len = await _pollLength();
      if (len == null) continue;
      if (len < 0) return null;
      if (len < minLength) return null;
      final html = await _readHtml();
      if (html == null) return null;
      if (html.length < minLength || looksChallenged(html)) return null;
      return html;
    }
    return null;
  }

  /// 0 = 还没回；-1 = 出错；>0 = 已回的长度。
  Future<int?> _pollLength() async {
    const js =
        'window.__zakaHtml === null ? 0'
        ' : (String(window.__zakaHtml).indexOf("__ERR__") === 0'
        ' ? -1 : String(window.__zakaHtml).length)';
    final raw = await _runJs(js);
    if (raw == null) return null;
    return int.tryParse(raw.trim().replaceAll('"', ''));
  }

  Future<String?> _readHtml() => _runJs('window.__zakaHtml');

  /// 跑一段 JS 并把结果还原成字符串（Android 侧会包一层 JSON 引号）。
  Future<String?> _runJs(String js) async {
    final controller = _controller;
    if (controller == null) return null;
    try {
      final result = await controller.runJavaScriptReturningResult(js);
      if (result is String) {
        if (result.length >= 2 &&
            result.startsWith('"') &&
            result.endsWith('"')) {
          try {
            final decoded = jsonDecode(result);
            if (decoded is String) return decoded;
          } catch (_) {}
        }
        return result;
      }
      return result.toString();
    } catch (_) {
      return null;
    }
  }

  /// 用完摘掉离屏页（爬完/切换目标站时调）。
  Future<void> dispose() async {
    _ready = false;
    await _disposeWebView();
  }

  Future<void> _disposeWebView() async {
    _entry?.remove();
    _entry = null;
    _controller = null;
  }
}
