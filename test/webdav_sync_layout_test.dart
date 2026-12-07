import 'package:flutter/material.dart';
import 'package:trace_stone/data/services/webdav_sync_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/features/settings/presentation/webdav_sync_page.dart';

void main() {
  testWidgets('reopening WebDAV retains shared backup state and progress',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
            (call) async => null);
    WebDavSyncService.backupStatus.value = '备份日记 20/100';
    WebDavSyncService.backupProgress.value =
        const WebDavSyncProgress(stage: '备份日记', completed: 20, total: 100);
    addTearDown(() {
      WebDavSyncService.backupStatus.value = '';
      WebDavSyncService.backupProgress.value = null;
    });
    Future<void> open(String key) async {
      await tester
          .pumpWidget(MaterialApp(home: WebDavSyncPage(key: ValueKey(key))));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('备份日记 20/100'), 250,
          scrollable: find.byType(Scrollable).first);
      expect(find.text('备份日记 20/100'), findsOneWidget);
    }

    await open('first');
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await open('second');
    WebDavSyncService.backupStatus.value = '手动备份完成';
    await tester.pump();
    expect(find.text('手动备份完成'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('automatic synchronization has one card and encryption is last',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
            (call) async => null);
    await tester.pumpWidget(const MaterialApp(home: WebDavSyncPage()));
    await tester.pumpAndSettle();
    final card =
        find.ancestor(of: find.text('自动同步'), matching: find.byType(Card));
    expect(card, findsOneWidget);
    expect(
        find.descendant(of: card, matching: find.text('立即同步')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('从云端下载')),
        findsOneWidget);
    expect(find.byType(Switch), findsOneWidget);
    await tester.scrollUntilVisible(find.text('备份加密'), 250,
        scrollable: find.byType(Scrollable).first);
    expect(tester.getTopLeft(find.text('备份加密')).dy,
        greaterThan(tester.getTopLeft(find.text('日记备份')).dy));
    expect(tester.takeException(), isNull);
  });
}
