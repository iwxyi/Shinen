import '../models/ai_profile.dart';
import '../models/ai_context_package.dart';
import '../models/calendar_memory.dart';
import '../models/ai_retrieval_trace.dart';
import '../models/diary_entry.dart';
import '../models/diary_insight.dart';
import '../models/entry_summary.dart';
import '../models/memory_entry.dart';
import '../models/memory_retrieval_result.dart';
import '../models/stone_task.dart';
import '../repositories/ai_retrieval_trace_repository.dart';
import '../repositories/ai_feedback_repository.dart';
import '../repositories/diary_repository.dart';
import '../repositories/entry_summary_repository.dart';
import '../repositories/insight_repository.dart';
import '../repositories/memory_repository.dart';
import '../repositories/ai_profile_preference_repository.dart';
import '../repositories/stone_task_repository.dart';
import '../repositories/calendar_memory_repository.dart';
import 'profile_projection_service.dart';
import 'ai_search_service.dart';
import 'ai_user_profile_service.dart';
import 'lunar_calendar_service.dart';

class AiContextBuilder {
  const AiContextBuilder({
    DiaryRepository? diaryRepository,
    EntrySummaryRepository? summaryRepository,
    MemoryRepository? memoryRepository,
    InsightRepository? insightRepository,
    StoneTaskRepository? stoneTaskRepository,
    CalendarMemoryRepository? calendarMemoryRepository,
    AiProfilePreferenceRepository? profilePreferenceRepository,
    ProfileProjectionService? profileProjectionService,
    AiSearchService? searchService,
    AiUserProfileService? userProfileService,
    LunarCalendarService? lunarCalendarService,
    AiRetrievalTraceRepository? retrievalTraceRepository,
    AiFeedbackRepository? feedbackRepository,
  })  : _diaryRepository = diaryRepository ?? const DiaryRepository(),
        _summaryRepository =
            summaryRepository ?? const EntrySummaryRepository(),
        _memoryRepository = memoryRepository ?? const MemoryRepository(),
        _insightRepository = insightRepository ?? const InsightRepository(),
        _stoneTaskRepository =
            stoneTaskRepository ?? const StoneTaskRepository(),
        _calendarMemoryRepository =
            calendarMemoryRepository ?? const CalendarMemoryRepository(),
        _profilePreferenceRepository = profilePreferenceRepository ??
            const AiProfilePreferenceRepository(),
        _profileProjectionService =
            profileProjectionService ?? const ProfileProjectionService(),
        _searchService = searchService ?? const AiSearchService(),
        _userProfileService =
            userProfileService ?? const AiUserProfileService(),
        _lunarCalendarService =
            lunarCalendarService ?? const LunarCalendarService(),
        _retrievalTraceRepository =
            retrievalTraceRepository ?? const AiRetrievalTraceRepository(),
        _feedbackRepository =
            feedbackRepository ?? const AiFeedbackRepository();

  final DiaryRepository _diaryRepository;
  final EntrySummaryRepository _summaryRepository;
  final MemoryRepository _memoryRepository;
  final InsightRepository _insightRepository;
  final StoneTaskRepository _stoneTaskRepository;
  final CalendarMemoryRepository _calendarMemoryRepository;
  final AiProfilePreferenceRepository _profilePreferenceRepository;
  final ProfileProjectionService _profileProjectionService;
  final AiSearchService _searchService;
  final AiUserProfileService _userProfileService;
  final LunarCalendarService _lunarCalendarService;
  final AiRetrievalTraceRepository _retrievalTraceRepository;
  final AiFeedbackRepository _feedbackRepository;

  static const _todayMemoryLimit = 8;
  static const _diaryEvidenceLimit = 4;

  Future<
      ({
        MemoryEntry? profile,
        List<DiaryInsight> recentInsights,
        Map<String, String> userCorrections
      })> buildCompanionContinuity() async {
    final entries = await _diaryRepository.recentEntries(limit: 5);
    final insights = <DiaryInsight>[];
    for (final entry in entries) {
      final insight = await _insightRepository.getInsight(entry.id);
      if (insight != null) insights.add(insight);
      if (insights.length == 3) break;
    }
    return (
      profile: await _userProfileService.currentProfile(),
      recentInsights: insights,
      userCorrections: await _userCorrections(entries.map((item) => item.id)),
    );
  }

