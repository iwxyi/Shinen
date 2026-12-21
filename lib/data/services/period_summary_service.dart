import '../models/ai_context_package.dart';
import '../models/ai_prompt_trace.dart';
import '../models/diary_entry.dart';
import '../models/period_summary.dart';
import '../repositories/ai_prompt_trace_repository.dart';
import '../repositories/diary_repository.dart';
import '../repositories/entry_summary_repository.dart';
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
    Set<String> excludedEntryIds = const {},
  }) async {
    final start = DateTime(month.year, month.month);
    final end = DateTime(month.year, month.month + 1, 0, 23, 59, 59);
    final scoped = entries
        .where((entry) =>
            entry.date.year == month.year && entry.date.month == month.month &&
            !excludedEntryIds.contains(entry.id))
        .toList()
      ..sort((a, b) => a.date.compareTo(b.date));
    final context = await AiQueueStorage.run(
        () => _contextBuilder.buildForPeriodSummary(start: start, end: end, excludedEntryIds: excludedEntryIds));
    return _build(
        id: PeriodSummaryRepository.monthId(month),
        type: PeriodSummaryType.month,
        start: start,
        end: end,
        entries: scoped,
        context: context,
        excludedEntryIds: excludedEntryIds,
        canPublish: canPublish);
  }

  Future<PeriodSummary> buildYearSummary(
    int year,
    List<DiaryEntry> entries, {
    Future<bool> Function()? canPublish,
    Set<String> excludedEntryIds = const {},
  }) async {
    final start = DateTime(year);
    final end = DateTime(year, 12, 31, 23, 59, 59);
    final scoped = entries.where((entry) => entry.date.year == year &&
        !excludedEntryIds.contains(entry.id)).toList()
      ..sort((a, b) => a.date.compareTo(b.date));
    final context = await AiQueueStorage.run(
        () => _contextBuilder.buildForPeriodSummary(start: start, end: end, excludedEntryIds: excludedEntryIds));
    return _build(
        id: PeriodSummaryRepository.yearId(year),
        type: PeriodSummaryType.year,
        start: start,
        end: end,
        entries: scoped,
        context: context,
        excludedEntryIds: excludedEntryIds,
        canPublish: canPublish);
  }

  Future<PeriodSummary> _build({
    required String id,
    required PeriodSummaryType type,
    required DateTime start,
    required DateTime end,
    required List<DiaryEntry> entries,
    required AiContextPackage context,
    required Set<String> excludedEntryIds,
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
    Future<void> Function()? verifyContext;
    String? failure;
    late final PeriodSummary summary;
    try {
      summary = await _buildAiSummary(
        id: id,
        type: type,
        start: start,
        end: end,
        entries: entries,
        context: context,
        excludedEntryIds: excludedEntryIds,
        canPublish: canPublish,
        registerContextCheck: (check) => verifyContext = check,
      );
    } on AiClientException catch (error) {
      failure = 'AI 请求失败：${error.message}';
    } on FormatException catch (error) {
      failure = '收到 AI 结果，校验未通过：${error.message}';
    }
    if (failure != null) {
      if (type == PeriodSummaryType.month) {
        final previous = await _periodSummaryRepository.getSummary(id);
        final status = await _periodSummaryRepository.getStatus(id);
        final covered = previous?.coveredEntryIds.toSet();
        if (previous != null && previous.generator.startsWith('ai-') &&
            status?.needsUpdate != true &&
            covered?.length == entries.length && entries.every((entry) =>
                covered!.contains(entry.id) && !entry.updatedAt.isAfter(previous.generatedAt))) {
          try {
            await _publishSummary(previous, canPublish, PeriodSummaryStatus(
              id: id,
              state: PeriodSummaryState.failed,
              updatedAt: DateTime.now(),
              message: '重新生成失败，已保留上一次月总结。$failure',
            ));
            return previous;
          } on PeriodSummaryInputsChanged {
            // Revalidate the current job before publishing its fallback.
          }
        }
      }
      final fallback = await _buildLocalSummary(
        id: id,
        type: type,
        start: start,
        end: end,
        entries: entries,
        context: context,
        fallbackReason: failure,
      );
      await _publishSummary(
          fallback,
          canPublish,
          PeriodSummaryStatus(
            id: id,
            state: PeriodSummaryState.failed,
            updatedAt: DateTime.now(),
            message: failure,
          ));
      return fallback;
    }
    await _publishSummary(
      summary,
      canPublish,
      PeriodSummaryStatus(
        id: id,
        state: PeriodSummaryState.completed,
        updatedAt: DateTime.now(),
        message: switch (summary.generator) {
          'local-fallback-evidence-v2' => '缺少可核对的跨期线索，已生成快速整理',
          'ai-year-draft-v1' => 'AI 年度总结已保存，部分内容待核对',
          _ => 'AI 周期总结已生成',
        },
      ),
      verifyContext: verifyContext,
    );
    return summary;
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
      try {
        await _periodSummaryRepository.saveSummary(summary);
      } on Object catch (error) {
        throw AiClientException('总结已生成，但写入本地存储失败：$error',
            retryable: false);
      }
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
    required Set<String> excludedEntryIds,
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
    final existing = type == PeriodSummaryType.month &&
            correction?.tags.contains('月总结首段') == true
        ? await _periodSummaryRepository.getSummary(id)
        : null;
    final focused = existing != null && existing.passages.length >= 2 &&
        existing.monthlyContext == null &&
        existing.coveredEntryIds.length == entries.length &&
        entries.every((entry) => existing.coveredEntryIds.contains(entry.id) &&
            !entry.updatedAt.isAfter(existing.generatedAt));
    final narrative =
        await NarrativePeriodService(_diaryRepository, _client).build(
      id: id,
      type: type,
      start: start,
      end: end,
      entries: entries,
      previous: previous,
      months: monthlySummaries,
      excludedEntryIds: excludedEntryIds,
      userCorrection: correction?.summary,
      firstPassageCorrection: correction?.tags.contains('月总结首段') == true,
      retainAfterFirst: focused ? existing.passages.skip(1).toList() : const [],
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
    final readable = entries.where((entry) => entry.content.trim().isNotEmpty);
    final months = <String>{};
    final representatives = {
      if (type == PeriodSummaryType.year)
        ...readable.where((entry) => months.add(entry.dayKey.substring(0, 7))),
      ...readable.take(5),
    }.take(5).toList();
    final recordedMonths = entries.map((entry) => entry.date.month).toSet();
    final peopleCounts = <String, int>{};
    final titleCounts = <String, int>{};
    final heading = RegExp(r'^#{1,6}\s+([^\r\n]+)');
    String titleOf(DiaryEntry entry) => entry.title?.trim().isNotEmpty == true
        ? entry.title!.trim()
        : heading.firstMatch(entry.content.trimLeft())?.group(1)?.trim() ?? '';
    for (final entry in entries) {
      final title = titleOf(entry);
      if (title.isNotEmpty) titleCounts.update(title, (count) => count + 1, ifAbsent: () => 1);
      final summary = await const EntrySummaryRepository().getSummary(entry.id);
      if (summary == null || !summary.entryUpdatedAt.isAtSameMomentAs(entry.updatedAt)) continue;
      for (final name in summary.people.toSet()) {
        if (name.trim().isNotEmpty && entry.content.contains(name)) {
          peopleCounts.update(name, (count) => count + 1, ifAbsent: () => 1);
        }
      }
    }
    final people = peopleCounts.entries.where((row) => row.value >= 2).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final repeated = titleCounts.entries.where((row) => row.value >= 2).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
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
          : [
              '$label 共记录 ${entries.length} 篇日记。',
              if (type == PeriodSummaryType.year)
                '有记录的月份为 ${(recordedMonths.toList()..sort()).join('、')} 月。',
              if (people.isNotEmpty)
                '多篇原文写到了${people.take(5).map((item) => '${item.key}（${item.value} 篇）').join('、')}。',
              if (type == PeriodSummaryType.year && repeated.isNotEmpty)
                '反复出现的日记标题有${repeated.take(4).map((item) => '「${item.key}」（${item.value} 篇）').join('、')}。',
              if (representatives.isNotEmpty)
                '值得回看的记录有${representatives.map((entry) => '${entry.dayKey}${titleOf(entry).isEmpty ? '' : ' ${titleOf(entry)}'}').join('、')}。',
            ].join('\n'),
      themes: const [],
      emotions: const [],
      generator:
          missingEvidence ? 'local-fallback-evidence-v2' : 'local-fallback-v2',
      representativeEntryIds: representatives.map((entry) => entry.id).toList(),
      coveredEntryIds: entries.map((entry) => entry.id).toList(),
      evidenceBoundary: entries.isEmpty ? '' : '整理依据为 ${entries.first.dayKey} 至 ${entries.last.dayKey} 的记录。未写到的时段，无法确定线索是否仍在继续。',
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
    final firstMonth = context.periodStart;
    final lastMonth = context.periodEnd;
    final fullYear = firstMonth?.month == 1 && lastMonth?.month == 12 &&
        firstMonth?.year == lastMonth?.year;
    final representedMonths = <int>{};
    final representativeEntries = fullYear
        ? {
            ...context.periodEntries.where((entry) => representedMonths.add(entry.date.month)),
            ...context.periodEntries.take(12),
          }
        : context.periodEntries;
    final lines = <String>[
      for (final entry in representativeEntries.take(12))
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
