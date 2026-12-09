/// 搜索词归一 + 多词模糊匹配（2026-12-05 用户令：全局搜索要
/// 支持模糊搜索、并且要快）。
///
/// 三件事：
/// 1. 归一：小写 + 去掉分隔符（空格 / 连字符 / 下划线 / 点 /
///    斜杠 / 中点）。`SSIS-001`、`ssis 001`、`SSIS_001` 归一
///    后都是 `ssis001`，`三上 悠亚` 归一成 `三上悠亚`。
/// 2. 断词：按空白与分隔符切段，每段各自归一，最多取 4 段
///    （再多也不会更准，只是更慢）。多段之间是 AND：`ssis
///    001` 要求两个词都出现，`三上 あや` 同理。
/// 3. 出 SQL：每段一个括号组，组内任一列（生形或归一形）命中
///    即可，组间 AND。
///
/// 快的手段在调用方：先用主键/前缀索引打两段（快），没填满
/// 才跑这里的全表包含段；这里本身只用一次扫描。
library;

/// SQL LIKE 通配符转义（与各库层 `_escapeLike` 同口径）。
String escapeSearchLike(String value) => value
    .replaceAll('\\', '\\\\')
    .replaceAll('%', '\\%')
    .replaceAll('_', '\\_');

bool _isSeparator(int code) {
  // 空白与常见分隔符：空格 / 连字符 / 下划线 / 点 / 斜杠 /
  // 反斜杠 / 中点 / 全角空格 / 全角连字符 / 冒号。
  const separators = {
    0x20, 0x09, 0x0A, 0x0D, 0x3000, //
    0x2D, 0x2013, 0x2014, 0xFF0D, // - – — －
    0x5F, 0x2E, 0x2F, 0x5C, 0xB7, 0x30FB, 0x3A, 0xFF1A, //
    0x2C, 0xFF0C, 0x3001, 0x5B, 0x5D, 0x28, 0x29,
  };
  return separators.contains(code);
}

/// 归一：只留字母 / 数字 / 汉字，全小写。
String normalizeSearchText(String input) {
  final buffer = StringBuffer();
  for (final rune in input.runes) {
    if (_isSeparator(rune)) continue;
    final char = String.fromCharCode(rune);
    buffer.write(char.toLowerCase());
  }
  return buffer.toString();
}

/// 断词：按分隔符切段，去掉空段与单字符以外的重复，最多 4 段。
List<String> searchTokens(String input, {int maxTokens = 4}) {
  final tokens = <String>[];
  final buffer = StringBuffer();
  void flush() {
    final token = buffer.toString();
    buffer.clear();
    if (token.isEmpty) return;
    if (tokens.contains(token)) return;
    tokens.add(token);
  }

  for (final rune in input.runes) {
    if (_isSeparator(rune)) {
      flush();
      continue;
    }
    final char = String.fromCharCode(rune);
    buffer.write(char.toLowerCase());
  }
  flush();
  if (tokens.length > maxTokens) {
    return tokens.take(maxTokens).toList(growable: false);
  }
  return tokens;
}

/// SQL 侧的归一表达式：只抹分隔符（小写已在 lower() 里做），
/// 与 [normalizeSearchText] 同口径。
String sqlNormalizeExpr(String column) {
  var expr = 'lower($column)';
  for (final separator in const ["'-'", "'_'", "' '", "'.'", "'/'", "'·'"]) {
    expr = "REPLACE($expr,$separator,'')";
  }
  return expr;
}

/// 一段 SQL 过滤 + 参数。
class SearchMatchClause {
  const SearchMatchClause(this.sql, this.args);

  /// 空查询时是空串（调用方自己判空）。
  final String sql;
  final List<Object?> args;
}

/// 多词模糊匹配：每段词都要命中（AND），词内任一列的生形或
/// 归一形包含即算命中（OR）。
SearchMatchClause buildSearchMatch({
  required List<String> columns,
  required String query,
  int maxTokens = 4,
}) {
  final tokens = searchTokens(query, maxTokens: maxTokens);
  if (tokens.isEmpty || columns.isEmpty) {
    return const SearchMatchClause('', []);
  }
  // 整词也进一段：`ssis 001` 之外，用户也可能直接贴整串带
  // 空格的标题，归一后整串命中要优先算到。
  final groups = <String>[];
  final args = <Object?>[];
  for (final token in tokens) {
    final ors = <String>[];
    final pattern = '%${escapeSearchLike(token)}%';
    for (final column in columns) {
      ors.add("$column LIKE ? ESCAPE '\\'");
      args.add(pattern);
    }
    for (final column in columns) {
      ors.add("${sqlNormalizeExpr(column)} LIKE ? ESCAPE '\\'");
      args.add(pattern);
    }
    groups.add('(${ors.join(' OR ')})');
  }
  return SearchMatchClause(groups.join(' AND '), args);
}

/// 内存侧匹配（挂载库、资产目录等已读进内存的行）。
bool matchesSearchTokens(String haystack, String query) {
  final tokens = searchTokens(query);
  if (tokens.isEmpty) return true;
  final normalized = normalizeSearchText(haystack);
  final lower = haystack.toLowerCase();
  for (final token in tokens) {
    if (!lower.contains(token) && !normalized.contains(token)) return false;
  }
  return true;
}
