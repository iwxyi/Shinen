import 'dart:convert';

import 'package:trace_stone/data/repositories/sync_preferences.dart';

import '../models/diary_entry.dart';
import '../models/period_summary.dart';
import '../models/narrative_thread.dart';
import '../models/narrative_proposal.dart';
import 'ai_analysis_queue_bus.dart';

class PeriodSummaryRepository {
  const PeriodSummaryRepository();

  static const _prefix = 'ai.periodSummaries.';
  static const _statusPrefix = 'ai.periodSummaryStatuses.';

  /// Keep the reader, exported brief and proposal in sync without changing
  /// the generation receipt, source versions, verdict identity or queue.
  Future<void> editPassage(String id, {required String proposalId,
      required String expectedText, required String replacement,
      String? direction, String? question, String? appendThread, String? hypothesisKey,
      List<ThreadEvidence> citations = const []}) async {
    final prefs = await SharedPreferences.getInstance();
    final summary = await _getSummary(prefs, '$_prefix$id');
    if (summary == null || replacement.trim().isEmpty) {
      throw StateError('总结不存在或新段落为空');
    }
    final matches = summary.passages.where((p) => p.proposal?.id == proposalId);
    if (matches.length != 1 || expectedText.isEmpty ||
        matches.single.text != expectedText ||
        matches.single.proposal!.claim != expectedText ||
        expectedText.allMatches(summary.brief).length != 1) {
      throw StateError('段落已变化或无法唯一定位，请重新读取总结');
    }
    if (direction != null && !const {'observing','continuing','transformed','returned','turning','echo','dormant','ended','resolved'}.contains(direction)) {
      throw ArgumentError('未知线索方向');
    }
    final json = summary.toJson();
    final passage = (json['passages'] as List)[summary.passages.indexOf(matches.single)] as Map;
    final versions = {...summary.passageSourceVersions};
    for (final source in citations) {
      if (!summary.coveredEntryIds.contains(source.entryId) ||
          (versions[source.entryId]?.microsecondsSinceEpoch ?? source.version) != source.version) {
        throw StateError('补充引文不在本期或原文版本已变化');
      }
      versions[source.entryId] = DateTime.fromMicrosecondsSinceEpoch(source.version);
    }
    if (appendThread != null) {
      if (!summary.threadCrossings.any((c) => c.evidenceByThread.containsKey(appendThread)) ||
          summary.passages.any((p) => p.proposal?.threadIds.join() == appendThread)) {
        throw StateError('请选择尚未独立呈现的交叉线索');
      }
      final proposal = NarrativeProposal.create(scope: id, hypothesis: 'shared_context_changes',
          claim: replacement, question: question ?? '', threadIds: {appendThread}, sources: citations);
      (json['passages'] as List).insert(summary.passages.indexOf(matches.single)+1,
        PeriodPassage(text: replacement, entryIds: citations.map((e)=>e.entryId).toSet().toList(),
          proposal: proposal, direction: direction ?? 'observing', evidenceLevel:'inferred').toJson());
      json['brief'] = summary.brief.replaceFirst(expectedText, '$expectedText\n\n$replacement');
    } else {
      final proposal = passage['proposal'] as Map;
      if (hypothesisKey != null) {
        if (!RegExp(r'^[a-z][a-z0-9]*(?:_[a-z0-9]+)*$').hasMatch(hypothesisKey)) {
          throw ArgumentError('假设标识须为小写英文短语，用下划线连接');
        }
        // Preserve proposal identity and prior feedback during a label repair.
        proposal['hypothesis_key'] = hypothesisKey;
      }
      passage['text'] = proposal['claim'] = replacement;
      if (direction != null) passage['direction'] = direction;
      if (question != null) proposal['verdict_question'] = question;
      final evidence = proposal['evidence'] as List;
      for (final source in citations) {
        if (!evidence.any((e) => e['evidence_id'] == source.id)) evidence.add(source.toJson());
      }
      passage['entryIds'] = {...matches.single.entryIds, ...citations.map((e)=>e.entryId)}.toList();
      json['brief'] = summary.brief.replaceFirst(expectedText, replacement);
    }
    if (versions.length != summary.passageSourceVersions.length) {
      json['passageSourceVersions'] = versions.map((k,v)=>MapEntry(k,v.toIso8601String()));
      final old = summary.evidenceBoundary;
      final updated = old.replaceFirst('的 ${summary.passageSourceVersions.length} 篇日记','的 ${versions.length} 篇日记');
      json['evidence_boundary'] = updated;
      if (old.isNotEmpty) json['brief'] = (json['brief'] as String).replaceFirst(old,updated);
    }
    await saveSummary(PeriodSummary.fromJson(json));
    AiAnalysisQueueBus.bump();
  }

