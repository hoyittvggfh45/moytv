// 演员库移植垫片：鸿蒙视界站内容客户端接口（类型照搬），
// 实现走魔蚁宿主 AppRepository（NativeRepository 的
// categories/catalog/detail/resolve/searchProgress 同链），
// whos 爬取与跨站探活拿到的就是魔蚁真站数据。

import '../core_bridge.dart';
import '../models.dart';
import 'drama_playback.dart';
import 'drama_sites.dart';

export 'drama_sites.dart' show DramaSiteCategory;

class DramaSiteItem {
  final String id;
  final String title;
  final String cover;
  final String remark;
  final String colType;
  final Map<String, String> picHeaders;
  final String kind;
  final String folderId;
  final String category;

  bool get isActressFolder =>
      kind == 'folder' &&
      RegExp(r'女优|女優|演员|演員|actress|model', caseSensitive: false)
          .hasMatch(category);

  const DramaSiteItem({
    required this.id,
    required this.title,
    required this.cover,
    this.remark = '',
    this.colType = '',
    this.picHeaders = const {},
    this.kind = '',
    this.folderId = '',
    this.category = '',
  });

  bool get isFolder => kind == 'folder';
  String get drillId => folderId.isNotEmpty ? folderId : id;
  String get typeName => category;
  Map<String, String> get coverHeaders => picHeaders;
}

class DramaSiteEpisode {
  final String videoId;
  final String title;
  final String seriesId;
  const DramaSiteEpisode({
    required this.videoId,
    required this.title,
    this.seriesId = '',
  });
}

class DramaSiteDetail {
  final String id;
  final String title;
  final String cover;
  final String synopsis;
  final Map<String, String> extra;
  final List<String> stills;
  final List<DramaSiteEpisode> episodes;
  final List<DramaSiteItem> works;

  const DramaSiteDetail({
    required this.id,
    required this.title,
    required this.cover,
    this.synopsis = '',
    this.extra = const {},
    this.stills = const [],
    required this.episodes,
    this.works = const [],
  });
}

class DramaSiteCatalogPage {
  final List<DramaSiteItem> items;
  final bool hasMore;
  const DramaSiteCatalogPage({required this.items, required this.hasMore});
}

abstract class DramaSiteContentClient {
  Future<List<DramaSiteCategory>> categories();
  Future<DramaSiteCatalogPage> catalog(String categoryId, int page);
  Future<DramaSiteDetail> detail(String seriesId);
  Future<DramaPlaySource> playSource(DramaSiteEpisode episode);
  Future<List<DramaSiteItem>> search(String query) async => const [];
}

/// 魔蚁仓储-backed 站客户端：一个站 id 一台。
class RepositoryDramaSiteClient extends DramaSiteContentClient {
  RepositoryDramaSiteClient(this.siteId, {AppRepository? repository})
    : _repository = repository ?? NativeRepository();

  final String siteId;
  final AppRepository _repository;

  DramaSiteItem _item(Drama drama) => DramaSiteItem(
    id: drama.id,
    title: drama.title,
    cover: drama.cover,
    remark: drama.description,
    kind: drama.kind == 'video' ? '' : drama.kind,
    folderId: drama.folderId,
    category: drama.category,
  );

  @override
  Future<List<DramaSiteCategory>> categories() async {
    final rows = await _repository.categories(siteId);
    return [for (final row in rows) DramaSiteCategory(row.id, row.name)];
  }

  @override
  Future<DramaSiteCatalogPage> catalog(String categoryId, int page) async {
    final result = await _repository.catalog(
      siteId,
      page: page,
      category: categoryId,
    );
    return DramaSiteCatalogPage(
      items: [for (final drama in result.items) _item(drama)],
      hasMore: result.hasMore,
    );
  }

  @override
  Future<List<DramaSiteItem>> search(String query) async {
    final result = await _repository.catalog(siteId, query: query);
    return [for (final drama in result.items) _item(drama)];
  }

  @override
  Future<DramaSiteDetail> detail(String seriesId) async {
    final loaded = await _repository.detail(
      Drama(id: seriesId, source: siteId, title: ''),
    );
    return DramaSiteDetail(
      id: loaded.drama.id,
      title: loaded.drama.title,
      cover: loaded.drama.cover,
      synopsis: loaded.drama.description,
      extra: {
        if (loaded.drama.category.isNotEmpty)
          'type_name': loaded.drama.category,
      },
      stills: loaded.stills,
      episodes: [
        for (final episode in loaded.episodes)
          DramaSiteEpisode(
            videoId: episode.id,
            title: episode.title,
            seriesId: loaded.drama.id,
          ),
      ],
      works: [for (final drama in loaded.related) _item(drama)],
    );
  }

  @override
  Future<DramaPlaySource> playSource(DramaSiteEpisode episode) async {
    final plan = await _repository.resolve(
      Drama(id: episode.seriesId, source: siteId, title: ''),
      Episode({'id': episode.videoId, 'title': episode.title}, 1),
    );
    return DramaPlaySource(url: plan.url, headers: plan.headers);
  }
}
