import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../../core/theme/theme_pack.dart';
import '../../core/theme/theme_bundle.dart';
import '../../core/theme/theme_engine.dart';

/// Only a user-entered source is contacted. Catalog entries cannot initiate
/// further downloads, redirect to an asset, or request application credentials.
abstract final class ThemeCatalog {
  static const limit = 256 * 1024;
  static List<ThemeManifest> parse(List<int> bytes) {
    if (bytes.length > limit) throw const FormatException('目录过大');
    final text = utf8.decode(bytes);
    if (RegExp(r'[\[\{]').allMatches(text).length > 200)
      throw const FormatException('目录结构过深');
    final raw = jsonDecode(text);
    final list = raw is List ? raw : [raw];
    if (list.isEmpty || list.length > 32)
      throw const FormatException('目录需要包含 1 到 32 套主题');
    final result = [
      for (final item in list) ThemePack.parse(utf8.encode(jsonEncode(item)))
    ];
    if (result.map((e) => e.id).toSet().length != result.length)
      throw const FormatException('主题标识重复');
    return result;
  }

  /// A static catalog of inline, reviewed bundles. No cross-origin follow-up URLs.
  static Future<List<ThemeManifest>> parseShelf(List<int> bytes) async {
    if (bytes.length > 6 * 1024 * 1024) throw const FormatException('商店目录过大');
    final raw = utf8.decode(bytes);
    if (!RegExp(r'^\s*\[[A-Za-z0-9+/=",\s]*\]\s*$').hasMatch(raw))
      throw const FormatException('目录必须是平铺列表');
    final records = jsonDecode(raw);
    if (records is! List || records.isEmpty || records.length > 32)
      throw const FormatException('目录需要包含 1 到 32 套主题');
    final themes = <ThemeManifest>[];
    for (final record in records) {
      if (record is! String) throw const FormatException('无效商店条目');
      final m = await ThemeBundle.parse(base64Decode(record));
      if (m.license == '个人使用' || themes.any((a) => a.id == m.id))
        throw const FormatException('授权或标识不可用');
      themes.add(m);
    }
    return themes;
  }

  static Future<List<ThemeManifest>> fetch(Uri uri,
      {http.Client? client}) async {
    if (uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      throw const FormatException('请输入可信的 HTTPS 目录地址');
    }
    final binary = uri.path.toLowerCase().endsWith(".shinentheme");
    final shelf = uri.path.toLowerCase().endsWith('.shinenstore');
    final max = shelf
        ? 6 * 1024 * 1024
        : binary
            ? ThemeBundle.limit
            : limit;
    final transport = client ?? http.Client();
    try {
      return await (() async {
        final response = await transport
            .send(http.Request('GET', uri)..followRedirects = false);
        if (response.statusCode != 200)
          throw const FormatException('无法读取目录，请检查地址或网络');
        if ((response.contentLength ?? 0) > max)
          throw const FormatException('目录过大');
        final bytes = <int>[];
        await for (final chunk in response.stream) {
          if (bytes.length + chunk.length > max)
            throw const FormatException('目录过大');
          bytes.addAll(chunk);
        }
        if (binary) return [await ThemeBundle.parse(bytes)];
        if (shelf) return parseShelf(bytes);
        return parse(bytes);
      })()
          .timeout(const Duration(seconds: 15));
    } finally {
      if (client == null) transport.close();
    }
  }
}
