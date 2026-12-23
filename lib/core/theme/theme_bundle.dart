import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:archive/archive.dart' show getCrc32;
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:xml/xml.dart';
import 'theme_engine.dart';
import 'theme_pack.dart';

/// Portable, deliberately restricted ZIP32 profile. Read in memory, never
/// extract to disk. STORE only: already compressed images, no decompression.
abstract final class ThemeBundle {
  static const limit = 4 * 1024 * 1024;
  static const slots = {
    'wallpaper.jpg',
    'wallpaper.png',
    'wallpaper.webp',
    'title.ttf',
    'title.otf',
    'today.svg',
    'history.svg',
    'chat.svg',
    'profile.svg',
    'tap.wav',
    'motion.json'
  };
  static final _fonts = <String>{};
  static String digest(List<int> bytes) => sha256.convert(bytes).toString();
  static Never bad(String reason) => throw FormatException(reason);
  static Uint8List encode(ThemeManifest m) {
    final assets = m.layout.style.assets;
    final cfg = ThemePack.encode(m);
    ThemePack.decode(cfg);
    final files = <String, Uint8List>{
      'manifest.json': utf8.encode(jsonEncode({
        'engine': 1,
        'theme': cfg,
        'assets': {for (final e in assets.entries) e.key: digest(e.value)}
      })),
      for (final e in assets.entries) 'assets/${e.key}': e.value
    };
    if (assets.keys.any((k) => !slots.contains(k))) bad('不支持的资源');
    final bytes = _zip(files);
    if (bytes.length > limit) bad('主题包超过 4 MiB');
    return bytes;
  }

  static Uint8List _zip(Map<String, Uint8List> files) {
    final out = BytesBuilder(), central = BytesBuilder();
    void word(BytesBuilder b, int v) => b.add([v & 255, (v >> 8) & 255]);
    void dword(BytesBuilder b, int v) {
      word(b, v);
      word(b, v >>> 16);
    }

    for (final e in files.entries) {
      final name = ascii.encode(e.key), data = e.value;
      final offset = out.length, crc = getCrc32(data);
      for (final b in [out, central]) {
        final dir = b == central;
        dword(b, dir ? 0x02014b50 : 0x04034b50);
        if (dir) word(b, 20);
        for (final v in [20, 0, 0, 0, 33]) {
          word(b, v);
        }
        for (final v in [crc, data.length, data.length]) {
          dword(b, v);
        }
        word(b, name.length);
        word(b, 0);
        if (dir) {
          for (int i = 0; i < 5; i++) {
            word(b, 0);
          }
          dword(b, offset);
        }
        b.add(name);
      }
      out.add(data);
    }
    final start = out.length;
    out.add(central.toBytes());
    dword(out, 0x06054b50);
    for (final v in [0, 0, files.length, files.length]) {
      word(out, v);
    }
    dword(out, central.length);
    dword(out, start);
    word(out, 0);
    return out.takeBytes();
  }

  static Future<ThemeManifest> parse(List<int> input) async {
    if (input.length > limit || input.length < 30) bad('主题包大小无效');
    try {
      final data = Uint8List.fromList(input);
      final bytes = ByteData.sublistView(data);
      int u16(int i) => bytes.getUint16(i, Endian.little);
      int u32(int i) => bytes.getUint32(i, Endian.little);
      final files = <String, Uint8List>{};
      int pos = 0;
      while (u32(pos) == 0x04034b50) {
        final n = u16(pos + 26), len = u32(pos + 18);
        if (n > 48 ||
            len > limit ||
            u16(pos + 8) != 0 ||
            u16(pos + 6) != 0 ||
            u16(pos + 28) != 0) bad('需要标准拾年 STORE 包');
        final name = ascii.decode(data.sublist(pos + 30, pos + 30 + n));
        if (files.containsKey(name) ||
            !(name == 'manifest.json' ||
                name.startsWith('assets/') &&
                    slots.contains(name.substring(7)))) bad('非法或重复文件名');
        pos += 30 + n;
        files[name] = data.sublist(pos, pos + len);
        pos += len;
      }
      if (!listEquals(data, _zip(files))) bad('目录、长度或 CRC 不匹配');
      final header = files.remove('manifest.json');
      if (header == null || header.length > ThemePack.maxBytes) bad('清单缺失或过大');
      final raw = utf8.decode(header);
      if (RegExp(r'[\[{]').allMatches(raw).length > 10) bad('清单层级异常');
      final m = jsonDecode(raw);
      if (m is! Map ||
          m.length != 3 ||
          m['engine'] != 1 ||
          m['assets'] is! Map ||
          m['assets'].length != files.length) bad('不兼容的主题清单');
      final assets = <String, Uint8List>{};
      for (final e in files.entries) {
        final k = e.key.substring(7);
        if (m['assets'][k] != digest(e.value)) bad('素材校验失败');
        assets[k] = e.value;
      }
      return await compose(m['theme'], assets);
    } on FormatException {
      rethrow;
    } catch (_) {
      bad('主题文件不完整');
    }
  }

