import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:xml/xml.dart' as xml;

import '../models/webdav_config.dart';
import 'webdav_client_port.dart';

class PackageWebDavClientFactory implements WebDavClientFactory {
  const PackageWebDavClientFactory();

  @override
  WebDavClient create(WebDavConfig config) => WebHttpDavClient(config);
}

class WebHttpDavClient implements WebDavClient, WebDavConditionalClient {
  WebHttpDavClient(this._config, {http.Client? httpClient})
      : _httpClient = httpClient ?? http.Client();

  final WebDavConfig _config;
  final http.Client _httpClient;
  Duration _timeout = const Duration(seconds: 30);

  @override
  void setTimeouts(Duration timeout) {
    _timeout = timeout;
  }

  @override
  Future<void> ping() async {
    final response = await _send('OPTIONS', '/');
    _expect(response, const [200, 204, 207], '连接测试失败');
  }

  @override
  Future<void> mkdirAll(String path) async {
    final normalized = _normalizePath(path);
    final segments = normalized.split('/').where((part) => part.isNotEmpty);
    var current = '';
    for (final segment in segments) {
      current = '$current/$segment';
      final response = await _send('MKCOL', current);
      _expect(response, const [201, 405], '创建远端目录失败');
    }
  }

  @override
  Future<List<WebDavRemoteFile>> readDir(String path) async {
    final normalized = _normalizePath(path);
    final response = await _send(
      'PROPFIND',
      normalized,
      headers: const {
        'Depth': '1',
        'Content-Type': 'application/xml;charset=UTF-8',
        'Accept': 'application/xml,text/xml',
      },
      body: utf8.encode(_propfindBody),
    );
    _expect(response, const [207], '读取远端目录失败');
    return _parseFiles(normalized, response.body);
  }

  @override
  Future<List<int>> read(String path) async {
    final response = await _send('GET', path);
    _expect(response, const [200], '读取远端文件失败');
    return response.bodyBytes;
  }

  @override
  Future<void> write(String path, Uint8List data) async {
    final response = await _send(
      'PUT',
      path,
      headers: const {'Content-Type': 'application/json;charset=UTF-8'},
      body: data,
    );
    _expect(response, const [200, 201, 204], '写入远端文件失败');
  }

  @override
  Future<({List<int> bytes, String? etag})?> readVersion(String path) async {
    final response = await _send('GET', path);
    if (response.statusCode == 404) return null;
    _expect(response, const [200], '读取云端版本失败');
    return (bytes: response.bodyBytes, etag: response.headers['etag']);
  }

  @override
  Future<void> writeVersion(String path, Uint8List data,
      {required String? etag}) async {
    final response = await _send('PUT', path,
        headers: {
          if (etag == null) 'If-None-Match': '*' else 'If-Match': etag,
          'Content-Type': 'application/octet-stream',
        },
        body: data);
    if (response.statusCode == 412) {
      throw WebDavWebException('云端备份已更新，请重试\n${_responseDiagnostic(response)}');
    }
    _expect(response, const [200, 201, 204], '提交云端版本失败');
  }

  Future<http.Response> _send(
    String method,
    String path, {
    Map<String, String> headers = const {},
    List<int>? body,
  }) async {
    final request = http.Request(method, _uri(path));
    request.headers.addAll({
      if (_config.username.trim().isNotEmpty ||
          _config.password.trim().isNotEmpty)
        'Authorization':
            'Basic ${base64Encode(utf8.encode('${_config.username.trim()}:${_config.password}'))}',
      ...headers,
    });
    if (body != null) request.bodyBytes = body;
    try {
      final streamed = await _httpClient.send(request).timeout(_timeout);
      return await http.Response.fromStream(streamed).timeout(_timeout);
    } on TimeoutException {
      throw WebDavWebException('WebDAV 请求超时\n${_requestDiagnostic(request)}');
    } on http.ClientException catch (error) {
      throw WebDavWebException(
        'WebDAV 网络请求失败\n${_requestDiagnostic(request)}\nHTTP 状态：不可读取（未获得可读取的 HTTP 响应）\n原始错误：${_redact(error.toString())}\n浏览器可能因跨域策略或网络故障隐藏响应；具体拦截原因请查看开发者工具 Console 和 Network 中的 OPTIONS 请求。',
      );
    }
  }

  Uri _uri(String path) {
    final base = Uri.parse(_config.normalizedUrl);
    final basePath = base.path.replaceAll(RegExp(r'/+$'), '');
    final remotePath = _normalizePath(path);
    return base.replace(path: '$basePath$remotePath');
  }

