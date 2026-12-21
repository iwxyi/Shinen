import 'narrative_thread.dart';

class NarrativeSilenceRange {
  const NarrativeSilenceRange(this.startMonth, this.endMonth, this.hasDiaries);

  final String startMonth, endMonth;
  final bool hasDiaries;

  String get label =>
      startMonth == endMonth ? startMonth : '$startMonth 至 $endMonth';

  Map<String, Object> toJson() => {
        'start': startMonth,
        'end': endMonth,
        'has_diaries': hasDiaries,
      };

  factory NarrativeSilenceRange.fromJson(Map<String, dynamic> data) =>
      NarrativeSilenceRange(data['start'] as String, data['end'] as String,
          data['has_diaries'] as bool);
}

/// A proposal has a stable ID across revisions to its wording when the same
/// hypothesis key is supplied for the same scope and set of threads.
class NarrativeProposal {
  const NarrativeProposal({
    required this.id,
    required this.claim,
    required this.question,
    required this.threadIds,
    required this.sources,
    this.counterEvidenceIds = const {},
    this.hypothesisKey,
    this.priorVerdicts = const [],
    this.evidenceBoundary,
    this.noCounterFound = false,
    this.silenceRanges = const [],
  });

  factory NarrativeProposal.create({
    required String scope,
    required String hypothesis,
    required String claim,
    required String question,
    required Set<String> threadIds,
    required List<ThreadEvidence> sources,
    Set<String> counterEvidenceIds = const {},
    String? evidenceBoundary,
    bool noCounterFound = false,
    List<NarrativeSilenceRange> silenceRanges = const [],
  }) {
    final sortedIds = threadIds.toList()..sort();
    if (scope.trim().isEmpty ||
        hypothesis.trim().isEmpty ||
        claim.trim().isEmpty ||
        sortedIds.isEmpty ||
        sources.isEmpty ||
        !(isQuestion(question) ||
            ((scope.startsWith('day:') || scope.startsWith('month:') || scope.startsWith('year:') || scope == 'profile') && question.isEmpty))) {
      throw const FormatException('提案需要可核对的线索、证据和一个裁决问句');
    }
    return NarrativeProposal(
      id: narrativeId([scope, hypothesis.trim(), ...sortedIds]),
      claim: claim,
      question: question,
      threadIds: sortedIds,
      sources: sources,
      counterEvidenceIds: counterEvidenceIds,
      hypothesisKey: hypothesis.trim(),
      evidenceBoundary: evidenceBoundary,
      noCounterFound: noCounterFound,
      silenceRanges: silenceRanges,
    );
  }

  final String id, claim, question;
  final List<String> threadIds;
  final List<ThreadEvidence> sources;
  final Set<String> counterEvidenceIds;
  final String? hypothesisKey;
  final List<NarrativeVerdict> priorVerdicts;
  final String? evidenceBoundary;
  final bool noCounterFound;
  final List<NarrativeSilenceRange> silenceRanges;

  NarrativeProposal withQuestion(String value) => revised(question: value);

  NarrativeProposal revised({String? claim, String? question, List<ThreadEvidence>? sources}) => NarrativeProposal(
        id: id,
        claim: claim ?? this.claim,
        question: question ?? this.question,
        threadIds: threadIds,
        sources: sources ?? this.sources,
        counterEvidenceIds: counterEvidenceIds,
        hypothesisKey: hypothesisKey,
        priorVerdicts: priorVerdicts,
        evidenceBoundary: evidenceBoundary,
        noCounterFound: noCounterFound,
        silenceRanges: silenceRanges,
      );

  String? get counterSearchNote =>
      noCounterFound ? '在这次能核对的日记里没有找到反例。其他情境仍可能有不同的经历。' : null;

  static const verdictPrompt = '历史裁决适用于同一线索的同一解释，即使它来自其他页面。'
      '讨论同一个解释时复用历史 hypothesis_key；补充属于用户自己的说法。'
      '不要用不同名称重复已否认的解释。上次说重了时，收窄解释并写出「你上次说这条说重了」。';

  static bool isQuestion(String value) {
    final text = value.trim();
    return (text.endsWith('？') || text.endsWith('?')) &&
        RegExp(r'[?？]').allMatches(text).length == 1 &&
        text.runes.length >= 8;
  }

  List<NarrativeVerdict> matchingHistory(Iterable<NarrativeVerdict> history) =>
      historyFor(history,
          proposalId: id,
          threadIds: threadIds,
          hypothesisKey: hypothesisKey,
          claim: claim);

