import 'dart:async';

import 'package:flutter/material.dart';

import 'actress_db_manage_page.dart';
import '../widgets/site_grid_dialog.dart';
import '../widgets/xp/xp_whos_crawl_window.dart';
import 'whos_crawl_service.dart';
import 'whos_crawl_settings.dart';

/// 「选择站点」弹窗里长按站点 → 爬取数据（2026-12-08 用户令）。
///
/// 爬取任务本体在 [WhosCrawlService]（进程级单例），窗口宿主挂在
/// 数据库管理页的 Stack 顶层；所以这里先把目标站写进爬取设置，
/// 再进那一页并直接把窗口开好——用户看到的就是「已选好这个站、
/// 可以起爬」的窗口，不用自己再翻筛选框。
Future<void> openWhosCrawlForSite(
  BuildContext context,
  SiteGridEntry entry,
) async {
  var target = await _resolveTarget(entry);
  final settings = await WhosCrawlSettings.load();
  if (target != null) {
    settings.targetSiteId = target.id;
    settings.targetSiteName = target.name;
    settings.targetEngine = target.engine;
    await settings.save();
  }
  if (!context.mounted) return;
  unawaited(
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const ActressDbManagePage()),
    ),
  );
  // 页面先建出来（窗口宿主在它里面），再开窗；不等页面关闭。
  await Future<void>.delayed(const Duration(milliseconds: 400));
  try {
    await WhosCrawlService.instance.ensureInitialized();
  } catch (_) {
    // 工作区初始化失败不挡开窗：窗口自己会显示中文原因。
  }
  WhosCrawlWindowController.instance.show();
}

/// 按弹窗里的站 id 到现行目标站清单里找对应项（站根、引擎口径
/// 都在清单里算好了，不在这里重猜）。行 id 可能带前缀
/// （`jar:zakatv:Xxx`），所以先精确比，再按后缀兜。
Future<WhosCrawlTargetSite?> _resolveTarget(SiteGridEntry entry) async {
  List<WhosCrawlTargetSite> sites;
  try {
    sites = await loadDefaultWhosCrawlTargetSites();
  } catch (_) {
    return null;
  }
  for (final site in sites) {
    if (site.id == entry.id) return site;
  }
  for (final site in sites) {
    if (entry.id.endsWith(':${site.id}') || site.id.endsWith(':${entry.id}')) {
      return site;
    }
  }
  return null;
}
