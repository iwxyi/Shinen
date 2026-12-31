import '../../../data/repositories/diary_media_repository.dart';
import '../../../data/models/diary_attachment.dart';
import '../../../core/theme/life_scene.dart';
import 'dart:async';

import 'package:flutter/foundation.dart'
    show kIsWeb, ValueListenable, ValueNotifier;
import 'package:flutter/material.dart';
import '../../../core/theme/memory_cards.dart';
import 'diary_summaries.dart';
import '../../../core/theme/scene_paper.dart';
import '../../../core/theme/theme_engine.dart';
import '../../../app/theme_controller.dart';
import '../../../core/theme/today_template.dart';
import '../../../core/theme/mark_button.dart';
import '../../../core/theme/record_growth.dart';
import 'package:trace_stone/core/widgets/ai_queue_retry_countdown.dart';
import 'package:flutter/services.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/routing/app_routes.dart';
import '../../../core/widgets/simple_markdown_text.dart';
import 'diary_analysis_status_line.dart';
import 'diary_edit_page.dart';
import 'diary_preview_dialog.dart';
import '../../../data/models/narrative_proposal.dart';
import 'diary_surface_transition.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/animated_queue_progress.dart';
import '../../../data/models/ai_analysis_job.dart';
import '../../../data/models/diary_analysis_status.dart';
import '../../../data/models/diary_entry.dart';
import 'diary_color_picker.dart';
import '../../../data/utils/diary_queue_display.dart';
import '../../../data/models/diary_insight.dart';
import '../../../data/models/period_summary.dart';
import '../../../data/repositories/ai_analysis_queue_bus.dart';
import '../../../data/repositories/ai_analysis_queue_repository.dart';
import '../../../data/repositories/developer_settings_repository.dart';
import '../../../data/repositories/diary_change_bus.dart';
import '../../../data/repositories/diary_repository.dart';
import '../../../data/repositories/insight_repository.dart';
import '../../../data/repositories/entry_summary_repository.dart';
import '../../../data/repositories/memory_repository.dart';
import '../../../data/repositories/period_summary_repository.dart';
import '../../../data/services/ai_analysis_queue_runner.dart';
import '../../../data/services/ai_client_service.dart';
import '../../../data/services/location_weather_service.dart';

class TodayPage extends StatefulWidget {
  const TodayPage(
      {super.key, this.onDiarySaved, this.active = true, this.activity});

  final bool active;
  final ValueListenable<bool>? activity;

  final ValueChanged<DiaryEntry>? onDiarySaved;

  @override
  State<TodayPage> createState() => _TodayPageState();
}

// A panel may unmount while its request completes. Reuse the result on
// the first frame when it comes back, and discard it with the request.
class _PanelData<T> {
  _PanelData(Future<T> request) {
    future = request.then((result) {
      value = result;
      return result;
    });
  }
  late final Future<T> future;
  T? value;
}

class _TodayPageState extends State<TodayPage> {
  DateTime? _arrival;
  bool _routeCurrent = true;
  bool _entriesDirty = false;
  bool _queueDirty = false;

