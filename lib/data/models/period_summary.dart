import 'diary_entry.dart';
import 'narrative_proposal.dart';
import 'narrative_thread.dart';

enum PeriodSummaryType { month, year }

enum AnnualThreadFate {
  continued('延续'),
  transformed('转化'),
  bypassed('被绕过'),
  resolved('有记录表明已解决'),
  silent('这一年未再写到');

  const AnnualThreadFate(this.label);
  final String label;
}

class AnnualThreadContinuation {
  const AnnualThreadContinuation({
    required this.threadId,
    required this.threadName,
    required this.firstSeen,
    required this.lastSeen,
    required this.priorQuote,
    required this.fate,
    required this.note,
    required this.entryIds,
    this.proposal,
    this.completionVerified = false,
  });

  final String threadId, threadName, firstSeen, lastSeen, priorQuote, note;
  final AnnualThreadFate fate;
  final List<String> entryIds;
  final NarrativeProposal? proposal;
  final bool completionVerified;

  String get text => describe(threadName, fate, priorQuote, note,
      evidenceDate: lastSeen);

  static String describe(String threadName, AnnualThreadFate fate,
          String priorQuote, String note, {String? evidenceDate}) =>
      fate == AnnualThreadFate.silent && evidenceDate != null
          ? '$threadName · $evidenceDate\n「$priorQuote」'
          : '$threadName · ${fate.label}\n上一年留下：「$priorQuote」\n$note';

  Map<String, Object> toJson() => {
        'thread_id': threadId,
        'thread_name': threadName,
        'first_seen': firstSeen,
        'last_seen': lastSeen,
        'prior_unresolved': priorQuote,
        'fate': fate.name,
        'note': note,
        'entry_ids': entryIds,
        if (completionVerified) 'completion_verified': true,
        if (proposal case final candidate?) 'proposal': candidate.toJson(),
      };

  static AnnualThreadContinuation? tryFromJson(Map json) {
    final fate = AnnualThreadFate.values
        .where((item) => item.name == json['fate'])
        .firstOrNull;
    if (fate == null) return null;
    final fields = [
      for (final key in [
        'thread_id',
        'thread_name',
        'first_seen',
        'last_seen',
        'prior_unresolved',
        'note',
      ])
        if (json[key] case final String value when value.trim().isNotEmpty)
          value,
    ];
    if (fields.length != 6) return null;
    return AnnualThreadContinuation(
      threadId: fields[0],
      threadName: fields[1],
      firstSeen: fields[2],
      lastSeen: fields[3],
      priorQuote: fields[4],
      note: fields[5],
      fate: fate,
      entryIds: PeriodSummary._stringList(json['entry_ids']),
      proposal: NarrativeProposal.tryFromJson(json['proposal']),
      completionVerified: json['completion_verified'] == true,
    );
  }
}

enum PeriodSummaryState {
  idle,
  generating,
  completed,
  failed,
}

class PeriodPassage {
  // Older drafts sometimes put the reader prompt in the prose itself.
  // Keep quoted questions, a diary's own words and standalone passages.
  PeriodPassage withoutReviewPrompt() {
    final reading = proposal;
    if (reading == null) return this;
    var body = text.trimRight();
    if (body.endsWith('？') || body.endsWith('?')) {
      var start = 0;
      final quotes = <String>[];
      const pairs = {'「':'」', '“':'”', '『':'』', '‘':'’'};
      for (var i = 0; i < body.length; i++) {
        final c = body[i];
        if (pairs.containsKey(c)) {
          quotes.add(pairs[c]!);
        } else if (quotes.isNotEmpty && quotes.last == c) {
          quotes.removeLast();
        } else if (quotes.isEmpty && '。！!'.contains(c)) {
          start = i + 1;
        }
      }
      final tail = body.substring(start).trim();
      if (start > 0 && quotes.isEmpty && tail.length > 1 &&
          !reading.sources.any((s) => s.quote.contains(tail))) {
        body = body.substring(0,start).trimRight();
      }
    }
    if (body == text && reading.question.isEmpty) return this;
    return PeriodPassage(text:body, entryIds:entryIds,
        proposal:reading.revised(claim:body,question:''),
        direction:direction,evidenceLevel:evidenceLevel,userEndings:userEndings);
  }

  const PeriodPassage({
    required this.text,
    required this.entryIds,
    this.proposal,
    this.direction = '',
    this.evidenceLevel = '',
    this.directSources = const [],
    this.userEndings = const {},
  });

