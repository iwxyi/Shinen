import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trace_stone/data/models/webdav_config.dart';
import 'package:trace_stone/data/services/webdav_client_factory_web.dart';

void main() {
  const config = WebDavConfig(
      url: 'http://dav.example/dav',
      username: 'user',
      password: 'private-password',
      remoteRoot: '/Shinen');
  test('network diagnostic includes condition and hides credentials', () async {
    final client = WebHttpDavClient(config, httpClient: MockClient((r) async {
      throw http.ClientException('Failed to fetch');
    }));
    try {
      await client.writeVersion(
          '/Shinen/sync/head.json', Uint8List.fromList([1, 2]),
          etag: null);
      fail('expected failure');
    } catch (error) {
      final message = '$error';
      expect(message,
          contains('PUT http://dav.example/dav/Shinen/sync/head.json'));
      expect(message.toLowerCase(), contains('if-none-match: *'));
      expect(message, contains('不可读取'));
      expect(message, isNot(contains(config.password)));
      expect(message,
          isNot(contains(base64Encode(utf8.encode('user:private-password')))));
    }
  });
  test('HTTP diagnostic includes status response and request id', () async {
    final client = WebHttpDavClient(config,
        httpClient: MockClient((r) async => http.Response(
            'permission denied private-password', 403,
            request: r, headers: {'x-request-id': 'request-42'})));
    await expectLater(
        client.writeVersion('/Shinen/sync/head.json', Uint8List(0),
            etag: '"v1"'), throwsA(predicate((e) {
      final message = '$e';
      return message.contains('HTTP 403') &&
          message.contains('permission denied') &&
          message.contains('request-42') &&
          !message.contains(config.password);
    })));
  });
}
