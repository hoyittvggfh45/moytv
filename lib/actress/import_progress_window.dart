import 'package:flutter/foundation.dart';

import 'import_job_service.dart';

/// 导入进度窗的「最小化 / 唤起」状态（进程级单例）。
///
/// 为什么单独放一个状态：导入任务本身由 [ImportJobService] 持有，
/// 窗只是订阅者——把窗收起来不等于停任务。用户 2026-12-07 要的就是
/// 这个：点「—」收起，导入继续在后台跑，主界面留一条迷你任务条，
/// 点一下就回到进度窗。
///
/// 这里只管 UI 三件事，不碰任务：
/// - [minimized]：用户按过「—」（任务还在跑时才可能为真）；
/// - [dialogOpen]：进度窗此刻是否挂在屏上（防重复弹窗）；
/// - 任务走到终局（成功 / 失败 / 取消）一律 [reset]，迷你条自己消失。
class ImportProgressWindowController extends ChangeNotifier {
  ImportProgressWindowController();

  bool _minimized = false;
  bool _dialogOpen = false;

  bool get minimized => _minimized;
  bool get dialogOpen => _dialogOpen;

  /// 进度窗该不该自动弹出来：任务在跑、没被最小化、屏上还没有窗。
  bool shouldAutoOpen(ImportJobState state) =>
      state.running && !_minimized && !_dialogOpen;

  /// 迷你任务条该不该出：最小化过、窗没开着、任务还在跑。
  bool shouldShowMiniBar(ImportJobState state) =>
      _minimized && !_dialogOpen && state.running;

  void markDialogOpened() {
    if (_dialogOpen) return;
    _dialogOpen = true;
    notifyListeners();
  }

  /// 窗收起（正常关、点取消、最小化都走这里）。最小化状态由
  /// [minimize] 先行置上，这里只清「屏上有窗」。
  void markDialogClosed() {
    if (!_dialogOpen) return;
    _dialogOpen = false;
    notifyListeners();
  }

  /// 用户点「—」。任务已停时不置最小化——那没有可唤醒的东西。
  void minimize(ImportJobState state) {
    if (!state.running) return;
    var changed = false;
    if (!_minimized) {
      _minimized = true;
      changed = true;
    }
    if (_dialogOpen) {
      _dialogOpen = false;
      changed = true;
    }
    if (changed) notifyListeners();
  }

  /// 点迷你条：清最小化，接下来由调用方把窗弹回来。
  void restore() {
    if (!_minimized) return;
    _minimized = false;
    notifyListeners();
  }

  /// 任务终局 / 新一轮任务开始：状态归零（否则一条停住的迷你条
  /// 会一直挂在那儿，点开来是个已经结束的任务）。
  void reset() {
    if (!_minimized && !_dialogOpen) return;
    _minimized = false;
    _dialogOpen = false;
    notifyListeners();
  }
}

/// 全 App 共用的一份（管理页、迷你条、全局宿主都认它）。
final ImportProgressWindowController importProgressWindow =
    ImportProgressWindowController();
