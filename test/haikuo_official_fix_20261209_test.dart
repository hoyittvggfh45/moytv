import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyi/miniapp/haikuo/haikuo_danmu.dart';
import 'package:moyi/miniapp/haikuo/haikuo_program.dart';
import 'package:moyi/miniapp/haikuo/haikuo_rule_checker.dart';
import 'package:moyi/miniapp/haikuo/haikuo_store.dart';

void main() {
  group('HaikuoRuleChecker 导入门', () {
    test('普通规则放行', () {
      expect(HaikuoRuleChecker.check('站A', 'fetch("https://x")'), isNull);
      expect(HaikuoRuleChecker.check('站A', ''), isNull);
    });

    test('jsjiami 混淆标记 HIGH 需确认（官方唯一生效项）', () {
      final risk = HaikuoRuleChecker.check('站B', 'var x="jsjiami.com";');
      expect(risk?.level, HaikuoRiskLevel.high);
      expect(risk?.needsConfirm, isTrue);
    });

    test('远程 eval HIGH', () {
      final risk = HaikuoRuleChecker.check('站C', 'eval(fetch(u))');
      expect(risk?.level, HaikuoRiskLevel.high);
    });

    test('loadJavaClass WARN', () {
      final risk = HaikuoRuleChecker.check('站D', 'loadJavaClass(p,c)');
      expect(risk?.level, HaikuoRiskLevel.warn);
    });

    test('hiker://home WARN', () {
      final risk = HaikuoRuleChecker.check('站E', 'url:"hiker://home@x"');
      expect(risk?.level, HaikuoRiskLevel.warn);
    });

    test('跨规则读私有文件 FORBIDDEN', () {
      final risk = HaikuoRuleChecker.check(
        '站F',
        "readFile('hiker://files/rules/files/别人/cookie.txt')",
      );
      expect(risk?.level, HaikuoRiskLevel.forbidden);
      expect(risk?.isForbidden, isTrue);
    });
  });

  group('HaikuoSavedFiles 官方文件族落盘', () {
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('hk_saved_');
    });

    tearDown(() async {
      await root.delete(recursive: true);
    });

    test('私有隔离：两条规则同名文件互不串', () async {
      await HaikuoSavedFiles.writeSavedFile(
        root,
        'priv:规则甲:cookie.txt',
        utf8.encode('甲的'),
      );
      await HaikuoSavedFiles.writeSavedFile(
        root,
        'priv:规则乙:cookie.txt',
        utf8.encode('乙的'),
      );
      final a = await HaikuoSavedFiles.readSavedFile(
        root,
        'priv:规则甲:cookie.txt',
      );
      final b = await HaikuoSavedFiles.readSavedFile(
        root,
        'priv:规则乙:cookie.txt',
      );
      expect(utf8.decode(a!), '甲的');
      expect(utf8.decode(b!), '乙的');
    });

    test('公开树子目录落盘与读回', () async {
      await HaikuoSavedFiles.writeSavedFile(
        root,
        'pub:cache/clean.m3u8',
        utf8.encode('#EXTM3U'),
      );
      final bytes = await HaikuoSavedFiles.readSavedFile(
        root,
        'pub:cache/clean.m3u8',
      );
      expect(utf8.decode(bytes!), '#EXTM3U');
    });

    test('旧扁平文件读回落（迁移共享）', () async {
      await HaikuoSavedFiles.writeSavedFile(
        root,
        'cookie.txt',
        utf8.encode('旧共享'),
      );
      final bytes = await HaikuoSavedFiles.readSavedFile(
        root,
        'priv:新规则:cookie.txt',
      );
      expect(utf8.decode(bytes!), '旧共享');
    });

    test('路径穿越拒绝', () async {
      await HaikuoSavedFiles.writeSavedFile(
        root,
        'pub:../evil.txt',
        utf8.encode('x'),
      );
      expect(
        await HaikuoSavedFiles.readSavedFile(root, 'pub:../evil.txt'),
        isNull,
      );
      expect(File('${root.path}/evil.txt').existsSync(), isFalse);
    });

    test('删除只删自己那份', () async {
      await HaikuoSavedFiles.writeSavedFile(
        root,
        'priv:规则甲:a.txt',
        utf8.encode('1'),
      );
      await HaikuoSavedFiles.writeSavedFile(
        root,
        'priv:规则乙:a.txt',
        utf8.encode('2'),
      );
      await HaikuoSavedFiles.deleteSavedFile(root, 'priv:规则甲:a.txt');
      expect(
        await HaikuoSavedFiles.readSavedFile(root, 'priv:规则甲:a.txt'),
        isNull,
      );
      expect(
        await HaikuoSavedFiles.readSavedFile(root, 'priv:规则乙:a.txt'),
        isNotNull,
      );
    });
  });

  group('addAll 导入门接线', () {
    late Directory root;
    late HaikuoStore store;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('hk_store_');
      store = HaikuoStore(rootOverride: root);
    });

    tearDown(() async {
      await root.delete(recursive: true);
    });

    HaikuoProgram program(String name, String script) => HaikuoProgram(
      id: HaikuoProgram.makeId(name, script),
      name: name,
      script: script,
      rawJson: '{"title":"$name"}',
    );

    test('FORBIDDEN 不入库、正常规则入库', () async {
      final result = await store.addAll([
        program('坏站', "readFile('hiker://files/rules/files/x/y.txt')"),
        program('好站', 'fetch("https://example.com")'),
      ]);
      expect(result.added.map((p) => p.name), ['好站']);
      expect(result.notes.join(), contains('拦截'));
    });

    test('HIGH 确认拒绝整批取消', () async {
      final result = await store.addAll(
        [program('混淆站', 'jsjiami.com')],
        onRiskConfirm: (risks) async => false,
      );
      expect(result.cancelled, isTrue);
      expect(await store.list(), isEmpty);
    });

    test('danmu web:// 记录网页弹幕目标', () async {
      final controller = HaikuoDanmuController();
      await controller.load('web://hiker://files/1.html', const {});
      expect(controller.webDanmuUrl, 'hiker://files/1.html');
      expect(controller.webVisible, isTrue);
      expect(controller.status, contains('网页弹幕'));
      controller.reset();
      expect(controller.webDanmuUrl, '');
    });

    test('HIGH 确认通过正常入库', () async {
      final result = await store.addAll(
        [program('混淆站', 'jsjiami.com')],
        onRiskConfirm: (risks) async => true,
      );
      expect(result.added.length, 1);
    });
  });
}
