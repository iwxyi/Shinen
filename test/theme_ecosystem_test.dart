import 'dart:io';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/app/theme_controller.dart';
import 'package:trace_stone/core/theme/theme_engine.dart';
import 'package:trace_stone/core/theme/theme_pack.dart';
import 'package:trace_stone/core/theme/memory_atlas.dart';
import 'package:trace_stone/data/services/theme_catalog.dart';
import 'package:trace_stone/features/diary/presentation/diary_home_page.dart';
import 'package:trace_stone/features/settings/presentation/settings_page.dart';

Map<String, Object> _sample() => {
      ...ThemePack.encode(ThemeRegistry.dashboard),
      'id': 'user-test',
      'author': '示例作者',
      'license': 'CC0-1.0',
      'name': '测试主题',
      'pattern': List.filled(16, 16)
    };
void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('pack accepts the published example and catalog', () {
    final sample = ThemePack.parse(
        File('samples/themes/night-voyage.json').readAsBytesSync());
    expect(
        ThemePack.encode(ThemeCatalog.parse(
                File('samples/themes/catalog.json').readAsBytesSync())
            .single),
        ThemePack.encode(sample));
  });

  test('contrast of primary text on theme surfaces', () {
    for (final m in ThemeRegistry.all) {
      for (final dark in [true, false]) {
        final theme = m.resolve(dark: dark);
        final fg = theme.colorScheme.onSurface.computeLuminance() + .05;
        for (final color in [
          theme.colorScheme.surface,
          theme.scaffoldBackgroundColor
        ]) {
          final bg = color.computeLuminance() + .05;
          expect(fg > bg ? fg / bg : bg / fg, greaterThanOrEqualTo(4.5),
              reason: '${m.name} dark=$dark');
        }
      }
    }
  });

  testWidgets('size lab rotates and switches brightness in isolation',
      (tester) async {
    await themeController.reload();
    final before = themeController.current.id;
    await tester.pumpWidget(MaterialApp(
        theme: themeController.lightTheme, home: const SettingsPage()));
    await tester.tap(find.text('主题设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('尺寸预览'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('320×700'));
    await tester.pumpAndSettle();
    expect(find.text('宽 320'), findsOneWidget);
    await tester.tap(find.byTooltip('旋转'));
    await tester.pumpAndSettle();
    expect(find.text('宽 700'), findsOneWidget);
    await tester.tap(find.byTooltip('切换明暗'));
    await tester.pumpAndSettle();
    expect(themeController.current.id, before);
  });

  test('pack accepts only approved references and bounded assets', () {
    final sample = _sample();
    final theme = ThemePack.parse(utf8.encode(jsonEncode(sample)));
    expect(ThemePack.encode(theme), sample);
    for (final bad in [
      {'id': '../journal'},
      {'id': 'daily'},
      {'author': ''},
      {'license': 'unknown'},
      {'today': 'not-a-template'},
      {'script': 'no'},
      {
        'assets': ['external']
      },
      {'version': -1},
      {
        'order': ['entries', 'entries']
      },
      {'pattern': List.filled(16, 65536)},
      {
        'pattern': [1]
      },
      {'description': '\u202e x'},
      {'chat': null},
      {'format': 2}
    ]) {
      expect(() => ThemePack.decode({...sample, ...bad}), throwsFormatException,
          reason: bad.toString());
    }
    expect(() => ThemePack.parse(List.filled(ThemePack.maxBytes + 1, 32)),
        throwsFormatException);
    expect(
        () => ThemePack.parse(utf8.encode('[' * 10000)), throwsFormatException);
  });

  test(
      'catalog uses one explicit request and rejects duplicate IDs and unsafe sources',
      () async {
    final sample = _sample();
    final client = MockClient((req) async {
      expect(req.method, 'GET');
      expect(req.body, isEmpty);
      expect(req.headers.containsKey('authorization'), isFalse);
      return http.Response.bytes(utf8.encode(jsonEncode([sample])), 200);
    });
    expect(
        (await ThemeCatalog.fetch(Uri.parse('https://example.org/themes.json'),
                client: client))
            .single
            .id,
        'user-test');
    await expectLater(
        ThemeCatalog.fetch(Uri.parse('http://localhost/test'), client: client),
        throwsFormatException);
    expect(() => ThemeCatalog.parse(utf8.encode(jsonEncode([sample, sample]))),
        throwsFormatException);
    await expectLater(
        ThemeCatalog.fetch(Uri.parse('https://example.org/themes.json'),
            client: MockClient((_) async => http.Response('', 302))),
        throwsFormatException);
  });

  test(
      'install, rate, update, rollback, uninstall and reload preserve a usable selection',
      () async {
    final c = themeController;
    await c.reload();
    final theme = ThemePack.decode(_sample());
    await c.install(theme);
    await c.select(c.installed.single);
    await c.rate(theme.id, 5);
    await c
        .install(ThemePack.decode({..._sample(), 'version': 2, 'name': '新版'}));
    await c.reload();
    expect(c.current.name, '新版');
    expect(c.rating(theme.id), 5);
    await expectLater(c.install(theme), throwsFormatException);
    await expectLater(
        c.install(
            ThemePack.decode({..._sample(), 'version': 3, 'author': '另一位'})),
        throwsFormatException);
    expect(c.current.name, '新版');
    await c.rollback(theme.id);
    await c.reload();
    expect(c.current.name, '测试主题');
    await c.saveDesk(c.desk.move(0, 1));
    await c.uninstall(theme.id);
    expect(c.deskFor(theme).order.first, DeskModule.entries);
    expect(c.rating(theme.id), 0);
    await c.reload();
    expect(c.current, ThemeRegistry.baseline);
    expect(c.installed, isEmpty);
    SharedPreferences.setMockInitialValues({
      'theme.library.v1': ['not json', '{}'],
      'theme.palette': 'user-test',
      'theme.mode': 'dark'
    });
    await c.reload();
    expect(c.current, ThemeRegistry.baseline);
    expect(c.themeMode, ThemeMode.dark);
  });

  testWidgets('dashboard drag, width, reset and persistence', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1150, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await themeController.reload();
    await themeController.select(ThemeRegistry.dashboard);
    await tester.pumpWidget(AnimatedBuilder(
        animation: themeController,
        builder: (_, __) => MaterialApp(
            theme: themeController.lightTheme, home: const DiaryHomePage())));
    await tester.pumpAndSettle();
    await tester.tap(find.text('排列模块'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('整行'));
    await tester.pumpAndSettle();
    final handle = find.byIcon(Icons.drag_handle).first;
    final gesture = await tester.startGesture(tester.getCenter(handle));
    await tester.pump(const Duration(milliseconds: 400));
    await gesture.moveBy(const Offset(0, 28));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 84));
    await tester.pump(const Duration(milliseconds: 350));
    await gesture.up();
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    await themeController.reload();
    await tester.pumpAndSettle();
    expect(themeController.desk.order.first, isNot(DeskModule.entries));
    expect(themeController.desk.full, isEmpty);
    final tile = find.byKey(const ValueKey('desk-entries'));
    expect(tester.getSize(tile).width, lessThan(600));
    await tester.binding.setSurfaceSize(const Size(360, 780));
    await tester.pumpAndSettle();
    expect(tester.getSize(tile).width, greaterThan(300));
    await tester.tap(find.text('排列模块'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复默认'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(themeController.desk.order, DeskModule.values);
    expect(themeController.desk.full, contains(DeskModule.entries));
  });

  testWidgets('retro windows can close and reopen through the desktop',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: ThemeRegistry.retro.resolve(dark: false),
        home: const DiaryHomePage()));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭窗口'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('关闭窗口'), findsNothing);
    await tester.tap(find.text('时光刻度'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('关闭窗口'), findsOneWidget);
    expect(find.text('本月'), findsOneWidget);
    await tester.tap(find.text('树洞'));
    await tester.pumpAndSettle();
    expect(find.text('树洞 / Chat.exe'), findsOneWidget);
  });

  testWidgets(
      'workshop creates an offline combination and undo returns to the original',
      (tester) async {
    await themeController.reload();
    await tester.pumpWidget(AnimatedBuilder(
        animation: themeController,
        builder: (_, __) => MaterialApp(
            theme: themeController.lightTheme, home: const SettingsPage())));
    await tester.tap(find.text('主题设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('混搭工坊'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, '我的花园');
    await tester.tap(find.text('保存并应用').first);
    await tester.pumpAndSettle();
    expect(themeController.current.name, '我的花园');
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销切换'));
    await tester.pumpAndSettle();
    expect(themeController.current, ThemeRegistry.baseline);
    await themeController.reload();
    await tester.pumpAndSettle();
    expect(themeController.installed.single.name, '我的花园');
  });

  for (final kind in [
    HistoryLayout.galaxy,
    HistoryLayout.rings,
    HistoryLayout.garden
  ]) {
    testWidgets(
        '${kind.name} handles empty, long history, date list and multiple entries',
        (tester) async {
      final dates = <String, String>{};
      String? opened;
      Widget atlas(Map<String, String> values) => MaterialApp(
              home: Scaffold(
                  body: ListView(children: [
            MemoryAtlas(kind: kind, dates: values, open: (id, _) => opened = id)
          ])));
      await tester.pumpWidget(atlas(const {}));
      await tester.pumpAndSettle();
      expect(find.textContaining('写下第一篇'), findsOneWidget);
      for (int i = 0; i < 4000; i++) {
        dates['$i'] =
            DateTime.utc(2010, 1, 1 + i).toIso8601String().substring(0, 10);
      }
      dates['a'] = '2026-08-01';
      dates['b'] = '2026-08-01';
      await tester.pumpWidget(atlas(dates));
      await tester.pumpAndSettle();
      await tester.tap(find.text('日期列表'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2026-08-01'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2026-08-01 · 第 2 篇'));
      await tester.pumpAndSettle();
      expect(opened, 'b');
      await tester.pumpWidget(atlas(const {}));
      await tester.pumpAndSettle();
      expect(find.text('2026-08-01'), findsNothing);
    });
  }
}
