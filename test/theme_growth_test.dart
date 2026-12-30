import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trace_stone/core/theme/record_growth.dart';
import 'package:trace_stone/core/theme/theme_engine.dart';
import 'package:trace_stone/core/theme/memory_atlas.dart';
import 'package:trace_stone/core/theme/today_template.dart';

void main() {
  const sample = {
    'a': '2024-02-29',
    'b': '2024-02-29',
    'c': '2025-06-20',
    'd': '2025-06-22'
  };
  test('unique valid dates drive bounded milestones across years', () {
    final index =
        RecordIndex({...sample, 'bad': '2025-02-29', 'bad2': 'not-a-date'});
    expect(index.months, ['2024-02', '2025-06']);
    expect(index.dayCount, 3);
    expect(index.stage, 1);
    expect(index.next, 7);
    final dates = <String, String>{};
    for (int i = 1; i <= 3651; i++) {
      dates['$i'] = DateTime.utc(2010, 1, i).toIso8601String().substring(0, 10);
      if (RecordIndex.thresholds.contains(i)) {
        expect(RecordIndex(dates).stage, RecordIndex.thresholds.indexOf(i) + 1);
      }
    }
    expect(RecordIndex(dates).next, isNull);
    expect(RecordIndex(dates).stage, 16);
  });
  for (final kind in [HistoryLayout.garden, HistoryLayout.galaxy]) {
    testWidgets(
        '${kind.name} growth survives browsing and follows removal and backfill',
        (t) async {
      Future<void> show(Map<String, String> dates) async {
        await t.pumpWidget(MaterialApp(
            home: Scaffold(
                body: ListView(children: [
          MemoryAtlas(kind: kind, dates: dates, open: (_, __) {}, compact: true)
        ]))));
        await t.pumpAndSettle();
      }

      await show(sample);
      final caption = find.textContaining('累计 3 天 · 1');
      expect(caption, findsOneWidget);
      await t.tap(find.byTooltip('上一个有记录的月'));
      await t.pumpAndSettle();
      expect(caption, findsOneWidget);
      expect(find.text('1 天 · 2 篇'), findsOneWidget);
      await show({...sample}..remove('c'));
      expect(find.textContaining('累计 2 天 · 0'), findsOneWidget);
      await show({...sample, 'old': '2016-09-15'});
      expect(find.textContaining('累计 4 天 · 1'), findsOneWidget);
    });
  }
  testWidgets('study opens the chosen entry and removes empty volumes',
      (t) async {
    String? opened;
    Future<void> show(Map<String, String> dates) async {
      const blank = SizedBox.shrink();
      await t.pumpWidget(MaterialApp(
          theme: ThemeRegistry.study.resolve(dark: false),
          home: TodayTemplate(TodayModules(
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
              openMemory: (id, _) => opened = id))));
      await t.pumpAndSettle();
    }

    await show(sample);
    expect(find.text('书房藏书 · 2 册'), findsOneWidget);
    await t.ensureVisible(find.text('2 月'));
    await t.pumpAndSettle();
    await t.tap(find.text('2 月'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('memory-b')).last);
    await t.pumpAndSettle();
    expect(opened, 'b');
    await show({...sample}
      ..remove('a')
      ..remove('b'));
    expect(find.text('书房藏书 · 1 册'), findsOneWidget);
    expect(find.text('2 月'), findsNothing);
    await show({});
    expect(find.textContaining('书架上就会多一本书'), findsOneWidget);
  });
}
