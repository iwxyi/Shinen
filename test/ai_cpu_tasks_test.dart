import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/services/ai_cpu_tasks.dart';
import 'package:trace_stone/data/services/entry_summary_service.dart';
import 'package:trace_stone/data/services/local_embedding_service.dart';

void main() {
  final at = DateTime(2026, 12, 8);
  final entry = DiaryEntry(
      id: 'cpu-test',
      date: at,
      createdAt: at,
      updatedAt: at,
      content: '# 早晨\n散步以后心情很好。\n\n# 下午\n完成了工作，准备休息。',
      location: '杭州',
      weather: '晴',
      temperature: '20');
  test('worker segmentation and summary preserve local service behavior', () {
    const service = EntrySummaryService();
    final rows =
        executeAiCpuTask({'operation': 'segments', 'entry': entry.toJson()})
            as List;
    final expected = service.buildSegments(entry);
    expect(rows.map((s) => (s as Map)['text']), expected.map((s) => s.text));
    final actualSummary = executeAiCpuTask({
      'operation': 'summary',
      'entry': entry.toJson(),
      'segments': expected.map((s) => s.toJson()).toList()
    }) as Map;
    final wanted = service.buildSummary(entry, expected).toJson()
      ..remove('generatedAt');
    final actual = Map.of(actualSummary)..remove('generatedAt');
    expect(actual, wanted);
  });
  test('worker embedding keeps persisted model and hashes compatible', () {
    for (final text in [
      '',
      '散步以后心情很好。',
      'abc 123 😀 杭州',
      List.filled(1000, '日记内容').join()
    ]) {
      final data =
          executeAiCpuTask({'operation': 'localEmbedding', 'text': text})
              as Map;
      final expected = const LocalEmbeddingService().embed(text);
      expect(data['textHash'], expected.textHash);
      expect(data['vector'], expected.vector);
      expect(data['modelId'], expected.modelId);
    }
  });
  test('worker ETA supports terminal queues and rejects invalid operations',
      () {
    expect(executeAiCpuTask({'operation': 'estimate', 'jobs': []}), isNull);
    expect(
        () => executeAiCpuTask({'operation': 'unknown'}), throwsArgumentError);
    expect(
        () => executeAiCpuTask({
              'operation': 'estimate',
              'jobs': [jsonEncode('invalid')]
            }),
        throwsA(isA<Object>()));
  });
}
