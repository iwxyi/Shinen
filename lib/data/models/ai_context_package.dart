import 'ai_retrieval_trace.dart';
import 'ai_profile.dart';
import 'diary_entry.dart';
import 'diary_insight.dart';
import 'diary_segment.dart';
import 'entry_summary.dart';
import 'memory_retrieval_result.dart';
import 'stone_task.dart';

enum AiContextScenario { todayInsight, question, search, periodSummary }

class AiContextPackage {
  const AiContextPackage({
    required this.scenario,
    this.currentEntry,
    this.currentSummary,
    this.currentSegments = const [],
    this.periodEntries = const [],
    this.periodSummaries = const [],
    this.periodInsights = const [],
    this.recentEntries = const [],
    this.recentSummaries = const [],
    this.recentInsights = const [],
    this.userCorrections = const {},
    this.calendarMatches = const [],
    this.searchMatches = const [],
    this.relatedMemories = const [],
    this.profileFacts = const [],
    this.relationshipProfiles = const [],
    this.stoneTasks = const [],
    this.retrievalTrace,
    this.query,
    this.periodStart,
    this.periodEnd,
    this.budgetNotes = const [],
  });

  final AiContextScenario scenario;
  final DiaryEntry? currentEntry;
  final EntrySummary? currentSummary;
  final List<DiarySegment> currentSegments;
  final List<DiaryEntry> periodEntries;
  final List<EntrySummary> periodSummaries;
  final List<DiaryInsight> periodInsights;
  final List<DiaryEntry> recentEntries;
  final List<EntrySummary> recentSummaries;
  final List<DiaryInsight> recentInsights;
  final Map<String, String> userCorrections;
  final List<AiCalendarMatch> calendarMatches;
  final List<AiSearchMatch> searchMatches;
  final List<MemoryRetrievalResult> relatedMemories;
  final List<ProfileFact> profileFacts;
  final List<RelationshipProfile> relationshipProfiles;
  final List<StoneTask> stoneTasks;
  final AiRetrievalTrace? retrievalTrace;
  final String? query;
  final DateTime? periodStart;
  final DateTime? periodEnd;
  final List<String> budgetNotes;

  int get sourceCount =>
      (currentEntry == null ? 0 : 1) +
      (currentSummary == null ? 0 : 1) +
      currentSegments.length +
      periodEntries.length +
      periodSummaries.length +
      periodInsights.length +
      recentEntries.length +
      recentSummaries.length +
      recentInsights.length +
      userCorrections.length +
      calendarMatches.length +
      searchMatches.length +
      relatedMemories.length +
      profileFacts.length +
      relationshipProfiles.length +
      stoneTasks.length;

  String get debugSummary {
    final parts = [
      scenario.name,
      'sources=$sourceCount',
      if (currentSegments.isNotEmpty) 'segments=${currentSegments.length}',
      if (periodEntries.isNotEmpty) 'periodEntries=${periodEntries.length}',
      if (periodSummaries.isNotEmpty)
        'entrySummaries=${periodSummaries.length}',
      if (relatedMemories.isNotEmpty) 'memories=${relatedMemories.length}',
      if (recentEntries.isNotEmpty) 'recent=${recentEntries.length}',
      if (recentSummaries.isNotEmpty)
        'recentSummaries=${recentSummaries.length}',
      if (calendarMatches.isNotEmpty) 'calendar=${calendarMatches.length}',
      if (searchMatches.isNotEmpty) 'search=${searchMatches.length}',
      if (profileFacts.isNotEmpty) 'profile=${profileFacts.length}',
      if (relationshipProfiles.isNotEmpty)
        'relationships=${relationshipProfiles.length}',
      if (stoneTasks.isNotEmpty) 'stone=${stoneTasks.length}',
      if (budgetNotes.isNotEmpty) 'budget=${budgetNotes.join(',')}',
    ];
    return parts.join(' ');
  }
}

class AiCalendarMatch {
  const AiCalendarMatch({
    required this.entry,
    required this.reason,
    required this.score,
    required this.dayOffset,
    required this.yearDistance,
    this.label,
    this.calendarType = 'solar',
    this.summary,
  });

  final DiaryEntry entry;
  final String reason;
  final int score;
  final int dayOffset;
  final int yearDistance;
  final String? label;
  final String calendarType;
  final EntrySummary? summary;

  String get contextTitle {
    final summaryTitle = summary?.title.trim() ?? '';
    if (summaryTitle.isNotEmpty) return summaryTitle;
    return entry.title ?? entry.excerpt;
  }

  String get contextSummary {
    final entrySummary = summary;
    if (entrySummary == null) return entry.excerpt;
    final parts = [
      entrySummary.brief,
      ...entrySummary.keyPoints.take(3),
    ]
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .toList(growable: false);
    if (parts.isEmpty) return entry.excerpt;
    return parts.join('；');
  }
}

class AiSearchMatch {
  const AiSearchMatch({
    required this.sourceType,
    required this.sourceId,
    required this.entryId,
    required this.title,
    required this.summary,
    required this.score,
    required this.reasons,
    required this.matchedTokens,
    this.date,
    this.semanticPassage,
    this.rerankSignals = const {},
  });

  // Request-scoped, never a generated summary or an automatic citation.
  final String? semanticPassage;
  final String sourceType;
  final String sourceId;
  final String entryId;
  final String title;
  final String summary;
  final int score;
  final List<String> reasons;
  final List<String> matchedTokens;
  final DateTime? date;
  final Map<String, double> rerankSignals;
}
