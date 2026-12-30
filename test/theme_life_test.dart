import 'support/theme_fonts.dart';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/app/theme_controller.dart';
import 'package:trace_stone/core/theme/ambient.dart';
import 'package:trace_stone/core/theme/life_options.dart';
import 'package:trace_stone/core/theme/life_scene.dart';
import 'package:trace_stone/core/theme/theme_engine.dart';
import 'package:trace_stone/core/theme/memory_atlas.dart';
import 'package:trace_stone/core/theme/conversation_views.dart';
import 'package:trace_stone/features/settings/presentation/settings_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('growth uses calendar days and is stable after restore', () {
    final samples = {
      'a': '2020-02-29',
      'b': '2020-02-29',
      'c': '2023-01-01',
      'd': 'bad'
    };
    final history = LifeHistory(samples);
    expect(history.days, 2);
    expect(history.years, {'2020': 1, '2023': 1});
    expect(history.anniversary(DateTime(2024, 2, 29)), isTrue);
    expect(LifeHistory(Map.fromEntries(samples.entries.toList().reversed)).seed,
        history.seed);
    expect(LifeHistory({}).days, 0);
    expect(TodayLayout.values.map((v) => v.identity).toSet(), hasLength(25));
  });
  test('life preferences persist independently of palettes and respect opt out',
      () async {
    final a = ThemeController();
    await a.initialize();
    expect(a.startDay(DateTime(2026, 12, 28)), isTrue);
    expect(a.startDay(DateTime(2026, 12, 28, 18)), isFalse);
    await a.saveLife(
        null,
        const LifeOptions(
            motion: LifeMotion.gentle, season: LifeSeason.winter));
    await a.saveLife(ThemeRegistry.dashboard,
        const LifeOptions(time: LifeTime.night, weather: false, growth: false));
    final b = ThemeController();
    await b.initialize();
    expect(b.startDay(DateTime(2026, 12, 28, 20)), isFalse);
    expect(b.startDay(DateTime(2026, 12, 29)), isTrue);
    expect(b.globalLife.motion, LifeMotion.gentle);
    final pref = b.lifeFor(ThemeRegistry.dashboard
        .withTone(ThemeRegistry.dashboard.variants.last.$2));
    expect(pref.growth, isFalse);
    final env =
        LifeEnvironment(pref, LifeHistory.empty, '雨', DateTime(2025, 1, 1, 12));
    expect(env.rain, isFalse);
    expect(env.night, isTrue);
    await b.saveLife(ThemeRegistry.dashboard, null);
    expect(b.lifeFor(ThemeRegistry.dashboard).season, LifeSeason.winter);
    expect(const LifeOptions().seasonAt(DateTime(2025, 12)), LifeSeason.winter);
  });
  testWidgets('a scrolled out decoration sleeps and restarts only on return',
      (t) async {
    final scroll = ScrollController();
    double time = 0;
    await t.pumpWidget(MaterialApp(
        home: ListView(controller: scroll, cacheExtent: 1800, children: [
      SizedBox(height: 60, child: AmbientPaint((_, __, v) => time = v)),
      const SizedBox(height: 2000)
    ])));
    await t.pump(const Duration(milliseconds: 300));
    expect(time, greaterThan(0));
    scroll.jumpTo(900);
    await t.pump();
    final old = time;
    await t.pump(const Duration(seconds: 4));
    scroll.jumpTo(0);
    await t.pump();
    expect(time, old);
    await t.pump(const Duration(milliseconds: 300));
    expect(time, greaterThan(old));
    await t.pumpWidget(const SizedBox());
    scroll.dispose();
  });
  testWidgets(
      'personalization and interactive ten-year preview leave selected theme intact',
      (t) async {
    if (const String.fromEnvironment('LIFE_REVIEW').isNotEmpty)
      await t.runAsync(loadGalleryFonts);
    await themeController.reload();
    await t.binding.setSurfaceSize(const Size(1000, 900));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final key = GlobalKey();
    await t.pumpWidget(MaterialApp(
        builder: (_, child) => RepaintBoundary(key: key, child: child),
        theme: themeController.lightTheme,
        home: const SettingsPage()));
    Future<void> capture(String name) async {
      const folder = String.fromEnvironment('LIFE_REVIEW');
      if (folder.isEmpty) return;
      await t.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final frame = await boundary.toImage();
        final bytes = await frame.toByteData(format: ui.ImageByteFormat.png);
        frame.dispose();
        Directory(folder).createSync(recursive: true);
        File('$folder/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
      });
    }

    final original = themeController.current;
    Future<void> press(Finder f) async {
      await t.ensureVisible(f.first);
      await t.tap(f.first);
      await t.pumpAndSettle();
    }

    await press(find.text('主题设置'));
    await press(find.byKey(const ValueKey('sample-daily')));
    expect(themeController.current.id, original.id);
    expect(find.text('应用配色'), findsOneWidget);
    await capture('detail');
    await press(find.text('个性化'));
    await press(find.text('沉浸'));
    await capture('settings');
    await press(find.text('保存偏好'));
    await press(find.text('动态体验'));
    expect(find.text('自动季节'), findsNothing);
    await press(find.text('3650 天'));
    await press(find.byTooltip('模拟日夜'));
    await capture('demo');
    await press(find.text('时光'));
    await press(find.byTooltip('切换配色'));
    await press(find.widgetWithText(CheckedPopupMenuItem<ThemeManifest>, '蓝墨'));
    expect(themeController.current, original);
    expect(
        t
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '3650 天'))
            .selected,
        isTrue);
    await capture('archive');
    expect(find.byType(MemoryAtlas), findsOneWidget);
    expect(t.widget<MemoryAtlas>(find.byType(MemoryAtlas)).dates.length, 3650);
    await press(find.text('树洞'));
    expect(find.byType(ConversationCover), findsOneWidget);
    await press(find.text('我'));
    expect(find.byType(LifeProfileHeading), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(t.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '蓝墨')).selected,
        isTrue);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 380);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.binding.setSurfaceSize(const Size(390, 380));
    await t.pumpAndSettle();
    expect(find.text('应用配色').hitTestable(), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, '蓝墨').hitTestable(), findsOneWidget);
    await capture('compact');
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(themeController.current, original);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
      'monthly marks open the requested day and keep entries on the same day distinct',
      (t) async {
    String? selected;
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: LifeData(
                history: LifeHistory(
                    {'a': '2020-02-29', 'b': '2020-02-29', 'c': '2025-09-01'}),
                weather: '',
                open: (id, _) => selected = id,
                child: const LifeTimeline()))));
    await t.tap(find.text('2025').first);
    await t.pumpAndSettle();
    await t.tap(find.text('2020').last);
    await t.pumpAndSettle();
    await t.tap(find.bySemanticsLabel('2月记录1天'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('memory-b')).last);
    await t.pumpAndSettle();
    expect(selected, 'b');
  });
  testWidgets('save signal is non-modal, short lived and obeys reduced motion',
      (t) async {
    int taps = 0;
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      taps++;
                      LifePulse.show(context, LifeAction.saved);
                    },
                    child: const SizedBox.expand())))));
    for (int i = 0; i < 2; i++) {
      await t.tapAt(const Offset(400, 38));
      await t.pump();
      await t.pump(const Duration(milliseconds: 220));
      expect(find.byIcon(TodayLayout.feed.identity.$3), findsOneWidget);
    }
    expect(taps, 2);
    await t.pumpAndSettle();
    expect(find.byIcon(TodayLayout.feed.identity.$3), findsNothing);
    await t.pumpWidget(MaterialApp(
        home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Builder(
                builder: (context) => TextButton(
                    onPressed: () => LifePulse.show(context, LifeAction.saved),
                    child: const Text('保存'))))));
    await t.tap(find.text('保存'));
    await t.pump();
    expect(find.byIcon(TodayLayout.feed.identity.$3), findsNothing);
  });
  test('a decade of records stays bounded by month and year', () {
    final dates = {
      for (int i = 0; i < 3650; i++)
        'entry-$i':
            DateTime(2026, 12, 28 - i).toIso8601String().substring(0, 10)
    };
    final watch = Stopwatch()..start();
    final data = LifeHistory(dates);
    watch.stop();
    expect(data.index.dayCount, 3650);
    expect(identical(data.index, LifeHistory(dates).index), isTrue);
    expect(data.weekdays.reduce((a, b) => a + b), 3650);
    expect(
        LifeHistory({
          'a': '2025-02-29',
          'b': '2024-02-29',
          'c': '2024-04-31',
          'd': '2024-+1-01'
        }).days,
        1);
    expect(LifeHistory({'a': '2024-02-29'}).weekdays[3], 1);
    expect(data.index.months.length, lessThanOrEqualTo(121));
    expect(data.years.length, lessThanOrEqualTo(11));
    expect(data.stage, 16);
    debugPrint(
        'LifeHistory 3650 days (host debug): ${watch.elapsedMicroseconds} us');
  });
}
