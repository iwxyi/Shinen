import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import '../models/diary_entry.dart';
import '../models/ai_analysis_job.dart';
import '../models/memory_entry.dart';
import '../models/narrative_proposal.dart';
import '../models/narrative_thread.dart';
import '../repositories/diary_repository.dart';
import '../repositories/ai_analysis_queue_bus.dart';
import '../repositories/ai_analysis_queue_repository.dart';
import '../repositories/diary_sample_scope.dart';
import '../repositories/diary_storage.dart';
import '../repositories/entry_summary_repository.dart';
import '../repositories/memory_repository.dart';
import '../repositories/period_summary_repository.dart';
import '../repositories/sync_preferences.dart';
import 'ai_client_service.dart';
import 'ai_analysis_queue_runner.dart';
import 'ai_queue_storage.dart';
import 'ai_backend_preference.dart';
import 'ai_user_profile_service.dart';
import 'app_auth_service.dart';
import 'companion_answer_service.dart';
import 'diary_analysis_service.dart';
import 'entry_summary_service.dart';
import 'narrative_companion_service.dart';
import 'period_summary_service.dart';
import 'ui_work_budget.dart';

enum NarrativeSampleKind { day, month, year, profile, hollow, verdict }

class NarrativeSampleReference {
  const NarrativeSampleReference(this.entryId, this.version, this.people);

  final String entryId;
  final int version;
  final List<String> people;

  factory NarrativeSampleReference.fromJson(Map<String, dynamic> json) {
    final id = json['entry_id'];
    final version = json['version'];
    final people = json['people'] ?? const [];
    if (id is! String ||
        id.trim().isEmpty ||
        id.length > 128 ||
        version is! int ||
        people is! List ||
        people.length > 6 ||
        people.any((value) => value is! String || value.length > 60)) {
      throw const FormatException('抽样来源需包含日记 ID、原文版本和至多六个名字');
    }
    return NarrativeSampleReference(id, version, people.cast<String>());
  }
}

class NarrativeSampleService {
  NarrativeSampleService({AiClientService client = const AiClientService()})
      : _client = client;

  static final instance = NarrativeSampleService();
  final AiClientService _client;
  Map<String, Object?>? _run;
  DiarySampleScope? _scope;

  Map<String, Object?> start(NarrativeSampleKind kind, String target,
      {bool simulateOutage = false,
      bool includeModelResponse = false,
      String? continueFrom,
      String? verdictNote,
      List<NarrativeSampleReference> references = const []}) {
    if (_run?['state'] == 'running') throw StateError('已有叙事样本正在运行');
    if (kind == NarrativeSampleKind.verdict &&
        (continueFrom == null ||
            verdictNote == null ||
            verdictNote.trim().isEmpty ||
            verdictNote.length > 500)) {
      throw const FormatException('画像裁决需继续已有样本并填写 1 至 500 字的说明');
    }
    if (references.length > 48) throw const FormatException('一次最多额外核对 48 篇来源');
    if (continueFrom != null &&
        (_run?['run_id'] != continueFrom || _scope == null)) {
      throw StateError('找不到要继续使用的抽样副本');
    }
    final previousScope = continueFrom == null ? null : _scope;
    _scope = null;
    final run = _run = {
      'run_id': const Uuid().v4(),
      'state': 'running',
      'kind': kind.name,
      'target': target,
      if (continueFrom != null) 'continued_from': continueFrom,
    };
    final capture =
        includeModelResponse ? _SampleResponseCapture(_client) : null;
    unawaited(_complete(run, kind, target, simulateOutage, capture,
        previousScope, references, verdictNote));
    return Map.of(run);
  }

  Map<String, Object?> read(String id) {
    final run = _run;
    if (run == null || run['run_id'] != id) {
      throw StateError('没有找到此叙事样本');
    }
    return Map.of(run);
  }