  bool get _visible =>
      (widget.activity?.value ?? widget.active) && _routeCurrent;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _routeCurrent = ModalRoute.isCurrentOf(context) ?? true;
    _flushRefresh();
    final now=DateTime.now();
    if(_visible&&themeController.startDay(now))_arrival=now;
  }

  void _flushRefresh() {
    if (!_visible) return;
    if (_entriesDirty) _refreshEntries();
    if (_queueDirty) _refreshQueue();
  }

  final repository = const DiaryRepository();
  final insightRepository = const InsightRepository();
  final queueRepository = const AiAnalysisQueueRepository();
  final periodSummaryRepository = const PeriodSummaryRepository();
  final queueRunner = const AiAnalysisQueueRunner();
  final locationWeatherService = const LocationWeatherService();
  late Future<Map<String, String>> _allDatesFuture =
      repository.listEntryDates();
  Timer? _markMidnight;
  void _scheduleMarkUpdate() {
    final now = DateTime.now();
    final next = DateTime(now.year, now.month, now.day + 1);
    _markMidnight = Timer(next.difference(now), () {
      if (!mounted) return;
      setState(() => _growth = _loadMark(_allDatesFuture));
      _scheduleMarkUpdate();
    });
  }

  final _markSession = MarkSession();
  late Future<MarkGrowth> _growth = _loadMark(_allDatesFuture);

  Future<MarkGrowth> _loadMark(Future<Map<String, String>> dates) async {
    final index = RecordIndex.snapshot(
        await dates.onError((_, __) => const <String, String>{}));
    if (index.entryCount == 0) return const MarkGrowth();
    // Limit metadata reads even if a user imports years of journals at once.
    final ids = index.months.reversed.expand((month) {
      final days = index.byMonth[month]!;
      return (days.keys.toList()..sort()).reversed.expand((d) => days[d]!);
    });
    try {
      return MarkGrowth.from(index, await repository.recentCreationTimes(ids));
    } on Exception {
      return MarkGrowth.from(index, const []);
    }
  }
  late Future<List<DiaryEntry>> _entriesFuture = _loadTodayEntries();
  late final _queueSnapshot = ValueNotifier<Future<AiAnalysisQueueSnapshot>>(
      queueRepository.snapshot(liveDisplay: true));
  Future<AiAnalysisQueueSnapshot> get _queueSnapshotFuture =>
      _queueSnapshot.value;
  set _queueSnapshotFuture(Future<AiAnalysisQueueSnapshot> future) =>
      _queueSnapshot.value = future;
  late Future<_PendingSummaryData> _pendingSummaryFuture =
      _loadPendingSummaryData();
  late _PanelData<_TodayProgressData> _progress = _PanelData(_loadTodayProgressData());
  late _PanelData<List<_TodayEchoItem>> _echoes = _PanelData(_loadTodayEchoes());
  late final _sceneWeather=_locationWeatherFuture.then((v)=>v.weather,onError:(_)=>'');
  late final Future<LocationWeather> _locationWeatherFuture =
      locationWeatherService.getCachedCurrent();
  late Future<bool> _developerModeFuture = _loadDeveloperMode();
  bool _isContinuingQueue = false;
  bool _isEnqueueingSummaries = false;
  String? _queueActionDebug;
  Timer? _queueRefreshTimer;
  bool _refreshPeriodSummaryForQueue = false;
  bool _refreshAnalysisForQueue = false;
  String? _summaryQueueState;
  String? _analysisEntryId;
  Future<_AnalysisData>? _analysisFuture;

  @override
  void initState() {
    super.initState();
    _scheduleMarkUpdate();
    widget.activity?.addListener(_flushRefresh);
    DiaryChangeBus.version.addListener(_refreshEntries);
    AiAnalysisQueueBus.version.addListener(_refreshQueue);
    AiAnalysisQueueBus.progressVersion.addListener(_refreshQueue);
    unawaited(_runQueuedAnalysis());
  }

  @override
  void dispose() {
    _markMidnight?.cancel();
    widget.activity?.removeListener(_flushRefresh);
    _queueRefreshTimer?.cancel();
    DiaryChangeBus.version.removeListener(_refreshEntries);
    AiAnalysisQueueBus.version.removeListener(_refreshQueue);
    AiAnalysisQueueBus.progressVersion.removeListener(_refreshQueue);
    _queueSnapshot.dispose();
    super.dispose();
  }

  void _refreshEntries() {
    if (!_visible) {
      _entriesDirty = true;
      return;
    }
    _entriesDirty = false;
    if (!mounted) return;
    setState(() {
      _analysisFuture = null;
      _developerModeFuture = _loadDeveloperMode();
      _allDatesFuture = repository.listEntryDates();
      _growth = _loadMark(_allDatesFuture);
      _summaryQueueState = null;
      _entriesFuture = _loadTodayEntries();
      _pendingSummaryFuture = _loadPendingSummaryData();
      _progress = _PanelData(_loadTodayProgressData());
      _echoes = _PanelData(_loadTodayEchoes());
    });
  }

  Future<List<DiaryEntry>> _loadTodayEntries() =>
      repository.getEntriesForDate(DateTime.now());

  Object? _lastCompletion;
  void _refreshQueue() {
    final change = AiAnalysisQueueBus.change.value;
    if(mounted&&_visible&&change?.jobType=='diary'&&change?.state=='completed'&&
        !identical(change,_lastCompletion)&&ModalRoute.of(context)?.isCurrent==true){
      _lastCompletion=change;
      LifePulse.show(context,LifeAction.analysis);
    }
    _refreshAnalysisForQueue = _refreshAnalysisForQueue ||
        change == null ||
        change.generic ||
        (change.jobId == _analysisEntryId &&
            (change.state == 'completed' || change.state == 'failed'));
    _refreshPeriodSummaryForQueue = _refreshPeriodSummaryForQueue ||
        change == null ||
        change.generic ||
        change.jobType == 'monthSummary' ||
        change.jobType == 'yearSummary' ||
        (change.jobType == 'diary' &&
            (change.state == 'completed' || change.state == 'failed'));
    if (kIsWeb) {
      _queueRefreshTimer ??= Timer(const Duration(milliseconds: 100), () {
        _queueRefreshTimer = null;
        _reloadQueue();
      });
      return;
    }
    _reloadQueue();
  }

  void _reloadQueue() {
    if (!mounted) return;
    if (!_visible) {
      _queueDirty = true;
      return;
    }
    _queueDirty = false;
    final snapshot = queueRepository.snapshot(liveDisplay: true);
    if (_refreshAnalysisForQueue) {
      _refreshAnalysisForQueue = false;
      _analysisFuture = null;
    }
    // Progress updates rebuild the queue card, not the whole Today page.
    _queueSnapshotFuture = snapshot;
    if (_refreshPeriodSummaryForQueue) {
      _refreshPeriodSummaryForQueue = false;
      unawaited(_refreshSummaryForQueue(snapshot));
    }
  }

  Future<void> _refreshSummaryForQueue(
    Future<AiAnalysisQueueSnapshot> request,
  ) async {
    final AiAnalysisQueueSnapshot snapshot;
    try {
      snapshot = await request;
    } catch (_) {
      return; // The queue card renders the snapshot error.
    }
    if (!mounted || !identical(request, _queueSnapshotFuture)) return;
    if (!_visible) {
      _queueDirty = true;
      return;
    }
    final states = [
      for (final job in snapshot.jobs)
        '${job.id}:${job.type.name}:${job.state.name}:${job.canRun}',
    ]..sort();
    final state = '${snapshot.isPaused}|${states.join('|')}';
    if (state == _summaryQueueState) return;
    setState(() {
      _summaryQueueState = state;
      _pendingSummaryFuture = _loadPendingSummaryData(snapshot: request);
    });
  }

  static Future<bool> _loadDeveloperMode() {
    return const DeveloperSettingsRepository().isDeveloperModeEnabled();
  }

  Future<void> _openEditor(BuildContext origin, [String? entryId]) async {
    final source = ModalRoute.of(context);
    final motion = DiarySurfaceMotion(() => origin,
        reduced: MediaQuery.disableAnimationsOf(origin));
    final entries =
        entryId == null ? const <DiaryEntry>[] : await _entriesFuture;
    final preferences = entryId == null ? await _progress.future : null;
    if (!mounted || source?.isCurrent == false) return;
    final result = await Navigator.of(context).pushNamed(
      AppRoutes.diaryEditPath(entryId),
      arguments: DiaryRouteArguments(
        motion: motion,
        reading: entryId == null
            ? null
            : DiaryReadingSequence(
                entryId,
                entries.reversed.map((entry) => entry.id).toList(),
                onEntryEdited: () {
                  if (mounted) unawaited(_runQueuedAnalysis());
                },
              ),
        focusTitle: preferences?.focusNewDiaryTitle ?? false,
      ),
    );
    if (!mounted) return;
    if (result is DiaryEntry) {
      LifePulse.show(context,LifeAction.saved);
      widget.onDiarySaved?.call(result);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_runQueuedAnalysis());
      });
    }
  }

  Future<void> _runQueuedAnalysis() async {
    try {
      await queueRunner.processUntilIdle();
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _queueActionDebug = '队列执行失败：$error';
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('整理已停止：$error')),
      );
    }
    if (!mounted) return;
    _refreshQueue();
  }

  Future<void> _retryQueue() async {
    if (_isContinuingQueue) return;
    setState(() => _isContinuingQueue = true);
    try {
      await const AiClientService().loadConfig();
      if (!mounted) return;
      await queueRepository.retryFailedJobs();
      await queueRunner.prepareToContinue();
      unawaited(_runQueuedAnalysis());
    } on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('无法重试整理：$error')),
      );
    } finally {
      if (mounted) setState(() => _isContinuingQueue = false);
    }
  }

  Future<void> _continueQueue() async {
    if (_isContinuingQueue) return;
    setState(() {
      _isContinuingQueue = true;
      _queueActionDebug = '继续按钮已触发，正在恢复队列...';
      _queueSnapshotFuture = queueRepository.snapshot(liveDisplay: true);
    });
    try {
      await const AiClientService().loadConfig();
      if (!mounted) return;
      await queueRunner.prepareToContinue();
      if (!mounted) return;
      setState(() {
        _queueActionDebug = '队列已恢复，正在后台整理';
      });
      // Button activity ends when the command is accepted, not when the
      // entire queue finishes. Pause and resume remain available meanwhile.
      unawaited(_runQueuedAnalysis());
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _queueActionDebug = '继续失败：$error';
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('继续整理失败：$error')),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isContinuingQueue = false;
          _queueSnapshotFuture = queueRepository.snapshot(liveDisplay: true);
        });
      }
    }
  }

  Future<void> _toggleQueuePaused(bool paused) async {
    await queueRepository.setPaused(paused);
    if (!paused) {
      await _runQueuedAnalysis();
      return;
    }
    _refreshQueue();
  }

  Future<_AnalysisData> _loadAnalysisData(DiaryEntry entry) async {
    final status = await insightRepository.getStatus(entry.id);
    final insight = await insightRepository.getInsight(entry.id);
    final summary = await const EntrySummaryRepository().getSummary(entry.id);
    final proposal = summary?.dayProposal;
    final verified = await const EntrySummaryRepository()
        .verifyDayNarrative(summary, entry, diaries: repository);
    final replaced = verified &&
        (await const MemoryRepository()
                .threads(diaries: repository)
                .proposalsWithReplacedEvidence([proposal!],
                    asOf: DateTime.now()))
            .isNotEmpty;
    return _AnalysisData(
      status: status,
      insight: insight,
      proposal: verified && !replaced ? proposal : null,
      relatedEntries: proposal != null && (!verified || replaced)
          ? const []
          : await RelatedDiaryList.load(insight, repository,
              referencedIds:
                  proposal?.sources.map((item) => item.entryId) ?? const [],
              currentId: entry.id),
      text: verified && !replaced
          ? summary!.dayAnalysisText
          : proposal != null
              ? '原文有变化，分析待复核。'
              : insight?.reflection.trim() ?? '',
    );
  }

  Future<_PendingSummaryData> _loadPendingSummaryData({
    Future<AiAnalysisQueueSnapshot>? snapshot,
  }) async {
    final entries = await _allDatesFuture;
    if (entries.isEmpty) return const _PendingSummaryData.empty();

    final summaries = {
      for (final summary in await periodSummaryRepository.listSummaries())
        summary.id: summary,
    };
    final statuses = {
      for (final status in await periodSummaryRepository.listStatuses())
        status.id: status,
    };
    final queue = await snapshot;
    final jobs = {
      for (final job in queue?.jobs ?? await queueRepository.listJobs())
        job.id: job,
    };
    final ignored =
        await queueRepository.ignoredDiaryIds(jobs: jobs.values.toList());
    final months = <String, _PeriodScope>{};
    final years = <String, _PeriodScope>{};
    for (final item in entries.entries) {
      if (ignored.contains(item.key)) continue;
      final date = DateTime.parse(item.value);
      final monthId = PeriodSummaryRepository.monthId(date);
      months
          .putIfAbsent(
            monthId,
            () => _PeriodScope.month(DateTime(date.year, date.month)),
          )
          .entryIds
          .add(item.key);
      final yearId = PeriodSummaryRepository.yearId(date.year);
      years
          .putIfAbsent(yearId, () => _PeriodScope.year(date.year))
          .entryIds
          .add(item.key);
    }

    final actions = <_PeriodSummaryAction>[];
    String? activityLabel;
    final paused = queue?.isPaused ?? await queueRepository.isPaused();
    void collect(_PeriodScope scope) {
      final summary = summaries[scope.id];
      final status = statuses[scope.id];
      final job = jobs[scope.id];
      if (job?.type == scope.jobType) {
        if (job?.state == AiAnalysisJobState.running) {
          activityLabel = '正在总结';
        } else if (job?.canRun == true) {
          activityLabel ??= paused ? '总结已暂停' : '等待总结';
        }
      }
      final hasActiveJob = job != null &&
          job.state != AiAnalysisJobState.completed &&
          job.type == scope.jobType;
      if (summary == null) {
        actions.add(_PeriodSummaryAction(
          scope: scope,
          kind: _PeriodSummaryActionKind.create,
          entryIds: scope.entryIds,
        ));
        return;
      }
      if (status?.needsUpdate ?? false) {
        final changedIds = status!.changedEntryIds
            .where(scope.entryIds.contains)
            .toSet()
            .toList();
        actions.add(_PeriodSummaryAction(
          scope: scope,
          kind: _PeriodSummaryActionKind.update,
          entryIds: changedIds.isEmpty ? scope.entryIds : changedIds,
        ));
        return;
      }
      if (hasActiveJob) {
        actions.add(_PeriodSummaryAction(
          scope: scope,
          kind: _PeriodSummaryActionKind.update,
          entryIds: scope.entryIds,
        ));
      }
    }

    for (final scope in months.values) {
      collect(scope);
    }
    for (final scope in years.values) {
      collect(scope);
    }
    return _PendingSummaryData(actions, activityLabel: activityLabel);
  }

  Future<_TodayProgressData> _loadTodayProgressData() async {
    final now = DateTime.now();
    final dates = await _allDatesFuture;
    final monthEntries = <DateTime>[];
    final yearEntries = <DateTime>[];
    var newestDay = '';
    for (final day in dates.values) {
      if (day.compareTo(newestDay) > 0) newestDay = day;
      if (!day.startsWith('${now.year}-')) continue;
      final date = DateTime.parse(day);
      yearEntries.add(date);
      if (date.month == now.month) monthEntries.add(date);
    }
    DiaryEntry? latestEntry;
    if (newestDay.isNotEmpty) {
      final entries = newestDay == DiaryEntry.dateKey(now)
          ? await _entriesFuture
          : await repository.getEntriesForDate(DateTime.parse(newestDay));
      for (final entry in entries) {
        if (latestEntry == null ||
            DiaryRepository.compareWithinDay(entry.createdAt, entry.id,
                    latestEntry.createdAt, latestEntry.id) >
                0) {
          latestEntry = entry;
        }
      }
    }
    final monthStart = DateTime(now.year, now.month);
    final yearStart = DateTime(now.year);
    return _TodayProgressData(
      focusNewDiaryTitle: latestEntry?.title?.trim().isNotEmpty ?? false,
      now: now,
      monthEntryCount: monthEntries.length,
      monthRecordedDays: monthEntries.map(DiaryEntry.dateKey).toSet().length,
      monthDiaryMarkers: _recordedDayMarkers(
          monthEntries, monthStart, DateTime(now.year, now.month + 1, 0).day),
      yearEntryCount: yearEntries.length,
      yearRecordedDays: yearEntries.map(DiaryEntry.dateKey).toSet().length,
      yearDiaryMarkers: _recordedDayMarkers(
        yearEntries,
        yearStart,
        DateTime(now.year + 1).difference(yearStart).inDays,
      ),
    );
  }

  List<double> _recordedDayMarkers(
    Iterable<DateTime> entries,
    DateTime periodStart,
    int totalDays,
  ) {
    final offsets = entries
        .map((date) => date.difference(periodStart).inDays)
        .where((offset) => offset >= 0 && offset < totalDays)
        .toSet()
        .toList()
      ..sort();
    return offsets
        .map((offset) => (offset + 0.5) / totalDays)
        .toList(growable: false);
  }

  Future<List<_TodayEchoItem>> _loadTodayEchoes() async {
    final now = DateTime.now();
    final todayKey = DiaryEntry.dateKey(now);
    final dates = await _allDatesFuture;
    final candidates = dates.entries.where((item) {
      final date = DateTime.parse(item.value);
      return item.value != todayKey &&
          date.year < now.year &&
          _monthDayOffset(date, now).abs() <= 3;
    }).toList()
      ..sort((a, b) {
        final first = DateTime.parse(a.value);
        final second = DateTime.parse(b.value);
        final offset = _monthDayOffset(first, now)
            .abs()
            .compareTo(_monthDayOffset(second, now).abs());
        return offset == 0 ? second.compareTo(first) : offset;
      });
    final entries = (await Future.wait(candidates
            .take(2)
            .map((item) => repository.getEntryById(item.key))))
        .whereType<DiaryEntry>();
    final echoes = <_TodayEchoItem>[];
    for (final entry in entries) {
      final yearDistance = now.year - entry.date.year;
      if (yearDistance <= 0) continue;
      final offset = _monthDayOffset(entry.date, now);
      if (offset.abs() > 3) continue;
      echoes.add(_TodayEchoItem(
        entry: entry,
        dayOffset: offset,
        yearDistance: yearDistance,
      ));
    }
    echoes.sort((a, b) {
      final byOffset = a.dayOffset.abs().compareTo(b.dayOffset.abs());
      if (byOffset != 0) return byOffset;
      return a.yearDistance.compareTo(b.yearDistance);
    });
    return echoes.take(2).toList(growable: false);
  }

  int _monthDayOffset(DateTime entryDate, DateTime now) {
    final anchor = DateTime(now.year, entryDate.month, entryDate.day);
    return anchor.difference(DateTime(now.year, now.month, now.day)).inDays;
  }

  Future<void> _summarizeNow(_PendingSummaryData data) async {
    if (_isEnqueueingSummaries || !data.hasWork || data.activityLabel != null) {
      return;
    }
    setState(() {
      _isEnqueueingSummaries = true;
    });
    try {
      final version = DateTime.now().microsecondsSinceEpoch;
      final monthActions = data.actions
          .where((action) => action.scope.type == PeriodSummaryType.month)
          .toList()
        ..sort((a, b) => a.scope.start.compareTo(b.scope.start));
      final yearActions = data.actions
          .where((action) => action.scope.type == PeriodSummaryType.year)
          .toList()
        ..sort((a, b) => a.scope.start.compareTo(b.scope.start));
      for (final action in monthActions) {
        await queueRepository.enqueueMonthSummary(
          action.scope.start,
          pipelineVersion: version,
        );
      }
      for (final action in yearActions) {
        await queueRepository.enqueueYearSummary(
          action.scope.start.year,
          pipelineVersion: version,
          includeMonthSummaries: false,
        );
      }
      await queueRunner.prepareToContinue();
      if (mounted) {
        final updated = await _loadPendingSummaryData();
        if (mounted) {
          setState(() {
            _pendingSummaryFuture = Future.value(updated);
          });
        }
      }
      unawaited(_runQueuedAnalysis());
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已加入总结队列：${data.periodCountLabel}')),
      );
    } on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('加入总结队列失败：$error')),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isEnqueueingSummaries = false;
          _queueSnapshotFuture = queueRepository.snapshot(liveDisplay: true);
          _pendingSummaryFuture = _loadPendingSummaryData();
        });
      }
    }
  }

  Widget _buildQueueCard(DiaryEntry? entry) {
    return ValueListenableBuilder<Future<AiAnalysisQueueSnapshot>>(
      valueListenable: _queueSnapshot,
      builder: (context, future, _) => FutureBuilder<AiAnalysisQueueSnapshot>(
        future: future,
        builder: (context, snapshot) {
          final queue = snapshot.data;
          if (queue == null || !queue.hasVisibleWork) {
            return entry == null
                ? const SizedBox.shrink()
                : _buildAnalysisCard(entry);
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FutureBuilder<bool>(
                future: _developerModeFuture,
                builder: (context, developerSnapshot) => _AiQueueCard(
                  snapshot: queue,
                  isContinuing: _isContinuingQueue,
                  developerMode: developerSnapshot.data ?? false,
                  actionDebug: _queueActionDebug,
                  onContinue: _continueQueue,
                  onRetry: _retryQueue,
                  onPauseChanged: _toggleQueuePaused,
                ),
              ),
              const SizedBox(height: 16),
              if (entry != null) _buildAnalysisCard(entry, resultOnly: true),
            ],
          );
        },
      ),
    );
  }

  Widget _buildPendingSummaryCard() {
    return FutureBuilder<_PendingSummaryData>(
      future: _pendingSummaryFuture,
      builder: (context, snapshot) {
        final data = snapshot.data;
        if (data == null || !data.hasWork) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: _PendingSummaryCard(
            data: data,
            isWorking: _isEnqueueingSummaries,
            onPressed: () => _summarizeNow(data),
          ),
        );
      },
    );
  }

  Widget _buildProgressCard() {
    return FutureBuilder<_TodayProgressData>(
      future: _progress.future,
      initialData: _progress.value,
      builder: (context, snapshot) {
        final data = snapshot.data;
        if (data == null) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: _TodayProgressCard(data: data),
        );
      },
    );
  }

  Widget _buildEchoCard() {
    return FutureBuilder<List<_TodayEchoItem>>(
      future: _echoes.future,
      initialData: _echoes.value,
      builder: (context, snapshot) {
        final items = snapshot.data ?? const <_TodayEchoItem>[];
        if (items.isEmpty) {
          final layout = ThemeLayout.of(context).today;
          if(const {TodayLayout.soft,TodayLayout.neon,TodayLayout.mini,TodayLayout.issue,TodayLayout.cabinet,TodayLayout.retro,TodayLayout.board}.contains(layout)){
            return Padding(padding:const EdgeInsets.symmetric(vertical:20),child:Text(
              snapshot.hasError?'暂时无法加载回忆':snapshot.hasData?'今天还没有往日回忆':'正在读取回忆…',
              textAlign:TextAlign.center));
          }
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: _TodayEchoCard(items: items),
        );
      },
    );
  }

  Widget _buildAnalysisCard(DiaryEntry entry, {bool resultOnly = false}) {
    if (_analysisEntryId != entry.id) {
      _analysisEntryId = entry.id;
      _analysisFuture = null;
    }
    return FutureBuilder<_AnalysisData>(
      key: ValueKey(entry.id),
      future: _analysisFuture ??= _loadAnalysisData(entry),
      builder: (context, snapshot) {
        if (resultOnly) {
          final status = snapshot.data?.status;
          if (status?.state != DiaryAnalysisState.failed &&
              status?.state != DiaryAnalysisState.incomplete &&
              (snapshot.data?.insight == null ||
                  status?.state == DiaryAnalysisState.analyzing ||
                  status?.state == DiaryAnalysisState.queued)) {
            return const SizedBox.shrink();
          }
        }
        return _TodayAnalysisCard(
          entry: entry,
          data: snapshot.data,
          developerModeFuture: _developerModeFuture,
        );
      },
    );
  }

  @override
  void didUpdateWidget(covariant TodayPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activity != widget.activity) {
      oldWidget.activity?.removeListener(_flushRefresh);
      widget.activity?.addListener(_flushRefresh);
    }
    _flushRefresh();
    if (oldWidget.key != widget.key) {
      unawaited(_runQueuedAnalysis());
    }
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: ThemeLayout.of(context).today == TodayLayout.feed
              ? AppConstants.diaryPageMaxWidth
              : 1120,
        ),
        child: LifeArrival(day:_arrival,child:_buildToday()),
      ),
    );
  }

  Widget? _cover(DiaryEntry entry){
    final file=entry.attachments.where((a)=>a.type==DiaryAttachmentType.image).firstOrNull;
    return file==null?null:_LocalCover(key:ValueKey((entry.id,file.id,file.relativePath)),file:file);
  }

  Widget _buildToday() {
    return FutureBuilder<List<DiaryEntry>>(
      future: _entriesFuture,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Scaffold(
            appBar: AppBar(
              toolbarHeight: SceneDate.toolbarHeight(context),
              flexibleSpace:
                  const ScenePaper(header: true, child: SizedBox.expand()),
              titleSpacing: Theme.of(context).shinenColors.scene.inset,
              title: _TodayTitle(
                date: DateTime.now(),
                locationWeatherFuture: _locationWeatherFuture,
              ),
            ),
            body: Center(
              child: FilledButton.icon(
                onPressed: _refreshEntries,
                icon: const Icon(Icons.refresh),
                label: const Text('加载日记失败，点击重试'),
              ),
            ),
          );
        }
        final entries = snapshot.data ?? [];
        final latestEntry = entries.isEmpty ? null : entries.first;

        final data = TodayModules(
          mark: MarkButton(session: _markSession, growth: _growth),
          desk:ThemeLayout.of(context).desk,saveDesk:themeController.saveDesk,
          dates:_allDatesFuture,weather:_sceneWeather,
          openMemory:(id,origin) async {
            final dates=await _allDatesFuture;
            if(!dates.containsKey(id))return;
            final ids=await repository.chronologicalIds(dates);
            if(!mounted||!origin.mounted||ModalRoute.of(origin)?.isCurrent==false)return;
            Navigator.of(context).pushNamed(AppRoutes.diaryEditPath(id),arguments: DiaryRouteArguments(
              reading:DiaryReadingSequence(id,ids),
              motion:DiarySurfaceMotion(()=>origin,reduced:MediaQuery.disableAnimationsOf(origin))));
          },
          date: _TodayTitle(
              date: DateTime.now(),
              locationWeatherFuture: _locationWeatherFuture),
          loading: snapshot.connectionState != ConnectionState.done,
          stories: [
            for (final entry in entries)
              TodayStory(
                id: entry.id,
                title: entry.title,
                excerpt: entry.bodyPreview,
                photo:entry==latestEntry?_cover(entry):null,
                color: diaryBackground(context, entry.backgroundColor),
                open: (card) => _openEditor(card, entry.id),
              )
          ],
          write: _openEditor,
          search: () => Navigator.of(context).pushNamed(AppRoutes.search),
          queue: _buildQueueCard(latestEntry),
          progress: _buildProgressCard(),
          summary: _buildPendingSummaryCard(),
          memories: _buildEchoCard(),
        );
        return MemorySource(load: loadDiarySummaries, snapshot: _allDatesFuture, child: TodayTemplate(data));
      },
    );
  }
}

