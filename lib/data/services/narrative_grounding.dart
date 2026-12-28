import 'dart:convert';

import '../models/diary_entry.dart';
import '../models/narrative_proposal.dart';
import '../models/narrative_thread.dart';

/// The model can only cite tokens from this request's checked evidence set.
class NarrativeGrounding {
  NarrativeGrounding(Iterable<NarrativeThread> archive,
      {int perThread = 12,
      DateTime? periodStart,
      bool includeCounterExamples = true,
      bool Function(String threadId, ThreadEvidence source)? includeSource,
      int preferredPerThread = 2,
      Map<String, Set<String>> preferredEvidence = const {}})
      : threads = {for (final thread in archive) thread.id: thread} {
    for (final thread in threads.values) {
      final usable = thread.chain.where((item) => item.supportsProposal &&
          (includeSource == null || includeSource(thread.id, item.evidence)) &&
          (includeCounterExamples || item.evidence.increment != ThreadIncrement.counterExample)).toList();
      if (usable.isEmpty) continue;
      final earlier = <String>{};
      final selected = <EvidenceCertificate>{
        if (preferredEvidence[thread.id] case final ids?)
          ...usable.where((item) => ids.contains(item.evidence.id)).take(preferredPerThread),
        if (periodStart != null)
          ...usable.reversed
              .where((item) => !item.evidence.date.isBefore(periodStart))
              .take(2),
        if (periodStart != null)
          ...usable.reversed
              .where((item) =>
                  item.evidence.date.isBefore(periodStart) &&
                  earlier.add(item.evidence.entryId))
              .take(3),
        for (final stage in ThreadStage.values)
          ...usable.where((item) => item.stage == stage).take(1),
        ...usable.reversed
            .where((item) =>
                item.evidence.increment == ThreadIncrement.counterExample)
            .take(3),
        ...usable.reversed.take(perThread),
      };
      for (final item in selected.take(perThread)) {
        _certificates.putIfAbsent(item.evidence.id, () => {})[thread.id] = item;
      }
    }
  }

  final Map<String, NarrativeThread> threads;
  final _certificates = <String, Map<String, EvidenceCertificate>>{};
  late final _requestRefs = {
    for (final (index, id) in _certificates.keys.indexed) 'E${index + 1}': id,
  };
  late final _labels = _requestRefs.map((label, id) => MapEntry(id, label));

  /// Request labels reduce transcription errors. Persisted proposals continue
  /// to carry the original IDs tied to the diary, revision and exact quote.
  String canonicalEvidenceId(String reference) =>
      _requestRefs[reference] ?? reference;

  String requestLabel(String evidenceId) => _labels[evidenceId] ?? evidenceId;

  /// Called for one repeated paragraph at a time. Only the planner sees
  /// fewer labels. Keep every dated certificate available for verification.
  List<String> monthlySceneRefs(List<String> refs) {
    final seen = <Record>{};
    return refs.where((ref) {
      final owners = _certificates[canonicalEvidenceId(ref)];
      if (owners == null || owners.length != 1) return true;
      final cert = owners.values.single;
      final source = cert.evidence;
      return seen.add((owners.keys.single, cert.stage, cert.validity,
          source.increment, source.role, source.quote));
    }).toList();
  }

  Iterable<ThreadEvidence> evidenceForThread(String id) sync* {
    for (final references in _certificates.values) {
      if (references[id] case final member?) yield member.evidence;
    }
  }

  /// Expand an explicitly selected option before applying the normal schema
  /// and evidence checks. Partial options and contradictory references remain
  /// invalid. The option only assigns evidence, never proposal prose.
  static Map<String, dynamic>? expandSourceOption(
      Map<String, dynamic> item, Map<String, Map<String, Object?>> options) {
    if (!item.containsKey('source_option')) return item;
    final option = options[item['source_option']];
    if (option == null) return null;
    for (final field in option.entries) {
      if (!item.containsKey(field.key)) continue;
      final supplied = item[field.key];
      final assigned = field.value;
      if (supplied is List && assigned is List) {
        final actual = supplied.map(jsonEncode).toSet();
        final expected = assigned.map(jsonEncode).toSet();
        if (actual.length == expected.length && actual.containsAll(expected)) {
          continue;
        }
      } else if (supplied == assigned) {
        continue;
      }
      return null;
    }
    return {...item, ...option};
  }