  Map<String, Object?> startSavedYear(int year) {
    if (_run?['state'] == 'running') throw StateError('已有叙事任务正在运行');
    _scope = null;
    final run = _run = <String, Object?>{
      'run_id': const Uuid().v4(), 'state': 'running', 'kind': 'year',
      'target': '$year', 'publish_to_ui': true,
    };
    unawaited(_completeSavedYear(run, year));
    return Map.of(run);
  }

  Future<void> _completeSavedYear(Map<String, Object?> run, int year) async {
    const queue = AiAnalysisQueueRepository();
    const diaries = DiaryRepository();
    const periods = PeriodSummaryRepository();
    final id = PeriodSummaryRepository.yearId(year);
    AiAnalysisJob? previous;
    AiAnalysisJob? reserved;
    try {
      final ignored = await queue.ignoredDiaryIds();
      Future<List<DiaryEntry>> inputs() async => (await diaries.listEntriesForYear(year))
          .where((entry) => entry.content.trim().isNotEmpty && !ignored.contains(entry.id)).toList();
      final entries = await inputs();
      if (entries.isEmpty) throw StateError('这一年没有可纳入的日记');
      await AiQueueStorage.run(() async {
        previous = await queue.getJob(id);
        if (previous?.state == AiAnalysisJobState.running) {
          if (AiAnalysisQueueRunner.isRunning) throw StateError('这份年总结已在生成');
          previous = previous!.copyWith(state: AiAnalysisJobState.incomplete);
        }
        final job = previous ?? await queue.enqueueYearSummary(year, includeMonthSummaries: false);
        if (previous != null) await periods.deleteSummary(job.id);
        reserved = job.copyWith(state: AiAnalysisJobState.running,
            currentStage: AiAnalysisStage.generatingSummary, updatedAt: DateTime.now(),
            clearLastError: true, clearNextRetryAt: true);
        await queue.saveJob(reserved!);
      });
      final versions = {for (final entry in entries) entry.id: entry.updatedAt};
      final summary = await PeriodSummaryService(client: _client).buildYearSummary(year, entries,
          excludedEntryIds: ignored, canPublish: () async {
        final active = await inputs();
        final nowIgnored = await queue.ignoredDiaryIds();
        return active.length == versions.length &&
            active.every((entry) => versions[entry.id]?.isAtSameMomentAs(entry.updatedAt) == true) &&
            nowIgnored.length == ignored.length && nowIgnored.containsAll(ignored);
      });
      await queue.saveJob(reserved!.copyWith(state: AiAnalysisJobState.completed,
          currentStage: AiAnalysisStage.completed, updatedAt: DateTime.now()));
      run.addAll({'state': 'completed', 'receipt': {'year': {
        ...summary.toJson(), 'status': (await periods.getStatus(id))?.toJson(),
      }}});
    } on Object catch (error) {
      if (reserved != null) {
        if (previous != null) {
          await queue.saveJob(previous!);
        } else {
          await queue.deleteJob(id);
        }
      }
      run.addAll({'state': 'failed', 'error': error.toString()});
    } finally {
      AiAnalysisQueueBus.bump();
    }
  }

