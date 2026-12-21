import 'diary_entry.dart';
import 'narrative_proposal.dart';
import 'narrative_thread.dart';

class EntrySummary {
  const EntrySummary({
    required this.entryId,
    required this.date,
    required this.entryUpdatedAt,
    required this.generatedAt,
    required this.title,
    required this.brief,
    required this.keyPoints,
    required this.topics,
    required this.people,
    required this.places,
    required this.emotion,
    required this.importance,
    required this.importantQuotes,
    required this.generator,
    this.qualityScore = 0,
    this.qualityWarnings = const [],
    this.revision = 1,
    this.correctedAt,
    this.dayTitle = '',
    this.dayNarrative = '',
    this.dayQuote = '',
    this.dayAnchor = '',
    this.dayUserLine = '',
    this.dayProposal,
  });

  final String entryId;
  final DateTime date;
  final DateTime entryUpdatedAt;
  final DateTime generatedAt;
  final String title;
  final String brief;
  final List<String> keyPoints;
  final List<String> topics;
  final List<String> people;
  final List<String> places;
  final String emotion;
  final double importance;
  final List<String> importantQuotes;
  final String generator;
  final double qualityScore;
  final List<String> qualityWarnings;
  final int revision;
  final DateTime? correctedAt;
  final String dayTitle;
  final String dayNarrative;
  final String dayQuote;
  final String dayAnchor;
  final String dayUserLine;
  final NarrativeProposal? dayProposal;

  /// Older entries stored a recap and an interpretation separately.
  String get dayAnalysisText {
    final proposal = dayProposal;
    if (proposal == null) return '';
    final claim = proposal.claim.trimRight();
    final question = proposal.question;
    return question.isNotEmpty && claim != question && claim.endsWith(question)
        ? claim.substring(0, claim.length - question.length).trimRight()
        : claim;
  }

  bool hasVerifiedDayNarrative(DiaryEntry? source,
      {Map<String, DiaryEntry> historical = const {}}) {
    final proposal = dayProposal;
    return source != null &&
        source.id == entryId &&
        entryUpdatedAt.isAtSameMomentAs(source.updatedAt) &&
        dayNarrative.isNotEmpty &&
        dayAnchor.isNotEmpty &&
        source.content.contains(dayAnchor) &&
        (dayQuote.isEmpty || source.content.contains(dayQuote)) &&
        proposal != null &&
        proposal.sources.isNotEmpty &&
        // Older merged readings marked other entries as the primary scene.
        // Keep historical comparisons, but don't present a merged draft as this entry.
        proposal.sources.every((anchor) =>
            anchor.entryId == entryId || anchor.role != EvidenceRole.dayObservation) &&
        proposal.sources.every((anchor) => anchor.matches(
            anchor.entryId == entryId ? source : historical[anchor.entryId]));
  }

  EntrySummary copyWith({
    DateTime? date,
    DateTime? generatedAt,
    DateTime? entryUpdatedAt,
    String? title,
    String? brief,
    List<String>? keyPoints,
    List<String>? topics,
    List<String>? people,
    List<String>? places,
    String? emotion,
    double? importance,
    List<String>? importantQuotes,
    String? generator,
    double? qualityScore,
    List<String>? qualityWarnings,
    int? revision,
    DateTime? correctedAt,
    String? dayTitle,
    String? dayNarrative,
    String? dayQuote,
    String? dayAnchor,
    String? dayUserLine,
    NarrativeProposal? dayProposal,
    bool clearDayProposal = false,
  }) {
    return EntrySummary(
      entryId: entryId,
      date: date ?? this.date,
      entryUpdatedAt: entryUpdatedAt ?? this.entryUpdatedAt,
      generatedAt: generatedAt ?? this.generatedAt,
      title: title ?? this.title,
      brief: brief ?? this.brief,
      keyPoints: keyPoints ?? this.keyPoints,
      topics: topics ?? this.topics,
      people: people ?? this.people,
      places: places ?? this.places,
      emotion: emotion ?? this.emotion,
      importance: importance ?? this.importance,
      importantQuotes: importantQuotes ?? this.importantQuotes,
      generator: generator ?? this.generator,
      qualityScore: qualityScore ?? this.qualityScore,
      qualityWarnings: qualityWarnings ?? this.qualityWarnings,
      revision: revision ?? this.revision,
      correctedAt: correctedAt ?? this.correctedAt,
      dayTitle: dayTitle ?? this.dayTitle,
      dayNarrative: dayNarrative ?? this.dayNarrative,
      dayQuote: dayQuote ?? this.dayQuote,
      dayAnchor: dayAnchor ?? this.dayAnchor,
      dayUserLine: dayUserLine ?? this.dayUserLine,
      dayProposal: clearDayProposal ? null : dayProposal ?? this.dayProposal,
    );
  }

