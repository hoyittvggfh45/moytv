import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'app_log.dart';
import 'local_media_proxy.dart';
import 'local_proxy_preferences.dart';

/// 回环预热的结局（只记账/供测试，调用方一律不据此拦播放）。
enum LoopbackPreheatOutcome {
  /// 不是回环地址：零动作、零耗时。
  notLoopback,

  /// 探活一次就通：服务本来就在听（含防抖窗口内跳过探活）。
  alreadyReady,

  /// 探活不通 → 拉起本地代理 → 复探通过。
  warmed,

  /// 拉起/复探都没能让服务就绪：照旧走原取流，原有错误处理接管。
  stillDown,

  /// 本地代理开关被用户关掉：不违逆开关偷偷起服务，跳过预热。
  skippedDisabled,
}

/// 回环服务播前预热（Yumilo 逆向 B 档吸收，参照其「依赖本地回环服务
/// 的 TVBox 直播源打开前自动预热对应服务」）：凡流地址落在 127.0.0.1 /
/// localhost 上的播放，交给播放器之前先确认对应本地服务在听，没在听
/// 先拉起再等就绪，避免冷启首开撞上「连接被拒」。
///
/// 本应用的回环流地址只有两个服务域：
/// - **本地媒体代理 LocalMediaProxy**（/r/ 中继、/h/ 蜘蛛 localProxy、
///   外来壳代理 9978/proxy 形态都归它）：有现成的 ensureStarted 拉起口
///   与根路径探活口，预热就是探活→没起就 ensureStarted→复探。
/// - **直播中继 LiveRelay**（/live/<令牌>）：地址由 relay() 在同进程内
///   现签，签得出就说明服务在听；服务不在时令牌表已随进程丢失，地址
///   本身已失效、预热救不回，只记账后照旧取流让原错误处理接管。
///
/// 纪律：只对回环地址生效，公网地址零影响；预热失败绝不硬挡播放；
/// 同一服务（host:port）探活成功后 [debounceWindow] 内不重复预热，
/// 并发调用合并成一程。整体耗时硬顶 [overallBudget]。
class LoopbackPreheat {
  LoopbackPreheat._();

  static final LoopbackPreheat instance = LoopbackPreheat._();

  /// 单次 TCP 探活超时：回环连接要么瞬间成、要么瞬间被拒，500ms 足够。
  static const Duration probeTimeout = Duration(milliseconds: 500);

  /// 整体预算硬顶：探活（≤500ms）＋拉起（本地绑定，通常数十 ms）＋
  /// 复探（≤500ms）正常远低于此；2.5s 是防极端卡死的兜底，超时即
  /// 按未就绪放行，不把打开速度拖垮。
  static const Duration overallBudget = Duration(milliseconds: 2500);

  /// 防抖窗口：同一 authority 探活成功后 20 秒内再播回环地址直接
  /// 跳过（切台/连播/重试都是热路径，服务不会在这点时间里凭空消失；
  /// 真消失了原取流会报错，下一程窗口外再预热）。
  static const Duration debounceWindow = Duration(seconds: 20);

  final _readyAt = <String, DateTime>{};
  final _inflight = <String, Future<LoopbackPreheatOutcome>>{};

  /// 测试缝：替换 TCP 探活（回 true 表示端口在听）。
  @visibleForTesting
  Future<bool> Function(String host, int port)? debugProbeOverride;

  /// 测试缝：替换本地代理拉起（回 true 表示已启动）。
  @visibleForTesting
  Future<bool> Function()? debugStartProxyOverride;

  /// 测试缝：替换时钟（防抖窗口判定用）。
  @visibleForTesting
  DateTime Function()? debugNowOverride;

  @visibleForTesting
  void resetForTest() {
    _readyAt.clear();
    _inflight.clear();
    debugProbeOverride = null;
    debugStartProxyOverride = null;
    debugNowOverride = null;
  }

  DateTime _now() => debugNowOverride?.call() ?? DateTime.now();

