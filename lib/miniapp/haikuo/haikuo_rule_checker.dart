/// 导入门规则扫描（官方海阔 RuleChecker 等价语义，规则自写）。
///
/// 官方 8.83 实测：三道扫描里色情/病毒两道是空壳，唯一生效的是
/// 编码道（文本含 `jsjiami.com` 混淆标记报 HIGH 弹确认）；框架
/// 本身支持 FORBIDDEN 真拦截，但现行无规则返回该级。本实现保留
/// 同一框架与等级语义，扫描项自写：
/// - FORBIDDEN：试图读写其它规则私有文件（`rules/files/` 显式路径
///   出现在 readFile/deleteFile/fileExist 调用里）——真拦截不入库。
/// - HIGH：`jsjiami.com` 混淆标记（照官方生效项）、远程代码 eval
///   （`eval(fetch(` / `eval(await fetch(`）——弹确认，确认后导入。
/// - WARN：`loadJavaClass(` / `findJavaClass(` 动态加载 Java 代码、
///   `hiker://home` 旧接口（可读全部规则）——弹确认。
/// 无命中放行。扫描对象是规则完整文本（rawJson + script）。
enum HaikuoRiskLevel { safe, warn, high, forbidden }

class HaikuoRuleRisk {
  const HaikuoRuleRisk(this.level, this.message, this.ruleName);

  final HaikuoRiskLevel level;
  final String message;
  final String ruleName;

  bool get isForbidden => level == HaikuoRiskLevel.forbidden;
  bool get needsConfirm =>
      level == HaikuoRiskLevel.warn || level == HaikuoRiskLevel.high;
}

abstract final class HaikuoRuleChecker {
  static final _crossRulePrivate = RegExp(
    r'''(readFile|deleteFile|fileExist|exist)\s*\(\s*['"][^'"]*rules/files/''',
  );
  static final _remoteEval = RegExp(r'eval\s*\(\s*(await\s+)?fetch\s*\(');
  static final _javaClass = RegExp(r'\b(loadJavaClass|findJavaClass)\s*\(');

  /// 扫描一条规则文本，返回最高风险；无风险返回 null。
  static HaikuoRuleRisk? check(String ruleName, String text) {
    if (text.isEmpty) return null;
    if (_crossRulePrivate.hasMatch(text)) {
      return HaikuoRuleRisk(
        HaikuoRiskLevel.forbidden,
        '规则「$ruleName」试图读写其它规则的私有文件，已拦截导入',
        ruleName,
      );
    }
    if (text.contains('jsjiami.com')) {
      return HaikuoRuleRisk(
        HaikuoRiskLevel.high,
        '规则「$ruleName」经过复杂加密混淆（jsjiami），可能为病毒规则，请谨慎导入',
        ruleName,
      );
    }
    if (_remoteEval.hasMatch(text)) {
      return HaikuoRuleRisk(
        HaikuoRiskLevel.high,
        '规则「$ruleName」会远程下载并执行代码，请谨慎导入',
        ruleName,
      );
    }
    if (_javaClass.hasMatch(text)) {
      return HaikuoRuleRisk(
        HaikuoRiskLevel.warn,
        '规则「$ruleName」会动态加载 Java 代码（loadJavaClass）',
        ruleName,
      );
    }
    if (text.contains('hiker://home')) {
      return HaikuoRuleRisk(
        HaikuoRiskLevel.warn,
        '规则「$ruleName」使用旧接口 hiker://home，可读取全部规则',
        ruleName,
      );
    }
    return null;
  }
}
