import 'narrative_proposal.dart';
import 'narrative_thread.dart';

enum MemorySourceStatus { current, unverified, needsReview }

enum ProfileObservationKind {
  stablePreference,
  recentNeed,
  contextChoice,
  hypothesis
}

class ProfileObservation {
  const ProfileObservation({
    required this.text,
    required this.kind,
    required this.sourceIds,
    required this.from,
    required this.through,
    this.userRevised = false,
    this.userConfirmed = false,
    this.correctionId,
    this.portrait,
    this.proposal,
  });

  final String text;
  final ProfileObservationKind kind;
  final List<String> sourceIds;
  final DateTime from;
  final DateTime through;
  final bool userRevised;
  final bool userConfirmed;
  final String? correctionId;
  final ProfilePortrait? portrait;
  final NarrativeProposal? proposal;

  DateTime? get lastSupportingDate {
    final candidate = proposal;
    if (candidate == null) return null;
    DateTime? latest;
    for (final source in candidate.sources) {
      if (candidate.counterEvidenceIds.contains(source.id)) continue;
      if (latest == null || source.date.isAfter(latest)) latest = source.date;
    }
    return latest;
  }

  Map<String, dynamic> toJson() => {
        'text': text,
        'kind': kind.name,
        'sourceIds': sourceIds,
        'from': from.toIso8601String(),
        'through': through.toIso8601String(),
        if (userRevised) 'userRevised': true,
        if (userConfirmed) 'userConfirmed': true,
        if (correctionId != null) 'correctionId': correctionId,
        if (portrait != null) 'portrait': portrait!.toJson(),
        if (proposal case final candidate?) 'proposal': candidate.toJson(),
      };

  static ProfileObservation? fromJson(Object? value) {
    if (value is! Map) return null;
    final text = value['text'];
    final from = DateTime.tryParse('${value['from']}');
    final through = DateTime.tryParse('${value['through']}');
    final kind = ProfileObservationKind.values
        .where((kind) => kind.name == value['kind'])
        .firstOrNull;
    final rawIds = value['sourceIds'];
    final ids = rawIds is List
        ? rawIds
            .whereType<String>()
            .where((id) => id.isNotEmpty)
            .toSet()
            .toList()
        : const <String>[];
    if (text is! String ||
        text.trim().isEmpty ||
        kind == null ||
        from == null ||
        through == null ||
        through.isBefore(from) ||
        ids.isEmpty) return null;
    return ProfileObservation(
        text: text,
        kind: kind,
        sourceIds: ids,
        from: from,
        through: through,
        userRevised: value['userRevised'] == true,
        userConfirmed: value['userConfirmed'] == true,
        correctionId: value['correctionId'] is String
            ? value['correctionId'] as String
            : null,
        portrait: ProfilePortrait.fromJson(value['portrait']),
        proposal: NarrativeProposal.tryFromJson(value['proposal']));
  }
}

class ProfilePortrait {
  const ProfilePortrait({
    required this.scene,
    required this.meaning,
    required this.tension,
    required this.counterpoint,
    this.question = '',
    required this.quote,
    required this.quoteSourceId,
    required this.counterQuote,
    required this.counterSourceId,
    this.emotion = '',
    this.need = '',
    this.possibleProtection = '',
    this.possibleCost = '',
    this.counterCondition = '',
    this.stage = '',
    this.currentPhase = false,
  });

  final String scene;
  final String meaning;
  final String tension;
  final String counterpoint;
  final String question;
  final String quote;
  final String quoteSourceId;
  final String counterQuote;
  final String counterSourceId;
  final String emotion;
  final String need;
  final String possibleProtection;
  final String possibleCost;
  final String counterCondition;
  final String stage;
  final bool currentPhase;

