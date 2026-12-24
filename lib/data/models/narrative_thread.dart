import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'diary_entry.dart';

// Ephemeral source coordinates. Never persist the surrounding paragraph.
typedef CrossingScene = ({String entryId, String day, String text});

List<CrossingScene> independentScenes(Iterable<CrossingScene> candidates) {
  final ordered = candidates.toList()..sort((a, b) => b.day.compareTo(a.day));
  final days = <String>{};
  final texts = <String>{};
  final chosen = <CrossingScene>[];
  for (final scene in ordered) {
    if (days.contains(scene.day) || texts.contains(scene.text)) continue;
    days.add(scene.day);
    texts.add(scene.text);
    chosen.add(scene);
  }
  // A copied paragraph on the newest day can hide another scene on that day.
  if (chosen.length == 1 && ordered.length > 2) {
    final otherDay = ordered.where((s) => s.day != chosen.first.day).firstOrNull;
    final otherText = ordered.where((s) => s.text != chosen.first.text).firstOrNull;
    if (otherDay != null && otherText != null) return [otherText, otherDay];
  }
  return chosen;
}

enum NarrativeThreadType { event, relationship, pattern, state }

enum ThreadStage { seed, active, turning, dormant, echo, ended }

enum ThreadIncrement {
  newEvidence,
  stateChange,
  counterExample,
  silenceBroken,
  none
}

enum EvidenceValidity { valid, superseded, expired, historical }

enum EvidenceRole { dayObservation, historicalComparison }

enum ProposalVerdict { correct, overstated, wrong, supplement }

class NarrativeIntent {
  const NarrativeIntent(
      this.proposalId, this.threadIds, this.text, this.createdAt,
      {this.sourceEntryIds = const {}, this.hypothesisKey});

  final String proposalId, text;
  final String? hypothesisKey;
  final Set<String> threadIds, sourceEntryIds;
  final DateTime createdAt;

  String get id => narrativeId([proposalId, text]);

  Map<String, Object> toJson() => {
        'proposal_id': proposalId,
        'thread_ids': threadIds.toList(),
        'text': text,
        'created_at': createdAt.toIso8601String(),
        if (hypothesisKey != null) 'hypothesis_key': hypothesisKey!,
        if (sourceEntryIds.isNotEmpty)
          'source_entry_ids': sourceEntryIds.toList(),
      };

  factory NarrativeIntent.fromJson(Map<String, dynamic> json) =>
      NarrativeIntent(
        json['proposal_id'] as String,
        Set<String>.from(json['thread_ids'] as List),
        json['text'] as String,
        DateTime.parse(json['created_at'] as String),
        hypothesisKey: json['hypothesis_key'] as String?,
        sourceEntryIds:
            Set<String>.from(json['source_entry_ids'] as List? ?? []),
      );
}

String narrativeId(Iterable<Object?> parts) =>
    sha256.convert(utf8.encode(jsonEncode(parts.toList()))).toString();

class ThreadEvidence {
  const ThreadEvidence({
    required this.id,
    required this.entryId,
    required this.date,
    required this.quote,
    required this.increment,
    required this.context,
    required this.version,
    required this.recordedAt,
    this.role,
  });

  factory ThreadEvidence.anchor(DiaryEntry entry, String quote,
      ThreadIncrement increment, String context, DateTime recordedAt,
      {EvidenceRole? role}) {
    final version = entry.updatedAt.microsecondsSinceEpoch;
    return ThreadEvidence(
      id: narrativeId([entry.id, version, quote]),
      entryId: entry.id,
      date: entry.date,
      quote: quote,
      increment: increment,
      context: context,
      version: version,
      recordedAt: recordedAt,
      role: role,
    );
  }

  final String id, entryId, quote, context;
  final DateTime date, recordedAt;
  final ThreadIncrement increment;
  final EvidenceRole? role;
  final int version;

  ThreadEvidence withRole(EvidenceRole value) => ThreadEvidence(
        id: id, entryId: entryId, date: date, quote: quote, increment: increment,
        context: context, version: version, recordedAt: recordedAt, role: value,
      );

  bool matches(DiaryEntry? entry) =>
      entry != null &&
      entry.id == entryId &&
      entry.updatedAt.microsecondsSinceEpoch == version &&
      entry.dayKey == DiaryEntry.dateKey(date) &&
      quote.trim().isNotEmpty &&
      entry.content.contains(quote);

  CrossingScene? crossingScene(DiaryEntry? entry) {
    if (entry == null || !matches(entry)) return null;
    String? paragraph;
    for (final line in entry.content.split('\n')) {
      if (!line.contains(quote.trim())) continue;
      if (paragraph != null) return null;
      paragraph = line.trim().replaceAll(RegExp(r'\s+'), ' ');
    }
    if (paragraph == null) return null;
    return (entryId: entryId, day: entry.dayKey, text: paragraph);
  }

  Map<String, Object?> toJson() => {
        'evidence_id': id,
        'entry_id': entryId,
        'date': date.toIso8601String(),
        'quote': quote,
        'increment_type': increment.name,
        if (role != null) 'role': role!.name,
        'context': context,
        'version': version,
        'timestamp_recorded': recordedAt.toIso8601String(),
      };