  Future<AiContextPackage> buildForTodayInsight(DiaryEntry entry) async {
    final dates = await _diaryRepository.listEntryDates();
    final sameDay =
        await _diaryRepository.earlierEntriesOnSameDay(entry, dates);
    bool earlierSource(String id) {
      final day = dates[id];
      return day != null &&
          (day.compareTo(entry.dayKey) < 0 || sameDay.contains(id));
    }

    bool earlierMemory(MemoryEntry memory) =>
        !memory.date.isAfter(entry.date) &&
        memory.allSourceEntryIds.every((id) => dates.containsKey(id)
            ? earlierSource(id)
            : memory.date.isBefore(entry.date));
    final recentEntries = await _diaryRepository.recentEntries(
        limit: 5, excludingId: entry.id, beforeEntry: entry);
    final recentSummaries = await _recentSummaries(recentEntries);
    final recentInsights = <DiaryInsight>[];
    for (final earlier in recentEntries) {
      final insight = await _insightRepository.getInsight(earlier.id);
      if (insight != null) recentInsights.add(insight);
    }
    final summary = await _summaryRepository.getSummary(entry.id);
    final segments = await _summaryRepository.listSegments(entry.id);
    var historicalEvidence = const <AiSearchMatch>[];
    var historicalEvidenceAvailable = true;
    try {
      final earlierIds = dates.keys.where(earlierSource).toList()
        ..sort((a, b) => dates[b]!.compareTo(dates[a]!));
      historicalEvidence = await _searchService.searchDiaryEvidence(
        entry: entry,
        eligibleEntryIds: earlierIds.toSet(),
        limit: _diaryEvidenceLimit,
      );
    } on Object {
      historicalEvidenceAvailable = false;
    }
    final relatedMemories = await _memoryRepository.findRelatedWithReasons(
        entry: entry,
        limit: _todayMemoryLimit,
        include: (memory) =>
            memory.id != AiUserProfileService.profileMemoryId && earlierMemory(memory),
        matchingDiaryIds:
            historicalEvidence.map((item) => item.entryId).where(earlierSource),
    );
    final calendarMatches = await _calendarMatches(entry);
    final userCorrections = await _userCorrections({
      ...recentEntries.map((item) => item.id),
      ...relatedMemories
          .expand((item) => item.memory.allSourceEntryIds)
          .where(earlierSource),
      ...historicalEvidence.map((item) => item.entryId),
    }.take(24));
    final projection = await _profileProjection(
        includeInsight: (insight) => dates.containsKey(insight.entryId)
            ? earlierSource(insight.entryId)
            : insight.entryDate.isBefore(entry.date));
    const profileFacts = <ProfileFact>[];
    final relationshipProfiles = _relatedRelationshipProfiles(
      projection.relationshipProfiles,
      entry.content,
    );
    final stoneTasks = await _matchingStoneTasks(entry.content,
        onlyRelevant: true, before: entry.date);
    final package = AiContextPackage(
      scenario: AiContextScenario.todayInsight,
      currentEntry: entry,
      currentSummary: summary,
      currentSegments: segments,
      recentEntries: recentEntries,
      recentSummaries: recentSummaries,
      recentInsights: recentInsights,
      userCorrections: userCorrections,
      searchMatches: historicalEvidence,
      calendarMatches: calendarMatches,
      relatedMemories: relatedMemories,
      profileFacts: profileFacts,
      relationshipProfiles: relationshipProfiles,
      stoneTasks: stoneTasks,
      budgetNotes: [
        _budgetNote('memories', relatedMemories.length, _todayMemoryLimit),
        if (historicalEvidenceAvailable)
          _budgetNote(
              'diaryEvidence', historicalEvidence.length, _diaryEvidenceLimit)
        else
          'diaryEvidence=unavailable',
        _budgetNote(
          'profile',
          profileFacts.length,
          0,
        ),
        _budgetNote(
          'relationships',
          relationshipProfiles.length,
          projection.relationshipProfiles.length,
        ),
      ],
    );
    final trace = _traceFromResults(
      entry.id,
      relatedMemories,
      calendarMatches: calendarMatches,
      searchMatches: historicalEvidence,
      profileFacts: profileFacts,
      relationshipProfiles: relationshipProfiles,
      stoneTasks: stoneTasks,
      scenario: package.scenario.name,
      contextSummary: package.debugSummary,
      sourceCount: package.sourceCount,
    );
    await _retrievalTraceRepository.saveTrace(trace);
    return AiContextPackage(
      scenario: package.scenario,
      currentEntry: package.currentEntry,
      currentSummary: package.currentSummary,
      currentSegments: package.currentSegments,
      recentEntries: package.recentEntries,
      recentSummaries: package.recentSummaries,
      recentInsights: package.recentInsights,
      userCorrections: package.userCorrections,
      searchMatches: package.searchMatches,
      calendarMatches: package.calendarMatches,
      relatedMemories: package.relatedMemories,
      profileFacts: package.profileFacts,
      relationshipProfiles: package.relationshipProfiles,
      stoneTasks: package.stoneTasks,
      retrievalTrace: trace,
      budgetNotes: package.budgetNotes,
    );
  }

