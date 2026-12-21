import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/data/models/app_auth_session.dart';
import 'package:trace_stone/data/models/app_user_profile.dart';
import 'package:trace_stone/data/repositories/app_auth_repository.dart';
import 'package:trace_stone/data/services/app_account_service.dart';
import 'package:trace_stone/data/services/app_backend_client.dart';
import 'package:trace_stone/features/auth/presentation/membership_status_row.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('creates a same-origin checkout link directly', () async {
    SharedPreferences.setMockInitialValues({
      'app.backend.baseUrl': 'https://backend.example',
    });
    const session = AppAuthSession(
      token: 'test-token',
      userId: 42,
      mobile: '',
      appId: '1003',
    );
    await const AppAuthRepository().saveSession(session);
    var purchasePath = '/shop#token=ephemeral';
    final client = MockClient((request) async {
      expect(request.headers['Authorization'], 'Bearer test-token');
      expect(request.url.path, '/api/purchase/session');
      expect(request.method, 'POST');
      expect(jsonDecode(request.body), {'appId': '1003'});
      final data = {'url': purchasePath, 'expiresIn': 900};
      return http.Response(jsonEncode({'code': 0, 'data': data}), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });
    addTearDown(client.close);
    final service = AppAccountService(client: AppBackendClient(client: client));

    final purchase = await service.createPurchaseSession();
    expect(purchase.toString(), 'https://backend.example/shop#token=ephemeral');

    purchasePath = '//other.example/shop#token=ephemeral';
    await expectLater(
      service.createPurchaseSession(),
      throwsA(isA<AppBackendException>()),
    );
  });

  testWidgets('displays free, active and permanent membership states',
      (tester) async {
    Future<void> render(AppMemberStatus status) =>
        tester.pumpWidget(MaterialApp(
          home: Scaffold(body: MembershipStatusRow(status: status)),
        ));

    await render(const AppMemberStatus(active: false));
    final free = tester.widget<Text>(find.text('免费用户'));
    expect(free.style?.color,
        Theme.of(tester.element(find.text('免费用户'))).colorScheme.error);

    await render(AppMemberStatus(active: true, expireAt: DateTime(2027, 3, 4)));
    expect(find.text('会员'), findsOneWidget);
    final date = find.text('2027-03-04 到期');
    expect(tester.widget<Text>(date).style?.color,
        Theme.of(tester.element(date)).colorScheme.onSurfaceVariant);

    await render(const AppMemberStatus(active: true, permanent: true));
    expect(find.text('永久有效'), findsOneWidget);
  });
}
