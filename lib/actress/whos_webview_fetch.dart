import '../services/web_page_fetch.dart';
import 'whos_fetch.dart';

/// whos 取页的浏览器兜底（进程级）。
///
/// 2026-12-08 用户真机实况：三条 HTTP 取页通道同时哑掉——
/// validator.nu 回 502、validator.w3.org 自己也被 whos.tv 的
/// Cloudflare 挑战挡在门外、直连回 403 挑战页；日志里只剩
/// 「第 N 次没取到（取页通道暂时不可用）」刷屏，整站爬不动。
///
/// 托管挑战只有真浏览器指纹过得去，所以这里用离屏 WebView 会话
/// 兜底：首次把站根装进去过挑战，之后每页都在同源上下文里 fetch，
/// 不重载整页。会话按站根复用（换目标站才重建），一次挑战管一批页。
class WhosWebViewFetchBridge {
  WhosWebViewFetchBridge._();

  static final WhosWebViewFetchBridge instance = WhosWebViewFetchBridge._();

  WebViewSiteSession? _session;
  String _origin = '';

  /// 取一页；过不了挑战/超时回 null（调用方留断点，绝不写完成标记）。
  Future<String?> fetch(String url, {required int minLength}) async {
    final origin = WebViewPageFetcher.originOf(url);
    if (origin.isEmpty) return null;
    if (_session == null || _origin != origin) {
      await _session?.dispose();
      _session = WebViewSiteSession(origin: origin);
      _origin = origin;
    }
    return _session!.fetchPage(url, minLength: minLength);
  }

  /// 爬完/取消时释放离屏页（下次开爬重新过挑战）。
  Future<void> dispose() async {
    await _session?.dispose();
    _session = null;
    _origin = '';
  }
}

/// 给 [MultiChannelWhosFetcher] 用的函数式入口。
Future<String?> whosWebViewFetch(String url, {required int minLength}) =>
    WhosWebViewFetchBridge.instance.fetch(url, minLength: minLength);
