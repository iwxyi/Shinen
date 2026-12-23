import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trace_stone/core/theme/theme_bundle.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('decode bundled JPEG wallpapers using the platform codec', () async {
    for (final name in ['cloud', 'meadow']) {
      final file = await rootBundle.load('assets/themes/$name.shinentheme');
      final manifest = await ThemeBundle.parse(Uint8List.sublistView(file));
      expect(manifest.layout.style.assets['wallpaper.jpg'], isNotEmpty);
    }
  });
}