  Map<String, dynamic> toJson() => {
        'scene': scene,
        'meaning': meaning,
        'tension': tension,
        'counterpoint': counterpoint,
        if (question.isNotEmpty) 'question': question,
        'quote': quote,
        'quoteSourceId': quoteSourceId,
        'counterQuote': counterQuote,
        'counterSourceId': counterSourceId,
        if (emotion.isNotEmpty) 'emotion': emotion,
        if (need.isNotEmpty) 'need': need,
        if (possibleProtection.isNotEmpty)
          'possibleProtection': possibleProtection,
        if (possibleCost.isNotEmpty) 'possibleCost': possibleCost,
        if (counterCondition.isNotEmpty) 'counterCondition': counterCondition,
        'stage': stage,
        'currentPhase': currentPhase,
      };

  static ProfilePortrait? fromJson(Object? value) {
    if (value is! Map) return null;
    String text(String key) =>
        (value[key] is String ? value[key] as String : '').trim();
    final requiredFields = [
      'scene',
      'meaning',
      'tension',
      'counterpoint',
      'quote',
      'quoteSourceId',
      'counterQuote',
      'counterSourceId',
    ];
    if (requiredFields.any((key) => text(key).isEmpty)) return null;
    final stage = text('stage');
    return ProfilePortrait(
      scene: text('scene'),
      meaning: text('meaning'),
      tension: text('tension'),
      counterpoint: text('counterpoint'),
      question: text('question'),
      quote: text('quote'),
      quoteSourceId: text('quoteSourceId'),
      counterQuote: text('counterQuote'),
      counterSourceId: text('counterSourceId'),
      emotion: text('emotion'),
      need: text('need'),
      possibleProtection: text('possibleProtection'),
      possibleCost: text('possibleCost'),
      counterCondition: text('counterCondition'),
      stage: const {'萌芽', '活跃', '转折', '沉寂', '回响'}.contains(stage) ? stage : '',
      currentPhase: value['currentPhase'] == true,
    );
  }
}

class MemoryEntry {
  const MemoryEntry({
    required this.id,
    required this.sourceEntryId,
    required this.date,
    required this.createdAt,
    DateTime? updatedAt,
    DateTime? lastReferencedAt,
    required this.summary,
    required this.keywords,
    required this.emotion,
    required this.people,
    required this.tags,
    this.evidenceEntryIds = const [],
    this.sourceVersions = const {},
    this.correctionVersions = const {},
    this.profileObservations = const [],
    this.profileDiaryVersions,
    this.profileAffirmation,
    this.conflictSources = const {},
    this.mergedMemoryIds = const [],
    this.importance = 0.56,
    this.confidence = 0.58,
    this.referenceCount = 0,
    this.decay = 0,
    this.archived = false,
    this.userImportant = false,
  })  : updatedAt = updatedAt ?? createdAt,
        lastReferencedAt = lastReferencedAt ?? createdAt;

  final String id;
  final String sourceEntryId;
  final DateTime date;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime lastReferencedAt;
  final String summary;
  final List<String> keywords;
  final String emotion;
  final List<String> people;
  final List<String> tags;
  final List<String> evidenceEntryIds;
  final Map<String, DateTime> sourceVersions;
  final Map<String, DateTime> correctionVersions;
  final List<ProfileObservation> profileObservations;
  final Map<String, DateTime>? profileDiaryVersions;
  final ThreadEvidence? profileAffirmation;
  final Map<String, ({DateTime diaryVersion, DateTime memoryVersion})>
      conflictSources;
  // An in-memory projection. The underlying memory records are stored separately.
  final List<String> mergedMemoryIds;
  final double importance;
  final double confidence;
  final int referenceCount;
  final double decay;
  final bool archived;
  final bool userImportant;

  String get title {
    if (tags.isNotEmpty) return tags.first;
    if (keywords.isNotEmpty) return keywords.first;
    return '${date.month}月${date.day}日的记忆';
  }

