import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb, setEquals;

import '../../core/constants/retry_backoff.dart';
import '../models/ai_embedding.dart';
import '../../core/errors/app_error_reporter.dart';
import '../models/ai_analysis_job.dart';
import '../models/diary_analysis_status.dart';
import '../models/diary_entry.dart';
import '../models/diary_insight.dart';
import '../models/diary_segment.dart';
import '../models/entry_summary.dart';
import '../models/period_summary.dart';
import '../repositories/ai_analysis_queue_repository.dart';
import '../repositories/ai_analysis_queue_bus.dart';
import '../repositories/ai_embedding_repository.dart';
import '../repositories/ai_retrieval_trace_repository.dart';
import '../repositories/diary_repository.dart';
import '../repositories/diary_change_bus.dart';
import '../repositories/entry_summary_repository.dart';
import '../repositories/insight_repository.dart';
import '../repositories/period_summary_repository.dart';
import 'diary_analysis_service.dart';
import 'embedding_service.dart';
import 'entry_summary_service.dart';
import 'ai_cpu_background.dart';
import 'ai_client_service.dart';
import 'ai_queue_storage.dart';
import 'ai_embedding_text_builder.dart';
import 'ai_user_profile_service.dart';
import 'period_summary_service.dart';

enum _QueueJobOutcome { notClaimed, finished, workerPaused }

class AiAnalysisQueueRunner {
  const AiAnalysisQueueRunner({
    AiAnalysisQueueRepository? queueRepository,
    AiEmbeddingRepository? embeddingRepository,
    DiaryRepository? diaryRepository,
    EntrySummaryRepository? summaryRepository,
    InsightRepository? insightRepository,
    AiRetrievalTraceRepository? retrievalTraceRepository,
    DiaryAnalysisService? analysisService,
    EmbeddingService? embeddingService,
    EntrySummaryService? summaryService,
    AiEmbeddingTextBuilder? embeddingTextBuilder,
    PeriodSummaryRepository? periodSummaryRepository,
    PeriodSummaryService? periodSummaryService,
    AiUserProfileService? userProfileService,
    Duration? insightStageTimeout,
    Duration? jobExecutionTimeout,
  })  : _queueRepository = queueRepository ?? const AiAnalysisQueueRepository(),
        _embeddingRepository =
            embeddingRepository ?? const AiEmbeddingRepository(),
        _diaryRepository = diaryRepository ?? const DiaryRepository(),
        _summaryRepository =
            summaryRepository ?? const EntrySummaryRepository(),
        _insightRepository = insightRepository ?? const InsightRepository(),
        _retrievalTraceRepository =
            retrievalTraceRepository ?? const AiRetrievalTraceRepository(),
        _analysisService = analysisService ?? const DiaryAnalysisService(),
        _embeddingService = embeddingService ?? const EmbeddingService(),
        _summaryService = summaryService ?? const EntrySummaryService(),
        _embeddingTextBuilder =
            embeddingTextBuilder ?? const AiEmbeddingTextBuilder(),
        _periodSummaryRepository =
            periodSummaryRepository ?? const PeriodSummaryRepository(),
        _periodSummaryService =
            periodSummaryService ?? const PeriodSummaryService(),
        _userProfileService =
            userProfileService ?? const AiUserProfileService(),
        _insightStageTimeout =
            insightStageTimeout ?? _defaultInsightStageTimeout,
        _jobExecutionTimeout =
            jobExecutionTimeout ?? _defaultJobExecutionTimeout;

  static Future<void>? _activeRun;
  static DateTime? _activeRunStartedAt;
  static Timer? _retryTimer;
  static int _pausedWorkers = 0;
  static const _defaultInsightStageTimeout = Duration(minutes: 3);
  static const _defaultJobExecutionTimeout = Duration(minutes: 5);

  static bool get isRunning => _activeRun != null;
  static int get pausedWorkers => _pausedWorkers;

  static String get debugRunState {
    final startedAt = _activeRunStartedAt;
    if (_activeRun == null || startedAt == null) return 'idle';
    return 'active startedAt=${startedAt.toIso8601String()} '
        'elapsed=${DateTime.now().difference(startedAt).inSeconds}s';
  }

