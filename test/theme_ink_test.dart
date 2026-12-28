import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trace_stone/core/theme/ink_river.dart';
import 'support/theme_fonts.dart';

void main() {
  test('ink vessel stays within the river channel on both art tiers', () {
    for (final width in [184.0, 292.0, 420.0, 1024.0]) {
      final size = Size(width, width / 1.5);
      for (int i = 0; i <= 100; i++) {
        final p = inkBoatPosition(size, i / 100);
        final x = p.dx / width;
        final y = p.dy / size.height;
        expect(x, inInclusiveRange(.379, .641));
        expect(y, inInclusiveRange(.576, .755));
        // Bounds from the two banks at the bends in the artwork.
        if (y < .65) expect(x, greaterThan(.55));
        if (y < .60) expect(x, greaterThan(.604));
        if (y > .72) expect(x, lessThan(.54));
      }
    }
  });
  testWidgets('ink seals count actual recording days and cap at ten',
      (t) async {
    const output = String.fromEnvironment('INK_PROOF');
    final key = GlobalKey();
    if (output.isNotEmpty) await t.runAsync(loadGalleryFonts);
    for (final days in [1, 364, 365, 1825, 3650, 7300]) {
      await t.pumpWidget(MaterialApp(
          home: Scaffold(
              body: RepaintBoundary(key: key, child: InkSignature(days)))));
      expect(find.text('积墨 $days 日'), findsOneWidget);
      expect(find.byKey(ValueKey('ink-seal-${days ~/ 365}')), findsNothing);
      if (days >= 365)
        expect(
            find.byKey(ValueKey('ink-seal-${(days ~/ 365).clamp(1, 10) - 1}')),
            findsOneWidget);
      if (output.isEmpty || ![365, 1825, 3650].contains(days)) continue;
      await t.runAsync(() async {
        final folder = Directory(output)..createSync(recursive: true);
        final plate = await ui.instantiateImageCodec(
            await File('assets/themes/ink-420.jpg').readAsBytes());
        final art = (await plate.getNextFrame()).image;
        final stamp = await (key.currentContext!.findRenderObject()!
                as RenderRepaintBoundary)
            .toImage();
        final r = ui.PictureRecorder();
        final c = Canvas(r);
        c.drawImage(art, Offset.zero, Paint());
        paintInkBoat(
            c,
            const Size(420, 280),
            days == 365
                ? 3
                : days == 1825
                    ? 9
                    : 16,
            immersive: false);
        c.drawImage(stamp, Offset(14, 270 - stamp.height.toDouble()), Paint());
        final pic = r.endRecording();
        final img = await pic.toImage(420, 280);
        final png = await img.toByteData(format: ui.ImageByteFormat.png);
        File('${folder.path}/$days.png')
            .writeAsBytesSync(png!.buffer.asUint8List());
        img.dispose();
        pic.dispose();
        stamp.dispose();
        art.dispose();
        plate.dispose();
      });
    }
  });
}