  List<String> get allSourceEntryIds {
    final ids = <String>{
      if (sourceEntryId.trim().isNotEmpty) sourceEntryId.trim(),
      ...evidenceEntryIds.map((id) => id.trim()).where((id) => id.isNotEmpty),
    };
    return ids.toList(growable: false);
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'sourceEntryId': sourceEntryId,
        'date': date.toIso8601String(),
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'lastReferencedAt': lastReferencedAt.toIso8601String(),
        'summary': summary,
        'keywords': keywords,
        'emotion': emotion,
        'people': people,
        'tags': tags,
        'evidenceEntryIds': evidenceEntryIds,
        if (sourceVersions.isNotEmpty)
          'sourceVersions': sourceVersions.map(
            (id, version) => MapEntry(id, version.toIso8601String()),
          ),
        if (correctionVersions.isNotEmpty)
          'correctionVersions': correctionVersions.map(
            (id, version) => MapEntry(id, version.toIso8601String()),
          ),
        if (profileObservations.isNotEmpty)
          'profileObservations':
              profileObservations.map((item) => item.toJson()).toList(),
        if (profileDiaryVersions case final versions?)
          'profileDiaryVersions': versions.map(
            (id, version) => MapEntry(id, version.toIso8601String()),
          ),
        if (profileAffirmation case final source?)
          'profile_affirmation': source.toJson(),
        if (conflictSources.isNotEmpty)
          'conflictSources': conflictSources.map(
            (id, link) => MapEntry(id, [
              link.diaryVersion.toIso8601String(),
              link.memoryVersion.toIso8601String()
            ]),
          ),
        'importance': importance,
        'confidence': confidence,
        'referenceCount': referenceCount,
        'decay': decay,
        'archived': archived,
        if (userImportant) 'userImportant': true,
      };

  static MemoryEntry fromJson(Map<String, dynamic> json) {
    final date =
        DateTime.tryParse(_stringValue(json['date'])) ?? DateTime.now();
    final createdAt =
        DateTime.tryParse(_stringValue(json['createdAt'])) ?? date;
    final evidenceEntryIds = _stringList(json['evidenceEntryIds']);
    return MemoryEntry(
      id: _stringValue(json['id']).isEmpty
          ? '${_stringValue(json['sourceEntryId']).isEmpty ? 'memory' : _stringValue(json['sourceEntryId'])}-${date.microsecondsSinceEpoch}'
          : _stringValue(json['id']),
      sourceEntryId: _stringValue(json['sourceEntryId']),
      date: date,
      createdAt: createdAt,
      updatedAt:
          DateTime.tryParse(_stringValue(json['updatedAt'])) ?? createdAt,
      lastReferencedAt:
          DateTime.tryParse(_stringValue(json['lastReferencedAt'])) ??
              createdAt,
      summary: _stringValue(json['summary']),
      keywords: _stringList(json['keywords']),
      emotion: _stringValue(json['emotion']),
      people: _stringList(json['people']),
      tags: _stringList(json['tags']),
      evidenceEntryIds: evidenceEntryIds.isEmpty
          ? _legacyEvidenceEntryIds(json['sourceEntryId'])
          : evidenceEntryIds,
      sourceVersions: _sourceVersions(json['sourceVersions']),
      correctionVersions: _sourceVersions(json['correctionVersions']),
      profileObservations: json['profileObservations'] is List
          ? (json['profileObservations'] as List)
              .map(ProfileObservation.fromJson)
              .nonNulls
              .toList()
          : const [],
      profileDiaryVersions: json['profileDiaryVersions'] is Map
          ? _sourceVersions(json['profileDiaryVersions'])
          : null,
      profileAffirmation: _decodeAffirmation(json['profile_affirmation']),
      conflictSources: _conflictSources(json['conflictSources']),
      importance: _doubleValue(json['importance'], fallback: 0.56),
      confidence: _doubleValue(json['confidence'], fallback: 0.58),
      referenceCount: _intValue(json['referenceCount']),
      decay: _doubleValue(json['decay'], fallback: 0),
      archived: _boolValue(json['archived']),
      userImportant: json['userImportant'] == true,
    );
  }