  Future<Map<String, String>> _userCorrections(Iterable<String> ids) async {
    final corrections = <String, String>{};
    for (final id in ids) {
      final feedback = await _feedbackRepository.getCorrection(id);
      if (feedback != null) {
        final note = feedback.note ?? '用户标记这篇的旧洞察不准确。';
        corrections[id] = String.fromCharCodes(note.runes.take(360));
      }
    }
    return corrections;
  }

  Future<AiContextPackage> buildForSearch(String query) async {
    return _buildForQuery(
      query,
      scenario: AiContextScenario.search,
      traceId: 'search:last',
    );
  }

  Future<AiContextPackage> buildForQuestion(String question) async {
    return _buildForQuery(
      question,
      scenario: AiContextScenario.question,
      traceId: 'question:last',
    );
  }

  Future<AiContextPackage> _buildForQuery(
    String query, {
    required AiContextScenario scenario,
    required String traceId,
  }) async {
    final now = DateTime.now();
    final entry = DiaryEntry(
      id: traceId,
      date: now,
      createdAt: now,
      content: query,
      location: '',
      weather: '',
      temperature: null,
      updatedAt: now,
    );
    final searchResponse = await _searchService.searchWithDiagnostics(query);
    final searchMatches = searchResponse.matches;
    final relatedMemories = await _withUserProfileMemory(
      await _memoryRepository.findRelatedWithReasons(
        entry: entry,
        limit: 12,
        matchingDiaryIds: searchMatches.map((item) => item.entryId),
      ),
    );
    final searchMemoryIds = searchMatches
        .where((match) => match.sourceType == 'memory')
        .map((match) => match.sourceId)
        .toSet();
    final dedupedRelatedMemories = relatedMemories
        .where((result) => !searchMemoryIds.contains(result.memory.id))
        .toList(growable: false);
    final projection = await _profileProjection();
    const profileFacts = <ProfileFact>[];
    final relationshipProfiles = _relatedRelationshipProfiles(
      projection.relationshipProfiles,
      query,
    );
    final stoneTasks = await _matchingStoneTasks(query);
    final package = AiContextPackage(
      scenario: scenario,
      query: query,
      searchMatches: searchMatches,
      relatedMemories: dedupedRelatedMemories,
      profileFacts: profileFacts,
      relationshipProfiles: relationshipProfiles,
      stoneTasks: stoneTasks,
      budgetNotes: [
        _budgetNote(
          'searchMatches',
          searchMatches.length,
          searchMatches.length,
        ),
        _budgetNote(
          'memories',
          dedupedRelatedMemories.length,
          relatedMemories.length,
        ),
        _budgetNote(
          'profile',
          profileFacts.length,
          0,
        ),
        _budgetNote(
          'relationships',
          relationshipProfiles.length,
          projection.relationshipProfiles.length,
        ),
      ],
    );
    final trace = _traceFromResults(
      traceId,
      dedupedRelatedMemories,
      searchMatches: searchMatches,
      profileFacts: profileFacts,
      relationshipProfiles: relationshipProfiles,
      stoneTasks: stoneTasks,
      scenario: package.scenario.name,
      contextSummary:
          '${package.debugSummary} ${searchResponse.diagnostics.debugSummary}',
      sourceCount: package.sourceCount,
    );
    await _retrievalTraceRepository.saveTrace(trace);
    return AiContextPackage(
      scenario: package.scenario,
      query: package.query,
      searchMatches: package.searchMatches,
      relatedMemories: package.relatedMemories,
      profileFacts: package.profileFacts,
      relationshipProfiles: package.relationshipProfiles,
      stoneTasks: package.stoneTasks,
      retrievalTrace: trace,
      budgetNotes: package.budgetNotes,
    );
  }

