// flutter test tool/mark_motion_test.dart --no-pub
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:trace_stone/core/theme/shinen_mark.dart';

void main() {
  test('render launch motion with the production painters', () async {
    final dir = Directory('build/mark-motion')..createSync(recursive: true);
    final stream = File('${dir.path}/motion.rgba').openWrite();
    for (var i = 0; i <= 45; i++) {
      final rec = ui.PictureRecorder();
      final c = ui.Canvas(rec);
      c.drawColor(ShinenMark.paper, ui.BlendMode.src);
      for (final count in [2, 4]) {
        c.save();
        c.translate(count == 2 ? 0 : 240, 0);
        if (count == 4) {
          c.drawRect(const ui.Rect.fromLTWH(0, 0, 240, 240),
              ui.Paint()..color = const ui.Color(0xff203349));
        }
        ShinenMark(
          progress: i / 45,
          rings: count,
          moon: count == 4,
          ink: count == 2
              ? const ui.Color(0xff3c492a)
              : const ui.Color(0xff85b5ab),
          accent: count == 2
              ? const ui.Color(0xff387569)
              : const ui.Color(0xffc3e6ff),
        ).paint(c, const ui.Size.square(240));
        c.restore();
      }
      final picture = rec.endRecording();
      final image = await picture.toImage(480, 240);
      final data = await image.toByteData();
      stream.add(data!.buffer.asUint8List());
      if (i % 3 == 0) {
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('${dir.path}/frame-$i.png')
            .writeAsBytes(png!.buffer.asUint8List());
      }
      image.dispose();
      picture.dispose();
    }
    await stream.close();
  });
}
