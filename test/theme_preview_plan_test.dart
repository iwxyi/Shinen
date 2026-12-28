import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/app/theme_controller.dart';
import 'package:trace_stone/core/theme/theme_engine.dart';
import 'package:trace_stone/core/theme/preview_plan.dart';
import 'package:trace_stone/core/theme/life_options.dart';
import 'package:trace_stone/core/theme/record_growth.dart';
import 'package:trace_stone/core/theme/today_template.dart';
import 'package:trace_stone/features/settings/presentation/settings_page.dart';
import 'support/theme_fonts.dart';

void main() {
  test('all sample steps use the promised unit even at a calendar boundary',
      () {
    for (final item in ThemeRegistry.all) {
      final plan = ThemePreviewPlan.forTheme(item);
      for (final n in plan.steps) {
        final data = RecordIndex(plan.dates(n, DateTime(2024, 1, 1)));
        expect(
            switch (plan.unit) {
              PreviewUnit.days => data.dayCount,
              PreviewUnit.entries => data.entryCount,
              PreviewUnit.years => data.years.length,
              PreviewUnit.months => data.months.length,
              _ => n
            },
            n,
            reason: item.name);
        if (plan.unit == PreviewUnit.entries) expect(data.dayCount, 1);
      }
    }
  });
  test('sample distributions make the individual theme features visible', () {
    final now = DateTime(2024, 3, 1);
    RecordIndex sample(String id, int n) {
      final plan = ThemePreviewPlan.forTheme(
          ThemeRegistry.all.firstWhere((m) => m.id == id));
      final dates = plan.dates(n, now);
      expect(
          dates.values.every((d) => !DateTime.parse(d).isAfter(now)), isTrue);
      return RecordIndex(dates);
    }

    for (final id in ['study', 'shelf']) {
      final books = sample(id, 6);
      expect(books.byMonth.values.map((days) => days.length).toSet().length,
          greaterThan(3));
    }
    for (final id in ['metrics', 'reel']) {
      final week = sample(id, 7);
      expect(
          week.byMonth.values
              .expand((m) => m.values)
              .map((ids) => ids.length)
              .toSet(),
          {1, 2, 3, 4, 5});
    }
    expect(sample('sketch', 1).entryCount, 2);
  });
  testWidgets(
      'all families render their own controls and change sample without applying',
      (t) async {
    const folder = String.fromEnvironment('PLAN_PROOF');
    if (folder.isNotEmpty) await t.runAsync(loadGalleryFonts);
    SharedPreferences.setMockInitialValues({});
    await themeController.reload();
    final original = themeController.current;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1000, 840);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final key = GlobalKey();
    await t.pumpWidget(MaterialApp(
        theme: themeController.lightTheme,
        builder: (context, child) => RepaintBoundary(key: key, child: child),
        home: const SettingsPage()));
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f.first);
      await t.tap(f.first);
      await t.pumpAndSettle();
    }

    Future<void> shot(String name) async {
      if (folder.isEmpty) return;
      await t.runAsync(() async {
        final b =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final image = await b.toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        Directory(folder).createSync(recursive: true);
        File('$folder/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }

    await tap(find.text('主题设置'));
    for (final m in [
      themeController.classic,
      ...ThemeRegistry.all.where((m) => !m.classic)
    ]) {
      final sample = find.byKey(ValueKey('sample-${m.id}'));
      await t.scrollUntilVisible(sample, 240,
          scrollable: find
              .descendant(
                  of: find.byType(ListView).first,
                  matching: find.byType(Scrollable))
              .first);
      await tap(sample);
      await tap(find.text('动态体验'));
      final plan = ThemePreviewPlan.forTheme(m);
      expect(find.byType(DropdownButton<LifeSeason>),
          m.hasSeason ? findsOneWidget : findsNothing,
          reason: m.id);
      expect(
          find.byTooltip('模拟天气'), m.hasWeather ? findsOneWidget : findsNothing,
          reason: m.id);
      if (plan.steps.isNotEmpty) {
        final n = plan.steps.last;
        await tap(find.widgetWithText(ChoiceChip, plan.label(n)));
        if (plan.unit == PreviewUnit.entries)
          expect(
              t
                  .widget<TodayTemplate>(find.byType(TodayTemplate))
                  .modules
                  .stories
                  .length,
              n);
        if (m.id == 'ink') expect(find.text('积墨 3650 日'), findsOneWidget);
      }
      await shot(m.id);
      if (m.id == 'sketch') {
        await tap(find.byTooltip('下一篇'));
        expect(find.text('第 2 页'), findsOneWidget);
        await tap(find.byTooltip('上一篇'));
        expect(find.text('第 1 页'), findsOneWidget);
      }
      t.view.physicalSize = const Size(320, 700);
      await t.pumpAndSettle();
      await shot('${m.id}-small');
      if (m.id == 'ink') {
        await tap(find.byTooltip('更多阶段'));
        await tap(find.widgetWithText(CheckedPopupMenuItem<int>, '1825 天'));
        expect(find.text('积墨 1825 日'), findsOneWidget);
      }
      if (m.id == 'courtyard') {
        await tap(find.widgetWithText(ChoiceChip, '3 天'));
        expect(find.textContaining('累计 3 天 · 1 簇藤花'), findsOneWidget);
      }
      expect(t.takeException(), isNull, reason: m.id);
      t.view.physicalSize = const Size(1000, 840);
      await t.pumpAndSettle();
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(themeController.current, original);
    }
  }, timeout: const Timeout(Duration(minutes: 8)));
}
