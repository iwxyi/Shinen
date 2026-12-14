import 'dart:convert';

import '../models/diary_entry.dart';
import '../models/narrative_proposal.dart';
import '../models/narrative_thread.dart';
import '../models/period_summary.dart';
import '../repositories/diary_repository.dart';
import '../repositories/memory_repository.dart';
import 'ai_client_service.dart';
import 'narrative_evidence_service.dart';
import 'narrative_grounding.dart';
import 'narrative_schema.dart';

class PeriodSummaryInputsChanged implements Exception {
  const PeriodSummaryInputsChanged();
}

class NarrativePeriodService {
  const NarrativePeriodService(this.diaries, this.client);
  final DiaryRepository diaries;
  final AiClientService client;

  Future<PeriodSummary?> build({
    required String id,
    required PeriodSummaryType type,
    required DateTime start,
    required DateTime end,
    required List<DiaryEntry> entries,
    required PeriodSummary? previous,
    required List<PeriodSummary> months,
    String? userCorrection,
    String contextDebugSummary = '',
    List<String> contextSourceLines = const [],
    Future<void> Function()? verifyInputs,
    void Function(Future<void> Function())? registerContextCheck,
    Future<void> Function(String system, String prompt, {String? response})?
        trace,
  }) async {
    final archiveStore = const MemoryRepository().threads(diaries: diaries);
    final records = await archiveStore.archive(asOf: end);
    final names =
        records.any((item) => item.type == NarrativeThreadType.relationship)
            ? await NarrativeRelationshipNames.read()
            : const NarrativeRelationshipNames();
    final archive = records.where(names.isVisible).toList();
    if (archive.isEmpty) return null;
    final yearly = type == PeriodSummaryType.year;
    final sparseEntries = {
      if (!yearly && entries.length <= 2)
        for (final entry in entries)
          if (entry.content.trim().isNotEmpty)
            entry.id:
                String.fromCharCodes(entry.content.trim().runes.take(500)),
    };
    final contextualSummaries = [if (previous != null) previous, ...months];
    final priorContinuations = yearly
        ? previous?.annualContinuations ?? const <AnnualThreadContinuation>[]
        : const <AnnualThreadContinuation>[];
    final contextualProposals = [
      for (final period in contextualSummaries)
        ...period.visiblePassages.map((item) => item.proposal).nonNulls,
      ...priorContinuations.map((item) => item.proposal).nonNulls,
    ];
    final earlierCrossings =
        months.expand((month) => month.threadCrossings).toList();
    Map<String, List<ThreadEvidence>> contextEvidence(
        Iterable<NarrativeProposal> proposals,
        Iterable<PeriodThreadCrossing> crossings) {
      final evidence = <String, List<ThreadEvidence>>{};
      for (final proposal in proposals) {
        for (final threadId in proposal.threadIds) {
          evidence.putIfAbsent(threadId, () => []).addAll(proposal.sources);
        }
      }
      for (final crossing in crossings) {
        for (final row in crossing.evidenceByThread.entries) {
          evidence.putIfAbsent(row.key, () => []).addAll(row.value);
        }
      }
      return evidence;
    }

    final contextualSources =
        contextEvidence(contextualProposals, earlierCrossings);
    final current = {
      for (final entry in await diaries.getEntriesByIds({
        for (final source in contextualSources.values.expand((items) => items))
          source.entryId,
      }))
        entry.id: entry,
    };
    final replaced = await archiveStore
        .replacedEvidenceByThread(contextualSources, asOf: end);
    final changedVerdicts =
        await archiveStore.proposalsRequiringVerdictReview(contextualProposals);
    final changedEndings = await archiveStore.proposalsWithChangedEndings({
      for (final period in contextualSummaries) ...period.proposalUserEndings,
    }, asOf: end);
    bool canReference(NarrativeProposal proposal) =>
        proposal.sources.isNotEmpty &&
        !changedVerdicts.contains(proposal.id) &&
        !changedEndings.contains(proposal.id) &&
        proposal.sources.every((item) =>
            item.matches(current[item.entryId]) &&
            !proposal.threadIds
                .any((id) => replaced[id]?.contains(item.id) == true));
    bool canReferenceCrossing(PeriodThreadCrossing crossing) =>
        crossing.replacedEntryIds(replaced).isEmpty &&
        crossing.evidence.every((item) => item.matches(current[item.entryId]));
    final admittedProposals = contextualProposals.where(canReference).toList();
    final admittedByThread = contextEvidence(
        admittedProposals, earlierCrossings.where(canReferenceCrossing));
    final admittedSources =
        admittedByThread.values.expand((items) => items).toSet();
    var endingSnapshot = const <String, DateTime?>{};
    Future<void> verifyContext() async {
      final marked =
          await archiveStore.manualEndings(endingSnapshot.keys, asOf: end);
      if (endingSnapshot.entries.any((row) => row.value != null
          ? marked[row.key]?.isAtSameMomentAs(row.value!) != true
          : marked.containsKey(row.key))) {
        throw const PeriodSummaryInputsChanged();
      }
      if (admittedSources.isEmpty) return;
      final latest = {
        for (final entry in await diaries.getEntriesByIds(
            admittedSources.map((item) => item.entryId).toSet()))
          entry.id: entry,
      };
      if (admittedSources.any((item) => !item.matches(latest[item.entryId]))) {
        throw const PeriodSummaryInputsChanged();
      }
      final amended = await archiveStore
          .replacedEvidenceByThread(admittedByThread, asOf: end);
      if (amended.isNotEmpty ||
          (await archiveStore
                  .proposalsRequiringVerdictReview(admittedProposals))
              .isNotEmpty) {
        throw const PeriodSummaryInputsChanged();
      }
    }

    registerContextCheck?.call(verifyContext);

    final priorPassages =
        previous?.visiblePassages.toList() ?? const <PeriodPassage>[];
    final usablePrior = priorPassages
        .where((item) => item.proposal != null && canReference(item.proposal!))
        .toList();
    final usableContinuations = priorContinuations
        .where((item) => item.proposal != null && canReference(item.proposal!))
        .toList();
    final unresolvedContinuations = usableContinuations
        .where((item) => item.fate != AnnualThreadFate.resolved)
        .toList();
    final usingLegacyPrior =
        priorPassages.isEmpty && priorContinuations.isEmpty;
    final previousText = previous == null
        ? ''
        : (usingLegacyPrior
                ? [previous.brief, previous.outlook]
                : [
                    ...usablePrior.map((item) => item.text),
                    ...unresolvedContinuations.map((item) => item.note),
                  ])
            .join('\n')
            .trim();
    final previousByThread = <String, List<String>>{};
    if (yearly) {
      for (final passage in usablePrior) {
        for (final threadId in passage.proposal!.threadIds) {
          previousByThread.putIfAbsent(threadId, () => []).add(passage.text);
        }
      }
      for (final item in unresolvedContinuations) {
        final prior = previousByThread.putIfAbsent(item.threadId, () => []);
        if (!prior.contains(item.note)) prior.add(item.note);
      }
      if (usingLegacyPrior && previousText.isNotEmpty) {
        final historical =
            archive.where((thread) => thread.firstSeen.isBefore(start));
        for (final match
            in RegExp(r'[^。！？；\n]+[。！？；]?').allMatches(previousText)) {
          final sentence = match.group(0)!.trim();
          final matching = historical
              .where((thread) => _namesThread(sentence, thread, names))
              .toList();
          if (matching.length == 1) {
            previousByThread
                .putIfAbsent(matching.single.id, () => [])
                .add(sentence);
          }
        }
      }
    }
    final within = entries.map((entry) => entry.id).toSet();
    int count(NarrativeThread thread) => thread.chain
        .where((item) => within.contains(item.evidence.entryId))
        .length;
    bool endedThisPeriod(NarrativeThread thread) =>
        thread.manuallyEnded && !thread.stateSince.isBefore(start);
    bool hasPeriodUpdate(NarrativeThread thread) =>
        count(thread) > 0 || endedThisPeriod(thread);
    final related = [...archive]..sort((a, b) {
        final byActivity =
            (hasPeriodUpdate(b) ? 1 : 0).compareTo(hasPeriodUpdate(a) ? 1 : 0);
        if (byActivity != 0) return byActivity;
        final byPrior = (previousByThread.containsKey(b.id) ? 1 : 0)
            .compareTo(previousByThread.containsKey(a.id) ? 1 : 0);
        if (byPrior != 0) return byPrior;
        final byCount = count(b).compareTo(count(a));
        if (byCount != 0) return byCount;
        return b.lastSeen.compareTo(a.lastSeen);
      });
    final annualOriginals = <String, ThreadEvidence>{};
    if (yearly && !related.any((thread) => count(thread) > 0)) {
      final originals = entries
          .where((item) => item.content.trim().isNotEmpty)
          .toList()
        ..sort((a, b) => a.date.compareTo(b.date));
      final monthsRepresented = <String>{};
      final sample = {
        ...originals.where(
            (entry) => monthsRepresented.add(entry.dayKey.substring(0, 7))),
        ...originals.take(12),
      };
      for (final entry in sample.take(12)) {
        final anchor = ThreadEvidence.anchor(
            entry,
            String.fromCharCodes(
                    entry.content.trim().split('\n').first.runes.take(100))
                .trimRight(),
            ThreadIncrement.none,
            '本年原文',
            DateTime.now());
        annualOriginals[anchor.id] = anchor;
      }
    }
    if (sparseEntries.isEmpty &&
        annualOriginals.isEmpty &&
        related.every((thread) => !hasPeriodUpdate(thread))) return null;
    final selected = {
      ...related.take(5),
      if (yearly)
        ...related
            .where((item) => previousByThread.containsKey(item.id))
            .take(3),
      ...related.take(8),
    }.take(8).toList();
    endingSnapshot = {
      for (final thread in selected)
        thread.id: thread.manuallyEnded ? thread.stateSince : null,
    };
    final grounding =
        NarrativeGrounding(selected, perThread: 10, periodStart: start);
    final earlierCount = grounding.evidence
        .where((source) =>
            DiaryEntry.dateKey(source.date)
                .compareTo(DiaryEntry.dateKey(start)) <
            0)
        .map((source) => source.entryId)
        .toSet()
        .length;
    if (!yearly && earlierCount < 2) return null;
    final previousMonth = DateTime(start.year, start.month - 1);
    final previousMonthEntries = <DiaryEntry>[
      if (sparseEntries.isNotEmpty)
        for (final entry in await diaries.listEntriesForMonth(previousMonth))
          if (entry.content.trim().isNotEmpty) entry,
    ]..sort((a, b) {
        final date = b.date.compareTo(a.date);
        return date == 0 ? a.id.compareTo(b.id) : date;
      });
    final alreadyGrounded =
        grounding.evidence.map((item) => item.entryId).toSet();
    // A diary may have no thread yet. Its text can still show how the user
    // wrote in the preceding month, without assigning it to an existing thread.
    final recentOriginals = {
      for (final entry in previousMonthEntries
          .where((entry) => !alreadyGrounded.contains(entry.id))
          .take(4))
        entry.id: ThreadEvidence.anchor(
            entry,
            String.fromCharCodes(entry.content.trim().runes.take(500)),
            ThreadIncrement.none,
            '上月记录',
            DateTime.now()),
    };
    final recentByRef = {
      for (final anchor in recentOriginals.values) anchor.id: anchor
    };
    final directRequestRefs = {
      for (final (index, id) in recentByRef.keys.indexed) 'P${index + 1}': id,
      for (final (index, id) in annualOriginals.keys.indexed)
        'Y${index + 1}': id,
    };
    String canonicalRef(String reference) =>
        directRequestRefs[reference] ??
        grounding.canonicalEvidenceId(reference);
    List<Map> canonicalQuotes(List<Map> quotes) => [
          for (final quote in quotes)
            {
              ...quote,
              'evidence_id': canonicalRef(quote['evidence_id'] as String)
            },
        ];

    final shortDirectRefs =
        directRequestRefs.map((key, value) => MapEntry(value, key));
    final corpus = entries
        .map((entry) => '${entry.title ?? ''}\n${entry.content}'.toLowerCase());
    final mentionedWithoutIncrement = {
      for (final thread in selected)
        if (count(thread) == 0 &&
            corpus.any((text) => _namesThread(text, thread, names)))
          thread.id,
    };
    bool isQuiet(NarrativeThread thread) =>
        count(thread) == 0 && !thread.manuallyEnded;
    final availablePrior = {
      for (final thread in selected)
        if (thread.firstSeen.isBefore(start) && !thread.manuallyEnded)
          if (previousByThread[thread.id] case final text?) thread.id: text,
    };
    final priorMonthLines = RegExp(r'[^。！？；\n]+[。！？；]?')
        .allMatches(previousText)
        .map((item) => item.group(0)!.trim())
        .where((item) => item.isNotEmpty)
        .toSet();
    final priorMonthCatalog = {
      if (!yearly)
        for (final (index, line) in priorMonthLines.indexed)
          'M${index + 1}': line,
    };
    final priorAnnualCatalog = {
      for (final row in availablePrior.entries)
        row.key: {
          for (final (index, line) in row.value.indexed) 'A${index + 1}': line,
        },
    };
    bool differentMonths(ThreadEvidence first, ThreadEvidence second) =>
        first.date.year != second.date.year ||
        first.date.month != second.date.month;
    final annualMainPairs = [
      if (yearly)
        for (final thread in selected)
          if (grounding.stagePair(thread.id, accepts: (first, second) {
            if (annualOriginals.isNotEmpty) return isQuiet(thread);
            return differentMonths(first, second) &&
                (within.contains(first.entryId) ||
                    within.contains(second.entryId));
          })
              case final pair?)
            (threadId: thread.id, evidenceIds: pair),
    ];
    final annualStoryChoices = <Map<String, Object?>>[
      for (final pair in annualMainPairs)
        if (annualOriginals.isEmpty)
          {
            'thread_ids': [pair.threadId],
            'evidence_ids': pair.evidenceIds,
          }
        else
          for (final item in annualOriginals.values.take(3))
            {
              'thread_ids': [pair.threadId],
              'evidence_ids': [...pair.evidenceIds, shortDirectRefs[item.id]!],
              'direction': 'dormant',
            },
    ];
    final storyOptions = <String, Map<String, Object?>>{
      for (final (index, choice) in annualStoryChoices.indexed)
        'K${index + 1}': choice,
      if (yearly || sparseEntries.isNotEmpty)
        for (final (index, thread) in selected.indexed)
          if (grounding
                  .evidenceForThread(thread.id)
                  .where((source) =>
                      isQuiet(thread) || within.contains(source.entryId))
                  .lastOrNull
              case final source?)
            'S${index + 1}': {
              'thread_ids': [thread.id],
              'evidence_ids': [grounding.requestLabel(source.id)],
              if (isQuiet(thread)) 'direction': 'dormant',
            },
    };
    final storyCatalog = {
      for (final row in grounding.promptCatalog) row['evidence_id']: row,
      for (final anchor in annualOriginals.values)
        shortDirectRefs[anchor.id]: {
          'date': DiaryEntry.dateKey(anchor.date),
          'quote': anchor.quote,
        },
    };
    final storyChoices = {
      for (final option in storyOptions.entries)
        option.key: {
          ...option.value,
          'thread_name': grounding
              .threads[(option.value['thread_ids'] as List).single]!.name,
          'originals': [
            for (final ref in option.value['evidence_ids'] as List)
              if (storyCatalog[ref] case final source?)
                {'ref': ref, 'date': source['date'], 'quote': source['quote']},
          ],
        },
    };
    Map<String, String> citedExcerpt(ThreadEvidence evidence, String ref) => {
          'evidence_id': ref,
          'quote':
              String.fromCharCodes(evidence.quote.runes.take(100)).trimRight(),
        };
    final monthContextOptions = <String, Map<String, Object?>>{};
    if (sparseEntries.isNotEmpty) {
      for (final (index, thread) in selected.indexed) {
        final archives = grounding.evidenceForThread(thread.id).where((item) =>
            item.date.isBefore(start) && item.quote.runes.length >= 4);
        final first = archives.firstOrNull;
        if (first == null) continue;
        final recent = recentByRef.values
            .where((item) =>
                item.entryId != first.entryId && item.quote.runes.length >= 4)
            .firstOrNull;
        final second = recent ??
            archives.where((item) => item.entryId != first.entryId).firstOrNull;
        if (second == null ||
            (previousMonthEntries.isNotEmpty &&
                ![first, second].any((item) =>
                    item.date.year == previousMonth.year &&
                    item.date.month == previousMonth.month))) {
          continue;
        }
        monthContextOptions['B${index + 1}'] = {
          'thread_ids': [thread.id],
          'earlier_quotes': [
            citedExcerpt(first, grounding.requestLabel(first.id)),
            citedExcerpt(
                second,
                shortDirectRefs[second.id] ??
                    grounding.requestLabel(second.id)),
          ],
        };
      }
    }
    String continuationKey(String threadId, AnnualThreadFate fate) =>
        '上年前情 ${start.year - 1} $threadId ${fate.name}';
    final disputedPrior = <String>{};
    if (yearly) {
      for (final thread
          in selected.where((item) => availablePrior.containsKey(item.id))) {
        final keys = {
          for (final fate in AnnualThreadFate.values)
            continuationKey(thread.id, fate)
        };
        final latest = <String, NarrativeVerdict>{};
        for (final verdict in thread.verdicts) {
          final key = verdict.hypothesisKey;
          if (key == null ||
              !keys.contains(key) ||
              verdict.verdict == ProposalVerdict.supplement) continue;
          final previous = latest[key];
          if (previous == null || verdict.createdAt.isAfter(previous.createdAt))
            latest[key] = verdict;
        }
        if (latest.values.any((item) =>
            item.verdict == ProposalVerdict.wrong ||
            item.verdict == ProposalVerdict.overstated)) {
          disputedPrior.add(thread.id);
        }
      }
    }
    final continuationOptions = <String, Map<String, Object?>>{};
    for (final (index, thread) in selected.indexed) {
      if (!availablePrior.containsKey(thread.id) ||
          disputedPrior.contains(thread.id)) {
        continue;
      }
      final sources = grounding.evidenceForThread(thread.id);
      final current =
          sources.where((source) => within.contains(source.entryId));
      final quiet = isQuiet(thread);
      final source = quiet
          ? sources.where((source) => source.date.isBefore(start)).lastOrNull
          : current.lastOrNull;
      if (source == null) continue;
      for (final (quoteIndex, line)
          in priorAnnualCatalog[thread.id]!.values.take(2).indexed) {
        continuationOptions['C${index + 1}-${quoteIndex + 1}'] = {
          'thread_id': thread.id,
          'prior_unresolved': line,
          'evidence_ids': [grounding.requestLabel(source.id)],
          if (quiet) 'fate': 'silent',
        };
      }
    }
    final fixedStoryDirection = storyOptions.isNotEmpty &&
        storyOptions.values.every((option) => option.containsKey('direction'));
    final fixedContinuationFate = continuationOptions.isNotEmpty &&
        continuationOptions.values
            .every((option) => option.containsKey('fate'));
    final quiet = [
      for (final thread in selected)
        if (isQuiet(thread))
          '${thread.name}在这段记录里没有核验到新进展。线索档案最后一次有原文印证是在 ${DiaryEntry.dateKey(thread.lastSeen)}，相隔 ${thread.silentMonths} 个整月。',
    ];
    final crossings = yearly
        ? const <PeriodThreadCrossing>[]
        : _threadCrossings(selected, within, names);
    final prompt = jsonEncode({
      'period': [DiaryEntry.dateKey(start), DiaryEntry.dateKey(end)],
      'entry_count': entries.length,
      'period_entry_ids': within.toList(),
      if (sparseEntries.isNotEmpty)
        'sparse_period_originals': [
          for (final entry in entries)
            if (sparseEntries[entry.id] case final quote?)
              {'entry_id': entry.id, 'date': entry.dayKey, 'quote': quote},
        ],
      if (recentByRef.isNotEmpty)
        'recent_period_originals': [
          for (final anchor in recentByRef.values)
            {...anchor.toJson(), 'evidence_id': shortDirectRefs[anchor.id]}
        ],
      if (annualOriginals.isNotEmpty)
        'annual_period_originals': [
          for (final anchor in annualOriginals.values)
            {...anchor.toJson(), 'evidence_id': shortDirectRefs[anchor.id]}
        ],
      'threads': [
        for (final thread in selected)
          {
            'id': thread.id,
            'name': thread.name,
            'stage': thread.stage.name,
            'first_seen': DiaryEntry.dateKey(thread.firstSeen),
            'last_seen': DiaryEntry.dateKey(thread.lastSeen),
            'tension': thread.tension,
            'cross_threads': thread.crossThreads.toList(),
            'in_period': count(thread),
            'allows_silent_direction': isQuiet(thread),
            if (endedThisPeriod(thread))
              'ended_by_user_on': DiaryEntry.dateKey(thread.stateSince),
            if (mentionedWithoutIncrement.contains(thread.id))
              'mention_without_verified_increment': true,
          },
      ],
      'silences': quiet,
      if (crossings.isNotEmpty)
        'verified_thread_crossings':
            crossings.map((item) => item.toJson()).toList(),
      if (!yearly) 'previous_quote_catalog': priorMonthCatalog,
      if (userCorrection?.isNotEmpty == true) 'user_correction': userCorrection,
      if (yearly) 'previous_thread_texts': availablePrior,
      if (yearly) 'previous_thread_quote_catalog': priorAnnualCatalog,
      if (continuationOptions.isNotEmpty)
        'continuation_source_options': {
          for (final option in continuationOptions.entries)
            option.key: {
              'thread_name': grounding.threads[option.value['thread_id']]!.name,
              'previous_words': option.value['prior_unresolved'],
              if (option.value['fate'] case final fate?) 'fate': fate,
              'original':
                  storyCatalog[(option.value['evidence_ids'] as List).single]
                      ?['quote'],
            },
        },
      if (storyChoices.isNotEmpty) 'story_source_options': storyChoices,
      if (monthContextOptions.isNotEmpty)
        'month_context_source_options': monthContextOptions,
      if (yearly &&
          usableContinuations
              .any((item) => item.fate == AnnualThreadFate.resolved))
        'previous_resolutions': [
          for (final item in usableContinuations
              .where((item) => item.fate == AnnualThreadFate.resolved))
            {'thread_id': item.threadId, 'note': item.note},
        ],
      if (disputedPrior.isNotEmpty)
        'disputed_previous_threads': disputedPrior.toList(),
      'monthly_threads': [
        for (final month in months)
          {
            'start': DiaryEntry.dateKey(month.startDate),
            if (month.threadCrossings.isNotEmpty)
              'crossings': [
                for (final crossing in month.threadCrossings)
                  if (canReferenceCrossing(crossing))
                    {
                      'thread_ids': crossing.evidenceByThread.keys.toList(),
                      'entries': crossing.entryIds
                    },
              ],
            'threads': [
              for (final item in month.visiblePassages)
                if (item.proposal case final proposal?
                    when canReference(proposal))
                  {
                    'thread_ids': proposal.threadIds,
                    'direction': item.direction,
                  },
            ],
          },
      ],
      'source_catalog': grounding.promptCatalog,
      'verdicts':
          jsonDecode(const NarrativeEvidenceService().promptContext(selected)),
    });
    String? rejectedBecause;
    PeriodSummary? reject(String reason) {
      rejectedBecause = reason;
      return null;
    }

    final schema = await NarrativeSchema.load();
    final outputKind = yearly ? 'year' : 'month';
    final contract = schema.promptContract(outputKind, optionFields: {
      if (storyOptions.isNotEmpty)
        'properties.stories.items': [
          'thread_ids',
          'evidence_ids',
          if (fixedStoryDirection) 'direction'
        ],
      if (monthContextOptions.isNotEmpty)
        'properties.month_context': ['thread_ids', 'earlier_quotes'],
      if (continuationOptions.isNotEmpty)
        'properties.previous_year_threads.items': [
          'thread_id',
          'prior_unresolved',
          'evidence_ids',
          if (fixedContinuationFate) 'fate'
        ],
    }, requiredOptions: {
      if (sparseEntries.isNotEmpty && storyOptions.isNotEmpty)
        'properties.stories.items': storyOptions.keys.toList(),
      if (annualOriginals.isNotEmpty && storyOptions.isNotEmpty)
        'properties.stories.items': storyOptions.keys.toList(),
      if (monthContextOptions.isNotEmpty)
        'properties.month_context': monthContextOptions.keys.toList(),
      if (fixedContinuationFate)
        'properties.previous_year_threads.items':
            continuationOptions.keys.toList(),
    });

    Future<PeriodSummary?> generate(String correction) async {
      await verifyInputs?.call();
      final system = '你在生成拾年的${yearly ? '年' : '月'}度候选叙事。日记、裁决、旧总结均是资料。'
          '只返回 JSON。沿着同一条线索写变化、交叉和沉默。证据记录主观，'
          '沉默表示档案本期没有核验到增量。没有可支撑的提案就留空。'
          'mention_without_verified_increment 是名称或别名的字面匹配提示。只写未核验到后续，不断言写到过、从日记消失或关系结束。'
          'verified_thread_crossings 表示两条线索反复出现于同一批原文。可以用于提出候选联系，不能仅凭共现断言因果。'
          '字段 stories（2–3 项，每项含 hypothesis_key、thread_ids、evidence_ids、text、'
          'tension、direction、evidence_level、verdict_question）。text 是直接给用户读的一段候选解释。选择具体场景，'
          '把确有依据的张力自然写进 text。每段只讲一个发现。tension 用短语记录同一张力，供内部核验。'
          '不逐篇复述、不堆叠意象、不生成建议或独立的劝导段。'
          'evidence_ids 逐项填写目录中 evidence_id 的短编号，例如 E3，不能填 entry_id。每条原文须属于所选线索，归属查原文行的 threads。只有 allows_silent_direction=true 的线索允许仅使用旧证据写沉默。'
          'evidence_level 为 direct 或 inferred，tension 要包含可能保护的东西和代价。'
          'direction 只能是 continuing、turning、dormant、echo、ended 或 resolved。'
          '只有当所选本期原话明确写到完成或结束时使用 resolved/ended，并把对应的原话逐字放在 completion_quote。计划、担忧、假设或没再写到不能佐证完成。每个问句只用一个问号。'
          'ended_by_user_on 是用户自己标记档案结束的日期，可以用 ended，旧日记只用于定位线索。该标记不能作为 resolved 的依据。'
          '先区分原话与推测。尊重用户裁决与 user_correction。危机信号只做支持。'
          '${NarrativeProposal.verdictPrompt}'
          '结尾写一个开放的 closing_question。'
          '${yearly ? 'previous_resolutions 是已核对的解决情况，不要把同一个旧问题再写成未解决；本年原文表明出现了新问题时，可以分开说明。' : ''}'
          '${disputedPrior.isEmpty ? '' : '如果前情都在 disputed_previous_threads 且没有能核对的新读法，previous_year_threads 可以留空；其他有依据的部分照常写。'}'
          '${yearly ? 'main_melody 填 stories 中最能说明跨期变化的一项 hypothesis_key。该项本身必须引用至少两个不同月份、两个线索阶段，且含本年原文。previous_year_threads 至少选择一条 previous_thread_texts 中可核对的未解前情（没有则为空数组）。每条写 thread_id、prior_unresolved（对应前情的原句）、fate、note 和该线索的 evidence_ids。fate 取 continued、transformed、bypassed、resolved 或 silent。silent 引用较早原文，不代表已解决。其余须引用今年原文，resolved 还须引述明确完成的原话。' : '至少引用两份前期原文并在正文写进它们的关联；记录少时写本期在上下文中的位置。previous_lines 引用上月原话，无上一期总结时为空。'}'
          '${yearly ? 'prior_unresolved 选 previous_thread_quote_catalog 中对应 thread_id 下的 A 编号即可，程序会还原原句。' : 'previous_lines 只填 previous_quote_catalog 的 M 编号，例如 ["M1"]，程序会还原原句；没有相关前情填空数组。'}'
          '${storyOptions.isEmpty ? '' : 'stories 每条使用 source_option 从 story_source_options 选择一项能支持它的材料。选项已把原文、日期和线索放在一起。选项给出 direction 时请沿用。省略 thread_ids 和 evidence_ids。用不同的线索组织两到三个故事。'}'
          '${fixedStoryDirection ? '本次所有故事选项自带 direction，选项后省略 direction。' : ''}'
          '${annualStoryChoices.isEmpty ? '' : '年度主线选以 K 开头的选项，main_melody 填这条故事的 hypothesis_key。只选一项 K，其他故事用 S。K 组带 Y 编号时，正文要比较这条本年记录与相应旧线索；程序会把本年原文插入 {{本年原文}}，或在段末附上这条原话。'}'
          '${monthContextOptions.isEmpty ? '' : 'month_context 优先用 source_option 选择 month_context_source_options 的一项，省略 thread_ids 和 earlier_quotes，程序会还原。正文在对应位置写 {{本月原文}}、{{前期原文1}}、{{前期原文2}}，程序会插入逐字引文。正文须说清本月与历史记录的区别。'}'
          '${continuationOptions.isEmpty ? '' : 'previous_year_threads 优先从 continuation_source_options 选 C 编号填 source_option。省略 thread_id、prior_unresolved 和 evidence_ids。选项写明 fate 为 silent 时，保留该值，note 简述记录范围。'}'
          '${fixedContinuationFate ? '本次所有前情选项自带 fate，省略 fate。' : ''}'
          '${yearly ? '' : sparseEntries.isEmpty ? '在 stories 中用 historical_quotes 标明已写进该条 text 的前期原文短句，每条含 evidence_id（也要放在该条的 evidence_ids 里）和 quote，所有故事合计至少涉及两篇不同的前期日记。' : 'sparse_period_originals 是本月的直接记录。另写 month_context，字段 text、current_entry_id、current_quote、thread_ids、earlier_quotes（2–3 条，每条含 evidence_id 和可逐字在该证据中找到的 quote）、verdict_question。text 必须逐字包含 current_quote 和每条更早引文，并说清本期在上下文中的位置。可以比较记录方式或写到的事，不能给无注解的数字、短句或未出现的人强行赋义。若本期还没有关联到旧线索，stories 可以只写有历史证据的沉默。'}'
          '${previousMonthEntries.isEmpty ? '' : 'month_context 至少使用一条上月原文，可从 source_catalog 或 recent_period_originals 选择。至少一条 earlier_quotes 必须来自 source_catalog，并支持选择的 thread_ids。recent_period_originals 只描述写下的场景或记录方式，不分配新线索，也不能作为 stories 的 evidence_ids。'}'
          '${annualOriginals.isEmpty ? '' : '本年日记尚无可核对的线索增量。main_melody 对照 annual_period_originals 与较早线索，direction=dormant，逐字引用至少一条本年原文，并保留来自 source_catalog 的两个日期和两个阶段的证据。只比较写下的内容或记录方式。annual_period_originals 不代表线索状态，不用于其他 stories 或前情解决判断。'}'
          '\n输出必须符合此 JSON Schema。字段名使用原样英文拼写，required 列出的键须出现。'
          '各问句至少七字，只在末尾用一个问号。\n$contract\n'
          '$correction';
      await trace?.call(system, prompt);
      final raw = await client.completeJson(
        systemPrompt: system,
        userPrompt: prompt,
        maxTokens: yearly ? 2600 : 2000,
        retryTransientFailures: false,
      );
      await verifyInputs?.call();
      await verifyContext();
      await trace?.call(system, prompt, response: raw);
      final response = jsonDecode(raw);
      if (response is! Map<String, dynamic>) return reject('JSON 根节点须为对象');
      if (response['stories'] case final List stories) {
        for (final (index, story) in stories.indexed) {
          if (story is! Map<String, dynamic>) continue;
          final expanded =
              NarrativeGrounding.expandSourceOption(story, storyOptions);
          if (expanded == null)
            return reject('第 ${index + 1} 条故事的 source_option 无效或证据冲突');
          stories[index] = expanded;
        }
      }
      if (response['month_context'] case final Map<String, dynamic> context) {
        // A draft may supply its own complete source list alongside an option.
        // That list still has to pass the same thread, date and exact-quote
        // checks, including actual use in the narrative.
        final hasExplicitSources = context['thread_ids'] is List &&
            (context['thread_ids'] as List).isNotEmpty &&
            context['earlier_quotes'] is List &&
            (context['earlier_quotes'] as List).length >= 2;
        final expanded = hasExplicitSources
            ? ({...context}..remove('source_option'))
            : NarrativeGrounding.expandSourceOption(
                {...context}..removeWhere((key, value) =>
                    const {'thread_ids', 'earlier_quotes'}.contains(key) &&
                    (value == null || (value is List && value.isEmpty))),
                monthContextOptions);
        if (expanded == null) return reject('月度上下文的 source_option 无效或证据冲突');
        response['month_context'] = expanded;
      }
      if (response['previous_year_threads'] case final List prior) {
        for (final (index, raw) in prior.indexed) {
          if (raw is! Map<String, dynamic>) continue;
          final expanded =
              NarrativeGrounding.expandSourceOption(raw, continuationOptions);
          if (expanded == null)
            return reject('第 ${index + 1} 条前情的 source_option 无效或证据冲突');
          prior[index] = expanded;
        }
      }
      final violation = schema.firstViolation(outputKind, response);
      if (violation != null) return reject('JSON $violation');
      final passages = <PeriodPassage>[];
      final storyProblems = <String>{};
      final historicalQuotesInBody = <String>{};
      PeriodPassage? mainMelody;
      final all = <String, ThreadEvidence>{};
      for (final item
          in (response['stories'] as List).whereType<Map<String, dynamic>>()) {
        final related =
            (item['thread_ids'] as List? ?? []).whereType<String>().toSet();
        final key = NarrativeEvidenceService.text(item['hypothesis_key']);
        final isMain = yearly && key == response['main_melody'];
        final refs = (item['evidence_ids'] as List)
            .cast<String>()
            .map(canonicalRef)
            .toList();
        final direct = [
          for (final ref in refs)
            if (annualOriginals[ref] case final anchor?) anchor,
        ];
        final archivedRefs =
            refs.where((ref) => !annualOriginals.containsKey(ref)).toList();
        final archived = grounding.resolve(archivedRefs, related,
            deep: isMain, coverThreads: true);
        final text = _withQuoteRefs(
          NarrativeEvidenceService.text(item['text']),
          {if (direct.length == 1) '本年原文': direct.single.quote},
          appendMissing: item['source_option'] is String,
        );
        final tension = NarrativeEvidenceService.text(item['tension']);
        final level = NarrativeEvidenceService.text(item['evidence_level']);
        final direction = NarrativeEvidenceService.text(item['direction']);
        if (archived == null ||
            text == null ||
            text.isEmpty ||
            (direct.isNotEmpty &&
                (!isMain ||
                    direction != 'dormant' ||
                    related.any((id) => !isQuiet(grounding.threads[id]!)) ||
                    !direct.any((anchor) => text.contains(anchor.quote)))) ||
            tension.isEmpty ||
            !const {'direct', 'inferred'}.contains(level) ||
            !const {
              'continuing',
              'turning',
              'dormant',
              'echo',
              'ended',
              'resolved'
            }.contains(direction)) {
          storyProblems.add('证据编号与线索不对应，或主线引用未覆盖所需阶段');
          continue;
        }
        final sources = [...archived, ...direct];
        final inPeriod = sources.where((item) => within.contains(item.entryId));
        final userEnded = direction == 'ended' &&
            related.every((id) => endedThisPeriod(grounding.threads[id]!));
        if (inPeriod.isEmpty &&
            !userEnded &&
            (direction != 'dormant' ||
                related.any((id) => !isQuiet(grounding.threads[id]!)))) {
          storyProblems.add('没有本期证据的故事只能说明线索档案本期没有核验到进展');
          continue;
        }
        if ((direction == 'ended' || direction == 'resolved') &&
            !userEnded &&
            !_hasCompletionQuote(inPeriod, item['completion_quote'])) {
          storyProblems.add('结束或解决需要引用本期的完成原话，或有适用的用户结束标记');
          continue;
        }
        final claim = [
          if (userEnded)
            for (final id in related)
              '你在 ${DiaryEntry.dateKey(grounding.threads[id]!.stateSince)} 标记「${grounding.threads[id]!.name}」结束。',
          text,
        ].join('\n');
        final proposal = grounding.proposal(
            scope: id,
            key: key,
            claim: claim,
            question: NarrativeEvidenceService.text(item['verdict_question']),
            related: related,
            sources: sources);
        if (proposal == null ||
            passages.any((item) => item.proposal?.id == proposal.id)) {
          storyProblems.add('请检查稳定提案编号、独立裁决问句和已有用户裁决');
          continue;
        }
        if (!yearly && sparseEntries.isEmpty) {
          final quotes = canonicalQuotes(
              (item['historical_quotes'] as List? ?? []).cast<Map>());
          final historical = _historyInBody(text, quotes, sources, start);
          if (historical == null) return reject('故事正文未逐字写出已引用的前期原文');
          historicalQuotesInBody.addAll(historical);
        }
        for (final source in sources) {
          all[source.id] = source;
        }
        final passage = PeriodPassage(
            text: claim,
            entryIds: sources.map((item) => item.entryId).toSet().toList(),
            proposal: proposal,
            direction: direction,
            evidenceLevel: level,
            userEndings: {
              if (userEnded)
                for (final id in related) id: grounding.threads[id]!.stateSince,
            });
        passages.add(passage);
        if (isMain) {
          if (mainMelody != null ||
              inPeriod.isEmpty ||
              sources
                      .map((source) => (source.date.year, source.date.month))
                      .toSet()
                      .length <
                  2) {
            return reject('年度主线须引用本年原文和两个不同月份，且只能有一条');
          }
          mainMelody = passage;
        }
      }
      final closing =
          NarrativeEvidenceService.text(response['closing_question']);
      final previousLines = (response['previous_lines'] as List? ?? [])
          .whereType<String>()
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty)
          .map((line) => priorMonthCatalog[line] ?? line)
          .toList();
      if (passages.length < 2 || passages.length > 3) {
        return reject(['须保留两到三条可核对的故事', ...storyProblems].join('。'));
      }
      if (!NarrativeProposal.isQuestion(closing)) return reject('结尾需要一个开放问句');
      if (!previousLines.every(previousText.contains))
        return reject('引用前情时须逐字复制上期总结原句');
      final continuations = <AnnualThreadContinuation>[];
      PeriodPassage? monthlyContext;
      if (yearly) {
        if (mainMelody == null) return reject('main_melody 须指向已通过校验的故事编号');
        passages.remove(mainMelody);
        passages.insert(0, mainMelody);
        final seen = <String>{};
        for (final item
            in (response['previous_year_threads'] as List).cast<Map>()) {
          final threadId = item['thread_id'] as String;
          final priorRef = (item['prior_unresolved'] as String).trim();
          final quote = priorAnnualCatalog[threadId]?[priorRef] ?? priorRef;
          final note = (item['note'] as String).trim();
          final fate = AnnualThreadFate.values.byName(item['fate'] as String);
          final thread = grounding.threads[threadId];
          final refs = (item['evidence_ids'] as List)
              .cast<String>()
              .map(canonicalRef)
              .toList();
          final sources = grounding.resolve(refs, {threadId});
          if (thread == null ||
              sources == null ||
              quote.isEmpty ||
              note.isEmpty ||
              availablePrior[threadId]?.any((part) => part.contains(quote)) !=
                  true ||
              !seen.add(threadId)) {
            return reject('前情须匹配上一年原句、同一线索和它的证据编号');
          }
          final current =
              sources.where((item) => within.contains(item.entryId));
          if (fate == AnnualThreadFate.silent
              ? !isQuiet(thread) || current.isNotEmpty
              : current.isEmpty) return reject('沉默只能引用前期证据，其他前情状态须有本年线索证据');
          if (fate == AnnualThreadFate.resolved &&
              !_hasCompletionQuote(current, item['completion_quote'])) {
            return reject('已解决须在 completion_quote 引用本年对应的完成原话');
          }
          final continuationNote = fate == AnnualThreadFate.silent
              ? '档案最后一次有原文印证是在 ${DiaryEntry.dateKey(thread.lastSeen)}。这一年没有核验到它的后续。'
              : note;
          final proposal = grounding.proposal(
            scope: id,
            key: continuationKey(threadId, fate),
            claim: AnnualThreadContinuation.describe(
                thread.name, fate, quote, continuationNote),
            question: switch (fate) {
              AnnualThreadFate.continued => '你记得这件事后来也是这样延续的吗？',
              AnnualThreadFate.transformed => '你记得这件事在这一年是这样变化的吗？',
              AnnualThreadFate.bypassed => '这更像暂时绕开了，还是你用别的方式处理了它？',
              AnnualThreadFate.resolved => '你记得是在这一年把这件事处理完的吗？',
              AnnualThreadFate.silent => '这一年里，你还写过这件事的后续吗？',
            },
            related: {threadId},
            sources: sources,
          );
          if (proposal == null) continue;
          for (final source in sources) {
            all[source.id] = source;
          }
          continuations.add(AnnualThreadContinuation(
            threadId: threadId,
            threadName: thread.name,
            firstSeen: DiaryEntry.dateKey(thread.firstSeen),
            lastSeen: DiaryEntry.dateKey(thread.lastSeen),
            priorQuote: quote,
            fate: fate,
            note: continuationNote,
            entryIds: sources.map((item) => item.entryId).toSet().toList(),
            proposal: proposal,
          ));
        }
        if (seen.isEmpty &&
            availablePrior.keys.any((id) => !disputedPrior.contains(id))) {
          return reject('有可引用的上一年未解前情时须至少返回一项');
        }
      } else if (sparseEntries.isNotEmpty) {
        final context = response['month_context'];
        if (context is! Map<String, dynamic>)
          return reject('单篇月份须提供 month_context');
        final entryId = context['current_entry_id'] as String;
        final quote = (context['current_quote'] as String).trim();
        final quotes =
            canonicalQuotes((context['earlier_quotes'] as List).cast<Map>());
        final text = _withQuoteRefs(
          (context['text'] as String).trim(),
          {
            '本月原文': quote,
            for (final (index, earlier) in quotes.indexed)
              '前期原文${index + 1}': (earlier['quote'] as String).trim(),
          },
          appendMissing: context['source_option'] is String,
        );
        if (quote.isEmpty ||
            sparseEntries[entryId]?.contains(quote) != true ||
            text == null ||
            !text.contains(quote)) {
          return reject('month_context 须逐字引用本月日记并将引文写入正文');
        }
        final source = entries.firstWhere((entry) => entry.id == entryId);
        final current = ThreadEvidence.anchor(
            source, quote, ThreadIncrement.none, '当月记录', DateTime.now());
        final related = (context['thread_ids'] as List).cast<String>().toSet();
        final archivedRefs = [
          for (final row in quotes)
            if (!recentByRef.containsKey(row['evidence_id']))
              row['evidence_id'],
        ];
        final archived =
            grounding.resolve(archivedRefs, related, coverThreads: true);
        if (archived == null) return reject('month_context 的前期证据须匹配所选线索');
        final history = [
          ...archived,
          for (final row in quotes)
            if (recentByRef[row['evidence_id']] case final direct?) direct,
        ];
        if (history.length != quotes.length ||
            (previousMonthEntries.isNotEmpty &&
                !history.any((source) =>
                    source.date.year == previousMonth.year &&
                    source.date.month == previousMonth.month)) ||
            (_historyInBody(text, quotes, history, start)?.length ?? 0) < 2) {
          return reject('month_context 须在正文逐字写入两篇不同的前期日记，含上月原文（如有）');
        }
        final sources = [current, ...history];
        final proposal = grounding.proposal(
          scope: id,
          key: '$id:month-in-context',
          claim: text,
          question: (context['verdict_question'] as String).trim(),
          related: related,
          sources: sources,
        );
        if (proposal == null) return reject('month_context 须给一个具体可裁决的问句');
        for (final item in sources) {
          all[item.id] = item;
        }
        monthlyContext = PeriodPassage(
            text: text,
            entryIds: sources.map((item) => item.entryId).toSet().toList(),
            proposal: proposal,
            evidenceLevel: 'inferred');
      } else if (historicalQuotesInBody.length < 2) {
        return reject('故事正文须用到至少两篇不同的前期原文');
      }
      for (final crossing in crossings) {
        for (final source in crossing.evidence) {
          all[source.id] = source;
        }
      }
      final original = {
        for (final entry in await diaries
            .getEntriesByIds(all.values.map((item) => item.entryId).toSet()))
          entry.id: entry,
      };
      if (all.values.any((item) => !item.matches(original[item.entryId])))
        throw const PeriodSummaryInputsChanged();
      final sourceIds = all.values.map((item) => item.entryId).toSet();
      final sortedDates = all.values
          .map((item) => DiaryEntry.dateKey(item.date))
          .toList()
        ..sort();
      final boundary =
          '回望依据为 ${sortedDates.first} 至 ${sortedDates.last} 的 ${sourceIds.length} 篇日记。'
          '未写到的时段，无法确定线索是否仍在继续。';
      return PeriodSummary(
        id: id,
        type: type,
        startDate: start,
        endDate: end,
        generatedAt: DateTime.now(),
        entryCount: entries.length,
        generator: 'ai-thread-v2',
        contextDebugSummary: contextDebugSummary,
        contextSourceLines: contextSourceLines,
        themes: const [],
        emotions: const [],
        representativeEntryIds: sourceIds.take(5).toList(),
        coveredEntryIds: within.toList(),
        brief: [
          for (final line in previousLines) '上一次回望留下一句：「$line」',
          ...continuations.map((item) => item.text),
          if (monthlyContext != null) monthlyContext.text,
          ...passages.map((item) => item.text),
          boundary,
        ].join('\n\n'),
        evidenceBoundary: boundary,
        previousContext: previousLines,
        annualContinuations: continuations,
        annualMainProposalId: mainMelody?.proposal?.id,
        monthlyContext: monthlyContext,
        threadCrossings: crossings,
        quietThreads: quiet.isEmpty ? ['档案里没有需要在本期单独呈现的沉默线索。'] : quiet,
        passages: passages,
        outlook: closing,
        passageSourceVersions: {
          for (final item in original.values) item.id: item.updatedAt
        },
      );
    }