  final String text;
  final List<String> entryIds;
  final NarrativeProposal? proposal;
  // Direct observations can precede the creation of any long-lived thread.
  final List<ThreadEvidence> directSources;
  List<ThreadEvidence> get sources => proposal?.sources ?? directSources;
  final String direction, evidenceLevel;
  final Map<String, DateTime> userEndings;

  String get localBoundary {
    final dates = sources.map((s) => s.date.toIso8601String().split('T').first).toSet().toList()..sort();
    if (dates.isEmpty) return '';
    final range = dates.length == 1 ? dates.first : '${dates.first} 至 ${dates.last}';
    return '本段依据 $range 的 ${sources.map((s) => s.entryId).toSet().length} 篇日记。';
  }

  Map<String, dynamic> toJson() => {
        'text': text,
        'entryIds': entryIds,
        if (directSources.isNotEmpty) 'direct_sources': directSources.map((s)=>s.toJson()).toList(),
        if (localBoundary.isNotEmpty) 'evidence_boundary': localBoundary,
        if (proposal case final reading?) 'proposal': {
          ...reading.toJson(),
          if (localBoundary.isNotEmpty && reading.evidenceBoundary == null) ...{
            'evidence_boundary': localBoundary,
            'silence_ranges': reading.silenceRanges.map((s) => s.toJson()).toList(),
          },
          'evidence': [
            for (final source in reading.sources)
              if (source.increment == ThreadIncrement.none)
                (source.withRole(source.role ?? EvidenceRole.historicalComparison).toJson()
                  ..remove('increment_type')..['kind'] = 'citation')
              else source.toJson(),
          ],
        },
        if (direction.isNotEmpty) 'direction': direction,
        if (evidenceLevel.isNotEmpty) 'evidence_level': evidenceLevel,
        if (userEndings.isNotEmpty)
          'user_endings': userEndings
              .map((id, date) => MapEntry(id, date.toIso8601String())),
      };
}

class PeriodThreadCrossing {
  const PeriodThreadCrossing(this.threadNames, this.evidenceByThread,
      {this.subjectThreadIds = const []});

  final List<String> threadNames;
  final Map<String, List<ThreadEvidence>> evidenceByThread;
  final List<List<String>> subjectThreadIds;

  // Older summaries paired entire entries. Recheck both sides before reuse.
  bool hasIndependentScenes(Map<String, DiaryEntry> entries) {
    final groups = subjectThreadIds.isEmpty
        ? evidenceByThread.keys.map((id) => [id]).toList()
        : subjectThreadIds;
    if (groups.length != 2) return false;
    final sides = <Set<CrossingScene>>[];
    for (final group in groups) {
      final scenes = <CrossingScene>{};
      for (final id in group) {
        for (final item in evidenceByThread[id] ?? const <ThreadEvidence>[]) {
          final scene = item.crossingScene(entries[item.entryId]);
          if (scene == null) return false;
          scenes.add(scene);
        }
      }
      sides.add(scenes);
    }
    return sides.first.length == sides.last.length &&
        sides.first.containsAll(sides.last) &&
        independentScenes(sides.first).length == sides.first.length &&
        sides.first.length >= 2;
  }

  Iterable<ThreadEvidence> get evidence =>
      evidenceByThread.values.expand((items) => items);
  List<String> get entryIds =>
      evidence.map((item) => item.entryId).toSet().toList();
  Set<String> replacedEntryIds(Map<String, Set<String>> replaced) => {
        for (final row in evidenceByThread.entries)
          for (final item in row.value)
            if (replaced[row.key]?.contains(item.id) == true) item.entryId,
      };
  String get text => '「${threadNames.first}」和「${threadNames.last}」共同出现在这些日记里。';

  Map<String, dynamic> toJson() => {
        'thread_names': threadNames,
        if (subjectThreadIds.isNotEmpty) 'subject_thread_ids': subjectThreadIds,
        'evidence_by_thread': evidenceByThread.map((id, sources) =>
            MapEntry(id, sources.map((item) => item.toJson()).toList())),
      };

