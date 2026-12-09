/// MissAV 框架分类 → MJV（潮流 chaoliu 蜘蛛）分类的映射
/// （2026-11-30 演员库站点更新批：照火蚁TV 现行换法搬入，
/// 与火蚁 actress_mjv_mapping.dart 同表同值）。
///
/// MJV 与 MissAV 同内容不同站型：演员库的分类框架仍是
/// MissAV 34 类骨架（见 missav_categories.dart，不动），
/// 作品页在线尾段的第一段改为先问 MJV——本表按类目语义
/// 逐项对：映射得上的分类尾段第一段走 MJV（站点 id
/// 'chaoliu'、分类 id 是 chaoliu 蜘蛛的 type_id），映射
/// 不上的不接 MJV 尾段、照旧走 MissAV（逐项记账见本批
/// 报告）。
///
/// 右值形态：`xxx_random/all` 是 MJV 导航分类；`content_
/// news/all` 是每日更新；chinese_category/〈id〉/〈名〉与
/// uncensored_makersr/〈id〉/〈名〉是类型/无码厂商子路径
/// （chaoliu 蜘蛛 categoryContent 的子路径分支按子路径
/// 取数）。
///
/// 本仓消费点：nvku 页尾段链第一段调度（_fetchPrimary
/// StagePage）与女优×分类关联作品页的在线段（_default
/// OnlineLoader）——两处同口径：MJV 第一页取出非空才用，
/// 空/失败回落 MissAV。
library;

/// MJV 类型索引的蜘蛛分类 id：站内没有现成的类型索引
/// 页，chaoliu 蜘蛛把内置类型子项表回吐成文件夹条目
/// （categoryContent 的 'mjv_genres' 分支），供作品页
/// 「类型」分类的在线下钻第一步取索引。本仓 nvku 的索
/// 引下钻机制与火蚁不同（走条目网址下钻、不是批量索引
/// 段），'genres' 本批仍走 MissAV 索引（见本批报告的
/// 异同说明），此常量先随表落入、下钻机制对齐后再接。
const kMjvGenreIndexTid = 'mjv_genres';

/// MissAV 分类 tid → MJV 分类 tid（尾段第一段用）。
const kMissavToMjvTailCategory = <String, String>{
  // 中文字幕 → MJV 中文字幕。
  'chinese-subtitle': 'chinese_random/all',
  // 最近更新 / 新作上市 → MJV 每日更新（只有当日一页，
  // 后段 JavDB 最新作品照旧接）。
  'new': 'content_news/all',
  'release': 'content_news/all',
  // 无码流出 → MJV 无码破解（流出/破解同属无码未删减片源，
  // 语义最近；后段 JavDB 无码分类照旧接）。
  'uncensored-leak': 'reducing-mosaic_random/all',
  // SIRO → MJV 素人（SIRO 本身就是素人厂牌，类目级对应；
  // LUXU/GANA/MAAN/S-CUTE/ARA 等其余素人厂牌在 MJV 没有
  // 独立类目，不在此列、走 MissAV 尾段）。
  'siro': 'amateurjav_random/all',
  // 无码厂商系列（子路径，chaoliu 内置无码厂商表同值）。
  'heyzo': 'uncensored_makersr/17/HEYZO',
  'tokyohot': 'uncensored_makersr/29/東京熱(Tokyo Hot)',
  'caribbeancom': 'uncensored_makersr/30/カリビアンコム(Caribbeancom)',
  'caribbeancompr': 'uncensored_makersr/40/カリビアンコムPPV(Caribbeancompr)',
  '10musume': 'uncensored_makersr/31/天然むすめ(10musume)',
  '1pondo': 'uncensored_makersr/32/一本道(1pondo)',
  'naughty4610': 'uncensored_makersr/34/エッチな4610',
  'gachinco': 'uncensored_makersr/35/ガチん娘！(Gachinco)',
  'pacopacomama': 'uncensored_makersr/36/パコパコママ(pacopacomama)',
  // 人妻斩（marriedslash）→ 人妻斬り0930（同系列）。
  'marriedslash': 'uncensored_makersr/38/人妻斬り0930',
  'naughty0930': 'uncensored_makersr/39/エッチな0930',
  'xxxav': 'uncensored_makersr/126/トリプルエックス (XXX-AV)',
};

/// 映射不上的 MissAV 分类（尾段照旧走 MissAV，逐项理由
/// 见本批报告）：genres/VR（MJV 无 VR 类）、today-hot /
/// weekly-hot / monthly-hot（MJV 无榜单页）、makers（MJV
/// 无有码发行商索引、仅 12 家无码厂商不足以承接发行商
/// 语义，下钻照旧走 MissAV）、luxu / gana / maan / scute
/// / ara（素人厂牌，MJV 无独立类目）、fc2 / madou /
/// twav / furuke（MJV 无对应类目）。'genres'（类型）在
/// 火蚁走 MJV 类型索引下钻（见 [kMjvGenreIndexTid]），
/// 本仓下钻机制不同、本批仍走 MissAV 索引，不经本表。
const kMissavTailUnmappedTids = <String>{
  'genres/VR',
  'today-hot',
  'weekly-hot',
  'monthly-hot',
  'makers',
  'luxu',
  'gana',
  'maan',
  'scute',
  'ara',
  'fc2',
  'madou',
  'twav',
  'furuke',
};

/// 某 MissAV 分类的 MJV 尾段分类 id；映射不上回 null
/// （调用方照旧走 MissAV）。
String? mjvTailCategoryFor(String missavTid) =>
    kMissavToMjvTailCategory[missavTid];
