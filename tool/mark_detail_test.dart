import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trace_stone/core/theme/mark_button.dart';
import 'package:trace_stone/core/theme/theme_engine.dart';
import '../test/support/theme_fonts.dart';

void main() {
  testWidgets('mark detail layout and short explanations', (t) async {
    await t.runAsync(loadGalleryFonts);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    for (final width in [620, 360, 320]) {
      final key = GlobalKey();
      t.view.physicalSize = Size(width.toDouble(), width == 320 ? 600 : 740);
      await t.pumpWidget(MaterialApp(
          key: UniqueKey(),
          theme: ThemeRegistry.baseline.resolve(dark: width == 320),
          builder: (c, child) => MediaQuery(
              data: MediaQuery.of(c).copyWith(
                  textScaler: TextScaler.linear(width == 320 ? 1.5 : 1)),
              child: RepaintBoundary(key: key, child: child)),
          home: Scaffold(
              body: Center(
                  child: MarkButton(
                      session: MarkSession(),
                      growth: Future.value(const MarkGrowth(
                          entries: 127,
                          days: 127,
                          years: 2,
                          months: 14,
                          recentEntries: 1,
                          samples: 5,
                          nights: 1)))))));
      await t.pump();
      await t.longPress(find.byType(MarkButton));
      await t.pumpAndSettle();
      expect(find.text('多在白天动笔'), findsOneWidget);
      expect(find.text('圆日'), findsOneWidget);
      for (final s in ['书页', '渐变', '日月']) {
        expect(t.getTopLeft(find.text(s)).dx, t.getTopLeft(find.text('年轮')).dx);
      }
      expect(t.takeException(), isNull);
      final boundary =
          key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      await t.runAsync(() async {
        Directory('build/mark-motion').createSync(recursive: true);
        final image = await boundary.toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('build/mark-motion/detail-$width.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
      expect(find.text('印记如何变化？'), findsNothing);
      expect(find.textContaining('天中有'), findsNothing);
      await t.tap(find.text('知道了'));
      await t.pumpAndSettle();
      await t.pumpWidget(const SizedBox.shrink());
    }
  });
}
