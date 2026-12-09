// 数据库文件按内容识别（2026-11-28，统一导入口）：数据库管理
// 页只留一个「导入数据库」入口，选完文件后软件自己认类型——
// 站点库认 station_meta 里的格式标记，合并库（女优库＋磁力同
// 表合一）认 schema_meta 里的 format='actress_library' 标记，
// 磁力库认磁力链接标记，女优库认 videos/actresses 表，其余认
// 不出。识别是流式扫一遍解压后的文本：只记布尔标记、不留数
// 据，大文件也不占内存；文件损坏解不开时在这一步就抛错，不
// 等导到一半才炸。

import 'dart:async';
import 'dart:io';

import '../services/gzip_sniff.dart';
import 'byte_line_stream.dart';

/// 识别出的数据库文件类型。
enum ActressDbFileKind {
  /// 站点库：含 station_meta 表与 moyi-station-library 格式标记。
  station,

  /// 女优库：女优库格式（videos/actresses 等表），整库替换导入。
  /// 合并库（自带 schema_meta 的 format='actress_library' 标记、
  /// 磁力行与 http 行同表）也归这一类——它就是整库，磁力随作品
  /// 进库，不走磁力并存合并路。三段整份文件（另带站点段）带这
  /// 个标记时同归这一类，站点段导入时整段跳过。
  actress,

  /// 磁力分类库：女优库格式且播放地址是磁力链接，并存合并导入。
  magnet,

  /// 二进制库本体：.db 或 .db.gz（解压后是 SQLite 文件本体，
  /// 不是 SQL 文本）。2026-11-29 安卓版本适配批新增：官方发布
  /// 同时给 .db.gz 与 .sql.gz 两份，用户选了 .db.gz 时旧识别只
  /// 会扫文本标记、永远扫不到，二进制被当 SQL 回放、长时间扫
  /// 描后失败。识别靠 SQLite 文件头魔数（见
  /// [actressDbSqliteMagicBytes]），命中走直导路（解压→只读
  /// 校验→换库），不进 SQL 回放。
  actressDb,

  /// 认不出：不是上面三种。
  unknown,
}

/// SQLite 文件头魔数：每个 SQLite 数据库文件头 16 字节固定是
/// "SQLite format 3\0"。二进制库识别只认它，不靠后缀猜。
const actressDbSqliteMagicBytes = [
  0x53, 0x51, 0x4C, 0x69, 0x74, 0x65, 0x20, 0x66, // SQLite f
  0x6F, 0x72, 0x6D, 0x61, 0x74, 0x20, 0x33, 0x00, // ormat 3\0
];

/// 字节列是否以 SQLite 魔数开头（不足 16 字节回 false）。
bool startsWithSqliteMagic(List<int> bytes) {
  if (bytes.length < actressDbSqliteMagicBytes.length) return false;
  for (var i = 0; i < actressDbSqliteMagicBytes.length; i++) {
    if (bytes[i] != actressDbSqliteMagicBytes[i]) return false;
  }
  return true;
}

/// 站点库格式标记：站点库生成脚本写进 station_meta 的 format
/// 值，三种库里只有站点库有。
const actressDbStationMarker = 'moyi-station-library';

/// 磁力链接标记：磁力库的播放地址以 magnet:?xt=urn:btih: 开头；
/// 女优库的播放地址是 http 直链，全文不会出现这个串。
const actressDbMagnetMarker = 'magnet:?xt=urn:btih:';

/// 合并库格式标记：合并库（女优库 v4＋磁力同表合一）在
/// schema_meta 表里写 format='actress_library'，.dump 导出后
/// 就是一行 INSERT INTO schema_meta ... 'actress_library'。
/// 独立磁力库与 v3 女优库都没有 schema_meta 这张表（兼容核对
/// 批 2026-11-28 实查），所以认这一档不会误伤现行两份文件；
/// 合并库里有大量磁力行，这一档必须排在磁力判定之前，否则
/// 合并库会被误判成磁力库走并存合并路（新装拒收、老库更新行
/// 被并存口径压掉）。
const actressDbMergedLibraryMarker = 'actress_library';

