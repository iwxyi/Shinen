import 'package:flutter/material.dart';

import '../../../data/models/narrative_proposal.dart';
import '../../../data/models/narrative_thread.dart';
import '../../../data/repositories/diary_change_bus.dart';
import '../../../data/repositories/memory_repository.dart';

class NarrativeVerdictActions extends StatefulWidget {
  const NarrativeVerdictActions(
      {super.key, required this.proposal, this.compact = false});
  final NarrativeProposal proposal;
  final bool compact;

  @override
  State<NarrativeVerdictActions> createState() =>
      _NarrativeVerdictActionsState();
}

class _NarrativeVerdictActionsState extends State<NarrativeVerdictActions> {
  static const _labels = {
    ProposalVerdict.correct: '这说的是我',
    ProposalVerdict.overstated: '这说重了',
    ProposalVerdict.wrong: '完全不对',
    ProposalVerdict.supplement: '我想补充',
  };
  bool _saving = false;
  late Future<List<NarrativeVerdict>> _history;
  static Future<List<NarrativeVerdict>>? _pendingRead;
  static int? _pendingVersion;

  @override
  void initState() {
    super.initState();
    _history = _readHistory();
    DiaryChangeBus.syncVersion.addListener(_refreshHistory);
  }

  @override
  void dispose() {
    DiaryChangeBus.syncVersion.removeListener(_refreshHistory);
    super.dispose();
  }

  static Future<List<NarrativeVerdict>> _readHistory() {
    final version = DiaryChangeBus.syncVersion.value;
    if (_pendingRead case final pending? when _pendingVersion == version) {
      return pending;
    }
    late final Future<List<NarrativeVerdict>> fetch;
    fetch =
        const MemoryRepository().threads().verdictHistory().whenComplete(() {
      if (identical(_pendingRead, fetch)) _pendingRead = null;
    });
    _pendingVersion = version;
    return _pendingRead = fetch;
  }

  void _refreshHistory() {
    final history = _readHistory();
    setState(() {
      _history = history;
    });
  }

  Future<void> _save(ProposalVerdict? verdict) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final repository = const MemoryRepository().threads();
      final proposal = widget.proposal;
      String? note;
      if (verdict == null ||
          verdict == ProposalVerdict.supplement ||
          verdict == ProposalVerdict.overstated) {
        note = await showDialog<String>(
          context: context,
          builder: (_) => _VerdictNoteDialog(
            title: verdict == null ? '想试一试' : _labels[verdict]!,
            hint: verdict == null ? '写下你自己想试的一小步' : '哪里有出入？',
            optional: verdict == ProposalVerdict.overstated,
          ),
        );
        if (note == null || !mounted) return;
      }
      if (verdict == null) {
        await repository.rememberIntent(proposal.id, proposal.threadIds, note!,
            sourceEntryIds:
                proposal.sources.map((item) => item.entryId).toSet(),
            hypothesisKey: proposal.hypothesisKey);
      } else {
        await repository.recordVerdict(
          proposalId: proposal.id,
          threadIds: proposal.threadIds,
          proposition: proposal.claim,
          verdict: verdict,
          note: note,
          hypothesisKey: proposal.hypothesisKey,
        );
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(verdict == null ? '已留下你的意图' : '已记下你的看法')));
      }
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('保存失败，请稍后再试')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<NarrativeVerdict>>(
        future: _history,
        builder: (context, snapshot) {
          final proposal = widget.proposal;
          final history = proposal.matchingHistory([
            ...proposal.priorVerdicts,
            ...?snapshot.data,
          ]);
          final decision = history
              .where((item) => item.verdict != ProposalVerdict.supplement)
              .firstOrNull;
          final supplement = history
              .where((item) => item.verdict == ProposalVerdict.supplement)
              .firstOrNull;
          final unchangedAfterOverstatement = decision?.verdict ==
                  ProposalVerdict.overstated &&
              !proposal.priorVerdicts.any((item) => item.id == decision!.id);
          final busy =
              _saving || snapshot.connectionState != ConnectionState.done;
          if (widget.compact) {
            return PopupMenuButton<ProposalVerdict>(
              tooltip: '回应这段解读',
              enabled: !busy,
              icon: const Icon(Icons.more_horiz, size: 18),
              onSelected: _save,
              itemBuilder: (_) => [
                for (final item in _labels.entries)
                  PopupMenuItem(value: item.key, child: Text(item.value)),
              ],
            );
          }
          final style = Theme.of(context).textTheme.bodySmall;
          return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (decision != null)
                  Text(
                    switch (decision.verdict) {
                      ProposalVerdict.correct => '你已认同这条读法。',
                      ProposalVerdict.wrong => '你已否定这条读法。',
                      ProposalVerdict.overstated => '你曾把这条读法标为说重了。',
                      ProposalVerdict.supplement => '',
                    },
                    style: style,
                  ),
                if (decision?.note case final note? when note.isNotEmpty)
                  Text('你留下的话「$note」', style: style),
                if (supplement?.note case final note? when note.isNotEmpty)
                  Text('你补充过「$note」', style: style),
                Wrap(
                  spacing: 6,
                  children: [
                    for (final item in _labels.entries)
                      TextButton(
                        onPressed: busy ? null : () => _save(item.key),
                        child: Text(item.value),
                      ),
                    if (decision?.verdict != ProposalVerdict.wrong &&
                        !unchangedAfterOverstatement)
                      TextButton(
                        onPressed: busy ? null : () => _save(null),
                        child: const Text('想试一试'),
                      ),
                  ],
                ),
              ]);
        },
      );
}

class _VerdictNoteDialog extends StatefulWidget {
  const _VerdictNoteDialog({
    required this.title,
    required this.hint,
    required this.optional,
  });
  final String title, hint;
  final bool optional;

  @override
  State<_VerdictNoteDialog> createState() => _VerdictNoteDialogState();
}

class _VerdictNoteDialogState extends State<_VerdictNoteDialog> {
  var _text = '';

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        content: TextField(
          autofocus: true,
          maxLength: 500,
          maxLines: 3,
          decoration: InputDecoration(hintText: widget.hint),
          onChanged: (value) => setState(() => _text = value.trim()),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('取消')),
          FilledButton(
            onPressed: _text.isEmpty && !widget.optional
                ? null
                : () => Navigator.pop(context, _text),
            child: const Text('保存'),
          ),
        ],
      );
}
