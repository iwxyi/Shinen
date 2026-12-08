import 'dart:collection';

import 'package:flutter_test/flutter_test.dart';
import 'package:trace_stone/data/models/ai_analysis_job.dart';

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

void main() {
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