class _AnalysisData {
  const _AnalysisData(
      {required this.status,
      required this.insight,
      required this.text,
      this.proposal,
      required this.relatedEntries});

  final DiaryAnalysisStatus? status;
  final DiaryInsight? insight;
  final String text;
  final NarrativeProposal? proposal;
  final List<DiaryEntry> relatedEntries;
}

class _PendingSummaryData {
  const _PendingSummaryData(this.actions, {this.activityLabel});

  const _PendingSummaryData.empty()
      : actions = const [],
        activityLabel = null;

  final List<_PeriodSummaryAction> actions;
  final String? activityLabel;

  bool get hasWork => actions.isNotEmpty;

  bool get hasCreate =>
      actions.any((action) => action.kind == _PeriodSummaryActionKind.create);

  int get pendingEntryCount {
    final ids = <String>{};
    for (final action in actions) {
      ids.addAll(action.entryIds);
    }
    return ids.length;
  }

  int get monthCount => actions
      .where((action) => action.scope.type == PeriodSummaryType.month)
      .map((action) => action.scope.id)
      .toSet()
      .length;

  int get yearCount => actions
      .where((action) => action.scope.type == PeriodSummaryType.year)
      .map((action) => action.scope.id)
      .toSet()
      .length;

  String get actionLabel => hasCreate ? '立即总结' : '立即更新总结';

