import 'package:flutter/material.dart';

import 'actress_database.dart';
import 'actress_detail_page.dart';
import 'actress_json_fallback.dart' show normalizeActressJsonName;
import 'actress_models.dart';
import 'actress_widgets.dart';
import 'javdb_api.dart';
import 'javdb_view.dart';
import 'actress_adapter_repository.dart';
import 'actress_adapter_store.dart';

/// 女优排行榜（2026-11-29 用户令：榜单也合并）：本地库榜单
/// 与 JavDB 榜单合并成一份显示，口径与本模块其它合并一致
/// ——本地在前、JavDB 独有的接后、同名只留一份（本地那份）。
///
/// 本地榜排序口径（原有，不变）：综合分 = 名气分 + 作品分，
/// 名气分取 MissAV 排行名次换算（第 1 名 1000 分，逐名减 1，
/// 1000 名开外 0 分）+ 潮流“推荐”加 50 分，作品分取显示作
/// 品数封顶 500；同分按实际作品数、再按名字排。数据直接读
/// 本地库，不联网。
///
/// JavDB 榜取数路：已实证的演员列表接口 api/v1/actors?
/// type=0（见 javdb_api.dart 文件头），按 JavDB 返回顺序取
/// 前 3 页——那个顺序就是 JavDB 自己的演员榜呈现顺序。
/// AvPlay 接口图里另有 api/v1/rankings 一名，但返回结构无
/// 实证、本机连不上 JavDB 真网验不了形，本批不盲接。JavDB
/// 部分取不到（抛错/回空）时如实标注「没取到」，本地榜照
/// 常显示，不拿本地数据冒充、也不整榜空白。合并段不带来源
/// 角标（2026-11-29 合并后一张脸令），名次连续编号。
/// 性别筛是本地库口径，JavDB 演员性别映射未实证，合并段
/// 只在「全部」下接。
class ActressRankingPage extends StatefulWidget {
  const ActressRankingPage({
    super.key,
    required this.repository,
    required this.store,
    required this.database,
    this.javdbClient,
  });

  final AppRepository repository;
  final LocalStore store;
  final ActressDatabase database;

  /// 测试注入：JavDB 榜客户端；不传时现建真客户端。
  final JavdbApiClient? javdbClient;

  @override
  State<ActressRankingPage> createState() => _ActressRankingPageState();
}

class _ActressRankingPageState extends State<ActressRankingPage> {
  var _persons = <ActressPerson>[];
  var _loading = true;
  var _sex = ActressSexFilter.all;
  var _generation = 0;

  /// JavDB 合并段（本地榜之后、同名去重后的 JavDB 独有演员）。
  var _javdbActors = <JavdbActor>[];
  var _javdbLoading = false;

  /// JavDB 部分没取到（抛错或回空）：如实标注，不冒充。
  var _javdbMissing = false;

