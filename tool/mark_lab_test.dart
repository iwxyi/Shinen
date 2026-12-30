import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trace_stone/core/theme/shinen_mark.dart';
import '../test/support/theme_fonts.dart';
import 'mark_lab.dart';

void main() {
  testWidgets('interactive mark lab', (t) async {
    await t.runAsync(loadGalleryFonts);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final key = GlobalKey();
    final finder = find
        .byWidgetPredicate((w) => w is CustomPaint && w.painter is ShinenMark);
    ShinenMark mark() =>
        t.widget<CustomPaint>(finder.first).painter as ShinenMark;
    Future<void> snap(String name) async {
      final root =
          key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      await t.runAsync(() async {
        final image = await root.toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('build/lab-$name.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }

    t.view.physicalSize = const Size(1120, 740);
    await t.pumpWidget(RepaintBoundary(key: key, child: const MarkLab()));
    await t.pumpAndSettle();
    expect(mark().rings, 3);
    expect(mark().strength, closeTo(.59, .01));
    await snap('wide');
    await t.tap(find.text('深夜书写'));
    await t.pumpAndSettle();
    expect(mark().moon, true);
    expect(mark().opening, 1);
    await t.tap(find.text('直接调形'));
    await t.pumpAndSettle();
    await t.tap(find.text('4 条').last);
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextFormField), '2');
    await t.tap(find.text('确定'));
    await t.pumpAndSettle();
    expect(mark().rings, 2);
    await t.tap(find.byTooltip('夜间模式'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('播放'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 750));
    expect(mark().progress, closeTo(.5, .01));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('恢复示例'));
    await t.pumpAndSettle();
    await t.drag(find.byKey(const ValueKey((false, 3))), const Offset(130, 0));
    await t.pumpAndSettle();
    expect(mark().opening, greaterThan(.1));
    for (final width in [800, 390, 320]) {
      t.view.physicalSize = Size(width.toDouble(), 660);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await snap('$width');
    }
  });
}
