import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/data/repositories/app_auth_repository.dart';
import 'package:trace_stone/data/services/app_backend_client.dart';

class Store implements AppSecureSessionStore {
  String? value;
  @override
  Future<String?> read(String key) async => value;
  @override
  Future<void> write(String key, String value) async {
    this.value = value;
  }

  @override
  Future<void> delete(String key) async {
    value = null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final expired in [true, false]) {
    test(
        'refresh ${expired ? "before request" : "after 401"} and preserve idempotency',
        () async {
      SharedPreferences.setMockInitialValues({});
      final store = Store();
      final repo = AppAuthRepository(secureStore: store);
      final token = expired
          ? 'e30.${base64Url.encode(utf8.encode('{"exp":1}')).replaceAll('=', '')}.sig'
          : 'old';
      store.value = jsonEncode({
        'token': token,
        'refreshToken': 'refresh-old',
        'userId': 1,
        'appId': '1003'
      });
      var refreshes = 0;
      var calls = 0;
      final client = MockClient((r) async {
        if (r.url.path == '/api/auth/refresh') {
          refreshes++;
          expect(jsonDecode(r.body)['refreshToken'], 'refresh-old');
          return http.Response(
              jsonEncode({
                'code': 0,
                'data': {'accessToken': 'new', 'refreshToken': 'refresh-new'}
              }),
              200);
        }
        calls++;
        expect(r.headers['Idempotency-Key'], 'same-key');
        if (r.headers['Authorization'] != 'Bearer new')
          return http.Response('unauthorized', 401);
        return http.Response('{"code":0,"data":{"ok":true}}', 200);
      });
      final result = await AppBackendClient(repository: repo, client: client)
          .post('/test',
              authenticated: true,
              extraHeaders: {'Idempotency-Key': 'same-key'});
      expect(result['ok'], true);
      expect(refreshes, 1);
      expect(calls, expired ? 1 : 2);
      expect((await repo.loadSession())?.refreshToken, 'refresh-new');
    });
  }
  test('refresh outage preserves credentials and does not replay request',
      () async {
    SharedPreferences.setMockInitialValues({});
    final store = Store();
    store.value = jsonEncode({
      'token': 'old',
      'refreshToken': 'refresh',
      'userId': 1,
      'appId': '1003'
    });
    final repo = AppAuthRepository(secureStore: store);
    var calls = 0;
    final client = MockClient((r) async {
      calls++;
      return http.Response(
          r.url.path == '/api/auth/refresh' ? '{"code":500}' : '{}',
          r.url.path == '/api/auth/refresh' ? 503 : 401);
    });
    await expectLater(
        AppBackendClient(repository: repo, client: client)
            .get('/test', authenticated: true),
        throwsException);
    expect(calls, 2);
    expect((await repo.loadSession())?.refreshToken, 'refresh');
  });
}

