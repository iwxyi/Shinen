import 'dart:io';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trace_stone/core/theme/memory_atlas.dart';
import 'package:trace_stone/core/theme/memory_cards.dart';
import 'package:trace_stone/core/theme/theme_engine.dart';
import 'package:trace_stone/core/theme/today_template.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/features/diary/presentation/diary_summaries.dart';
import 'support/theme_fonts.dart';

void main() {
  testWidgets('monthly sheet scrolls past the first batch at 320 px',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 560);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    String? opened;
    final ids = List.generate(22, (i) => 'id$i');
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: MemorySource(
                snapshot: ids,
                load: (keys) async {
                  expect(keys.length, lessThanOrEqualTo(6));
                  return {
                    for (final id in keys) id: (title: '日记$id', excerpt: '正文摘录')
                  };
                },
                child: Builder(
                    builder: (ctx) => TextButton(
                        onPressed: () async {
                          opened = await showMemoryList(
                              ctx, sheetRows('2026-04-14', ids));
                        },
                        child: const Text('月册')))))));
    await t.tap(find.text('月册'));
    await t.pumpAndSettle();
    final preview = find.text('正文摘录').first;
    expect(t.widget<Text>(preview).maxLines, 1);
    expect(t.getTopLeft(preview).dy,
        greaterThan(t.getBottomLeft(find.text('日记id0')).dy));
    expect(find.textContaining('第 '), findsNothing);
    expect(t.getCenter(find.text('2026-04-14').first).dy,
        t.getCenter(find.text('日记id0')).dy);
    final last = find.byKey(const ValueKey('memory-id21'));
    await t.scrollUntilVisible(last, 240,
        scrollable: find
            .descendant(
                of: find.byType(ListView), matching: find.byType(Scrollable))
            .first);
    await t.pumpAndSettle();
    await t.ensureVisible(last);
    await t.pumpAndSettle();
    await t.tap(last);
    await t.pumpAndSettle();
    expect(opened, 'id21');
  });

  for (final layout in [HistoryLayout.almanac, HistoryLayout.scroll]) {
    testWidgets(
        '$layout steps through adjacent record days across empty months and years',
        (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(360, 760);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      const dates = {
        'a': '2024-02-29',
        'b': '2024-12-31',
        'c': '2025-03-01',
        'd': '2025-03-01',
        'e': '2025-03-27'
      };
      await t.pumpWidget(MaterialApp(
          theme: ThemeRegistry.study.resolve(dark: false),
          home: Scaffold(
              body: MemorySource(
                  snapshot: dates,
                  load: (ids) async => {
                        for (final id in ids)
                          id: (title: 'entry $id', excerpt: '...')
                      },
                  child: ListView(children: [
                    MemoryAtlas(
                        kind: layout,
                        dates: dates,
                        open: (_, __) {},
                        onTimeline: () {})
                  ])))));
      await t.pumpAndSettle();
      Future<void> step(String label, String id) async {
        final arrow = find.byTooltip(label);
        await t.ensureVisible(arrow);
        await t.pumpAndSettle();
        await t.tap(arrow);
        await t.pumpAndSettle();
        expect(find.text('entry $id'), findsOneWidget);
        expect(find.text(dates[id]!.substring(0, 7)), findsOneWidget);
      }

      expect(
          t
              .widget<IconButton>(find.byWidgetPredicate(
                  (w) => w is IconButton && w.tooltip == '更晚一天'))
              .onPressed,
          isNull);
      await step('更早一天', 'c');
      expect(find.text('entry d'), findsOneWidget);
      await step('更早一天', 'b');
      await step('更早一天', 'a');
      expect(
          t
              .widget<IconButton>(find.byWidgetPredicate(
                  (w) => w is IconButton && w.tooltip == '更早一天'))
              .onPressed,
          isNull);
      await step('更晚一天', 'b');
      await step('更晚一天', 'c');
      expect(find.text('entry d'), findsOneWidget);
      await step('更晚一天', 'e');
    });
  }

  testWidgets(
      'every themed archive identifies each entry and opens a title directly',
      (t) async {
    const dates = {'a': '2026-01-09', 'b': '2026-01-09'};
    for (final item in ThemeRegistry.all) {
      final kind = item.layout.history;
      if (kind == HistoryLayout.classic) continue;
      String? opened;
      await t.pumpWidget(MaterialApp(
          key: ValueKey(item.id),
          theme: item.resolve(dark: false),
          home: Scaffold(
              body: MemorySource(
                  snapshot: dates,
                  load: (ids) async => {
                        for (final id in ids)
                          id: (
                            title: id == 'a' ? 'first title' : null,
                            excerpt: 'excerpt $id'
                          )
                      },
                  child: ListView(children: [
                    MemoryAtlas(
                        kind: kind, dates: dates, open: (id, _) => opened = id)
                  ])))));
      await t.pumpAndSettle();
      expect(find.text('first title'), findsOneWidget, reason: item.id);
      final second = find.text('excerpt b');
      expect(second, findsOneWidget, reason: item.id);
      await t.ensureVisible(second);
      await t.pumpAndSettle();
      await t.tap(second);
      await t.pumpAndSettle();
      expect(opened, 'b', reason: item.id);
      expect(t.takeException(), isNull, reason: item.id);
    }
  });

  testWidgets(
      'month turns reveal all entries of the nearest recorded day without another tap',
      (t) async {
    String? opened;
    final now = DateTime.now();
    String previous(int day) => DateTime(now.year, now.month - 1, day)
        .toIso8601String()
        .substring(0, 10);
    final dates = {'first': previous(4), 'a': previous(21), 'b': previous(21)};
    final item = ThemeRegistry.all.firstWhere((m) => m.id == 'month');
    const blank = SizedBox.shrink();
    await t.pumpWidget(MaterialApp(
        theme: item.resolve(dark: false),
        home: MemorySource(
            snapshot: dates,
            load: (ids) async => {
                  for (final id in ids)
                    id: (title: id == 'a' ? '日记标题' : null, excerpt: '摘录 $id')
                },
            child: TodayTemplate(TodayModules(
                date: blank,
                stories: const [],
                loading: false,
                write: (_) {},
                search: () {},
                progress: blank,
                queue: blank,
                summary: blank,
                memories: blank,
                dates: Future.value(dates),
                openMemory: (id, _) => opened = id)))));
    await t.pumpAndSettle();
    Future<void> turn(String label) async {
      await t.tap(find.byTooltip(label));
      await t.pumpAndSettle();
    }

    await turn('上个月');
    expect(find.text('日记标题'), findsOneWidget);
    final second = find.text('摘录 b');
    expect(second, findsOneWidget);
    await t.ensureVisible(second);
    await t.pumpAndSettle();
    await t.tap(second);
    await t.pumpAndSettle();
    expect(opened, 'b');
    await t.ensureVisible(find.byTooltip('上个月'));
    await t.pumpAndSettle();
    await turn('上个月');
    expect(find.text('这一天没有记录'), findsOneWidget);
    await turn('下个月');
    expect(find.text('摘录 first'), findsOneWidget);
  });

  for (final shelf in [true, false]) {
    testWidgets(
        'study ${shelf ? "shelf" : "calendar"} shows all titles and untitled excerpts and opens the tapped ID',
        (t) async {
      SharedPreferences.setMockInitialValues({});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel(
                  'plugins.it_nomads.com/flutter_secure_storage'),
              (call) async => null);
      const folder = String.fromEnvironment('STUDY_PROOF');
      if (folder.isNotEmpty) {
        await t.runAsync(loadGalleryFonts);
        await t.pumpWidget(const MaterialApp(home: Scaffold()));
        final preload = t.element(find.byType(Scaffold));
        await t.runAsync(() => precacheImage(
            const AssetImage('assets/themes/study-420.jpg'), preload));
      }
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(360, 760);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      const repo = DiaryRepository();
      final sample = [
        ('a', 14, '旧书里的车票', '书架上那本诗集里，夹着一张去海边的车票。'),
        ('b', 14, '在河边等一场日落', '走到桥边时，夕阳刚好落在水面上。'),
        ('c', 14, null, '小巷里新开了一家花店，买了两枝洋桔梗。'),
        ('d', 17, '清晨的雨', '窗外的梧桐叶被雨水洗亮了。')
      ];
      for (final (id, day, title, body) in sample) {
        final date = DateTime(2026, 4, day);
        await repo.saveEntry(DiaryEntry(
            id: id,
            date: date,
            title: title,
            content: body,
            createdAt: date,
            updatedAt: date,
            location: '',
            weather: '',
            temperature: null));
      }
      final dates = await repo.listEntryDates();
      String? opened;
      void open(String id, BuildContext origin) => opened = id;
      const blank = SizedBox.shrink();
      final key = GlobalKey();
      await t.pumpWidget(MaterialApp(
          theme: ThemeRegistry.study.resolve(dark: false),
          builder: (_, child) => RepaintBoundary(key: key, child: child),
          home: MemorySource(
              load: loadDiarySummaries,
              snapshot: dates,
              child: shelf
                  ? TodayTemplate(TodayModules(
                      date: blank,
                      stories: const [],
                      loading: false,
                      write: (_) {},
                      search: () {},
                      progress: blank,
                      queue: blank,
                      summary: blank,
                      memories: blank,
                      dates: Future.value(dates),
                      openMemory: open))
                  : Scaffold(
                      body: ListView(
                          padding: const EdgeInsets.all(16),
                          children: [
                          MemoryAtlas(
                              kind: HistoryLayout.almanac,
                              dates: dates,
                              open: open)
                        ])))));
      await t.pumpAndSettle();
      if (shelf) {
        await t.ensureVisible(find.text('4 月'));
        await t.pumpAndSettle();
        await t.tap(find.text('4 月'));
      } else {
        expect(find.text('清晨的雨'), findsOneWidget);
        await t.tap(find.byKey(const ValueKey('date-2026-04-14')));
      }
      await t.pumpAndSettle();
      for (final row in sample.take(3)) {
        if (row.$3 != null) expect(find.text(row.$3!), findsOneWidget);
        expect(find.text(row.$4), findsOneWidget);
      }
      if (!shelf) expect(find.text('清晨的雨'), findsNothing);
      if (folder.isNotEmpty)
        await t.runAsync(() async {
          final b =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final image = await b.toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          Directory(folder).createSync(recursive: true);
          File('$folder/${shelf ? "shelf" : "calendar"}.png')
              .writeAsBytesSync(bytes!.buffer.asUint8List());
          image.dispose();
        });
      final target = find.text('在河边等一场日落');
      await t.ensureVisible(target);
      await t.pumpAndSettle();
      await t.tap(target);
      await t.pumpAndSettle();
      expect(opened, 'b');
      if (!shelf) {
        await t.tap(find.byTooltip('更晚一天'));
        await t.pumpAndSettle();
        expect(find.text('清晨的雨'), findsOneWidget);
        expect(find.text('旧书里的车票'), findsNothing);
      }
    });
  }
}