  static PeriodThreadCrossing? fromJson(Map json) {
    final names = PeriodSummary._stringList(json['thread_names']);
    final raw = json['evidence_by_thread'];
    if (names.length != 2 || raw is! Map || raw.length < 2) return null;
    try {
      final byThread = {
        for (final row in raw.entries)
          row.key as String: [
            for (final item in row.value as List)
              ThreadEvidence.fromJson(Map<String, dynamic>.from(item as Map)),
          ],
      };
      final groups = json['subject_thread_ids'] is List
          ? (json['subject_thread_ids'] as List)
              .map(PeriodSummary._stringList)
              .toList()
          : byThread.keys.map((id) => [id]).toList();
      final ids = groups.expand((ids) => ids).toList();
      if (groups.length != 2 ||
          ids.length != byThread.length ||
          ids.toSet().length != ids.length ||
          !ids.every(byThread.containsKey)) return null;
      Set<String> sources(List<String> group) => group
          .expand((id) => byThread[id]!)
          .map((item) => item.entryId)
          .toSet();
      final lead = sources(groups.first);
      final peer = sources(groups.last);
      if (lead.length < 2 ||
          lead.length != peer.length ||
          !lead.containsAll(peer)) return null;
      return PeriodThreadCrossing(names, byThread,
          subjectThreadIds:
              json.containsKey('subject_thread_ids') ? groups : const []);
    } on TypeError {
      return null;
    } on FormatException {
      return null;
    }
  }
}

class PeriodSummaryStatus {
  const PeriodSummaryStatus({
    required this.id,
    required this.state,
    required this.updatedAt,
    this.message,
    this.needsUpdate = false,
    this.changedEntryIds = const [],
    this.baseEntryCount = 0,
    this.currentEntryCount = 0,
  });

  final String id;
  final PeriodSummaryState state;
  final DateTime updatedAt;
  final String? message;
  final bool needsUpdate;
  final List<String> changedEntryIds;
  final int baseEntryCount;
  final int currentEntryCount;

  double get changeRatio {
    final base = baseEntryCount <= 0 ? currentEntryCount : baseEntryCount;
    if (base <= 0) return changedEntryIds.isEmpty ? 0 : 1;
    return changedEntryIds.length / base;
  }

  bool shouldAutoUpdate({double threshold = 0.25}) =>
      needsUpdate && changeRatio > threshold;

  Map<String, dynamic> toJson() => {
        'id': id,
        'state': state.name,
        'updatedAt': updatedAt.toIso8601String(),
        'message': message,
        'needsUpdate': needsUpdate,
        'changedEntryIds': changedEntryIds,
        'baseEntryCount': baseEntryCount,
        'currentEntryCount': currentEntryCount,
      };

  static PeriodSummaryStatus fromJson(Map<String, dynamic> json) {
    final stateName = json['state'] is String
        ? json['state'] as String
        : PeriodSummaryState.idle.name;
    return PeriodSummaryStatus(
      id: json['id'] is String ? json['id'] as String : '',
      state: PeriodSummaryState.values.firstWhere(
        (item) => item.name == stateName,
        orElse: () => PeriodSummaryState.idle,
      ),
      updatedAt: json['updatedAt'] is String
          ? DateTime.tryParse(json['updatedAt'] as String) ?? DateTime.now()
          : DateTime.now(),
      message: json['message'] is String ? json['message'] as String : null,
      needsUpdate:
          json['needsUpdate'] is bool ? json['needsUpdate'] as bool : false,
      changedEntryIds: PeriodSummary._stringList(json['changedEntryIds']),
      baseEntryCount: json['baseEntryCount'] is num
          ? (json['baseEntryCount'] as num).toInt()
          : 0,
      currentEntryCount: json['currentEntryCount'] is num
          ? (json['currentEntryCount'] as num).toInt()
          : 0,
    );
  }
}

class PeriodSummary {
  const PeriodSummary({
    required this.id,
    required this.type,
    required this.startDate,
    required this.endDate,
    required this.generatedAt,
    required this.entryCount,
    required this.brief,
    required this.themes,
    required this.emotions,
    required this.representativeEntryIds,
    required this.generator,
    this.coveredEntryIds = const [],
    this.relationshipHighlights = const [],
    this.stoneHighlights = const [],
    this.growthHighlights = const [],
    this.notableChanges = const [],
    this.outlook = '',
    this.editorialTrace,
    this.contextDebugSummary = '',
    this.contextSourceLines = const [],
    this.quietThreads = const [],
    this.passages = const [],
    this.passageSourceVersions = const {},
    this.evidenceBoundary = '',
    this.previousContext = const [],
    this.annualContinuations = const [],
    this.annualMainProposalId,
    this.monthlyContext,
    this.threadCrossings = const [],
  });

