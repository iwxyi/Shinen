import 'dart:async';

import '../repositories/diary_repository.dart';
import 'ai_analysis_queue_runner.dart';

typedef StartupTask = Future<void> Function();

class AppStartupService {
  const AppStartupService({
    StartupTask? purgeExpiredTrash,
    StartupTask? resumeAiQueue,
  })  : _purgeExpiredTrash = purgeExpiredTrash,
        _resumeAiQueue = resumeAiQueue;

  final StartupTask? _purgeExpiredTrash;
  final StartupTask? _resumeAiQueue;

  Future<void> runBeforeApp() async {
    try {
      final task = _purgeExpiredTrash;
      if (task != null) {
        await task();
        return;
      }
      await const DiaryRepository().purgeExpiredTrash();
    } on Object {
      // Trash cleanup repairs best-effort local data and must not block launch.
    }
  }

  void runAfterAppStart() {
    unawaited(const DiaryRepository().initializeDateIndex());
    unawaited(resumeAiQueue());
  }

  Future<void> resumeAiQueue({bool recoverAiFailures = true}) async {
    final task = _resumeAiQueue;
    if (task != null) {
      await task();
      return;
    }
    if (!recoverAiFailures && AiAnalysisQueueRunner.isRunning) return;
    await const AiAnalysisQueueRunner()
        .processUntilIdle(recoverAiFailures: recoverAiFailures);
  }
}
