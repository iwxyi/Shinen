// Run with tool/verify_themes.ps1. Test storage is isolated by flutter_test_config.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'support/theme_fonts.dart';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/core/routing/app_routes.dart';
import 'package:trace_stone/core/theme/theme_engine.dart';
import 'package:trace_stone/core/theme/mark_button.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/features/diary/presentation/diary_home_page.dart';
import 'package:trace_stone/features/diary/presentation/diary_edit_page.dart';
import 'package:trace_stone/features/settings/presentation/settings_page.dart';
import 'package:trace_stone/app/theme_controller.dart';

void main() {
  const enabled = bool.fromEnvironment('THEME_GALLERY');
  const sizes =
      String.fromEnvironment('SIZES', defaultValue: '320x700,840x780,1440x900');
  const themes = String.fromEnvironment('THEMES',
      defaultValue: 'daily,book,desk,retro98,galaxy,rings,courtyard');
  const pages = String.fromEnvironment('PAGES', defaultValue: 'today');
  const modes = String.fromEnvironment('MODES', defaultValue: 'light,dark');
  const scale = String.fromEnvironment('TEXT_SCALE', defaultValue: '1');
  const output =
      String.fromEnvironment('OUTPUT', defaultValue: 'build/theme-gallery');
  testWidgets(
      'render real responsive home pages using an isolated diary repository',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
            (call) async => null);
    await tester.runAsync(loadGalleryFonts);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final preload = tester.element(find.byType(Scaffold));
    await tester.runAsync(() async {
      for (final art in ['study', 'ink', 'garden']) {
        for (final w in [420, 1024]) {
          Object? failure;
          await precacheImage(AssetImage('assets/themes/$art-$w.jpg'), preload,
              onError: (e, stack) => failure = e);
          expect(failure, isNull, reason: '$art-$w');
        }
      }
    });
    final dir = Directory(output)..createSync(recursive: true);
    final shots = <Map<String, Object>>[];
    if (const bool.fromEnvironment('SETTINGS_ONLY')) {
      await themeController.reload();
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      for (final size in [
        const Size(390, 844),
        const Size(320, 640),
        const Size(1000, 780)
      ]) {
        final key = GlobalKey();
        tester.view.physicalSize = size;
        final narrow = size.width == 320;
        await tester.pumpWidget(MaterialApp(
            key: UniqueKey(),
            theme:
                narrow ? themeController.darkTheme : themeController.lightTheme,
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(narrow ? 1.5 : 1)),
                child: RepaintBoundary(key: key, child: child!)),
            home: const SettingsPage()));
        Future<void> snap(String id) async {
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '$id $size');
          await tester.runAsync(() async {
            final boundary = key.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
            final img = await boundary.toImage();
            try {
              final data = await img.toByteData(format: ui.ImageByteFormat.png);
              File('${dir.path}/$id-${size.width.toInt()}.png')
                  .writeAsBytesSync(data!.buffer.asUint8List());
            } finally {
              img.dispose();
            }
          });
        }

        await snap('settings');
        await tester.tap(find.text('主题设置'));
        await snap('center');
        await tester.tap(find.byTooltip('更多'));
        await snap('menu');
      }
      return;
    }
    final today = DateTime.now();
    for (final offset in [
      0,
      0,
      1,
      4,
      7,
      9,
      12,
      15,
      17,
      20,
      22,
      25,
      28,
      32,
      60,
      365,
      730
    ]) {
      final date = DateTime(today.year, today.month, today.day - offset);
      final first = offset == 0 &&
          (await const DiaryRepository().getEntriesForDate(date)).isEmpty;
      final time = date.add(Duration(hours: first ? 10 : 18));
      await const DiaryRepository().saveEntry(DiaryEntry(
          id: 'sample-$offset-${time.hour}',
          date: date,
          createdAt: time,
          updatedAt: time,
          title: first ? '旧书里的车票' : '在河边等一场日落',
          content: first
              ? '书架上那本诗集里，夹着一张去海边的车票。蓝色的字已经淡了，还记得那天火车靠窗的位置。'
              : '走到桥边时，夕阳刚好落在水面上。沿着堤岸慢慢往回走，路灯一盏一盏亮了起来。',
          location: '杭州',
          weather: '晴',
          temperature: '23'));
    }
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final requested = themes == 'all'
        ? ThemeRegistry.all
        : themes
            .split(',')
            .map((id) => ThemeRegistry.all.singleWhere((m) => m.id == id));
    const details = bool.fromEnvironment('DETAILS');
    final frames = details
        ? [
            for (final m in ThemeRegistry.all.where((m) =>
                !m.classic &&
                (const bool.fromEnvironment('COLLECTION') ||
                    const {
                      'book',
                      'daily',
                      'desk',
                      'study',
                      'ink',
                      'courtyard',
                      'galaxy',
                      'rings',
                      'retro98',
                      'glass'
                    }.contains(m.id))))
              for (final v in m.variants) m.withTone(v.$2),
            ...ThemeRegistry.all.where((m) => m.classic),
          ]
        : requested;
    if (details) tester.view.physicalSize = const Size(390, 844);
    for (final manifest in frames) {
      for (final mode in modes.split(',')) {
        final key = GlobalKey();
        await tester.pumpWidget(MaterialApp(
          key: UniqueKey(),
          theme: manifest.resolve(dark: mode == 'dark'),
          onGenerateRoute: AppRoutes.onGenerateRoute,
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(double.parse(scale))),
              child: RepaintBoundary(key: key, child: child!)),
          home: const DiaryHomePage(),
        ));
        if (details) {
          final id = manifest.id;
          Future<void> snap(String name, String label) async {
            expect(tester.takeException(), isNull, reason: '$id $name');
            final file = '$id-$name.png';
            await tester.runAsync(() async {
              final boundary = key.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
              final image = await boundary.toImage();
              final png =
                  await image.toByteData(format: ui.ImageByteFormat.png);
              File('${dir.path}/$file')
                  .writeAsBytesSync(png!.buffer.asUint8List());
              image.dispose();
            });
            shots.add({
              'theme': manifest.familyName,
              'page': label,
              'mode': mode,
              'size': '390x844',
              'file': file,
              'scale': '1'
            });
          }

          final standard = manifest.tone == null &&
              (!manifest.classic || id == 'journal') &&
              requested.any((m) => m.id == manifest.id);
          if (standard &&
              (['galaxy', 'courtyard', 'ink', 'glass'].contains(id) ||
                  manifest.layout.style.entrance != Entrance.automatic)) {
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 90));
            await snap('moving', '动效中帧');
          }
          await tester.pumpAndSettle();
          await snap('tone-${manifest.tone?.name ?? 'base'}',
              '配色 · ${manifest.toneName}');
          if (!standard) continue;
          if (id == 'book' || id == 'study') {
            await tester.tap(id == 'book'
                ? find.byTooltip('下一页')
                : find.textContaining(RegExp(r'^[开关]灯$')).first);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 140));
            await snap('moving', '动效中帧');
            await tester.pumpAndSettle();
            await snap('after', '交互后');
          }
          final story = find.textContaining(RegExp('河边等一场日落|旧书里的车票')).first;
          await tester.ensureVisible(story);
          await tester.pumpAndSettle();
          await tester.tap(story);
          await tester.pumpAndSettle();
          expect(find.byType(DiaryReader), findsOneWidget, reason: id);
          await snap('read', '阅读器');
          await tester.tap(find.byTooltip('返回'));
          await tester.pumpAndSettle();
          await tester.tap(id == 'journal'
              ? find.byType(FloatingActionButton).first
              : find.text('写日记').first);
          for (int i = 0; i < 12; i++) {
            await tester.pump(const Duration(milliseconds: 100));
            await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 16)));
          }
          expect(find.byType(DiaryEditPage), findsOneWidget, reason: id);
          expect(find.byType(EditableText), findsWidgets);
          await snap('edit', '编辑器');
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
          continue;
        }
        await tester.pumpAndSettle();
        for (final page in pages.split(',')) {
          const labels = {
            'today': '今日',
            'review': '时光',
            'chat': '树洞',
            'profile': '我'
          };
          if (page != 'today' || pages.split(',').first != 'today') {
            await tester.tap(find.text(labels[page]!).first);
            await tester.pumpAndSettle();
          }
          for (final spec in sizes.split(',')) {
            final dims = spec.split('x').map(double.parse).toList();
            tester.view.physicalSize = Size(dims.first, dims.last);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull,
                reason: '${manifest.id} $mode $page $spec');
            if (page == 'today') {
              expect(find.byType(MarkButton).hitTestable(), findsOneWidget,
                  reason: '${manifest.id} $mode $spec · 今日印记');
            }
            const samples =
                int.fromEnvironment('MOTION_SAMPLES', defaultValue: 1);
            for (int sample = 0; sample < samples; sample++) {
              if (sample > 0)
                await tester.pump(const Duration(milliseconds: 200));
              final suffix = sample == 0 ? '' : '-frame$sample';
              final file =
                  '${manifest.id}-$page-$mode-${spec}x$scale$suffix.png';
              await tester.runAsync(() async {
                final boundary = key.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
                final image = await boundary.toImage();
                expect(image.width, dims.first.toInt());
                expect(image.height, dims.last.toInt());
                final bytes =
                    await image.toByteData(format: ui.ImageByteFormat.png);
                File('${dir.path}/$file')
                    .writeAsBytesSync(bytes!.buffer.asUint8List());
                image.dispose();
              });
              shots.add({
                'theme': manifest.familyName,
                'page': sample == 0 ? labels[page]! : '动效 · ${sample * 200} ms',
                'mode': mode,
                'size': spec,
                'file': file,
                'scale': scale
              });
            }
          }
        }
      }
    }
    if (details) {
      await themeController.reload();
      final key = GlobalKey();
      await tester.pumpWidget(MaterialApp(
          theme: themeController.lightTheme,
          builder: (_, child) => RepaintBoundary(key: key, child: child!),
          home: const SettingsPage()));
      await tester.tap(find.text('主题设置'));
      await tester.pumpAndSettle();
      for (final step in ['主题中心', '经典拾年', '配色选项']) {
        if (step == '经典拾年') {
          await tester.tap(find.text('经典拾年'));
          await tester.pumpAndSettle();
        }
        if (step == '配色选项') {
          await tester.tap(find.widgetWithText(ChoiceChip, '旧相册'));
          await tester.pumpAndSettle();
        }
        await tester.runAsync(() async {
          final img = await (key.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage();
          File('${dir.path}/$step.png').writeAsBytesSync(
              (await img.toByteData(format: ui.ImageByteFormat.png))!
                  .buffer
                  .asUint8List());
          img.dispose();
        });
        shots.add({
          'theme': '主题中心',
          'page': step,
          'mode': 'light',
          'size': '390x844',
          'file': '$step.png',
          'scale': '1'
        });
      }
    }
    File('${dir.path}/shots.json').writeAsStringSync(jsonEncode(shots));
    final template = File('tool/theme_gallery.html').readAsStringSync();
    File('${dir.path}/index.html').writeAsStringSync(
        template.replaceFirst('/*SHOTS*/', jsonEncode(shots)));
    if (const int.fromEnvironment('MOTION_SAMPLES', defaultValue: 1) > 1) {
      final player = File('tool/theme_motion.html').readAsStringSync();
      File('${dir.path}/motion.html').writeAsStringSync(
          player.replaceFirst('/*SHOTS*/', jsonEncode(shots)));
    }
    expect(shots, isNotEmpty);
  }, skip: !enabled, timeout: const Timeout(Duration(minutes: 20)));
}