  Future<void> _complete(
      Map<String, Object?> run,
      NarrativeSampleKind kind,
      String target,
      bool simulateOutage,
      _SampleResponseCapture? capture,
      DiarySampleScope? previousScope,
      List<NarrativeSampleReference> references,
      String? verdictNote) async {
    try {
      final scope =
          _scope = previousScope ?? await _snapshot(offline: simulateOutage);
      final result = await scope.run(() async {
        final entries = await const DiaryRepository().listEntries();
        if (entries.isEmpty) throw StateError('当前本机没有可抽样的日记');
        const memory = MemoryRepository();
        final archive = memory.threads();
        final memories = await memory.listMemories();
        final byId = {for (final entry in entries) entry.id: entry};
        final verified = <String, MemoryEntry>{};
        for (final reference in references) {
          final entry = byId[reference.entryId];
          if (entry == null ||
              entry.updatedAt.microsecondsSinceEpoch != reference.version)
            continue;
          verified[entry.id] = MemoryEntry(
            id: 'sample-import:${entry.id}',
            sourceEntryId: entry.id,
            date: entry.date,
            createdAt: entry.createdAt,
            summary: '',
            keywords: const [],
            emotion: '',
            people: reference.people,
            tags: const [],
            sourceVersions: {entry.id: entry.updatedAt},
          );
        }
        await archive.importVerifiedMemories([...memories, ...verified.values]);
        final threads = await archive.archive(asOf: DateTime.now());
        run['source_counts'] = {
          'diaries': entries.length,
          'reference_records_requested': references.length,
          'reference_revisions_verified': verified.length,
          'legacy_memories':
              memories.where((memory) => memory.id != 'ai-user-profile').length,
          'threads': threads.length,
          'threads_with_multiple_diaries': threads
              .where((thread) =>
                  thread.chain
                      .map((item) => item.evidence.entryId)
                      .toSet()
                      .length >=
                  2)
              .length,
        };
        final client = simulateOutage
            ? const _UnavailableSampleClient()
            : capture ?? _client;
        final revisions = entries
            .map((entry) =>
                [entry.id, entry.updatedAt.toUtc().toIso8601String()])
            .toList()
          ..sort((a, b) => a.first.compareTo(b.first));
        return {
          'entry_count': entries.length,
          'corpus_revision':
              sha256.convert(utf8.encode(jsonEncode(revisions))).toString(),
          'data_kind': simulateOutage ? 'simulated_outage' : 'live',
          ...await _generate(kind, target, entries, client, verdictNote),
        };
      });
      run.addAll({'state': 'completed', 'receipt': result});
    } on Object catch (error) {
      run.addAll({'state': 'failed', 'error': error.toString()});
    } finally {
      if (capture != null) run['model_responses'] = capture.responses;
    }
  }

