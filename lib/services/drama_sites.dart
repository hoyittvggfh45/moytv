// 演员库移植垫片：站分类类型照鸿蒙视界版；站表本体走魔蚁
// SourceSite 注册表（见 source_registry 垫片）。

class DramaSiteCategory {
  final String id;
  final String name;
  final String parentId;
  final String path;
  final Map<String, String> extra;

  const DramaSiteCategory(
    this.id,
    this.name, {
    this.parentId = '',
    this.path = '',
    this.extra = const {},
  });
}

/// 短剧站判定（鸿蒙口径的魔蚁等价）：魔蚁站表以 section 分区，
// 注册表垫片按 section 判定，本函数只作名字兜底。
bool isShortDramaSite(String id, String name) => false;
