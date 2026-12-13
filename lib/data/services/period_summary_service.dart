import '../models/ai_context_package.dart';
import '../models/ai_prompt_trace.dart';
import '../models/diary_entry.dart';
import '../models/period_summary.dart';
import '../repositories/ai_prompt_trace_repository.dart';
import '../repositories/diary_repository.dart';
import '../repositories/memory_repository.dart';
import '../repositories/period_summary_repository.dart';
import '../utils/ai_source_formatter.dart';
import 'ai_client_service.dart';
import 'ai_queue_storage.dart';
import 'ai_context_builder.dart';
import 'narrative_period_service.dart';

export 'narrative_period_service.dart' show PeriodSummaryInputsChanged;

class PeriodSummaryService {
  const PeriodSummaryService({
    AiContextBuilder? contextBuilder,
    AiClientService? client,
    AiPromptTraceRepository? promptTraceRepository,
    PeriodSummaryRepository? periodSummaryRepository,
    DiaryRepository? diaryRepository,
  })  : _contextBuilder = contextBuilder ?? const AiContextBuilder(),
        _client = client ?? const AiClientService(),
        _promptTraceRepository =
            promptTraceRepository ?? const AiPromptTraceRepository(),
        _periodSummaryRepository =
            periodSummaryRepository ?? const PeriodSummaryRepository(),
        _diaryRepository = diaryRepository ?? const DiaryRepository();

  final AiContextBuilder _contextBuilder;
  final AiClientService _client;
  final AiPromptTraceRepository _promptTraceRepository;
  final PeriodSummaryRepository _periodSummaryRepository;
  final DiaryRepository _diaryRepository;

  Future<PeriodSummary> buildMonthSummary(
    DateTime month,
    List<DiaryEntry> entries, {
    Future<bool> Function()? canPublish,
  }) async {
    final start = DateTime(month.year, month.month);
    final end = DateTime(month.year, month.month + 1, 0, 23, 59, 59);
    final scoped = entries
        .where((entry) =>
            entry.date.year == month.year && entry.date.month == month.month)
        .toList()
      ..sort((a, b) => a.date.compareTo(b.date));
    final context = await AiQueueStorage.run(
        () => _contextBuilder.buildForPeriodSummary(start: start, end: end));
    return _build(
        id: PeriodSummaryRepository.monthId(month),
        type: PeriodSummaryType.month,
        start: start,
        end: end,
        entries: scoped,
        context: context,
        canPublish: canPublish);
  }

  Future<PeriodSummary> buildYearSummary(
    int year,
    List<DiaryEntry> entries, {
    Future<bool> Function()? canPublish,
  }) async {
    final start = DateTime(year);
    final end = DateTime(year, 12, 31, 23, 59, 59);
    final scoped = entries.where((entry) => entry.date.year == year).toList()
      ..sort((a, b) => a.date.compareTo(b.date));
    final context = await AiQueueStorage.run(
        () => _contextBuilder.buildForPeriodSummary(start: start, end: end));
    return _build(
        id: PeriodSummaryRepository.yearId(year),
        type: PeriodSummaryType.year,
        start: start,
        end: end,
        entries: scoped,
        context: context,
        canPublish: canPublish);
  }

  Future<PeriodSummary> _build({
    required String id,
    required PeriodSummaryType type,
    required DateTime start,
    required DateTime end,
    required List<DiaryEntry> entries,
    required AiContextPackage context,
    Future<bool> Function()? canPublish,
  }) async {
    await AiQueueStorage.run(() async {
      if (canPublish != null && !await canPublish()) {
        throw const PeriodSummaryInputsChanged();
      }
      final status = await _periodSummaryRepository.getStatus(id);
      await _periodSummaryRepository.saveStatus(PeriodSummaryStatus(
        id: id,
        state: PeriodSummaryState.generating,
        updatedAt: DateTime.now(),
        message: '正在生成 AI 周期总结',
        needsUpdate: status?.needsUpdate ?? false,
        changedEntryIds: status?.changedEntryIds ?? const [],
        baseEntryCount: status?.baseEntryCount ?? 0,
        currentEntryCount: status?.currentEntryCount ?? 0,
      ));
    });
    try {
      Future<void> Function()? verifyContext;
      final summary = await _buildAiSummary(
        id: id,
        type: type,
        start: start,
        end: end,
        entries: entries,
        context: context,
        canPublish: canPublish,
        registerContextCheck: (check) => verifyContext = check,
      );
      await _publishSummary(
          summary,
          canPublish,
          PeriodSummaryStatus(
            id: id,
            state: PeriodSummaryState.completed,
            updatedAt: DateTime.now(),
            message: summary.generator == 'local-fallback-evidence-v2'
                ? '已生成快速整理，等待跨期线索'
                : 'AI 周期总结已生成',
          ),
          verifyContext: verifyContext);
      return summary;
    } on AiClientException catch (error) {
      final summary = await _buildLocalSummary(
        id: id,
        type: type,
        start: start,
        end: end,
        entries: entries,
        context: context,
        fallbackReason: error.message,
      );
      await _publishSummary(
          summary,
          canPublish,
          PeriodSummaryStatus(
            id: id,
            state: PeriodSummaryState.failed,
            updatedAt: DateTime.now(),
            message: 'AI 精读暂不可用：${error.message}',
          ));
      return summary;
    } on FormatException catch (error) {
      final summary = await _buildLocalSummary(
        id: id,
        type: type,
        start: start,
        end: end,
        entries: entries,
        context: context,
        fallbackReason: error.message,
      );
      await _publishSummary(
          summary,
          canPublish,
          PeriodSummaryStatus(
            id: id,
            state: PeriodSummaryState.failed,
            updatedAt: DateTime.now(),
            message: 'AI 精读暂不可用：${error.message}',
          ));
      return summary;
    }
  }

