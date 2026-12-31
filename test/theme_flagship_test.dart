import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trace_stone/data/services/theme_catalog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/app/theme_controller.dart';
import 'package:trace_stone/core/theme/theme_bundle.dart';
import 'package:trace_stone/core/theme/memory_atlas.dart';
import 'package:trace_stone/core/theme/theme_pack.dart';
import 'package:trace_stone/core/theme/theme_engine.dart';
import 'package:trace_stone/features/settings/presentation/settings_page.dart';
import 'package:trace_stone/features/diary/presentation/diary_home_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });
  testWidgets('flagship groups settings and exposes local tools only on demand',
      (t) async {
    await themeController.reload();
    await t.binding.setSurfaceSize(const Size(1100, 960));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(AnimatedBuilder(
        animation: themeController,
        builder: (_, __) => MaterialApp(
            theme: themeController.lightTheme, home: const SettingsPage())));
    Future<void> press(Finder target) async {
      await t.ensureVisible(target);
      await t.tap(target);
      await t.pumpAndSettle();
    }

    Finder card(String label) =>
        find.ancestor(of: find.text(label), matching: find.byType(Card)).first;
    expect(t.element(card('日夜间')), same(t.element(card('主题设置'))));
    expect(t.element(card('回收站')), same(t.element(card('清空数据'))));
    expect(t.element(card('回收站')), isNot(same(t.element(card('WebDAV 云同步')))));
    expect(t.getTopLeft(find.text('回收站')).dy,
        lessThan(t.getTopLeft(find.text('清空数据')).dy));
    await press(find.text('主题设置'));
    expect(find.text('商店'), findsNothing);
    expect(find.text('高分收藏'), findsNothing);
    expect(find.text('拾年'), findsNothing);
    expect(find.text('配色 · 原色'), findsNothing);
    expect(find.text('原色'), findsWidgets);
    final sample = find.byKey(const ValueKey('sample-journal'));
    final menu = find.descendant(of: sample, matching: find.byTooltip('管理主题'));
    expect(menu.hitTestable(), findsNothing);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(t.getCenter(sample));
    await t.pumpAndSettle();
    expect(menu.hitTestable(), findsOneWidget);
    await t.tap(menu);
    await t.pumpAndSettle();
    expect(find.text('导出主题包'), findsOneWidget);
    expect(find.text('清除评分'), findsNothing);
    await t.tapAt(const Offset(4, 4));
    await mouse.removePointer();
    await t.pumpAndSettle();
    await t.longPressAt(t.getCenter(sample));
    await t.pumpAndSettle();
    expect(find.text('混搭副本'), findsOneWidget);
    await t.tapAt(const Offset(4, 4));
    await t.pumpAndSettle();
    expect(find.byTooltip('恢复十年纸页'), findsNothing);
    expect(find.text('尺寸预览'), findsNothing);
    await press(find.byTooltip('更多'));
    expect(find.text('撤销切换'), findsOneWidget);
    expect(find.text('导入主题包'), findsOneWidget);
    expect(find.text('在线目录'), findsNothing);
    expect(find.byType(ThemeSample).evaluate().length, lessThan(25));
  });

  test('flagship startup loads active media and defers unused packages',
      () async {
    await themeController.reload();
    final item = await ThemeBundle.parse(
        File('assets/themes/cloud.shinentheme').readAsBytesSync());
    await themeController.install(item);
    final inactive = ThemeController();
    await inactive.initialize();
    expect(inactive.installedById(item.id)!.layout.style.assets, isEmpty);
    await inactive.ensureLibrary();
    expect(inactive.installedById(item.id)!.layout.style.assets, hasLength(6));
    await themeController.select(item);
    final cold = ThemeController();
    await cold.initialize();
    expect(cold.current.layout.style.assets, hasLength(6));
    expect(themeController.current.id, 'user-cloud');
    expect(themeController.current.layout.style.assets, hasLength(6));
    await themeController.uninstall(item.id);
    expect(themeController.current.id, isNot('user-cloud'));
    expect(themeController.installedById('user-cloud'), isNull);
    expect(
        (await SharedPreferences.getInstance())
            .getKeys()
            .where((k) => k.startsWith('localShinenMedia.')),
        isEmpty);
  });
  test('flagship font and sound reject malformed internal tables', () async {
    final fake = Uint8List(76);
    ByteData.sublistView(fake)
      ..setUint32(0, 0x10000)
      ..setUint16(4, 4);
    await expectLater(
        ThemeBundle.validate('title.ttf', fake), throwsFormatException);
    final wav = Uint8List(46)
      ..setAll(0, ascii.encode('RIFF'))
      ..setAll(8, ascii.encode('WAVEfmt '))
      ..setAll(36, ascii.encode('data'));
    ByteData.sublistView(wav)
      ..setUint32(4, 38, Endian.little)
      ..setUint32(16, 16, Endian.little)
      ..setUint16(20, 1, Endian.little)
      ..setUint16(22, 1, Endian.little)
      ..setUint32(24, 8000, Endian.little)
      ..setUint32(28, 16000, Endian.little)
      ..setUint16(32, 2, Endian.little)
      ..setUint16(34, 16, Endian.little)
      ..setUint32(40, 2, Endian.little);
    await ThemeBundle.validate('tap.wav', wav);
    wav[32] = 4;
    await expectLater(
        ThemeBundle.validate('tap.wav', wav), throwsFormatException);
  });
  test('flagship restore requires the original bundle after sync or corruption',
      () async {
    final c = themeController;
    await c.reload();
    final item = await ThemeBundle.parse(
        File('assets/themes/cloud.shinentheme').readAsBytesSync());
    await c.install(item);
    await c.select(item);
    final prefs = await SharedPreferences.getInstance();
    final mediaKey = prefs
        .getKeys()
        .singleWhere((key) => key.startsWith('localShinenMedia.'));
    for (final corrupt in [false, true]) {
      if (corrupt) {
        await prefs.setString(mediaKey, 'bad');
      } else {
        await prefs.remove(mediaKey);
      }
      await c.reload();
      expect(c.current.id, item.id);
      expect(c.mediaMissing(c.current), isTrue);
      final changed = ThemePack.decode(ThemePack.encode(item),
          assets: {...item.layout.style.assets}..remove('today.svg'));
      expect(c.canRepair(changed), isFalse);
      await expectLater(c.install(changed), throwsFormatException);
      expect(c.canRepair(item), isTrue);
      await c.install(item);
      await c.reload();
      expect(c.current.layout.style.assets, hasLength(6));
      expect(c.mediaMissing(c.current), isFalse);
    }
  });

  for (final m in [
    ThemeRegistry.study,
    ThemeRegistry.ink,
    ThemeRegistry.newspaper,
    ThemeRegistry.book,
    ThemeRegistry.retro,
    for (final id in ['board', 'reel', 'shelf', 'metrics', 'quest'])
      ThemeRegistry.lookup(id)
  ]) {
    testWidgets(
        'flagship ${m.id} archive opens the correct entry and preserves list access',
        (t) async {
      await t.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => t.binding.setSurfaceSize(null));
      String? opened;
      await t.pumpWidget(MaterialApp(
          theme: m.resolve(dark: false),
          home: Scaffold(
              body: ListView(children: [
            MemoryAtlas(
                kind: m.layout.history,
                dates: const {'a': '2026-04-02', 'b': '2026-04-04'},
                open: (id, _) => opened = id)
          ]))));
      await t.pumpAndSettle();
      final calendar = m == ThemeRegistry.study,
          scroll = m == ThemeRegistry.ink;
      await t
          .tap(find.byKey(ValueKey('${scroll ? 'pick' : 'date'}-2026-04-02')));
      await t.pumpAndSettle();
      if (calendar || scroll) {
        await t.tap(find.byKey(const ValueKey('memory-a')));
        await t.pumpAndSettle();
      }
      expect(opened, 'a');
      await t.tap(find.text('日期列表'));
      await t.pumpAndSettle();
      await t.tap(find.text('2026-04-04'));
      await t.pumpAndSettle();
      expect(opened, 'b');
    });
  }
  testWidgets(
      'flagship draft actions never send a message across all conversation covers',
      (t) async {
    await t.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => t.binding.setSurfaceSize(null));
    for (final m
        in ThemeRegistry.all.where((m) => !m.classic || m.id == 'journal')) {
      await t.pumpWidget(MaterialApp(
          key: UniqueKey(),
          theme: m.resolve(dark: true),
          home: const DiaryHomePage()));
      await t.pumpAndSettle();
      await t.tap(find.text('树洞').first);
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('说说今天'));
      await t.pumpAndSettle();
      await t.tap(find.text('说说今天'));
      await t.pump(const Duration(milliseconds: 350));
      expect(
          t
              .widget<EditableText>(find.byType(EditableText).first)
              .controller
              .text,
          '我今天最想说的是：',
          reason: m.id);
      expect(find.text('发送中'), findsNothing);
    }
  });
  test(
      'flagship HTTPS mock returns a portable store and rejects unlicensed public bundles',
      () async {
    final bytes = File('samples/themes/release/night-voyage.shinentheme')
        .readAsBytesSync();
    final shelf = utf8.encode(jsonEncode([base64Encode(bytes)]));
    final client = MockClient((request) async => http.Response.bytes(
        request.url.path.endsWith('.shinenstore') ? shelf : bytes, 200));
    for (final ext in ['shinenstore', 'shinentheme']) {
      final results = await ThemeCatalog.fetch(
          Uri.parse('https://example.org/night.$ext'),
          client: client);
      expect(results.single.id, 'user-night-voyage');
      expect(results.single.layout.style.assets, hasLength(4));
    }
    final local = File('assets/themes/meadow.shinentheme').readAsBytesSync();
    await expectLater(
        ThemeCatalog.parseShelf(utf8.encode(jsonEncode([base64Encode(local)]))),
        throwsFormatException);
    await expectLater(
        ThemeCatalog.parseShelf(utf8
            .encode(jsonEncode([base64Encode(bytes), base64Encode(bytes)]))),
        throwsFormatException);
  });

  test(
      'flagship colorway survives export and the structural defaults stay unchanged',
      () async {
    final families = ThemeRegistry.all.map((m) => m.familyName).toSet();
    expect(families, hasLength(25));
    expect(ThemeRegistry.all.map((m) => m.layout.today).toSet(), hasLength(25));
    final variants = [
      for (final m in ThemeRegistry.all)
        if (m.classic)
          m
        else
          for (final v in m.variants) m.withTone(v.$2)
    ];
    expect(variants, hasLength(80));
    for (final variant in variants) {
      final pack = ThemePack.decode({
        ...ThemePack.encode(variant),
        'id': 'user-variant',
        'author': '示例',
        'license': '个人使用'
      });
      final result = await ThemeBundle.parse(ThemeBundle.encode(pack));
      expect(result.tone, variant.tone);
      expect(result.layout.today, variant.layout.today);
      expect(result.layout.navigation, variant.layout.navigation);
      expect(result.layout.history, variant.layout.history);
    }
  });
  test('flagship store accepts the two creator packages', () async {
    for (final name in ['cloud', 'meadow']) {
      final m = await ThemeBundle.parse(
          File('assets/themes/$name.shinentheme').readAsBytesSync());
      expect(m.id, 'user-$name');
      expect(m.layout.style.assets, hasLength(6));
      expect(m.layout.style.entrance, Entrance.rise);
    }
  });
  test(
      'flagship colorways retain structure, old selection, module order and undo',
      () async {
    final c = themeController;
    await c.reload();
    expect(ThemeRegistry.all.where((m) => m.classic), hasLength(8));
    for (final base in ThemeRegistry.all.where((m) => !m.classic)) {
      final surfaces = <Color>{};
      for (final v in base.variants) {
        final m = base.withTone(v.$2);
        expect(m.layout, same(base.layout));
        surfaces.add(m.resolve(dark: false).scaffoldBackgroundColor);
        for (final dark in [true, false]) {
          final data = m.resolve(dark: dark);
          final fg = data.colorScheme.onSurface.computeLuminance() + .05;
          final bg = data.scaffoldBackgroundColor.computeLuminance() + .05;
          expect(fg > bg ? fg / bg : bg / fg, greaterThanOrEqualTo(4.5),
              reason: '${m.name} ${m.toneName}');
        }
      }
      expect(surfaces.length, 3, reason: base.name);
    }
    await c.select(ThemeRegistry.lookup('旧相册'));
    await c.select(ThemeRegistry.dashboard);
    await c.saveDesk(c.desk.move(0, 1));
    final tone = ThemeRegistry.dashboard.variants.last.$2;
    await c.select(ThemeRegistry.dashboard.withTone(tone));
    await c.undo();
    expect(c.current.tone, isNull);
    await c.undo();
    await c.reload();
    expect(c.current.tone, tone);
    expect(c.classic.name, '旧相册');
    expect(c.desk.order.first, DeskModule.progress);
  });
  testWidgets(
      'flagship classic family previews before apply and remembers tint',
      (t) async {
    await themeController.reload();
    await t.binding.setSurfaceSize(const Size(1000, 960));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(MaterialApp(
        theme: themeController.lightTheme, home: const SettingsPage()));
    await t.tap(find.text('主题设置'));
    await t.pumpAndSettle();
    expect(find.text('经典拾年'), findsOneWidget);
    await t.tap(find.text('经典拾年'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(ChoiceChip, '旧相册'));
    await t.pumpAndSettle();
    expect(themeController.current.id, 'journal');
    expect(
        t.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '旧相册')).selected,
        isTrue);
    await t.tap(find.text('应用配色'));
    await t.pumpAndSettle();
    expect(themeController.current.id, 'film');
    await t.tap(find.byKey(const ValueKey('colors-daily')));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(ChoiceChip, '蓝墨'));
    await t.pumpAndSettle();
    await t.tap(find.text('应用配色'));
    await t.pumpAndSettle();
    expect(themeController.current.toneName, '蓝墨');
  });
  test(
      'flagship zip media round trips, rolls back, rejects tampering and unsafe assets',
      () async {
    await themeController.reload();
    final config = {
      ...ThemePack.encode(ThemeRegistry.ink),
      'id': 'user-scroll',
      'license': '个人使用',
      'author': '测试'
    };
    final media = {
      'wallpaper.jpg': File('assets/themes/ink-420.jpg').readAsBytesSync(),
      'today.svg': utf8.encode(
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><circle cx="12" cy="12" r="8"/></svg>'),
      'motion.json': utf8.encode('{"entrance":"unfold","speed":95}')
    };
    final a = await ThemeBundle.compose(config, media);
    final bytes = ThemeBundle.encode(a);
    final m = await ThemeBundle.parse(bytes);
    expect(m.layout.style.assets.keys, media.keys);
    await themeController.install(m);
    await themeController.select(m);
    await themeController.install(ThemePack.decode({...config, 'version': 2}));
    await themeController.reload();
    await themeController.rollback(m.id);
    await themeController.reload();
    expect(themeController.current.layout.style.assets['wallpaper.jpg'],
        media['wallpaper.jpg']);
    await themeController.uninstall(m.id);
    expect(
        (await SharedPreferences.getInstance())
            .getKeys()
            .where((k) => k.startsWith('localShinenMedia.')),
        isEmpty);
    for (final i in [0, 8, 30, 100, bytes.length - 8]) {
      final bad = Uint8List.fromList(bytes);
      bad[i] ^= 1;
      await expectLater(ThemeBundle.parse(bad), throwsFormatException);
    }
    for (final k in [
      'today.svg',
      '../x',
      'tap.wav',
      'title.ttf',
      'wallpaper.png',
      'motion.json'
    ]) {
      await expectLater(
          ThemeBundle.validate(k, utf8.encode('<svg><script/></svg>')),
          throwsFormatException);
    }
  });
  testWidgets('flagship study lamp and letter activate native navigation',
      (t) async {
    await t.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(MaterialApp(
        theme: ThemeRegistry.study.resolve(dark: true),
        home: const DiaryHomePage()));
    await t.pumpAndSettle();
    await t.tap(find.text('关灯'));
    await t.pumpAndSettle();
    expect(find.text('开灯'), findsOneWidget);
    await t.tap(find.text('读信'));
    await t.pumpAndSettle();
    expect(find.byType(EditableText), findsWidgets);
    await t.tap(find.text('今日').last);
    await t.pumpAndSettle();
    await t.tap(find.text('翻日历'));
    await t.pumpAndSettle();
    expect(find.text('月'), findsWidgets);
  });
}