  final String id;
  final PeriodSummaryType type;
  final DateTime startDate;
  final DateTime endDate;
  final DateTime generatedAt;
  final int entryCount;
  final String brief;
  final List<String> themes;
  final List<String> emotions;
  final List<String> representativeEntryIds;
  final String generator;
  final List<String> coveredEntryIds;
  final List<String> relationshipHighlights;
  final List<String> stoneHighlights;
  final List<String> growthHighlights;
  final List<String> notableChanges;
  final String outlook;
  final Map<String,dynamic>? editorialTrace;
  final String contextDebugSummary;
  final List<String> contextSourceLines;
  final List<String> quietThreads;
  final List<PeriodPassage> passages;
  final Map<String, DateTime> passageSourceVersions;
  final String evidenceBoundary;
  final List<String> previousContext;
  final List<AnnualThreadContinuation> annualContinuations;
  final String? annualMainProposalId;
  final PeriodPassage? monthlyContext;
  final List<PeriodThreadCrossing> threadCrossings;

  // Old archive-only annual reports stored index cards in the reading body.
  // Keep their evidence for diagnostics without presenting it as this year's story.
  bool get archiveOnly => type == PeriodSummaryType.year && passages.isNotEmpty &&
      passages.every((p) => p.direction == 'dormant');
  String get archiveNotice => '${startDate.year} 年留下了 $entryCount 篇日记。旧版回顾只整理了往年的线索，可以在下方查看今年的原文。';
  Iterable<PeriodPassage> get readerPassages => visiblePassages.where(
      (p) => type != PeriodSummaryType.year || p.direction != 'dormant');

  Iterable<PeriodPassage> get visiblePassages sync* {
    if (monthlyContext case final context?) yield context;
    yield* passages;
  }

  Iterable<NarrativeProposal> get narrativeProposals sync* {
    yield* visiblePassages.map((item) => item.proposal).nonNulls;
    yield* annualContinuations.map((item) => item.proposal).nonNulls;
  }

  Map<String, Map<String, DateTime>> get proposalUserEndings => {
        for (final item in visiblePassages)
          if (item.proposal case final proposal?
              when item.userEndings.isNotEmpty)
            proposal.id: item.userEndings,
      };

  Map<String, List<ThreadEvidence>> get crossingEvidenceByThread {
    final grouped = <String, List<ThreadEvidence>>{};
    for (final crossing in threadCrossings) {
      for (final row in crossing.evidenceByThread.entries) {
        grouped.putIfAbsent(row.key, () => []).addAll(row.value);
      }
    }
    return grouped;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type.name,
        'startDate': startDate.toIso8601String(),
        'endDate': endDate.toIso8601String(),
        'generatedAt': generatedAt.toIso8601String(),
        'entryCount': entryCount,
        'brief': brief,
        if (themes.isNotEmpty) 'themes': themes,
        if (emotions.isNotEmpty) 'emotions': emotions,
        'representativeEntryIds': representativeEntryIds,
        'generator': generator,
        'coveredEntryIds': coveredEntryIds,
        if (relationshipHighlights.isNotEmpty) 'relationshipHighlights': relationshipHighlights,
        if (stoneHighlights.isNotEmpty) 'stoneHighlights': stoneHighlights,
        if (growthHighlights.isNotEmpty) 'growthHighlights': growthHighlights,
        if (notableChanges.isNotEmpty) 'notableChanges': notableChanges,
        'outlook': outlook,
        if(editorialTrace!=null) 'editorial_trace':editorialTrace,
        'contextDebugSummary': contextDebugSummary,
        'contextSourceLines': contextSourceLines,
        if (type == PeriodSummaryType.month && quietThreads.isNotEmpty) 'quietThreads': quietThreads,
        if (type == PeriodSummaryType.year) ...{
          'silences': quietThreads,
          'previous_year_threads': annualContinuations.map((c) => c.toJson()).toList(),
        },
        if (passages.isNotEmpty)
          'passages': passages.map((it) => it.toJson()).toList(),
        if (passageSourceVersions.isNotEmpty)
          'passageSourceVersions': passageSourceVersions
              .map((key, value) => MapEntry(key, value.toIso8601String())),
        if (evidenceBoundary.isNotEmpty) 'evidence_boundary': evidenceBoundary,
        if (previousContext.isNotEmpty) 'previous_context': previousContext,
        if (annualContinuations.isNotEmpty)
          'annual_continuations':
              annualContinuations.map((item) => item.toJson()).toList(),
        if (annualMainProposalId != null)
          'main_melody_proposal_id': annualMainProposalId,
        if (monthlyContext case final context?)
          'monthly_context': context.toJson(),
        if (threadCrossings.isNotEmpty)
          'thread_crossings':
              threadCrossings.map((item) => item.toJson()).toList(),
      };

