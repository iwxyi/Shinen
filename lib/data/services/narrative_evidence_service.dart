import 'dart:convert';

import '../models/ai_profile_preference.dart';
import '../models/diary_entry.dart';
import '../models/narrative_thread.dart';
import '../repositories/ai_profile_preference_repository.dart';

class NarrativeRelationshipNames {
  const NarrativeRelationshipNames(
      {this.aliases = const {}, this.hidden = const {}});

  final Map<String, String> aliases;
  final Set<String> hidden;

  static Future<NarrativeRelationshipNames> read() async {
    final aliases = <String, String>{};
    final hidden = <String>{};
    for (final item
        in await const AiProfilePreferenceRepository().listPreferences()) {
      if (item.targetType != AiProfilePreferenceTargetType.relationship)
        continue;
      final person = item.targetId.trim().toLowerCase();
      final target = item.mergedInto.trim().toLowerCase();
      if (target.isNotEmpty) {
        aliases[person] = target;
      } else if (item.hidden) {
        hidden.add(person);
      }
    }
    return NarrativeRelationshipNames(aliases: aliases, hidden: hidden);
  }

  String canonical(String name) {
    final visited = <String>{};
    var current = name.trim().toLowerCase();
    while (visited.add(current)) {
      final next = aliases[current];
      if (next == null) return current;
      current = next;
    }
    return (visited.skipWhile((item) => item != current).toList()..sort())
        .first;
  }

  Set<String> namesFor(String name) {
    final person = canonical(name);
    return {
      name.toLowerCase(),
      person,
      ...aliases.keys.where((alias) => canonical(alias) == person),
    };
  }

  bool isVisible(NarrativeThread thread) =>
      thread.type != NarrativeThreadType.relationship ||
      !hidden
          .contains(canonical(NarrativeEvidenceService.threadSubject(thread)));
}

class NarrativeEvidenceService {
  const NarrativeEvidenceService();

  static String threadSubject(NarrativeThread thread) => thread.name
      .replaceFirst(RegExp(r'^(关系|事件|模式|状态)[·：:]'), '')
      .replaceFirst(RegExp(r'^(与|和)(?=.{2,})'), '')
      .trim();

  List<ThreadObservation> extract(
      DiaryEntry source, Object? response, Iterable<NarrativeThread> known) {
    if (response is! List) return const [];
    final byId = {for (final thread in known) thread.id: thread};
    final now = DateTime.now();
    final observations = <ThreadObservation>[];
    for (final item in response.whereType<Map<String, dynamic>>().take(8)) {
      final knownId = text(item['thread_id']);
      final existing = byId[knownId];
      if (knownId.isNotEmpty && existing == null) continue;
      final type =
          existing?.type ?? _enum(NarrativeThreadType.values, item['type']);
      final name = existing?.name ?? text(item['name']);
      final quote = text(item['quote']);
      final context = text(item['context']);
      final increment = switch (item['increment_type']) {
        'new' => ThreadIncrement.newEvidence,
        'state_change' => ThreadIncrement.stateChange,
        'counter_example' => ThreadIncrement.counterExample,
        'silence_broken' => ThreadIncrement.silenceBroken,
        'none' => ThreadIncrement.none,
        _ => null,
      };
      if (type == null ||
          name.runes.length < 2 ||
          name.runes.length > 45 ||
          quote.runes.length < 4 ||
          quote.runes.length > 500 ||
          context.isEmpty ||
          increment == null ||
          increment == ThreadIncrement.none ||
          !source.content.contains(quote)) continue;
      final evidence =
          ThreadEvidence.anchor(source, quote, increment, context, now);
      final priorId = text(item['supersedes_evidence_id']);
      final correction = increment == ThreadIncrement.stateChange ||
          increment == ThreadIncrement.counterExample;
      final replacesEarlier = correction &&
          existing?.chain.any((member) =>
                  member.evidence.id == priorId &&
                  member.evidence.date.isBefore(source.date)) ==
              true;
      observations.add(ThreadObservation(
        ThreadObservation.idFor(type, name),
        type,
        name,
        evidence,
        tension: text(item['unresolved_tension']),
        supersedesEvidenceId: replacesEarlier ? priorId : null,
      ));
    }
    return observations;
  }

  static String text(Object? value) => value is String ? value.trim() : '';
  static T? _enum<T extends Enum>(List<T> values, Object? value) {
    for (final item in values) {
      if (value == item.name) return item;
    }
    return null;
  }

  Iterable<ThreadEvidence> recentAnchors(NarrativeThread thread,
          {String? excludingCurrentEntry}) =>
      thread.chain.reversed
          .where((item) => item.supportsProposal &&
              item.evidence.entryId != excludingCurrentEntry)
          .take(3)
          .map((item) => item.evidence);

  String promptContext(Iterable<NarrativeThread> threads,
          {bool includeCorrectionTargets = false,
          String? excludingCurrentEntry}) =>
      jsonEncode(threads.take(16).map((thread) {
        final sources = recentAnchors(thread,
            excludingCurrentEntry: excludingCurrentEntry).toList();
        return {
          'thread_id': thread.id,
          'name': thread.name,
          'type': thread.type.name,
          'lifecycle_state': thread.stage.name,
          'silent_months': thread.silentMonths,
          'evidence_entry_count': sources.isEmpty ? 0 : thread.chain
              .where((item) => item.supportsProposal &&
                  item.evidence.entryId != excludingCurrentEntry)
              .map((item) => item.evidence.entryId).toSet().length,
          'recent_evidence': [
            for (final source in sources)
              {'entry_id': source.entryId, 'date': DiaryEntry.dateKey(source.date),
                'quote': source.quote},
          ],
          if (sources.firstOrNull case final prior?) ...{
            'last_seen_at': DiaryEntry.dateKey(prior.date),
            'latest_source_entry_id': prior.entryId,
            'latest_quote': prior.quote,
          },
          if (includeCorrectionTargets)
            'possible_correction_targets': [
              for (final item in sources)
                {
                  'evidence_id': item.id,
                  'quote': String.fromCharCodes(item.quote.runes.take(160))
                },
            ],
          'user_verdicts': [
            for (final verdict in thread.verdicts.reversed.take(8))
              verdict.toJson(),
          ],
        };
      }).toList());
}
