import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/app/theme_controller.dart';
import 'package:trace_stone/app/trace_stone_app.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trace_stone/core/theme/app_theme.dart';
import 'package:trace_stone/core/theme/theme_engine.dart';
import 'package:trace_stone/core/theme/scene_paper.dart';
import 'package:trace_stone/features/settings/presentation/settings_page.dart';

void main() {
  test('every palette has a distinct scene and navigation set', () {
    expect(AppTheme.palettes.map((p) => p.scene).toSet(),
        ThemeScene.values.toSet());
    expect(AppTheme.palettes.map((p) => p.scene.icons.first).toSet(),
        hasLength(8));
  });

  testWidgets('theme samples render and respond at narrow widths in both modes',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final dark in [false, true]) {
      for (final p in ThemeRegistry.all) {
        final theme = p.resolve(dark: dark);
        var tapped = false;
        await tester.pumpWidget(MaterialApp(
            theme: theme,
            home: Scaffold(
              appBar: AppBar(
                  toolbarHeight: 86,
                  title: SceneDate(
                      date: DateTime(2026, 12, 23),
                      subtitle: '很长的城市名和天气信息 · 晴天 23°C'),
                  actions: const [Icon(Icons.search)]),
              body: ThemeSample(
                  manifest: p, selected: true, onTap: () => tapped = true),
            )));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: p.name);
        await tester.tap(find.text(p.name).last);
        expect(tapped, isTrue);
      }
    }
  });

  testWidgets('changing scenes and rail layout keeps the chat draft',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(1100, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(const TraceStoneApp());
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
        of: find.byType(NavigationBar), matching: find.text('树洞')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '保留草稿');
    for (final theme in [ThemeRegistry.newspaper, ThemeRegistry.book]) {
      await themeController.select(theme);
      await tester.pumpAndSettle();
      expect(find.text('保留草稿'), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);
    }
    await themeController.setPalette(AppTheme.seaSalt);
    await tester.pumpAndSettle();
    expect(themeController.palette, AppTheme.seaSalt);
    expect(
        Theme.of(tester.element(find.byType(Scaffold).first))
            .shinenColors
            .scene,
        ThemeScene.blueprint);
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.text('保留草稿'), findsOneWidget);
    await tester.binding.setSurfaceSize(const Size(390, 780));
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text('保留草稿'), findsOneWidget);
    await themeController.setPalette(AppTheme.decadePaper);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
