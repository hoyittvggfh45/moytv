import 'package:flutter/material.dart';

import 'javdb_api.dart';

/// 详情页底部 JavDB 三页签面板（2026-11-28 用户令，照 AvPlay
/// 详情页底部面板 DetailBottomPanel 的信息结构）：页签固定序
/// 评论 → 相关清单 → 在线播放（AvPlay 枚举 DetailBottomTab
/// 硬证据），主题用本树自己的。
///
/// 数据口径：
/// - 评论与相关清单是 JavDB 数据，由详情页按番号解析到 JavDB
///   作品后取回传入；没取到/没数据对应页签就不出现，绝不编造。
/// - 评论里分享的磁力链接就是评论文本的一部分，照原文纯文本
///   显示（AvPlay 同形态）。
/// - 在线播放页签体由调用方整件传入（可空）：2026-11-29
///   用户令跨站线路名单整体隐藏、搜线改后台自动跑后，详情
///   页不再传它，面板只剩评论/相关清单两页签；传入时照旧
///   以 IndexedStack 常驻（切页签不卸载）。
/// 演员库作品与片库站点作品共用同一详情页（DetailScreen），
/// 两边进面板都是这一件；无番号的普通影视由调用方拦在面板
/// 之外（面板根本不出现）。
class JavdbDetailPanel extends StatefulWidget {
  const JavdbDetailPanel({
    super.key,
    required this.reviews,
    required this.relatedLists,
    this.onlineLines,
    required this.reviewsSort,
    required this.onReviewsSortChanged,
    required this.stillImage,
  });

  /// JavDB 评论（按当前排序取回的一页）；空 = 评论页签不出现。
  final List<JavdbReview> reviews;

  /// 收录了这部作品的 JavDB 清单；空 = 清单页签不出现。
  final List<JavdbRelatedList> relatedLists;

  /// 在线播放页签体；为空 = 在线播放页签不出现。
  final Widget? onlineLines;

  /// 评论当前排序：hotly（热门）/ recently（最新），照 AvPlay
  /// JavDbReviewSort 两值。
  final String reviewsSort;

  /// 点评论页签里的排序切换时回调（调用方按新序重取评论）。
  final ValueChanged<String> onReviewsSortChanged;

  /// 详情页的图片显示件（JavDB 图床地址要过 XOR 解密，调用方
  /// 注入自己的实现，评论头像与剧照共用同一条路）。
  final Widget Function(String url) stillImage;

  @override
  State<JavdbDetailPanel> createState() => _JavdbDetailPanelState();
}

class _JavdbDetailPanelState extends State<JavdbDetailPanel> {
  /// 当前选中的页签 id；数据后到导致页签集合变化时，选中项
  /// 不在了就落回第一个可用页签（按 AvPlay 固定序）。
  String? _selected;

  @override
  Widget build(BuildContext context) {
    final tabs = <(String, String)>[
      if (widget.reviews.isNotEmpty) ('comments', '评论'),
      if (widget.relatedLists.isNotEmpty) ('lists', '相关清单'),
      if (widget.onlineLines != null) ('playback', '在线播放'),
    ];
    final selected = tabs.any((tab) => tab.$1 == _selected)
        ? _selected!
        : tabs.first.$1;
    final bodies = <Widget>[
      if (widget.reviews.isNotEmpty) _commentsBody(context),
      if (widget.relatedLists.isNotEmpty) _listsBody(context),
      if (widget.onlineLines != null) widget.onlineLines!,
    ];
    final selectedIndex = tabs.indexWhere((tab) => tab.$1 == selected);
    return Column(
      key: const ValueKey('javdb-detail-panel'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _tabBar(context, tabs, selected),
        const Divider(height: 1),
        IndexedStack(index: selectedIndex, children: bodies),
      ],
    );
  }

