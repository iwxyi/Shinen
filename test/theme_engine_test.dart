import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/app/theme_controller.dart';
import 'package:trace_stone/core/routing/app_routes.dart';
import 'package:trace_stone/core/theme/app_theme.dart';
import 'package:trace_stone/core/theme/theme_engine.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/features/diary/presentation/diary_edit_page.dart';
import 'package:trace_stone/features/diary/presentation/diary_home_page.dart';
import 'package:trace_stone/features/settings/presentation/settings_page.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
  });
  testWidgets('first frame uses saved mode, color and template', (t) async {
    SharedPreferences.setMockInitialValues({
      'theme.palette': 'soft',
      'theme.mode': 'dark',
      'theme.tint.soft': 'letter'
    });
    final cold = ThemeController();
    await Future.wait([cold.initialize(), cold.initialize()]);
    expect(cold.current.id, 'soft');
    expect(cold.current.tone, ThemeScene.letter);
    expect(cold.lightTheme, same(cold.lightTheme));
    expect(cold.darkTheme, same(cold.darkTheme));
    await t.pumpWidget(MaterialApp(
        theme: cold.lightTheme,
        darkTheme: cold.darkTheme,
        themeMode: cold.themeMode,
        home: const DiaryHomePage()));
    final ctx = t.element(find.byType(DiaryHomePage));
    expect(Theme.of(ctx).brightness, Brightness.dark);
    expect(ThemeLayout.of(ctx).today, TodayLayout.soft);
    await t.pumpAndSettle();
  });
  testWidgets('progress and memory panels render on the first switch frame',
      (t) async {
    final now = DateTime.now();
    final old = DateTime(now.year - 1, now.month, now.day);
    await const DiaryRepository().saveEntry(DiaryEntry(
        id: 'previous',
        date: old,
        createdAt: old,
        updatedAt: old,
        title: '去年的回忆',
        content: '旧日记',
        location: '',
        weather: '',
        temperature: ''));
    for (final id in ['soft', 'neon']) {
      await t.pumpWidget(MaterialApp(
          key: UniqueKey(),
          theme: ThemeRegistry.lookup(id).resolve(dark: false),
          home: const DiaryHomePage()));
      await t.pumpAndSettle();
      for (int i = 0; i < 3; i++) {
        for (final pair in [
          (id == 'soft' ? '进度' : '频谱', '时光刻度'),
          (id == 'soft' ? '回忆' : '回声', '今日回声'),
          (id == 'soft' ? '日记' : '手记', '写下今天的第一篇')
        ]) {
          await t.tap(find.text(pair.$1));
          await t.pump();
          expect(find.text(pair.$2), findsOneWidget,
              reason: '$id ${pair.$1} first frame');
          expect(t.takeException(), isNull);
        }
      }
      await t.pumpAndSettle();
    }
  });
  test('stable ids, old names and fallback preserve the original themes', () {
    expect(ThemeRegistry.all.map((m) => m.id).toSet(),
        hasLength(ThemeRegistry.all.length));
    for (final m in ThemeRegistry.all) {
      expect(ThemeRegistry.lookup(m.id), same(m));
      expect(ThemeRegistry.lookup(m.name), same(m));
    }
    for (final p in AppTheme.palettes) {
      expect(ThemeRegistry.lookup(p.name).palette, same(p));
      expect(ThemeRegistry.lookup(p.name).layout.today, TodayLayout.feed);
    }
    expect(ThemeRegistry.lookup('晨雾').palette, AppTheme.morningWindow);
    expect(ThemeRegistry.lookup('墨砚').palette, AppTheme.rainyNight);
    expect(ThemeRegistry.lookup('溪石'), ThemeRegistry.baseline);
    expect(ThemeRegistry.lookup('missing'), ThemeRegistry.baseline);
  });

  testWidgets(
      'selecting layouts in settings persists the id and keeps dark mode',
      (tester) async {
    SharedPreferences.setMockInitialValues(
        {'theme.palette': '旧相册', 'theme.mode': 'dark'});
    await themeController.reload();
    expect(themeController.current.name, '旧相册');
    await tester.pumpWidget(AnimatedBuilder(
        animation: themeController,
        builder: (_, __) => MaterialApp(
            theme: themeController.darkTheme, home: const SettingsPage())));
    await tester.tap(find.text('主题设置'));
    await tester.pumpAndSettle();
    for (final m in [ThemeRegistry.newspaper, ThemeRegistry.book]) {
      await tester.ensureVisible(find.text(m.name).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text(m.name).last);
      await tester.pumpAndSettle();
      expect(themeController.current, m);
      expect((await SharedPreferences.getInstance()).getString('theme.palette'),
          m.id);
      await themeController.reload();
      await tester.pumpAndSettle();
      expect(themeController.current, m);
      expect(themeController.themeMode, ThemeMode.dark);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
      'collection checks every empty home, navigation geometry and compact title',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 568));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final m in ThemeRegistry.all) {
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(MaterialApp(
          key: UniqueKey(),
          theme: m.resolve(dark: false),
          home: const DiaryHomePage(),
          onGenerateRoute: AppRoutes.onGenerateRoute,
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: m.name);
      final bar = find.byType(NavigationBar);
      if (bar.evaluate().isNotEmpty) {
        final nav = tester.widget<NavigationBar>(bar);
        final context = tester.element(bar);
        final shape = NavigationBarTheme.of(context).indicatorShape
            as RoundedRectangleBorder;
        expect(tester.getSize(bar).height, lessThanOrEqualTo(68),
            reason: m.name);
        expect(nav.destinations, hasLength(4));
        final style = m.layout.style;
        final expected = style.finish == Finish.original
            ? m.palette.scene.radius
            : style.corner;
        expect(shape.borderRadius, BorderRadius.circular(expected),
            reason: m.name);
      }
      if (m.classic) {
        expect(
            tester.widget<AppBar>(find.byType(AppBar).first).toolbarHeight, 56);
      }
      expect(find.byType(FloatingActionButton).hitTestable(), findsOneWidget,
          reason: m.name);
      final search = find.byTooltip('搜索').evaluate().isNotEmpty
          ? find.byTooltip('搜索')
          : find.text('搜索');
      expect(search, findsWidgets, reason: m.name);
      await tester.tap(find.byType(FloatingActionButton).hitTestable());
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
      }
      expect(find.byType(DiaryEditPage), findsOneWidget, reason: m.name);
      expect(tester.takeException(), isNull, reason: m.name);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  });
  for (final m in [ThemeRegistry.newspaper, ThemeRegistry.book]) {
    testWidgets('${m.id} keeps search and writing available on an empty day',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(
          theme: m.resolve(dark: true),
          home: const DiaryHomePage(),
          onGenerateRoute: AppRoutes.onGenerateRoute,
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(1.5),
                  disableAnimations: true),
              child: child!)));
      await tester.pumpAndSettle();
      expect(find.byTooltip('搜索').hitTestable(), findsOneWidget);
      expect(find.text('写下今天的第一篇'), findsOneWidget);
      await tester.tap(find.text('写日记'));
      // The focused editor may keep animating the caret. Wait for the route itself.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
      }
      final editor = find.byType(DiaryEditPage);
      expect(editor, findsOneWidget);
      expect(ModalRoute.of(tester.element(editor))!.transitionDuration,
          Duration.zero);
      expect(find.byType(EditableText), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('${m.id} opens real entries and keeps navigation on resize',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(1080, 850));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final now = DateTime.now();
      for (final i in [1, 2]) {
        final time = now.add(Duration(seconds: i));
        await const DiaryRepository().saveEntry(DiaryEntry(
            id: 'entry-$i',
            date: now,
            createdAt: time,
            updatedAt: time,
            title: i == 1 ? null : '河边的风',
            content: '第$i段随笔',
            location: '未选择地点',
            weather: '晴',
            temperature: '26'));
      }
      await tester.pumpWidget(MaterialApp(
          theme: m.resolve(dark: false),
          home: const DiaryHomePage(),
          onGenerateRoute: AppRoutes.onGenerateRoute));
      await tester.pumpAndSettle();
      final book = m.layout.today == TodayLayout.book;
      if (book) {
        expect(find.byKey(const ValueKey('book-spread')), findsOneWidget);
        expect(find.text('1 / 2'), findsOneWidget);
        final first = find.text('第1段随笔').evaluate().isEmpty ? 2 : 1;
        await tester.tap(find.byTooltip('下一页'));
        await tester.pumpAndSettle();
        expect(find.text('第${3 - first}段随笔'), findsOneWidget);
        expect(find.text('2 / 2'), findsOneWidget);
      } else {
        expect(find.text('人生日报'), findsOneWidget);
        expect(find.text('第1段随笔'), findsOneWidget);
        expect(find.text('第2段随笔'), findsOneWidget);
        expect(tester.getTopLeft(find.text('时光刻度')).dx,
            greaterThan(tester.getTopLeft(find.text('河边的风')).dx));
      }
      await tester.binding.setSurfaceSize(const Size(360, 780));
      await tester.pumpAndSettle();
      if (book) {
        expect(find.byKey(const ValueKey('book-single')), findsOneWidget);
        expect(find.text('2 / 2'), findsOneWidget);
      }
      final excerpt = find.textContaining('段随笔').first;
      await tester.tap(excerpt);
      await tester.pumpAndSettle();
      expect(find.byType(DiaryReader), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(find.byType(DiaryReader), findsNothing);
      await tester.tap(find.text('我'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('设置'), findsOneWidget);
      await tester.tap(find.text('今日'));
      await tester.pumpAndSettle();
      expect(excerpt, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
