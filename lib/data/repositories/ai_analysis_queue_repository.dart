import 'dart:convert';
import 'package:flutter/foundation.dart' show kIsWeb;
import '../services/ai_cpu_background.dart';
import '../services/ai_queue_storage.dart';
import '../services/diary_background.dart';
import '../services/ui_work_budget.dart';

import 'package:trace_stone/data/repositories/sync_preferences.dart';

import '../models/ai_analysis_job.dart';
import '../models/diary_entry.dart';
import 'diary_change_bus.dart';
import 'diary_repository.dart';
import 'entry_summary_repository.dart';
import 'insight_repository.dart';
import 'period_summary_repository.dart';
import 'ai_analysis_queue_bus.dart';

enum AiQueuePauseState { active, manual, aiUnavailable }

class AiAnalysisQueueRepository {
  static const userProfileJobId = 'user-profile';
  const AiAnalysisQueueRepository({
    DiaryRepository? diaryRepository,
    EntrySummaryRepository? summaryRepository,
    PeriodSummaryRepository? periodSummaryRepository,
  })  : _diaryRepository = diaryRepository ?? const DiaryRepository(),
        _summaryRepository =
            summaryRepository ?? const EntrySummaryRepository(),
        _periodSummaryRepository =
            periodSummaryRepository ?? const PeriodSummaryRepository();

  static const _indexKey = 'ai.analysis.jobs.index';
  static const defaultConcurrency = 3;
  static const maxConcurrency = 6;
  static const _concurrencyKey = 'ai.analysis.queueConcurrency';
  static const _pausedKey = 'ai.analysis.jobs.paused';
  static const _prefix = 'ai.analysis.jobs.';
  static const _staleRunningAge = Duration(minutes: 20);
  static const _staleDiaryAnalysisAge = Duration(minutes: 5);

  // Cache decoded immutable jobs by ID and exact persisted value. Direct
  // cleanup/restore writes and test preference replacements remain observable.
  static final _decodedJobs = <String, ({String raw, AiAnalysisJob job})>{};
  static ({
    (int, int) revision,
    AiAnalysisQueueRepository repository,
    Future<Map<String, String>> reasons,
  })? _liveDependencies;

  final DiaryRepository _diaryRepository;
  final EntrySummaryRepository _summaryRepository;
  final PeriodSummaryRepository _periodSummaryRepository;

  // A fresh analysis replaces the reading, not the diary, its indexing
  // data, revision history or user annotations. Never clear on retry.
  Future<void> _clearReading(String id) async {
    final summary = await _summaryRepository.getSummary(id);
    if (summary != null) {
      await _summaryRepository.saveSummary(summary.copyWith(
        dayTitle: '', dayNarrative: '', dayQuote: '', dayAnchor: '',
        clearDayProposal: true,
      ));
    }
    await const InsightRepository().deleteForEntry(id);
  }