  String get title {
    final count = pendingEntryCount;
    if (hasCreate) return '$count 篇日记待总结';
    return '$count 篇日记待更新总结';
  }

  String get periodCountLabel {
    final parts = [
      if (monthCount > 0) '$monthCount 个月',
      if (yearCount > 0) '$yearCount 年',
    ];
    return parts.isEmpty ? '暂无周期' : parts.join(' · ');
  }
}

enum _PeriodSummaryActionKind { create, update }

class _PeriodSummaryAction {
  const _PeriodSummaryAction({
    required this.scope,
    required this.kind,
    required this.entryIds,
  });

  final _PeriodScope scope;
  final _PeriodSummaryActionKind kind;
  final Iterable<String> entryIds;
}

class _PeriodScope {
  _PeriodScope.month(this.start)
      : type = PeriodSummaryType.month,
        id = PeriodSummaryRepository.monthId(start);

  _PeriodScope.year(int year)
      : type = PeriodSummaryType.year,
        start = DateTime(year),
        id = PeriodSummaryRepository.yearId(year);

  final PeriodSummaryType type;
  final DateTime start;
  final String id;
  final Set<String> entryIds = {};

  AiAnalysisJobType get jobType => type == PeriodSummaryType.month
      ? AiAnalysisJobType.monthSummary
      : AiAnalysisJobType.yearSummary;
}