  static List<NarrativeVerdict> historyFor(Iterable<NarrativeVerdict> history,
      {required String proposalId,
      required Iterable<String> threadIds,
      String? hypothesisKey,
      String? claim}) {
    final key = _normalize(hypothesisKey ?? '');
    final proposition = _normalize(claim ?? '');
    return {
      for (final item in history)
        if (item.proposalId == proposalId ||
            (item.threadIds.any(threadIds.contains) &&
                ((key.isNotEmpty &&
                        key == _normalize(item.hypothesisKey ?? '')) ||
                    (proposition.isNotEmpty &&
                        _normalize(item.proposition) == proposition))))
          item.id: item,
    }.values.toList()
      ..sort((a, b) {
        final byDate = b.createdAt.compareTo(a.createdAt);
        return byDate == 0 ? b.id.compareTo(a.id) : byDate;
      });
  }

  NarrativeProposal? respecting(Iterable<NarrativeVerdict> history) {
    final matching = matchingHistory(history);
    final previous = matching
        .where((item) => item.verdict != ProposalVerdict.supplement)
        .firstOrNull;
    if (previous?.verdict == ProposalVerdict.wrong) return null;
    if (previous?.verdict == ProposalVerdict.overstated) {
      final revised = _normalize(claim.replaceFirst('你上次说这条说重了', ''));
      if (revised == _normalize(previous!.proposition) ||
          matching.any((item) =>
              item.verdict == ProposalVerdict.wrong &&
              revised == _normalize(item.proposition))) return null;
    }
    if (matching.isEmpty) return this;
    return NarrativeProposal(
        id: id,
        claim: claim,
        question: question,
        threadIds: threadIds,
        sources: sources,
        counterEvidenceIds: counterEvidenceIds,
        hypothesisKey: hypothesisKey,
        evidenceBoundary: evidenceBoundary,
        noCounterFound: noCounterFound,
        silenceRanges: silenceRanges,
        priorVerdicts: [
          if (previous != null) previous,
          ...matching
              .where((item) => item.verdict == ProposalVerdict.supplement)
              .take(2),
        ]);
  }

  static String _normalize(String text) =>
      text.replaceAll(RegExp(r'[\s，。！？、：；「」,.!?:;]'), '').toLowerCase();

  Map<String, Object?> toJson() => {
        'proposal_id': id,
        'claim': claim,
        if (question.isNotEmpty) 'verdict_question': question,
        'thread_ids': threadIds,
        if (hypothesisKey != null) 'hypothesis_key': hypothesisKey,
        if (priorVerdicts.isNotEmpty)
          'prior_verdicts': priorVerdicts.map((item) => item.toJson()).toList(),
        'evidence': sources.map((item) {
          final json = item.toJson();
          if (item.role != null && item.increment == ThreadIncrement.none) {
            json.remove('increment_type');
            json['kind'] = 'citation';
          }
          return json;
        }).toList(),
        if (counterEvidenceIds.isNotEmpty)
          'counter_evidence_ids': counterEvidenceIds.toList(),
        if (evidenceBoundary != null) ...{
          'evidence_boundary': evidenceBoundary,
          'silence_ranges':
              silenceRanges.map((range) => range.toJson()).toList(),
        },
        if (noCounterFound) 'no_counter_found': true,
      };

  static NarrativeProposal? tryFromJson(Object? value) {
    if (value is! Map<String, dynamic>) return null;
    try {
      return NarrativeProposal(
        id: value['proposal_id'] as String,
        claim: value['claim'] as String,
        question: value['verdict_question'] as String? ?? '',
        threadIds: List<String>.from(value['thread_ids'] as List),
        hypothesisKey: value['hypothesis_key'] as String?,
        evidenceBoundary: value['evidence_boundary'] as String?,
        noCounterFound: value['no_counter_found'] == true,
        silenceRanges: (value['silence_ranges'] as List? ?? [])
            .whereType<Map<String, dynamic>>()
            .map(NarrativeSilenceRange.fromJson)
            .toList(),
        priorVerdicts: (value['prior_verdicts'] as List? ?? [])
            .whereType<Map<String, dynamic>>()
            .map(NarrativeVerdict.fromJson)
            .toList(),
        sources: (value['evidence'] as List)
            .cast<Map<String, dynamic>>()
            .map(ThreadEvidence.fromJson)
            .toList(),
        counterEvidenceIds: (value['counter_evidence_ids'] as List? ?? [])
            .whereType<String>()
            .toSet(),
      );
    } on Object {
      return null;
    }
  }
}
