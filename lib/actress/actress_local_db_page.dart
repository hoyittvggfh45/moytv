import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../services/sql_text_stream.dart' show importFailureZh;
import 'actress_adapter_neon.dart';
import 'actress_adapter_repository.dart';
import 'actress_adapter_store.dart';
import 'actress_db_link_rewrite.dart';
import 'actress_db_manage_page.dart';
import 'actress_db_source.dart';
import 'actress_mytv_bind.dart';
import 'actress_storage_access.dart';
import 'actress_deadlink_purge.dart';
import 'mounted_library.dart';
import 'mounted_library_page.dart';

/// 本地数据库页（2026-12-03 用户令）：排行版旁边那颗入口打开的
/// 就是本页——把「本机上的库」一次讲清楚：
///
/// 1. 女优主库：当前生效的那份（导入激活的或外置挂的），显文件名、
///    大小、路径来源，点「数据库管理」进统一管理页（导入/激活/
///    删除都在那边，本页不写库一个字节）。
/// 2. 挂载库：另挂的 .db 全部列在这儿（名字、大小、挂载时间、
///    盘上路径），点开走 [MountedLibraryPage] 按分类浏览能播；
///    可取消挂载，也可就地「添加挂载库（选 .db 文件）」。
///
/// 口径与数据库管理页的挂载区一字不差：挂载 = 只登记路径直读，
/// 不搬数据；与女优库严格分开，不进女优名单与搜索。
///
/// 2026-12-04 用户令：演员库功能行点「本地数据库」不再跳页——
/// 本页多一个内嵌形态（[embedded]）：演员库主页把它当第四个
/// 页签直接嵌进本页（IndexedStack），点入口只切下方列表、
/// 不推新页。内嵌时没有 AppBar，原挂在 AppBar 上的 ⋮ 菜单
/// （添加/管理/取消挂载/切换库）挪进内容区顶部细条，一件
/// 不丢；独立形态（Scaffold＋AppBar）原样保留。
class ActressLocalDbPage extends StatefulWidget {
  const ActressLocalDbPage({
    super.key,
    required this.repository,
    required this.store,
    this.mountStore,
    this.mountFilePicker,
    this.effectivePath,
    this.mainLibrarySize,
    this.openManagePage,
    this.searchController,
    this.embedded = false,
  });

  /// 内嵌形态：只出正文（不套 Scaffold/AppBar），供演员库
  /// 主页当页签内嵌。默认 false = 独立页形态。
  final bool embedded;

  /// 挂载库点开要用（与数据库管理页同一套接缝）。
  final AppRepository repository;
  final LocalStore store;

  /// 挂载登记存储（测试注入假件；默认真存储）。
  final MountedLibraryStore? mountStore;

  /// 选 .db 文件（测试注入；默认真 SAF 选文件 + 流式拷贝）。
  final Future<String?> Function()? mountFilePicker;

  /// 女优主库生效路径（测试注入；默认走 [ActressDbSource]）。
  final Future<String> Function()? effectivePath;

  /// 主库大小（测试注入；默认读盘）。
  final Future<int?> Function(String path)? mainLibrarySize;

  /// 进数据库管理页（测试注入；默认真页）。
  final Widget Function()? openManagePage;

  /// 宿主顶栏的搜索框（演员库主页那一条）。2027-01 起挂载库
  /// 自己那条搜索框撤了，改由这条全局搜索栏直接驱动挂载库重查。
  final TextEditingController? searchController;

  @override
  State<ActressLocalDbPage> createState() => _ActressLocalDbPageState();
}

class _ActressLocalDbPageState extends State<ActressLocalDbPage> {
  MountedLibraryStore get _mountStore =>
      widget.mountStore ?? MountedLibraryStore.instance;

  var _entries = const <MountedLibraryEntry>[];
  var _loading = true;
  var _busy = false;
  String _mainPath = '';
  int? _mainSize;