class _PendingSummaryCard extends StatelessWidget {
  const _PendingSummaryCard({
    required this.data,
    required this.isWorking,
    required this.onPressed,
  });

  final _PendingSummaryData data;
  final bool isWorking;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return TodayCard(
      child: Row(
        children: [
          Icon(Icons.auto_stories_outlined, color: theme.colorScheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(data.title,
                    style: const TextStyle(
                        fontSize: 18, fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                Text(data.periodCountLabel, style: theme.textTheme.bodySmall),
              ],
            ),
          ),
          const SizedBox(width: 10),
          FilledButton.tonal(
            onPressed:
                isWorking || data.activityLabel != null ? null : onPressed,
            child: isWorking
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(data.activityLabel ?? data.actionLabel),
          ),
        ],
      ),
    );
  }
}

class _TodayProgressData {
  const _TodayProgressData({
    required this.focusNewDiaryTitle,
    required this.now,
    required this.monthEntryCount,
    required this.monthRecordedDays,
    required this.monthDiaryMarkers,
    required this.yearEntryCount,
    required this.yearRecordedDays,
    required this.yearDiaryMarkers,
  });

  final DateTime now;
  final bool focusNewDiaryTitle;
  final int monthEntryCount;
  final int monthRecordedDays;
  final List<double> monthDiaryMarkers;
  final int yearEntryCount;
  final int yearRecordedDays;
  final List<double> yearDiaryMarkers;

  int get daysInMonth => DateTime(now.year, now.month + 1, 0).day;

  int get dayOfYear => now.difference(DateTime(now.year)).inDays + 1;

  int get daysInYear =>
      DateTime(now.year + 1).difference(DateTime(now.year)).inDays;

  double get monthProgress => (now.day / daysInMonth).clamp(0.0, 1.0);

  double get yearProgress => (dayOfYear / daysInYear).clamp(0.0, 1.0);

  List<double> get monthWeekMarkers => List<int>.generate(
        daysInMonth - 1,
        (index) => index + 2,
        growable: false,
      )
          .where((day) =>
              DateTime(now.year, now.month, day).weekday == DateTime.monday)
          // A divider at the start of Monday separates the prior Sunday.
          .map((day) => (day - 1) / daysInMonth)
          .toList(growable: false);

  List<double> get yearMonthMarkers {
    final yearStart = DateTime(now.year);
    return List<double>.generate(
      11,
      (index) =>
          DateTime(now.year, index + 2).difference(yearStart).inDays /
          daysInYear,
      growable: false,
    );
  }
}

class _TodayProgressCard extends StatelessWidget {
  const _TodayProgressCard({required this.data});

  final _TodayProgressData data;

  @override
  Widget build(BuildContext context) {
    return TodayCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('时光刻度',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          const SizedBox(height: 14),
          _ProgressLine(
            label: '本月',
            progress: data.monthProgress,
            percent: '${(data.monthProgress * 100).round()}%',
            meta: '${data.monthRecordedDays} 天 · ${data.monthEntryCount} 篇',
            markers: data.monthWeekMarkers,
            diaryMarkers: data.monthDiaryMarkers,
          ),
          const SizedBox(height: 14),
          _ProgressLine(
            label: '今年',
            progress: data.yearProgress,
            percent: '${(data.yearProgress * 100).round()}%',
            meta: '${data.yearRecordedDays} 天 · ${data.yearEntryCount} 篇',
            markers: data.yearMonthMarkers,
            diaryMarkers: data.yearDiaryMarkers,
          ),
        ],
      ),
    );
  }
}

class _ProgressLine extends StatelessWidget {
  const _ProgressLine({
    required this.label,
    required this.progress,
    required this.percent,
    required this.meta,
    required this.markers,
    required this.diaryMarkers,
  });

  final String label;
  final double progress;
  final String percent;
  final String meta;
  final List<double> markers;
  final List<double> diaryMarkers;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            SizedBox(
              width: 44,
              child: Text(label, style: theme.textTheme.bodyMedium),
            ),
            Expanded(
              child: Text(meta, style: theme.textTheme.bodySmall),
            ),
            Text(percent, style: theme.textTheme.bodySmall),
          ],
        ),
        const SizedBox(height: 8),
        _SegmentedProgressBar(
          progress: progress,
          markers: markers,
          diaryMarkers: diaryMarkers,
        ),
      ],
    );
  }
}

class _SegmentedProgressBar extends StatelessWidget {
  const _SegmentedProgressBar({
    required this.progress,
    required this.markers,
    required this.diaryMarkers,
  });

