import 'package:flutter/foundation.dart';

class AiAnalysisQueueChange {
  const AiAnalysisQueueChange(
      {this.jobId,
      this.jobType,
      this.previousState,
      this.state,
      this.previousStage,
      this.stage,
      this.structureChanged = true,
      this.generic = false});
  final String? jobId;
  final String? jobType;
  final String? previousState;
  final String? state;
  final String? previousStage;
  final String? stage;
  final bool structureChanged;
  final bool generic;
}

class AiAnalysisQueueBus {
  const AiAnalysisQueueBus._();

  static final ValueNotifier<int> version = ValueNotifier<int>(0);
  static final ValueNotifier<int> progressVersion = ValueNotifier<int>(0);
  static final ValueNotifier<AiAnalysisQueueChange?> change =
      ValueNotifier<AiAnalysisQueueChange?>(null);

  static void bump() {
    change.value = const AiAnalysisQueueChange(generic: true);
    version.value++;
  }

  static void jobChanged(
      {required String jobId,
      required String jobType,
      required String? previousState,
      required String state,
      required String? previousStage,
      required String stage,
      required bool structureChanged}) {
    change.value = AiAnalysisQueueChange(
        jobId: jobId,
        jobType: jobType,
        previousState: previousState,
        state: state,
        previousStage: previousStage,
        stage: stage,
        structureChanged: structureChanged);
    if (structureChanged) version.value++;
    if (previousStage != stage) progressVersion.value++;
  }
}

/// Volatile subtask counts; never write vectors or per-request progress to disk.
class AiQueueTaskProgress {
  const AiQueueTaskProgress(
      this.jobId, this.stage, this.label, this.completed, this.total);
  final String jobId;
  final String stage;
  final String label;
  final int completed;
  final int total;
}

class AiQueueProgressBus {
  static final byJob =
      ValueNotifier<Map<String, AiQueueTaskProgress>>(const {});

  static void report(
      String jobId, String stage, String label, int completed, int total) {
    byJob.value = {
      ...byJob.value,
      jobId: AiQueueTaskProgress(jobId, stage, label, completed, total),
    };
  }

  static void clear(String jobId) {
    if (!byJob.value.containsKey(jobId)) return;
    byJob.value = {...byJob.value}..remove(jobId);
  }
}
