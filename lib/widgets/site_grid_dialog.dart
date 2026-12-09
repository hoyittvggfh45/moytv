// 演员库移植垫片：站点网格条目类型（whos 爬取长按入口用）。
// 鸿蒙视界的站点选择弹窗本体是宿主影视区件，演员库只借
// 条目类型；魔蚁站点选择走宿主自己的弹窗。

class SiteGridEntry {
  const SiteGridEntry({required this.id, required this.name});
  final String id;
  final String name;
}