  static Future<ThemeManifest> compose(
      Object? config, Map<String, Uint8List> assets) async {
    if (assets.values.fold<int>(0, (a, b) => a + b.length) >
        limit - ThemePack.maxBytes) bad('素材总量超限');
    if (assets.keys.where((k) => k.startsWith('wallpaper.')).length > 1 ||
        assets.keys.where((k) => k.startsWith('title.')).length > 1)
      bad('同一位置只允许一份素材');
    final item = ThemePack.decode(config, assets: Map.unmodifiable(assets));
    for (final e in assets.entries) {
      await validate(e.key, e.value);
    }
    if (assets['motion.json'] case final bytes?) {
      final motion = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      return ThemePack.decode({...ThemePack.encode(item), ...motion},
          assets: item.layout.style.assets);
    }
    return item;
  }

  // Encoded ImageDescriptor dimensions throw on Flutter Web. Bound the
  // declared size before invoking a browser decoder, then check the frame.
  static void _checkSize(int w, int h) {
    if (w <= 0 || h <= 0 || w > 4096 || h > 4096 || w * h > 6000000)
      bad('图片尺寸超限');
  }

  static void _checkHeader(String key, Uint8List bytes) {
    final d = ByteData.sublistView(bytes);
    if (key.endsWith('png')) {
      if (d.getUint32(0) != 0x89504e47 ||
          d.getUint32(4) != 0x0d0a1a0a ||
          d.getUint32(12) != 0x49484452) bad('PNG 文件头无效');
      return _checkSize(d.getUint32(16), d.getUint32(20));
    }
    if (key.endsWith('webp')) {
      if (d.getUint32(0) != 0x52494646 || d.getUint32(8) != 0x57454250)
        bad('WebP 文件头无效');
      switch (d.getUint32(12)) {
        case 0x56503820:
          return _checkSize(d.getUint16(26, Endian.little) & 0x3fff,
              d.getUint16(28, Endian.little) & 0x3fff);
        case 0x5650384c:
          final v = d.getUint32(21, Endian.little);
          return _checkSize(1 + (v & 0x3fff), 1 + ((v >> 14) & 0x3fff));
        case 0x56503858:
          int u24(int i) =>
              d.getUint16(i, Endian.little) + (bytes[i + 2] << 16);
          if (bytes[20] & 2 != 0) bad('请使用静态图片');
          return _checkSize(1 + u24(24), 1 + u24(27));
        default:
          bad('不支持的 WebP 格式');
      }
    }
    if (d.getUint16(0) != 0xffd8) bad('JPEG 文件头无效');
    int pos = 2;
    while (pos + 4 <= bytes.length && bytes[pos] == 255) {
      while (pos < bytes.length && bytes[pos] == 255) {
        pos++;
      }
      final marker = bytes[pos++];
      if (marker == 0xda || marker == 0xd9) break;
      final length = d.getUint16(pos);
      if (length < 2 || pos + length > bytes.length) break;
      if (marker >= 0xc0 &&
          marker <= 0xcf &&
          !const {0xc4, 0xc8, 0xcc}.contains(marker) &&
          length >= 8) {
        return _checkSize(d.getUint16(pos + 5), d.getUint16(pos + 3));
      }
      pos += length;
    }
    bad('无法读取 JPEG 尺寸');
  }