  MemoryEntry copyWith({
    String? summary,
    DateTime? updatedAt,
    DateTime? lastReferencedAt,
    double? importance,
    double? confidence,
    int? referenceCount,
    double? decay,
    bool? archived,
    bool? userImportant,
    String? sourceEntryId,
    List<String>? evidenceEntryIds,
    Map<String, DateTime>? sourceVersions,
    Map<String, DateTime>? correctionVersions,
    List<ProfileObservation>? profileObservations,
    bool clearProfileAffirmation = false,
    Map<String, ({DateTime diaryVersion, DateTime memoryVersion})>?
        conflictSources,
  }) {
    return MemoryEntry(
      id: id,
      sourceEntryId: sourceEntryId ?? this.sourceEntryId,
      date: date,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      lastReferencedAt: lastReferencedAt ?? this.lastReferencedAt,
      summary: summary ?? this.summary,
      keywords: keywords,
      emotion: emotion,
      people: people,
      tags: tags,
      evidenceEntryIds: evidenceEntryIds ?? this.evidenceEntryIds,
      sourceVersions: sourceVersions ?? this.sourceVersions,
      correctionVersions: correctionVersions ?? this.correctionVersions,
      profileObservations: profileObservations ?? this.profileObservations,
      profileDiaryVersions: profileDiaryVersions,
      profileAffirmation: clearProfileAffirmation ? null : profileAffirmation,
      conflictSources: conflictSources ?? this.conflictSources,
      importance: importance ?? this.importance,
      confidence: confidence ?? this.confidence,
      referenceCount: referenceCount ?? this.referenceCount,
      decay: decay ?? this.decay,
      archived: archived ?? this.archived,
      userImportant: userImportant ?? this.userImportant,
    );
  }

  static ThreadEvidence? _decodeAffirmation(Object? data) {
    if (data is! Map<String, dynamic>) return null;
    try {
      return ThreadEvidence.fromJson(data);
    } on Object {
      return null;
    }
  }

  static String _stringValue(Object? value) =>
      value is String ? value : value?.toString() ?? '';

  static Map<String, DateTime> _sourceVersions(Object? value) {
    if (value is! Map) return const {};
    final versions = <String, DateTime>{};
    for (final item in value.entries) {
      final id = _stringValue(item.key);
      final version = DateTime.tryParse(_stringValue(item.value));
      if (id.isNotEmpty && version != null) versions[id] = version;
    }
    return versions;
  }

  static Map<String, ({DateTime diaryVersion, DateTime memoryVersion})>
      _conflictSources(Object? value) {
    if (value is! Map) return const {};
    final links = <String, ({DateTime diaryVersion, DateTime memoryVersion})>{};
    for (final item in value.entries) {
      final raw = item.value;
      if (item.key is! String || raw is! List || raw.length != 2) continue;
      final diary = DateTime.tryParse(_stringValue(raw.first));
      final memory = DateTime.tryParse(_stringValue(raw.last));
      if (diary != null && memory != null) {
        links[item.key] = (diaryVersion: diary, memoryVersion: memory);
      }
    }
    return links;
  }

  static List<String> _stringList(Object? value) {
    if (value is! List) return const [];
    return value
        .where((item) => item != null)
        .map((item) => item.toString().trim())
        .where((item) => item.isNotEmpty)
        .toList();
  }

  static List<String> _legacyEvidenceEntryIds(Object? sourceEntryId) {
    final id = sourceEntryId?.toString().trim() ?? '';
    return id.isEmpty ? const [] : [id];
  }

  static double _doubleValue(Object? value, {required double fallback}) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '') ?? fallback;
  }

  static int _intValue(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  static bool _boolValue(Object? value) {
    if (value is bool) return value;
    if (value is String) return value.toLowerCase() == 'true';
    return false;
  }
}