  Future<AiAnalysisJob> enqueueEntry(
    DiaryEntry entry, {
    bool refresh = false,
    String? batchId,
    String? batchLabel,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final now = DateTime.now();
    final existing = await getJob(entry.id);
    if (_tracksVersion(existing, entry)) return existing!;
    if (refresh) await _clearReading(entry.id);
    final job = AiAnalysisJob(
      id: entry.id,
      entryId: entry.id,
      pipelineVersion: entry.updatedAt.microsecondsSinceEpoch,
      state: AiAnalysisJobState.pending,
      currentStage: AiAnalysisStage.queued,
      idempotencyGeneration:
          existing?.pipelineVersion == entry.updatedAt.microsecondsSinceEpoch
              ? existing!.idempotencyGeneration + 1
              : 0,
      createdAt: existing?.createdAt ?? now,
      updatedAt: now,
      batchId: batchId ?? existing?.batchId,
      batchLabel: batchLabel ?? existing?.batchLabel,
    );
    await prefs.setString('$_prefix${job.id}', jsonEncode(job.toJson()));
    final index = _safeGetStringList(prefs, _indexKey) ?? [];
    if (!index.contains(job.id)) {
      index.add(job.id);
      await prefs.setStringList(_indexKey, index);
    }
    AiAnalysisQueueBus.bump();
    return job;
  }

  Future<List<AiAnalysisJob>> enqueueEntries(
    Iterable<DiaryEntry> entries, {
    String? batchId,
    String? batchLabel,
    bool refresh = false,
    int minimumGeneration = 0,
  }) async {
    final scoped = entries.toList(growable: false);
    if (scoped.isEmpty) return const [];
    final prefs = await SharedPreferences.getInstance();
    final now = DateTime.now();
    final index = _safeGetStringList(prefs, _indexKey) ?? [];
    final indexed = index.toSet();
    final jobs = <AiAnalysisJob>[];
    final changes = <String, String?>{};
    for (final entry in scoped) {
      await UiWorkBudget.checkpoint();
      final pending = changes[entry.id];
      final existing = pending == null
          ? _jobFromPrefs(prefs, entry.id)
          : _jobFromRaw(pending);
      if (_tracksVersion(existing, entry)) {
        jobs.add(existing!);
        continue;
      }
      final job = AiAnalysisJob(
        id: entry.id,
        entryId: entry.id,
        pipelineVersion: entry.updatedAt.microsecondsSinceEpoch,
        state: AiAnalysisJobState.pending,
        currentStage: AiAnalysisStage.queued,
        idempotencyGeneration: existing?.pipelineVersion ==
                    entry.updatedAt.microsecondsSinceEpoch &&
                existing!.idempotencyGeneration >= minimumGeneration
            ? existing.idempotencyGeneration + 1
            : minimumGeneration,
        createdAt: existing?.createdAt ?? now,
        updatedAt: now,
        batchId: batchId ?? existing?.batchId,
        batchLabel: batchLabel ?? existing?.batchLabel,
      );
      if (refresh) await _clearReading(entry.id);
      changes[job.id] = jsonEncode(job.toJson());
      if (indexed.add(job.id)) index.add(job.id);
      jobs.add(job);
    }
    await prefs.writeLocalAnalysisJobs(changes, index);
    AiAnalysisQueueBus.bump();
    return jobs;
  }

  Future<AiAnalysisJob> enqueueEmbeddingRebuildEntry(
    DiaryEntry entry, {
    String? batchId,
    String? batchLabel,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final now = DateTime.now();
    final id = 'embedding:${entry.id}';
    final existing = await getJob(id);
    if (_tracksVersion(existing, entry)) return existing!;
    final job = AiAnalysisJob(
      id: id,
      entryId: entry.id,
      type: AiAnalysisJobType.embeddingRebuild,
      targetId: entry.id,
      pipelineVersion: entry.updatedAt.microsecondsSinceEpoch,
      state: AiAnalysisJobState.pending,
      currentStage: AiAnalysisStage.queued,
      createdAt: existing?.createdAt ?? now,
      updatedAt: now,
      batchId: batchId ?? existing?.batchId,
      batchLabel: batchLabel ?? existing?.batchLabel,
    );
    await prefs.setString('$_prefix${job.id}', jsonEncode(job.toJson()));
    final index = _safeGetStringList(prefs, _indexKey) ?? [];
    if (!index.contains(job.id)) {
      index.add(job.id);
      await prefs.setStringList(_indexKey, index);
    }
    AiAnalysisQueueBus.bump();
    return job;
  }

  Future<AiAnalysisJob> enqueueMonthSummary(
    DateTime month, {
    bool refresh = true,
    int? pipelineVersion,
    String? batchId,
    String? batchLabel,
  }) async {
    final target = DateTime(month.year, month.month);
    final targetPipelineVersion =
        pipelineVersion ?? DateTime.now().microsecondsSinceEpoch;
    final targetBatchId = batchId ??
        'period:${PeriodSummaryRepository.monthId(target)}:$targetPipelineVersion';
    final targetBatchLabel =
        batchLabel ?? '月度总结前置资料 ${_dateTimeLabel(DateTime.now())}';
    await _enqueueDiaryDependenciesForMonth(
      target,
      batchId: targetBatchId,
      batchLabel: targetBatchLabel,
      limit: null,
    );
    return _enqueuePeriodSummary(
      id: PeriodSummaryRepository.monthId(target),
      type: AiAnalysisJobType.monthSummary,
      refresh: refresh,
      targetId: PeriodSummaryRepository.monthId(target),
      pipelineVersion: targetPipelineVersion,
      batchId: targetBatchId,
      batchLabel: targetBatchLabel,
    );
  }

  Future<AiAnalysisJob> enqueueYearSummary(
    int year, {
    int? pipelineVersion,
    String? batchId,
    String? batchLabel,
    bool includeMonthSummaries = true,
  }) async {
    final targetPipelineVersion =
        pipelineVersion ?? DateTime.now().microsecondsSinceEpoch;
    final monthBatchId = batchId ?? 'period:$year';
    final monthBatchLabel =
        batchLabel ?? '年度总结前置月度总结 ${_dateTimeLabel(DateTime.now())}';
    if (includeMonthSummaries) {
      final dates = await _diaryRepository.listEntryDates();
      final ignored = await ignoredDiaryIds();
      final monthsWithEntries = dates.entries
          .where((row) => !ignored.contains(row.key))
          .map((row) => row.value)
          .map(DateTime.parse)
          .where((date) => date.year == year)
          .map((date) => date.month)
          .toSet()
          .toList()
        ..sort();
      for (final month in monthsWithEntries) {
        final date = DateTime(year, month);
        final monthId = PeriodSummaryRepository.monthId(date);
        final existing = await getJob(monthId);
        if ((existing == null ||
                existing.state == AiAnalysisJobState.completed) &&
            await _periodSummaryRepository.hasReusableSummary(monthId)) {
          continue;
        }
        await enqueueMonthSummary(
          date,
          refresh: false,
          pipelineVersion: targetPipelineVersion,
          batchId: monthBatchId,
          batchLabel: monthBatchLabel,
        );
      }
    }
    return _enqueuePeriodSummary(
      id: PeriodSummaryRepository.yearId(year),
      type: AiAnalysisJobType.yearSummary,
      refresh: true,
      targetId: PeriodSummaryRepository.yearId(year),
      pipelineVersion: targetPipelineVersion,
      batchId: monthBatchId,
      batchLabel: monthBatchLabel,
    );
  }

  Future<AiAnalysisJob> enqueueUserProfile({
    int? pipelineVersion,
    String? batchId,
    String? batchLabel,
  }) {
    return _enqueuePeriodSummary(
      id: userProfileJobId,
      type: AiAnalysisJobType.userProfile,
      targetId: 'ai-user-profile',
      pipelineVersion: pipelineVersion ?? DateTime.now().microsecondsSinceEpoch,
      batchId: batchId,
      batchLabel: batchLabel,
    );
  }

  Future<AiAnalysisJob> _enqueuePeriodSummary({
    bool refresh = false,
    required String id,
    required AiAnalysisJobType type,
    required String targetId,
    required int pipelineVersion,
    String? batchId,
    String? batchLabel,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final now = DateTime.now();
    final existing = await getJob(id);
    if (existing != null &&
        (existing.canRun || existing.state == AiAnalysisJobState.running)) {
      return existing;
    }
    if (refresh) await _periodSummaryRepository.deleteSummary(id);
    final job = AiAnalysisJob(
      id: id,
      entryId: targetId,
      type: type,
      targetId: targetId,
      pipelineVersion: pipelineVersion,
      state: AiAnalysisJobState.pending,
      currentStage: AiAnalysisStage.queued,
      createdAt: existing?.createdAt ?? now,
      updatedAt: now,
      batchId: batchId ?? existing?.batchId,
      batchLabel: batchLabel ?? existing?.batchLabel,
    );
    await prefs.setString('$_prefix${job.id}', jsonEncode(job.toJson()));
    final index = _safeGetStringList(prefs, _indexKey) ?? [];
    if (!index.contains(job.id)) {
      index.add(job.id);
      await prefs.setStringList(_indexKey, index);
    }
    AiAnalysisQueueBus.bump();
    return job;
  }

  Future<int> enqueueMissingPeriodDependencies({
    int? limit = 200,
    bool whilePaused = false,
  }) async {
    if (!whilePaused && await isPaused()) return 0;
    final jobs = await listJobs();
    final minimumGeneration =
        whilePaused ? DateTime.now().microsecondsSinceEpoch : 0;
    var enqueued = 0;
    for (final job in jobs) {
      if (limit != null && enqueued >= limit) break;
      if (!job.canRun) continue;
      if (job.type == AiAnalysisJobType.monthSummary) {
        final month = _monthFromId(job.targetId);
        if (month == null) continue;
        enqueued += await _enqueueDiaryDependenciesForMonth(
          month,
          batchId:
              job.batchId ?? 'period:${job.targetId}:${job.pipelineVersion}',
          batchLabel:
              job.batchLabel ?? '周期总结前置资料 ${_dateTimeLabel(DateTime.now())}',
          limit: limit == null ? null : limit - enqueued,
          minimumGeneration: minimumGeneration,
        );
        continue;
      }
      if (job.type == AiAnalysisJobType.yearSummary) {
        final year = _yearFromId(job.targetId);
        if (year == null) continue;
        final ignored = await ignoredDiaryIds(jobs: jobs);
        final months = (await _diaryRepository.listEntryDates())
            .entries
            .where((row) => !ignored.contains(row.key))
            .map((row) => row.value)
            .map(DateTime.parse)
            .where((date) => date.year == year)
            .map((date) => date.month)
            .toSet()
            .toList()
          ..sort();
        for (final monthIndex in months) {
          if (limit != null && enqueued >= limit) break;
          final month = DateTime(year, monthIndex);
          final monthId = PeriodSummaryRepository.monthId(month);
          final monthJob = await getJob(monthId);
          final monthSummary =
              await _periodSummaryRepository.getSummary(monthId);
          if (monthSummary != null ||
              (monthJob != null &&
                  monthJob.state != AiAnalysisJobState.completed)) {
            continue;
          }
          final entries = await _diaryRepository.listEntriesForMonth(month);
          if (!entries.any((entry) => entry.content.trim().isNotEmpty)) {
            continue;
          }
          final batchId =
              job.batchId ?? 'period:${job.targetId}:${job.pipelineVersion}';
          final batchLabel =
              job.batchLabel ?? '年度总结前置月度总结 ${_dateTimeLabel(DateTime.now())}';
          await _enqueuePeriodSummary(
            id: monthId,
            type: AiAnalysisJobType.monthSummary,
            targetId: monthId,
            pipelineVersion: job.pipelineVersion,
            batchId: batchId,
            batchLabel: batchLabel,
          );
          enqueued++;
          enqueued += await _enqueueDiaryDependenciesForMonth(
            month,
            batchId: batchId,
            batchLabel: batchLabel,
            limit: limit == null ? null : limit - enqueued,
            minimumGeneration: minimumGeneration,
          );
        }
      }
    }
    return enqueued;
  }

  Future<int> _enqueueDiaryDependenciesForMonth(
    DateTime month, {
    required String batchId,
    required String batchLabel,
    required int? limit,
    int minimumGeneration = 0,
  }) async {
    if (limit == 0) return 0;
    final entries = await _diaryRepository.listEntriesForMonth(month);
    final scoped = entries.where((entry) {
      return entry.date.year == month.year &&
          entry.date.month == month.month &&
          entry.content.trim().isNotEmpty;
    }).toList()
      ..sort((a, b) => a.date.compareTo(b.date));
    final missing = <DiaryEntry>[];
    for (final entry in scoped) {
      if (!await _entryNeedsDiaryJob(entry)) continue;
      missing.add(entry);
      if (limit != null && missing.length >= limit) break;
    }
    return (await enqueueEntries(missing,
            batchId: batchId,
            batchLabel: batchLabel,
            minimumGeneration: minimumGeneration))
        .length;
  }

  Future<bool> _entryNeedsDiaryJob(DiaryEntry entry) async {
    final existing = await getJob(entry.id);
    final summary = await _summaryRepository.getSummary(entry.id);
    final summaryReady = summary != null &&
        summary.entryUpdatedAt.isAtSameMomentAs(entry.updatedAt);
    if (summaryReady) return false;
    if (existing == null) return true;

    return existing.pipelineVersion != entry.updatedAt.microsecondsSinceEpoch ||
        existing.state == AiAnalysisJobState.completed;
  }

  Future<Set<String>> ignoredDiaryIds({List<AiAnalysisJob>? jobs}) async {
    final ignored = {
      for (final job in jobs ?? await listJobs())
        if (job.type == AiAnalysisJobType.diary && job.state == AiAnalysisJobState.ignored)
          job.entryId: job,
    };
    if (ignored.isEmpty) return {};
    return {
      for (final entry in await _diaryRepository.getEntriesByIds(ignored.keys))
        if (ignored[entry.id]!.isIgnoredFor(entry.updatedAt.microsecondsSinceEpoch)) entry.id,
    };
  }

  Future<void> saveJob(AiAnalysisJob job) async {
    final prefs = await SharedPreferences.getInstance();
    final previous = _jobFromPrefs(prefs, job.id);
    final raw = jsonEncode(job.toJson());
    await prefs.setString('$_prefix${job.id}', raw);
    final index = _safeGetStringList(prefs, _indexKey) ?? [];
    if (!index.contains(job.id)) {
      index.add(job.id);
      await prefs.setStringList(_indexKey, index);
    }
    _decodedJobs[job.id] = (raw: raw, job: job);
    final structureChanged = previous == null ||
        previous.state != job.state ||
        previous.canRun != job.canRun ||
        previous.type != job.type;
    if (structureChanged || previous.currentStage != job.currentStage) {
      AiAnalysisQueueBus.jobChanged(
        jobId: job.id,
        jobType: job.type.name,
        previousState: previous?.state.name,
        state: job.state.name,
        previousStage: previous?.currentStage.name,
        stage: job.currentStage.name,
        structureChanged: structureChanged,
      );
    }
  }

  Future<AiAnalysisJob?> getJob(String id) async {
    final prefs = await SharedPreferences.getInstance();
    final key = '$_prefix$id';
    final raw = _safeGetString(prefs, key);
    if (raw == null) return null;
    final cached = _decodedJobs[id];
    if (cached != null && cached.raw == raw) return cached.job;
    final job = _jobFromRaw(raw);
    if (job == null) {
      await prefs.remove(key);
    } else {
      _decodedJobs[id] = (raw: raw, job: job);
    }
    return job;
  }

  AiAnalysisJob? _jobFromPrefs(SharedPreferences prefs, String id) {
    final key = '$_prefix$id';
    final raw = _safeGetString(prefs, key);
    if (raw == null) return null;
    final cached = _decodedJobs[id];
    if (cached != null && cached.raw == raw) return cached.job;
    return _jobFromRaw(raw);
  }

  AiAnalysisJob? _jobFromRaw(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return null;
      }
      final job = AiAnalysisJob.fromJson(decoded);
      if (job.id.isEmpty) {
        return null;
      }
      return job;
    } on Object {
      return null;
    }
  }

  Future<void> deleteJob(String id) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('$_prefix$id');
    final index = _safeGetStringList(prefs, _indexKey) ?? [];
    index.remove(id);
    await prefs.setStringList(_indexKey, index);
    AiAnalysisQueueBus.bump();
  }