  Future<void> _publishSummary(PeriodSummary summary,
      Future<bool> Function()? canPublish, PeriodSummaryStatus status,
      {Future<void> Function()? verifyContext}) {
    return AiQueueStorage.run(() async {
      if (canPublish != null && !await canPublish()) {
        throw const PeriodSummaryInputsChanged();
      }
      await verifyContext?.call();
      final evidence = summary.crossingEvidenceByThread;
      final proposals = summary.narrativeProposals.toList();
      for (final proposal in proposals) {
        for (final id in proposal.threadIds) {
          evidence.putIfAbsent(id, () => []).addAll(proposal.sources);
        }
      }
      final archive =
          const MemoryRepository().threads(diaries: _diaryRepository);
      final replaced = await archive.replacedEvidenceByThread(evidence,
          asOf: summary.endDate);
      final verdictChanges =
          await archive.proposalsRequiringVerdictReview(proposals);
      final versions = summary.passageSourceVersions;
      final current = {
        for (final entry
            in await _diaryRepository.getEntriesByIds(versions.keys))
          entry.id: entry.updatedAt,
      };
      if (replaced.isNotEmpty ||
          verdictChanges.isNotEmpty ||
          versions.entries.any(
              (row) => current[row.key]?.isAtSameMomentAs(row.value) != true)) {
        throw const PeriodSummaryInputsChanged();
      }
      await _periodSummaryRepository.saveSummary(summary);
      await _periodSummaryRepository.saveStatus(status);
    });
  }

  Future<PeriodSummary> _buildAiSummary({
    required String id,
    required PeriodSummaryType type,
    required DateTime start,
    required DateTime end,
    required List<DiaryEntry> entries,
    required AiContextPackage context,
    Future<bool> Function()? canPublish,
    required void Function(Future<void> Function()) registerContextCheck,
  }) async {
    final monthlySummaries = type == PeriodSummaryType.year
        ? await _monthSummariesForYear(entries)
        : const <PeriodSummary>[];
    final priorId = type == PeriodSummaryType.year
        ? PeriodSummaryRepository.yearId(start.year - 1)
        : PeriodSummaryRepository.monthId(
            DateTime(start.year, start.month - 1));
    final priorStatus = await _periodSummaryRepository.getStatus(priorId);
    final previous = priorStatus?.needsUpdate == true
        ? null
        : await _periodSummaryRepository.getSummary(priorId);
    final correction =
        await const MemoryRepository().getUserCorrection('period:$id');
    final narrative =
        await NarrativePeriodService(_diaryRepository, _client).build(
      id: id,
      type: type,
      start: start,
      end: end,
      entries: entries,
      previous: previous,
      months: monthlySummaries,
      userCorrection: correction?.summary,
      contextDebugSummary: context.debugSummary,
      contextSourceLines: _periodContextSourceLines(context),
      registerContextCheck: registerContextCheck,
      verifyInputs: () async {
        if (canPublish != null && !await canPublish()) {
          throw const PeriodSummaryInputsChanged();
        }
      },
      trace: (system, prompt, {response}) => _savePromptTrace(
          id: id,
          contextSummary: context.debugSummary,
          systemPrompt: system,
          userPrompt: prompt,
          rawResponse: response),
    );
    return narrative ??
        await _buildLocalSummary(
          id: id,
          type: type,
          start: start,
          end: end,
          entries: entries,
          context: context,
          missingEvidence: true,
          fallbackReason: '缺少可核对的跨期线索',
        );
  }

  Future<PeriodSummary> _buildLocalSummary({
    required String id,
    required PeriodSummaryType type,
    required DateTime start,
    required DateTime end,
    required List<DiaryEntry> entries,
    required AiContextPackage context,
    String? fallbackReason,
    bool missingEvidence = false,
  }) async {
    final representatives = entries
        .where((entry) => entry.content.trim().isNotEmpty)
        .take(5)
        .toList();
    final label = type == PeriodSummaryType.month
        ? '${start.year}年${start.month}月'
        : '${start.year}年';
    return PeriodSummary(
      id: id,
      type: type,
      startDate: start,
      endDate: end,
      generatedAt: DateTime.now(),
      entryCount: entries.length,
      brief: entries.isEmpty
          ? '$label 还没有日记。'
          : '$label 共记录 ${entries.length} 篇日记。',
      themes: const [],
      emotions: const [],
      generator:
          missingEvidence ? 'local-fallback-evidence-v2' : 'local-fallback-v2',
      representativeEntryIds: representatives.map((entry) => entry.id).toList(),
      coveredEntryIds: entries.map((entry) => entry.id).toList(),
      contextDebugSummary: [
        context.debugSummary,
        if (fallbackReason != null) 'fallback=$fallbackReason'
      ].join(' '),
      contextSourceLines: _periodContextSourceLines(context),
    );
  }