  final double progress;
  final List<double> markers;
  final List<double> diaryMarkers;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 5,
      child: LayoutBuilder(
        builder: (context, constraints) {
          return Stack(
            fit: StackFit.expand,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(value: progress, minHeight: 5),
              ),
              IgnorePointer(
                child: Stack(
                  children: [
                    for (final marker in markers)
                      Positioned(
                        left: (constraints.maxWidth * marker - 0.5)
                            .clamp(0.0, constraints.maxWidth - 1),
                        top: 0,
                        bottom: 0,
                        child: Container(width: 1, color: colorScheme.surface),
                      ),
                    for (final marker in diaryMarkers)
                      Positioned(
                        left: (constraints.maxWidth * marker - 2.5)
                            .clamp(0.0, constraints.maxWidth - 5),
                        top: 0,
                        child: Container(
                          width: 5,
                          height: 5,
                          decoration: BoxDecoration(
                            color: colorScheme.surface,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: colorScheme.primary,
                              width: 1,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _TodayEchoItem {
  const _TodayEchoItem({
    required this.entry,
    required this.dayOffset,
    required this.yearDistance,
  });

  final DiaryEntry entry;
  final int dayOffset;
  final int yearDistance;

  String get label {
    final dayText = dayOffset == 0
        ? '今日'
        : dayOffset > 0
            ? '后 $dayOffset 天'
            : '前 ${dayOffset.abs()} 天';
    return '$yearDistance 年前$dayText';
  }
}

class _TodayEchoCard extends StatelessWidget {
  const _TodayEchoCard({required this.items});

  final List<_TodayEchoItem> items;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return TodayCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('今日回声',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          const SizedBox(height: 10),
          for (var index = 0; index < items.length; index++) ...[
            _TodayEchoTile(item: items[index]),
            if (index != items.length - 1)
              Divider(
                height: 18,
                color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
              ),
          ],
        ],
      ),
    );
  }
}

class _TodayEchoTile extends StatelessWidget {
  const _TodayEchoTile({required this.item});

  final _TodayEchoItem item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: () => showDiaryTimelinePreview(
        context: context,
        entryId: item.entry.id,
        origin: () => context,
      ),
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(item.label,
                    style: theme.textTheme.labelMedium
                        ?.copyWith(color: theme.colorScheme.primary)),
                const Spacer(),
                Text(
                  '${item.entry.date.year}.${item.entry.date.month.toString().padLeft(2, '0')}.${item.entry.date.day.toString().padLeft(2, '0')}',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              item.entry.title ?? item.entry.bodyPreview,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}

class _TodayTitle extends StatelessWidget {
  const _TodayTitle({required this.date, required this.locationWeatherFuture});

  final DateTime date;
  final Future<LocationWeather> locationWeatherFuture;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<LocationWeather>(
      future: locationWeatherFuture,
      initialData: LocationWeatherService.cachedCurrent,
      builder: (context, snapshot) {
        final metaLabel = _locationWeatherLabel(snapshot.data);

        return SceneDate(date: date, subtitle: metaLabel);
      },
    );
  }

  String? _locationWeatherLabel(LocationWeather? value) {
    if (value == null || value.isMissing) return null;
    final location = value.locationName.trim();
    final weather = [
      value.weather.trim(),
      if (value.temperature.trim().isNotEmpty) value.temperature.trim(),
    ].where((item) => item.isNotEmpty && item != '天气').join(' ');
    final parts = [
      if (location.isNotEmpty && location != '未选择地点') location,
      if (weather.isNotEmpty) weather,
    ];
    if (parts.isEmpty) return null;
    return parts.join(' · ');
  }
}

class _AiQueueCard extends StatefulWidget {
  const _AiQueueCard(
      {required this.snapshot,
      required this.isContinuing,
      required this.developerMode,
      required this.actionDebug,
      required this.onContinue,
      required this.onRetry,
      required this.onPauseChanged});
  final AiAnalysisQueueSnapshot snapshot;
  final bool isContinuing;
  final bool developerMode;
  final String? actionDebug;
  final Future<void> Function() onContinue;
  final VoidCallback onRetry;
  final Future<void> Function(bool) onPauseChanged;

  @override
  State<_AiQueueCard> createState() => _AiQueueCardState();
}

class _AiQueueCardState extends State<_AiQueueCard> {
  bool _showDetails = false;
  AiAnalysisQueueSnapshot get snapshot => widget.snapshot;
  bool get isContinuing => widget.isContinuing;
  bool get developerMode => widget.developerMode;
  String? get actionDebug => widget.actionDebug;
  Future<void> Function() get onContinue => widget.onContinue;
  VoidCallback get onRetry => widget.onRetry;
  Future<void> Function(bool) get onPauseChanged => widget.onPauseChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final jobs = snapshot.jobs
        .where((job) => job.state != AiAnalysisJobState.ignored)
        .toList();
    final job = snapshot.currentJob ?? jobs.where((j) => j.canRun).firstOrNull;
    final runningJobs = snapshot.runningJobs;
    final running = AiAnalysisQueueRunner.isRunning || runningJobs.isNotEmpty;
    final retryJob = snapshot.isPaused ? null : snapshot.nextScheduledRetry;
    final resume = snapshot.isPaused || (!running && retryJob == null);
    final rebuildBatch = jobs
        .where((item) =>
            item.type == AiAnalysisJobType.diary &&
            item.state != AiAnalysisJobState.completed &&
            (item.batchId?.startsWith(AiAnalysisJob.dailyRebuildBatchPrefix) ??
                false))
        .firstOrNull
        ?.batchId;
    final tracked = rebuildBatch == null
        ? jobs
        : jobs.where((item) => item.batchId == rebuildBatch).toList();
    final total = tracked.length;
    final done = tracked
        .where((item) => item.state == AiAnalysisJobState.completed)
        .length;
    final completionLabel = rebuildBatch == null
        ? '已完成 $done / $total 项'
        : '已整理 $done / $total 篇日记';
    final counts = <String>[];
    for (final type in AiAnalysisJobType.values) {
      final items = jobs.where((j) => j.type == type).toList();
      if (items.isEmpty) continue;
      final label = switch (type) {
        AiAnalysisJobType.diary => '日记',
        AiAnalysisJobType.embeddingRebuild => '相似记忆索引',
        AiAnalysisJobType.monthSummary => '月总结',
        AiAnalysisJobType.yearSummary => '年总结',
        AiAnalysisJobType.userProfile => '画像',
      };
      counts.add(
          '$label ${items.where((j) => j.state == AiAnalysisJobState.completed).length}/${items.length}');
    }
    final waitingDiaries = jobs.where((item) =>
        item.type == AiAnalysisJobType.diary &&
        snapshot.dependencyReasons.containsKey(item.id));
    final waitingDiaryCount = waitingDiaries.length;
    final dependency = waitingDiaryCount > 0
        ? '另有 $waitingDiaryCount 篇日记在等前面的日记完成分析和记忆更新'
        : snapshot.dependencyReasons.values.firstOrNull;
    final completion = Semantics(
      button: true,
      label: _showDetails ? '收起整理明细' : '展开整理明细',
      expanded: _showDetails,
      child: InkWell(
        key: const ValueKey('home-queue-counts-toggle'),
        borderRadius: BorderRadius.circular(6),
        onTap: () => setState(() => _showDetails = !_showDetails),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Text(completionLabel,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurface)),
            const SizedBox(width: 2),
            Icon(_showDetails ? Icons.expand_less : Icons.expand_more, size: 16),
          ]),
        ),
      ),
    );
    return TodayCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Icon(Icons.auto_awesome_motion_outlined,
            color: theme.colorScheme.primary),
        const SizedBox(width: 10),
        Expanded(
            child: Text(
                snapshot.isPaused
                    ? '整理已暂停'
                    : runningJobs
                            .any((job) => job.type == AiAnalysisJobType.diary)
                        ? '正在整理日记'
                        : '后台整理',
                style: theme.textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w600))),
        TextButton(
            onPressed: isContinuing
                ? null
                : resume
                    ? onContinue
                    : () => onPauseChanged(true),
            child: Text(isContinuing
                ? '启动中'
                : resume
                    ? '继续'
                    : '暂停')),
      ]),
      Align(alignment: Alignment.centerRight, child: completion),
      if (retryJob != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: AiQueueRetryCountdown(job: retryJob),
        ),
      AnimatedQueueProgress(
        value: total == 0 ? 0 : done / total,
        builder: (value) => LinearProgressIndicator(
          value: value,
          minHeight: 4,
          semanticsLabel: '整理进度，$completionLabel',
          semanticsValue: '${total == 0 ? 0 : (done * 100 / total).round()}%',
        ),
      ),
      if (_showDetails) ...[
        const SizedBox(height: 8),
        Text(counts.join(' · '),
            key: const ValueKey('home-queue-counts'),
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        const SizedBox(height: 8),
        if (runningJobs.isNotEmpty)
          for (final active in runningJobs)
            _QueueTaskDescription(key: ValueKey(active.id), job: active)
        else if (snapshot.isPaused && job != null) ...[
          if (job.type == AiAnalysisJobType.diary) const Text('待继续日记：'),
          _QueueTaskDescription(key: ValueKey(job.id), job: job),
        ] else
          Text(snapshot.isPaused ? '继续后将从已完成的位置恢复' : '等待可执行的任务',
              style: theme.textTheme.bodySmall),
      ],
      if (snapshot.failedCount > 0 || snapshot.nextScheduledRetry != null) ...[
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
              child: snapshot.failedCount > 0
                  ? Text('${snapshot.failedCount} 项失败',
                      style: TextStyle(color: theme.colorScheme.error))
                  : const SizedBox.shrink()),
          TextButton(
              onPressed: isContinuing ? null : onRetry,
              child:
                  Text(snapshot.nextScheduledRetry != null ? '立即重试' : '重试失败项')),
        ]),
      ],
      if (dependency != null) ...[
        const SizedBox(height: 8),
        Text(dependency,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall),
      ],
      if (_showDetails || snapshot.failedCount > 0 || dependency != null ||
          snapshot.nextScheduledRetry != null)
        TextButton(
            onPressed: () =>
                Navigator.of(context).pushNamed(AppRoutes.aiTaskQueue),
            child: const Text('查看整理详情 →')),
      if (developerMode)
        ExpansionTile(
            key: const PageStorageKey('today-queue-diagnostics'),
            tilePadding: EdgeInsets.zero,
            title: Text('开发者队列诊断', style: theme.textTheme.bodySmall),
            children: [
              _HomeQueueDebug(snapshot: snapshot, actionDebug: actionDebug)
            ]),
    ]));
  }
}