/// 瘦身库格式标记（2026-11-29 新增并行格式）：瘦身库在
/// schema_meta 里写 format='actress_library_slim'。注意它含
/// [actressDbMergedLibraryMarker] 作子串——判定必须先认瘦身
/// 再认合并，否则瘦身文件会被合并档的子串比对吞掉、读层就
/// 分不出是哪种结构。瘦身与合并同走女优库整库导入路（同一
/// 个导入器、同一条后台导入任务），识别层用
/// [detectActressDbFileKindDetail] 的 slimLibrary 把它单独
/// 标出来，导入器与读层再按库内 schema_meta 标记分流。
const actressDbSlimLibraryMarker = 'actress_library_slim';

/// schema_meta 表名：合并库格式标记只认写在这张表里的，散落
/// 在别处（如作品标题）的同名字串不算。
const actressDbSchemaMetaTable = 'schema_meta';

/// 识别一个 .sql / .sql.gz 文件是哪种库（流式扫内容）。
///
/// gzip 只认内容魔数（2026-12-01 修复批：后缀不作判据，
/// 明文叫 .gz、gzip 叫 .sql 都按内容走）。[onProgress] 按
/// 已读的原始文件字节报进度（0..1）。解压或解码失败（文件损
/// 坏/没下完）时抛 [FormatException] 或 [FileSystemException]，
/// 由调用方翻成中文损坏口径，识别这一步不吞错。
Future<ActressDbFileKind> detectActressDbFileKind(
  String filePath, {
  void Function(double fraction)? onProgress,
}) async {
  final detail = await detectActressDbFileKindDetail(
    filePath,
    onProgress: onProgress,
  );
  return detail.kind;
}

/// 识别结果明细：[kind] 是分路结论（与 [detectActressDbFileKind]
/// 同口径）；[slimLibrary] 单独标出瘦身格式——瘦身库的 kind
/// 仍是 [ActressDbFileKind.actress]（与原合并库同一条整库导入
/// 路），这个标记位供导入/读层分流与界面提示用，不改变分路
/// 次序（站点/磁力/女优三档判定与改前一字不变）。
typedef ActressDbFileKindDetail = ({
  ActressDbFileKind kind,
  bool slimLibrary,
});