  static Future<void> waitUntilIdle({
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (isRunning && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    }
    if (isRunning) {
      throw StateError('后台 AI 任务仍在运行，无法安全恢复数据');
    }
  }

  final AiAnalysisQueueRepository _queueRepository;
  final AiEmbeddingRepository _embeddingRepository;
  final DiaryRepository _diaryRepository;
  final EntrySummaryRepository _summaryRepository;
  final InsightRepository _insightRepository;
  final AiRetrievalTraceRepository _retrievalTraceRepository;
  final DiaryAnalysisService _analysisService;
  final EmbeddingService _embeddingService;
  final EntrySummaryService _summaryService;
  final AiEmbeddingTextBuilder _embeddingTextBuilder;
  final PeriodSummaryRepository _periodSummaryRepository;
  final PeriodSummaryService _periodSummaryService;
  final AiUserProfileService _userProfileService;
  final Duration _insightStageTimeout;
  final Duration _jobExecutionTimeout;

  Future<void> enqueue(DiaryEntry entry, {bool start = true}) async {
    if (entry.content.trim().isEmpty) return;
    final job = await _queueRepository.enqueueEntry(entry, refresh: true);
    if (job.state == AiAnalysisJobState.ignored) {
      await _queueRepository.retryJob(job.id);
    }
    await _insightRepository.saveStatus(DiaryAnalysisStatus(
      entryId: entry.id,
      state: DiaryAnalysisState.queued,
      updatedAt: DateTime.now(),
      message: '等待整理',
    ));
    if (start) {
      await processNext();
    }
  }

  Future<int> enqueueBackfill({int limit = 200}) async {
    final entries = await _diaryRepository.listEntries();
    entries.sort((a, b) {
      final byDate = a.date.compareTo(b.date);
      if (byDate != 0) return byDate;
      return a.createdAt.compareTo(b.createdAt);
    });
    final batchStartedAt = DateTime.now();
    final batchId = 'backfill:${batchStartedAt.microsecondsSinceEpoch}';
    final batchLabel = '补建缺失资料 ${_dateTimeLabel(batchStartedAt)}';
    var enqueued = 0;
    for (final entry in entries) {
      if (enqueued >= limit) break;
      if (entry.content.trim().isEmpty) continue;
      if (!await _needsBackfill(entry)) continue;
      await _queueRepository.enqueueEntry(
        entry,
        batchId: batchId,
        batchLabel: batchLabel,
      );
      await _insightRepository.saveStatus(DiaryAnalysisStatus(
        entryId: entry.id,
        state: DiaryAnalysisState.queued,
        updatedAt: DateTime.now(),
        message: '等待补建 AI 资料',
      ));
      enqueued += 1;
    }
    return enqueued;
  }

  Future<int> enqueueAllDailyAnalysis({bool onlyMissing = false}) async {
    final startedAt = DateTime.now();
    final generation = startedAt.microsecondsSinceEpoch;
    final batchPrefix =
        onlyMissing ? 'daily-repair:' : AiAnalysisJob.dailyRebuildBatchPrefix;
    final batchId = '$batchPrefix$generation';
    final label =
        '${onlyMissing ? '补齐日记整理' : '重新整理日记'} ${_dateTimeLabel(startedAt)}';
    final tracked = <String, AiAnalysisJob>{
      if (onlyMissing)
        for (final job in await _queueRepository.listJobs())
          if (job.type == AiAnalysisJobType.diary) job.entryId: job,
    };
    var count = 0;
    await for (final page in _diaryRepository.scanEntries()) {
      final entries = <DiaryEntry>[];
      for (final entry in page) {
        if (entry.content.trim().isEmpty) continue;
        if (onlyMissing) {
          final job = tracked[entry.id];
          if (job != null && job.state != AiAnalysisJobState.completed)
            continue;
          final summary = await _summaryRepository.getSummary(entry.id);
          if (summary?.entryUpdatedAt.isAtSameMomentAs(entry.updatedAt) ==
                  true &&
              await _insightRepository.getInsight(entry.id) != null) continue;
        }
        entries.add(entry);
      }
      final jobs = await _queueRepository.enqueueEntries(
        entries,
        batchId: batchId,
        batchLabel: label,
        refresh: !onlyMissing,
        minimumGeneration: generation,
      );
      count += jobs.length;
    }
    return count;
  }

  Future<void> prepareToContinue() async {
    await _queueRepository.enqueueMissingPeriodDependencies(
        limit: null, whilePaused: true);
    _pausedWorkers = 0;
    await _queueRepository.setPaused(false);
  }

  /// Rebuilds scheduling records from active diaries and existing artifacts.
  Future<int> rebuildQueue() async {
    await _queueRepository.setPaused(true);
    await waitUntilIdle();
    final revision = DiaryChangeBus.version.value;
    final now = DateTime.now();
    final version = now.microsecondsSinceEpoch;
    final jobs = <AiAnalysisJob>[];
    final periods = <String, Map<String, DateTime>>{};
    final previous = await _queueRepository.listJobs();
    final ignoredById = {
      for (final job in previous)
        if (job.state == AiAnalysisJobState.ignored) job.entryId: job,
    };
    final forcedEmbeddings = {
      for (final job in previous)
        if (job.type == AiAnalysisJobType.embeddingRebuild &&
            job.state != AiAnalysisJobState.completed)
          job.entryId,
    };
    AiAnalysisJob makeJob(String id, String entryId, AiAnalysisJobType type,
            int inputVersion) =>
        AiAnalysisJob(
          id: id,
          entryId: entryId,
          targetId: entryId,
          type: type,
          pipelineVersion: inputVersion,
          state: AiAnalysisJobState.pending,
          currentStage: AiAnalysisStage.queued,
          createdAt: now,
          updatedAt: now,
          batchId: 'queue-rebuild:$version',
          batchLabel: '重建整理队列 ${_dateTimeLabel(now)}',
          idempotencyGeneration: version,
        );

    await for (final page in _diaryRepository.scanEntries()) {
      for (final entry in page) {
        if (entry.content.trim().isEmpty) continue;
        final ignored = ignoredById[entry.id];
        if (ignored?.isIgnoredFor(entry.updatedAt.microsecondsSinceEpoch) == true) {
          jobs.add(ignored!);
          continue;
        }
        final date = entry.date;
        periods.putIfAbsent(
                PeriodSummaryRepository.monthId(date), () => {})[entry.id] =
            entry.updatedAt;
        periods.putIfAbsent(
                PeriodSummaryRepository.yearId(date.year), () => {})[entry.id] =
            entry.updatedAt;
        final kind = await _missingDiaryWork(entry,
            forceIndex: forcedEmbeddings.contains(entry.id));
        if (kind == null) continue;
        final id = kind == AiAnalysisJobType.diary
            ? entry.id
            : 'embedding:${entry.id}';
        jobs.add(makeJob(
            id, entry.id, kind, entry.updatedAt.microsecondsSinceEpoch));
      }
    }
    final summaries = {
      for (final summary in await _periodSummaryRepository.listSummaries())
        summary.id: summary,
    };
    final statuses = {
      for (final status in await _periodSummaryRepository.listStatuses())
        status.id: status,
    };
    for (final MapEntry(key: id, value: covered) in periods.entries) {
      final summary = summaries[id];
      final previousCoverage = summary?.coveredEntryIds.toSet();
      final coveredMatches = previousCoverage != null &&
          (previousCoverage.isEmpty
              ? summary!.entryCount == covered.length
              : setEquals(previousCoverage, covered.keys.toSet()));
      if (coveredMatches &&
          statuses[id]?.needsUpdate != true &&
          !covered.values
              .any((updatedAt) => updatedAt.isAfter(summary!.generatedAt))) {
        continue;
      }
      jobs.add(makeJob(
          id,
          id,
          id.startsWith('month:')
              ? AiAnalysisJobType.monthSummary
              : AiAnalysisJobType.yearSummary,
          version));
    }
    final profile = previous
        .where((job) =>
            job.type == AiAnalysisJobType.userProfile &&
            job.state != AiAnalysisJobState.completed)
        .firstOrNull;
    if (profile != null)
      jobs.add(makeJob(profile.id, profile.targetId, profile.type, version));

    await AiQueueStorage.run(() async {
      if (DiaryChangeBus.version.value != revision) {
        throw StateError('重建时日记有变动，请再执行一次重建');
      }
      await _queueRepository.replaceJobs(jobs);
    });
    return jobs.length;
  }

  Future<void> reconcileRestoredEntries(Iterable<DiaryEntry> entries) async {
    final restored = entries.toList(growable: false);
    final now = DateTime.now();
    final batchId = 'restore:${now.microsecondsSinceEpoch}';
    const batchLabel = '恢复备份后补齐 AI 资料';
    final daily = <DiaryEntry>[];
    final embeddings = <DiaryEntry>[];
    for (final entry in restored) {
      if (entry.content.trim().isEmpty) continue;
      switch (await _missingDiaryWork(entry)) {
        case AiAnalysisJobType.diary:
          daily.add(entry);
        case AiAnalysisJobType.embeddingRebuild:
          embeddings.add(entry);
        default:
          break;
      }
    }
    await AiQueueStorage.run(() async {
      await _queueRepository.deleteJobs([
        for (final entry in restored) ...[entry.id, 'embedding:${entry.id}'],
      ]);
      for (final entry in embeddings) {
        await _queueRepository.enqueueEmbeddingRebuildEntry(entry,
            batchId: batchId, batchLabel: batchLabel);
      }
      await _queueRepository.enqueueEntries(daily,
          batchId: batchId,
          batchLabel: batchLabel,
          minimumGeneration: now.microsecondsSinceEpoch);
    });
  }

  Future<AiAnalysisJobType?> _missingDiaryWork(DiaryEntry entry,
      {bool forceIndex = false}) async {
    if ((await _queueRepository.getJob(entry.id))?.isIgnoredFor(
          entry.updatedAt.microsecondsSinceEpoch) == true) return null;
    final summary = await _summaryRepository.getSummary(entry.id);
    final insight = await _insightRepository.getInsight(entry.id);
    final segments = await _summaryRepository.listSegments(entry.id);
    if (summary?.entryUpdatedAt.isAtSameMomentAs(entry.updatedAt) != true ||
        insight == null ||
        insight.generatedAt.isBefore(entry.updatedAt) ||
        segments.isEmpty) {
      return AiAnalysisJobType.diary;
    }
    final ids = (await _embeddingRepository.listForEntry(entry.id))
        .map((item) => item.id)
        .toSet();
    return forceIndex || !_embeddingIds(entry, segments).every(ids.contains)
        ? AiAnalysisJobType.embeddingRebuild
        : null;
  }

  Future<int> enqueueOutdatedEmbeddingRebuild({int limit = 5000}) async {
    final signature = await _embeddingService.currentTargetSignature();
    final entryIds = await _embeddingRepository.listOutdatedEntryIds(
      modelId: signature.modelId,
      modelVersion: signature.modelVersion,
      dimensions: signature.dimensions,
    );
    final batchStartedAt = DateTime.now();
    final batchId =
        'embedding-rebuild:${batchStartedAt.microsecondsSinceEpoch}';
    final batchLabel = '重建历史相似度 ${_dateTimeLabel(batchStartedAt)}';
    var enqueued = 0;
    for (final entryId in entryIds) {
      if (enqueued >= limit) break;
      final entry = await _diaryRepository.getEntryById(entryId);
      if (entry == null || entry.content.trim().isEmpty) continue;
      await _queueRepository.enqueueEmbeddingRebuildEntry(
        entry,
        batchId: batchId,
        batchLabel: batchLabel,
      );
      await _insightRepository.saveStatus(DiaryAnalysisStatus(
        entryId: entry.id,
        state: DiaryAnalysisState.queued,
        updatedAt: DateTime.now(),
        message: '等待重建历史相似度',
      ));
      enqueued += 1;
    }
    return enqueued;
  }

  Future<int> enqueueAllEmbeddingRebuild({int? limit = 5000}) async {
    final entries = await _diaryRepository.listEntries();
    final batchStartedAt = DateTime.now();
    final batchId =
        'embedding-rebuild:${batchStartedAt.microsecondsSinceEpoch}';
    final batchLabel = '全量重建历史相似度 ${_dateTimeLabel(batchStartedAt)}';
    var enqueued = 0;
    for (final entry in entries) {
      if (limit != null && enqueued >= limit) break;
      if (entry.content.trim().isEmpty) continue;
      await _queueRepository.enqueueEmbeddingRebuildEntry(
        entry,
        batchId: batchId,
        batchLabel: batchLabel,
      );
      await _insightRepository.saveStatus(DiaryAnalysisStatus(
        entryId: entry.id,
        state: DiaryAnalysisState.queued,
        updatedAt: DateTime.now(),
        message: '等待全量重建历史相似度',
      ));
      enqueued += 1;
    }
    return enqueued;
  }

  Future<void> processNext() async {
    await _runExclusively(maxJobs: 1);
  }

  Future<void> processUntilIdle(
      {int? maxJobs, bool recoverAiFailures = false}) async {
    await _runExclusively(
        maxJobs: maxJobs, recoverAiFailures: recoverAiFailures);
  }

  Future<void> _runExclusively(
      {required int? maxJobs, bool recoverAiFailures = false}) async {
    while (true) {
      final activeRun = _activeRun;
      if (activeRun != null) {
        // A queue drain legitimately has gaps with no persisted running job
        // (configuration, dependencies and transitions). Joining must not scan
        // or mutate its persisted state, nor mistake queue age for job liveness.
        try {
          await activeRun;
        } on Object {
          if (!recoverAiFailures) rethrow;
        }
        continue;
      }

      if (maxJobs != 0) _retryTimer?.cancel();
      late final Future<void> run;
      run = Future<void>.microtask(() async {
        if (recoverAiFailures) await _recoverAiFailures();
        await _drainQueue(maxJobs: maxJobs);
      }).then((_) async {
        if (maxJobs != 0) await _scheduleQueueWake();
      }).whenComplete(() {
        if (identical(_activeRun, run)) {
          _activeRun = null;
          _activeRunStartedAt = null;
          if (_pausedWorkers > 0) {
            _pausedWorkers = 0;
            AiAnalysisQueueBus.bump();
          }
        }
      });
      _activeRun = run;
      _activeRunStartedAt = DateTime.now();
      await run;
      return;
    }
  }

  Future<void> _recoverAiFailures() async {
    final pause = await _queueRepository.pauseState();
    if (pause == AiQueuePauseState.manual) return;
    if (pause == AiQueuePauseState.active &&
        !(await _queueRepository.listJobs()).any((job) =>
            job.state == AiAnalysisJobState.failed &&
            job.retryWhenAiAvailable)) {
      return;
    }
    try {
      await const AiClientService().loadConfig();
    } on AiClientException {
      return;
    }
    await _queueRepository.resumeAfterAiCheck();
  }

  Future<void> _scheduleQueueWake() async {
    final wakeAt = await _queueRepository.nextWakeAt();
    if (wakeAt == null) return;
    _retryTimer = Timer(wakeAt.difference(DateTime.now()), () async {
      try {
        if (!await _queueRepository.isPaused()) await processUntilIdle();
      } on Object {
        // The runner reports processing errors and pauses the queue.
      }
    });
  }

  Future<void> _drainQueue({required int? maxJobs}) async {
    await _syncInterruptedStatuses();
    final active = <String, Future<void>>{};
    final reservedEntries = <String>{};
    AsyncError? failure;
    var started = 0;
    var finished = 0;
    final allowDiaryPreparation = maxJobs == null;
    while (true) {
      final lastFinished = finished;
      final lastVersion = AiAnalysisQueueBus.version.value;
      while (failure == null &&
          await _queueRepository.concurrencyLimit() >
              active.length + _pausedWorkers &&
          (maxJobs == null || started < maxJobs)) {
        if (kIsWeb) await Future<void>.delayed(Duration.zero);
        if (await _queueRepository.isPaused()) break;
        final reservedIds = active.keys.toSet();
        var job = await _queueRepository.nextRunnableJob(
          reservedIds: reservedIds,
          reservedEntryIds: reservedEntries,
          allowDiaryPreparation: allowDiaryPreparation,
        );
        if (job == null &&
            active.isEmpty &&
            await _queueRepository.enqueueMissingPeriodDependencies() > 0) {
          job = await _queueRepository.nextRunnableJob(
              allowDiaryPreparation: allowDiaryPreparation);
        }
        if (job == null ||
            failure != null ||
            await _queueRepository.isPaused()) {
          break;
        }
        final selected = job;
        reservedEntries.add(selected.entryId);
        started++;
        active[selected.id] =
            _executeJob(selected, prepareSeparately: allowDiaryPreparation)
                .then<void>(
          (outcome) {
            if (outcome == _QueueJobOutcome.notClaimed) started--;
            if (outcome == _QueueJobOutcome.workerPaused) {
              _pausedWorkers++;
              AiAnalysisQueueBus.bump();
            }
          },
          onError: (Object error, StackTrace stack) {
            failure ??= AsyncError(error, stack);
          },
        ).whenComplete(() {
          active.remove(selected.id);
          reservedEntries.remove(selected.entryId);
          finished++;
          AiQueueProgressBus.clear(selected.id);
        });
      }
      if (finished != lastFinished && failure == null) continue;
      if (active.isEmpty) {
        if (_pausedWorkers >= await _queueRepository.concurrencyLimit()) {
          await _queueRepository.pauseForUnavailableAi();
        }
        break;
      }
      final running = active.values.toList(growable: false);
      final wake = Completer<void>();
      void notify() {
        if (!wake.isCompleted) wake.complete();
      }

      AiAnalysisQueueBus.version.addListener(notify);
      if (AiAnalysisQueueBus.version.value != lastVersion) notify();
      Timer? timer;
      try {
        if ((maxJobs == null || started < maxJobs) &&
            await _queueRepository.concurrencyLimit() >
                active.length + _pausedWorkers) {
          final retryAt = await _queueRepository.nextWakeAt(
            reservedEntryIds: reservedEntries,
          );
          if (retryAt != null) {
            timer = Timer(retryAt.difference(DateTime.now()), notify);
          }
        }
        await Future.any([...running, wake.future]);
      } finally {
        timer?.cancel();
        AiAnalysisQueueBus.version.removeListener(notify);
      }
    }
    final error = failure;
    if (error != null) Error.throwWithStackTrace(error.error, error.stackTrace);
  }

  Future<_QueueJobOutcome> _executeJob(AiAnalysisJob job,
      {required bool prepareSeparately}) async {
    var jobTimedOut = false;
    try {
      final claimed = await AiQueueStorage.run(() async {
        final current = await _queueRepository.getJob(job.id);
        if (current?.canRun != true || !_matchesAttempt(current, job)) {
          return false;
        }
        await _queueRepository.saveJob(current!.copyWith(
          state: AiAnalysisJobState.running,
          updatedAt: DateTime.now(),
          clearNextRetryAt: true,
        ));
        return true;
      });
      if (!claimed) return _QueueJobOutcome.notClaimed;
      await _runJob(job,
              isCancelled: () => jobTimedOut,
              prepareSeparately: prepareSeparately)
          .timeout(
        _jobExecutionTimeout,
        onTimeout: () async {
          jobTimedOut = true;
          final current = await _queueRepository.getJob(job.id);
          if (!_matchesAttempt(current, job)) return;
          final stage = current?.currentStage.name ?? job.currentStage.name;
          final message = '队列任务超时（${_jobExecutionTimeout.inSeconds} 秒）：'
              '任务长时间未完成，已暂停队列。'
              'jobId=${job.id}；type=${job.type.name}；stage=$stage；'
              'aiRequest=${AiClientService.debugRequestState}';
          await _failJob(job, message, retryWhenAiAvailable: true);
          throw StateError(message);
        },
      );
    } on Object catch (error, stackTrace) {
      if (error is AiClientException && !error.retryable) {
        if (await _markFailureRecoverable(job)) {
          return _QueueJobOutcome.workerPaused;
        }
      }
      if (jobTimedOut) {
        await _queueRepository.pauseForUnavailableAi();
      } else {
        await _queueRepository.setPaused(true);
      }
      AppErrorReporter.report(error, stackTrace, source: 'AI analysis queue');
      rethrow;
    }
    final updatedJob = await _queueRepository.getJob(job.id);
    if (updatedJob?.canRun == true && !_matchesAttempt(updatedJob, job)) {
      return _QueueJobOutcome.notClaimed;
    }
    if (updatedJob != null &&
        (updatedJob.state == AiAnalysisJobState.running ||
            (updatedJob.canRun &&
                updatedJob.nextRetryAt == null &&
                !updatedJob.isWaitingForDiaryContext)) &&
        updatedJob.pipelineVersion == job.pipelineVersion) {
      final error = StateError(
        '队列任务执行后未进入终态：${job.id}/'
        '${updatedJob.state.name}/${updatedJob.currentStage.name}',
      );
      await _queueRepository.setPaused(true);
      throw error;
    }
    return _QueueJobOutcome.finished;
  }

  Future<bool> _needsBackfill(DiaryEntry entry) async {
    final job = await _queueRepository.getJob(entry.id);
    if (job != null &&
        (job.state == AiAnalysisJobState.running || job.canRun ||
            job.isIgnoredFor(entry.updatedAt.microsecondsSinceEpoch))) {
      return false;
    }
    final pipelineVersion = entry.updatedAt.microsecondsSinceEpoch;
    if (job == null || job.pipelineVersion != pipelineVersion) {
      return true;
    }
    final summary = await _summaryRepository.getSummary(entry.id);
    final segments = await _summaryRepository.listSegments(entry.id);
    if (summary == null || segments.isEmpty) return true;
    if (!await _hasAllEmbeddings(entry, summary, segments)) return true;
    final insight = await _insightRepository.getInsight(entry.id);
    if (insight == null) return true;
    return job.state != AiAnalysisJobState.completed;
  }

  Future<void> _syncInterruptedStatuses() async {
    await _queueRepository.markStaleRunningIncomplete();
    final jobs = await _queueRepository.listJobs();
    for (final job in jobs) {
      if (job.state == AiAnalysisJobState.failed &&
          job.lastError == '队列任务超时，需手动重试') {
        if (job.type == AiAnalysisJobType.monthSummary ||
            job.type == AiAnalysisJobType.yearSummary) {
          await _periodSummaryRepository.saveStatus(PeriodSummaryStatus(
            id: job.targetId,
            state: PeriodSummaryState.failed,
            updatedAt: DateTime.now(),
            message: job.lastError!,
          ));
        } else {
          await _insightRepository.saveStatus(DiaryAnalysisStatus(
            entryId: job.entryId,
            state: DiaryAnalysisState.failed,
            updatedAt: DateTime.now(),
            message: job.lastError!,
          ));
        }
        continue;
      }
      if (job.state != AiAnalysisJobState.incomplete) continue;
      if (job.lastError?.startsWith('上次任务中断') == true) {
        if (job.type == AiAnalysisJobType.diary ||
            job.type == AiAnalysisJobType.embeddingRebuild) {
          await _insightRepository.saveStatus(DiaryAnalysisStatus(
            entryId: job.entryId,
            state: DiaryAnalysisState.incomplete,
            updatedAt: DateTime.now(),
            message: '上次任务中断，已安排自动恢复',
          ));
          continue;
        }
      }
      if (job.lastError != '上次整理被中断，已等待继续' &&
          job.lastError?.startsWith('上次任务中断') != true) {
        continue;
      }
      if (job.type == AiAnalysisJobType.embeddingRebuild) {
        final status = await _insightRepository.getStatus(job.entryId);
        if (status?.state == DiaryAnalysisState.incomplete) continue;
        await _insightRepository.saveStatus(DiaryAnalysisStatus(
          entryId: job.entryId,
          state: DiaryAnalysisState.incomplete,
          updatedAt: DateTime.now(),
          message: '上次重建历史相似度被系统中断，下次将继续',
        ));
        continue;
      }
      if (job.type == AiAnalysisJobType.userProfile) {
        await _queueRepository.saveJob(job.copyWith(
          state: AiAnalysisJobState.incomplete,
          updatedAt: DateTime.now(),
          lastError: '上次更新用户画像被中断，已等待继续',
        ));
        continue;
      }
      if (job.type != AiAnalysisJobType.diary) {
        final status = await _periodSummaryRepository.getStatus(job.targetId);
        if (status?.state == PeriodSummaryState.failed) continue;
        await _periodSummaryRepository.saveStatus(PeriodSummaryStatus(
          id: job.targetId,
          state: PeriodSummaryState.failed,
          updatedAt: DateTime.now(),
          message: '上次生成被系统中断，下次将继续',
        ));
        continue;
      }
      final status = await _insightRepository.getStatus(job.entryId);
      if (status?.state == DiaryAnalysisState.incomplete) continue;
      await _insightRepository.saveStatus(DiaryAnalysisStatus(
        entryId: job.entryId,
        state: DiaryAnalysisState.incomplete,
        updatedAt: DateTime.now(),
        message: '上次整理被系统中断，下次将继续',
      ));
    }
  }

  Future<void> _runJob(
    AiAnalysisJob job, {
    required bool Function() isCancelled,
    required bool prepareSeparately,
  }) async {
    if (job.type == AiAnalysisJobType.embeddingRebuild) {
      await _runEmbeddingRebuildJob(job);
      return;
    }
    if (job.type == AiAnalysisJobType.monthSummary ||
        job.type == AiAnalysisJobType.yearSummary) {
      await _runPeriodSummaryJob(job, isCancelled: isCancelled);
      return;
    }
    if (job.type == AiAnalysisJobType.userProfile) {
      await _runUserProfileJob(job);
      return;
    }
    final now = DateTime.now();
    final entry = await _diaryRepository.getEntryById(job.entryId);
    if (entry == null) {
      await _discardMissingEntryJob(job, '日记不存在，已从整理队列移除');
      return;
    }
    if (entry.updatedAt.microsecondsSinceEpoch != job.pipelineVersion) {
      if (!isCancelled()) await enqueue(entry, start: false);
      return;
    }
    try {
      await const AiClientService().loadConfig();
    } on AiClientException catch (error) {
      if (isCancelled() ||
          !_matchesAttempt(await _queueRepository.getJob(job.id), job)) return;
      if (error.retryable) {
        await _scheduleAutomaticRetry(job, error);
        return;
      }
      await _failJob(job, error.message,
          incrementRetryCount: error.kind == AiClientErrorKind.configuration,
          retryWhenAiAvailable: true);
      if (error.kind == AiClientErrorKind.configuration) {
        await _queueRepository.pauseForUnavailableAi();
        return;
      }
      rethrow;
    }
    if (isCancelled()) return;
    await _saveStage(
      job,
      state: AiAnalysisJobState.running,
      stage: AiAnalysisStage.preparing,
      analysisState: DiaryAnalysisState.analyzing,
      message: '准备日记内容',
      retryCount: job.retryCount,
      inputSummary: 'entryId=${job.entryId}',
      outputSummary:
          'date=${_dateLabel(entry.date)} chars=${entry.content.length} '
          'location=${entry.location}',
      clearLastError: true,
    );
    try {
      var completedStages = [...job.completedStages];
      completedStages = _markCompleted(
        completedStages,
        AiAnalysisStage.preparing,
      );

      var summary = await _summaryRepository.getSummary(entry.id);
      final staleArtifacts = summary != null &&
          !summary.entryUpdatedAt.isAtSameMomentAs(entry.updatedAt);
      var segments = await _summaryRepository.listSegments(entry.id);
      if (segments.isEmpty || staleArtifacts) {
        var segmentMessage = staleArtifacts ? '日记已更新，重建日记片段' : '拆分日记片段';
        try {
          segments = await _buildSegments(entry);
        } on Object catch (error) {
          segments = _fallbackSegments(entry);
          segmentMessage = '日记片段拆分失败，使用全文片段';
          await _saveStage(
            job,
            state: AiAnalysisJobState.running,
            stage: AiAnalysisStage.segmenting,
            analysisState: DiaryAnalysisState.analyzing,
            message: segmentMessage,
            retryCount: job.retryCount,
            completedStages: completedStages,
            outputSummary: 'fallback=true error=$error',
            segmentIds: segments.map((segment) => segment.id).toList(),
          );
        }
        if (segmentMessage != '日记片段拆分失败，使用全文片段') {
          await _saveStage(
            job,
            state: AiAnalysisJobState.running,
            stage: AiAnalysisStage.segmenting,
            analysisState: DiaryAnalysisState.analyzing,
            message: segmentMessage,
            retryCount: job.retryCount,
            completedStages: completedStages,
            outputSummary: _segmentOutputSummary(segments),
            segmentIds: segments.map((segment) => segment.id).toList(),
            clearLastError: true,
          );
        }
        await AiQueueStorage.run(
            () => _summaryRepository.saveSegments(entry.id, segments));
      } else {
        await _saveStage(
          job,
          state: AiAnalysisJobState.running,
          stage: AiAnalysisStage.segmenting,
          analysisState: DiaryAnalysisState.analyzing,
          message: '复用已有日记片段',
          retryCount: job.retryCount,
          completedStages: completedStages,
          outputSummary: _segmentOutputSummary(segments),
          segmentIds: segments.map((segment) => segment.id).toList(),
          clearLastError: true,
        );
      }
      completedStages = _markCompleted(
        completedStages,
        AiAnalysisStage.segmenting,
      );

      if (summary == null || staleArtifacts) {
        var summaryMessage = staleArtifacts ? '日记已更新，重建摘要包' : '生成摘要包';
        try {
          summary = await _buildSummary(entry, segments);
        } on Object catch (error) {
          summary = _fallbackSummary(entry, segments);
          summaryMessage = '摘要生成失败，使用正文预览';
          await _saveStage(
            job,
            state: AiAnalysisJobState.running,
            stage: AiAnalysisStage.generatingSummary,
            analysisState: DiaryAnalysisState.analyzing,
            message: summaryMessage,
            retryCount: job.retryCount,
            completedStages: completedStages,
            outputSummary: 'fallback=true error=$error',
            summaryId: summary.entryId,
          );
        }
        if (summaryMessage != '摘要生成失败，使用正文预览') {
          await _saveStage(
            job,
            state: AiAnalysisJobState.running,
            stage: AiAnalysisStage.generatingSummary,
            analysisState: DiaryAnalysisState.analyzing,
            message: summaryMessage,
            retryCount: job.retryCount,
            completedStages: completedStages,
            outputSummary: _summaryOutputSummary(summary),
            summaryId: summary.entryId,
            clearLastError: true,
          );
        }
        await _summaryRepository.saveSummary(summary);
      } else {
        await _saveStage(
          job,
          state: AiAnalysisJobState.running,
          stage: AiAnalysisStage.generatingSummary,
          analysisState: DiaryAnalysisState.analyzing,
          message: '复用已有摘要包',
          retryCount: job.retryCount,
          completedStages: completedStages,
          outputSummary: _summaryOutputSummary(summary),
          summaryId: summary.entryId,
          clearLastError: true,
        );
      }
      completedStages = _markCompleted(
        completedStages,
        AiAnalysisStage.generatingSummary,
      );

      var embeddingIds = <String>[];
      try {
        final embeddingsReady = job.isWaitingForDiaryContext &&
                !staleArtifacts ||
            (job.retryCount == 0 ||
                    job.completedStages.contains(AiAnalysisStage.embedding)) &&
                await _hasAllEmbeddings(entry, summary, segments);
        embeddingIds = _embeddingIds(entry, segments);
        if (!embeddingsReady) {
          await _saveStage(
            job,
            state: AiAnalysisJobState.running,
            stage: AiAnalysisStage.embedding,
            analysisState: DiaryAnalysisState.analyzing,
            message: '生成多级向量',
            retryCount: job.retryCount,
            completedStages: completedStages,
            outputSummary: _embeddingOutputSummary(segments),
            embeddingIds: embeddingIds,
            clearLastError: true,
          );
          await _saveEmbeddings(entry, summary, segments,
              jobId: job.id, reuseSaved: job.retryCount > 0);
        } else {
          await _saveStage(
            job,
            state: AiAnalysisJobState.running,
            stage: AiAnalysisStage.embedding,
            analysisState: DiaryAnalysisState.analyzing,
            message: '复用已有多级向量',
            retryCount: job.retryCount,
            completedStages: completedStages,
            outputSummary: _embeddingOutputSummary(segments),
            embeddingIds: embeddingIds,
            clearLastError: true,
          );
        }
      } on AiClientException {
        rethrow;
      } on Object catch (error) {
        embeddingIds = const [];
        await _saveStage(
          job,
          state: AiAnalysisJobState.running,
          stage: AiAnalysisStage.embedding,
          analysisState: DiaryAnalysisState.analyzing,
          message: '向量生成失败，保留结构化摘要',
          retryCount: job.retryCount,
          completedStages: completedStages,
          outputSummary: 'embeddingSkipped=true error=$error',
          embeddingIds: embeddingIds,
        );
        throw StateError('向量生成失败：$error');
      }
      completedStages = _markCompleted(
        completedStages,
        AiAnalysisStage.embedding,
      );

      if (isCancelled()) return;
      Future<bool> isCurrentAttempt() async {
        final currentJob = await _queueRepository.getJob(job.id);
        final currentEntry = await _diaryRepository.getEntryById(job.entryId);
        return !isCancelled() &&
            currentJob?.state == AiAnalysisJobState.running &&
            currentJob?.pipelineVersion == job.pipelineVersion &&
            currentJob?.idempotencyGeneration == job.idempotencyGeneration &&
            currentEntry?.updatedAt.isAtSameMomentAs(entry.updatedAt) == true;
      }

      if (prepareSeparately && !job.hasDiaryPreparation) {
        await _saveStage(
          job,
          state: AiAnalysisJobState.pending,
          stage: AiAnalysisStage.retrieving,
          analysisState: DiaryAnalysisState.queued,
          message: '资料已准备，等待按日记顺序接续记忆',
          retryCount: job.retryCount,
          completedStages: completedStages,
          summaryId: summary.entryId,
          segmentIds: segments.map((segment) => segment.id).toList(),
          embeddingIds: embeddingIds,
          clearLastError: true,
        );
        return;
      }

      await _saveStage(
        job,
        state: AiAnalysisJobState.running,
        stage: AiAnalysisStage.retrieving,
        analysisState: DiaryAnalysisState.analyzing,
        message: '关联历史记录',
        retryCount: job.retryCount,
        completedStages: completedStages,
        outputSummary: '由今日分析上下文构建器执行，生成后写入 retrieval trace',
        retrievalTraceId: entry.id,
        clearLastError: true,
      );
      completedStages = _markCompleted(
        completedStages,
        AiAnalysisStage.retrieving,
      );
      await _saveStage(
        job,
        state: AiAnalysisJobState.running,
        stage: AiAnalysisStage.generatingInsight,
        analysisState: DiaryAnalysisState.analyzing,
        message: '开始分析日记，正在准备相关资料',
        retryCount: job.retryCount,
        completedStages: completedStages,
        inputSummary: 'entryId=${entry.id} summary=${summary.brief}',
        clearLastError: true,
      );
      if (isCancelled()) return;
      if (!await isCurrentAttempt()) {
        await _queueLatestDiaryVersion(job);
        return;
      }
      var insightTimedOut = false;
      void reportInsightProgress(String label) {
        if (insightTimedOut || isCancelled()) return;
        AiQueueProgressBus.report(
            job.id, AiAnalysisStage.generatingInsight.name, label, 0, 0);
      }

      reportInsightProgress('正在准备相关资料');
      final pendingInsight = _analysisService.analyzeEntry(
        entry,
        retryGeneration: job.idempotencyGeneration,
        isCancelled: () => insightTimedOut || isCancelled(),
        onProgress: reportInsightProgress,
        canPublish: isCurrentAttempt,
      );
      final insight = await pendingInsight.timeout(
        _insightStageTimeout,
        onTimeout: () {
          insightTimedOut = true;
          throw AiClientException(
            '分析日记阶段超时（${_insightStageTimeout.inSeconds} 秒）：'
            '可能卡在上下文构建、AI 请求或响应解析。',
            kind: AiClientErrorKind.connection,
          );
        },
      );
      if (isCancelled()) return;
      if (!await isCurrentAttempt()) {
        await _queueLatestDiaryVersion(job);
        return;
      }
      final trace = await _retrievalTraceRepository.getTrace(entry.id);
      await _saveStage(
        job,
        state: AiAnalysisJobState.running,
        stage: AiAnalysisStage.generatingInsight,
        analysisState: DiaryAnalysisState.analyzing,
        message: '今日分析已生成',
        retryCount: job.retryCount,
        completedStages: completedStages,
        outputSummary: [
          _insightOutputSummary(insight),
          if (trace != null)
            'retrievalSources=${trace.sourceCount} items=${trace.items.length}',
        ].join(' '),
        insightId: insight.entryId,
        retrievalTraceId: trace?.entryId ?? entry.id,
        clearLastError: true,
      );
      completedStages = _markCompleted(
        completedStages,
        AiAnalysisStage.generatingInsight,
      );

      await _saveStage(
        job,
        state: AiAnalysisJobState.running,
        stage: AiAnalysisStage.updatingMemory,
        analysisState: DiaryAnalysisState.analyzing,
        message: '更新长期记忆和候选资料',
        retryCount: job.retryCount,
        completedStages: completedStages,
        inputSummary: 'entryId=${entry.id} insight=${insight.entryId}',
        outputSummary: _memoryUpdateOutputSummary(insight),
        insightId: insight.entryId,
        clearLastError: true,
      );
      completedStages = _markCompleted(
        completedStages,
        AiAnalysisStage.updatingMemory,
      );

      await _saveStage(
        job,
        state: AiAnalysisJobState.completed,
        stage: AiAnalysisStage.completed,
        analysisState: DiaryAnalysisState.completed,
        message: '整理完成',
        retryCount: job.retryCount,
        completedStages: completedStages,
        outputSummary:
            'completed=${completedStages.map((item) => item.name).join(',')}',
        summaryId: summary.entryId,
        segmentIds: segments.map((segment) => segment.id).toList(),
        embeddingIds: embeddingIds,
        insightId: insight.entryId,
        retrievalTraceId: trace?.entryId ?? entry.id,
        clearLastError: true,
      );
    } on AiClientException catch (error) {
      if (isCancelled() ||
          !_matchesAttempt(await _queueRepository.getJob(job.id), job)) return;
      if (error.retryable) {
        await _scheduleAutomaticRetry(job, error);
        return;
      }
      if (error.kind == AiClientErrorKind.responseFormat) {
        await _handleUnexpectedStageError(job, error, now);
        return;
      }
      await _deferJobForAi(job, error);
      rethrow;
    } on Object catch (error) {
      if (isCancelled() ||
          !_matchesAttempt(await _queueRepository.getJob(job.id), job)) return;
      await _handleUnexpectedStageError(job, error, now);
      throw StateError('日记整理失败：$error');
    }
  }

  Future<void> _queueLatestDiaryVersion(AiAnalysisJob job) async {
    final latest = await _diaryRepository.getEntryById(job.entryId);
    if (latest == null) {
      await _discardMissingEntryJob(job, '日记不存在，已从整理队列移除');
    } else if (latest.updatedAt.microsecondsSinceEpoch != job.pipelineVersion) {
      await enqueue(latest, start: false);
    }
  }

  Future<void> _runEmbeddingRebuildJob(AiAnalysisJob job) async {
    final entry = await _diaryRepository.getEntryById(job.entryId);
    if (entry == null) {
      await _discardMissingEntryJob(job, '日记不存在，已从历史相似度队列移除');
      return;
    }
    if (entry.updatedAt.microsecondsSinceEpoch != job.pipelineVersion) {
      await _queueRepository.enqueueEntry(entry);
      await _queueRepository.deleteJob(job.id);
      return;
    }
    await _saveStage(
      job,
      state: AiAnalysisJobState.running,
      stage: AiAnalysisStage.preparing,
      analysisState: DiaryAnalysisState.analyzing,
      message: '准备历史相似度索引资料',
      retryCount: job.retryCount,
      inputSummary: 'entryId=${job.entryId}',
      outputSummary:
          'date=${_dateLabel(entry.date)} chars=${entry.content.length}',
      clearLastError: true,
    );
    try {
      var completedStages = _markCompleted(
        job.completedStages,
        AiAnalysisStage.preparing,
      );
      var segments = await _summaryRepository.listSegments(entry.id);
      var summary = await _summaryRepository.getSummary(entry.id);
      final staleArtifacts = summary != null &&
          !summary.entryUpdatedAt.isAtSameMomentAs(entry.updatedAt);
      if (segments.isEmpty || summary == null || staleArtifacts) {
        segments = await _buildSegments(entry);
        summary = await _buildSummary(entry, segments);
        await AiQueueStorage.run(
            () => _summaryRepository.saveSegments(entry.id, segments));
        await _summaryRepository.saveSummary(summary);
        await _saveStage(
          job,
          state: AiAnalysisJobState.running,
          stage: AiAnalysisStage.generatingSummary,
          analysisState: DiaryAnalysisState.analyzing,
          message: '补齐索引摘要资料',
          retryCount: job.retryCount,
          completedStages: completedStages,
          outputSummary:
              'summary=${summary.entryId} segments=${segments.length}',
          summaryId: summary.entryId,
          segmentIds: segments.map((segment) => segment.id).toList(),
          clearLastError: true,
        );
        completedStages = _markCompleted(
          completedStages,
          AiAnalysisStage.generatingSummary,
        );
      }
      final embeddingIds = _embeddingIds(entry, segments);
      await _saveStage(
        job,
        state: AiAnalysisJobState.running,
        stage: AiAnalysisStage.embedding,
        analysisState: DiaryAnalysisState.analyzing,
        message: '重建历史相似度',
        retryCount: job.retryCount,
        completedStages: completedStages,
        outputSummary: _embeddingOutputSummary(segments),
        summaryId: summary.entryId,
        segmentIds: segments.map((segment) => segment.id).toList(),
        embeddingIds: embeddingIds,
        clearLastError: true,
      );
      await _saveEmbeddings(entry, summary, segments,
          jobId: job.id, reuseSaved: job.retryCount > 0);
      completedStages =
          _markCompleted(completedStages, AiAnalysisStage.embedding);
      completedStages =
          _markCompleted(completedStages, AiAnalysisStage.completed);
      await _saveStage(
        job,
        state: AiAnalysisJobState.completed,
        stage: AiAnalysisStage.completed,
        analysisState: DiaryAnalysisState.completed,
        message: '历史相似度已更新',
        retryCount: job.retryCount,
        completedStages: completedStages,
        outputSummary: 'embeddings=${embeddingIds.length}',
        summaryId: summary.entryId,
        segmentIds: segments.map((segment) => segment.id).toList(),
        embeddingIds: embeddingIds,
        clearLastError: true,
      );
    } on Object catch (error) {
      if (!_matchesAttempt(await _queueRepository.getJob(job.id), job)) return;
      if (error is AiClientException && error.retryable) {
        await _scheduleAutomaticRetry(job, error);
        return;
      }
      await _failJob(job, '历史相似度重建失败：$error',
          incrementRetryCount: error is! AiClientException);
      if (error is AiClientException) rethrow;
      throw StateError('历史相似度重建失败：$error');
    }
  }

  Future<void> _runPeriodSummaryJob(AiAnalysisJob job,
      {required bool Function() isCancelled}) async {
    final now = DateTime.now();
    final period = _periodFromJob(job);
    if (period == null) {
      await _failJob(job, '周期任务目标无效：${job.targetId}');
      throw StateError('周期任务目标无效：${job.targetId}');
    }
    Future<List<DiaryEntry>> loadInputs(Set<String> ignored) async {
      final entries = job.type == AiAnalysisJobType.yearSummary
          ? await _diaryRepository.listEntriesForYear(period.year)
          : await _diaryRepository.listEntriesForMonth(period);
      return entries.where((entry) => entry.content.trim().isNotEmpty && !ignored.contains(entry.id)).toList();
    }

    final ignored = await _queueRepository.ignoredDiaryIds();
    final entries = await loadInputs(ignored);
    if (entries.isEmpty) {
      if (_matchesAttempt(await _queueRepository.getJob(job.id), job)) {
        await _queueRepository.deleteJob(job.id);
      }
      return;
    }
    final revisions = {for (final entry in entries) entry.id: entry.updatedAt};
    Future<bool> canPublish() async {
      if (isCancelled()) return false;
      final latest = await _queueRepository.getJob(job.id);
      if (!_matchesAttempt(latest, job) ||
          latest?.state != AiAnalysisJobState.running) return false;
      final currentIgnored = await _queueRepository.ignoredDiaryIds();
      if (!setEquals(currentIgnored, ignored)) return false;
      final active = await loadInputs(currentIgnored);
      return !isCancelled() &&
          active.length == revisions.length &&
          active.every((entry) =>
              revisions[entry.id]?.isAtSameMomentAs(entry.updatedAt) == true);
    }

    await _savePeriodStage(
      job,
      state: AiAnalysisJobState.running,
      stage: AiAnalysisStage.preparing,
      message: '准备周期资料',
      inputSummary: 'target=${job.targetId}',
      outputSummary: _periodEntrySummary(job.type, period, entries),
      clearLastError: true,
    );
    var completedStages = _markCompleted(
      job.completedStages,
      AiAnalysisStage.preparing,
    );
    try {
      final periodEntries = _entriesForPeriodJob(job.type, period, entries);
      completedStages = await _ensurePeriodEntryArtifacts(
        job,
        periodEntries,
        completedStages,
        isCancelled: isCancelled,
      );
      if (job.type == AiAnalysisJobType.yearSummary) {
        await _ensureMonthlySummariesForYear(job, period.year, entries,
            canPublish: canPublish, excludedEntryIds: ignored);
      }
      if (!await canPublish()) throw const PeriodSummaryInputsChanged();
      await _savePeriodStage(
        job,
        state: AiAnalysisJobState.running,
        stage: AiAnalysisStage.generatingSummary,
        message:
            job.type == AiAnalysisJobType.monthSummary ? '生成月度总结' : '生成年度总结',
        completedStages: completedStages,
        inputSummary: 'target=${job.targetId}',
        clearLastError: true,
      );
      final summary = job.type == AiAnalysisJobType.monthSummary
          ? await _periodSummaryService.buildMonthSummary(period, entries,
              canPublish: canPublish, excludedEntryIds: ignored)
          : await _periodSummaryService.buildYearSummary(period.year, entries,
              canPublish: canPublish, excludedEntryIds: ignored);
      // Preserving a previous AI draft does not mean this attempt succeeded.
      final published = await _periodSummaryRepository.getStatus(job.targetId);
      if (published?.state == PeriodSummaryState.failed &&
          !summary.generator.startsWith('local-fallback')) {
        if (!isCancelled() && _matchesAttempt(await _queueRepository.getJob(job.id), job)) {
          await _handlePeriodSummaryError(job, published!.message ?? '未能保存新版总结', DateTime.now(),
              incrementRetryCount: false);
        }
        return;
      }
      completedStages = _markCompleted(
        completedStages,
        AiAnalysisStage.generatingSummary,
      );
      await _savePeriodStage(
        job,
        state: AiAnalysisJobState.completed,
        stage: AiAnalysisStage.completed,
        message: summary.generator.startsWith('local-fallback')
            ? '已生成快速整理'
            : job.type == AiAnalysisJobType.monthSummary
                ? '月度总结已生成'
                : '年度总结已生成',
        completedStages: completedStages,
        outputSummary: [
          'summary=${summary.id}',
          'entries=${summary.entryCount}',
          'generator=${summary.generator}',
        ].join(' '),
        clearLastError: true,
      );
    } on PeriodSummaryInputsChanged {
      await AiQueueStorage.run(() async {
        final latest = await _queueRepository.getJob(job.id);
        if (isCancelled() ||
            !_matchesAttempt(latest, job) ||
            latest!.state != AiAnalysisJobState.running) {
          return;
        }
        if ((await loadInputs(await _queueRepository.ignoredDiaryIds())).isEmpty) {
          await _queueRepository.deleteJob(job.id);
          return;
        }
        await _queueRepository.saveJob(latest.copyWith(
          state: AiAnalysisJobState.pending,
          currentStage: AiAnalysisStage.queued,
          completedStages: const [],
          updatedAt: DateTime.now(),
          retryCount: 0,
          idempotencyGeneration: latest.idempotencyGeneration + 1,
          lastError: '总结生成期间，日记、引用原文或线索发生变化，已排队重新生成',
          clearNextRetryAt: true,
        ));
      });
    } on Object catch (error) {
      if (isCancelled() ||
          !_matchesAttempt(await _queueRepository.getJob(job.id), job)) return;
      if (error is AiClientException && error.retryable) {
        await _scheduleAutomaticRetry(job, error);
        return;
      }
      await _handlePeriodSummaryError(job, error, now,
          incrementRetryCount: error is! AiClientException);
      if (error is AiClientException) rethrow;
      throw StateError('周期总结失败：$error');
    }
  }

  Future<List<AiAnalysisStage>> _ensurePeriodEntryArtifacts(
    AiAnalysisJob job,
    List<DiaryEntry> entries,
    List<AiAnalysisStage> completedStages, {
    required bool Function() isCancelled,
  }) async {
    final targetEntries = entries
        .where((entry) => entry.content.trim().isNotEmpty)
        .toList(growable: false);
    if (targetEntries.isEmpty) return completedStages;
    await _savePeriodStage(
      job,
      state: AiAnalysisJobState.running,
      stage: AiAnalysisStage.segmenting,
      message: '补齐当期摘要和片段',
      completedStages: completedStages,
      inputSummary: 'target=${job.targetId}',
      outputSummary: 'entries=${targetEntries.length}',
      clearLastError: true,
    );
    var summaryCount = 0;
    var segmentCount = 0;
    AiQueueProgressBus.report(
        job.id, 'segmenting', '补齐摘要和片段', 0, targetEntries.length);
    for (final entry in targetEntries) {
      var summary = await _summaryRepository.getSummary(entry.id);
      var segments = await _summaryRepository.listSegments(entry.id);
      final stale = summary != null &&
          !summary.entryUpdatedAt.isAtSameMomentAs(entry.updatedAt);
      if (segments.isEmpty || stale) {
        segments = await _buildSegments(entry);
        await AiQueueStorage.run(
            () => _summaryRepository.saveSegments(entry.id, segments));
      }
      if (summary == null || stale) {
        summary = await _buildSummary(entry, segments);
        await _summaryRepository.saveSummary(summary);
      }
      summaryCount++;
      segmentCount += segments.length;
      AiQueueProgressBus.report(
          job.id, 'segmenting', '补齐摘要和片段', summaryCount, targetEntries.length);
    }
    completedStages = _markCompleted(
      completedStages,
      AiAnalysisStage.segmenting,
    );
    await _savePeriodStage(
      job,
      state: AiAnalysisJobState.running,
      stage: AiAnalysisStage.embedding,
      message: '补齐当期多级向量',
      completedStages: completedStages,
      inputSummary: 'target=${job.targetId}',
      outputSummary: 'summaries=$summaryCount segments=$segmentCount',
      clearLastError: true,
    );
    var embeddingCount = 0;
    var preparedEntries = 0;
    AiQueueProgressBus.report(
        job.id, 'embedding', '补齐相似记忆索引', 0, targetEntries.length);
    final signature = await _embeddingService.currentTargetSignature();
    for (final entry in targetEntries) {
      if (isCancelled()) throw const PeriodSummaryInputsChanged();
      final summary = await _summaryRepository.getSummary(entry.id);
      final segments = await _summaryRepository.listSegments(entry.id);
      if (summary == null || segments.isEmpty) continue;
      final ready =
          await _hasAllEmbeddings(entry, summary, segments, target: signature);
      if (!ready) {
        await _saveEmbeddings(entry, summary, segments,
            reuseSaved: true, target: signature, isCancelled: isCancelled);
      }
      embeddingCount += 2 + segments.length;
      AiQueueProgressBus.report(job.id, 'embedding', '补齐相似记忆索引',
          ++preparedEntries, targetEntries.length);
    }
    if (isCancelled()) throw const PeriodSummaryInputsChanged();
    completedStages = _markCompleted(
      completedStages,
      AiAnalysisStage.embedding,
    );
    await _savePeriodStage(
      job,
      state: AiAnalysisJobState.running,
      stage: AiAnalysisStage.embedding,
      message: '当期基础资料已就绪',
      completedStages: completedStages,
      inputSummary: 'target=${job.targetId}',
      outputSummary:
          'entries=${targetEntries.length} embeddings=$embeddingCount',
      clearLastError: true,
    );
    return completedStages;
  }

  List<DiaryEntry> _entriesForPeriodJob(
    AiAnalysisJobType type,
    DateTime period,
    List<DiaryEntry> entries,
  ) {
    final result = entries.where((entry) {
      if (type == AiAnalysisJobType.yearSummary) {
        return entry.date.year == period.year;
      }
      if (type == AiAnalysisJobType.monthSummary) {
        return entry.date.year == period.year &&
            entry.date.month == period.month;
      }
      return false;
    }).toList()
      ..sort((a, b) {
        final byDate = a.date.compareTo(b.date);
        if (byDate != 0) return byDate;
        return a.createdAt.compareTo(b.createdAt);
      });
    return result;
  }

  Future<void> _ensureMonthlySummariesForYear(
    AiAnalysisJob job,
    int year,
    List<DiaryEntry> entries, {
    required Future<bool> Function() canPublish,
    required Set<String> excludedEntryIds,
  }) async {
    final months = entries
        .where((entry) => entry.date.year == year)
        .map((entry) => DateTime(entry.date.year, entry.date.month))
        .toSet()
        .toList()
      ..sort((a, b) => a.compareTo(b));
    for (final month in months) {
      final id = PeriodSummaryRepository.monthId(month);
      final monthlyJob = await _queueRepository.getJob(id);
      // A quick review produced by this batch already settled the month.
      // A later request can try AI again under a new pipeline version.
      final finishedInBatch = monthlyJob != null &&
          monthlyJob.state == AiAnalysisJobState.completed &&
          monthlyJob.batchId == job.batchId &&
          monthlyJob.pipelineVersion == job.pipelineVersion;
      if (await _periodSummaryRepository.hasReusableSummary(id,
          allowQuickReview: finishedInBatch)) continue;
      await _savePeriodStage(
        job,
        state: AiAnalysisJobState.running,
        stage: AiAnalysisStage.generatingSummary,
        message: '补齐${month.month}月月度总结',
        inputSummary: 'year=$year month=${month.month}',
        outputSummary: 'beforeYearSummary=true',
        clearLastError: true,
      );
      await _periodSummaryService.buildMonthSummary(month, entries,
          canPublish: canPublish, excludedEntryIds: excludedEntryIds);
    }
  }

  Future<void> _handlePeriodSummaryError(
    AiAnalysisJob job,
    Object error,
    DateTime now, {
    bool incrementRetryCount = true,
  }) async {
    final latest = await _queueRepository.getJob(job.id) ?? job;
    final nextRetry = latest.retryCount + (incrementRetryCount ? 1 : 0);
    const nextState = AiAnalysisJobState.failed;
    await _queueRepository.saveJob(latest.copyWith(
      state: nextState,
      updatedAt: now,
      retryCount: nextRetry,
      lastError: error.toString(),
      clearNextRetryAt: true,
      stageLogs: _appendStageLog(
        latest.stageLogs,
        AiAnalysisStageLog(
          stage: latest.currentStage,
          startedAt: DateTime.now(),
          message: '周期总结失败',
          inputSummary: 'target=${job.targetId}',
          error: error.toString(),
          retryCount: nextRetry,
        ),
      ),
    ));
    await _periodSummaryRepository.saveStatus(PeriodSummaryStatus(
      id: job.targetId,
      state: PeriodSummaryState.failed,
      updatedAt: now,
      message: error.toString(),
    ));
  }

  Future<void> _runUserProfileJob(AiAnalysisJob job) async {
    final now = DateTime.now();
    await _saveQueueOnlyStage(
      job,
      state: AiAnalysisJobState.running,
      stage: AiAnalysisStage.preparing,
      message: '准备用户画像资料',
      inputSummary: 'target=${job.targetId}',
      outputSummary:
          'source=diary periodSummaries summaries memories insights relationships',
      clearLastError: true,
    );
    var completedStages = _markCompleted(
      job.completedStages,
      AiAnalysisStage.preparing,
    );
    try {
      await _saveQueueOnlyStage(
        job,
        state: AiAnalysisJobState.running,
        stage: AiAnalysisStage.generatingSummary,
        message: '生成用户画像',
        completedStages: completedStages,
        inputSummary: 'target=${job.targetId}',
        clearLastError: true,
      );
      final profile = await _userProfileService.rebuildProfile();
      completedStages = _markCompleted(
        completedStages,
        AiAnalysisStage.generatingSummary,
      );
      await _saveQueueOnlyStage(
        job,
        state: AiAnalysisJobState.completed,
        stage: AiAnalysisStage.completed,
        message: '用户画像已更新',
        completedStages: completedStages,
        outputSummary:
            'memory=${profile.id} sources=${profile.allSourceEntryIds.length}',
        clearLastError: true,
      );
    } on Object catch (error) {
      if (error is AiClientException && error.retryable) {
        await _scheduleAutomaticRetry(job, error);
        return;
      }
      final latest = await _queueRepository.getJob(job.id) ?? job;
      final nextRetry =
          latest.retryCount + (error is AiClientException ? 0 : 1);
      const nextState = AiAnalysisJobState.failed;
      await _queueRepository.saveJob(latest.copyWith(
        state: nextState,
        updatedAt: now,
        retryCount: nextRetry,
        lastError: error.toString(),
        stageLogs: _appendStageLog(
          latest.stageLogs,
          AiAnalysisStageLog(
            stage: latest.currentStage,
            startedAt: DateTime.now(),
            message: '用户画像生成失败',
            inputSummary: 'target=${job.targetId}',
            error: error.toString(),
            retryCount: nextRetry,
          ),
        ),
      ));
      if (error is AiClientException &&
          error.kind == AiClientErrorKind.responseFormat) return;
      if (error is AiClientException && !error.retryable) rethrow;
      throw StateError('用户画像生成失败：$error');
    }
  }

  Future<void> _saveQueueOnlyStage(
    AiAnalysisJob job, {
    required AiAnalysisJobState state,
    required AiAnalysisStage stage,
    required String message,
    List<AiAnalysisStage>? completedStages,
    bool clearLastError = false,
    String? inputSummary,
    String? outputSummary,
  }) async {
    final latest = await _queueRepository.getJob(job.id) ?? job;
    if (latest.state == AiAnalysisJobState.failed) return;
    final logs = _appendStageLog(
      latest.stageLogs,
      AiAnalysisStageLog(
        stage: stage,
        startedAt: DateTime.now(),
        message: message,
        inputSummary: inputSummary ?? 'target=${job.targetId}',
        outputSummary: outputSummary ??
            [
              if (completedStages != null)
                'completed=${completedStages.map((item) => item.name).join(',')}',
              'state=${state.name}',
            ].join(' '),
        retryCount: latest.retryCount,
      ),
    );
    await _queueRepository.saveJob(latest.copyWith(
      state: state,
      currentStage: stage,
      updatedAt: DateTime.now(),
      completedStages: completedStages,
      stageLogs: logs,
      retryCount: latest.retryCount,
      clearLastError: clearLastError,
      clearNextRetryAt: clearLastError,
    ));
  }

  Future<void> _savePeriodStage(
    AiAnalysisJob job, {
    required AiAnalysisJobState state,
    required AiAnalysisStage stage,
    required String message,
    List<AiAnalysisStage>? completedStages,
    bool clearLastError = false,
    String? inputSummary,
    String? outputSummary,
  }) =>
      AiQueueStorage.run(() async {
        final latest = await _queueRepository.getJob(job.id);
        if (latest == null ||
            latest.pipelineVersion != job.pipelineVersion ||
            latest.idempotencyGeneration != job.idempotencyGeneration) return;
        final logs = _appendStageLog(
          latest.stageLogs,
          AiAnalysisStageLog(
            stage: stage,
            startedAt: DateTime.now(),
            message: message,
            inputSummary: inputSummary ?? 'target=${job.targetId}',
            outputSummary: outputSummary ??
                [
                  if (completedStages != null)
                    'completed=${completedStages.map((item) => item.name).join(',')}',
                  'state=${state.name}',
                ].join(' '),
            retryCount: latest.retryCount,
          ),
        );
        await _queueRepository.saveJob(latest.copyWith(
          state: state,
          currentStage: stage,
          updatedAt: DateTime.now(),
          completedStages: completedStages,
          stageLogs: logs,
          retryCount: latest.retryCount,
          clearLastError: clearLastError,
          clearNextRetryAt: clearLastError,
        ));
        if (state == AiAnalysisJobState.completed) return;
        final status = await _periodSummaryRepository.getStatus(job.targetId);
        await _periodSummaryRepository.saveStatus(PeriodSummaryStatus(
          id: job.targetId,
          state: PeriodSummaryState.generating,
          updatedAt: DateTime.now(),
          message: message,
          needsUpdate: status?.needsUpdate ?? false,
          changedEntryIds: status?.changedEntryIds ?? const [],
          baseEntryCount: status?.baseEntryCount ?? 0,
          currentEntryCount: status?.currentEntryCount ?? 0,
        ));
      });

  Future<void> _scheduleAutomaticRetry(
    AiAnalysisJob job,
    AiClientException error,
  ) => AiQueueStorage.run(() async {
    final current = await _queueRepository.getJob(job.id);
    if (!_matchesAttempt(current, job) ||
        current?.state != AiAnalysisJobState.running) return;
    final latest = current!;
    final now = DateTime.now();
    final attempt = latest.retryCount + 1;
    final delay = RetryBackoff.delayFor(attempt, retryAfter: error.retryAfter);
    final next = now.add(delay);
    await _queueRepository.saveJob(latest.copyWith(
      state: AiAnalysisJobState.incomplete,
      updatedAt: now,
      retryCount: attempt,
      nextRetryAt: next,
      lastError: error.message,
      stageLogs: _appendStageLog(
          latest.stageLogs,
          AiAnalysisStageLog(
            stage: latest.currentStage,
            startedAt: now,
            message: 'AI 暂时不可用，稍后自动重试',
            inputSummary: 'entryId=${job.entryId}',
            outputSummary:
                'retry=$attempt delaySeconds=${delay.inSeconds} nextAt=${next.toIso8601String()}',
            error: error.message,
            retryCount: attempt,
          )),
    ));
    if (job.type == AiAnalysisJobType.diary ||
        job.type == AiAnalysisJobType.embeddingRebuild) {
      await _insightRepository.saveStatus(DiaryAnalysisStatus(
        entryId: job.entryId,
        state: DiaryAnalysisState.incomplete,
        updatedAt: now,
        message: 'AI 暂时不可用，稍后自动重试。\n${error.message}',
      ));
    }
  });

  Future<void> _handleUnexpectedStageError(
    AiAnalysisJob job,
    Object error,
    DateTime now, {
    bool incrementRetryCount = true,
  }) async {
    final latest = await _queueRepository.getJob(job.id) ?? job;
    final nextRetry = latest.retryCount + (incrementRetryCount ? 1 : 0);
    final hasRecoverableArtifacts = latest.completedStages.isNotEmpty ||
        (latest.summaryId?.isNotEmpty ?? false) ||
        latest.segmentIds.isNotEmpty ||
        latest.embeddingIds.isNotEmpty ||
        (latest.retrievalTraceId?.isNotEmpty ?? false);
    const nextState = AiAnalysisJobState.failed;
    const analysisState = DiaryAnalysisState.failed;
    const message = '阶段失败';
    final statusMessage = error.toString();

    await _queueRepository.saveJob(latest.copyWith(
      state: nextState,
      currentStage: latest.currentStage,
      updatedAt: now,
      retryCount: nextRetry,
      lastError: error.toString(),
      clearNextRetryAt: true,
      stageLogs: _appendStageLog(
        latest.stageLogs,
        AiAnalysisStageLog(
          stage: latest.currentStage,
          startedAt: DateTime.now(),
          message: message,
          inputSummary: 'entryId=${job.entryId}',
          outputSummary: hasRecoverableArtifacts
              ? [
                  if (latest.completedStages.isNotEmpty)
                    'completed=${latest.completedStages.map((item) => item.name).join(',')}',
                  if (latest.summaryId?.isNotEmpty ?? false)
                    'summaryId=${latest.summaryId}',
                  if (latest.segmentIds.isNotEmpty)
                    'segments=${latest.segmentIds.length}',
                  if (latest.embeddingIds.isNotEmpty)
                    'embeddings=${latest.embeddingIds.length}',
                ].join(' ')
              : '',
          error: error.toString(),
          retryCount: nextRetry,
        ),
      ),
    ));
    if (job.type == AiAnalysisJobType.userProfile) return;
    await _insightRepository.saveStatus(DiaryAnalysisStatus(
      entryId: job.entryId,
      state: analysisState,
      updatedAt: DateTime.now(),
      message: statusMessage,
    ));
  }

  Future<void> _deferJobForAi(
    AiAnalysisJob job,
    AiClientException error,
  ) async {
    final latest = await _queueRepository.getJob(job.id) ?? job;
    final now = DateTime.now();
    await _queueRepository.saveJob(latest.copyWith(
      state: AiAnalysisJobState.failed,
      currentStage: latest.currentStage,
      updatedAt: now,
      lastError: error.message,
      clearNextRetryAt: true,
      stageLogs: _appendStageLog(
        latest.stageLogs,
        AiAnalysisStageLog(
          stage: latest.currentStage,
          startedAt: now,
          message: 'AI 配置或接口错误',
          inputSummary: 'entryId=${job.entryId}',
          outputSummary: '本地摘要、分段和向量已保留',
          error: error.message,
          retryCount: latest.retryCount,
        ),
      ),
    ));
    await _insightRepository.saveStatus(DiaryAnalysisStatus(
      entryId: job.entryId,
      state: DiaryAnalysisState.failed,
      updatedAt: now,
      message: error.message,
    ));
  }

  Future<void> _saveStage(
    AiAnalysisJob job, {
    required AiAnalysisJobState state,
    required AiAnalysisStage stage,
    required DiaryAnalysisState analysisState,
    required String message,
    required int retryCount,
    List<AiAnalysisStage>? completedStages,
    String? summaryId,
    List<String>? segmentIds,
    List<String>? embeddingIds,
    String? insightId,
    String? retrievalTraceId,
    bool clearLastError = false,
    String? inputSummary,
    String? outputSummary,
  }) =>
      AiQueueStorage.run(() async {
        final latest = await _queueRepository.getJob(job.id);
        if (latest == null ||
            latest.pipelineVersion != job.pipelineVersion ||
            latest.idempotencyGeneration != job.idempotencyGeneration) return;
        final logs = _appendStageLog(
          latest.stageLogs,
          AiAnalysisStageLog(
            stage: stage,
            startedAt: DateTime.now(),
            message: message,
            inputSummary: inputSummary ?? 'entryId=${job.entryId}',
            outputSummary: outputSummary ??
                [
                  if (completedStages != null)
                    'completed=${completedStages.map((item) => item.name).join(',')}',
                  'state=${state.name}',
                ].join(' '),
            retryCount: retryCount,
          ),
        );
        await _queueRepository.saveJob(latest.copyWith(
          state: state,
          currentStage: stage,
          updatedAt: DateTime.now(),
          completedStages: completedStages,
          stageLogs: logs,
          summaryId: summaryId,
          segmentIds: segmentIds,
          embeddingIds: embeddingIds,
          insightId: insightId,
          retrievalTraceId: retrievalTraceId,
          retryCount: retryCount,
          clearLastError: clearLastError,
          clearNextRetryAt: clearLastError,
        ));
        await _insightRepository.saveStatus(DiaryAnalysisStatus(
          entryId: job.entryId,
          state: analysisState,
          updatedAt: DateTime.now(),
          message: message,
        ));
      });

  List<AiAnalysisStageLog> _appendStageLog(
    List<AiAnalysisStageLog> logs,
    AiAnalysisStageLog log,
  ) {
    final next = [...logs, log];
    if (next.length <= 80) return next;
    return next.sublist(next.length - 80);
  }

  Future<List<DiarySegment>> _buildSegments(DiaryEntry entry) async {
    if (!kIsWeb) return _summaryService.buildSegments(entry);
    final rows =
        await runAiCpuTask({'operation': 'segments', 'entry': entry.toJson()})
            as List;
    final segments = <DiarySegment>[];
    for (var i = 0; i < rows.length; i++) {
      if (i % 16 == 0) await Future<void>.delayed(Duration.zero);
      segments.add(DiarySegment.fromJson(rows[i] as Map<String, dynamic>));
    }
    return segments;
  }

  Future<EntrySummary> _buildSummary(
      DiaryEntry entry, List<DiarySegment> segments) async {
    if (!kIsWeb) return _summaryService.buildSummary(entry, segments);
    final result = await runAiCpuTask({
      'operation': 'summary',
      'entry': entry.toJson(),
      'segments': segments.map((s) => s.toJson()).toList()
    });
    return EntrySummary.fromJson(result as Map<String, dynamic>);
  }

  Future<void> _saveEmbeddings(
      DiaryEntry entry, EntrySummary summary, List<DiarySegment> segments,
      {String? jobId,
      bool reuseSaved = false,
      EmbeddingModelSignature? target,
      bool Function()? isCancelled}) async {
    var completed = 0;
    void report() {
      if (jobId != null)
        AiQueueProgressBus.report(
            jobId, 'embedding', '建立相似记忆索引', completed, 2 + segments.length);
    }

    report();
    final active = await AiQueueStorage.run(() async {
      if (!await _isActiveEntryRevision(entry)) return false;
      if (!reuseSaved) await _embeddingRepository.deleteForEntry(entry.id);
      return true;
    });
    if (!active) return;
    final signature = reuseSaved
        ? target ?? await _embeddingService.currentTargetSignature()
        : null;
    await _saveEmbedding(
      entry: entry,
      sourceType: AiEmbeddingSourceType.entry,
      sourceId: entry.id,
      text: _embeddingTextBuilder.entryText(entry, summary),
      signature: signature,
      isCancelled: isCancelled,
    );
    completed++;
    report();
    await _saveEmbedding(
      entry: entry,
      sourceType: AiEmbeddingSourceType.summary,
      sourceId: entry.id,
      text: _embeddingTextBuilder.summaryText(summary),
      signature: signature,
      isCancelled: isCancelled,
    );
    completed++;
    report();
    for (final segment in segments) {
      await _saveEmbedding(
        entry: entry,
        sourceType: AiEmbeddingSourceType.segment,
        sourceId: segment.id,
        text: _embeddingTextBuilder.segmentText(segment),
        signature: signature,
        isCancelled: isCancelled,
      );
      completed++;
      report();
    }
  }

  Future<bool> _hasAllEmbeddings(
    DiaryEntry entry,
    EntrySummary summary,
    List<DiarySegment> segments, {
    EmbeddingModelSignature? target,
  }) async {
    final entryEmbedding = await _embeddingRepository.getBySource(
      sourceType: AiEmbeddingSourceType.entry,
      sourceId: entry.id,
    );
    final summaryEmbedding = await _embeddingRepository.getBySource(
      sourceType: AiEmbeddingSourceType.summary,
      sourceId: entry.id,
    );
    if (entryEmbedding == null || summaryEmbedding == null) return false;
    final signature =
        target ?? await _embeddingService.currentTargetSignature();
    if (!_embeddingMatches(entryEmbedding, signature,
        _embeddingTextBuilder.entryText(entry, summary))) {
      return false;
    }
    if (!_embeddingMatches(summaryEmbedding, signature,
        _embeddingTextBuilder.summaryText(summary))) {
      return false;
    }
    for (final segment in segments) {
      final embedding = await _embeddingRepository.getBySource(
        sourceType: AiEmbeddingSourceType.segment,
        sourceId: segment.id,
      );
      if (embedding == null) return false;
      if (!_embeddingMatches(
          embedding, signature, _embeddingTextBuilder.segmentText(segment))) {
        return false;
      }
    }
    return true;
  }

  bool _embeddingMatches(
      AiEmbedding embedding, EmbeddingModelSignature target, String text) {
    return target.matches(embedding) &&
        embedding.dimensions > 0 &&
        embedding.vector.length == embedding.dimensions &&
        embedding.textHash == _embeddingService.textHashFor(text);
  }

  List<AiAnalysisStage> _markCompleted(
    List<AiAnalysisStage> stages,
    AiAnalysisStage stage,
  ) {
    if (stages.contains(stage)) return stages;
    return [...stages, stage];
  }

  Future<void> _saveEmbedding({
    required DiaryEntry entry,
    required AiEmbeddingSourceType sourceType,
    required String sourceId,
    required String text,
    EmbeddingModelSignature? signature,
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() == true || !await _isActiveEntryRevision(entry))
      return;
    if (signature != null) {
      final cached = await _embeddingRepository.getBySource(
        sourceType: sourceType,
        sourceId: sourceId,
      );
      if (cached != null && _embeddingMatches(cached, signature, text)) {
        return;
      }
    }
    final result = await _embeddingService.embedForAi(text);
    await AiQueueStorage.run(() async {
      if (isCancelled?.call() == true || !await _isActiveEntryRevision(entry))
        return;
      await _embeddingRepository.saveEmbedding(AiEmbedding(
        id: '${sourceType.name}:$sourceId',
        sourceType: sourceType,
        sourceId: sourceId,
        entryId: entry.id,
        modelId: result.modelId,
        modelVersion: result.modelVersion,
        dimensions: result.dimensions,
        vector: result.vector,
        generatedAt: DateTime.now(),
        textHash: result.textHash,
      ));
    });
  }

  Future<bool> _isActiveEntryRevision(DiaryEntry entry) async {
    final latest = await _diaryRepository.getEntryById(entry.id);
    return latest?.updatedAt.isAtSameMomentAs(entry.updatedAt) == true;
  }

  List<DiarySegment> _fallbackSegments(DiaryEntry entry) {
    return [
      DiarySegment(
        id: '${entry.id}#s1',
        entryId: entry.id,
        index: 0,
        text: entry.content,
        summary: entry.excerpt,
        topics: const [],
        people: const [],
        boundary: DiarySegmentBoundary.wholeEntry,
        createdAt: DateTime.now(),
      ),
    ];
  }

  EntrySummary _fallbackSummary(
    DiaryEntry entry,
    List<DiarySegment> segments,
  ) {
    final brief = entry.bodyPreview.trim().isEmpty
        ? entry.excerpt
        : entry.bodyPreview.trim();
    return EntrySummary(
      entryId: entry.id,
      date: entry.date,
      entryUpdatedAt: entry.updatedAt,
      generatedAt: DateTime.now(),
      title: entry.title ?? entry.excerpt,
      brief: brief,
      keyPoints: [
        if (segments.isNotEmpty) segments.first.summary else entry.excerpt,
      ],
      topics: const [],
      people: const [],
      places: [
        if (entry.location.trim().isNotEmpty &&
            entry.location.trim() != '未选择地点')
          entry.location.trim(),
      ],
      emotion: '',
      importance: 0.42,
      importantQuotes: const [],
      generator: 'fallback-local-v1',
    );
  }

  String _dateLabel(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  DateTime? _periodFromJob(AiAnalysisJob job) {
    if (job.type == AiAnalysisJobType.yearSummary) {
      final value = job.targetId.startsWith('year:')
          ? job.targetId.substring('year:'.length)
          : job.targetId;
      final year = int.tryParse(value);
      return year == null ? null : DateTime(year);
    }
    if (job.type == AiAnalysisJobType.monthSummary) {
      final value = job.targetId.startsWith('month:')
          ? job.targetId.substring('month:'.length)
          : job.targetId;
      final parts = value.split('-');
      if (parts.length != 2) return null;
      final year = int.tryParse(parts[0]);
      final month = int.tryParse(parts[1]);
      if (year == null || month == null) return null;
      return DateTime(year, month);
    }
    return null;
  }

  String _periodEntrySummary(
    AiAnalysisJobType type,
    DateTime period,
    List<DiaryEntry> entries,
  ) {
    final scoped = type == AiAnalysisJobType.yearSummary
        ? entries.where((entry) => entry.date.year == period.year)
        : entries.where((entry) =>
            entry.date.year == period.year && entry.date.month == period.month);
    return [
      'target=${type.name}',
      if (type == AiAnalysisJobType.yearSummary) 'year=${period.year}',
      if (type == AiAnalysisJobType.monthSummary)
        'month=${period.year}-${period.month.toString().padLeft(2, '0')}',
      'entries=${scoped.length}',
    ].join(' ');
  }

  String _dateTimeLabel(DateTime date) {
    final day = _dateLabel(date);
    final hour = date.hour.toString().padLeft(2, '0');
    final minute = date.minute.toString().padLeft(2, '0');
    return '$day $hour:$minute';
  }

  String _segmentOutputSummary(List<DiarySegment> segments) {
    final boundaryCounts = <String, int>{};
    for (final segment in segments) {
      boundaryCounts[segment.boundary.name] =
          (boundaryCounts[segment.boundary.name] ?? 0) + 1;
    }
    final boundaries = boundaryCounts.entries
        .map((entry) => '${entry.key}:${entry.value}')
        .join(',');
    return [
      'segments=${segments.length}',
      if (boundaries.isNotEmpty) 'boundaries=$boundaries',
      if (segments.isNotEmpty) 'first=${segments.first.summary}',
    ].join(' ');
  }

  String _summaryOutputSummary(EntrySummary summary) {
    return [
      'brief=${summary.brief}',
      'keyPoints=${summary.keyPoints.length}',
      'topics=${summary.topics.join(',')}',
      'importance=${summary.importance.toStringAsFixed(2)}',
      'generator=${summary.generator}',
    ].where((item) => !item.endsWith('=')).join(' ');
  }

  String _embeddingOutputSummary(List<DiarySegment> segments) {
    final count = 2 + segments.length;
    return [
      'embeddings=$count',
      'entry=1',
      'summary=1',
      'segments=${segments.length}',
      'model=${EmbeddingService.modelId}/${EmbeddingService.modelVersion}/${EmbeddingService.dimensions}d',
    ].join(' ');
  }

  List<String> _embeddingIds(
    DiaryEntry entry,
    List<DiarySegment> segments,
  ) {
    return [
      '${AiEmbeddingSourceType.entry.name}:${entry.id}',
      '${AiEmbeddingSourceType.summary.name}:${entry.id}',
      for (final segment in segments)
        '${AiEmbeddingSourceType.segment.name}:${segment.id}',
    ];
  }

  String _insightOutputSummary(DiaryInsight insight) {
    return [
      'reflection=${insight.reflection.length}',
      'facts=${insight.facts.length}',
      'signals=${insight.signals.length}',
      'hypotheses=${insight.hypotheses.length}',
      'suggestions=${insight.suggestions.length}',
      'profileCandidates=${insight.profileUpdateCandidates.length}',
      'relationshipUpdates=${insight.relationshipUpdates.length}',
      'contradictions=${insight.contradictions.length}',
    ].join(' ');
  }

  String _memoryUpdateOutputSummary(DiaryInsight insight) {
    return [
      'memoryUpdate=${insight.memorySummary.trim().isEmpty ? 0 : 1}',
      'memoryTags=${insight.memoryTags.length}',
      'profileCandidates=${insight.profileUpdateCandidates.length}',
      'relationshipUpdates=${insight.relationshipUpdates.length}',
      'contradictions=${insight.contradictions.length}',
    ].join(' ');
  }

  bool _matchesAttempt(AiAnalysisJob? current, AiAnalysisJob job) =>
      current?.pipelineVersion == job.pipelineVersion &&
      current?.idempotencyGeneration == job.idempotencyGeneration;

  Future<bool> _markFailureRecoverable(AiAnalysisJob job) =>
      AiQueueStorage.run(() async {
        final failed = await _queueRepository.getJob(job.id);
        if (!_matchesAttempt(failed, job) ||
            failed?.state != AiAnalysisJobState.failed) return false;
        await _queueRepository
            .saveJob(failed!.copyWith(retryWhenAiAvailable: true));
        return true;
      });

  Future<void> _failJob(AiAnalysisJob job, String message,
      {bool incrementRetryCount = true,
      bool retryWhenAiAvailable = false}) async {
    final latest = await _queueRepository.getJob(job.id);
    if (!_matchesAttempt(latest, job)) return;
    final retryCount = latest!.retryCount + (incrementRetryCount ? 1 : 0);
    await _queueRepository.saveJob(latest.copyWith(
      state: AiAnalysisJobState.failed,
      updatedAt: DateTime.now(),
      retryCount: retryCount,
      lastError: message,
      retryWhenAiAvailable: retryWhenAiAvailable,
      stageLogs: _appendStageLog(
        latest.stageLogs,
        AiAnalysisStageLog(
          stage: latest.currentStage,
          startedAt: DateTime.now(),
          message: '任务失败',
          inputSummary: 'entryId=${job.entryId}',
          error: message,
          retryCount: retryCount,
        ),
      ),
    ));
    if (job.type == AiAnalysisJobType.embeddingRebuild) {
      await _insightRepository.saveStatus(DiaryAnalysisStatus(
        entryId: job.entryId,
        state: DiaryAnalysisState.failed,
        updatedAt: DateTime.now(),
        message: message,
      ));
      return;
    }
    if (job.type != AiAnalysisJobType.diary) {
      await _periodSummaryRepository.saveStatus(PeriodSummaryStatus(
        id: job.targetId,
        state: PeriodSummaryState.failed,
        updatedAt: DateTime.now(),
        message: message,
      ));
      return;
    }
    await _insightRepository.saveStatus(DiaryAnalysisStatus(
      entryId: job.entryId,
      state: DiaryAnalysisState.failed,
      updatedAt: DateTime.now(),
      message: message,
    ));
  }

  Future<void> _discardMissingEntryJob(
    AiAnalysisJob job,
    String message,
  ) async {
    await _queueRepository.deleteJob(job.id);
    await _insightRepository.saveStatus(DiaryAnalysisStatus(
      entryId: job.entryId,
      state: DiaryAnalysisState.completed,
      updatedAt: DateTime.now(),
      message: message,
    ));
  }
}