class _QueueTaskDescription extends StatefulWidget {
  const _QueueTaskDescription({super.key, required this.job});

  final AiAnalysisJob job;

  @override
  State<_QueueTaskDescription> createState() => _QueueTaskDescriptionState();
}

class _QueueTaskDescriptionState extends State<_QueueTaskDescription> {
  final _repository = const DiaryRepository();
  late final Future<DiaryEntry?> _entry =
      widget.job.type == AiAnalysisJobType.diary ||
              widget.job.type == AiAnalysisJobType.embeddingRebuild
          ? _repository.getEntryById(widget.job.entryId)
          : Future.value(null);

  @override
  Widget build(BuildContext context) {
    final job = widget.job;
    final theme = Theme.of(context);
    return FutureBuilder<DiaryEntry?>(
      future: _entry,
      builder: (context, result) {
        final entry = result.data;
        final heading = entry == null
            ? result.connectionState == ConnectionState.done
                ? '日记不可用'
                : '正在读取日记…'
            : diaryQueueDisplay(entry).heading;
        final period =
            job.targetId.replaceFirst(RegExp(r'^(month:|year:)'), '');
        final subject = switch (job.type) {
          AiAnalysisJobType.diary ||
          AiAnalysisJobType.embeddingRebuild =>
            heading,
          AiAnalysisJobType.monthSummary =>
            '${period.replaceFirst('-', '年')}月总结',
          AiAnalysisJobType.yearSummary => '$period年总结',
          AiAnalysisJobType.userProfile => '用户画像',
        };
        final stage = switch (job.currentStage) {
          AiAnalysisStage.embedding => '建立相似记忆索引',
          AiAnalysisStage.generatingInsight => '分析日记',
          _ => job.stageLabel,
        };
        return ValueListenableBuilder<Map<String, AiQueueTaskProgress>>(
          valueListenable: AiQueueProgressBus.byJob,
          builder: (context, activeProgress, _) {
            final progress = activeProgress[job.id];
            final position =
                job.plannedStages.toList().indexOf(job.currentStage) + 1;
            final label = job.state != AiAnalysisJobState.running
                ? stage
                : progress != null &&
                        progress.stage == job.currentStage.name &&
                        progress.total > 0
                    ? '${progress.label} ${progress.completed}/${progress.total}'
                    : position > 0
                        ? '$stage $position/${job.plannedStages.length}'
                        : stage;
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 6,
                children: [
                  if (entry != null)
                    DiaryPreviewLink(
                      key: ValueKey('home-queue-diary-${entry.id}'),
                      entryId: entry.id,
                      title: subject,
                    )
                  else
                    Text(subject, style: theme.textTheme.bodyMedium),
                  Text('（$label）', style: theme.textTheme.bodySmall),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

class _HomeQueueDebug extends StatelessWidget {
  const _HomeQueueDebug({required this.snapshot, required this.actionDebug});

  final AiAnalysisQueueSnapshot snapshot;
  final String? actionDebug;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lines = _debugLines();
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('开发者队列诊断', style: theme.textTheme.labelMedium),
                ),
                IconButton(
                  tooltip: '复制诊断',
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 32,
                    height: 32,
                  ),
                  onPressed: () => _copyDebug(context, lines),
                  icon: const Icon(Icons.copy_all_outlined),
                ),
              ],
            ),
            const SizedBox(height: 6),
            for (final line in lines)
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text(line, style: theme.textTheme.bodySmall),
              ),
          ],
        ),
      ),
    );
  }

  List<String> _debugLines() {
    final latestFailed =
        snapshot.jobs.fold<AiAnalysisJob?>(null, (latest, job) {
      if (job.state == AiAnalysisJobState.failed &&
          (latest == null || job.updatedAt.isAfter(latest.updatedAt))) {
        return job;
      }
      return latest;
    });
    final job = (snapshot.isPaused ? latestFailed : null) ??
        snapshot.nextScheduledRetry ??
        latestFailed ??
        snapshot.currentJob ??
        snapshot.jobs.firstOrNull;
    final dependency = snapshot.dependencyReasons.entries.firstOrNull;
    final dependencyJob = dependency == null ? null : _jobById(dependency.key);
    final lastLog = job?.stageLogs.lastOrNull;
    return [
      if ((actionDebug ?? '').isNotEmpty) 'action: $actionDebug',
      'queue: paused=${snapshot.isPaused} jobs=${snapshot.jobs.length} runnable=${snapshot.runnableCount} waiting=${snapshot.waitingCount} blocked=${snapshot.dependencyReasons.length} failed=${snapshot.failedCount}',
      for (final type in AiAnalysisJobType.values)
        'type: ${type.name} ${snapshot.jobs.where((job) => job.type == type).length}',
      if (job != null)
        'job: ${job.id} type=${job.type.name} state=${job.state.name} stage=${job.currentStage.name} canRun=${job.canRun} retry=${job.retryCount}',
      if (job?.nextRetryAt case final retryAt?)
        'nextRetryAt: ${retryAt.toLocal().toIso8601String()}',
      if ((job?.lastError ?? '').isNotEmpty) 'error: ${job!.lastError}',
      if (dependency != null)
        'dependency: ${dependency.key}=${dependency.value}${dependencyJob == null ? '' : ' state=${dependencyJob.state.name} type=${dependencyJob.type.name} canRun=${dependencyJob.canRun}'}',
      if (lastLog != null)
        'lastLog: ${lastLog.stage.name} ${lastLog.message}${(lastLog.error ?? '').isEmpty ? '' : ' error=${lastLog.error}'}',
    ];
  }

  AiAnalysisJob? _jobById(String id) {
    for (final job in snapshot.jobs) {
      if (job.id == id) return job;
    }
    return null;
  }

  Future<void> _copyDebug(BuildContext context, List<String> lines) async {
    await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制队列诊断')),
    );
  }
}

