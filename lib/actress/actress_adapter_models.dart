// 适配层（回移植版）：鸿蒙视界演员库的模型适配层本就是魔蚁
// lib/models.dart 的子集；回魔蚁后直接转出口宿主原类，类型与
// 宿主仓储/本地库完全同一，不再复制一份。
export '../core_bridge.dart' show AppFailure;
export '../models.dart'
    show
        CatalogCategory,
        CatalogPage,
        DetailTag,
        Drama,
        DramaDetail,
        Episode,
        MagnetLink,
        PlaybackPlan,
        SourceSite,
        episodeTitleLooksLikeUrl,
        intValue;