  List<Map<String, Object?>> get promptCatalog => [
        for (final (index, item) in catalog.indexed)
          {...item, 'evidence_id': 'E${index + 1}'},
      ];

  /// Gives generation an example of the date and stage combination it needs
  /// to find. The caller still checks the model's chosen evidence and meaning.
  List<String>? stagePair(String threadId,
      {required bool Function(ThreadEvidence, ThreadEvidence) accepts}) {
    final candidates = [
      for (final row in _certificates.values)
        if (row[threadId] case final certificate?) certificate,
    ];
    for (final (index, left) in candidates.indexed) {
      for (final right in candidates.skip(index + 1)) {
        final first = left.evidence;
        final second = right.evidence;
        if (left.stage != right.stage &&
            DiaryEntry.dateKey(first.date) != DiaryEntry.dateKey(second.date) &&
            accepts(first, second)) {
          return [requestLabel(first.id), requestLabel(second.id)];
        }
      }
    }
    return null;
  }

  Iterable<ThreadEvidence> get evidence =>
      _certificates.values.map((item) => item.values.first.evidence);

  List<Map<String, Object?>> get catalog => [
        for (final item in _certificates.entries)
          {
            'evidence_id': item.key,
            'threads': item.value.keys.toList(),
            'entry_id': item.value.values.first.evidence.entryId,
            'date': DiaryEntry.dateKey(item.value.values.first.evidence.date),
            'quote': item.value.values.first.evidence.quote,
            'certificates_by_thread': {
              for (final member in item.value.entries)
                member.key: {
                  ...member.value.toJson(),
                  'increment': member.value.evidence.increment.name,
                },
            },
          },
      ];

  List<ThreadEvidence>? resolve(Object? ids, Set<String> related,
      {bool deep = false, bool coverThreads = false}) {
    if (ids is! List ||
        ids.isEmpty ||
        ids.any((item) => item is! String) ||
        related.isEmpty ||
        !related.every(threads.containsKey)) return null;
    final references = <List<EvidenceCertificate>>[];
    final represented = <String>{};
    for (final id in ids.cast<String>().toSet()) {
      final indexed = _certificates[id];
      if (indexed == null) return null;
      final inScope = <EvidenceCertificate>[];
      for (final threadId in related) {
        if (indexed[threadId] case final certificate?) {
          inScope.add(certificate);
          represented.add(threadId);
        }
      }
      if (inScope.isEmpty) return null;
      references.add(inScope);
    }
    if ((deep || coverThreads) && !represented.containsAll(related))
      return null;
    if (deep && !_hasDistinctStagesOnDifferentDays(references)) return null;
    return [for (final item in references) item.first.evidence];
  }

  bool get spansStagesAndDays => _hasDistinctStagesOnDifferentDays(
      [for (final row in _certificates.values) row.values.toList()]);

  static bool _hasDistinctStagesOnDifferentDays(
      List<List<EvidenceCertificate>> references) {
    final stagesByDate = <String, Set<ThreadStage>>{};
    for (final member in references) {
      final day = DiaryEntry.dateKey(member.first.evidence.date);
      final stages = stagesByDate.putIfAbsent(day, () => {});
      stages.addAll(member.map((item) => item.stage));
    }
    return stagesByDate.length >= 2 &&
        stagesByDate.values.expand((stages) => stages).toSet().length >= 2;
  }

  NarrativeProposal? proposal({
    required String scope,
    required String key,
    required String claim,
    required String question,
    required Set<String> related,
    required List<ThreadEvidence> sources,
    Set<String> counterEvidenceIds = const {},
    String? evidenceBoundary,
    bool noCounterFound = false,
    List<NarrativeSilenceRange> silenceRanges = const [],
  }) {
    if (key.isEmpty || claim.isEmpty ||
        !(NarrativeProposal.isQuestion(question) ||
            ((scope.startsWith('month:') || scope.startsWith('year:') || scope == 'profile') && question.isEmpty)))
      return null;
    final result = NarrativeProposal.create(
        scope: scope,
        hypothesis: key,
        claim: claim,
        question: question,
        threadIds: related,
        sources: sources,
        counterEvidenceIds: counterEvidenceIds,
        evidenceBoundary: evidenceBoundary,
        noCounterFound: noCounterFound,
        silenceRanges: silenceRanges);
    return result.respecting([
      for (final id in related) ...threads[id]!.verdicts,
    ]);
  }
}