  /// 多库时当前看的是哪一个（只存路径；默认第一个）。
  String? _selectedPath;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    var entries = const <MountedLibraryEntry>[];
    try {
      entries = await _mountStore.load();
    } catch (_) {
      // 登记读不到按没有挂载处理，不挡本页。
    }
    var mainPath = '';
    int? mainSize;
    try {
      mainPath =
          await (widget.effectivePath?.call() ??
              ActressDbSource.instance.effectiveDbPath());
    } catch (_) {
      mainPath = '';
    }
    if (mainPath.isNotEmpty) {
      try {
        mainSize =
            await (widget.mainLibrarySize?.call(mainPath) ??
                _defaultSize(mainPath));
      } catch (_) {
        mainSize = null;
      }
    }
    if (!mounted) return;
    setState(() {
      _entries = entries;
      _mainPath = mainPath;
      _mainSize = mainSize;
      _loading = false;
    });
  }

  static Future<int?> _defaultSize(String dbPath) async {
    try {
      final file = File(dbPath);
      if (!await file.exists()) return null;
      return await file.length();
    } catch (_) {
      return null;
    }
  }

  String _sizeText(int? bytes) {
    if (bytes == null || bytes <= 0) return '';
    final mb = bytes / (1024 * 1024);
    return '${mb.toStringAsFixed(mb >= 100 ? 0 : 1)} MB';
  }

  Future<String?> _pickDbFile() async {
    final picker = widget.mountFilePicker;
    if (picker != null) return picker();
    // 与数据库管理页同一条 SAF 路：原生选文件拿授权、分块拷进
    // 私有目录再登记（选择器给的容器路径不一定耐久）。
    final access = ActressStorageAccess.instance;
    final pickedMap = await access.pickFile();
    final uri = pickedMap?['uri']?.toString() ?? '';
    if (uri.isEmpty) return null;
    final name = pickedMap?['name']?.toString() ?? '';
    if (!name.toLowerCase().endsWith('.db')) {
      await ActressMytvBind.instance.releaseTemporaryGrants();
      _toast('挂载只认 .db 数据库文件，请重新选');
      return null;
    }
    try {
      final support = await getApplicationSupportDirectory();
      final dir = Directory(path.join(support.path, 'mounted_dbs'));
      await dir.create(recursive: true);
      final dest = File(path.join(dir.path, name));
      await access.copyDocument(uri, dest.path);
      return dest.path;
    } catch (e) {
      _toast('没能读取所选文件：${importFailureZh(e)}');
      return null;
    } finally {
      await ActressMytvBind.instance.releaseTemporaryGrants();
    }
  }

  Future<void> _addMount() async {
    if (_busy) return;
    String? picked;
    try {
      picked = await _pickDbFile();
    } catch (e) {
      _toast('打不开选文件：${importFailureZh(e)}');
      return;
    }
    if (picked == null || picked.isEmpty) return;
    if (!picked.toLowerCase().endsWith('.db')) {
      _toast('挂载只认 .db 数据库文件，请重新选');
      return;
    }
    setState(() => _busy = true);
    try {
      await _mountStore.mount(picked);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    await _refresh();
    // 挂载成功后自动在后台跑一次死链接检测（用户令，
    // 与数据库管理页同口径）：会话归检测中心，跑完结
    // 果落盘，管理页条目上看得见。
    try {
      DeadlinkCheckCenter.instance.start(picked, repository: widget.repository);
    } catch (_) {
      // 自动检测起不来不挡挂载。
    }
    // 挂进来的还是老域名就自动补换（2026-12-07 用户令：重新挂载
    // 不该再让用户手换一遍）。跑后台，换完再刷一下条目。
    unawaited(_autoReapplyLinks(picked));
    _toast('已挂载，点开就能按分类看');
  }

  /// 自动补换老域名（与管理页同口径）：记忆里上次换成的域名，
  /// 这份库还在用老域名就照它自动换一次。失败静默。
  Future<void> _autoReapplyLinks(String dbPath) async {
    try {
      final outcome = await const ActressDbLinkRewriter().autoReapplyIfNeeded(
        dbPath: dbPath,
      );
      if (!mounted) return;
      if (outcome != null) {
        _toast(
          '已自动把 ${outcome.oldHost} 换成 ${outcome.newHost}'
          '（共 ${outcome.totalChanged} 行）',
        );
        await _refresh();
      }
    } catch (_) {
      // 自动补换失败不打扰，手动换域名入口还在。
    }
  }

  Future<void> _unmount(MountedLibraryEntry entry) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _mountStore.unmount(entry.path);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    await _refresh();
  }

  Future<void> _openManage() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final page =
          widget.openManagePage?.call() ??
          ActressDbManagePage(
            repository: widget.repository,
            store: widget.store,
            mountStore: _mountStore,
          );
      await Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => page));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    await _refresh();
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  MountedLibraryEntry? get _activeEntry {
    if (_entries.isEmpty) return null;
    final selected = _selectedPath;
    if (selected != null) {
      for (final entry in _entries) {
        if (entry.path == selected) return entry;
      }
    }
    return _entries.first;
  }

  @override
  Widget build(BuildContext context) {
    final active = _activeEntry;
    final Widget content;
    if (_loading) {
      content = const Center(child: CircularProgressIndicator());
    } else if (active == null) {
      content = _emptyState();
    } else {
      content = Column(
        children: [
          // 内嵌形态没有 AppBar：⋮ 菜单与多库切换并进顶部
          // 细条（见 _embeddedBar）；独立形态多库切换单独一条。
          if (widget.embedded)
            _embeddedBar(active)
          else if (_entries.length > 1)
            _switcherBar(active),
          // 进页就是分类条＋封面网格，不再二次跳转
          // （2026-12-03 用户令）。
          Expanded(
            child: MountedLibraryBrowser(
              key: ValueKey('local-db-browser-${active.path}'),
              entry: active,
              repository: widget.repository,
              store: widget.store,
              searchController: widget.searchController,
            ),
          ),
        ],
      );
    }
    if (widget.embedded) return content;
    return Scaffold(
      backgroundColor: Neon.bg,
      appBar: AppBar(
        backgroundColor: Neon.bg,
        foregroundColor: Neon.text,
        elevation: 0,
        // 2026-12-03 用户令：本页不显示「本地数据库」标题。
        title: const SizedBox.shrink(),
        actions: [_menuButton()],
      ),
      body: content,
    );
  }

  /// 内嵌形态的顶部细条：左侧是多库切换胶囊（单库时留空
  /// 占位、高度与胶囊条一致），右侧是 ⋮ 菜单——独立形态挂
  /// 在 AppBar 上的那颗，内嵌时随内容走（添加挂载库/数据
  /// 库管理/取消挂载/切换库都在里面）。
  Widget _embeddedBar(MountedLibraryEntry active) {
    return Row(
      children: [
        Expanded(
          child: _entries.length > 1
              ? _switcherBar(active)
              : const SizedBox(height: 40),
        ),
        _menuButton(),
      ],
    );
  }

  /// 右上角菜单：添加 / 管理 / 取消挂载 / 切换库，都收在这
  /// 一颗里，页面上不出标题、不出库名。
  Widget _menuButton() {
    return PopupMenuButton<String>(
      key: const ValueKey('local-db-menu'),
      enabled: !_busy,
      icon: const Icon(Icons.more_vert),
      tooltip: '更多',
      onSelected: (value) {
        if (value == 'add') {
          unawaited(_addMount());
        } else if (value == 'manage') {
          unawaited(_openManage());
        } else if (value == 'unmount') {
          final active = _activeEntry;
          if (active != null) unawaited(_unmount(active));
        } else if (value.startsWith('switch:')) {
          setState(() => _selectedPath = value.substring('switch:'.length));
        }
      },
      itemBuilder: (context) => [
        const PopupMenuItem<String>(
          value: 'add',
          child: Text('添加挂载库（选 .db 文件）'),
        ),
        PopupMenuItem<String>(
          value: 'manage',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('数据库管理（导入 / 激活 / 删除）'),
              if (_mainPath.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    '女优主库：${path.basename(_mainPath)}'
                    '${_sizeText(_mainSize).isEmpty ? '' : '（${_sizeText(_mainSize)}）'}',
                    style: TextStyle(color: Neon.textDim, fontSize: 11),
                  ),
                ),
            ],
          ),
        ),
        if (_entries.isNotEmpty)
          const PopupMenuItem<String>(value: 'unmount', child: Text('取消挂载当前库')),
        for (final entry in _entries)
          if (entry.path != _activeEntry?.path)
            PopupMenuItem<String>(
              value: 'switch:${entry.path}',
              child: Text('切换到 ${entry.name}'),
            ),
      ],
    );
  }

  /// 挂了多个库时才出这一条细胶囊行，用来换库（库名只在这里
  /// 出现，单库时不显示）。
  Widget _switcherBar(MountedLibraryEntry active) {
    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
        children: [
          for (final entry in _entries)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text(entry.name),
                selected: entry.path == active.path,
                onSelected: (_) => setState(() => _selectedPath = entry.path),
                labelStyle: const TextStyle(fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }

  /// 一个库都没有时的空态：只给两条路（挂一个 / 进管理导入），
  /// 不放标题卡片。
  Widget _emptyState() {
    return Center(
      key: const ValueKey('local-db-empty'),
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.storage_rounded, color: Neon.textDim, size: 40),
            const SizedBox(height: 14),
            Text(
              '还没有挂载库',
              style: TextStyle(
                color: Neon.text,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '挂一份 .db 进来，这里就直接按分类铺标题和封面，能播；'
              '不搬数据，只登记路径直读。',
              textAlign: TextAlign.center,
              style: TextStyle(color: Neon.textDim, fontSize: 12),
            ),
            const SizedBox(height: 18),
            FilledButton(
              key: const ValueKey('local-db-mount-add'),
              onPressed: _busy ? null : () => unawaited(_addMount()),
              child: const Text('添加挂载库（选 .db 文件）'),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              key: const ValueKey('local-db-manage'),
              onPressed: _busy ? null : () => unawaited(_openManage()),
              child: const Text('数据库管理（导入 / 激活 / 删除）'),
            ),
          ],
        ),
      ),
    );
  }
}