  static Future<void> validate(String k, Uint8List b) async {
    if (!slots.contains(k) || b.isEmpty || b.length > limit) bad('素材类型或大小不支持');
    try {
      if (k.startsWith('wallpaper.')) {
        _checkHeader(k, b);
        final codec = await ui.instantiateImageCodec(b);
        try {
          if (codec.frameCount != 1) bad('请使用静态图片');
          final frame = await codec.getNextFrame();
          try {
            _checkSize(frame.image.width, frame.image.height);
          } finally {
            frame.image.dispose();
          }
        } finally {
          codec.dispose();
        }
      } else if (k.endsWith('svg')) {
        if (b.length > 32768) bad('图标超过 32 KiB');
        final raw = utf8.decode(b);
        if (raw.contains('<!') ||
            raw.contains('&') ||
            raw.contains('<?') ||
            raw.contains('url(') ||
            '<'.allMatches(raw).length > 128) bad('请使用简化 SVG');
        final doc = XmlDocument.parse(raw);
        if (doc.rootElement.name.qualified != 'svg') bad('缺少 SVG 根节点');
        for (final node in doc.descendants.whereType<XmlElement>()) {
          if (!{
            'svg',
            'g',
            'path',
            'circle',
            'rect',
            'line',
            'polygon',
            'polyline',
            'ellipse'
          }.contains(node.name.qualified)) bad('图标含外部或动态元素');
          for (final a in node.attributes) {
            if (!{
                  'xmlns',
                  'viewBox',
                  'width',
                  'height',
                  'd',
                  'stroke',
                  'stroke-width',
                  'fill',
                  'fill-rule',
                  'stroke-linecap',
                  'stroke-linejoin',
                  'cx',
                  'cy',
                  'r',
                  'rx',
                  'ry',
                  'x',
                  'y',
                  'x1',
                  'x2',
                  'y1',
                  'y2',
                  'points'
                }.contains(a.name.qualified) ||
                a.value.toLowerCase().contains('url(')) bad('不支持的图标属性');
          }
        }
        final pic = await vg.loadPicture(SvgBytesLoader(b), null);
        pic.picture.dispose();
      } else if (k.startsWith('title.')) {
        final d = ByteData.sublistView(b);
        if (![0x00010000, 0x4f54544f].contains(d.getUint32(0)) ||
            d.getUint16(4) > 128 ||
            d.getUint16(4) < 4) bad('无效字体头');
        final count = d.getUint16(4);
        final tags = <String>{};
        final spans = <(int, int)>[];
        for (int i = 0; i < count; i++) {
          final base = 12 + 16 * i;
          final tag = ascii.decode(b.sublist(base, base + 4));
          final start = d.getUint32(base + 8);
          final length = d.getUint32(base + 12);
          final end = start + length;
          if (!tags.add(tag) ||
              start < 12 + 16 * count ||
              start % 4 != 0 ||
              end > b.length ||
              length == 0 ||
              spans.any((r) => start < r.$2 && r.$1 < end)) bad('字体表越界、重复或重叠');
          if (tag == 'head' &&
              (length < 54 || d.getUint32(start + 12) != 0x5f0f3cf5))
            bad('无效字体表头');
          if (tag == 'maxp' && (length < 6 || d.getUint16(start + 4) == 0))
            bad('字体不含字形');
          spans.add((start, end));
        }
        if (!tags.containsAll(
                {'head', 'maxp', 'cmap', 'hhea', 'hmtx', 'name'}) ||
            !(tags.containsAll({'glyf', 'loca'}) ||
                tags.contains('CFF ') ||
                tags.contains('CFF2'))) bad('缺少必要的字体表');
      } else if (k == 'tap.wav') {
        final d = ByteData.sublistView(b);
        int u(int i) => d.getUint16(i, Endian.little);
        final rate = d.getUint32(24, Endian.little);
        if (b.length < 46 ||
            ascii.decode(b.sublist(0, 4)) != 'RIFF' ||
            ascii.decode(b.sublist(8, 16)) != 'WAVEfmt ' ||
            ascii.decode(b.sublist(36, 40)) != 'data' ||
            b.length.isOdd ||
            d.getUint32(4, Endian.little) != b.length - 8 ||
            d.getUint32(16, Endian.little) != 16 ||
            d.getUint32(28, Endian.little) != rate * 2 ||
            u(32) != 2 ||
            u(20) != 1 ||
            u(22) != 1 ||
            u(34) != 16 ||
            rate < 8000 ||
            rate > 48000 ||
            b.length > 44 + rate * 4 ||
            d.getUint32(40, Endian.little) != b.length - 44)
          bad('仅允许两秒以内的单声道 PCM16 WAV');
      } else {
        if (b.length > 256) bad('动效配置过大');
        final spec = jsonDecode(utf8.decode(b));
        if (spec is! Map ||
            spec.length != 2 ||
            !Entrance.values.any((e) => e.name == spec['entrance']) ||
            spec['speed'] is! int ||
            spec['speed'] < 50 ||
            spec['speed'] > 200) bad('动效参数无效');
      }
    } on FormatException {
      rethrow;
    } catch (_) {
      bad('素材无法解码 $k');
    }
  }

  static Future<void> activate(ThemeManifest item) async {
    final style = item.layout.style;
    final family = style.family;
    if (family == null || _fonts.contains(family)) return;
    if (_fonts.length >= 12) bad('本次已加载 12 款字体，请重启后再试');
    final loader = FontLoader(family)
      ..addFont(Future.value(ByteData.sublistView(
          (style.assets['title.ttf'] ?? style.assets['title.otf'])!)));
    await loader.load();
    _fonts.add(family);
  }
}