  static PeriodSummary fromJson(Map<String, dynamic> json) {
    final typeName = json['type'] is String
        ? json['type'] as String
        : PeriodSummaryType.month.name;
    final entryCount = json['entryCount'];
    final passages = _passages(json['passages']);
    var brief = json['brief'] is String ? json['brief'] as String : '';
    if (typeName == 'month' && json['generator'].toString().startsWith('ai-')) {
      for (final (i, p) in passages.indexed) {
        final clean = p.withoutReviewPrompt();
        if (clean.text != p.text) brief = brief.replaceFirst(p.text, clean.text);
        passages[i] = clean;
      }
    }
    return PeriodSummary(
      id: json['id'] is String ? json['id'] as String : '',
      type: PeriodSummaryType.values.firstWhere(
        (item) => item.name == typeName,
        orElse: () => PeriodSummaryType.month,
      ),
      startDate: json['startDate'] is String
          ? DateTime.tryParse(json['startDate'] as String) ?? DateTime.now()
          : DateTime.now(),
      endDate: json['endDate'] is String
          ? DateTime.tryParse(json['endDate'] as String) ?? DateTime.now()
          : DateTime.now(),
      generatedAt: json['generatedAt'] is String
          ? DateTime.tryParse(json['generatedAt'] as String) ?? DateTime.now()
          : DateTime.now(),
      entryCount: entryCount is num ? entryCount.toInt() : 0,
      evidenceBoundary: json['evidence_boundary'] is String
          ? json['evidence_boundary'] as String
          : '',
      previousContext: _stringList(json['previous_context']),
      annualContinuations: [
        if (json['annual_continuations'] case final List values)
          for (final value in values.whereType<Map>())
            if (AnnualThreadContinuation.tryFromJson(value) case final item?)
              item,
      ],
      annualMainProposalId: json['main_melody_proposal_id'] is String
          ? json['main_melody_proposal_id'] as String
          : null,
      monthlyContext: _passages([json['monthly_context']]).firstOrNull,
      threadCrossings: [
        if (json['thread_crossings'] case final List values)
          for (final value in values.whereType<Map>())
            if (PeriodThreadCrossing.fromJson(value) case final crossing?)
              crossing,
      ],
      brief: brief,
      themes: _stringList(json['themes']),
      emotions: _stringList(json['emotions']),
      representativeEntryIds: _stringList(json['representativeEntryIds']),
      generator:
          json['generator'] is String ? json['generator'] as String : 'unknown',
      coveredEntryIds: _stringList(json['coveredEntryIds']),
      relationshipHighlights: _stringList(json['relationshipHighlights']),
      stoneHighlights: _stringList(json['stoneHighlights']),
      growthHighlights: _stringList(json['growthHighlights']),
      notableChanges: _stringList(json['notableChanges']),
      outlook: json['outlook'] is String ? json['outlook'] as String : '',
      editorialTrace: json['editorial_trace'] is Map ? Map<String,dynamic>.from(json['editorial_trace']) : null,
      contextDebugSummary: json['contextDebugSummary'] is String
          ? json['contextDebugSummary'] as String
          : '',
      contextSourceLines: _stringList(json['contextSourceLines']),
      quietThreads: _stringList(json['silences'] ?? json['quietThreads']),
      passages: passages,
      passageSourceVersions: _versions(json['passageSourceVersions']),
    );
  }

  static List<String> _stringList(Object? value) =>
      (value is List ? value : const [])
          .map((item) => item.toString().trim())
          .where((item) => item.isNotEmpty)
          .toList();

  static List<PeriodPassage> _passages(Object? value) => [
        if (value is List)
          for (final item in value.whereType<Map>())
            if (item['text'] case final String text when text.trim().isNotEmpty)
              PeriodPassage(
                  text: text,
                  entryIds: _stringList(item['entryIds']),
                  proposal: NarrativeProposal.tryFromJson(item['proposal']),
                  directSources: [
                    if (item['direct_sources'] is List)
                      for (final row in (item['direct_sources'] as List).whereType<Map>())
                        ThreadEvidence.fromJson(Map<String,dynamic>.from(row)),
                  ],
                  direction: item['direction'] is String
                      ? item['direction'] as String
                      : '',
                  evidenceLevel: item['evidence_level'] is String
                      ? item['evidence_level'] as String
                      : '',
                  userEndings: _versions(item['user_endings'])),
      ];

  static Map<String, DateTime> _versions(Object? value) => {
        if (value is Map)
          for (final item in value.entries)
            if (item.key case final String id)
              if (DateTime.tryParse('${item.value}') case final date?) id: date,
      };
}