  Future<Map<String, Object?>> _generate(
      NarrativeSampleKind kind,
      String target,
      List<DiaryEntry> entries,
      AiClientService client,
      String? verdictNote) async {
    switch (kind) {
      case NarrativeSampleKind.day:
        final matches = entries.where((entry) => entry.dayKey == target);
        if (matches.length != 1) throw FormatException('日期需恰好有一篇日记：$target');
        final entry = matches.single;
        const repository = EntrySummaryRepository();
        final saved = await repository.getSummary(entry.id);
        if (saved == null ||
            !saved.entryUpdatedAt.isAtSameMomentAs(entry.updatedAt)) {
          const indexing = EntrySummaryService();
          final segments = indexing.buildSegments(entry);
          await repository.saveSegments(entry.id, segments);
          await repository.saveSummary(indexing.buildSummary(entry, segments));
        }
        final insight =
            await DiaryAnalysisService(client: client).analyzeEntry(entry);
        final summary = await repository.getSummary(entry.id);
        if (summary?.dayProposal == null) throw StateError('日总结缺少通过校验的提案');
        return {'day': summary!.toJson(), 'insight': insight.toJson()};
      case NarrativeSampleKind.month:
      case NarrativeSampleKind.year:
        final yearly = kind == NarrativeSampleKind.year;
        final date = DateTime.tryParse(yearly ? '$target-01-01' : '$target-01');
        final prefixLength = yearly ? 4 : 7;
        if (date == null ||
            DiaryEntry.dateKey(date).substring(0, prefixLength) != target ||
            !entries.any((entry) => entry.dayKey.startsWith(target))) {
          throw FormatException('没有可供抽样的周期：$target');
        }
        final service = PeriodSummaryService(client: client);
        final summary = yearly
            ? await service.buildYearSummary(date.year, entries)
            : await service.buildMonthSummary(date, entries);
        final status =
            await const PeriodSummaryRepository().getStatus(summary.id);
        return {
          kind.name: {
            ...summary.toJson()
              ..remove('contextSourceLines')
              ..remove('contextDebugSummary'),
            if (status != null) 'status': status.toJson(),
            if (yearly)
              'evidence_certificates': await _certificates(
                  summary.narrativeProposals, summary.endDate),
          },
        };
      case NarrativeSampleKind.profile:
        final profile =
            await AiUserProfileService(client: client).rebuildProfile();
        final proposals =
            profile.profileObservations.map((item) => item.proposal).nonNulls;
        if (proposals.isEmpty) {
          throw StateError('本次画像没有可裁决的提案，请核对线索是否有跨日期、跨阶段原文及真实反例');
        }
        return {
          'profile': {
            'observations': profile.profileObservations
                .map((item) => item.toJson())
                .toList(),
            'evidence_certificates':
                await _certificates(proposals, profile.createdAt),
          },
        };
      case NarrativeSampleKind.verdict:
        final service = AiUserProfileService(client: client);
        final profile = await service.currentProfile();
        final before = profile?.profileObservations
            .map((item) => item.proposal)
            .nonNulls
            .where((item) => item.id == target)
            .firstOrNull;
        if (before == null) throw StateError('抽样副本里没有这条画像提案');
        final decision = await const MemoryRepository().threads().recordVerdict(
              proposalId: before.id,
              threadIds: before.threadIds,
              proposition: before.claim,
              hypothesisKey: before.hypothesisKey,
              verdict: ProposalVerdict.overstated,
              note: verdictNote!.trim(),
            );
        final result = <String, Object?>{
          'before': before.toJson(),
          'verdict_id': decision.id,
          'verdict': decision.toJson(),
        };
        try {
          final refreshed = await service.rebuildProfile(review: before);
          final after = refreshed.profileObservations
              .map((item) => item.proposal)
              .nonNulls
              .where((item) => item.id == before.id)
              .firstOrNull;
          if (after != null) result['after'] = after.toJson();
        } on Object catch (error) {
          result['refresh_error'] = error.toString();
        }
        return {'verdict': result};
      case NarrativeSampleKind.hollow:
        if (target.trim().isEmpty || target.length > 500) {
          throw const FormatException('树洞样本需要 1 至 500 字的问题');
        }
        final route = NarrativeCompanionService.classify(target);
        final answer =
            await CompanionAnswerService(client: client).answer(target);
        return {
          'hollow': {
            'question': target,
            'classified_route': route.name,
            'answer': answer.answer,
            'follow_up': answer.followUp,
            'used_fallback': answer.usedFallback,
            'sources': [
              for (final source in answer.sources)
                {
                  'entry_id': source.sourceId,
                  'date': source.diaryDate,
                  'quote': source.originalExcerpt
                },
            ],
            'proposals': answer.proposals.map((item) => item.toJson()).toList(),
            'trace': [
              for (final step in answer.researchSteps)
                if (_routingTrace(step.developerDetail) case final trace?)
                  trace,
            ],
            'evidence_certificates':
                await _certificates(answer.proposals, DateTime.now()),
          },
        };
    }
  }

  static Map<String, dynamic>? _routingTrace(String detail) {
    try {
      final parsed = jsonDecode(detail);
      return parsed is Map<String, dynamic> && parsed['route'] is String
          ? parsed
          : null;
    } on FormatException {
      return null;
    }
  }

  static Future<Map<String, Object?>> _certificates(
      Iterable<NarrativeProposal> proposals, DateTime asOf) async {
    final requested = <String, Set<String>>{};
    for (final proposal in proposals) {
      for (final threadId in proposal.threadIds) {
        requested
            .putIfAbsent(threadId, () => {})
            .addAll(proposal.sources.map((item) => item.id));
      }
    }
    if (requested.isEmpty) return const {};
    final archive =
        await const MemoryRepository().threads().archive(asOf: asOf);
    return {
      for (final thread in archive)
        if (requested[thread.id] case final refs?)
          thread.id: {
            for (final certificate in thread.chain)
              if (refs.contains(certificate.evidence.id))
                certificate.evidence.id: certificate.toJson(),
          },
    };
  }