class _TodayAnalysisCard extends StatelessWidget {
  const _TodayAnalysisCard({
    required this.entry,
    required this.data,
    required this.developerModeFuture,
  });

  final DiaryEntry entry;
  final _AnalysisData? data;
  final Future<bool> developerModeFuture;

  @override
  Widget build(BuildContext context) {
    final status = data?.status;
    final insight = data?.insight;
    if (status?.state == DiaryAnalysisState.analyzing) {
      final message = status?.message?.trim();
      return TodayCard(
        child: DiaryAnalysisStatusLine(
          message == null || message.isEmpty ? '分析中' : message,
          running: true,
        ),
      );
    }
    if (status?.state == DiaryAnalysisState.queued) {
      return const TodayCard(child: DiaryAnalysisStatusLine('等待整理'));
    }
    final failed = status?.state == DiaryAnalysisState.failed ||
        status?.state == DiaryAnalysisState.incomplete;
    if (failed && (insight == null || data?.proposal == null)) {
      return TodayCard(
        child: DiaryAnalysisStatusLine(status?.message ?? '分析未完成'),
      );
    }
    if (insight == null) {
      return const TodayCard(child: DiaryAnalysisStatusLine('等待分析'));
    }
    return _AnalysisResultCard(
      insight: insight,
      text: data!.text,
      proposal: data!.proposal,
      relatedEntries: data!.relatedEntries,
      developerModeFuture: developerModeFuture,
      failureMessage: failed ? status?.message ?? '分析未完成' : null,
    );
  }
}

class _AnalysisResultCard extends StatelessWidget {
  const _AnalysisResultCard({
    required this.insight,
    required this.text,
    this.proposal,
    required this.relatedEntries,
    required this.developerModeFuture,
    this.failureMessage,
  });

  final DiaryInsight insight;
  final String text;
  final NarrativeProposal? proposal;
  final List<DiaryEntry> relatedEntries;
  final Future<bool> developerModeFuture;
  final String? failureMessage;

  @override
  Widget build(BuildContext context) {
    return TodayCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (failureMessage case final message?) ...[
            Text(message),
            const SizedBox(height: 12),
          ],
          SimpleMarkdownText.boldOnly(
            text: text,
            emptyText: '这篇日记暂时没有可核对的分析。',
          ),
          FutureBuilder<bool>(
            future: developerModeFuture,
            builder: (context, snapshot) {
              if (snapshot.data != true) return const SizedBox.shrink();
              return _DeveloperInsightPanel(insight: insight);
            },
          ),
          if (relatedEntries.isNotEmpty) ...[
            const SizedBox(height: 16),
            RelatedDiaryList(entries: relatedEntries),
          ],
        ],
      ),
    );
  }
}

class _DeveloperInsightPanel extends StatelessWidget {
  const _DeveloperInsightPanel({required this.insight});

  final DiaryInsight insight;

  @override
  Widget build(BuildContext context) {
    final lines = [
      _countLine('facts', insight.facts.length),
      _countLine('signals', insight.signals.length),
      _countLine('hypotheses', insight.hypotheses.length),
      _countLine('suggestions', insight.suggestions.length),
      _countLine('profileCandidates', insight.profileUpdateCandidates.length),
      _countLine('relationshipUpdates', insight.relationshipUpdates.length),
      _countLine('contradictions', insight.contradictions.length),
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: ExpansionTile(
        key: PageStorageKey('developer-insight-${insight.entryId}'),
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 8),
        title: const Text('开发者分析结构'),
        subtitle: Text(lines.join(' · '),
            style: Theme.of(context).textTheme.bodySmall),
        children: [
          _ClaimDebugGroup(title: 'Facts', claims: insight.facts),
          _ClaimDebugGroup(title: 'Signals', claims: insight.signals),
          _ClaimDebugGroup(title: 'Hypotheses', claims: insight.hypotheses),
          _ClaimDebugGroup(title: 'Suggestions', claims: insight.suggestions),
          _UpdateDebugGroup(insight: insight),
        ],
      ),
    );
  }

  String _countLine(String label, int count) => '$label=$count';
}

class _ClaimDebugGroup extends StatelessWidget {
  const _ClaimDebugGroup({required this.title, required this.claims});

  final String title;
  final List<InsightClaim> claims;

  @override
  Widget build(BuildContext context) {
    if (claims.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 4),
          for (final claim in claims)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(_claimLine(claim)),
            ),
        ],
      ),
    );
  }

  String _claimLine(InsightClaim claim) {
    final evidence = claim.evidence.map((item) {
      final id = item.id.isEmpty ? '' : ':${item.id}';
      return '${item.type}$id';
    }).join(',');
    return [
      claim.text,
      if (claim.confidence != null)
        'confidence=${claim.confidence!.toStringAsFixed(2)}',
      if (evidence.isNotEmpty) 'evidence=$evidence',
    ].join(' | ');
  }
}

class _UpdateDebugGroup extends StatelessWidget {
  const _UpdateDebugGroup({required this.insight});

  final DiaryInsight insight;

  @override
  Widget build(BuildContext context) {
    final lines = [
      for (final item in insight.profileUpdateCandidates)
        'profile ${item.field}=${item.value} confidence=${_confidence(item.confidence)}',
      for (final item in insight.relationshipUpdates)
        'relationship ${item.personName} ${item.summary} confidence=${_confidence(item.confidence)}',
      for (final item in insight.contradictions)
        'contradiction ${item.oldMemoryId} ${item.newEvidence} confidence=${_confidence(item.confidence)}',
    ];
    if (lines.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Update Candidates',
              style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 4),
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(line),
            ),
        ],
      ),
    );
  }

  String _confidence(double? value) =>
      value == null ? '' : value.toStringAsFixed(2);
}

/// Only mounted for the current lead photo in board / magazine layouts.
class _LocalCover extends StatefulWidget{
  const _LocalCover({required this.file,super.key});
  final DiaryAttachment file;
  @override
  State<_LocalCover> createState()=>_LocalCoverState();
}
class _LocalCoverState extends State<_LocalCover>{
  late final photo=const DiaryMediaRepository().readAttachment(widget.file);
  @override
  Widget build(BuildContext context)=>FutureBuilder<Uint8List?>(future:photo,builder:(_,shot){
    final bytes=shot.data;
    if(bytes==null||bytes.isEmpty)return const SizedBox.shrink();
    return Image.memory(bytes,fit:BoxFit.cover,width:double.infinity,height:146,cacheWidth:720,
      errorBuilder:(_,__,___)=>const SizedBox.shrink());
  });
}