  Future<void> deleteJobs(Iterable<String> ids) async {
    final removed = ids.toSet();
    if (removed.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final index = _safeGetStringList(prefs, _indexKey) ?? [];
    index.removeWhere(removed.contains);
    await prefs
        .writeLocalAnalysisJobs({for (final id in removed) id: null}, index);
    AiAnalysisQueueBus.bump();
  }

  Future<void> replaceJobs(List<AiAnalysisJob> next) async {
    final prefs = await SharedPreferences.getInstance();
    final ids = next.map((job) => job.id).toSet();
    final previous = _safeGetStringList(prefs, _indexKey) ?? [];
    for (final job in next) {
      if (!await prefs.setString(
          '$_prefix${job.id}', jsonEncode(job.toJson()))) {
        throw StateError('无法保存重建后的队列任务');
      }
    }
    if (!await prefs.setStringList(_indexKey, ids.toList())) {
      throw StateError('无法保存重建后的队列索引');
    }
    for (final id in previous.where((id) => !ids.contains(id))) {
      await prefs.remove('$_prefix$id');
    }
    _decodedJobs.clear();
    AiAnalysisQueueBus.bump();
  }

  Future<List<AiAnalysisJob>> listJobs() => _listJobs();

  Future<List<AiAnalysisJob>> _listJobs({bool includeCompleted = true}) async {
    final prefs = await SharedPreferences.getInstance();
    final index = _safeGetStringList(prefs, _indexKey) ?? [];
    final jobs = <AiAnalysisJob>[];
    var inspectedJobs = 0;
    for (final id in index.toSet()) {
      if (++inspectedJobs % 16 == 0) {
        if (kIsWeb) {
          await UiWorkBudget.checkpoint();
        } else {
          await Future<void>.delayed(Duration.zero);
        }
      }
      final key = '$_prefix$id';
      final raw = _safeGetString(prefs, key);
      if (raw == null) continue;
      final cached = _decodedJobs[id];
      if (cached != null && cached.raw == raw) {
        jobs.add(cached.job);
        continue;
      }
      try {
        final decoded = kIsWeb && raw.length > 32768
            ? await decodeJsonInBackground(raw)
            : jsonDecode(raw);
        if (decoded is! Map<String, dynamic>) {
          await prefs.remove(key);
          continue;
        }
        final job = AiAnalysisJob.fromJson(decoded);
        if (job.id.isEmpty) {
          await prefs.remove(key);
          continue;
        }
        _decodedJobs[id] = (raw: raw, job: job);
        jobs.add(job);
      } on Object {
        await prefs.remove(key);
      }
    }
    final liveIds = jobs.map((job) => job.id).toSet();
    _decodedJobs.removeWhere((id, _) => !liveIds.contains(id));
    final repairedIndex = jobs.map((job) => job.id).toList();
    final storedIndex = prefs.get(_indexKey);
    if (storedIndex != null &&
        (storedIndex is! List ||
            storedIndex.length != repairedIndex.length ||
            Iterable<int>.generate(repairedIndex.length)
                .any((i) => storedIndex[i] != repairedIndex[i]))) {
      await prefs.setStringList(_indexKey, repairedIndex);
    }
    if (!includeCompleted) {
      jobs.removeWhere((job) => job.state == AiAnalysisJobState.completed);
    }
    jobs.sort((a, b) {
      if (a.canRun && b.canRun) {
        final byType = _typePriority(a.type).compareTo(_typePriority(b.type));
        if (byType != 0) return byType;
      }
      final byState =
          _statePriority(a.state).compareTo(_statePriority(b.state));
      if (byState != 0) return byState;
      final byType = _typePriority(a.type).compareTo(_typePriority(b.type));
      if (byType != 0) return byType;
      return a.createdAt.compareTo(b.createdAt);
    });
    return jobs;
  }

  Future<AiAnalysisQueueSnapshot> snapshot({bool liveDisplay = false}) async {
    final revision =
        (AiAnalysisQueueBus.version.value, DiaryChangeBus.version.value);
    final storedJobs = await listJobs();
    final entryJobs = await _orderedVisibleEntryJobs(storedJobs);
    final jobs = _jobsInDisplayOrder(storedJobs, entryJobs);
    // Display moves running jobs to the top. Dependencies still use the
    // chronological order calculated before that split.
    final orderedDiaries = entryJobs
        .where((job) => job.type == AiAnalysisJobType.diary)
        .toList(growable: false);
    final paused = await isPaused();
    final runningJob = jobs
        .where((job) => job.state == AiAnalysisJobState.running)
        .firstOrNull;
    final dependencyReasons = await (liveDisplay
        ? _liveDependencyReasons(jobs, orderedDiaries, revision)
        : _dependencyReasons(jobs, orderedDiaries: orderedDiaries));
    final currentJob = runningJob ??
        (paused
            ? null
            : jobs
                .where((job) =>
                    job.canRun && !dependencyReasons.containsKey(job.id))
                .firstOrNull);
    return _displaySnapshot(
      jobs: jobs,
      currentJob: currentJob,
      isPaused: paused,
      dependencyReasons: dependencyReasons,
      includeEstimate: !liveDisplay || runningJob == null,
    );
  }

  Future<Map<String, String>> _liveDependencyReasons(List<AiAnalysisJob> jobs,
      List<AiAnalysisJob> orderedDiaries, (int, int) revision) async {
    final cached = _liveDependencies;
    if (cached?.revision == revision && identical(cached?.repository, this)) {
      return cached!.reasons;
    }
    final reasons = _dependencyReasons(jobs, orderedDiaries: orderedDiaries);
    _liveDependencies =
        (revision: revision, repository: this, reasons: reasons);
    try {
      return await reasons;
    } catch (_) {
      if (identical(_liveDependencies?.reasons, reasons))
        _liveDependencies = null;
      rethrow;
    }
  }

  /// Lightweight view for the live queue page. Dependency diagnostics can
  /// scan every diary and summary, so they are reserved for the debug page.
  Future<AiAnalysisQueueSnapshot> snapshotForDisplay() async {
    final storedJobs = await listJobs();
    final jobs = _jobsInDisplayOrder(
        storedJobs, await _orderedVisibleEntryJobs(storedJobs));
    final paused = await isPaused();
    final currentJob = paused
        ? jobs
            .where((job) => job.state == AiAnalysisJobState.running)
            .firstOrNull
        : jobs
            .where(
                (job) => job.state == AiAnalysisJobState.running || job.canRun)
            .firstOrNull;
    return _displaySnapshot(
      jobs: jobs,
      currentJob: currentJob,
      isPaused: paused,
      dependencyReasons: const {},
    );
  }

  Future<AiAnalysisQueueSnapshot> _displaySnapshot({
    required List<AiAnalysisJob> jobs,
    AiAnalysisJob? currentJob,
    required bool isPaused,
    required Map<String, String> dependencyReasons,
    bool includeEstimate = true,
  }) async {
    Duration? estimate;
    if (includeEstimate &&
        kIsWeb &&
        jobs.any(
            (job) => job.canRun || job.state == AiAnalysisJobState.running)) {
      final prefs = await SharedPreferences.getInstance();
      final rawJobs = <String>[];
      for (final job in jobs) {
        final raw = _safeGetString(prefs, '$_prefix${job.id}');
        if (raw != null) rawJobs.add(raw);
      }
      final milliseconds =
          await runAiCpuTask({'operation': 'estimate', 'jobs': rawJobs})
              as int?;
      if (milliseconds != null) estimate = Duration(milliseconds: milliseconds);
    }
    return AiAnalysisQueueSnapshot(
        jobs: jobs,
        currentJob: currentJob,
        isPaused: isPaused,
        dependencyReasons: dependencyReasons,
        estimateComputed: kIsWeb,
        computedEstimate: estimate);
  }

  Future<AiAnalysisJob?> nextRunnableJob({
    Set<String> reservedIds = const {},
    Set<String> reservedEntryIds = const {},
    bool allowDiaryPreparation = true,
  }) async {
    if (await isPaused()) return null;
    final jobs = await _recoverInterruptedJobs(
      await _listJobs(includeCompleted: false),
      reservedIds: reservedIds,
    );
    final now = DateTime.now();
    final ready = jobs.where((job) =>
        job.canRun &&
        !reservedIds.contains(job.id) &&
        !reservedEntryIds.contains(job.entryId) &&
        (job.nextRetryAt == null || !job.nextRetryAt!.isAfter(now)));
    if (ready.isEmpty) return null;
    final orderedDiaries = await _orderedUnfinishedDiaries(jobs);
    final readyIds = ready.map((job) => job.id).toSet();
    final firstDiary = orderedDiaries.firstOrNull;
    if (firstDiary != null && readyIds.contains(firstDiary.id)) {
      return firstDiary;
    }
    if (allowDiaryPreparation) {
      final preparation = orderedDiaries
          .where((job) => readyIds.contains(job.id) && !job.hasDiaryPreparation)
          .firstOrNull;
      if (preparation != null) return preparation;
    }
    final dependencyReasons =
        await _dependencyReasons(jobs, orderedDiaries: orderedDiaries);
    final otherReady = ready
        .where((job) => job.type != AiAnalysisJobType.diary)
        .where((job) => !dependencyReasons.containsKey(job.id))
        .toList();
    if (otherReady.firstOrNull?.type == AiAnalysisJobType.embeddingRebuild) {
      return (await _orderedEntryJobs(otherReady
              .where((job) => job.type == AiAnalysisJobType.embeddingRebuild)
              .toList()))
          .firstOrNull;
    }
    return otherReady.firstOrNull;
  }

  Future<List<AiAnalysisJob>> _orderedUnfinishedDiaries(
      List<AiAnalysisJob> jobs) {
    return _orderedEntryJobs(jobs
        .where((job) =>
            job.type == AiAnalysisJobType.diary &&
            (job.canRun || job.state == AiAnalysisJobState.running))
        .toList());
  }

  Future<List<AiAnalysisJob>> _orderedVisibleEntryJobs(
      List<AiAnalysisJob> jobs) {
    return _orderedEntryJobs(jobs
        .where((job) =>
            (job.canRun || job.state == AiAnalysisJobState.running) &&
            (job.type == AiAnalysisJobType.diary ||
                job.type == AiAnalysisJobType.embeddingRebuild))
        .toList());
  }

  List<AiAnalysisJob> _jobsInDisplayOrder(
      List<AiAnalysisJob> jobs, List<AiAnalysisJob> entryJobs) {
    final entryIds = entryJobs.map((job) => job.id).toSet();
    return [
      ...entryJobs.where((job) => job.state == AiAnalysisJobState.running),
      ...jobs.where((job) =>
          job.state == AiAnalysisJobState.running &&
          !entryIds.contains(job.id)),
      ...entryJobs
          .where((job) => job.canRun && job.type == AiAnalysisJobType.diary),
      ...entryJobs.where((job) =>
          job.canRun && job.type == AiAnalysisJobType.embeddingRebuild),
      ...jobs.where((job) =>
          job.state != AiAnalysisJobState.running &&
          !entryIds.contains(job.id)),
    ];
  }

  Future<List<AiAnalysisJob>> _orderedEntryJobs(
      List<AiAnalysisJob> entries) async {
    if (entries.length < 2) return entries;
    final order = await _diaryRepository
        .entryOrder(entries.map((job) => job.entryId).toList(growable: false));
    return entries
      ..sort((a, b) {
        final left = order[a.entryId];
        final right = order[b.entryId];
        final day = (left?.day ?? '').compareTo(right?.day ?? '');
        return day != 0
            ? day
            : DiaryRepository.compareWithinDay(left?.createdAt ?? a.createdAt,
                a.entryId, right?.createdAt ?? b.createdAt, b.entryId);
      });
  }

  Future<int> concurrencyLimit() async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.get(_concurrencyKey);
    return value is int ? value.clamp(1, maxConcurrency) : defaultConcurrency;
  }

