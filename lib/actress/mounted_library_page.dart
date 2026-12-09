// 挂载库浏览页（2026-11-29 挂载库批）：分类条＋封面标题
// 卡网格。数据只来自挂载库读取器的四样（分类/标题/封面/
// 播放链接），叠加覆盖层里已修过的字段（标题/封面替换值
// 优先）。点卡进详情页（播放与补全都在详情页）。与女优库
// 严格分开：不进演员库名单/分类/搜索，标题明写「挂载库」。

import 'dart:async';

import 'package:flutter/material.dart';

import 'actress_adapter_repository.dart';
import 'actress_adapter_store.dart';
import 'actress_db_link_rewrite.dart';
import 'mounted_library.dart';
import 'mounted_library_detail_page.dart';

typedef MountedReaderOpener =
    Future<MountedOpenResult> Function(String path);

/// 挂载库浏览器（分类条＋封面卡网格），**不带 Scaffold/标题**。
///
/// 2026-12-03 用户令：「本地数据库打开不要跳转页面，和女优那边
/// 一样显示挂载 db 的分类数据，本地数据库标题名称不用显示」——
/// 本组件就是给「本地数据库」页直接内嵌用的那一块，进页即见
/// 分类条与封面网格，不再二次跳转。
class MountedLibraryBrowser extends StatefulWidget {
  const MountedLibraryBrowser({
    super.key,
    required this.entry,
    required this.repository,
    required this.store,
    this.readerOpener,
    this.overlayStore,
    this.searchController,
  });

  final MountedLibraryEntry entry;
  final AppRepository repository;
  final LocalStore store;

  // —— 测试注入口 ——
  final MountedReaderOpener? readerOpener;
  final MountedOverlayStore? overlayStore;

  /// 外部搜索框（2027-01 用户令）：本页不再自带输入框，搜索栏
  /// 用演员库顶栏那一条（宿主传进来同一个 controller），输入即
  /// 防抖重查。不传时本页不出搜索框、也没有搜索能力。
  final TextEditingController? searchController;

  @override
  State<MountedLibraryBrowser> createState() => _MountedLibraryBrowserState();
}

/// 挂载库独立页：标题（挂载库 · 库名）＋浏览器本体。
/// 本地数据库页现在直接内嵌浏览器，不再走这一页。
class MountedLibraryPage extends StatefulWidget {
  const MountedLibraryPage({
    super.key,
    required this.entry,
    required this.repository,
    required this.store,
    this.readerOpener,
    this.overlayStore,
  });

  final MountedLibraryEntry entry;
  final AppRepository repository;
  final LocalStore store;

  // —— 测试注入口 ——
  final MountedReaderOpener? readerOpener;
  final MountedOverlayStore? overlayStore;

  @override
  State<MountedLibraryPage> createState() => _MountedLibraryPageState();
}

class _MountedLibraryPageState extends State<MountedLibraryPage> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('挂载库 · ${widget.entry.name}')),
      body: MountedLibraryBrowser(
        entry: widget.entry,
        repository: widget.repository,
        store: widget.store,
        readerOpener: widget.readerOpener,
        overlayStore: widget.overlayStore,
      ),
    );
  }
}

class _MountedLibraryBrowserState extends State<MountedLibraryBrowser> {
  static const _pageSize = 60;

  MountedLibraryReader? _reader;
  String? _error;
  bool _loading = true;
  List<({String name, int count})> _categories = const [];
  String? _selectedCategory;

  /// 二级分类（只有外来适配格式有）：选中一级后才拉，
  /// 通用库恒空、第二行分类片不出。
  List<({String name, int count})> _subCategories = const [];
  String? _selectedSubCategory;

  /// 女优行（只有外来适配格式按规则提得出）：名字＋作
  /// 品数，点片按女优筛作品。通用库恒空、整行不出。
  List<({String name, int count})> _actresses = const [];
  String? _selectedActress;

  /// 搜索词（番号/标题/女优名，读取面三面搜）：2027-01 起
  /// 输入框不再挂在本页（用户令：上面已有全局搜索栏，这里
  /// 那条多余），改由宿主顶栏同一个 controller 传进来、边打
  /// 边防抖重查。
  String _query = '';
  Timer? _searchDebounce;