  Future<AiContextPackage> buildForPeriodSummary({
    required DateTime start,
    required DateTime end,
    Set<String> excludedEntryIds = const {},
  }) async {
    final dates = await _diaryRepository.listEntryDates();
    final endDay = DiaryEntry.dateKey(end);
    bool withinHorizon(String id) {
      final day = dates[id];
      return day != null && !excludedEntryIds.contains(id) && day.compareTo(endDay) <= 0;
    }

    final allEntries = await _diaryRepository.entriesBetween(
        start, DateTime(end.year, end.month, end.day + 1));
    final periodEntries = allEntries
        .where(
            (entry) => !excludedEntryIds.contains(entry.id) &&
                !entry.date.isBefore(start) && !entry.date.isAfter(end))
        .toList()
      ..sort((a, b) => a.date.compareTo(b.date));
    final summaries = <EntrySummary>[];
    for (final entry in periodEntries) {
      final summary = await _summaryRepository.getSummary(entry.id);
      if (summary != null) summaries.add(summary);
    }
    summaries.sort((a, b) {
      final byImportance = b.importance.compareTo(a.importance);
      if (byImportance != 0) return byImportance;
      return b.date.compareTo(a.date);
    });
    final contextSummaries = summaries.take(48).toList(growable: false);
    final periodInsights = <DiaryInsight>[];
    final insightIds = {
      ...periodEntries.reversed.take(12).map((entry) => entry.id),
      ...contextSummaries.take(12).map((summary) => summary.entryId),
    };
    for (final id in insightIds) {
      final insight = await _insightRepository.getInsight(id);
      if (insight != null) periodInsights.add(insight);
    }
    periodInsights.sort((a, b) => a.entryDate.compareTo(b.entryDate));
    final queryText = [
      for (final summary in contextSummaries) ...[
        if (summary.title.isNotEmpty) summary.title,
        summary.brief,
        ...summary.keyPoints,
        ...summary.topics,
        if (summary.emotion.isNotEmpty) summary.emotion,
      ],
      if (summaries.isEmpty)
        for (final entry in periodEntries) entry.excerpt,
    ].join('\n');
    final queryEntry = DiaryEntry(
      id: 'period-summary-query',
      date: start,
      createdAt: DateTime.now(),
      content: queryText,
      location: '',
      weather: '',
      temperature: null,
      updatedAt: DateTime.now(),
    );
    final relatedMemories = await _withUserProfileMemory(
      queryText.trim().isEmpty
          ? <MemoryRetrievalResult>[]
          : await _memoryRepository.findRelatedWithReasons(
              entry: queryEntry,
              limit: 12,
              include: (memory) =>
                  !memory.id.startsWith('user-correction:period:') &&
                  DiaryEntry.dateKey(memory.date).compareTo(endDay) <= 0 &&
                  memory.allSourceEntryIds.every(
                      (id) => !dates.containsKey(id) || withinHorizon(id)),
            ),
      includeProfile: (profile) =>
          profile.allSourceEntryIds.isNotEmpty &&
          profile.allSourceEntryIds.every(withinHorizon),
    );
    final projection = await _profileProjection(
        includeInsight: (insight) =>
            !excludedEntryIds.contains(insight.entryId) &&
            DiaryEntry.dateKey(insight.entryDate).compareTo(endDay) <= 0);
    const profileFacts = <ProfileFact>[];
    final relationshipProfiles =
        projection.relationshipProfiles.take(5).toList(growable: false);
    final stoneTasks = await _activeStoneTasks(limit: 8);
    final package = AiContextPackage(
      scenario: AiContextScenario.periodSummary,
      periodStart: start,
      periodEnd: end,
      periodEntries: periodEntries,
      periodSummaries: contextSummaries,
      periodInsights: periodInsights,
      userCorrections: await _userCorrections(insightIds),
      relatedMemories: relatedMemories,
      profileFacts: profileFacts,
      relationshipProfiles: relationshipProfiles,
      stoneTasks: stoneTasks,
      budgetNotes: [
        _budgetNote(
            'periodEntries', periodEntries.length, periodEntries.length),
        _budgetNote(
            'entrySummaries', contextSummaries.length, summaries.length),
        _budgetNote('memories', relatedMemories.length, relatedMemories.length),
        _budgetNote(
          'profile',
          profileFacts.length,
          0,
        ),
        _budgetNote(
          'relationships',
          relationshipProfiles.length,
          projection.relationshipProfiles.length,
        ),
      ],
    );
    final traceId =
        'period:${start.toIso8601String()}:${end.toIso8601String()}';
    final trace = _traceFromResults(
      traceId,
      relatedMemories,
      profileFacts: profileFacts,
      relationshipProfiles: relationshipProfiles,
      stoneTasks: stoneTasks,
      scenario: package.scenario.name,
      contextSummary: package.debugSummary,
      sourceCount: package.sourceCount,
    );
    await _retrievalTraceRepository.saveTrace(trace);
    await _retrievalTraceRepository.saveTrace(
      _traceWithEntryId(trace, 'period:last'),
    );
    return AiContextPackage(
      scenario: package.scenario,
      periodStart: package.periodStart,
      periodEnd: package.periodEnd,
      periodEntries: package.periodEntries,
      periodSummaries: package.periodSummaries,
      periodInsights: package.periodInsights,
      userCorrections: package.userCorrections,
      relatedMemories: package.relatedMemories,
      profileFacts: package.profileFacts,
      relationshipProfiles: package.relationshipProfiles,
      stoneTasks: package.stoneTasks,
      retrievalTrace: trace,
      budgetNotes: package.budgetNotes,
    );
  }

