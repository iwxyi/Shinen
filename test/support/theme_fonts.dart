import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/services.dart';

Future<void> loadGalleryFonts() async {
  final root = Platform.environment['FLUTTER_ROOT']!;
  final fonts = '$root/bin/cache/artifacts/material_fonts';
  for (final family in [
    'Roboto',
    'Ahem',
    'Georgia',
    'SimSun',
    'Consolas',
    'MaterialIcons'
  ]) {
    final paths = family == 'MaterialIcons'
        ? ['$fonts/materialicons-regular.otf']
        : Platform.isWindows
            ? [
                'C:/Windows/Fonts/${family == 'Georgia' || family == 'SimSun' ? 'simsun.ttc' : 'Deng.ttf'}'
              ]
            : [
                '$fonts/roboto-regular.ttf',
                'assets/fonts/ShinenUICJK-Regular.otf'
              ];
    final loader = FontLoader(family);
    for (final path in paths) {
      loader.addFont(
          Future.value(ByteData.sublistView(File(path).readAsBytesSync())));
    }
    await loader.load();
  }
}