  /// 是不是回环地址：http(s) 且 host 为 127.0.0.1 / localhost / ::1。
  /// 文件路径、pics:// 等非 http 形态一律 false。
  static bool isLoopbackUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return false;
    if (uri.scheme != 'http' && uri.scheme != 'https') return false;
    return _isLoopbackHost(uri.host);
  }

  static bool _isLoopbackHost(String host) =>
      host == '127.0.0.1' ||
      host == 'localhost' ||
      host == '::1' ||
      host == '[::1]';

  /// 取流前预热：回环地址才动作，其余立即返回。永不抛错、永不拦播放。
  Future<LoopbackPreheatOutcome> ensureForUrl(String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        !_isLoopbackHost(uri.host)) {
      return LoopbackPreheatOutcome.notLoopback;
    }
    final port = uri.port;
    final key = '${uri.host}:$port';
    final readyAt = _readyAt[key];
    if (readyAt != null &&
        _now().difference(readyAt) < debounceWindow) {
      return LoopbackPreheatOutcome.alreadyReady;
    }
    final running = _inflight[key];
    if (running != null) return running;
    final future = _warm(uri, key).timeout(
      overallBudget,
      onTimeout: () {
        AppLog.w('preheat', '本地回环服务预热超时，继续原取流：$key');
        return LoopbackPreheatOutcome.stillDown;
      },
    );
    _inflight[key] = future;
    try {
      return await future;
    } finally {
      if (identical(_inflight[key], future)) _inflight.remove(key);
    }
  }

  Future<LoopbackPreheatOutcome> _warm(Uri uri, String key) async {
    final stopwatch = Stopwatch()..start();
    try {
      if (await _probe(uri.host, uri.port)) {
        _readyAt[key] = _now();
        AppLog.i(
          'preheat',
          '本地回环服务已在听：$key（${stopwatch.elapsedMilliseconds}ms）',
        );
        return LoopbackPreheatOutcome.alreadyReady;
      }
      // 直播中继域：地址是同进程现签的，探活不通说明令牌已失效，
      // 没有可拉起的启动路径（强行起个新中继也认不回旧令牌）。
      final segments = uri.pathSegments;
      if (segments.isNotEmpty && segments.first == 'live') {
        AppLog.w('preheat', '直播中继地址已失效（中继服务不在听），继续原取流：$key');
        return LoopbackPreheatOutcome.stillDown;
      }
      // 本地代理域：开关关着绝不偷偷起服务（用户主动关的，设置页有
      // 诚实说明），记一账就放行。
      if (!LocalProxyPreferences.instance.enabled.value) {
        AppLog.w('preheat', '本地代理开关已关闭，跳过回环预热：$key');
        return LoopbackPreheatOutcome.skippedDisabled;
      }
      final started = await _startLocalProxy();
      if (!started) {
        AppLog.w('preheat', '本地回环服务拉起失败，继续原取流：$key');
        return LoopbackPreheatOutcome.stillDown;
      }
      if (await _probe(uri.host, uri.port)) {
        _readyAt[key] = _now();
        AppLog.i(
          'preheat',
          '本地回环服务预热完成：$key（拉起本地代理后就绪，'
          '${stopwatch.elapsedMilliseconds}ms）',
        );
        return LoopbackPreheatOutcome.warmed;
      }
      AppLog.w('preheat', '本地回环服务预热后仍未就绪，继续原取流：$key');
      return LoopbackPreheatOutcome.stillDown;
    } catch (error) {
      // 预热是尽力而为：任何异常都吞掉放行，细节进日志、不上屏。
      AppLog.w('preheat', '本地回环服务预热异常，继续原取流：$key', error: error);
      return LoopbackPreheatOutcome.stillDown;
    }
  }

  Future<bool> _startLocalProxy() {
    final override = debugStartProxyOverride;
    if (override != null) return override();
    return LocalMediaProxy.instance.ensureStarted();
  }

  /// TCP 探活：能连上即有服务在听。只连不发数据，不消耗一次性令牌、
  /// 不触发蜘蛛取数（不用 HTTP 探流地址本身，理由在此）。
  Future<bool> _probe(String host, int port) {
    final override = debugProbeOverride;
    if (override != null) return override(host, port);
    return _tcpProbe(host, port);
  }

  static Future<bool> _tcpProbe(String host, int port) async {
    Socket? socket;
    try {
      socket = await Socket.connect(
        host == '[::1]' ? '::1' : host,
        port,
        timeout: probeTimeout,
      );
      return true;
    } catch (_) {
      return false;
    } finally {
      try {
        socket?.destroy();
      } catch (_) {}
    }
  }
}
