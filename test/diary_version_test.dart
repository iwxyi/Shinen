import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/models/diary_version.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/data/services/ai_repair_service.dart';
import 'package:trace_stone/features/diary/presentation/diary_edit_page.dart';

import 'flutter_test_config.dart' show TestDiaryStorage;

DiaryEntry _entry(int day, int hour, String content,
        {String id = 'diary',
        DateTime? updatedAt,
        String location = '',
        String weather = ''}) =>
    DiaryEntry(
      id: id,
      date: DateTime(2026, 12, 18),
      createdAt: DateTime(2026, 12, 18, 8),
      updatedAt: updatedAt ?? DateTime(2026, 12, day, hour),
      title: '日记标题',
      content: content,
      location: location,
      weather: weather,
      temperature: null,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('archives each previous edit day and sorts AI originals independently',
      () async {
    final repository = DiaryRepository(storage: TestDiaryStorage());
    await repository.saveEntry(_entry(18, 8, '三天前的早稿'));
    await repository.saveEntry(_entry(18, 23, '三天前的最终稿'));
    expect(await repository.listVersions('diary'), isEmpty);
    await repository.saveEntry(_entry(19, 9, '两天前的最终稿'));
    expect((await repository.listVersions('diary')).single.content, '三天前的最终稿');
    await repository.saveEntry(_entry(20, 10, '昨天手动编辑'));
    await repository.saveBeforeAiRepair(_entry(20, 11, '昨天修复前的未保存原稿'));
    await repository.saveEntry(_entry(20, 12, '昨天的修复结果'));
    await repository.saveBeforeAiRepair(_entry(20, 13, '第二次修复前原稿'));
    await repository.saveEntry(_entry(20, 14, '昨天的最终稿'));
    await repository.saveEntry(_entry(21, 9, '今天手动编辑'));
    await repository.saveEntry(_entry(21, 10, '今天继续编辑'));
    final versions = await repository.listVersions('diary');
    expect(versions.map((item) => item.content), [
      '昨天的最终稿',
      '第二次修复前原稿',
      '两天前的最终稿',
      '三天前的最终稿',
    ]);
    expect(versions.map((item) => item.kind), [
      DiaryVersionKind.daily,
      DiaryVersionKind.beforeAiRepair,
      DiaryVersionKind.daily,
      DiaryVersionKind.daily,
    ]);
    expect((await repository.getEntryById('diary'))?.content, '今天继续编辑');
    final recovered = DiaryRepository(storage: TestDiaryStorage());
    await recovered
        .restoreAuxiliaryRecords(await repository.exportAuxiliaryRecords());
    expect((await recovered.listVersions('diary')).map((item) => item.toJson()),
        versions.map((item) => item.toJson()));
  });

  test('drops the AI original when an entirely unsaved diary is discarded',
      () async {
    final repository = DiaryRepository(storage: TestDiaryStorage());
    await repository.saveBeforeAiRepair(_entry(20, 11, '未保存', id: 'draft'));
    await repository.discardUnsavedVersions('draft');
    expect(await repository.listVersions('draft'), isEmpty);
  });

  test(
      'history cleanup keeps the latest per diary or removes versions over seven days old',
      () async {
    final repository = DiaryRepository(storage: TestDiaryStorage());
    for (final id in ['a', 'b']) {
      await repository.saveEntry(_entry(10, 11, '早期正文', id: id));
      await repository.saveEntry(_entry(19, 12, '中间正文', id: id));
      await repository.saveBeforeAiRepair(_entry(20, 8, '最近原稿', id: id));
      await repository.saveEntry(_entry(21, 9, '最新正文', id: id));
    }
    expect(await repository.countVersions(), 6);
    await repository.clearVersions(DiaryVersionCleanup.olderThanWeek,
        now: DateTime(2026, 12, 21, 10));
    expect(await repository.countVersions(), 4);
    await repository.clearVersions(DiaryVersionCleanup.keepLatest);
    for (final id in ['a', 'b']) {
      expect((await repository.listVersions(id)).single.content, '最近原稿');
    }
    await repository.clearVersions(DiaryVersionCleanup.all);
    expect(await repository.countVersions(), 0);
    expect((await repository.getEntryById('a'))?.content, '最新正文');
  });

  testWidgets('AI saves the unsaved text only when the repair changes it',
      (tester) async {
    SharedPreferences.setMockInitialValues({'diary.autoSave': false});
    const repository = DiaryRepository();
    const id = 'repair-draft';
    await repository.saveEntry(_entry(16, 9, '原来保存的正文', id: id));
    await repository.saveBeforeAiRepair(_entry(16, 10, '上次的修复原稿', id: id));
    final repair = _TestRepair();
    await tester.pumpWidget(MaterialApp(
      home: DiaryEditPage(entryId: id, aiRepairService: repair),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    final body = find.byWidgetPredicate(
        (widget) => widget is EditableText && widget.maxLines == null);
    await tester.enterText(body, '还没保存的当日正文');
    Future<void> runRepair() async {
      ScaffoldMessenger.of(tester.element(body)).removeCurrentSnackBar();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('AI修复'));
      await tester.pumpAndSettle();
    }

    await runRepair();
    expect((await repository.listVersions(id)).single.content, '上次的修复原稿');
    repair.fails = false;
    await runRepair();
    expect((await repository.listVersions(id)).single.content, '上次的修复原稿');
    repair.corrected = '还没保存的当日正稿';
    await runRepair();
    expect(tester.widget<EditableText>(body).controller.text, repair.corrected);
    expect((await repository.listVersions(id)).single.content, '还没保存的当日正文');
    expect((await repository.getEntryById(id))?.content, '原来保存的正文');
  });

  test('editing history replaces the same day backup and rolls over normally',
      () async {
    final repository = DiaryRepository(storage: TestDiaryStorage());
    await repository.saveEntry(_entry(20, 9, '当日原稿'));
    await repository.saveEntry(_entry(20, 10, '旧版本第一次改写'),
        editingHistoricalVersion: true);
    expect((await repository.listVersions('diary')).single.content, '当日原稿');
    await repository.saveEntry(_entry(20, 11, '旧版本第二次改写'),
        editingHistoricalVersion: true);
    expect((await repository.listVersions('diary')).single.content, '旧版本第一次改写');
    await repository.saveEntry(_entry(20, 12, '当日最终稿'));
    expect((await repository.listVersions('diary')).single.content, '旧版本第一次改写');
    await repository.saveEntry(_entry(21, 9, '次日正文'));
    expect((await repository.listVersions('diary')).single.content, '当日最终稿');
  });

  testWidgets(
      'reader switches versions without writing and saves an edited version',
      (tester) async {
    SharedPreferences.setMockInitialValues({'diary.autoSave': false});
    const repository = DiaryRepository();
    const id = 'history-in-reader';
    final now = DateTime.now();
    await repository.saveEntry(_entry(20, 12, '当前的正文',
        id: id,
        updatedAt: DateTime(now.year, now.month, now.day),
        location: '未选择地点',
        weather: '天气'));
    await repository.saveBeforeAiRepair(_entry(20, 11, '修复之前的正文', id: id));
    await tester.pumpWidget(const MaterialApp(
      home: DiaryEditPage(entryId: id),
    ));
    await tester.pumpAndSettle();
    expect(find.text('未选择地点'), findsNothing);
    expect(find.text('地点'), findsNothing);
    expect(find.text('天气'), findsNothing);
    expect(find.text('还没有分析结果'), findsNothing);
    final waiting = find.text('等待分析');
    expect(tester.widget<Text>(waiting).style?.color,
        Theme.of(tester.element(waiting)).colorScheme.onSurfaceVariant);
    Future<void> openHistory() async {
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('历史版本'));
      await tester.pumpAndSettle();
    }

    Finder rowWith(String label) => find.ancestor(
        of: find.text(label), matching: find.byType(CheckboxListTile));
    await openHistory();
    final latest = rowWith('最新版本  5字');
    expect(tester.widget<CheckboxListTile>(latest).value, true);
    await tester.tap(find.text('AI 修复前'));
    await tester.pumpAndSettle();
    expect(find.text('修复之前的正文'), findsOneWidget);
    expect(find.text('完成'), findsNothing);
    expect((await repository.getEntryById(id))?.content, '当前的正文');
    await openHistory();
    expect(tester.widget<CheckboxListTile>(rowWith('AI 修复前')).value, true);
    await tester.tap(latest);
    await tester.pumpAndSettle();
    expect(find.text('当前的正文'), findsOneWidget);
    await openHistory();
    await tester.tap(find.text('AI 修复前'));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    expect(find.text('地点'), findsOneWidget);
    expect(find.text('天气'), findsOneWidget);
    final body = find.byWidgetPredicate(
        (widget) => widget is EditableText && widget.maxLines == null);
    expect(tester.widget<EditableText>(body).controller.text, '修复之前的正文');
    expect(find.text('完成'), findsNothing);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect((await repository.listVersions(id)).length, 1);
    expect(find.text('修复之前的正文'), findsOneWidget);

    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    await tester.enterText(body, '从旧版本改写的正文');
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
    }
    expect(find.text('从旧版本改写的正文'), findsOneWidget);
    expect((await repository.getEntryById(id))?.content, '从旧版本改写的正文');
    expect(
        (await repository.listVersions(id))
            .singleWhere((item) => item.kind == DiaryVersionKind.daily)
            .content,
        '当前的正文');
  });
}

class _TestRepair extends AiRepairService {
  bool fails = true;
  String? corrected;

  @override
  Future<AiRepairResult> repair(String text, {String? customRule}) async {
    if (fails) throw const AiRepairException('模拟连接失败');
    return AiRepairResult(
      correctedText: corrected ?? text,
      typoCount: corrected == null ? 0 : 1,
      grammarCount: 0,
      punctuationCount: 0,
      warnings: const [],
      applied: true,
    );
  }
}