  late final JavdbApiClient _client = widget.javdbClient ?? JavdbApiClient();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() => _loading = true);
    final persons = await widget.database.allPersonsForRanking(sex: _sex);
    if (!mounted || generation != _generation) return;
    setState(() {
      _persons = persons;
      _loading = false;
      _javdbActors = const [];
      _javdbMissing = false;
    });
    if (_sex != ActressSexFilter.all) return;
    setState(() => _javdbLoading = true);
    final actors = await _fetchJavdbRanking();
    if (!mounted || generation != _generation) return;
    setState(() {
      _javdbLoading = false;
      if (actors == null) {
        _javdbMissing = true;
        return;
      }
      // 同名去重（与名单合并同一归一口径：本名与别名都认）：
      // 本地榜里已有的演员只留本地那份，JavDB 独有的接后。
      final localKeys = <String>{
        for (final person in persons)
          normalizeActressJsonName(person.displayName),
        for (final person in persons)
          for (final alias in person.aliases)
            normalizeActressJsonName(alias),
      }..remove('');
      _javdbActors = [
        for (final actor in actors)
          if (!localKeys.contains(normalizeActressJsonName(actor.name)))
            actor,
      ];
    });
  }

  /// JavDB 榜取数：演员列表接口按返回顺序取前 3 页；抛错
  /// 或全空回 null（页面标注没取到）。
  Future<List<JavdbActor>?> _fetchJavdbRanking() async {
    try {
      final all = <JavdbActor>[];
      for (var page = 1; page <= 3; page++) {
        final rows = await _client.actors(page: page);
        if (rows.isEmpty) break;
        all.addAll(rows);
      }
      return all.isEmpty ? null : all;
    } catch (_) {
      return null;
    }
  }

  void _setSex(ActressSexFilter sex) {
    if (sex == _sex) return;
    setState(() => _sex = sex);
    _load();
  }

  void _openPerson(ActressPerson person) {
    Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => ActressDetailPage(
          localId: person.localId,
          repository: widget.repository,
          store: widget.store,
          database: widget.database,
          javdbClient: JavdbApiClient(),
        ),
      ),
    );
  }

  void _openJavdbActor(JavdbActor actor) {
    Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => JavdbActorPage(
          actor: actor,
          client: _client,
          repository: widget.repository,
          store: widget.store,
          database: widget.database,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.emoji_events_outlined),
            SizedBox(width: 8),
            Text('演员排行榜'),
          ],
        ),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Row(
              children: [
                ChoiceChip(
                  label: const Text('全部'),
                  selected: _sex == ActressSexFilter.all,
                  onSelected: (_) => _setSex(ActressSexFilter.all),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: const Text('女'),
                  selected: _sex == ActressSexFilter.female,
                  onSelected: (_) => _setSex(ActressSexFilter.female),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: const Text('男'),
                  selected: _sex == ActressSexFilter.male,
                  onSelected: (_) => _setSex(ActressSexFilter.male),
                ),
                const Spacer(),
                Flexible(
                  child: Text(
                    '本地在前 · JavDB 接后',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(child: _buildBody(colors)),
        ],
      ),
    );
  }

  Widget _buildBody(ColorScheme colors) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_persons.isEmpty && _javdbActors.isEmpty && !_javdbMissing) {
      return Center(
        child: Text(
          '暂无排行数据',
          style: TextStyle(color: colors.onSurfaceVariant),
        ),
      );
    }
    // 尾行：JavDB 段加载中一行提示；没取到一行如实标注 +
    // 重试（本地榜照常在上面，不整榜空白、不冒充）。
    final footerCount = (_javdbLoading || _javdbMissing) ? 1 : 0;
    return ListView.builder(
      key: const ValueKey('actress-ranking-list'),
      itemCount: _persons.length + _javdbActors.length + footerCount,
      itemBuilder: (context, index) {
        if (index < _persons.length) {
          final person = _persons[index];
          final rank = index + 1;
          return ListTile(
            key: ValueKey('actress-rank-$rank'),
            leading: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _RankBadge(rank: rank),
                const SizedBox(width: 12),
                ActressAvatar(
                  avatarUrl: person.avatarUrl,
                  name: person.displayName,
                ),
              ],
            ),
            title: Text(person.displayName),
            subtitle: Text('作品 ${person.displayWorks} 部'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => _openPerson(person),
          );
        }
        final javdbIndex = index - _persons.length;
        if (javdbIndex < _javdbActors.length) {
          final actor = _javdbActors[javdbIndex];
          final rank = index + 1;
          return ListTile(
            key: ValueKey('actress-rank-javdb-${actor.id}'),
            leading: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _RankBadge(rank: rank),
                const SizedBox(width: 12),
                ActressAvatar(avatarUrl: actor.avatarUrl, name: actor.name),
              ],
            ),
            title: Text(actor.name),
            subtitle: actor.videosCount > 0
                ? Text('作品 ${actor.videosCount} 部')
                : null,
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => _openJavdbActor(actor),
          );
        }
        // 尾行（JavDB 段状态）。
        if (_javdbLoading) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Center(
              child: Text(
                'JavDB 榜单加载中…',
                style: TextStyle(
                  color: colors.onSurfaceVariant,
                  fontSize: 12,
                ),
              ),
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                'JavDB 榜单暂时没取到，本次只显示本地榜单',
                style: TextStyle(
                  fontSize: 12,
                  color: colors.onSurfaceVariant,
                ),
              ),
              TextButton(
                key: const ValueKey('actress-ranking-javdb-retry'),
                onPressed: _load,
                child: const Text('重试'),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 名次徽标：前三名金/银/铜底色区分，其余只显示名次数字。
class _RankBadge extends StatelessWidget {
  const _RankBadge({required this.rank});

  final int rank;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final Color? background;
    final Color? foreground;
    switch (rank) {
      case 1:
        background = const Color(0xFFD4A017);
        foreground = Colors.white;
      case 2:
        background = const Color(0xFF9AA0A6);
        foreground = Colors.white;
      case 3:
        background = const Color(0xFFB07A4F);
        foreground = Colors.white;
      default:
        background = null;
        foreground = null;
    }
    return SizedBox(
      width: 28,
      child: Center(
        child: background == null
            ? Text(
                '$rank',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: colors.onSurfaceVariant,
                ),
              )
            : CircleAvatar(
                radius: 13,
                backgroundColor: background,
                child: Text(
                  '$rank',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: foreground,
                  ),
                ),
              ),
      ),
    );
  }
}
