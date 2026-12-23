import 'dart:convert';
import 'dart:typed_data';
import 'app_theme.dart';
import 'theme_engine.dart';

/// One bounded, declarative file. A pattern is a 16 x 16 one-bit tile.
/// No paths, code, fonts or externally loaded resources are interpreted.
abstract final class ThemePack {
  static const maxBytes = 16384;
  static const licenses = ['个人使用', 'CC0-1.0', 'CC-BY-4.0', 'CC-BY-SA-4.0'];
  static const _fields = {
    'format',
    'id',
    'name',
    'author',
    'license',
    'version',
    'description',
    'palette',
    'today',
    'navigation',
    'history',
    'chat',
    'profile',
    'editor',
    'reader',
    'motion',
    'icons',
    'backdrop',
    'type',
    'order',
    'full',
    'pattern',
    'finish',
    'speed',
    'spacing',
    'radius',
    'light',
    'gesture',
    'entrance',
    'chart',
    'sound',
    'tone'
  };
  static Map<String, Object> encode(ThemeManifest m) {
    final l = m.layout;
    return {
      'format': 1,
      'id': m.id,
      'name': m.name,
      'author': m.author,
      'license': m.license,
      'version': m.version,
      'description': m.description,
      'palette': m.palette.scene.name,
      if (m.tone != null) 'tone': m.tone!.name,
      'today': l.today.name,
      'navigation': l.navigation.name,
      'history': l.history.name,
      'chat': l.chat.name,
      'profile': l.profile.name,
      'editor': l.editor.name,
      'reader': l.reader.name,
      'motion': l.motion.name,
      'icons': (l.icons ?? m.palette.scene).name,
      'backdrop': (l.backdrop ?? m.palette.scene).name,
      'type': (l.typography ?? m.palette.scene).name,
      'order': l.desk.order.map((v) => v.name).toList(),
      'full': l.desk.full.map((v) => v.name).toList(),
      'pattern': l.pattern,
      'finish': l.style.finish.name,
      'speed': l.style.speed,
      'spacing': l.style.spacing,
      if (l.style.radius != null) 'radius': l.style.radius!,
      'light': l.style.light.name,
      'gesture': l.style.gesture.name,
      'entrance': l.style.entrance.name,
      'chart': l.style.chart.name,
      'sound': l.style.sound,
    };
  }

  static ThemeManifest parse(List<int> bytes) {
    if (bytes.length > maxBytes) throw const FormatException('主题包超过 16 KB');
    final raw = utf8.decode(bytes);
    // The schema has one flat object with arrays of scalars.
    if (RegExp(r'[\[\{]').allMatches(raw).length > 6)
      throw const FormatException('嵌套结构不受支持');
    return decode(jsonDecode(raw));
  }

  static ThemeManifest decode(Object? value,
      {Map<String, Uint8List> assets = const {}}) {
    if (value is! Map<String, dynamic> ||
        value.keys.toSet().difference(_fields).isNotEmpty ||
        value['format'] != 1 ||
        value['format'] is! int) throw const FormatException('未知格式或未授权字段');
    String label(String key, int limit) {
      final s = value[key];
      if (s is! String ||
          s.trim().isEmpty ||
          s.length > limit ||
          RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069\[\]{}]')
              .hasMatch(s)) {
        throw FormatException('请检查 $key 的长度和内容');
      }
      return s.trim();
    }

    final id = label('id', 60);
    if (!RegExp(r'^user-[a-z0-9][a-z0-9-]{0,54}$').hasMatch(id))
      throw const FormatException('主题标识不可用');
    final version = value['version'];
    if (version is! int || version < 1 || version > 1000000)
      throw const FormatException('版本号无效');
    final license = label('license', 20);
    if (!licenses.contains(license)) throw const FormatException('缺少支持的授权声明');
    T choice<T extends Enum>(String key, List<T> allowed) =>
        allowed.firstWhere((v) => v.name == value[key],
            orElse: () => throw FormatException('不支持的 $key 选项'));
    List<DeskModule> modules(String key) {
      final raw = value[key];
      if (raw is! List ||
          raw.length > DeskModule.values.length ||
          raw.toSet().length != raw.length)
        throw const FormatException('模块列表无效');
      return List.unmodifiable(raw.map((n) => DeskModule.values.firstWhere(
          (m) => m.name == n,
          orElse: () => throw const FormatException('未知模块'))));
    }

    T optional<T extends Enum>(String key, List<T> values) =>
        value.containsKey(key) ? choice(key, values) : values.first;
    int number(String key, int min, int max, int fallback) {
      final n = value.containsKey(key) ? value[key] : fallback;
      if (n is! int || n < min || n > max) throw FormatException('参数越界 $key');
      return n;
    }

    if (value.containsKey('sound') && value['sound'] is! bool)
      throw const FormatException('无效音效设置');
    final style = ThemeStyle(
        finish: optional('finish', Finish.values),
        speed: number('speed', 50, 200, 100),
        spacing: number('spacing', 75, 125, 100),
        radius:
            value.containsKey('radius') ? number('radius', 0, 40, 10) : null,
        light: optional('light', SceneLight.values),
        gesture: optional('gesture', GestureMode.values),
        entrance: optional('entrance', Entrance.values),
        chart: optional('chart', ChartMode.values),
        sound: value['sound'] == true,
        assets: assets);
    final order = modules('order');
    if (order.length != DeskModule.values.length)
      throw const FormatException('缺少必要模块');
    final bitmap = value['pattern'];
    if (bitmap is! List ||
        (bitmap.isNotEmpty && bitmap.length != 16) ||
        bitmap.any((n) => n is! int || n < 0 || n > 65535))
      throw const FormatException('纹样需要 16 行有效像素');
    final palette = choice('palette', ThemeScene.values);
    return ThemeManifest(
        id, AppTheme.palettes.firstWhere((p) => p.scene == palette),
        name: label('name', 30),
        tone: value.containsKey('tone')
            ? choice('tone', ThemeScene.values)
            : null,
        author: label('author', 40),
        license: license,
        version: version,
        description: label('description', 100),
        layout: ThemeLayout(
          style: style,
          today: choice('today', TodayLayout.values),
          navigation: choice('navigation', HomeNavigation.values),
          history: choice('history', HistoryLayout.values),
          chat: choice('chat', ChatLayout.values),
          profile: choice('profile', ProfileLayout.values),
          editor: choice('editor', PaperStyle.values),
          reader: choice('reader', PaperStyle.values),
          motion: choice('motion', MotionStyle.values),
          icons: choice('icons', ThemeScene.values),
          backdrop: choice('backdrop', ThemeScene.values),
          typography: choice('type', ThemeScene.values),
          pattern: List<int>.unmodifiable(bitmap),
          desk:
              DeskLayout(order: order, full: Set.unmodifiable(modules('full'))),
        ));
  }
}
