import 'dart:collection';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/data/models/ai_analysis_job.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/repositories/ai_analysis_queue_repository.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/data/repositories/diary_storage_backend.dart';

// Count visits rather than relying on machine speed for the regression limit.
class _CountedJobs extends ListBase<AiAnalysisJob> {
  _CountedJobs(this.items);
  final List<AiAnalysisJob> items;
  int reads = 0;
  @override
  int get length => items.length;
  @override
  set length(int value) => throw UnsupportedError('read only');
  @override
  AiAnalysisJob operator [](int index) {
    reads++;
    return items[index];
  }

  @override
  void operator []=(int index, AiAnalysisJob value) =>
      throw UnsupportedError('read only');
}

class _CountedDiaryOrder extends DiaryRepository {
  _CountedDiaryOrder(this.order);

  final Map<String, DiaryEntryOrder> order;
  var reads = 0;

  @override
  Future<Map<String, DiaryEntryOrder>> entryOrder(List<String> ids) async {
    reads++;
    return {for (final id in ids) id: order[id]!};
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('queue snapshots reuse ordered entries for workflow dependencies',
      () async {
    SharedPreferences.setMockInitialValues({});
    final day = DateTime(2026, 12, 8);
    final entries = [
      for (var offset = 0; offset < 128; offset++)
        DiaryEntry(
          id: 'diary-$offset',
          date: day,
          createdAt: day.add(Duration(minutes: offset)),
          updatedAt: day,
          content: 'Diary $offset',
          location: '',
          weather: '',
          temperature: null,
        ),
    ];
    final order = _CountedDiaryOrder({
      for (final entry in entries)
        entry.id: (day: '2026-12-08', createdAt: entry.createdAt),
    });
    final queue = AiAnalysisQueueRepository(diaryRepository: order);
    final jobs = await queue.enqueueEntries(entries.reversed);
    await queue.saveJob(jobs.first.copyWith(state: AiAnalysisJobState.running));
    for (final job in jobs.skip(jobs.length - 2)) {
      await queue.saveJob(job.copyWith(
        completedStages: const [AiAnalysisStage.embedding],
      ));
    }

    for (final liveDisplay in [false, true]) {
      order.reads = 0;
      final snapshot = await queue.snapshot(liveDisplay: liveDisplay);
      expect(snapshot.currentJob?.id, entries.last.id);
      expect(snapshot.jobs.take(2).map((job) => job.id),
          [entries.last.id, entries.first.id]);
      expect(snapshot.dependencyReasons.keys, [entries[1].id]);
      expect(order.reads, 1);
    }
  });

  test('large queue ETA does not rescan history for every pending stage', () {
    final start = DateTime(2026, 12, 8);
    final jobs = _CountedJobs(List.generate(387, (i) {
      final completed = i < 100;
      return AiAnalysisJob(
        id: 'job-$i',
        entryId: 'entry-$i',
        pipelineVersion: 1,
        state: completed
            ? AiAnalysisJobState.completed
            : AiAnalysisJobState.pending,
        currentStage:
            completed ? AiAnalysisStage.completed : AiAnalysisStage.queued,
        createdAt: start,
        updatedAt: start.add(const Duration(minutes: 10)),
        stageLogs: completed
            ? List.generate(
                80,
                (n) => AiAnalysisStageLog(
                    stage: AiAnalysisStage
                        .values[n % AiAnalysisStage.values.length],
                    startedAt: start.add(Duration(seconds: n * 5)),
                    message: 'stage $n'))
            : const [],
      );
    }));
    final snapshot = AiAnalysisQueueSnapshot(jobs: jobs);
    expect(snapshot.estimatedRemainingDuration, isNotNull);
    expect(jobs.reads, lessThan(387 * 10),
        reason: 'History must not be scanned inside the pending-stage loop');
  });
}
