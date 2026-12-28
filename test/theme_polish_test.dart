import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trace_stone/core/theme/memory_atlas.dart';
import 'package:trace_stone/core/theme/theme_engine.dart';
import 'package:trace_stone/core/theme/scene_paper.dart';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/features/companion/presentation/companion_page.dart';

void main() {
  testWidgets('companion only enables send for a meaningful draft', (t) async {
    SharedPreferences.setMockInitialValues({});
    await t.pumpWidget(MaterialApp(
        theme: ThemeRegistry.study.resolve(dark: true),
        home: const CompanionPage()));
    await t.pumpAndSettle();
    IconButton send() => t.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.arrow_upward));
    expect(send().onPressed, isNull);
    await t.enterText(find.byType(TextField), '  ');
    await t.pump();
    expect(send().onPressed, isNull);
    await t.enterText(find.byType(TextField), '今天');
    await t.pump();
    expect(send().onPressed, isNotNull);
    await t.enterText(find.byType(TextField), '');
    await t.pump();
    expect(send().onPressed, isNull);
  });
  testWidgets(
      'atlas restores the browsed month and list across timeline visits',
      (t) async {
    var timeline = false;
    var dates = {'a': '2025-04-08', 'b': '2026-01-05'};
    await t.pumpWidget(MaterialApp(
      theme: ThemeRegistry.lookup('soft').resolve(dark: true),
      home: Scaffold(body: StatefulBuilder(builder: (context, update) {
        return timeline
            ? TextButton(
                onPressed: () => update(() => timeline = false),
                child: const Text('主题视图'))
            : ListView(children: [
                MemoryAtlas(
                    kind: HistoryLayout.almanac,
                    dates: dates,
                    open: (_, __) {},
                    onTimeline: () => update(() => timeline = true))
              ]);
      })),
    ));
    Future<void> tap(Finder f) async {
      await t.tap(f);
      await t.pumpAndSettle();
    }

    expect(find.text('云端月历'), findsOneWidget);
    await tap(find.byTooltip('上一个有记录的月'));
    await tap(find.text('日期列表'));
    await tap(find.byTooltip('时间线'));
    await tap(find.text('主题视图'));
    expect(find.text('2025-04-08'), findsOneWidget);
    await tap(find.byTooltip('时间线'));
    dates = {'b': '2026-01-05'};
    await tap(find.text('主题视图'));
    expect(find.text('2026-01-05'), findsOneWidget);
  });

  testWidgets(
      'date without a location still shows the weekday and real weather takes priority',
      (t) async {
    Future<void> show(String? subtitle) => t.pumpWidget(MaterialApp(
        theme: ThemeRegistry.study.resolve(dark: false),
        home: Scaffold(
            body:
                SceneDate(date: DateTime(2026, 12, 28), subtitle: subtitle))));
    await show(null);
    expect(find.textContaining('周一'), findsOneWidget);
    await show('杭州 · 晴');
    expect(find.text('杭州 · 晴'), findsOneWidget);
  });
}
