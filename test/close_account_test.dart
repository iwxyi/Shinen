import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/data/models/app_auth_session.dart';
import 'package:trace_stone/data/repositories/app_auth_repository.dart';
import 'package:trace_stone/data/services/app_account_service.dart';
import 'package:trace_stone/data/services/app_backend_client.dart';
import 'package:trace_stone/features/auth/presentation/close_account_dialog.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('only confirms closure after entering six digits',
      (tester) async {
    String? submittedCode;
    bool? closed;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              closed = await showDialog<bool>(
                context: context,
                builder: (_) => CloseAccountDialog(
                  mobile: '13800138000',
                  onConfirm: (code) async => submittedCode = code,
                ),
              );
            },
            child: const Text('打开'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    final confirm = find.widgetWithText(FilledButton, '确认注销');
    expect(tester.widget<FilledButton>(confirm).enabled, isFalse);
    await tester.enterText(find.byType(TextField), '123456');
    await tester.pump();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(submittedCode, '123456');
    expect(closed, isTrue);
  });

  test('only clears local credentials after account closure succeeds',
      () async {
    SharedPreferences.setMockInitialValues({
      'account.profile.http://localhost:8888.1003.42': '{}',
    });
    const repository = AppAuthRepository();
    const session = AppAuthSession(
      token: 'jwt-token',
      userId: 42,
      mobile: '13800138000',
      appId: '1003',
    );
    await repository.saveSession(session);
    var accepted = false;
    final client = MockClient((request) async {
      expect(request.method, 'POST');
      expect(request.url.path, '/api/user/close-account');
      expect(request.headers['authorization'], 'Bearer jwt-token');
      expect(jsonDecode(request.body), {'code': '123456'});
      return accepted
          ? http.Response('{"code":0,"data":null}', 200)
          : http.Response('{"code":400,"message":"invalid code"}', 400);
    });
    addTearDown(client.close);
    final service = AppAccountService(
      client: AppBackendClient(client: client),
    );

    await expectLater(
      service.closeAccount(account: session, code: '123456'),
      throwsA(isA<AppBackendException>()),
    );
    final prefs = await SharedPreferences.getInstance();
    const profileKey = 'account.profile.http://localhost:8888.1003.42';
    expect((await repository.loadSession())?.token, session.token);
    expect(prefs.getString(profileKey), isNotNull);

    accepted = true;
    await service.closeAccount(account: session, code: '123456');
    expect(await repository.loadSession(), isNull);
    expect(prefs.getString(profileKey), isNull);
  });
}
