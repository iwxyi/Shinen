import '../models/ai_profile_preference.dart';
import '../models/diary_entry.dart';
import '../repositories/ai_feedback_repository.dart';
import '../repositories/ai_profile_preference_repository.dart';
import '../repositories/diary_repository.dart';

typedef AiTimelineEvidence = ({
  String entryId,
  String day,
  DateTime entryVersion,
  String title,
  String excerpt,
  String? correction,
  bool wasCorrected,
  DateTime? correctionVersion,
  int? workEndMinutes,
});

typedef AiTimelinePeriod = ({
  String period,
  int diaryCount,
  int matchingCount,
  bool gapBefore,
  int clockSamples,
  int? medianWorkEndMinutes
});

typedef AiTimelinePhase = ({
  String start,
  String end,
  int periods,
  int diaryCount,
  int matchingCount,
});

class AiDiaryTimeline {
  const AiDiaryTimeline({
    required this.periods,
    required this.evidence,
    required this.firstMatch,
    required this.lastMatch,
    required this.granularity,
  });

  final List<AiTimelinePeriod> periods;
  final List<AiTimelineEvidence> evidence;
  final String? firstMatch;
  final String? lastMatch;
  final String granularity;

  List<AiTimelinePhase> get matchingPhases {
    final phases = <AiTimelinePhase>[];
    AiTimelinePhase? active;
    for (final period in periods) {
      if (period.gapBefore || period.matchingCount == 0) {
        if (active != null) phases.add(active);
        active = null;
      }
      if (period.matchingCount == 0) continue;
      active = (
        start: active?.start ?? period.period,
        end: period.period,
        periods: (active?.periods ?? 0) + 1,
        diaryCount: (active?.diaryCount ?? 0) + period.diaryCount,
        matchingCount: (active?.matchingCount ?? 0) + period.matchingCount,
      );
    }
    if (active != null) phases.add(active);
    return phases;
  }
}

class AiDiaryTimelineService {
  const AiDiaryTimelineService({
    DiaryRepository diaryRepository = const DiaryRepository(),
    AiFeedbackRepository feedbackRepository = const AiFeedbackRepository(),
    AiProfilePreferenceRepository preferenceRepository =
        const AiProfilePreferenceRepository(),
  })  : _diaryRepository = diaryRepository,
        _feedbackRepository = feedbackRepository,
        _preferenceRepository = preferenceRepository;

  final DiaryRepository _diaryRepository;
  final AiFeedbackRepository _feedbackRepository;
  final AiProfilePreferenceRepository _preferenceRepository;

