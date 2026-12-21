import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/features/diary/presentation/diary_color_picker.dart';

import 'flutter_test_config.dart' show TestDiaryStorage;

void main() {
  test('bulk colors preserve content revisions and survive editing and reset',
      () async {
    SharedPreferences.setMockInitialValues({});
    final storage = TestDiaryStorage();
    final repository = DiaryRepository(storage: storage);
    final date = DateTime(2025, 12, 14);
    Map<String, Object?> entry(String id) => {
          'id': id,
          'date': date.toIso8601String(),
          'updatedAt': date.toIso8601String(),
          'content': '日记 $id',
        };
    await storage.write({
      for (final id in ['a', 'b', 'c'])
        'diary.entries.$id': jsonEncode(entry(id)),
    });
    await repository.setBackgroundColor(['a', 'b', 'missing'], DiaryColor.rose);
    for (final id in ['a', 'b']) {
      final saved = (await repository.getEntryById(id))!;
      expect(saved.backgroundColor, DiaryColor.rose);
      expect(saved.updatedAt, date);
      expect(saved.content, '日记 $id');
      expect(saved.colorUpdatedAt, isNotNull);
    }
    expect(
        (await repository.getEntryById('c'))?.backgroundColor, DiaryColor.none);
    expect(await repository.getEntryById('missing'), isNull);
    await repository.saveEntry(
        DiaryEntry.fromJson({...entry('a'), 'content': '修改正文'}),
        preserveManualMetadata: true);
    expect(
        (await repository.getEntryById('a'))?.backgroundColor, DiaryColor.rose);
    await repository.setBackgroundColor(['a', 'b'], DiaryColor.none);
    final reset = (await repository.getEntryById('a'))!;
    expect(reset.backgroundColor, DiaryColor.none);
    expect(reset.colorUpdatedAt, isNotNull);
    expect(reset.content, '修改正文');
  });

  testWidgets(
      'palette supports a light and dark background and an explicit reset',
      (tester) async {
    DiaryColor? chosen;
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.light(),
      darkTheme: ThemeData.dark(),
      themeMode: ThemeMode.dark,
      home: Scaffold(body: Builder(builder: (context) {
        expect(diaryBackground(context, DiaryColor.rose)!.computeLuminance(),
            lessThan(0.1));
        return TextButton(
          onPressed: () async {
            chosen =
                await showDiaryColorPicker(context, selected: DiaryColor.rose);
          },
          child: const Text('打开色板'),
        );
      })),
    ));
    await tester.tap(find.text('打开色板'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('默认颜色'));
    await tester.pumpAndSettle();
    expect(chosen, DiaryColor.none);
  });
}
