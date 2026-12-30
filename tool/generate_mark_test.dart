// flutter test tool/generate_mark_test.dart --no-pub
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:trace_stone/core/theme/shinen_mark.dart';

Future<Uint8List> icon(int size, {double scale = 1, bool mask = false}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final side = size.toDouble();
  canvas.translate(side / 2, side / 2);
  canvas.scale(side / 256);
  final tile = mask ? 256.0 : 256 * scale;
  canvas.drawRRect(
      ui.RRect.fromRectAndRadius(
          ui.Rect.fromCenter(center: ui.Offset.zero, width: tile, height: tile),
          ui.Radius.circular(mask ? 0 : tile * 56 / 256)),
      ui.Paint()..color = ShinenMark.paper);
  canvas.scale(scale);
  canvas.translate(-128, -128);
  ShinenMark(small: size <= 64, simple: size <= 32)
      .paint(canvas, const ui.Size.square(256));
  final picture = recorder.endRecording();
  final image = await picture.toImage(size, size);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  picture.dispose();
  image.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  test('Export the same static, anonymous mark for every launcher', () async {
    const sizes = [16, 24, 32, 48, 64, 128, 256];
    final header = ByteData(6 + 16 * sizes.length)
      ..setUint16(2, 1, Endian.little)
      ..setUint16(4, sizes.length, Endian.little);
    final payload = BytesBuilder();
    for (final (i, z) in sizes.indexed) {
      final bytes = await icon(z);
      final start = 6 + 16 * i;
      header
        ..setUint8(start, z % 256)
        ..setUint8(start + 1, z % 256)
        ..setUint16(start + 4, 1, Endian.little)
        ..setUint16(start + 6, 32, Endian.little)
        ..setUint32(start + 8, bytes.length, Endian.little)
        ..setUint32(
            start + 12, header.lengthInBytes + payload.length, Endian.little);
      payload.add(bytes);
      if (z == 32) await File('web/favicon.png').writeAsBytes(bytes);
    }
    await File('windows/runner/resources/app_icon.ico')
        .writeAsBytes([...header.buffer.asUint8List(), ...payload.takeBytes()]);
    for (final z in [16, 32, 64, 128, 256, 512, 1024]) {
      await File(
              'macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_$z.png')
          .writeAsBytes(await icon(z, scale: .82));
    }
    for (final z in [192, 512]) {
      await File('web/icons/Icon-$z.png').writeAsBytes(await icon(z));
      await File('web/icons/Icon-maskable-$z.png')
          .writeAsBytes(await icon(z, scale: .8, mask: true));
    }
  });
}