  Future<void> setConcurrencyLimit(int limit) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_concurrencyKey, limit.clamp(1, maxConcurrency));
    AiAnalysisQueueBus.bump();
  }

  Future<DateTime?> nextWakeAt({
    Set<String> reservedEntryIds = const {},
  }) async {
    if (await isPaused()) return null;
    final jobs = await _listJobs(includeCompleted: false);
    final scheduled =
        jobs.where((job) => job.canRun && job.nextRetryAt != null);
    final dependencies = scheduled.isEmpty
        ? const <String, String>{}
        : await _dependencyReasons(jobs);
    DateTime? earliest;
    for (final job in jobs) {
      if (reservedEntryIds.contains(job.entryId)) continue;
      final wakeAt = job.state == AiAnalysisJobState.running
          ? job.updatedAt.add(_staleAge(job))
          : job.canRun && !dependencies.containsKey(job.id)
              ? job.nextRetryAt
              : null;
      if (wakeAt != null && (earliest == null || wakeAt.isBefore(earliest))) {
        earliest = wakeAt;
      }
    }
    return earliest;
  }

  Future<bool> isPaused() async =>
      await pauseState() != AiQueuePauseState.active;

  Future<AiQueuePauseState> pauseState() async {
    final prefs = await SharedPreferences.getInstance();
    return switch (prefs.get(_pausedKey)) {
      true => AiQueuePauseState.manual,
      'aiUnavailable' => AiQueuePauseState.aiUnavailable,
      _ => AiQueuePauseState.active,
    };
  }

  Future<void> setPaused(bool paused) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_pausedKey, paused);
    AiAnalysisQueueBus.bump();
  }

  Future<void> pauseForUnavailableAi() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.get(_pausedKey) == true) return;
    await prefs.setString(_pausedKey, AiQueuePauseState.aiUnavailable.name);
    AiAnalysisQueueBus.bump();
  }

  Future<void> resumeAfterAiCheck() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.get(_pausedKey) == true) return;
    await retryFailedJobs(onlyAiFailures: true);
    if (prefs.get(_pausedKey) == AiQueuePauseState.aiUnavailable.name) {
      await prefs.setBool(_pausedKey, false);
      AiAnalysisQueueBus.bump();
    }
  }

  Future<int> retryFailedJobs({bool onlyAiFailures = false}) =>
      AiQueueStorage.run(() async {
        final prefs = await SharedPreferences.getInstance();
        final jobs = await listJobs();
        var count = 0;
        final now = DateTime.now();
        for (final job in jobs) {
          final scheduled =
              !onlyAiFailures && job.canRun && job.nextRetryAt != null;
          if (job.state != AiAnalysisJobState.failed && !scheduled) continue;
          if (onlyAiFailures && !job.retryWhenAiAvailable) continue;
          if (onlyAiFailures && prefs.get(_pausedKey) == true) break;
          final retried = job.copyWith(
            state: AiAnalysisJobState.incomplete,
            updatedAt: now,
            retryCount: scheduled ? job.retryCount : 0,
            idempotencyGeneration: scheduled
                ? job.idempotencyGeneration
                : job.idempotencyGeneration + 1,
            clearLastError: !scheduled,
            clearNextRetryAt: true,
            retryWhenAiAvailable: false,
            stageLogs: _appendStageLog(
              job.stageLogs,
              AiAnalysisStageLog(
                stage: job.currentStage,
                startedAt: now,
                message: onlyAiFailures
                    ? '检测到 AI 可用，重新排队'
                    : scheduled
                        ? '用户要求立即重试'
                        : '用户手动重试',
                inputSummary: 'entryId=${job.entryId}',
                outputSummary: 'state=${job.state.name} -> incomplete',
              ),
            ),
          );
          await prefs.setString(
              '$_prefix${job.id}', jsonEncode(retried.toJson()));
          count++;
        }
        if (count > 0) AiAnalysisQueueBus.bump();
        return count;
      });

  Future<AiAnalysisJob?> retryJob(String id) => AiQueueStorage.run(() async {
        final job = await getJob(id);
        if (job == null) return null;
        final scheduled = job.canRun && job.nextRetryAt != null;
        final ignored = job.state == AiAnalysisJobState.ignored;
        if (job.state != AiAnalysisJobState.failed && !scheduled && !ignored) return job;
        final now = DateTime.now();
        final retried = job.copyWith(
          state: AiAnalysisJobState.incomplete,
          updatedAt: now,
          retryCount: scheduled ? job.retryCount : 0,
          idempotencyGeneration:
              job.idempotencyGeneration + (scheduled ? 0 : 1),
          clearLastError: !scheduled,
          clearNextRetryAt: true,
          retryWhenAiAvailable: false,
          stageLogs: _appendStageLog(job.stageLogs, AiAnalysisStageLog(
            stage: job.currentStage,
            startedAt: now,
            message: ignored ? '取消忽略，重新加入整理' : '手动重试单条任务',
          )),
        );
        await saveJob(retried);
        if (ignored) await _reconcileDiaryPeriods(job.entryId, ignoring: false);
        return retried;
      });

  Future<AiAnalysisJob?> ignoreFailedDiary(String id) => AiQueueStorage.run(() async {
        final job = await getJob(id);
        if (job == null || job.type != AiAnalysisJobType.diary ||
            job.state != AiAnalysisJobState.failed) return null;
        final entry = await _diaryRepository.getEntryById(job.entryId);
        if (entry == null || job.pipelineVersion != entry.updatedAt.microsecondsSinceEpoch) return null;
        final now = DateTime.now();
        final ignored = job.copyWith(
          state: AiAnalysisJobState.ignored,
          updatedAt: now,
          clearNextRetryAt: true,
          retryWhenAiAvailable: false,
          stageLogs: _appendStageLog(job.stageLogs, AiAnalysisStageLog(
            stage: job.currentStage,
            startedAt: now,
            message: '已忽略本次日记整理',
          )),
        );
        await saveJob(ignored);
        await _reconcileDiaryPeriods(job.entryId, ignoring: true);
        return ignored;
      });

  Future<void> _reconcileDiaryPeriods(String entryId, {required bool ignoring}) async {
    final entry = await _diaryRepository.getEntryById(entryId);
    if (entry == null) return;
    final ignored = await ignoredDiaryIds();
    final yearEntries = await _diaryRepository.listEntriesForYear(entry.date.year);
    final included = yearEntries.where((entry) => entry.content.trim().isNotEmpty && !ignored.contains(entry.id));
    final month = PeriodSummaryRepository.monthId(entry.date);
    final year = PeriodSummaryRepository.yearId(entry.date.year);
    for (final (id, type, count) in [
      (month, AiAnalysisJobType.monthSummary, included.where((item) => item.date.month == entry.date.month).length),
      (year, AiAnalysisJobType.yearSummary, included.length),
    ]) {
      final summary = await _periodSummaryRepository.getSummary(id);
      final periodJob = await getJob(id);
      final coverageChanged = summary != null &&
          (summary.coveredEntryIds.isEmpty ||
              summary.coveredEntryIds.contains(entryId) == ignoring ||
              (ignoring && summary.passageSourceVersions.containsKey(entryId)));
      if (coverageChanged) {
        await _periodSummaryRepository.markEntriesChangedForPeriod(
          id: id, entryIds: [entryId], currentEntryCount: count,
        );
      }
      // A running attempt checks the input set at publish time. Pending jobs
      // already recalculate dependencies from the current diary versions.
      if (periodJob?.state == AiAnalysisJobState.running || periodJob?.canRun == true) continue;
      if (count > 0 && (coverageChanged || periodJob?.state == AiAnalysisJobState.failed)) {
        final now = DateTime.now();
        await _enqueuePeriodSummary(
          id: id, type: type, targetId: id,
          pipelineVersion: now.microsecondsSinceEpoch,
          batchId: 'diary-coverage:${now.microsecondsSinceEpoch}',
          batchLabel: '更新日记取材范围',
        );
      }
    }
  }

  Future<AiAnalysisJob?> cancelQueuedJob(String id) =>
      AiQueueStorage.run(() async {
        final job = await getJob(id);
        if (job == null || job.state == AiAnalysisJobState.completed ||
            job.state == AiAnalysisJobState.running || job.state == AiAnalysisJobState.ignored) return null;
        await deleteJob(id);
        return job;
      });

  bool _tracksVersion(AiAnalysisJob? job, DiaryEntry entry) =>
      job?.pipelineVersion == entry.updatedAt.microsecondsSinceEpoch &&
      (job!.canRun || job.state == AiAnalysisJobState.running ||
          job.state == AiAnalysisJobState.ignored);

  Future<void> markStaleRunningIncomplete() async {
    await _recoverInterruptedJobs(await listJobs(), reservedIds: const {});
  }

  Duration _staleAge(AiAnalysisJob job) =>
      job.type == AiAnalysisJobType.diary &&
              job.currentStage == AiAnalysisStage.generatingInsight
          ? _staleDiaryAnalysisAge
          : _staleRunningAge;

  Future<List<AiAnalysisJob>> _recoverInterruptedJobs(
    List<AiAnalysisJob> jobs, {
    required Set<String> reservedIds,
  }) async {
    final now = DateTime.now();
    final recovered = <String, AiAnalysisJob>{};
    for (final job in jobs) {
      if (job.state != AiAnalysisJobState.running ||
          reservedIds.contains(job.id)) continue;
      final staleAge = _staleAge(job);
      if (now.difference(job.updatedAt) < staleAge) continue;
      final interrupted = job.copyWith(
        state: AiAnalysisJobState.incomplete,
        updatedAt: now,
        nextRetryAt: now.add(const Duration(seconds: 5)),
        lastError: '上次任务中断，5 秒后自动恢复',
        stageLogs: _appendStageLog(
          job.stageLogs,
          AiAnalysisStageLog(
            stage: job.currentStage,
            startedAt: now,
            message: '检测到上次任务中断，自动恢复',
            inputSummary: 'entryId=${job.entryId}',
            outputSummary: 'state=running -> incomplete autoResume=true',
            error: '超过 ${staleAge.inMinutes} 分钟未更新',
            retryCount: job.retryCount,
          ),
        ),
      );
      await saveJob(interrupted);
      recovered[job.id] = interrupted;
    }
    if (recovered.isEmpty) return jobs;
    return [for (final job in jobs) recovered[job.id] ?? job];
  }

  List<AiAnalysisStageLog> _appendStageLog(
    List<AiAnalysisStageLog> logs,
    AiAnalysisStageLog log,
  ) {
    final next = [...logs, log];
    if (next.length <= 80) return next;
    return next.sublist(next.length - 80);
  }

  int _statePriority(AiAnalysisJobState state) {
    switch (state) {
      case AiAnalysisJobState.running:
        return 0;
      case AiAnalysisJobState.pending:
        return 1;
      case AiAnalysisJobState.incomplete:
        return 2;
      case AiAnalysisJobState.failed:
        return 3;
      case AiAnalysisJobState.completed:
        return 4;
      case AiAnalysisJobState.ignored:
        return 5;
    }
  }

  int _typePriority(AiAnalysisJobType type) {
    switch (type) {
      case AiAnalysisJobType.diary:
      case AiAnalysisJobType.embeddingRebuild:
        return 0;
      case AiAnalysisJobType.monthSummary:
        return 1;
      case AiAnalysisJobType.yearSummary:
        return 2;
      case AiAnalysisJobType.userProfile:
        return 3;
    }
  }

  Future<Map<String, String>> _dependencyReasons(List<AiAnalysisJob> jobs,
      {List<AiAnalysisJob>? orderedDiaries}) async {
    final periodJobs = jobs.where((job) =>
        (job.canRun || job.state == AiAnalysisJobState.running) &&
        (job.type == AiAnalysisJobType.monthSummary ||
            job.type == AiAnalysisJobType.yearSummary));
    final reasons = <String, String>{};
    final diaries = orderedDiaries ?? await _orderedUnfinishedDiaries(jobs);
    if (diaries.isNotEmpty) {
      for (final job in diaries
          .skip(1)
          .where((job) => job.canRun && job.hasDiaryPreparation)) {
        reasons[job.id] = '等待前面的日记完成分析和记忆更新';
      }
      for (final job in jobs.where(
          (job) => job.canRun && job.type == AiAnalysisJobType.userProfile)) {
        reasons[job.id] = '等待 ${diaries.length} 篇日记整理完成后更新画像';
      }
    }
    if (periodJobs.isEmpty) return reasons;
    final dates = await _diaryRepository.listEntryDates();
    final ignored = await ignoredDiaryIds(jobs: jobs);
    final monthJobs = <String, AiAnalysisJob>{
      for (final job
          in jobs.where((job) => job.type == AiAnalysisJobType.monthSummary))
        job.targetId: job,
    };
    final diaryJobs = <String, AiAnalysisJob>{
      for (final job
          in jobs.where((job) => job.type == AiAnalysisJobType.diary))
        job.entryId: job,
    };
    for (final job in periodJobs) {
      final previous = jobs
          .where((candidate) =>
              candidate.type == job.type &&
              candidate.targetId.compareTo(job.targetId) < 0 &&
              (candidate.canRun ||
                  candidate.state == AiAnalysisJobState.running))
          .firstOrNull;
      if (job.type == AiAnalysisJobType.monthSummary) {
        final month = _monthFromId(job.targetId);
        if (month == null) continue;
        var blockedEntries = 0;
        final failedEntries = <AiAnalysisJob>[];
        final monthEntries = await _diaryRepository.listEntriesForMonth(month);
        for (final entry in monthEntries) {
          if (entry.content.trim().isEmpty || ignored.contains(entry.id)) continue;
          final diaryJob = diaryJobs[entry.id];
          final waitingOnDiary = diaryJob?.canRun == true ||
              diaryJob?.state == AiAnalysisJobState.running ||
              diaryJob?.state == AiAnalysisJobState.failed;
          if (!waitingOnDiary) {
            final summary = await _summaryRepository.getSummary(entry.id);
            if (summary?.entryUpdatedAt.isAtSameMomentAs(entry.updatedAt) ==
                true) {
              continue;
            }
          }
          blockedEntries++;
          if (diaryJob?.state == AiAnalysisJobState.failed) {
            failedEntries.add(diaryJob!);
          }
        }
        if (blockedEntries > 0) {
          if (failedEntries.isNotEmpty) {
            final details = failedEntries.take(2).map((failedJob) {
              final error = failedJob.lastError?.trim();
              return '${failedJob.entryId}${error == null || error.isEmpty ? '' : ': $error'}';
            }).join('；');
            reasons[job.id] = '有 ${failedEntries.length} 篇日记整理失败，需先重试：$details';
          } else {
            reasons[job.id] = '等待 $blockedEntries 篇日记整理完成';
          }
        }
      } else if (job.type == AiAnalysisJobType.yearSummary) {
        final year = _yearFromId(job.targetId);
        if (year == null) continue;
        final monthIndexes = dates.entries
            .where((row) => !ignored.contains(row.key))
            .map((row) => row.value)
            .map(DateTime.parse)
            .where((date) => date.year == year)
            .map((date) => date.month)
            .toSet()
            .toList()
          ..sort();
        final blockedMonths = <DateTime>[];
        for (final monthIndex in monthIndexes) {
          final month = DateTime(year, monthIndex);
          final monthId = PeriodSummaryRepository.monthId(month);
          final monthJob = monthJobs[monthId];
          if (monthJob != null &&
              monthJob.state != AiAnalysisJobState.completed) {
            blockedMonths.add(month);
            continue;
          }
          final summary = await _periodSummaryRepository.getSummary(monthId);
          if (summary == null) {
            blockedMonths.add(month);
          }
        }
        if (blockedMonths.isNotEmpty) {
          final labels = blockedMonths
              .map((item) {
                return '${item.year}年${item.month}月';
              })
              .take(3)
              .toList(growable: false);
          reasons[job.id] =
              '等待 ${blockedMonths.length} 个月度总结完成${labels.isEmpty ? '' : '（${labels.join('、')}）'}';
        }
      }
      if (previous != null) {
        reasons.putIfAbsent(
            job.id,
            () => job.type == AiAnalysisJobType.monthSummary
                ? '等待更早的月度总结完成'
                : '等待更早的年度总结完成');
      }
    }
    return reasons;
  }

  DateTime? _monthFromId(String id) {
    if (!id.startsWith('month:')) return null;
    final value = id.substring('month:'.length);
    final parts = value.split('-');
    if (parts.length != 2) return null;
    final year = int.tryParse(parts[0]);
    final month = int.tryParse(parts[1]);
    if (year == null || month == null) return null;
    return DateTime(year, month);
  }

  int? _yearFromId(String id) {
    if (!id.startsWith('year:')) return null;
    return int.tryParse(id.substring('year:'.length));
  }

  String _dateTimeLabel(DateTime date) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${date.year}-${two(date.month)}-${two(date.day)} '
        '${two(date.hour)}:${two(date.minute)}';
  }

  String? _safeGetString(SharedPreferences prefs, String key) {
    try {
      final value = prefs.get(key);
      return value is String ? value : null;
    } on Object {
      return null;
    }
  }

  List<String>? _safeGetStringList(SharedPreferences prefs, String key) {
    try {
      final value = prefs.get(key);
      if (value is List<String>) return List<String>.from(value);
      if (value is List) return value.whereType<String>().toList();
      return null;
    } on Object {
      return null;
    }
  }
}
