import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/core/theme/life_scene.dart';
import 'package:trace_stone/core/theme/theme_engine.dart';
import 'package:trace_stone/features/settings/presentation/profile_page.dart';
import 'support/theme_fonts.dart';

void main() {
  testWidgets('profile heading spans aligned cards in all theme families',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    const folder = String.fromEnvironment('PROFILE_REVIEW');
    if (folder.isNotEmpty) await t.runAsync(loadGalleryFonts);
    addTearDown(() => t.binding.setSurfaceSize(null));
    final key = GlobalKey();
    final themes = [
      ThemeRegistry.all.firstWhere((m) => m.classic),
      ...ThemeRegistry.all.where((m) => !m.classic)
    ];
    expect(themes, hasLength(25));
    for (final m in themes) {
      for (final dark in [false, true]) {
        for (final width in [1000, 700, 390, 320]) {
          await t.binding.setSurfaceSize(Size(width.toDouble(), 800));
          await t.pumpWidget(MaterialApp(
              themeAnimationDuration: Duration.zero,
              theme: m.resolve(dark: dark),
              builder: (context, child) => MediaQuery(
                  data:
                      MediaQuery.of(context).copyWith(disableAnimations: true),
                  child: RepaintBoundary(key: key, child: child)),
              home: const ProfilePage()));
          await t.pumpAndSettle();
          Rect card(String label) {
            final widget = find
                .ancestor(of: find.text(label), matching: find.byType(Card))
                .first;
            return t.getRect(find
                .descendant(of: widget, matching: find.byType(Material))
                .first);
          }

          final heading = t.getRect(find.byType(LifeProfileHeading));
          final account = card('未登录用户'),
              tools = card('线索档案'),
              profile = card('用户画像');
          if (folder.isNotEmpty && m.id == 'study') {
            final queue = find.text('日记整理进度');
            expect(t.getSize(queue).height, lessThan(32));
          }
          expect(heading.left, account.left);
          expect(
              t
                  .getRect(find.descendant(
                      of: find.byType(LifeProfileHeading),
                      matching: find.byType(Divider)))
                  .right,
              profile.right);
          expect(heading.bottom, account.top);
          expect(tools.top - account.bottom, 16);
          expect(heading.right, profile.right);
          if (width >= 700 && m.layout.profile != ProfileLayout.cards) {
            expect(profile.top, account.top, reason: m.name);
            expect(profile.left - account.right, 16);
          } else {
            expect(profile.top - tools.bottom, 16);
          }
          if (folder.isNotEmpty && (m.id == 'study' || width == 1000)) {
            await t.runAsync(() async {
              final boundary = key.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
              final frame = await boundary.toImage();
              final bytes =
                  await frame.toByteData(format: ui.ImageByteFormat.png);
              frame.dispose();
              Directory(folder).createSync(recursive: true);
              File('$folder/${m.id}-$width-$dark.png')
                  .writeAsBytesSync(bytes!.buffer.asUint8List());
            });
          }
        }
      }
    }
  });
}
