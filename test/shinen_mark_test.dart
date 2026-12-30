import 'dart:ui' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trace_stone/data/repositories/diary_storage_io.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/core/theme/mark_button.dart';
import 'package:trace_stone/core/theme/record_growth.dart';
import 'package:trace_stone/core/theme/shinen_mark.dart';
import 'package:trace_stone/core/theme/theme_engine.dart';

void main() {
  test(
      'SQLite projects creation times only, skips missing times and caps reads',
      () async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await db.execute(
        'CREATE TABLE records (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
    final inserts = db.batch();
    for (int i = 0; i < 132; i++) {
      inserts.insert('records', {
        'key': 'diary.entries.$i',
        'value': i == 0
            ? '{"updatedAt":"2026-02-03T15:00:00"}'
            : '{"createdAt":"2026-01-01T20:00:00"}'
      });
    }
    await inserts.commit(noResult: true);
    final repo = DiaryRepository(storage: SqliteDiaryStorage(db));
    final stamps =
        await repo.recentCreationTimes(List.generate(132, (i) => '$i'));
    expect(stamps, hasLength(127));
    expect(stamps.every((t) => t.hour == 20), isTrue);
  });
  test('one vote per creation day and one ring per active year, up to four',
      () {
    final index =
        RecordIndex({'a': '2024-12-31', 'b': '2025-01-01', 'c': '2025-01-01'});
    final batch = List.generate(100, (i) => DateTime(2025, 1, 1, 22));
    expect(MarkGrowth.from(index, batch).samples, 1);
    expect(MarkGrowth.from(index, batch).moon, isFalse);
    final history = MarkGrowth.from(index, [
      ...batch,
      DateTime(2025, 1, 1, 8),
      for (int i = 2; i <= 6; i++) DateTime(2025, 1, i, 23)
    ]);
    expect(history.samples, 6);
    expect(history.nights, 5);
    expect(history.moon, isTrue);
    expect(history.days, 2);
    expect(history.entries, 3);
    expect(history.rings, 3);
    expect(const MarkGrowth(years: 10).rings, 4);
    expect(const MarkGrowth().rings, 2);
  });
  test('old entries change density but not recent opening', () {
    MarkGrowth profile(int perMonth, int copies) {
      final dates = <String, String>{};
      for (var i = 0; i < 60; i++) {
        final day = DateTime.utc(2023, 1 + i ~/ perMonth, 1 + i % perMonth)
            .toIso8601String()
            .substring(0, 10);
        for (var j = 0; j < copies; j++) {
          dates['$i-$j'] = day;
        }
      }
      return MarkGrowth.from(RecordIndex(dates), const [],
          today: DateTime(2025));
    }

    final sparse = profile(5, 1),
        dense = profile(20, 1),
        frequent = profile(20, 2);
    expect(sparse.bend, lessThan(dense.bend));
    expect(sparse.opening, dense.opening);
    expect(dense.strength, frequent.strength);
    expect(frequent.recentEntries, 0);
    expect(frequent.opening, dense.opening);
    expect(profile(20, 100).opening, frequent.opening);
    expect(const MarkGrowth(days: 10000).strength, 1);
    expect(const MarkGrowth().bend, 0);
    expect(const MarkGrowth().strength, 0);
  });
  test('rolling window counts entries on days 0 through 29, including leap day',
      () {
    final index = RecordIndex({
      'old': '2024-02-28',
      'edge': '2024-02-29',
      'a': '2024-03-29',
      'b': '2024-03-29',
      'future': '2024-03-30',
    });
    MarkGrowth at(int day) =>
        MarkGrowth.from(index, const [], today: DateTime(2024, 3, day));
    expect(at(29).recentEntries, 3);
    expect(at(31).recentEntries, 3);
    expect(at(28).recentEntries, 2);
    expect(at(29).opening, closeTo(.145, .0001));
    final burst =
        RecordIndex({for (var i = 0; i < 30; i++) '$i': '2024-03-29'});
    final daily = RecordIndex({
      for (var i = 0; i < 30; i++)
        '$i': DateTime.utc(2024, 3, 29 - i).toIso8601String().substring(0, 10)
    });
    for (final index in [burst, daily]) {
      expect(
          MarkGrowth.from(index, const [], today: DateTime(2024, 3, 29))
              .opening,
          1);
    }
    expect(
        MarkGrowth.from(burst, const [], today: DateTime(2024, 4, 28)).opening,
        0);
    expect(const MarkGrowth(recentEntries: 1000).opening, 1);
    for (var n = 1; n <= 30; n++) {
      expect(MarkGrowth(recentEntries: n).opening,
          greaterThan(MarkGrowth(recentEntries: n - 1).opening));
    }
  });
  test('sky transitions and local time boundaries', () {
    String sky(int n) => MarkGrowth(samples: 8, nights: n).skyName;
    expect([sky(2), sky(3), sky(4), sky(5), sky(6)],
        ['圆日', '浮光', '浮光', '弦月', '星月']);
    expect(const MarkGrowth(samples: 4, nights: 4).skyName, '圆日');
    final data = MarkGrowth.from(RecordIndex({}), [
      DateTime(2026, 1, 1, 5, 59),
      DateTime(2026, 1, 2, 6),
      DateTime(2026, 1, 3, 17, 59),
      DateTime(2026, 1, 4, 18)
    ]);
    expect(data.nights, 2);
  });
  test('theme endpoints stay legible and keep personal growth independent', () {
    const profile =
        MarkGrowth(days: 365, recentEntries: 15, samples: 10, nights: 9);
    for (final theme in ThemeRegistry.all) {
      for (final dark in [false, true]) {
        final resolved = theme.resolve(dark: dark);
        final colors = resolved.colorScheme;
        final mark = profile.painter(resolved);
        expect(mark.strength, profile.strength);
        expect(mark.moon, isTrue);
        expect(mark.opening, .625);
        expect(mark.ink, isNot(mark.accent));
        for (final color in [mark.ink, mark.accent]) {
          final a = colors.surface.computeLuminance() + .05,
              b = color.computeLuminance() + .05;
          expect(a > b ? a / b : b / a, greaterThanOrEqualTo(3),
              reason: '${theme.id} dark=$dark');
        }
      }
    }
  });
  test('mark uses the actual theme accent and keeps its hue', () {
    const profile = MarkGrowth(days: 127);
    for (final manifest in ThemeRegistry.all) {
      for (final dark in [false, true]) {
        final theme = manifest.resolve(dark: dark);
        final swatch = dark
            ? manifest.effectivePalette.darkAccent
            : manifest.effectivePalette.accent;
        final accent = profile.painter(theme).accent;
        final delta =
            (HSLColor.fromColor(swatch).hue - HSLColor.fromColor(accent).hue)
                .abs();
        expect(delta < 1 || delta > 359, isTrue, reason: manifest.id);
      }
    }
  });
  test(
      'sky summary explains the selected icon, including ties and limited data',
      () {
    String describe(int n) => MarkGrowth(samples: 8, nights: n).skySummary;
    expect(const MarkGrowth(samples: 5, nights: 1).skySummary, '多在白天动笔');
    expect(const MarkGrowth(samples: 5, nights: 4).skySummary, '多在夜间动笔');
    expect(describe(2), contains('多在白天'));
    expect(describe(3), contains('白天动笔稍多'));
    expect(describe(4), contains('一样多'));
    expect(describe(5), contains('夜间动笔稍多'));
    expect(describe(6), contains('多在夜间'));
    expect(
        const MarkGrowth(samples: 4, nights: 4).skySummary, contains('还在了解'));
  });
  final finder = find
      .byWidgetPredicate((w) => w is CustomPaint && w.painter is ShinenMark);
  ShinenMark painted(WidgetTester t) =>
      t.widget<CustomPaint>(finder.first).painter! as ShinenMark;
  Future<MarkGrowth> growth() => Future.value(const MarkGrowth(
      entries: 22, days: 15, years: 3, samples: 12, nights: 10));
  Widget host(MarkSession session,
          {bool visible = true, bool still = false, Key? key}) =>
      MaterialApp(
          home: Scaffold(
              body: MarkVisibility(
                  visible: visible,
                  child: MediaQuery(
                      data: MediaQueryData(disableAnimations: still),
                      child: Center(
                          child: MarkButton(
                              key: key,
                              session: session,
                              growth: growth()))))));
  testWidgets(
      'waits for visibility, opens once in 1.5s, tap replays; remount does not',
      (t) async {
    final s = MarkSession();
    await t.pumpWidget(host(s, visible: false));
    await t.pump(const Duration(seconds: 2));
    expect(s.played, isFalse);
    await t.pumpWidget(host(s));
    await t.pump(const Duration(milliseconds: 999));
    expect(painted(t).progress, 1);
    await t.pump(const Duration(milliseconds: 1));
    await t.pump();
    expect(s.played, isTrue);
    expect(painted(t).progress, 0);
    await t.pump(const Duration(milliseconds: 750));
    expect(painted(t).progress, closeTo(.5, .01));
    expect(painted(t).rings, 4);
    expect(painted(t).moon, isTrue);
    await t.pump(const Duration(milliseconds: 750));
    expect(painted(t).progress, 1);
    await t.pumpWidget(host(s, key: UniqueKey()));
    await t.pump(const Duration(milliseconds: 1200));
    await t.pump();
    expect(painted(t).progress, 1);
    await t.tap(find.byType(MarkButton));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(painted(t).progress, inExclusiveRange(0, 1));
    await t.pumpWidget(host(s, still: true));
    await t.pump();
    expect(painted(t).progress, 1);
  });
  for (final action in ['long press', 'mouse', 'reduced']) {
    testWidgets('growth detail by $action', (t) async {
      final s = MarkSession();
      await t.pumpWidget(host(s, still: action == 'reduced'));
      await t.pump();
      final target = find.byType(MarkButton);
      if (action == 'long press') {
        await t.longPress(target);
      } else if (action == 'mouse') {
        await t.tap(target, kind: PointerDeviceKind.mouse, buttons: 2);
      } else {
        await t.tap(target);
      }
      await t.pumpAndSettle();
      expect(find.text('我的拾年印记'), findsOneWidget);
      expect(find.text('共 22 篇'), findsOneWidget);
      expect(find.text('记录 15 天'), findsOneWidget);
      expect(find.text('重播'), findsNothing);
      expect(find.byIcon(Icons.replay), findsNothing);
      if (action != 'reduced') {
        await t.tap(
            find.descendant(of: find.byType(AlertDialog), matching: finder));
        await t.pump();
        await t.pump(const Duration(milliseconds: 600));
        final dialogMark =
            find.descendant(of: find.byType(AlertDialog), matching: finder);
        expect(
            (t.widget<CustomPaint>(dialogMark).painter! as ShinenMark).progress,
            closeTo(.4, .01));
        await t.pumpAndSettle();
      }
      await t.tap(find.text('知道了'));
      await t.pumpAndSettle();
      await t.pumpWidget(const SizedBox.shrink());
    });
  }
}
