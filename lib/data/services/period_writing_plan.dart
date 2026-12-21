import '../models/narrative_thread.dart';
import '../models/narrative_proposal.dart';
import '../models/period_summary.dart';

/// Select varied material without deciding how much the author needs to read.
abstract final class PeriodWritingPlan {
  // Reserve places before ranking by volume. Inactive threads remain
  // available for background but cannot displace active subjects here.
  static List<NarrativeThread> diverse(
      List<NarrativeThread> ranked, int Function(NarrativeThread) count) {
    return [
      for (final type in NarrativeThreadType.values)
        if (ranked.where((t) => t.type == type && count(t) > 0).firstOrNull
            case final thread?)
          thread,
    ];
  }
}

/// Every optional sentence must contain the writer's own words. Keep these
/// separate from the main claims and never infer a new lifecycle transition.
class AnnualSideNotes {
  AnnualSideNotes(this.catalog);
  final Map<String, ({NarrativeThread thread, ThreadEvidence source})> catalog;

  List<Map<String, String>> get prompt => [
        for (final row in catalog.entries)
          {
            'ref': row.key,
            'name': row.value.thread.name,
            'date': row.value.source.date.toIso8601String().substring(0, 10),
            'quote': row.value.source.quote,
          },
      ];

  PeriodPassage? read(Object? rows, List<PeriodPassage> main, String scope) {
    if (rows is! Map || rows['refs'] is! List || rows['text'] is! String) return null;
    final body = (rows['text'] as String).trim();
    final literals = RegExp('「([^」]+)」').allMatches(body).map((m) => m[1]!).toList();
    final ids = <String>[];
    final sources = <ThreadEvidence>[];
    for (final ref in (rows['refs'] as List).toSet()) {
      final item = catalog[ref];
      if (item == null || ids.contains(item.thread.id) ||
          main.any((p) => p.proposal?.threadIds.contains(item.thread.id) == true) ||
          !literals.any((q) => q.runes.length >= 3 && item.source.quote.contains(q))) continue;
      ids.add(item.thread.id);
      sources.add(item.source.withRole(EvidenceRole.historicalComparison));
    }
    if (ids.isEmpty || literals.any((q) => !sources.any((s) => s.quote.contains(q)))) return null;
    final proposal = NarrativeProposal(
      id: narrativeId([scope, 'annual_other_threads', ...ids]),
      hypothesisKey: 'annual_other_threads',
      threadIds: ids,
      sources: sources,
      claim: body,
      question: '',
    ).respecting([
      for (final row in catalog.values)
        if (ids.contains(row.thread.id)) ...row.thread.verdicts
    ]);
    if (proposal == null) return null;
    return PeriodPassage(
        text: body,
        direction: 'observing',
        proposal: proposal,
        entryIds: sources.map((s) => s.entryId).toSet().toList());
  }
}