  Future<AiDiaryTimeline> query({
    required List<String> terms,
    List<String> personNames = const [],
    String? from,
    String? through,
    bool measureWorkEnd = false,
    bool matchAllTerms = false,
  }) async {
    final topics = _normalizeTerms(terms);
    final people = await _confirmedNames(personNames);
    final dates = (await _diaryRepository.listEntryDates())
        .entries
        .where((item) =>
            (from == null || item.value.compareTo(from) >= 0) &&
            (through == null || item.value.compareTo(through) <= 0))
        .toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    if (dates.isEmpty || topics.isEmpty) {
      return const AiDiaryTimeline(
          periods: [],
          evidence: [],
          firstMatch: null,
          lastMatch: null,
          granularity: 'month');
    }

    final span = DateTime.parse(dates.last.value)
        .difference(DateTime.parse(dates.first.value))
        .inDays;
    final granularity = span <= 84
        ? 'week'
        : span > 2922
            ? 'year'
            : span > 730
                ? 'quarter'
                : 'month';
    final corrections = await _feedbackRepository.listCorrections();
    final buckets = <String, _TimelineBucket>{};
    String? firstMatch;
    String? lastMatch;

    for (var offset = 0; offset < dates.length; offset += 64) {
      final entries = await _diaryRepository
          .getEntriesByIds(dates.skip(offset).take(64).map((item) => item.key));
      for (final entry in entries) {
        final day = entry.dayKey;
        if ((from != null && day.compareTo(from) < 0) ||
            (through != null && day.compareTo(through) > 0)) continue;
        final period = _period(entry.date, granularity);
        final bucket = buckets.putIfAbsent(period, _TimelineBucket.new);
        bucket.diaryCount++;
        final correction = corrections[entry.id];
        final body = entry.content.toLowerCase();
        final note = correction?.note?.toLowerCase() ?? '';
        if (people.isNotEmpty &&
            !people.any((name) => body.contains(name) || note.contains(name)))
          continue;
        final matchedTerms = topics
            .where((term) => body.contains(term) || note.contains(term))
            .toList();
        if (matchedTerms.isEmpty ||
            (matchAllTerms && matchedTerms.length != topics.length)) continue;
        final workEnd = measureWorkEnd ? _workEnd(entry.content) : null;

        bucket.matchingCount++;
        if (firstMatch == null || day.compareTo(firstMatch) < 0)
          firstMatch = day;
        if (lastMatch == null || day.compareTo(lastMatch) > 0) lastMatch = day;
        bucket.add((
          entryId: entry.id,
          day: day,
          entryVersion: entry.updatedAt,
          title: entry.title ?? '日记 $day',
          excerpt: _excerpt(entry.content, matchedTerms),
          correction: correction?.note,
          wasCorrected: correction != null,
          correctionVersion: correction?.createdAt,
          workEndMinutes: workEnd,
        ), matchedTerms.length + (workEnd == null ? 0 : 1));
      }
      if (offset + 64 < dates.length) await Future<void>.delayed(Duration.zero);
    }

    final periods = buckets.keys.toList()..sort();
    final matchingPeriods =
        periods.where((period) => buckets[period]!.matchingCount > 0).toList();
    final matchingSet = <String>{};
    for (var i = 0; i < matchingPeriods.length && i < 6; i++) {
      final index = matchingPeriods.length <= 6
          ? i
          : (i * (matchingPeriods.length - 1) / 5).round();
      matchingSet.add(matchingPeriods[index]);
    }
    final orderedEvidence = <String, AiTimelineEvidence>{};
    void include(AiTimelineEvidence? item) {
      if (item != null) orderedEvidence[item.entryId] = item;
    }

    if (matchingPeriods.isNotEmpty) {
      include(buckets[matchingPeriods.first]!.first);
      include(buckets[matchingPeriods.last]!.last);
    }
    final corrected = matchingPeriods
        .map((period) => buckets[period]!.corrected)
        .nonNulls
        .toList()
      ..sort((a, b) => b.day.compareTo(a.day));
    for (final item in corrected.take(2)) {
      include(item);
    }
    for (final period in matchingSet) {
      if (orderedEvidence.length >= 10) break;
      include(buckets[period]!.representative);
    }
    final evidence = orderedEvidence.values.toList()
      ..sort((a, b) {
        final day = a.day.compareTo(b.day);
        return day == 0 ? a.entryVersion.compareTo(b.entryVersion) : day;
      });
    return AiDiaryTimeline(
      periods: [
        for (final (index, period) in periods.indexed)
          (
            period: period,
            diaryCount: buckets[period]!.diaryCount,
            matchingCount: buckets[period]!.matchingCount,
            gapBefore: index > 0 &&
                _nextPeriod(periods[index - 1], granularity) != period,
            clockSamples: buckets[period]!.clockSamples,
            medianWorkEndMinutes: buckets[period]!.medianWorkEndMinutes
          ),
      ],
      evidence: evidence,
      firstMatch: firstMatch,
      lastMatch: lastMatch,
      granularity: granularity,
    );
  }

  Future<Set<String>> _confirmedNames(List<String> names) async {
    final expanded = _normalizeTerms(names);
    if (expanded.isEmpty) return expanded;
    final merges = (await _preferenceRepository.listPreferences())
        .where((item) =>
            item.targetType == AiProfilePreferenceTargetType.relationship &&
            item.mergedInto.isNotEmpty)
        .toList();
    var changed = true;
    while (changed) {
      changed = false;
      for (final item in merges) {
        final source = item.targetId.toLowerCase();
        final target = item.mergedInto.toLowerCase();
        if (expanded.contains(source) || expanded.contains(target)) {
          final addedSource = expanded.add(source);
          final addedTarget = expanded.add(target);
          if (addedSource || addedTarget) changed = true;
        }
      }
    }
    return expanded;
  }

  Future<AiTimelineEvidence?> evidenceFromSearch(
      String entryId, List<String> matchedTerms) async {
    final entry = await _diaryRepository.getEntryById(entryId);
    if (entry == null) return null;
    final correction = await _feedbackRepository.getCorrection(entryId);
    return (
      entryId: entry.id,
      day: entry.dayKey,
      entryVersion: entry.updatedAt,
      title: entry.title ?? '日记 ${entry.dayKey}',
      excerpt: _excerpt(entry.content, _normalizeTerms(matchedTerms).toList()),
      correction: correction?.note,
      wasCorrected: correction != null,
      correctionVersion: correction?.createdAt,
      workEndMinutes: null,
    );
  }