/// [detectActressDbFileKind] 的明细版：同一次流式扫描里把
/// 瘦身标记一并认出来。
Future<ActressDbFileKindDetail> detectActressDbFileKindDetail(
  String filePath, {
  void Function(double fraction)? onProgress,
}) async {
  final file = File(filePath);
  final totalBytes = await file.length();
  final header = await _readHeaderBytes(file);
  // gzip 只认魔数不认后缀（2026-12-01 导入嗅探批，
  // gzip_sniff.dart）：旧口径「后缀或魔数」里后缀能把明文
  // 文件（名为 .gz 实为明文）强送解压必炸；真 gzip 必然带
  // 魔数，只认魔数两种改名形态都对。
  final gz = hasGzipMagic(header);
  // 二进制库先认（2026-11-29）：解压后的头 16 字节是 SQLite
  // 魔数就是 .db 本体——文本扫描永远扫不到它，必须在扫行之前
  // 单独短读判定。头部解压就炸的坏文件在这里抛错，与文本路
  // 的损坏口径一致（调用方翻中文）。
  final head = await _readDecompressedHead(file, gz);
  if (startsWithSqliteMagic(head)) {
    return (kind: ActressDbFileKind.actressDb, slimLibrary: false);
  }
  var readBytes = 0;
  var sawStation = false;
  var sawMagnet = false;
  var sawActressSchema = false;
  var sawMergedLibrary = false;
  var sawSlimLibrary = false;
  Stream<List<int>> source = file.openRead().map((chunk) {
    readBytes += chunk.length;
    if (onProgress != null && totalBytes > 0) {
      onProgress(readBytes / totalBytes);
    }
    return chunk;
  });
  if (gz) source = source.transform(gzip.decoder);
  // 按行扫：三个标记都不含换行，不会跨行，逐行 contains 即可。
  // 切行解码走字节层（byteLines），不依赖跨块解码状态，理由见
  // byte_line_stream.dart 文件头（导入解码边界 bug 修复）。
  final lines = byteLines(source);
  await for (final line in lines) {
    if (!sawStation && line.contains(actressDbStationMarker)) {
      sawStation = true;
    }
    if (!sawMagnet && line.contains(actressDbMagnetMarker)) {
      sawMagnet = true;
    }
    if (!sawActressSchema &&
        (line.contains('CREATE TABLE videos') ||
            line.contains('CREATE TABLE actresses') ||
            line.contains('INSERT INTO videos') ||
            line.contains('INSERT INTO actresses'))) {
      sawActressSchema = true;
    }
    // 瘦身档与合并库档：同一行同时含 schema_meta 表名与格式值
    // 才算（.dump 一行一条 INSERT，format 行必然同行出现）；
    // 只认写在这张表里的标记，别处出现的同名字串不算。瘦身
    // 必须先于合并判：'actress_library_slim' 含 'actress_library'
    // 作子串，合并档的子串比对会把瘦身行也吞掉——瘦身行只记
    // 瘦身、不记合并。
    if (line.contains(actressDbSchemaMetaTable)) {
      if (!sawSlimLibrary && line.contains(actressDbSlimLibraryMarker)) {
        sawSlimLibrary = true;
      } else if (!sawMergedLibrary &&
          line.contains(actressDbMergedLibraryMarker)) {
        sawMergedLibrary = true;
      }
    }
    // 合并/瘦身标记认到就可以停：它们压过其余三种标记（三段
    // 整份文件里站点段、磁力行再齐全也改变不了结论），继续扫
    // 只是白读大文件。站点标记不许早停——三段文件里站点段可
    // 能排在合并标记之前，早停会把整份文件误判成站点库。
    if (sawMergedLibrary || sawSlimLibrary) break;
  }
  // 合并档优先于站点判定（双边通用口径，2026-11-28）：三段整
  // 份文件（站点段＋演员段＋磁力段）只要带 schema_meta 的
  // actress_library 合并标记，就是女优库——走女优库整库导入
  // 路，站点段在导入时整段跳过；判成站点库会撞站点库自己的
  // 格式/签名校验被整单拒收。纯站点库没有 schema_meta 这张
  // 表，这一档不会误伤它（站点库判定有用例钉住）。瘦身库同
  // 理：kind 仍归女优库（同一条整库导入路），slimLibrary 标
  // 记位单独带出。
  if (sawMergedLibrary || sawSlimLibrary) {
    return (kind: ActressDbFileKind.actress, slimLibrary: sawSlimLibrary);
  }
  if (sawStation) {
    return (kind: ActressDbFileKind.station, slimLibrary: false);
  }
  // 磁力库必须先是女优库格式（有表结构），再带磁力链接标记；
  // 只有一个磁力链接的杂文件不算磁力库，归认不出。
  if (sawMagnet && sawActressSchema) {
    return (kind: ActressDbFileKind.magnet, slimLibrary: false);
  }
  if (sawActressSchema) {
    return (kind: ActressDbFileKind.actress, slimLibrary: false);
  }
  return (kind: ActressDbFileKind.unknown, slimLibrary: false);
}

Future<List<int>> _readHeaderBytes(File file) async {
  if (!await file.exists()) return const [];
  final raf = await file.open();
  try {
    return await raf.read(2);
  } finally {
    await raf.close();
  }
}

/// 只读解压后的头 16 字节（魔数判定用）：单独开一条流，读满
/// 16 字节就停，不把大文件整份解压。非 gzip 直接读原文件头。
/// 解压在头部就失败（坏 gzip）时抛错，与全文扫描同口径。
Future<List<int>> _readDecompressedHead(File file, bool gz) async {
  final out = <int>[];
  Stream<List<int>> stream = file.openRead();
  if (gz) stream = stream.transform(gzip.decoder);
  await for (final chunk in stream) {
    out.addAll(chunk);
    if (out.length >= actressDbSqliteMagicBytes.length) break;
  }
  return out;
}
