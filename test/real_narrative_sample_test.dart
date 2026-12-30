import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/models/narrative_thread.dart';
import 'package:trace_stone/data/models/period_summary.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/data/repositories/entry_summary_repository.dart';
import 'package:trace_stone/data/repositories/memory_repository.dart';
import 'package:trace_stone/data/repositories/period_summary_repository.dart';
import 'package:trace_stone/data/services/ai_client_service.dart';
import 'package:trace_stone/data/services/ai_user_profile_service.dart';
import 'package:trace_stone/data/services/companion_answer_service.dart';
import 'package:trace_stone/data/services/diary_analysis_service.dart';
import 'package:trace_stone/data/services/period_summary_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final snapshot = Platform.environment['SHINEN_REAL_NARRATIVE_SNAPSHOT'];
  test('isolated real-data source recall and offline review', () async {
    final rows = (jsonDecode(
                utf8.decode(gzip.decode(await File(snapshot!).readAsBytes())))
            as List)
        .cast<List>();
    final stored = <String, String>{};
    final prefs = <String, Object>{'ai.useOfficial': false};
    final allowed = RegExp(
        r'^(ai\.(entrySummaries|periodSummaries|periodSummaryStatuses|feedback|profilePreferences)\.|diary\.insights\.|memory\.entries\.)');
    for (final row in rows) {
      final path = row[0] as String;
      final value = row[1];
      if (value is! String) continue;
      if (path.startsWith('diary.entries.') ||
          path.startsWith('memory.threads.')) {
        stored[path] = value;
      } else if (path.startsWith('preferences.v1.')) {
        final name = utf8.decode(base64Url.decode(
            base64Url.normalize(path.substring('preferences.v1.'.length))));
        if (!allowed.hasMatch(name)) continue;
        final decoded = jsonDecode(value);
        if (decoded != null)
          prefs[name] = decoded is List ? decoded.cast<String>() : decoded;
      }
    }
    SharedPreferences.setMockInitialValues(prefs);
    const diaries = DiaryRepository();
    await (await diaries.synchronizationStorage()).write(stored);
    final entries = await diaries.listEntries();
    final monthKey = Platform.environment['SHINEN_REAL_NARRATIVE_MONTH'];
    if (monthKey == null || !RegExp(r'^\d{4}-\d{2}$').hasMatch(monthKey)) {
      throw ArgumentError('Set SHINEN_REAL_NARRATIVE_MONTH to YYYY-MM');
    }
    final month = DateTime.parse('$monthKey-01');
    final selected =
        entries.where((item) => item.dayKey.startsWith(monthKey)).toList();
    expect(selected, isNotEmpty);
    final day = selected.last;
    final daily = await const EntrySummaryRepository().getSummary(day.id);
    expect(daily, isNotNull);

    final profile = await const AiUserProfileService().currentState();
    final archiveStore = const MemoryRepository().threads(diaries: diaries);
    await archiveStore
        .importVerifiedMemories(await const MemoryRepository().listMemories());
    final threads =
        await archiveStore.archive(asOf: DateTime(month.year, 12, 31));
    final dailyDate = Platform.environment['SHINEN_REAL_NARRATIVE_DAY_QUERY'];
    var dailyThreads = 0;
    var dailyEarlierOriginals = 0;
    if (dailyDate != null) {
      final record = entries.singleWhere((item) => item.dayKey == dailyDate);
      String? request;
      final client = _OfflineClient(onRequest: (prompt) => request = prompt);
      await expectLater(
          DiaryAnalysisService(client: client).analyzeEntry(record),
          throwsA(isA<AiClientException>()));
      expect(client.requestCount, 1);
      expect(request, contains(record.content));
      final originals = {for (final entry in entries) entry.id: entry};
      final known =
          (jsonDecode(request!.substring(request!.lastIndexOf('\n[') + 1))
                  as List)
              .cast<Map>();
      dailyThreads = known.length;
      final earlier = <String>{};
      for (final thread in known) {
        expect(thread['user_verdicts'], isA<List>());
        for (final item in (thread['recent_evidence'] as List).cast<Map>()) {
          final id = item['entry_id'] as String;
          expect(item['evidence_id'], isNotEmpty);
          expect(id, isNot(record.id));
          final source = originals[id];
          expect(source, isNotNull);
          expect(source!.content.contains(item['quote'] as String), isTrue);
          expect(source.dayKey, item['date']);
          expect(source.dayKey.compareTo(record.dayKey), lessThanOrEqualTo(0));
          earlier.add(id);
        }
      }
      dailyEarlierOriginals = earlier.length;
      expect(dailyEarlierOriginals, greaterThan(0));
    }
    final checkProfile =
        Platform.environment['SHINEN_REAL_NARRATIVE_CHECK_PROFILE'] == '1';
    var profileCandidateThreads = 0;
    var profileCandidateOriginals = 0;
    var profilePreviewYears = 0;
    if (checkProfile) {
      String? synthesisPrompt;
      final client = _OfflineClient(
          allowEmptyProfilePlan: true,
          onRequest: (prompt) => synthesisPrompt = prompt);
      await expectLater(AiUserProfileService(client: client).rebuildProfile(),
          throwsA(isA<AiClientException>()));
      expect(client.requestCount, 2);
      expect(synthesisPrompt, isNotNull);
      const catalogMarker = '\n原文证据：';
      final prompt = synthesisPrompt!;
      final marker = prompt.lastIndexOf(catalogMarker);
      expect(marker, greaterThan(0));
      final catalog =
          (jsonDecode(prompt.substring(marker + catalogMarker.length)) as List)
              .cast<Map>();
      final originals = {for (final entry in entries) entry.id: entry};
      final sourceIds = <String>{};
      final candidateThreads = <String>{};
      for (final row in catalog) {
        final source = originals[row['entry_id']];
        expect(source, isNotNull);
        expect(source!.content.contains(row['quote'] as String), isTrue);
        expect(source.dayKey, row['date']);
        for (final certificate
            in (row['certificates_by_thread'] as Map).values.cast<Map>()) {
          expect(
              certificate['version'], source.updatedAt.microsecondsSinceEpoch);
        }
        sourceIds.add(source.id);
        candidateThreads.addAll((row['threads'] as List).cast<String>());
      }
      profileCandidateThreads = candidateThreads.length;
      profileCandidateOriginals = sourceIds.length;
      expect(profileCandidateThreads, greaterThanOrEqualTo(2));
      expect(profileCandidateOriginals, greaterThanOrEqualTo(2));
      final preview = prompt.split('不同时期的原文预览（行首为记录 ID）：').last;
      final previewYears = entries
          .where((entry) => preview.contains('${entry.id}｜'))
          .map((entry) => entry.date.year)
          .toSet();
      profilePreviewYears = previewYears.length;
      final availableYears = entries.map((entry) => entry.date.year).toSet();
      expect(previewYears.length,
          greaterThanOrEqualTo(availableYears.length > 1 ? 2 : 1));
    }

    final checkSparse =
        Platform.environment['SHINEN_REAL_NARRATIVE_CHECK_SPARSE'] == '1';
    Map<String, dynamic>? monthlyInput;
    final provider = _OfflineClient(
        onRequest: checkSparse
            ? (prompt) =>
                monthlyInput ??= jsonDecode(prompt) as Map<String, dynamic>
            : null);
    final periodService = PeriodSummaryService(client: provider);
    final monthly = await periodService.buildMonthSummary(month, entries);
    final monthlyProviderCalls = provider.requestCount;
    var crossPeriodOriginals = 0;
    var directPreviousMonthOriginals = 0;
    final earlierOriginalsByMonth = <String, int>{};
    if (checkSparse) {
      expect(selected, hasLength(1));
      expect(monthlyInput, isNotNull,
          reason: 'The single-diary month must reach narrative generation.');
      final prompt = monthlyInput!;
      expect(prompt['entry_count'], 1);
      expect(prompt['period_entry_ids'], [day.id]);
      final current = (prompt['sparse_period_originals'] as List).single as Map;
      expect(current['entry_id'], day.id);
      expect(current['date'], day.dayKey);
      final currentQuote = current['quote'] as String;
      expect(currentQuote, isNotEmpty);
      expect(day.content.contains(currentQuote), isTrue);
      final originals = {for (final entry in entries) entry.id: entry};
      final previousMonth =
          DiaryEntry.dateKey(DateTime(month.year, month.month - 1))
              .substring(0, 7);
      final recentRevisions = (prompt['recent_period_originals'] as List? ?? [])
          .map((item) => ThreadEvidence.fromJson(item as Map<String, dynamic>))
          .toList();
      for (final evidence in recentRevisions) {
        final original = originals[evidence.entryId];
        expect(evidence.matches(original), isTrue);
        expect(original!.dayKey, startsWith(previousMonth));
      }
      directPreviousMonthOriginals = recentRevisions.length;
      final older = <String>{};
      for (final row in (prompt['source_catalog'] as List).cast<Map>()) {
        final source = originals[row['entry_id']];
        expect(source, isNotNull);
        final quote = row['quote'] as String;
        expect(quote, isNotEmpty);
        expect(source!.content.contains(quote), isTrue);
        expect(row['date'], source.dayKey);
        expect(source.dayKey.compareTo(DiaryEntry.dateKey(month)) < 0, isTrue);
        final certificates = row['certificates_by_thread'] as Map;
        expect(certificates, isNotEmpty);
        for (final certificate in certificates.values.cast<Map>()) {
          expect(certificate['source_entry'], source.id);
          expect(
              certificate['version'], source.updatedAt.microsecondsSinceEpoch);
          expect(
              certificate['current_validity'], isIn(['valid', 'historical']));
        }
        if (older.add(source.id)) {
          earlierOriginalsByMonth.update(
              source.dayKey.substring(0, 7), (count) => count + 1,
              ifAbsent: () => 1);
        }
      }
      expect(older.length, greaterThanOrEqualTo(2));
      final monthlyOptions = prompt['month_context_source_options'] as Map;
      expect(monthlyOptions, isNotEmpty);
      final byReference = {
        for (final row in [
          ...(prompt['source_catalog'] as List).cast<Map>(),
          ...(prompt['recent_period_originals'] as List? ?? []).cast<Map>(),
        ])
          row['evidence_id']: row,
      };
      for (final option in monthlyOptions.values.cast<Map>()) {
        final quotes = (option['earlier_quotes'] as List).cast<Map>();
        final diaryIds = <String>{};
        for (final item in quotes) {
          final source = byReference[item['evidence_id']]!;
          final entry = originals[source['entry_id']]!;
          expect(entry.content, contains(item['quote']));
          diaryIds.add(entry.id);
        }
        expect(diaryIds, hasLength(2));
      }
      if (entries.any((entry) =>
          entry.dayKey.startsWith(previousMonth) &&
          entry.content.trim().isNotEmpty)) {
        expect(
            directPreviousMonthOriginals +
                (earlierOriginalsByMonth[previousMonth] ?? 0),
            greaterThan(0));
      }
      crossPeriodOriginals = older.length;
    }
    final checkSparseYear =
        Platform.environment['SHINEN_REAL_NARRATIVE_CHECK_SPARSE_YEAR'] == '1';
    Map<String, dynamic>? annualInput;
    final annualProvider = _OfflineClient(
        onRequest: checkSparseYear
            ? (prompt) =>
                annualInput ??= jsonDecode(prompt) as Map<String, dynamic>
            : null);
    final annual = await PeriodSummaryService(client: annualProvider)
        .buildYearSummary(month.year, entries);
    var annualOriginalCount = 0;
    var annualPriorThreads = 0;
    if (checkSparseYear) {
      expect(annualInput, isNotNull);
      final prompt = annualInput!;
      final yearEntries = {
        for (final entry
            in entries.where((item) => item.date.year == month.year))
          entry.id: entry,
      };
      final raw = (prompt['annual_period_originals'] as List)
          .map(
              (value) => ThreadEvidence.fromJson(value as Map<String, dynamic>))
          .toList();
      expect(raw.map((item) => item.entryId).toSet(), yearEntries.keys.toSet());
      for (final evidence in raw) {
        expect(evidence.matches(yearEntries[evidence.entryId]), isTrue);
      }
      annualOriginalCount = raw.length;
      final prior = prompt['previous_thread_texts'] as Map;
      annualPriorThreads = prior.length;
      final catalog = (prompt['source_catalog'] as List).cast<Map>();
      expect(catalog, isNotEmpty);
      final archiveStages = <String, Set<String>>{};
      for (final item in catalog) {
        final certificates = item['certificates_by_thread'] as Map;
        for (final row in certificates.entries) {
          archiveStages
              .putIfAbsent(row.key as String, () => {})
              .add((row.value as Map)['lifecycle_at_time'] as String);
        }
      }
      expect(archiveStages.values.any((stages) => stages.length >= 2), isTrue);
      final storyOptions = prompt['story_source_options'] as Map;
      final yearLeads = storyOptions.entries
          .where((entry) => (entry.key as String).startsWith('K'));
      expect(yearLeads, isNotEmpty);
      final datedSamples = {for (final evidence in raw) evidence.id};
      for (final lead in yearLeads) {
        final refs = (lead.value['evidence_ids'] as List).cast<String>();
        expect(refs.where(datedSamples.contains), hasLength(1));
        final thread = (lead.value['thread_ids'] as List).single;
        final stages = <String>{};
        for (final id in refs.where((id) => !datedSamples.contains(id))) {
          final source =
              catalog.singleWhere((item) => item['evidence_id'] == id);
          stages.add(source['certificates_by_thread'][thread]
              ['lifecycle_at_time'] as String);
        }
        expect(stages, hasLength(2));
      }
    }
    for (final summary in [monthly, annual]) {
      expect(summary.generator, startsWith('local-fallback'));
      expect(summary.passages, isEmpty);
      expect(summary.emotions, isEmpty);
      expect(summary.coveredEntryIds, isNotEmpty);
    }
    expect(monthly.entryCount, selected.length);
    expect(annual.entryCount,
        entries.where((entry) => entry.date.year == month.year).length);

    final evidenceOutput =
        Platform.environment['SHINEN_REAL_NARRATIVE_E2E_CASES'];
    if (evidenceOutput != null) {
      final status =
          await const PeriodSummaryRepository().getStatus(monthly.id);
      expect(monthlyProviderCalls, greaterThan(0),
          reason: 'This month must reach the simulated provider outage.');
      expect(status?.state, PeriodSummaryState.failed);
      expect(status?.message, contains('AI 精读暂不可用'));
      await File(evidenceOutput).writeAsString(jsonEncode([
        {
          'scenario': 'fallback',
          'data_kind': 'real',
          'run_id': 'fallback-${DateTime.now().microsecondsSinceEpoch}',
          'diaries': [
            for (final item in selected) {'id': item.id, 'date': item.dayKey}
          ],
          'observed': {
            'provider_calls': monthlyProviderCalls,
            'provider_failure': AiClientErrorKind.connection.name,
            'month': monthly.toJson()
              ..remove('contextDebugSummary')
              ..remove('contextSourceLines'),
            'status': status!.toJson(),
          },
        },
      ]));
    }

    final query = Platform.environment['SHINEN_REAL_NARRATIVE_QUERY'];
    final expectedDay =
        Platform.environment['SHINEN_REAL_NARRATIVE_EXPECTED_SOURCE'];
    var matched = 0;
    if (query != null && expectedDay != null) {
      final answer =
          await CompanionAnswerService(client: _OfflineClient()).answer(query);
      expect(answer.usedFallback, isTrue);
      expect(
          answer.sources.map((item) => item.diaryDate), contains(expectedDay));
      for (final source in answer.sources) {
        final original = await diaries.getEntryById(source.sourceId!);
        expect(source.originalExcerpt, isNotEmpty);
        final normal = original?.content.replaceAll(RegExp(r'\s+'), ' ').trim();
        expect(normal?.contains(source.originalExcerpt!) == true, isTrue,
            reason: 'A citation must match its original diary');
      }
      matched = answer.sources.length;
    }
    final threadQuery =
        Platform.environment['SHINEN_REAL_NARRATIVE_THREAD_QUERY'];
    var threadPhases = 0;
    var threadOriginals = 0;
    if (threadQuery != null) {
      final offline = _OfflineClient();
      final answer = await CompanionAnswerService(
              diaryRepository: diaries, client: offline)
          .answer(threadQuery);
      expect(offline.requestCount, 0);
      expect(answer.usedFallback, isFalse);
      expect(answer.threadIds, isNotEmpty);
      final trace = answer.researchSteps
          .map((item) => jsonDecode(item.developerDetail) as Map)
          .singleWhere((item) => item['route'] == 'threadState');
      final phases = trace['phases'] as List;
      final span = (trace['span'] as List).cast<String>();
      expect(phases, isNotEmpty);
      expect(span, hasLength(2));
      final cited = <String>{};
      final evidenceIds = <String>{};
      String? previousDay;
      for (final phase in phases) {
        final sources = (phase as Map)['sources'] as List;
        expect(sources, isNotEmpty);
        for (final item in sources) {
          final evidence =
              ThreadEvidence.fromJson(item as Map<String, dynamic>);
          final entry = await diaries.getEntryById(evidence.entryId);
          expect(evidence.matches(entry), isTrue,
              reason: 'Each stage citation must retain its original revision.');
          final date = DiaryEntry.dateKey(evidence.date);
          expect(entry?.dayKey, date);
          expect(evidenceIds.add(evidence.id), isTrue);
          expect(date.compareTo(previousDay ?? span.first),
              greaterThanOrEqualTo(0));
          if (previousDay == null) expect(date, span.first);
          previousDay = date;
          cited.add(evidence.entryId);
        }
      }
      expect(previousDay, span.last);
      expect(answer.sources.map((source) => source.sourceId).toSet(), cited);
      threadPhases = phases.length;
      threadOriginals = cited.length;
    }
    final nightQuery =
        Platform.environment['SHINEN_REAL_NARRATIVE_NIGHT_QUERY'];
    int? nightEarlierOriginals;
    String? nightClarification;
    if (nightQuery != null) {
      String? request;
      final offline = _OfflineClient(onRequest: (prompt) => request = prompt);
      final answer = await CompanionAnswerService(
              diaryRepository: diaries, client: offline)
          .answer(nightQuery);
      expect(answer.usedFallback, isTrue);
      expect(answer.proposals, isEmpty);
      expect(answer.followUp, endsWith('？'));
      final trace = answer.researchSteps
          .map((step) => jsonDecode(step.developerDetail) as Map)
          .singleWhere((value) => value['route'] == 'existential');
      expect(trace['label_translation'], 'emo');
      expect(trace['outcome'], 'clarification');
      expect(trace.containsKey('gate_decisions'), isFalse);
      nightClarification = trace['clarification_cause'] as String;
      if (request case final input?) {
        expect(nightClarification, 'providerUnavailable');
        expect(trace['provider_error_kind'], 'connection');
        final body = jsonDecode(input) as Map;
        final sources = (body['evidence'] as List).cast<Map>();
        final originals = {for (final entry in entries) entry.id: entry};
        for (final source in sources) {
          final entry = originals[source['entry_id']];
          expect(entry, isNotNull);
          expect(entry!.content.contains(source['quote'] as String), isTrue);
          expect(source['date'], entry.dayKey);
        }
        nightEarlierOriginals =
            sources.map((item) => item['entry_id']).toSet().length;
      } else {
        expect(nightClarification, 'insufficientEvidence');
        expect(offline.requestCount, 0);
      }
    }
    int maxDocumentedYears(Iterable<NarrativeThread> candidates) {
      var maximum = 0;
      for (final thread in candidates) {
        final years = thread.chain
            .where((item) => item.supportsProposal)
            .map((item) => item.evidence.date.year)
            .toSet()
            .length;
        if (years > maximum) maximum = years;
      }
      return maximum;
    }

    // The log contains aggregates only. No model receives the original diary text.
    print(jsonEncode({
      'snapshot_entries': entries.length,
      'snapshot_years': entries.map((item) => item.date.year).toSet().length,
      'verified_thread_count': threads.length,
      'max_driving_years': maxDocumentedYears(threads.where((item) =>
          item.type == NarrativeThreadType.event &&
          RegExp(r'学车|驾照|练车').hasMatch(item.name))),
      'max_relationship_years': maxDocumentedYears(threads
          .where((item) => item.type == NarrativeThreadType.relationship)),
      'stored_day_generator': daily!.generator,
      'day_prompt_candidate_threads': dailyThreads,
      'day_prompt_earlier_originals': dailyEarlierOriginals,
      'month_entry_count': monthly.entryCount,
      'year_entry_count': annual.entryCount,
      'profile_observations': profile.profile?.profileObservations.length ?? 0,
      'profile_prompt_candidate_threads': profileCandidateThreads,
      'profile_prompt_cited_originals': profileCandidateOriginals,
      'profile_prompt_preview_years': profilePreviewYears,
      'fact_source_count': matched,
      'thread_state_phases': threadPhases,
      'thread_state_originals': threadOriginals,
      if (nightEarlierOriginals != null)
        'night_prompt_originals': nightEarlierOriginals,
      if (nightClarification != null) 'night_clarification': nightClarification,
      'month_offline_provider_calls': monthlyProviderCalls,
      'sparse_month_prompt_distinct_earlier_originals': crossPeriodOriginals,
      'sparse_month_prompt_direct_previous_month_originals':
          directPreviousMonthOriginals,
      'sparse_month_prompt_earlier_months': earlierOriginalsByMonth,
      'sparse_year_prompt_current_originals': annualOriginalCount,
      'sparse_year_prompt_prior_threads': annualPriorThreads,
    }));
  },
      skip: snapshot == null
          ? 'Requires an explicitly selected local snapshot'
          : false);
}

class _OfflineClient extends AiClientService {
  _OfflineClient({this.onRequest, this.allowEmptyProfilePlan = false});

  final void Function(String)? onRequest;
  final bool allowEmptyProfilePlan;
  int requestCount = 0;

  @override
  Future<String> completeJson({
    required String systemPrompt,
    required String userPrompt,
    required int maxTokens,
    String? idempotencyKey,
    bool retryTransientFailures = true,
    bool requireJsonResponse = true,
  }) async {
    requestCount++;
    if (allowEmptyProfilePlan && systemPrompt.contains('规划原文回查')) {
      return '{"threads":[]}';
    }
    onRequest?.call(userPrompt);
    throw const AiClientException('离线验收',
        retryable: false, kind: AiClientErrorKind.connection);
  }
}