  Future<void> saveSummary(PeriodSummary summary) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(
        '$_prefix${summary.id}', jsonEncode(summary.toJson()))) {
      await prefs.reload();
      throw StateError('本地存储拒绝写入总结');
    }
  }

  Future<void> markEntryChanged({
    required DiaryEntry entry,
    required int currentMonthEntryCount,
    required int currentYearEntryCount,
  }) async {
    await _markSummaryNeedsUpdate(
      id: monthId(entry.date),
      entryIds: [entry.id],
      currentEntryCount: currentMonthEntryCount,
    );
    await _markSummaryNeedsUpdate(
      id: yearId(entry.date.year),
      entryIds: [entry.id],
      currentEntryCount: currentYearEntryCount,
    );
  }

  Future<void> markEntriesChangedForPeriod({
    required String id,
    required Iterable<String> entryIds,
    required int currentEntryCount,
  }) async {
    final ids = entryIds.where((id) => id.trim().isNotEmpty).toSet().toList()
      ..sort();
    if (ids.isEmpty) return;
    await _markSummaryNeedsUpdate(
      id: id,
      entryIds: ids,
      currentEntryCount: currentEntryCount,
    );
  }

  Future<PeriodSummary?> getSummary(String id) async {
    final prefs = await SharedPreferences.getInstance();
    return _getSummary(prefs, '$_prefix$id');
  }

  /// Only readable, current material can serve as context for another answer.
  /// Older installations may have saved a summary without a status.
  Future<PeriodSummary?> getReferenceSummary(String id) async {
    final summary = await getSummary(id);
    if (summary == null ||
        summary.archiveOnly ||
        summary.generator.startsWith('local-')) {
      return null;
    }
    final status = await getStatus(id);
    if (status != null &&
        (status.needsUpdate || status.state != PeriodSummaryState.completed)) {
      return null;
    }
    return summary;
  }

  Future<bool> hasReusableSummary(String id,
      {bool allowQuickReview = false}) async {
    final summary = await getSummary(id);
    return summary != null &&
        (summary.generator.startsWith('ai-') ||
            (allowQuickReview &&
                summary.generator.startsWith('local-fallback'))) &&
        (await getStatus(id))?.needsUpdate != true;
  }

  Future<void> saveStatus(PeriodSummaryStatus status) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        '$_statusPrefix${status.id}', jsonEncode(status.toJson()));
  }

  Future<void> deleteStatus(String id) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('$_statusPrefix$id');
  }

  Future<PeriodSummaryStatus?> getStatus(String id) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = _safeGetString(prefs, '$_statusPrefix$id');
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        await prefs.remove('$_statusPrefix$id');
        return null;
      }
      return PeriodSummaryStatus.fromJson(decoded);
    } on Object {
      await prefs.remove('$_statusPrefix$id');
      return null;
    }
  }

  Future<List<PeriodSummaryStatus>> listStatuses() async {
    final prefs = await SharedPreferences.getInstance();
    final statuses = <PeriodSummaryStatus>[];
    for (final key in prefs.getKeys()) {
      if (!key.startsWith(_statusPrefix)) continue;
      final raw = _safeGetString(prefs, key);
      if (raw == null) continue;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! Map<String, dynamic>) {
          await prefs.remove(key);
          continue;
        }
        final status = PeriodSummaryStatus.fromJson(decoded);
        if (status.id.isNotEmpty) statuses.add(status);
      } on Object {
        await prefs.remove(key);
      }
    }
    statuses.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return statuses;
  }

  Future<List<PeriodSummary>> listSummaries() async {
    final prefs = await SharedPreferences.getInstance();
    final summaries = <PeriodSummary>[];
    for (final key in prefs.getKeys()) {
      if (!key.startsWith(_prefix)) continue;
      final summary = await _getSummary(prefs, key);
      if (summary != null) summaries.add(summary);
    }
    summaries.sort((a, b) {
      final byGeneratedAt = b.generatedAt.compareTo(a.generatedAt);
      if (byGeneratedAt != 0) return byGeneratedAt;
      return b.startDate.compareTo(a.startDate);
    });
    return summaries;
  }

  Future<PeriodSummary?> _getSummary(
      SharedPreferences prefs, String key) async {
    final raw = _safeGetString(prefs, key);
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        await prefs.remove(key);
        return null;
      }
      return PeriodSummary.fromJson(decoded);
    } on Object {
      await prefs.remove(key);
      return null;
    }
  }

  Future<void> deleteSummary(String id) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('$_prefix$id');
    await prefs.remove('$_statusPrefix$id');
  }

  Future<void> deleteForEntry(String entryId) async {
    final value = entryId.trim();
    if (value.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    for (final key in prefs.getKeys()) {
      if (!key.startsWith(_prefix)) continue;
      final summary = await _getSummary(prefs, key);
      if (summary == null) continue;
      if (_summaryReferencesEntry(summary, value)) {
        await _markSummaryNeedsUpdate(
          id: summary.id,
          entryIds: [value],
          currentEntryCount:
              (summary.entryCount - 1).clamp(0, summary.entryCount),
        );
      }
    }
  }

  Future<void> _markSummaryNeedsUpdate({
    required String id,
    required Iterable<String> entryIds,
    required int currentEntryCount,
  }) async {
    final summary = await getSummary(id);
    if (summary == null) return;
    final currentStatus = await getStatus(id);
    final changedIds = <String>{
      ...?currentStatus?.changedEntryIds,
      ...entryIds,
    }.toList()
      ..sort();
    final baseEntryCount = currentStatus?.baseEntryCount ??
        (summary.coveredEntryIds.isNotEmpty
            ? summary.coveredEntryIds.length
            : summary.entryCount);
    final status = PeriodSummaryStatus(
      id: id,
      state: currentStatus?.state ?? PeriodSummaryState.completed,
      updatedAt: DateTime.now(),
      message: '有 ${changedIds.length} 篇日记变化，周期总结需要更新',
      needsUpdate: true,
      changedEntryIds: changedIds,
      baseEntryCount: baseEntryCount,
      currentEntryCount: currentEntryCount,
    );
    await saveStatus(status);
  }

  static String monthId(DateTime month) =>
      'month:${month.year}-${month.month.toString().padLeft(2, '0')}';

  static String yearId(int year) => 'year:$year';

  String? _safeGetString(SharedPreferences prefs, String key) {
    try {
      final value = prefs.get(key);
      return value is String ? value : null;
    } catch (_) {
      return null;
    }
  }

  bool _summaryReferencesEntry(PeriodSummary summary, String entryId) {
    if (summary.representativeEntryIds.contains(entryId)) return true;
    final markers = [
      ':$entryId',
      'entry=$entryId',
      'sourceEntry=$entryId',
      'sourceEntry:$entryId',
    ];
    return summary.contextSourceLines
        .any((line) => markers.any((marker) => line.contains(marker)));
  }
}