  String _normalizePath(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty || trimmed == '/') return '/';
    return trimmed.startsWith('/') ? trimmed : '/$trimmed';
  }

  void _expect(http.Response response, List<int> accepted, String message) {
    if (accepted.contains(response.statusCode)) return;
    final reason =
        response.reasonPhrase == null || response.reasonPhrase!.isEmpty
            ? ''
            : ' ${response.reasonPhrase}';
    throw WebDavWebException(
        '$message：HTTP ${response.statusCode}$reason\n${_responseDiagnostic(response)}');
  }

  String _redact(String value) {
    final credentials = base64Encode(
        utf8.encode('${_config.username.trim()}:${_config.password}'));
    var result = value.replaceAll('Basic $credentials', '[已隐藏凭证]');
    if (_config.password.isNotEmpty)
      result = result.replaceAll(_config.password, '[已隐藏密码]');
    return result;
  }

  String _requestDiagnostic(http.BaseRequest request) {
    final uri = request.url.replace(userInfo: '', query: '', fragment: '');
    final names = request.headers.keys.toList()..sort();
    final conditions = request.headers.entries
        .where(
            (e) => ['if-match', 'if-none-match'].contains(e.key.toLowerCase()))
        .map((e) => '${e.key}: ${e.value}')
        .join(', ');
    return _redact('请求：${request.method} $uri\n请求头名称：${names.join(', ')}'
        '${conditions.isEmpty ? '' : '\n提交条件：$conditions'}'
        '\n请求大小：${request.contentLength ?? 0} 字节');
  }

  String _responseDiagnostic(http.Response response) {
    final request = response.request;
    final headers = response.headers.entries
        .where((e) => [
              'content-type',
              'x-request-id',
              'x-correlation-id',
              'server',
              'etag'
            ].contains(e.key.toLowerCase()))
        .map((e) => '${e.key}: ${e.value}')
        .join('\n');
    final raw = utf8.decode(response.bodyBytes, allowMalformed: true);
    final excerpt = raw.length > 1200 ? '${raw.substring(0, 1200)}…' : raw;
    return _redact(
        '${request == null ? '' : '${_requestDiagnostic(request)}\n'}'
        'HTTP 状态：${response.statusCode}\n$headers\n响应摘要：$excerpt');
  }

  List<WebDavRemoteFile> _parseFiles(String directoryPath, String source) {
    final document = xml.XmlDocument.parse(source);
    final directory = _normalizePath(directoryPath);
    return document.descendants
        .whereType<xml.XmlElement>()
        .where((element) => element.name.local == 'response')
        .map((response) => _fileFromResponse(directory, response))
        .whereType<WebDavRemoteFile>()
        .where((file) => _normalizePath(file.path) != directory)
        .toList(growable: false);
  }

  WebDavRemoteFile? _fileFromResponse(
    String directory,
    xml.XmlElement response,
  ) {
    final href = response.descendants
        .whereType<xml.XmlElement>()
        .where((element) => element.name.local == 'href')
        .firstOrNull
        ?.innerText
        .trim();
    if (href == null || href.isEmpty) return null;
    final path = _remotePathFromHref(href);
    final isDir = response.descendants
        .whereType<xml.XmlElement>()
        .any((element) => element.name.local == 'collection');
    final name = _nameFromPath(path, directory, isDir);
    if (name.isEmpty) return null;
    return WebDavRemoteFile(path: path, name: name, isDir: isDir);
  }

  String _remotePathFromHref(String href) {
    final parsed = Uri.tryParse(href);
    final hrefPath = parsed == null
        ? href
        : parsed.hasScheme
            ? parsed.path
            : href;
    final decoded = Uri.decodeFull(hrefPath);
    final basePath =
        Uri.parse(_config.normalizedUrl).path.replaceAll(RegExp(r'/+$'), '');
    if (basePath.isNotEmpty && decoded.startsWith('$basePath/')) {
      return _normalizePath(decoded.substring(basePath.length));
    }
    if (basePath.isNotEmpty && decoded == basePath) {
      return '/';
    }
    return _normalizePath(decoded);
  }

  String _nameFromPath(String path, String directory, bool isDir) {
    var normalized = _normalizePath(path);
    if (isDir) {
      normalized = normalized.replaceAll(RegExp(r'/+$'), '');
    }
    final prefix = directory.endsWith('/') ? directory : '$directory/';
    if (normalized.startsWith(prefix)) {
      return normalized.substring(prefix.length);
    }
    return normalized.split('/').where((part) => part.isNotEmpty).lastOrNull ??
        '';
  }
}

class WebDavWebException implements Exception {
  const WebDavWebException(this.message);

  final String message;

  @override
  String toString() => message;
}

const _propfindBody = '''
<?xml version="1.0" encoding="utf-8" ?>
<D:propfind xmlns:D="DAV:">
  <D:prop>
    <D:displayname/>
    <D:resourcetype/>
    <D:getcontentlength/>
    <D:getlastmodified/>
  </D:prop>
</D:propfind>
''';