  Future<ProfileProjection> _profileProjection({
    bool Function(DiaryInsight)? includeInsight,
  }) async {
    final insights = await _insightRepository.listInsights();
    final projection = _profileProjectionService.build(includeInsight == null
        ? insights
        : insights.where(includeInsight).toList());
    return ProfileProjection(
      profileFacts: await _profilePreferenceRepository.applyToProfileFacts(
        projection.profileFacts,
      ),
      relationshipProfiles:
          await _profilePreferenceRepository.applyToRelationshipProfiles(
        projection.relationshipProfiles,
      ),
    );
  }

  Future<List<MemoryRetrievalResult>> _withUserProfileMemory(
    List<MemoryRetrievalResult> memories, {
    bool Function(MemoryEntry)? includeProfile,
  }) async {
    final profile = await _userProfileService.currentProfile();
    if (profile == null ||
        (includeProfile != null && !includeProfile(profile))) {
      return memories;
    }
    final withoutProfile = memories
        .where((item) => item.memory.id != profile.id)
        .toList(growable: false);
    return [
      MemoryRetrievalResult(
        memory: profile,
        score: 999,
        reasons: const ['长期用户画像'],
        matchedTokens: const [],
        rerankSignals: const {'profile': 1},
      ),
      ...withoutProfile,
    ];
  }

  List<RelationshipProfile> _relatedRelationshipProfiles(
    List<RelationshipProfile> profiles,
    String text,
  ) {
    final tokens = _tokens(text);
    final matched = profiles.where((profile) {
      final nameMatches =
          profile.names.any((name) => name.isNotEmpty && text.contains(name));
      if (nameMatches) return true;
      final profileTokens = _tokens([
        profile.personName,
        profile.relationship ?? '',
        ...profile.patterns,
        ...profile.emotions,
      ].join(' '));
      return tokens.any(profileTokens.contains);
    }).toList();
    if (matched.isEmpty) {
      return profiles.take(3).toList(growable: false);
    }
    return matched.take(5).toList(growable: false);
  }

  Future<List<StoneTask>> _activeStoneTasks({int limit = 5}) async {
    final tasks = await _stoneTaskRepository.listTasks();
    return tasks
        .where((task) => task.status == StoneTaskStatus.active)
        .take(limit)
        .toList(growable: false);
  }

  Future<List<StoneTask>> _matchingStoneTasks(String query,
      {bool onlyRelevant = false, DateTime? before}) async {
    final tasks = await _stoneTaskRepository.listTasks();
    final queryTokens = _tokens(query);
    if (queryTokens.isEmpty) {
      return onlyRelevant ? const [] : _activeStoneTasks();
    }
    final matches = tasks.where((task) {
      if (onlyRelevant &&
          (task.status != StoneTaskStatus.active ||
              (before != null && task.createdAt.isAfter(before)))) {
        return false;
      }
      if (onlyRelevant && task.tags.any(queryTokens.contains)) return true;
      final tokens = _tokens('${task.title} ${task.description}');
      final matching = queryTokens.where(tokens.contains);
      return onlyRelevant
          ? matching.any((token) => token.length >= 3) ||
              matching.take(2).length == 2
          : matching.isNotEmpty;
    }).toList();
    if (matches.isEmpty && !onlyRelevant) return _activeStoneTasks(limit: 3);
    return matches.take(5).toList(growable: false);
  }

  Future<List<EntrySummary>> _recentSummaries(List<DiaryEntry> entries) async {
    final summaries = <EntrySummary>[];
    for (final entry in entries) {
      final summary = await _summaryRepository.getSummary(entry.id);
      if (summary != null) summaries.add(summary);
    }
    return summaries;
  }