  factory ThreadEvidence.fromJson(Map<String, dynamic> json) => ThreadEvidence(
        id: json['evidence_id'] as String,
        entryId: json['entry_id'] as String,
        date: DateTime.parse(json['date'] as String),
        quote: json['quote'] as String,
        increment: json['kind'] == 'citation' && json['increment_type'] == null
            ? ThreadIncrement.none
            : ThreadIncrement.values.byName(json['increment_type'] as String),
        context: json['context'] as String,
        role: EvidenceRole.values
            .where((role) => role.name == json['role'])
            .firstOrNull,
        version: json['version'] as int,
        recordedAt: DateTime.parse(json['timestamp_recorded'] as String),
      );
}

class EvidenceCertificate {
  const EvidenceCertificate(this.evidence, this.stage, this.validity,
      {this.supersededBy});
  final ThreadEvidence evidence;
  final ThreadStage stage;
  final EvidenceValidity validity;
  final String? supersededBy;

  bool get supportsProposal =>
      validity == EvidenceValidity.valid ||
      validity == EvidenceValidity.historical;

  Map<String, Object?> toJson() => {
        'source_entry': evidence.entryId,
        'version': evidence.version,
        'lifecycle_at_time': stage.name,
        'current_validity': validity.name,
        'superseded_by': supersededBy,
        'timestamp_recorded': evidence.recordedAt.toIso8601String(),
        'timestamp_real_world': DiaryEntry.dateKey(evidence.date),
      };
}

class ThreadObservation {
  const ThreadObservation(this.threadId, this.type, this.name, this.evidence,
      {this.tension, this.supersedesEvidenceId});

  static String idFor(NarrativeThreadType type, String name) => narrativeId(
      [type.name, name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ')]);

  final String threadId, name;
  final NarrativeThreadType type;
  final ThreadEvidence evidence;
  final String? tension;
  final String? supersedesEvidenceId;

  Map<String, Object?> toJson() => {
        'thread_id': threadId,
        'type': type.name,
        'name': name,
        'evidence': evidence.toJson(),
        'unresolved_tension': tension,
        if (supersedesEvidenceId != null)
          'supersedes_evidence_id': supersedesEvidenceId,
      };

  factory ThreadObservation.fromJson(Map<String, dynamic> json) =>
      ThreadObservation(
        json['thread_id'] as String,
        NarrativeThreadType.values.byName(json['type'] as String),
        json['name'] as String,
        ThreadEvidence.fromJson(json['evidence'] as Map<String, dynamic>),
        tension: json['unresolved_tension'] as String?,
        supersedesEvidenceId: json['supersedes_evidence_id'] as String?,
      );
}

class NarrativeVerdict {
  const NarrativeVerdict(this.id, this.proposalId, this.threadIds,
      this.proposition, this.verdict, this.createdAt,
      {this.note, this.hypothesisKey});

  final String id, proposalId, proposition;
  final List<String> threadIds;
  final ProposalVerdict verdict;
  final DateTime createdAt;
  final String? note;
  final String? hypothesisKey;

  Map<String, Object?> toJson() => {
        'verdict_id': id,
        'target_proposal_id': proposalId,
        'thread_ids': threadIds,
        'proposition': proposition,
        'verdict': verdict.name,
        'user_note': note,
        if (hypothesisKey != null) 'hypothesis_key': hypothesisKey,
        'created_at': createdAt.toIso8601String(),
      };

  factory NarrativeVerdict.fromJson(Map<String, dynamic> json) =>
      NarrativeVerdict(
        json['verdict_id'] as String,
        json['target_proposal_id'] as String,
        List<String>.from(json['thread_ids'] as List),
        json['proposition'] as String,
        ProposalVerdict.values.byName(json['verdict'] as String),
        DateTime.parse(json['created_at'] as String),
        note: json['user_note'] as String?,
        hypothesisKey: json['hypothesis_key'] as String?,
      );
}

class NarrativeThread {
  const NarrativeThread({
    required this.id,
    required this.type,
    required this.name,
    required this.stage,
    required this.stateSince,
    required this.chain,
    required this.silentMonths,
    required this.crossThreads,
    required this.verdicts,
    this.tension,
    this.manuallyEnded = false,
  });
  final String id, name;
  final NarrativeThreadType type;
  final ThreadStage stage;
  final DateTime stateSince;
  final List<EvidenceCertificate> chain;
  final int silentMonths;
  final Set<String> crossThreads;
  final List<NarrativeVerdict> verdicts;
  final String? tension;
  final bool manuallyEnded;

  DateTime get firstSeen => chain.first.evidence.date;
  DateTime get lastSeen => chain.last.evidence.date;
  double get confidence => (chain
              .where((item) => item.supportsProposal)
              .map((item) => item.evidence.entryId)
              .toSet()
              .length /
          5)
      .clamp(0.0, 1.0);

  Map<String, Object?> toJson() => {
        'thread_id': id,
        'type': type.name,
        'name': name,
        'lifecycle_state': stage.name,
        'first_seen_at': firstSeen.toIso8601String(),
        'last_seen_at': lastSeen.toIso8601String(),
        'current_state_since': stateSince.toIso8601String(),
        'evidence_chain': [
          for (final item in chain)
            {...item.evidence.toJson(), 'certificate': item.toJson()},
        ],
        'unresolved_tension': tension,
        'silence': {
          'last_evidence_at': lastSeen.toIso8601String(),
          'silent_months': silentMonths
        },
        'cross_threads': crossThreads.toList(),
        'user_verdicts': verdicts.map((item) => item.toJson()).toList(),
        'confidence': confidence,
      };
}