  Map<String, dynamic> toJson() => {
        'entryId': entryId,
        'date': date.toIso8601String(),
        'entryUpdatedAt': entryUpdatedAt.toIso8601String(),
        'generatedAt': generatedAt.toIso8601String(),
        'title': title,
        'brief': brief,
        'keyPoints': keyPoints,
        'topics': topics,
        'people': people,
        'places': places,
        'emotion': emotion,
        'importance': importance,
        'importantQuotes': importantQuotes,
        'generator': generator,
        'qualityScore': qualityScore,
        'qualityWarnings': qualityWarnings,
        'revision': revision,
        if (correctedAt != null) 'correctedAt': correctedAt!.toIso8601String(),
        if (dayNarrative.isNotEmpty) ...{
          'dayTitle': dayTitle,
          'dayNarrative': dayNarrative,
          'dayQuote': dayQuote,
          if (dayAnchor.isNotEmpty) 'dayAnchor': dayAnchor,
        },
        if (dayUserLine.isNotEmpty) 'dayUserLine': dayUserLine,
        if (dayProposal case final proposal?) 'dayProposal': proposal.toJson(),
      };

  static EntrySummary fromJson(Map<String, dynamic> json) {
    final entryUpdatedAt = _dateValue(json['entryUpdatedAt']) ?? DateTime.now();
    return EntrySummary(
      entryId: _stringValue(json['entryId']),
      date: _dateValue(json['date']) ?? entryUpdatedAt,
      entryUpdatedAt: entryUpdatedAt,
      generatedAt: _dateValue(json['generatedAt']) ?? DateTime.now(),
      title: _stringValue(json['title']),
      brief: _stringValue(json['brief']),
      keyPoints: _stringList(json['keyPoints']),
      topics: _stringList(json['topics']),
      people: _stringList(json['people']),
      places: _stringList(json['places']),
      emotion: _stringValue(json['emotion']),
      importance: _doubleValue(json['importance']) ?? 0.5,
      importantQuotes: _stringList(json['importantQuotes']),
      generator: _stringValue(json['generator'], fallback: 'unknown'),
      qualityScore:
          (_doubleValue(json['qualityScore']) ?? 0).clamp(0, 1).toDouble(),
      qualityWarnings: _stringList(json['qualityWarnings']),
      revision: _intValue(json['revision']) ?? 1,
      correctedAt: _dateValue(json['correctedAt']),
      dayTitle: _stringValue(json['dayTitle']),
      dayNarrative: _stringValue(json['dayNarrative']),
      dayQuote: _stringValue(json['dayQuote']),
      dayAnchor: _stringValue(json['dayAnchor']),
      dayUserLine: _stringValue(json['dayUserLine']),
      dayProposal: NarrativeProposal.tryFromJson(json['dayProposal']),
    );
  }

  static String _stringValue(Object? value, {String fallback = ''}) =>
      value is String ? value : fallback;

  static DateTime? _dateValue(Object? value) =>
      value is String ? DateTime.tryParse(value) : null;

  static double? _doubleValue(Object? value) =>
      value is num ? value.toDouble() : null;

  static int? _intValue(Object? value) => value is num ? value.toInt() : null;

  static List<String> _stringList(Object? value) {
    if (value is! List) return const [];
    return value
        .map((item) => item.toString().trim())
        .where((item) => item.isNotEmpty)
        .toList();
  }
}

class EntrySummaryRevision {
  const EntrySummaryRevision({
    required this.id,
    required this.entryId,
    required this.revision,
    required this.createdAt,
    required this.previousTitle,
    required this.updatedTitle,
    required this.previousBrief,
    required this.updatedBrief,
    required this.previousQualityScore,
    required this.updatedQualityScore,
    this.reason = 'user-corrected',
  });

  final String id;
  final String entryId;
  final int revision;
  final DateTime createdAt;
  final String previousTitle;
  final String updatedTitle;
  final String previousBrief;
  final String updatedBrief;
  final double previousQualityScore;
  final double updatedQualityScore;
  final String reason;

  Map<String, dynamic> toJson() => {
        'id': id,
        'entryId': entryId,
        'revision': revision,
        'createdAt': createdAt.toIso8601String(),
        'previousTitle': previousTitle,
        'updatedTitle': updatedTitle,
        'previousBrief': previousBrief,
        'updatedBrief': updatedBrief,
        'previousQualityScore': previousQualityScore,
        'updatedQualityScore': updatedQualityScore,
        'reason': reason,
      };

  static EntrySummaryRevision fromJson(Map<String, dynamic> json) {
    return EntrySummaryRevision(
      id: EntrySummary._stringValue(json['id']),
      entryId: EntrySummary._stringValue(json['entryId']),
      revision: EntrySummary._intValue(json['revision']) ?? 1,
      createdAt: EntrySummary._dateValue(json['createdAt']) ??
          DateTime.fromMillisecondsSinceEpoch(0),
      previousTitle: EntrySummary._stringValue(json['previousTitle']),
      updatedTitle: EntrySummary._stringValue(json['updatedTitle']),
      previousBrief: EntrySummary._stringValue(json['previousBrief']),
      updatedBrief: EntrySummary._stringValue(json['updatedBrief']),
      previousQualityScore:
          (EntrySummary._doubleValue(json['previousQualityScore']) ?? 0)
              .clamp(0, 1)
              .toDouble(),
      updatedQualityScore:
          (EntrySummary._doubleValue(json['updatedQualityScore']) ?? 0)
              .clamp(0, 1)
              .toDouble(),
      reason: EntrySummary._stringValue(
        json['reason'],
        fallback: 'user-corrected',
      ),
    );
  }
}