  Future<List<AiCalendarMatch>> _calendarMatches(DiaryEntry entry) async {
    final dates = await _diaryRepository.listEntryDates();
    final entries = dates.entries.map((item) => DiaryEntry(
          id: item.key,
          date: DateTime.parse(item.value),
          createdAt: DateTime.parse(item.value),
          updatedAt: DateTime.parse(item.value),
          content: '',
          location: '',
          weather: '',
          temperature: null,
        ));
    final calendarMemories = await _calendarMemoryRepository.listMemories();
    final matches = <AiCalendarMatch>[];
    final currentSolarFestival = _fixedSolarFestival(entry.date);
    final currentLunarFestival =
        _lunarCalendarService.fixedFestival(entry.date);
    final currentMemory = _matchingCalendarMemory(entry.date, calendarMemories);
    for (final item in entries) {
      if (item.id == entry.id) continue;
      if (!item.date.isBefore(entry.date)) continue;
      final yearDistance = entry.date.year - item.date.year;
      if (yearDistance <= 0) continue;
      final dayOffset = _dayOffsetFromMonthDay(
        item.date,
        month: entry.date.month,
        day: entry.date.day,
      );
      final absoluteOffset = dayOffset?.abs();
      final itemSolarFestival = _fixedSolarFestival(item.date);
      final sameSolarFestival = currentSolarFestival != null &&
          currentSolarFestival == itemSolarFestival;
      final itemLunarFestival = _lunarCalendarService.fixedFestival(item.date);
      final sameLunarFestival = currentLunarFestival != null &&
          itemLunarFestival != null &&
          currentLunarFestival.month == itemLunarFestival.month &&
          currentLunarFestival.day == itemLunarFestival.day;
      final lunarFestivalOffset = currentLunarFestival == null
          ? null
          : _dayOffsetFromLunarDate(
              item.date,
              month: currentLunarFestival.month,
              day: currentLunarFestival.day,
            );
      final absoluteLunarFestivalOffset = lunarFestivalOffset?.abs();
      final itemMemory = _matchingCalendarMemory(item.date, calendarMemories);
      final sameMemory = currentMemory != null &&
          itemMemory != null &&
          currentMemory.memory.id == itemMemory.memory.id;
      final solarFestivalNearby = currentSolarFestival != null &&
          dayOffset != null &&
          absoluteOffset != null &&
          absoluteOffset <= 1;
      final lunarFestivalNearby = currentLunarFestival != null &&
          lunarFestivalOffset != null &&
          absoluteLunarFestivalOffset != null &&
          absoluteLunarFestivalOffset <= 1;
      final solarTodayNearby =
          dayOffset != null && absoluteOffset != null && absoluteOffset <= 1;
      if (!sameMemory &&
          !sameSolarFestival &&
          !sameLunarFestival &&
          !solarFestivalNearby &&
          !lunarFestivalNearby &&
          !solarTodayNearby) {
        continue;
      }
      final label = sameMemory
          ? currentMemory.memory.title
          : sameSolarFestival
              ? currentSolarFestival
              : sameLunarFestival
                  ? currentLunarFestival.label
                  : solarFestivalNearby
                      ? currentSolarFestival
                      : lunarFestivalNearby
                          ? currentLunarFestival.label
                          : null;
      final effectiveOffset = sameMemory
          ? itemMemory.dayOffset
          : sameLunarFestival || lunarFestivalNearby
              ? lunarFestivalOffset ?? item.date.difference(entry.date).inDays
              : dayOffset ?? item.date.difference(entry.date).inDays;
      final absoluteEffectiveOffset = effectiveOffset.abs();
      final calendarType = sameMemory
          ? currentMemory.memory.type.name
          : sameLunarFestival || lunarFestivalNearby
              ? 'lunar_festival'
              : solarFestivalNearby || sameSolarFestival
                  ? 'solar_festival'
                  : null;
      final reason = _calendarReason(
        yearDistance: yearDistance,
        dayOffset: effectiveOffset,
        festival: label,
      );
      final summary = await _summaryRepository.getSummary(item.id);
      matches.add(AiCalendarMatch(
        entry: item,
        reason: reason,
        score: sameMemory
            ? 11
            : sameSolarFestival || sameLunarFestival
                ? 10
                : solarFestivalNearby || lunarFestivalNearby
                    ? 9
                    : absoluteEffectiveOffset == 0
                        ? 8
                        : 5,
        dayOffset: effectiveOffset,
        yearDistance: yearDistance,
        label: label,
        calendarType: calendarType ?? 'solar',
        summary: summary,
      ));
    }
    matches.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      final byOffset = a.dayOffset.abs().compareTo(b.dayOffset.abs());
      if (byOffset != 0) return byOffset;
      return b.entry.date.compareTo(a.entry.date);
    });
    final selected = matches.take(8).toList(growable: false);
    final bodies = {
      for (final item in await _diaryRepository
          .getEntriesByIds(selected.map((match) => match.entry.id)))
        item.id: item
    };
    return [
      for (final match in selected)
        if (bodies[match.entry.id] case final body?)
          AiCalendarMatch(
              entry: body,
              reason: match.reason,
              score: match.score,
              dayOffset: match.dayOffset,
              yearDistance: match.yearDistance,
              label: match.label,
              calendarType: match.calendarType,
              summary: match.summary),
    ];
  }

  _CalendarMemoryMatch? _matchingCalendarMemory(
    DateTime date,
    List<CalendarMemory> memories,
  ) {
    const anniversaryWindowDays = 3;
    for (final memory in memories) {
      if (!memory.enabled) continue;
      final dayOffset = switch (memory.type) {
        CalendarMemoryType.solar => _dayOffsetFromMonthDay(
            date,
            month: memory.month,
            day: memory.day,
          ),
        CalendarMemoryType.lunar => _dayOffsetFromLunarDate(
            date,
            month: memory.month,
            day: memory.day,
          ),
      };
      if (dayOffset == null) continue;
      if (dayOffset.abs() <= anniversaryWindowDays) {
        return _CalendarMemoryMatch(memory: memory, dayOffset: dayOffset);
      }
    }
    return null;
  }

  int? _dayOffsetFromLunarDate(
    DateTime date, {
    required int month,
    required int day,
  }) {
    final anchor = _lunarCalendarService.resolve(
      year: date.year,
      month: month,
      day: day,
    );
    if (anchor == null) return null;
    return date.difference(anchor).inDays;
  }

  int? _dayOffsetFromMonthDay(
    DateTime date, {
    required int month,
    required int day,
  }) {
    final anchor = DateTime(date.year, month, day);
    if (anchor.month != month || anchor.day != day) return null;
    return date.difference(anchor).inDays;
  }

  String _calendarReason({
    required int yearDistance,
    required int dayOffset,
    String? festival,
  }) {
    final offset = dayOffset.abs();
    if (festival != null && offset == 0) {
      return '$yearDistance 年前的$festival';
    }
    if (festival != null) {
      return '$yearDistance 年前$festival附近（${dayOffset > 0 ? '+' : ''}$dayOffset 天）';
    }
    return offset == 0
        ? '$yearDistance 年前的今天'
        : '$yearDistance 年前今日附近（${dayOffset > 0 ? '+' : ''}$dayOffset 天）';
  }

  String? _fixedSolarFestival(DateTime date) {
    const festivals = {
      '1-1': '元旦',
      '2-14': '情人节',
      '3-8': '妇女节',
      '5-1': '劳动节',
      '6-1': '儿童节',
      '9-10': '教师节',
      '10-1': '国庆节',
      '12-24': '平安夜',
      '12-25': '圣诞节',
      '12-31': '跨年',
    };
    return festivals['${date.month}-${date.day}'];
  }

  Set<String> _tokens(String text) {
    final cleaned = text
        .replaceAll(
            RegExp(r'[\s\n\r\t，。！？；：、“”‘’（）《》【】,.!?;:#>*_`\[\](){}/\\-]+'), ' ')
        .trim();
    final tokens = <String>{};
    for (final part in cleaned.split(' ')) {
      final value = part.trim();
      if (value.length >= 2) tokens.add(value);
      if (value.length >= 4) {
        for (var i = 0; i <= value.length - 2; i++) {
          tokens.add(value.substring(i, i + 2));
        }
      }
    }
    return tokens;
  }

  String _budgetNote(String label, int selected, int available) {
    return '$label:$selected/$available';
  }

  AiRetrievalTrace _traceFromResults(
    String entryId,
    List<MemoryRetrievalResult> results, {
    List<AiCalendarMatch> calendarMatches = const [],
    List<AiSearchMatch> searchMatches = const [],
    List<ProfileFact> profileFacts = const [],
    List<RelationshipProfile> relationshipProfiles = const [],
    List<StoneTask> stoneTasks = const [],
    String? scenario,
    String? contextSummary,
    int sourceCount = 0,
  }) {
    return AiRetrievalTrace(
      entryId: entryId,
      generatedAt: DateTime.now(),
      scenario: scenario,
      contextSummary: contextSummary,
      sourceCount: sourceCount,
      items: [
        for (final result in results)
          AiRetrievalTraceItem(
            sourceType: 'memory',
            sourceId: result.memory.id,
            title: result.memory.title,
            summary: result.memory.summary,
            score: result.score,
            reasons: result.reasons,
            matchedTokens: result.matchedTokens,
            rerankSignals: result.rerankSignals,
          ),
        for (final match in calendarMatches)
          AiRetrievalTraceItem(
            sourceType: 'calendar',
            sourceId: match.entry.id,
            title: match.reason,
            summary: match.contextSummary,
            score: match.score,
            reasons: [
              match.reason,
              if (match.label != null)
                '${_calendarTypeLabel(match.calendarType)}：${match.label}',
              if (match.summary != null) '使用历史摘要包',
            ],
            matchedTokens: [
              if (match.label != null) match.label!,
            ],
            rerankSignals: {
              'calendarScore': match.score.toDouble(),
              'yearDistance': match.yearDistance.toDouble(),
              'dayOffset': match.dayOffset.toDouble(),
              'usedSummary': match.summary == null ? 0 : 1,
              ..._calendarTypeSignal(match.calendarType),
            },
          ),
        for (final match in searchMatches)
          AiRetrievalTraceItem(
            sourceType: match.sourceType,
            sourceId: match.sourceId,
            title: match.title,
            summary: match.summary,
            score: match.score,
            reasons: match.reasons,
            matchedTokens: match.matchedTokens,
            rerankSignals: match.rerankSignals,
          ),
        for (final fact in profileFacts)
          AiRetrievalTraceItem(
            sourceType: 'profile',
            sourceId: fact.id,
            title: fact.field,
            summary: fact.value,
            score: _profileStatusScore(fact.status),
            reasons: [
              '${fact.evidenceCount} 条证据',
              '${fact.distinctDays} 天',
              '置信度 ${fact.confidence.toStringAsFixed(2)}',
              if (fact.userConfirmed) '用户确认',
            ],
            matchedTokens: const [],
            rerankSignals: _profileFactSignals(fact),
          ),
        for (final profile in relationshipProfiles)
          AiRetrievalTraceItem(
            sourceType: 'relationship',
            sourceId: profile.personName,
            title: profile.personName,
            summary: [
              if (profile.relationship?.isNotEmpty ?? false)
                profile.relationship,
              ...profile.patterns.take(2),
            ].whereType<String>().join('；'),
            score: _profileStatusScore(profile.status),
            reasons: [
              '${profile.interactionCount} 次互动',
              '${profile.distinctDays} 天',
              '置信度 ${profile.confidence.toStringAsFixed(2)}',
              if (profile.userConfirmed) '用户确认',
            ],
            matchedTokens: const [],
            rerankSignals: _relationshipSignals(profile),
          ),
        for (final task in stoneTasks)
          AiRetrievalTraceItem(
            sourceType: 'stone',
            sourceId: task.id,
            title: task.title,
            summary: task.description,
            score: task.status == StoneTaskStatus.active ? 6 : 3,
            reasons: [
              task.status == StoneTaskStatus.active ? '正在留意的成长线索' : '历史成长线索',
            ],
            matchedTokens: task.tags,
          ),
      ],
    );
  }

  String _calendarTypeLabel(String type) {
    switch (type) {
      case 'lunar':
        return '农历纪念日';
      case 'lunar_festival':
        return '农历节日';
      case 'solar_festival':
        return '阳历节日';
      default:
        return '纪念日';
    }
  }

  Map<String, double> _calendarTypeSignal(String type) {
    return switch (type) {
      'lunar' => const {'calendarType.lunar': 1.0},
      'lunar_festival' => const {'calendarType.lunarFestival': 1.0},
      'solar_festival' => const {'calendarType.solarFestival': 1.0},
      _ => const {'calendarType.solar': 1.0},
    };
  }

  AiRetrievalTrace _traceWithEntryId(AiRetrievalTrace trace, String entryId) {
    return AiRetrievalTrace(
      entryId: entryId,
      generatedAt: trace.generatedAt,
      items: trace.items,
      scenario: trace.scenario,
      contextSummary: trace.contextSummary,
      sourceCount: trace.sourceCount,
    );
  }

  int _profileStatusScore(ProfileFactStatus status) {
    switch (status) {
      case ProfileFactStatus.stable:
        return 8;
      case ProfileFactStatus.emerging:
        return 5;
      case ProfileFactStatus.weak:
        return 2;
    }
  }

  Map<String, double> _profileFactSignals(ProfileFact fact) {
    return {
      'status': _profileStatusScore(fact.status).toDouble(),
      'confidence': fact.confidence,
      'evidence': fact.evidenceCount.clamp(0, 6).toDouble(),
      'days': fact.distinctDays.clamp(0, 6).toDouble(),
      if (fact.userConfirmed) 'userConfirmed': 1,
    };
  }

  Map<String, double> _relationshipSignals(RelationshipProfile profile) {
    return {
      'status': _profileStatusScore(profile.status).toDouble(),
      'confidence': profile.confidence,
      'evidence': profile.interactionCount.clamp(0, 6).toDouble(),
      'days': profile.distinctDays.clamp(0, 6).toDouble(),
      if (profile.userConfirmed) 'userConfirmed': 1,
    };
  }
}

class _CalendarMemoryMatch {
  const _CalendarMemoryMatch({
    required this.memory,
    required this.dayOffset,
  });

  final CalendarMemory memory;
  final int dayOffset;
}