  TextEditingController? get _externalSearch => widget.searchController;

  List<MountedLibraryItem> _items = const [];
  Map<String, MountedRowOverlay> _overlays = const {};
  bool _loadingMore = false;

  /// 整页（首屏/切分类）加载中：为真时列表区出转圈，不出
  /// 「这个分类下没有作品」——那句只在加载完成且确实为空
  /// 时才许出（2026-12-04 用户录屏令：切分类先闪空态再出
  /// 内容是 bug）。只由整页加载的两个发起方（_open /
  /// _selectCategory）置位与清除，翻页加载不碰。
  bool _pageLoading = false;
  bool _hasMore = true;
  final ScrollController _scrollController = ScrollController();

  MountedOverlayStore get _overlayStore =>
      widget.overlayStore ?? MountedOverlayStore.instance;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _externalSearch?.addListener(_onExternalSearchChanged);
    unawaited(_open());
  }

  /// 宿主顶栏搜索框变了：防抖 280ms 再查，边打边搜不打断输入
  /// （用户令「要快」）。空词立刻回全量。
  void _onExternalSearchChanged() {
    final controller = _externalSearch;
    if (controller == null) return;
    final next = controller.text.trim();
    _searchDebounce?.cancel();
    if (next.isEmpty) {
      if (_query.isEmpty) return;
      unawaited(_submitSearch(''));
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 280), () {
      unawaited(_submitSearch(next));
    });
  }

  @override
  void dispose() {
    _externalSearch?.removeListener(_onExternalSearchChanged);
    _searchDebounce?.cancel();
    _scrollController.dispose();
    unawaited(_reader?.close() ?? Future<void>.value());
    super.dispose();
  }

  /// 首屏每一步的超时上限（2026-11-30 挂载两 bug 自
  /// 查）：外来库再大再怪，首屏查询也必须有界——超时或
  /// 抛错都落中文原因＋重试，不许无限转圈。
  static const _openTimeout = Duration(seconds: 30);

  /// 打开前先核一眼这份库还带不带老域名（2026-12-07 用户令：
  /// 重新挂载/覆盖安装后又变回老域名，还得手换）。上次手动换过
  /// 哪个新域名就照它自动补一次，换完把列表重开一遍拿新链接。
  /// 后台跑、失败静默——手动换域名入口照旧在数据库管理页。
  var _healAttempted = false;

  Future<void> _healLegacyLinks() async {
    if (_healAttempted) return;
    _healAttempted = true;
    try {
      final outcome = await const ActressDbLinkRewriter()
          .autoReapplyIfNeeded(dbPath: widget.entry.path);
      if (outcome == null || !mounted) return;
      await _reader?.close();
      _reader = null;
      await _open();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '这份库还带着 ${outcome.oldHost} 的老链接，'
            '已自动换成 ${outcome.newHost}（${outcome.totalChanged} 行）',
          ),
        ),
      );
    } catch (_) {
      // 自动补换失败不打扰用户。
    }
  }

  Future<void> _open() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    // 与首屏加载并行：库大时这一趟要走满整个文件，不能挡列表。
    if (!_healAttempted) unawaited(_healLegacyLinks());
    try {
      final opener = widget.readerOpener ?? MountedLibraryReader.open;
      final result = await opener(widget.entry.path).timeout(_openTimeout);
      if (!mounted) return;
      if (!result.isOk) {
        setState(() {
          _loading = false;
          _error = result.error ?? '这个数据库读不出来';
        });
        return;
      }
      _reader = result.reader;
      final overlays = await _overlayStore
          .forMount(widget.entry.path)
          .timeout(_openTimeout);
      if (!mounted) return;
      setState(() {
        _overlays = overlays;
        _loading = false;
        _pageLoading = true;
      });
      // 首屏口径（2026-12-04 用户录屏令）：第一页作品先行、
      // 分类计数后补。改前这里先 await categories()——那是
      // 对全作品表 GROUP BY + COUNT(*) 的全表聚合（见
      // MountedLibraryReader.categories），大库上最贵的一
      // 步却排在 LIMIT 60 的第一页之前，列表必须等它算完
      // 才出（录屏实证进页转圈约 19 秒、计数在列表出来之
      // 后才刷上）。改后计数异步补，晚到只是分类片晚一点
      // 带数字，不挡列表。
      await _loadPage(reset: true);
      if (!mounted) return;
      setState(() => _pageLoading = false);
      unawaited(_loadCategories());
    } on TimeoutException {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '读取这个数据库超时了，可能是文件太大或已经损坏。'
            '可以点重试，或换一个库文件。';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '这个数据库读不出来，可能已经损坏。可以点重试，或换一个库文件。';
      });
    }
  }

  /// 分类计数后补（见 _open 的首屏口径）：算完才挂上分类
  /// 条；算不出/超时就只留列表（分类条不出），不报错、不
  /// 挡已先行的第一页作品。
  Future<void> _loadCategories() async {
    final reader = _reader;
    if (reader == null) return;
    try {
      final categories = await reader.categories().timeout(_openTimeout);
      if (!mounted) return;
      setState(() => _categories = categories);
    } catch (_) {
      // 计数补不上静默：列表已出，分类条缺省不出。
    }
    // 女优行同口径后补（只有外来适配库有）：算不出/超时
    // 就不出女优行，不挡列表与分类。
    try {
      final actresses = await reader.actresses().timeout(_openTimeout);
      if (!mounted) return;
      setState(() => _actresses = actresses);
    } catch (_) {
      // 静默：女优行缺省不出。
    }
  }

  /// 二级分类后补：选中一级分类后才拉（通用库回空、第
  /// 二行不出）。拉回时一级已切换就丢弃，不串位。
  Future<void> _loadSubCategories(String mainCategory) async {
    final reader = _reader;
    if (reader == null) return;
    try {
      final subs = await reader
          .subCategories(mainCategory)
          .timeout(_openTimeout);
      if (!mounted || _selectedCategory != mainCategory) return;
      setState(() => _subCategories = subs);
    } catch (_) {
      // 静默：二级行缺省不出。
    }
  }

  Future<void> _loadPage({required bool reset}) async {
    final reader = _reader;
    if (reader == null || _loadingMore) return;
    if (!reset && !_hasMore) return;
    _loadingMore = true;
    try {
      final rows = await reader
          .items(
            category: _selectedCategory,
            subCategory: _selectedSubCategory,
            actress: _selectedActress,
            query: _query,
            offset: reset ? 0 : _items.length,
            limit: _pageSize,
          )
          .timeout(_openTimeout);
      if (!mounted) return;
      final withOverlay = [
        for (final row in rows) row.withOverlay(_overlays[row.rowKey]),
      ];
      setState(() {
        _items = reset ? withOverlay : [..._items, ...withOverlay];
        _hasMore = rows.length >= _pageSize;
      });
    } on TimeoutException {
      // 首屏超时如实报中文原因（不许无限转圈/静默空白）；
      // 翻页超时保留已出列表，不打断浏览。
      if (!mounted) return;
      if (reset && _items.isEmpty) {
        setState(() {
          _error = '读取作品列表超时了，可能是文件太大或已经损坏。'
              '可以点重试，或换一个库文件。';
        });
      }
    } finally {
      _loadingMore = false;
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - 480) {
      unawaited(_loadPage(reset: false));
    }
  }

  Future<void> _selectCategory(String? category) async {
    if (category == _selectedCategory) return;
    setState(() {
      _selectedCategory = category;
      _items = const [];
      _hasMore = true;
      // 加载态先行（2026-12-04 录屏令）：清单先清而新页未
      // 到的这段窗口，列表区只许出转圈，不许闪「这个分类
      // 下没有作品」。
      _pageLoading = true;
      // 换一级分类：二级选择与二级行一并清掉重拉。
      _selectedSubCategory = null;
      _subCategories = const [];
    });
    await _loadPage(reset: true);
    if (!mounted) return;
    setState(() => _pageLoading = false);
    if (category != null) unawaited(_loadSubCategories(category));
  }

  Future<void> _selectSubCategory(String? subCategory) async {
    if (subCategory == _selectedSubCategory) return;
    setState(() {
      _selectedSubCategory = subCategory;
      _items = const [];
      _hasMore = true;
      _pageLoading = true;
    });
    await _loadPage(reset: true);
    if (!mounted) return;
    setState(() => _pageLoading = false);
  }

  /// 点女优片看她的作品（再点「全部」回全量）：与分类
  /// 筛选叠加生效（读取面同一套过滤口径）。
  Future<void> _selectActress(String? actress) async {
    if (actress == _selectedActress) return;
    setState(() {
      _selectedActress = actress;
      _items = const [];
      _hasMore = true;
      _pageLoading = true;
    });
    await _loadPage(reset: true);
    if (!mounted) return;
    setState(() => _pageLoading = false);
  }

  /// 搜索提交（顶栏输入防抖到点/点清除）：换词后从头查，筛选
  /// 条件保留。
  Future<void> _submitSearch(String value) async {
    final query = value.trim();
    if (query == _query) return;
    setState(() {
      _query = query;
      _items = const [];
      _hasMore = true;
      _pageLoading = true;
    });
    await _loadPage(reset: true);
    if (!mounted) return;
    setState(() => _pageLoading = false);
  }

  Future<void> _openDetail(MountedLibraryItem item) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MountedLibraryDetailPage(
          mountPath: widget.entry.path,
          mountName: widget.entry.name,
          item: item,
          repository: widget.repository,
          store: widget.store,
          overlayStore: widget.overlayStore,
        ),
      ),
    );
    if (!mounted) return;
    // 详情页可能刚修了标题/封面/链接：回页刷新覆盖层叠加。
    final overlays = await _overlayStore.forMount(widget.entry.path);
    if (!mounted) return;
    setState(() {
      _overlays = overlays;
      _items = [
        for (final row in _items) row.withOverlay(overlays[row.rowKey]),
      ];
    });
  }

  @override
  Widget build(BuildContext context) => _buildBody(context);

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final error = _error;
    if (error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(error, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => unawaited(_open()),
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 一级分类（2027-01 用户令改版）：原来是一整条横向
        // 滑动分类片，分类一多滑起来卡、还找不到；改成一颗
        // 「分类」按钮，点开弹窗四列网格挑。搜索框整条撤掉
        // （上面演员库顶栏已有全局搜索栏，这里那条多余），
        // 搜索改由顶栏同一个 controller 驱动本页重查。
        if (_categories.isNotEmpty || _query.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 2),
            child: Row(
              children: [
                OutlinedButton.icon(
                  key: const ValueKey('mounted-category-open'),
                  onPressed: () => unawaited(_openCategoryPicker()),
                  icon: const Icon(Icons.grid_view_rounded, size: 16),
                  label: Text(
                    _selectedCategory == null
                        ? '全部分类'
                        : '${_selectedCategory!}',
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                const SizedBox(width: 8),
                if (_selectedCategory != null)
                  TextButton(
                    key: const ValueKey('mounted-category-clear'),
                    onPressed: () => unawaited(_selectCategory(null)),
                    child: const Text('回全部', style: TextStyle(fontSize: 12)),
                  ),
                const Spacer(),
                if (_query.isNotEmpty)
                  Flexible(
                    child: Text(
                      '搜“$_query”',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
              ],
            ),
          ),
        // 二级分类行（只有外来适配格式有，选中一级后才出）。
        if (_subCategories.isNotEmpty)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 4),
            child: Row(
              children: [
                _subCategoryChip('全部', null),
                for (final sub in _subCategories)
                  _subCategoryChip('${sub.name} ${sub.count}', sub.name),
              ],
            ),
          ),
        // 女优行（只有外来适配格式提得出）：按作品数排，
        // 点片看她的作品。片数上限 120 颗（按作品数排序
        // 的前 120 位），其余女优走搜索找。
        if (_actresses.isNotEmpty)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 4),
            child: Row(
              children: [
                const Padding(
                  padding: EdgeInsets.only(right: 8),
                  child: Text('女优', style: TextStyle(fontSize: 12)),
                ),
                _actressChip('全部', null),
                for (final actress in _actresses.take(120))
                  _actressChip(
                    '${actress.name} ${actress.count}',
                    actress.name,
                  ),
              ],
            ),
          ),
        Expanded(
          child: _items.isEmpty
              ? (_pageLoading
                    ? const Center(child: CircularProgressIndicator())
                    : const Center(child: Text('这个分类下没有作品')))
              : GridView.builder(
                  controller: _scrollController,
                  padding: const EdgeInsets.all(12),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childAspectRatio: 0.58,
                  ),
                  itemCount: _items.length,
                  itemBuilder: (context, index) {
                    final item = _items[index];
                    return _MountedWorkCard(
                      item: item,
                      onTap: () => unawaited(_openDetail(item)),
                    );
                  },
                ),
        ),
      ],
    );
  }

  /// 一级分类弹窗（2027-01 用户令）：四列网格一次摊开，点一格直接
  /// 切；不再横向滑动找分类。点「全部」回全量，右上角关掉不切。
  Future<void> _openCategoryPicker() async {
    final pick = await showDialog<_MountedCategoryPick>(
      context: context,
      builder: (dialogContext) {
        final media = MediaQuery.of(dialogContext);
        return Dialog(
          backgroundColor: Theme.of(dialogContext).colorScheme.surface,
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 36),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 460,
              maxHeight: media.size.height * 0.72,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '选择分类',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      IconButton(
                        key: const ValueKey('mounted-category-close'),
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.close, size: 20),
                        onPressed: () => Navigator.of(dialogContext).pop(),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    child: GridView.count(
                      key: const ValueKey('mounted-category-grid'),
                      crossAxisCount: 4,
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      mainAxisSpacing: 8,
                      crossAxisSpacing: 8,
                      childAspectRatio: 2.1,
                      children: [
                        _categoryGridCell(dialogContext, '全部', null),
                        for (final category in _categories)
                          _categoryGridCell(
                            dialogContext,
                            '${category.name} ${category.count}',
                            category.name,
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (!mounted || pick == null) return;
    unawaited(_selectCategory(pick.value));
  }

  /// 弹窗里一格：当前分类高亮，点了就带着分类名关窗。
  Widget _categoryGridCell(
    BuildContext dialogContext,
    String label,
    String? value,
  ) {
    final scheme = Theme.of(dialogContext).colorScheme;
    final selected = _selectedCategory == value;
    return OutlinedButton(
      key: ValueKey('mounted-category-cell-${value ?? 'all'}'),
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        backgroundColor: selected ? scheme.primary.withValues(alpha: 0.16) : null,
        side: BorderSide(color: selected ? scheme.primary : scheme.outlineVariant),
      ),
      onPressed: () =>
          Navigator.of(dialogContext).pop(_MountedCategoryPick(value)),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        style: const TextStyle(fontSize: 12),
      ),
    );
  }

  Widget _subCategoryChip(String label, String? value) {
    final selected = _selectedSubCategory == value;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label, style: const TextStyle(fontSize: 12)),
        selected: selected,
        onSelected: (_) => unawaited(_selectSubCategory(value)),
      ),
    );
  }

  Widget _actressChip(String label, String? value) {
    final selected = _selectedActress == value;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label, style: const TextStyle(fontSize: 12)),
        selected: selected,
        onSelected: (_) => unawaited(_selectActress(value)),
      ),
    );
  }
}

class _MountedWorkCard extends StatelessWidget {
  const _MountedWorkCard({required this.item, required this.onTap});

  final MountedLibraryItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: double.infinity,
                child: MountedCoverImage(url: item.displayCover),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            item.displayTitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, height: 1.25),
          ),
          if (item.category.isNotEmpty || item.actress.isNotEmpty)
            Text(
              // 分类与关联女优同一行（女优只有外来适配格式
              // 的条目才带得出，通用条目恒空、显示不变）。
              [
                item.category,
                item.actress,
              ].where((part) => part.isNotEmpty).join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                color: Theme.of(context).colorScheme.outline,
              ),
            ),
        ],
      ),
    );
  }
}

/// 分类弹窗的返回值：用独立类型区分「选了全部（value 为 null）」和
/// 「关窗没选（pop 回 null）」——两者都可能是 null，不能共用。
class _MountedCategoryPick {
  const _MountedCategoryPick(this.value);

  final String? value;
}