  static Future<DiarySampleScope> _snapshot({required bool offline}) async {
    final live = await const DiaryRepository().synchronizationStorage();
    final prefs = await SharedPreferences.getInstance();
    final session =
        offline ? null : await const AppAuthService().restoreSession();
    final records = <String, String>{};
    for (final prefix in ['diary.entries.', narrativeArchivePrefix]) {
      final keys = await live.keysWithPrefix(prefix);
      for (var offset = 0; offset < keys.length; offset += 64) {
        records.addAll(await live.readMany(keys.skip(offset).take(64)));
        await UiWorkBudget.checkpoint();
      }
    }
    final values = <String, Object>{};
    final relevant = RegExp(
        r'^(ai\.(entrySummaries|entrySegments|entrySummaryRevisions|periodSummaries|periodSummaryStatuses|feedback|profilePreferences|relationshipMergeHistory|officialModel)\b|diary\.insights\.|memory\.entries\.)');
    const settings = {
      'ai.platform',
      'ai.baseUrl',
      'ai.apiKey',
      'ai.model',
      AiBackendPreference.key,
      'app.backend.baseUrl'
    };
    for (final key in prefs.getKeys()) {
      if (settings.contains(key) || relevant.hasMatch(key)) {
        if (prefs.get(key) case final value?) values[key] = value;
      }
    }
    if (session?.isValid == true) {
      values['app.auth.session'] =
          jsonEncode(session!.toJson()..remove('refreshToken'));
    }
    return DiarySampleScope(_SampleStorage(records), values);
  }
}

class _UnavailableSampleClient extends AiClientService {
  const _UnavailableSampleClient();

  @override
  Future<String> completeJson({
    required String systemPrompt,
    required String userPrompt,
    required int maxTokens,
    String? idempotencyKey,
    bool retryTransientFailures = true,
    bool requireJsonResponse = true,
  }) async =>
      throw const AiClientException('诊断模拟：AI 精读暂不可用');
}

class _SampleResponseCapture extends AiClientService {
  _SampleResponseCapture(this.delegate);

  final AiClientService delegate;
  final responses = <Map<String, Object>>[];

  @override
  Future<AiClientConfig> loadConfig() => delegate.loadConfig();

  @override
  Future<String> completeJson({
    required String systemPrompt,
    required String userPrompt,
    required int maxTokens,
    String? idempotencyKey,
    bool retryTransientFailures = true,
    bool requireJsonResponse = true,
  }) async {
    final response = await delegate.completeJson(
      systemPrompt: systemPrompt,
      userPrompt: userPrompt,
      maxTokens: maxTokens,
      idempotencyKey: idempotencyKey,
      retryTransientFailures: retryTransientFailures,
      requireJsonResponse: requireJsonResponse,
    );
    const limit = 20000;
    if (responses.length == 6) responses.removeAt(0);
    responses.add({
      'length': response.length,
      'response':
          response.length <= limit ? response : response.substring(0, limit),
    });
    return response;
  }
}

class _SampleStorage implements DiaryStorage {
  _SampleStorage(this._records);
  final Map<String, String> _records;

  @override
  Future<String?> read(String key) async => _records[key];

  @override
  Future<Map<String, String>> readMany(Iterable<String> keys) async => {
        for (final key in keys)
          if (_records[key] case final value?) key: value,
      };

  @override
  Future<List<String>> keysWithPrefix(String prefix) async =>
      _records.keys.where((key) => key.startsWith(prefix)).toList();

  @override
  Future<void> write(Map<String, String?> changes) async {
    await compareAndWrite({}, changes);
  }

  @override
  Future<bool> compareAndWrite(
      Map<String, String?> expected, Map<String, String?> changes) async {
    if (expected.entries.any((entry) => _records[entry.key] != entry.value))
      return false;
    changes.forEach((key, value) =>
        value == null ? _records.remove(key) : _records[key] = value);
    return true;
  }

  @override
  Future<Map<String, String>> dates(String start, String end) async => {
        for (final item in diaryDateChanges(_records).entries)
          if (item.value case final day?
              when day.compareTo(start) >= 0 && day.compareTo(end) < 0)
            item.key: day,
      };
}