  Future<List<PeriodSummary>> _monthSummariesForYear(
      List<DiaryEntry> entries) async {
    final monthIds = {
      for (final entry in entries)
        if (entry.content.trim().isNotEmpty)
          PeriodSummaryRepository.monthId(entry.date),
    }.toList()
      ..sort();
    final summaries = <PeriodSummary>[];
    for (final id in monthIds) {
      final summary = await _periodSummaryRepository.getSummary(id);
      final status = await _periodSummaryRepository.getStatus(id);
      if (summary != null && status?.needsUpdate != true) {
        summaries.add(summary);
      }
    }
    return summaries;
  }

  Future<void> _savePromptTrace({
    required String id,
    required String contextSummary,
    required String systemPrompt,
    required String userPrompt,
    String? rawResponse,
  }) async {
    await _promptTraceRepository.saveTrace(AiPromptTrace(
      id: id,
      scenario: AiContextScenario.periodSummary.name,
      createdAt: DateTime.now(),
      contextSummary: contextSummary,
      systemPromptPreview: _compact(systemPrompt, maxLength: 240),
      userPromptPreview: _compact(userPrompt, maxLength: 500),
      systemPromptLength: systemPrompt.length,
      userPromptLength: userPrompt.length,
      rawResponsePreview:
          rawResponse == null ? '' : _compact(rawResponse, maxLength: 500),
      rawResponseLength: rawResponse?.length ?? 0,
      systemPrompt: systemPrompt,
      userPrompt: userPrompt,
      rawResponse: rawResponse,
    ));
  }

  List<String> _periodContextSourceLines(AiContextPackage context) {
    final lines = <String>[
      for (final entry in context.periodEntries.take(12))
        [
          formatAiSourceId('period_entry', entry.id),
          entry.date.toIso8601String().split('T').first,
          entry.title ?? entry.excerpt,
        ].join(' | '),
      for (final summary in context.periodSummaries.take(12))
        [
          formatAiSourceId('entry_summary', summary.entryId),
          summary.date.toIso8601String().split('T').first,
          if (summary.title.isNotEmpty) summary.title else summary.brief,
          if (summary.brief.isNotEmpty) 'brief=${_compact(summary.brief)}',
          if (summary.topics.isNotEmpty)
            'topics=${summary.topics.take(4).join('、')}',
          'importance=${summary.importance.toStringAsFixed(2)}',
        ].join(' | '),
      for (final result in context.relatedMemories.take(8))
        [
          formatAiSourceId('memory', result.memory.id),
          result.memory.summary,
          'score=${result.score}',
          if (result.reasons.isNotEmpty)
            'reasons=${result.reasons.take(3).join('；')}',
          if (result.rerankSignals.isNotEmpty)
            'signals=${_signalLine(result.rerankSignals)}',
        ].join(' | '),
      for (final fact in context.profileFacts.take(6))
        [
          formatAiSourceId('profile', fact.id),
          '${fact.field}=${fact.value}',
          'confidence=${fact.confidence.toStringAsFixed(2)}',
        ].join(' | '),
      for (final relationship in context.relationshipProfiles.take(6))
        [
          formatAiSourceId('relationship', relationship.personName),
          if (relationship.relationship?.isNotEmpty ?? false)
            relationship.relationship,
          if (relationship.patterns.isNotEmpty)
            relationship.patterns.take(2).join('；'),
          'confidence=${relationship.confidence.toStringAsFixed(2)}',
        ].join(' | '),
      for (final task in context.stoneTasks.take(6))
        [
          formatAiSourceId('stone', task.id),
          task.title,
          task.status.name,
        ].join(' | '),
    ];
    return _uniqueTake(lines, limit: 32).toList(growable: false);
  }

  Iterable<String> _uniqueTake(List<String> values,
      {required int limit}) sync* {
    final seen = <String>{};
    for (final value in values) {
      final trimmed = value.trim();
      if (trimmed.isEmpty || seen.contains(trimmed)) continue;
      seen.add(trimmed);
      yield trimmed;
      if (seen.length >= limit) return;
    }
  }

  String _signalLine(Map<String, double> signals) {
    return signals.entries
        .map((entry) => '${entry.key}:${entry.value.toStringAsFixed(2)}')
        .join(',');
  }

  String _compact(String value, {int maxLength = 80}) {
    final compacted = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (compacted.length <= maxLength) return compacted;
    return '${compacted.substring(0, maxLength)}...';
  }
}
