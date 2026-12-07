import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trace_stone/data/services/webdav_sync_service.dart';
import 'package:trace_stone/features/settings/presentation/webdav_sync_page.dart';

void main() {
  testWidgets(
      'cloud inspection presents counts without diary previews or implementation notes',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final report = Future.value([
      const WebDavInspectionSection(
          title: '云同步',
          caption: '已同步 / 本地',
          items: [('日记', '356 / 356 篇'), ('云端日记', '356 篇')]),
      WebDavInspectionSection(
          title: '最近一次手动备份',
          caption: '备份 / 本地',
          updatedAt: DateTime(2026, 12, 7, 10, 30),
          items: const [('日记', '3 / 356 篇'), ('纪念日', '2 / 2 项')]),
    ]);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: WebDavInspectionDialog(request: report))));
    await tester.pumpAndSettle();
    expect(find.text('已同步 / 本地'), findsOneWidget);
    expect(find.text('356 / 356 篇'), findsOneWidget);
    expect(find.text('最近一次手动备份'), findsOneWidget);
    expect(find.text('3 / 356 篇'), findsOneWidget);
    expect(find.textContaining('无标题'), findsNothing);
    expect(find.textContaining('删除记录'), findsNothing);
    expect(find.textContaining('手动备份保存'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
