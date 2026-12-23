// Standalone release probe. Run via tool/verify_theme_media_web.ps1.
import 'dart:js_interop';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:trace_stone/core/theme/theme_bundle.dart';

@JS('document.title')
external set result(JSString value);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    for (final name in ['cloud', 'meadow']) {
      final bytes = await rootBundle.load('assets/themes/$name.shinentheme');
      final item = await ThemeBundle.parse(Uint8List.sublistView(bytes));
      if (item.layout.style.assets['wallpaper.jpg']?.isNotEmpty != true) {
        throw StateError('Missing wallpaper in $name');
      }
    }
    result = 'THEME_MEDIA_OK'.toJS;
  } catch (error) {
    result = 'THEME_MEDIA_FAILED $error'.toJS;
  }
}