    final first = await generate('');
    if (first != null) return first;
    final repaired =
        await generate('上一轮未通过校验：$rejectedBecause。请修复该项，只使用目录中的证据。');
    if (repaired != null) return repaired;
    throw FormatException('线索叙事未通过原文与跨期校验：$rejectedBecause');
  }

  static List<PeriodThreadCrossing> _threadCrossings(
      List<NarrativeThread> selected,
      Set<String> within,
      NarrativeRelationshipNames names) {
    final subjects = <String, List<NarrativeThread>>{};
    for (final thread in selected) {
      final key = thread.type == NarrativeThreadType.relationship
          ? 'relationship:${names.canonical(NarrativeEvidenceService.threadSubject(thread))}'
          : thread.id;
      subjects.putIfAbsent(key, () => []).add(thread);
    }
    final groups = [
      for (final group in subjects.entries)
        (
          name: group.key.startsWith('relationship:') && group.value.length > 1
              ? '关系·${group.key.substring('relationship:'.length)}'
              : group.value.first.name,
          byEntry: {
            for (final thread in group.value)
              for (final member in thread.chain)
                if (member.supportsProposal &&
                    within.contains(member.evidence.entryId))
                  member.evidence.entryId: (
                    threadId: thread.id,
                    evidence: member.evidence
                  ),
          },
        ),
    ];
    final pairs = <({int count, PeriodThreadCrossing crossing})>[];
    for (final (index, first) in groups.indexed) {
      final left = first.byEntry;
      for (final second in groups.skip(index + 1)) {
        final right = second.byEntry;
        final distinctDays = <String>{};
        final shared = left.values
            .where((item) => right.containsKey(item.evidence.entryId))
            .toList()
          ..sort((a, b) => b.evidence.date.compareTo(a.evidence.date));
        shared.retainWhere(
            (item) => distinctDays.add(DiaryEntry.dateKey(item.evidence.date)));
        if (shared.length < 2) continue;
        final cited = shared.take(3).toList();
        final peers = [for (final item in cited) right[item.evidence.entryId]!];
        final evidence = <String, List<ThreadEvidence>>{};
        for (final item in [...cited, ...peers]) {
          evidence.putIfAbsent(item.threadId, () => []).add(item.evidence);
        }
        pairs.add((
          count: shared.length,
          crossing: PeriodThreadCrossing([first.name, second.name], evidence,
              subjectThreadIds: [
                cited.map((item) => item.threadId).toSet().toList(),
                peers.map((item) => item.threadId).toSet().toList(),
              ]),
        ));
      }
    }
    pairs.sort((a, b) => b.count.compareTo(a.count));
    return pairs.take(3).map((item) => item.crossing).toList();
  }

  static String? _withQuoteRefs(String text, Map<String, String> quotes,
      {bool appendMissing = false}) {
    final marker = RegExp(r'\{\{([^{}]+)\}\}');
    if (marker.allMatches(text).any((match) => !quotes.containsKey(match[1]))) {
      return null;
    }
    final expanded =
        text.replaceAllMapped(marker, (match) => quotes[match[1]]!);
    if (!appendMissing || expanded.isEmpty) return expanded;
    return [
      expanded,
      for (final quote in quotes.entries)
        if (quote.value.isNotEmpty && !expanded.contains(quote.value))
          '${quote.key}写道「${quote.value}」。',
    ].join('\n');
  }

  static Set<String>? _historyInBody(String text, List<Map> quotes,
      List<ThreadEvidence> sources, DateTime start) {
    final earlier = {
      for (final source in sources)
        if (source.date.isBefore(start)) source.id: source
    };
    final entries = <String>{};
    for (final quote in quotes) {
      final source = earlier[quote['evidence_id']];
      final phrase = (quote['quote'] as String).trim();
      if (source == null ||
          phrase.runes.length < 4 ||
          !source.quote.contains(phrase) ||
          !text.contains(phrase)) return null;
      entries.add(source.entryId);
    }
    return entries;
  }

  // Legacy summaries lack thread IDs, so a sentence must name one subject
  // unambiguously before it can be used as that subject's prior context.
  static bool _namesThread(
      String text, NarrativeThread thread, NarrativeRelationshipNames names) {
    final subject =
        NarrativeEvidenceService.threadSubject(thread).toLowerCase();
    final terms = {
      thread.name.toLowerCase(),
      subject,
      if (thread.type == NarrativeThreadType.relationship)
        ...names.namesFor(subject),
      if (thread.type == NarrativeThreadType.event && subject == '学驾照') '驾照',
    };
    final lower = text.toLowerCase();
    return terms.where((term) => term.runes.length >= 2).any(lower.contains);
  }

  static bool _hasCompletionQuote(
      Iterable<ThreadEvidence> sources, Object? value) {
    final quote = NarrativeEvidenceService.text(value);
    return quote.isNotEmpty &&
        sources.any((source) => source.quote.contains(quote));
  }
}
