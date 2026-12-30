// flutter test --no-pub tool/mark_profiles_test.dart
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:trace_stone/core/theme/mark_button.dart';
import 'package:trace_stone/core/theme/theme_engine.dart';

void main() {
  test('compare growth profiles with the same palette', () async {
    for (final dark in [false, true]) {
      final theme = ThemeRegistry.baseline.resolve(dark: dark);
      final rec = ui.PictureRecorder();
      final canvas = ui.Canvas(rec)
        ..drawColor(theme.colorScheme.surface, ui.BlendMode.src);
      for (final i in [0, 1, 2, 3, 4]) {
        for (final row in [0, 1]) {
          final p = MarkGrowth(
              years: 2,
              months: row == 0 ? 12 : 0,
              days: row == 0 ? 120 : [0, 7, 30, 365, 3650][i],
              recentEntries: row == 0 ? [0, 5, 10, 20, 30][i] : 15);
          for (final side in [160.0, 37.0]) {
            canvas.save();
            canvas.translate(i * 160.0, row * 196.0);
            if (side < 64) canvas.translate((160 - side) / 2, 154);
            final mark = p.painter(theme, small: side < 64);
            // Isolate the tested variable; keep the ring shape fixed.
            mark.paint(canvas, ui.Size.square(side));
            canvas.restore();
          }
        }
      }
      final picture = rec.endRecording();
      final img = await picture.toImage(800, 392);
      final dir = Directory('build/mark-motion')..createSync(recursive: true);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      await File('${dir.path}/stats-${dark ? "dark" : "light"}.png')
          .writeAsBytes(data!.buffer.asUint8List());
      img.dispose();
      picture.dispose();
    }
  });
  test('same history across theme palettes', () async {
    const themes = [
      ThemeRegistry.baseline,
      ThemeRegistry.galaxy,
      ThemeRegistry.garden,
      ThemeRegistry.glass
    ];
    const profile = MarkGrowth(
        entries: 127,
        days: 127,
        years: 2,
        months: 14,
        recentEntries: 1,
        samples: 5,
        nights: 1);
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    for (final dark in [false, true]) {
      for (final manifest in themes) {
        final theme = manifest.resolve(dark: dark);
        canvas.save();
        canvas.translate(themes.indexOf(manifest) * 148.0, dark ? 148 : 0);
        canvas.drawRect(const ui.Rect.fromLTWH(0, 0, 148, 148),
            ui.Paint()..color = theme.colorScheme.surface);
        profile.painter(theme).paint(canvas, const ui.Size.square(148));
        canvas.restore();
      }
    }
    final picture = recorder.endRecording();
    final img = await picture.toImage(592, 296);
    final dir = Directory('build/mark-motion')..createSync(recursive: true);
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    await File('${dir.path}/palettes.png')
        .writeAsBytes(data!.buffer.asUint8List());
    img.dispose();
    picture.dispose();
  });
  test('changing gradient strength affects only the rings', () async {
    final theme = ThemeRegistry.baseline.resolve(dark: false);
    Future<List<int>> render(int days, double t) async {
      final rec = ui.PictureRecorder();
      MarkGrowth(days: days, recentEntries: 15)
          .painter(theme, progress: t)
          .paint(ui.Canvas(rec), const ui.Size.square(256));
      final picture = rec.endRecording();
      final image = await picture.toImage(256, 256);
      final bytes = await image.toByteData();
      image.dispose();
      picture.dispose();
      return bytes!.buffer.asUint32List();
    }

    for (final t in [.25, .62, 1.0]) {
      final plain = await render(0, t);
      final full = await render(3650, t);
      var changed = 0;
      for (var i = 0; i < plain.length; i++) {
        if (plain[i] == full[i]) continue;
        if (i % 256 >= 155 || i ~/ 256 >= 175)
          fail('Gradient leaked outside rings at pixel $i, progress $t');
        changed++;
      }
      expect(changed, t == .25 ? equals(0) : greaterThan(0));
    }
  });
}