  Widget _tabBar(
    BuildContext context,
    List<(String, String)> tabs,
    String selected,
  ) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
      child: Row(
        children: [
          for (final tab in tabs)
            InkWell(
              key: ValueKey('javdb-panel-tab-${tab.$1}'),
              onTap: () => setState(() => _selected = tab.$1),
              child: Padding(
                padding: const EdgeInsets.only(right: 22),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      tab.$2,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: tab.$1 == selected
                            ? FontWeight.w700
                            : FontWeight.w400,
                        color: tab.$1 == selected
                            ? colors.primary
                            : colors.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Container(
                      height: 3,
                      width: 26,
                      decoration: BoxDecoration(
                        color: tab.$1 == selected
                            ? colors.primary
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 评论页签：排序行（照 AvPlay 形态「排序方式 热门⇅」，点
  /// 按在热门/最新间切换、回调重取）+ 评论列表（头像、昵称、
  /// 看过 N 部影片、原文、日期、点赞数；只读，不做发表/点赞
  /// 交互，点赞数只展示）。
  Widget _commentsBody(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final hot = widget.reviewsSort != 'recently';
    return Padding(
      key: const ValueKey('javdb-reviews-section'),
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                '排序方式',
                style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
              ),
              const Spacer(),
              InkWell(
                key: const ValueKey('javdb-reviews-sort'),
                onTap: () =>
                    widget.onReviewsSortChanged(hot ? 'recently' : 'hotly'),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      hot ? '热门' : '最新',
                      style: TextStyle(
                        color: colors.onSurfaceVariant,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(width: 2),
                    Icon(
                      Icons.swap_vert,
                      size: 16,
                      color: colors.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '来源：JavDB',
            style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
          ),
          const SizedBox(height: 12),
          for (final review in widget.reviews) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _avatar(review),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              review.username.isEmpty ? '匿名' : review.username,
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (review.watchedCount > 0) ...[
                            const SizedBox(width: 8),
                            Text(
                              '看过${review.watchedCount}部影片',
                              style: TextStyle(
                                color: colors.onSurfaceVariant,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        review.content,
                        style: const TextStyle(fontSize: 13.5),
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          if (review.createdAt.isNotEmpty)
                            Text(
                              review.createdAt.length > 10
                                  ? review.createdAt.substring(0, 10)
                                  : review.createdAt,
                              style: TextStyle(
                                color: colors.onSurfaceVariant,
                                fontSize: 12,
                              ),
                            ),
                          const Spacer(),
                          if (review.likes > 0) ...[
                            Icon(
                              Icons.thumb_up_outlined,
                              size: 13,
                              color: colors.onSurfaceVariant,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '${review.likes}',
                              style: TextStyle(
                                color: colors.onSurfaceVariant,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
          ],
        ],
      ),
    );
  }

  Widget _avatar(JavdbReview review) {
    if (review.avatarUrl.isNotEmpty) {
      return ClipOval(
        child: SizedBox(
          width: 36,
          height: 36,
          child: widget.stillImage(review.avatarUrl),
        ),
      );
    }
    return CircleAvatar(
      radius: 18,
      child: Text(
        review.username.isEmpty
            ? '?'
            : String.fromCharCode(review.username.runes.first),
      ),
    );
  }

  /// 相关清单页签：逐条列清单名（照 AvPlay 形态：清单图标 +
  /// 清单名），只列接口真返回的，不点开、不编造。
  Widget _listsBody(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      key: const ValueKey('javdb-related-lists-section'),
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '来源：JavDB',
            style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
          ),
          const SizedBox(height: 6),
          for (final list in widget.relatedLists)
            Padding(
              key: ValueKey(
                'javdb-related-list-${list.id.isNotEmpty ? list.id : list.name}',
              ),
              padding: const EdgeInsets.symmetric(vertical: 7),
              child: Row(
                children: [
                  Icon(
                    Icons.list_alt_outlined,
                    size: 20,
                    color: colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      list.name,
                      style: const TextStyle(fontSize: 14),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