  Future<bool> isCurrent(AiTimelineEvidence evidence) async {
    final entry = await _diaryRepository.getEntryById(evidence.entryId);
    if (entry?.updatedAt.isAtSameMomentAs(evidence.entryVersion) != true)
      return false;
    final correction =
        await _feedbackRepository.getCorrection(evidence.entryId);
    return correction?.createdAt == evidence.correctionVersion;
  }

  int? _workEnd(String content) {
    // Only retain an explicit 24-hour clock adjacent to a departure statement.
    final clock = RegExp(
        r'(?:([012]?\d[:：][0-5]\d)\s*(?:才|就)?下班|下班(?:时间[为是]?)?\s*[:：]?\s*([012]?\d[:：][0-5]\d))');
    final uncertain = RegExp(r'明天|昨[天晚日]|预计|计划|希望|如果|可能|听说|以前|同事|他|她|他们|她们');
    final times = <int>{};
    for (final clause in content.split(RegExp(r'[。！？；，\n]'))) {
      if (uncertain.hasMatch(clause)) continue;
      for (final match in clock.allMatches(clause)) {
        final value = (match[1] ?? match[2]!).split(RegExp(r'[:：]'));
        final hour = int.parse(value.first);
        if (hour < 24) times.add(hour * 60 + int.parse(value.last));
      }
    }
    return times.length == 1 ? times.single : null;
  }

  Set<String> _normalizeTerms(List<String> values) => values
      .map((value) => value.trim().toLowerCase())
      .where((value) => value.isNotEmpty)
      .take(12)
      .toSet();

  String _period(DateTime date, String granularity) => switch (granularity) {
        'week' => DiaryEntry.dateKey(
            DateTime(date.year, date.month, date.day - (date.weekday - 1))),
        'year' => '${date.year}',
        'quarter' => '${date.year}-Q${(date.month - 1) ~/ 3 + 1}',
        _ => DiaryEntry.dateKey(date).substring(0, 7),
      };

  String _nextPeriod(String period, String granularity) {
    if (granularity == 'year') return (int.parse(period) + 1).toString();
    if (granularity == 'quarter') {
      final parts = period.split('-Q');
      final startMonth = int.parse(parts[1]) * 3 - 2;
      return _period(
          DateTime(int.parse(parts[0]), startMonth + 3), granularity);
    }
    final start =
        DateTime.parse(granularity == 'month' ? '$period-01' : period);
    return _period(
      granularity == 'month'
          ? DateTime(start.year, start.month + 1)
          : DateTime(start.year, start.month, start.day + 7),
      granularity,
    );
  }

  String _excerpt(String content, List<String> terms) {
    final normalized = content.replaceAll(RegExp(r'\s+'), ' ').trim();
    const width = 360;
    if (normalized.length <= width) return normalized;
    final lower = normalized.toLowerCase();
    final index =
        terms.map(lower.indexOf).where((offset) => offset >= 0).firstOrNull ??
            0;
    final start = (index - 80).clamp(0, normalized.length - width);
    return normalized.substring(start, start + width);
  }
}

class _TimelineBucket {
  var diaryCount = 0;
  var matchingCount = 0;
  var _bestScore = 0;
  AiTimelineEvidence? first;
  AiTimelineEvidence? last;
  AiTimelineEvidence? representative;
  AiTimelineEvidence? corrected;
  final _workEndSamples = <int>[];

  int get clockSamples => _workEndSamples.length;
  int? get medianWorkEndMinutes {
    if (_workEndSamples.isEmpty) return null;
    _workEndSamples.sort();
    return (_workEndSamples[(clockSamples - 1) ~/ 2] +
            _workEndSamples[clockSamples ~/ 2]) ~/
        2;
  }

  void add(AiTimelineEvidence item, int score) {
    if (item.workEndMinutes case final int minutes)
      _workEndSamples.add(minutes);
    if (first == null || item.day.compareTo(first!.day) < 0) first = item;
    if (last == null || item.day.compareTo(last!.day) > 0) last = item;
    if (score > _bestScore) {
      _bestScore = score;
      representative = item;
    }
    if (item.wasCorrected &&
        (corrected == null || item.day.compareTo(corrected!.day) > 0)) {
      corrected = item;
    }
  }
}
