part of 'memory_repository.dart';

/// One revision per source diary. Concurrent jobs write different keys, and a
/// stale job cannot publish evidence after the original has been edited.
class MemoryThreadArchive {
  const MemoryThreadArchive._(this.diaries);

  final DiaryRepository diaries;
  static const _observations = observationPrefix;
  static const _verdicts = '${narrativeArchivePrefix}verdicts.v2.';
  static const _endings = '${narrativeArchivePrefix}endings.v2.';
  static const _intents = '${narrativeArchivePrefix}intents.v2.';

  static bool acceptsBackupRecord(String key, String raw) {
    try {
      if (key.startsWith(_observations)) {
        final decoded = jsonDecode(raw) as List;
        final entryId = key.substring(_observations.length);
        return entryId.isNotEmpty &&
            decoded.every((row) =>
                ThreadObservation.fromJson(row as Map<String, dynamic>)
                    .evidence
                    .entryId ==
                entryId);
      }
      if (key.startsWith(_verdicts)) {
        final verdict =
            NarrativeVerdict.fromJson(jsonDecode(raw) as Map<String, dynamic>);
        return verdict.id == key.substring(_verdicts.length) &&
            verdict.threadIds.isNotEmpty;
      }
      if (key.startsWith(_endings)) {
        return key.length > _endings.length && DateTime.tryParse(raw) != null;
      }
      if (key.startsWith(_intents)) {
        final intent =
            NarrativeIntent.fromJson(jsonDecode(raw) as Map<String, dynamic>);
        return intent.proposalId.isNotEmpty &&
            intent.text.trim().isNotEmpty &&
            intent.id == key.substring(_intents.length) &&
            intent.threadIds.isNotEmpty;
      }
    } on Object {
      return false;
    }
    return false;
  }

  Future<void> removeDiaryEvidence(String entryId) async {
    final storage = await diaries.synchronizationStorage();
    final key = '$_observations$entryId';
    final saved = await storage.read(key);
    if (saved != null &&
        await storage.compareAndWrite({key: saved}, {key: null})) {
      DiaryChangeBus.requestSync();
    }
  }

  /// Existing memory summaries identify where to look. Migration stores exact
  /// diary phrases and never uses generated prose as a quote.
  Future<void> importVerifiedMemories(Iterable<MemoryEntry> memories) async {
    final storage = await diaries.synchronizationStorage();
    final candidates = memories
        .where((memory) =>
            !memory.archived &&
            memory.id != 'ai-user-profile' &&
            memory.sourceVersions.containsKey(memory.sourceEntryId))
        .toList();
    if (candidates.isEmpty) return;
    final sources = {
      for (final entry in await diaries.getEntriesByIds(
          candidates.map((memory) => memory.sourceEntryId).toSet()))
        entry.id: entry,
    };
    final keys =
        await storage.readMany(sources.keys.map((id) => '$_observations$id'));
    final recordedAt = DateTime.now();
    var promoted = false;
    for (final memory in candidates) {
      final source = sources[memory.sourceEntryId];
      if (source == null ||
          !source.updatedAt
              .isAtSameMomentAs(memory.sourceVersions[source.id]!) ||
          keys.containsKey('$_observations${source.id}')) continue;
      final increments = <ThreadObservation>[];
      final title = source.title ?? source.content.split('\n').first.trim();
      final header =
          RegExp(r'^\s*#?\s*(.{2,20}?)\s+·\s+(.{2,45})$').firstMatch(title);
      final topic = header?[1]?.trim();
      if (topic != null && source.content.contains(title)) {
        final quote =
            _legacyEventQuote(source.content, title, topic, header![2]!.trim());
        increments.add(ThreadObservation(
          ThreadObservation.idFor(NarrativeThreadType.event, topic),
          NarrativeThreadType.event,
          topic,
          ThreadEvidence.anchor(source, quote, ThreadIncrement.newEvidence,
              quote == title ? '原文标题' : '原文标题及相邻证据', recordedAt),
        ));
      }
      for (final person in memory.people.toSet().take(6)) {
        if (person.trim().runes.length < 2) continue;
        final quote = RegExp(r'[^\n。！？]{1,200}[。！？]?')
            .allMatches(source.content)
            .map((item) => item.group(0)!.trim())
            .where((line) => line.runes.length >= 4 && line.contains(person))
            .firstOrNull;
        if (quote == null) continue;
        final label = '关系·$person';
        increments.add(ThreadObservation(
          ThreadObservation.idFor(NarrativeThreadType.relationship, label),
          NarrativeThreadType.relationship,
          label,
          ThreadEvidence.anchor(
              source, quote, ThreadIncrement.newEvidence, '原文提到此人', recordedAt),
        ));
      }
      if (increments.isEmpty) continue;
      final sourceKey = 'diary.entries.${source.id}';
      final raw = await storage.read(sourceKey);
      if (raw == null) continue;
      final current =
          DiaryEntry.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      if (increments.any((item) => !item.evidence.matches(current))) continue;
      final key = '$_observations${source.id}';
      if (await storage.compareAndWrite({
        key: null,
        sourceKey: raw
      }, {
        key: jsonEncode(increments.map((item) => item.toJson()).toList()),
      })) promoted = true;
    }
    if (promoted) DiaryChangeBus.requestSync();
  }

  static String _legacyEventQuote(
      String content, String title, String topic, String subject) {
    final firstLine = content.indexOf('\n');
    if (firstLine < 0 ||
        content.substring(0, firstLine).trim() != title.trim()) {
      return title;
    }
    final afterTitle = content.substring(firstLine + 1);
    final body = afterTitle.trimLeft();
    final scene = body.split(RegExp(r'\r?\n\s*\r?\n|\r?\n(?=\s*#)')).first;
    if (scene.startsWith('#') ||
        (!scene.contains(topic) &&
            (subject.isEmpty || !scene.contains(subject)))) {
      return title;
    }
    final excerpt = String.fromCharCodes(scene.runes.take(160)).trimRight();
    if (!excerpt.contains(topic) &&
        (subject.isEmpty || !excerpt.contains(subject))) {
      return title;
    }
    final end =
        firstLine + 1 + (afterTitle.length - body.length) + excerpt.length;
    return content.substring(0, end).trim();
  }

  Future<bool> replaceObservations(
      DiaryEntry entry, Iterable<ThreadObservation> observations) async {
    final storage = await diaries.synchronizationStorage();
    final sourceKey = 'diary.entries.${entry.id}';
    final raw = await storage.read(sourceKey);
    if (raw == null) return false;
    final current =
        DiaryEntry.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    if (!current.updatedAt.isAtSameMomentAs(entry.updatedAt) ||
        current.content != entry.content) return false;
    final key = '$_observations${entry.id}';
    final admitted = {
      for (final item in observations)
        if (item.evidence.increment != ThreadIncrement.none &&
            item.evidence.matches(current) &&
            item.threadId == ThreadObservation.idFor(item.type, item.name))
          (item.threadId, item.evidence.id): item,
    };
    final saved = await storage.compareAndWrite({
      sourceKey: raw
    }, {
      key: jsonEncode(admitted.values.map((item) => item.toJson()).toList()),
    });
    if (saved) DiaryChangeBus.requestSync();
    return saved;
  }

  Future<NarrativeVerdict> recordVerdict({
    required String proposalId,
    required List<String> threadIds,
    required String proposition,
    required ProposalVerdict verdict,
    String? note,
    String? hypothesisKey,
  }) async {
    final trimmed = note?.trim();
    if (proposalId.isEmpty ||
        proposition.trim().isEmpty ||
        threadIds.isEmpty ||
        (verdict == ProposalVerdict.supplement && (trimmed?.isEmpty ?? true))) {
      throw ArgumentError('裁决需要提案、线索和对应的内容');
    }
    final item = NarrativeVerdict(const Uuid().v4(), proposalId,
        threadIds.toSet().toList(), proposition, verdict, DateTime.now(),
        note: trimmed, hypothesisKey: hypothesisKey);
    await (await diaries.synchronizationStorage()).write({
      '$_verdicts${item.id}': jsonEncode(item.toJson()),
    });
    DiaryChangeBus.requestSync();
    return item;
  }

  Future<void> markEnded(String threadId, DateTime when) async {
    await (await diaries.synchronizationStorage()).write({
      '$_endings$threadId': when.toIso8601String(),
    });
    DiaryChangeBus.requestSync();
  }

  Future<void> clearEnding(String threadId) async {
    await (await diaries.synchronizationStorage()).write({
      '$_endings$threadId': null,
    });
    DiaryChangeBus.requestSync();
  }

  Future<Map<String, DateTime>> manualEndings(Iterable<String> threadIds,
      {required DateTime asOf}) async {
    final ids = threadIds.toSet();
    if (ids.isEmpty) return const {};
    final storage = await diaries.synchronizationStorage();
    final rows = await storage.readMany(ids.map((id) => '$_endings$id'));
    return {
      for (final id in ids)
        if (DateTime.tryParse(rows['$_endings$id'] ?? '') case final date?
            when !dayAfter(date, asOf))
          id: date,
    };
  }

  Future<Set<String>> proposalsWithChangedEndings(
      Map<String, Map<String, DateTime>> expected,
      {required DateTime asOf}) async {
    final endings = await manualEndings(
        expected.values.expand((item) => item.keys),
        asOf: asOf);
    return {
      for (final proposal in expected.entries)
        if (proposal.value.entries.any(
            (item) => endings[item.key]?.isAtSameMomentAs(item.value) != true))
          proposal.key,
    };
  }

  Future<void> rememberIntent(
      String proposalId, List<String> threadIds, String userText,
      {Set<String> sourceEntryIds = const {}, String? hypothesisKey}) async {
    final text = userText.trim();
    if (text.isEmpty || proposalId.isEmpty || threadIds.isEmpty) {
      throw ArgumentError('意图需要用户填写的内容及关联线索');
    }
    final intent = NarrativeIntent(
        proposalId, threadIds.toSet(), text, DateTime.now(),
        sourceEntryIds: sourceEntryIds, hypothesisKey: hypothesisKey);
    final storage = await diaries.synchronizationStorage();
    if (await storage.compareAndWrite({
      '$_intents${intent.id}': null
    }, {
      '$_intents${intent.id}': jsonEncode(intent.toJson()),
    })) DiaryChangeBus.requestSync();
  }

  Future<List<NarrativeIntent>> relatedIntents(Set<String> ids,
      {required DateTime before}) async {
    if (ids.isEmpty) return const [];
    final storage = await diaries.synchronizationStorage();
    final values =
        await storage.readMany(await storage.keysWithPrefix(_intents));
    final matches = <NarrativeIntent>[];
    for (final raw in values.values) {
      final item = _decodeObject(raw);
      if (item == null) continue;
      try {
        final intent = NarrativeIntent.fromJson(item);
        if (intent.createdAt.isBefore(before) &&
            intent.threadIds.any(ids.contains)) {
          matches.add(intent);
        }
      } on Object {
        continue;
      }
    }
    return matches..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  Future<NarrativeIntent?> priorIntentFor(DiaryEntry source) async {
    final storage = await diaries.synchronizationStorage();
    final entryKey = 'diary.entries.${source.id}';
    final observationKey = '$_observations${source.id}';
    final rows = await storage.readMany([entryKey, observationKey]);
    final raw = rows[observationKey];
    final entryJson = rows[entryKey];
    if (raw == null || entryJson == null) return null;
    final current =
        DiaryEntry.fromJson(jsonDecode(entryJson) as Map<String, dynamic>);
    if (current.dayKey != source.dayKey ||
        !current.updatedAt.isAtSameMomentAs(source.updatedAt) ||
        current.content != source.content) return null;
    final matchedThreads = {
      for (final item in _decodeObservations(raw))
        if (item.evidence.increment != ThreadIncrement.none &&
            item.evidence.matches(current))
          item.threadId,
    };
    final candidates = await relatedIntents(matchedThreads,
        before: current.firstSavedAt ?? current.createdAt);
    final eligible = candidates
        .where((intent) =>
            !intent.sourceEntryIds.contains(current.id) &&
            DiaryEntry.dateKey(intent.createdAt.toLocal())
                    .compareTo(current.dayKey) <=
                0)
        .toList();
    if (eligible.isEmpty) return null;
    final now = DateTime.now();
    final related = await archive(
        asOf: dayAfter(current.date, now) ? current.date : now,
        threadIds: eligible.expand((intent) => intent.threadIds).toSet());
    final decisions = related
        .expand((thread) => thread.verdicts)
        .where((verdict) => verdict.verdict != ProposalVerdict.supplement)
        .toList();
    final evidenceByThread = {
      for (final thread in related)
        thread.id: {
          for (final certificate in thread.chain)
            if (certificate.supportsProposal &&
                certificate.evidence.increment != ThreadIncrement.none &&
                !dayAfter(certificate.evidence.date, current.date))
              certificate.evidence.entryId,
        },
    };
    final chronological = await diaries
        .getEntriesByIds(evidenceByThread.values.expand((ids) => ids).toSet());
    chronological.sort((a, b) {
      final date = a.dayKey.compareTo(b.dayKey);
      return date == 0
          ? DiaryRepository.compareWithinDay(a.firstSavedAt ?? a.createdAt,
              a.id, b.firstSavedAt ?? b.createdAt, b.id)
          : date;
    });
    for (final intent in eligible) {
      // Keep the user's note in the archive. A rejected interpretation should
      // stop triggering automatic follow-ups until the user revisits it.
      final latest = NarrativeProposal.historyFor(decisions,
              proposalId: intent.proposalId,
              threadIds: intent.threadIds,
              hypothesisKey: intent.hypothesisKey)
          .firstOrNull;
      if (latest?.verdict == ProposalVerdict.wrong) continue;
      final day = DiaryEntry.dateKey(intent.createdAt.toLocal());
      final first = chronological
          .where((entry) =>
              entry.dayKey.compareTo(day) >= 0 &&
              (entry.firstSavedAt ?? entry.createdAt)
                  .isAfter(intent.createdAt) &&
              !intent.sourceEntryIds.contains(entry.id) &&
              intent.threadIds.any(
                  (id) => evidenceByThread[id]?.contains(entry.id) == true))
          .firstOrNull;
      if (first?.id == current.id &&
          first!.updatedAt.isAtSameMomentAs(current.updatedAt) &&
          first.content == current.content) return intent;
    }
    return null;
  }

  static final _directories = Expando<_ThreadDirectory>();

  // Index only locations. Even on a hit we load and verify the original
  // observation, its full quote, date and current diary version as before.
  static Stream<List<ThreadObservation>> _pages(DiaryStorage storage,
      {Set<String>? sourceIds, Set<String>? threadIds, String? repeatedIn}) async* {
    _ThreadDirectory? building;
    late final List<String> keys;
    if (sourceIds != null) {
      keys = sourceIds.map((id) => '$_observations$id').toList();
    } else {
      final revision = await storage.read(threadSearchRevision);
      final cached = _directories[storage];
      final changes = SearchDelta.since(cached?.revision, revision);
      if (cached == null || changes == null || threadIds == null) {
        building = _ThreadDirectory(revision);
        keys = await storage.keysWithPrefix(_observations);
      } else {
        final ids = cached.lookup(threadIds, repeatedIn);
        if (changes.isNotEmpty) {
          _directories[storage] = null;
          cached.remove(changes);
          cached.revision = revision;
          building = cached;
          ids.addAll(changes);
        }
        keys = ids.map((id) => '$_observations$id').toList();
      }
    }
    for (var i = 0; i < keys.length; i += 128) {
      final rows = await storage.readMany(keys.skip(i).take(128));
      final page = <ThreadObservation>[];
      for (final row in rows.entries) {
        final id = row.key.substring(_observations.length);
        for (final item in _decodeObservations(row.value)) {
          if (item.evidence.entryId != id) continue;
          building?.add(item);
          page.add(item);
        }
      }
      yield page;
    }
    if (building != null) _directories[storage] = building;
  }

  Future<List<NarrativeThread>> archive({
    required DateTime asOf,
    void Function(ThreadEvidence evidence, DiaryEntry entry)? onVerifiedSource,
    Set<String>? sourceIds,
    Set<String>? threadIds,
    Set<String> excludedEntryIds = const {},
    DiaryEntry? throughEntry,
    bool includeThroughEntry = true,
    bool includeRepeatedScenes = false,
    Iterable<ThreadObservation> additionalObservations = const [],
  }) async {
    final storage = await diaries.synchronizationStorage();
    final observations = <ThreadObservation>[];
    final repeatedIn = includeRepeatedScenes ? throughEntry?.content : null;
    await for (final page in _pages(storage,
        sourceIds: sourceIds, threadIds: threadIds, repeatedIn: repeatedIn)) {
      for (final item in page) {
        if (excludedEntryIds.contains(item.evidence.entryId) ||
            dayAfter(item.evidence.date, asOf)) continue;
        if (threadIds == null || threadIds.contains(item.threadId) ||
            (repeatedIn != null && item.evidence.quote.runes.length >= 12 &&
                repeatedIn.contains(item.evidence.quote))) {
          observations.add(item);
        }
      }
    }
    if (additionalObservations.isNotEmpty) {
      final stored = observations.map((item) => (item.threadId, item.evidence.entryId)).toSet();
      observations.addAll(additionalObservations.where((item) =>
          !excludedEntryIds.contains(item.evidence.entryId) &&
          (threadIds == null || threadIds.contains(item.threadId)) &&
          !dayAfter(item.evidence.date, asOf) &&
          stored.add((item.threadId, item.evidence.entryId))));
    }
    final currentEntries = {
      for (final entry in await diaries.getEntriesByIds(
          observations.map((item) => item.evidence.entryId).toSet()))
        entry.id: entry,
    };
    final byThread = <String, List<ThreadObservation>>{};
    final byScene = <CrossingScene, Set<String>>{};
    for (final item in observations) {
      final source = currentEntries[item.evidence.entryId];
      if (item.evidence.increment == ThreadIncrement.none ||
          !item.evidence.matches(source)) {
        continue;
      }
      if (throughEntry != null && source!.dayKey == throughEntry.dayKey) {
        final order = DiaryRepository.compareWithinDay(
            source.firstSavedAt ?? source.createdAt, source.id,
            throughEntry.firstSavedAt ?? throughEntry.createdAt, throughEntry.id);
        if (order > 0 || (order == 0 && !includeThroughEntry)) continue;
      }
      onVerifiedSource?.call(item.evidence, source!);
      byThread.putIfAbsent(item.threadId, () => []).add(item);
      final scene = item.evidence.crossingScene(source);
      if (scene != null) byScene.putIfAbsent(scene, () => {}).add(item.threadId);
    }
    final pairs = <String, Map<String, List<CrossingScene>>>{};
    for (final MapEntry(key: scene, value: ids) in byScene.entries) {
      if (ids.length < 2) continue;
      for (final id in ids) {
        final counts = pairs.putIfAbsent(id, () => {});
        for (final other in ids.where((other) => id != other)) {
          counts.putIfAbsent(other, () => []).add(scene);
        }
      }
    }
    final verdictKeys = await storage.keysWithPrefix(_verdicts);
    final metadata = await storage.readMany([
      ...verdictKeys,
      for (final id in byThread.keys) '$_endings$id',
    ]);
    final verdicts = <String, List<NarrativeVerdict>>{};
    for (final verdict
        in _decodeVerdicts(verdictKeys.map((key) => metadata[key]))) {
      for (final id in verdict.threadIds) {
        verdicts.putIfAbsent(id, () => []).add(verdict);
      }
    }
    return [
      for (final row in byThread.entries)
        _project(
          row.value,
          asOf,
          DateTime.tryParse(metadata['$_endings${row.key}'] ?? ''),
          {
            for (final pair
                in (pairs[row.key] ?? const <String, List<CrossingScene>>{}).entries)
              if (independentScenes(pair.value).length >= 2) pair.key,
          },
          (verdicts[row.key] ?? [])
            ..sort((a, b) => a.createdAt.compareTo(b.createdAt)),
        ),
    ]..sort((a, b) => a.id.compareTo(b.id));
  }

  static Iterable<NarrativeVerdict> _decodeVerdicts(
      Iterable<String?> rows) sync* {
    for (final raw in rows) {
      final item = _decodeObject(raw);
      if (item == null) continue;
      try {
        yield NarrativeVerdict.fromJson(item);
      } on Object {
        continue;
      }
    }
  }

  /// A decision recorded while the model was working can invalidate its draft.
  Future<Set<String>> proposalsRequiringVerdictReview(
      Iterable<NarrativeProposal> proposals) async {
    if (proposals.isEmpty) return const {};
    final history = await verdictHistory();
    final changed = <String>{};
    for (final proposal in proposals) {
      final current = proposal.respecting(history);
      final seen = proposal.priorVerdicts.map((item) => item.id).toSet();
      if (current == null ||
          current.priorVerdicts.any((item) =>
              !seen.contains(item.id) &&
              item.verdict != ProposalVerdict.correct)) {
        changed.add(proposal.id);
      }
    }
    return changed;
  }

  Future<List<NarrativeVerdict>> verdictHistory() async {
    final storage = await diaries.synchronizationStorage();
    final rows =
        await storage.readMany(await storage.keysWithPrefix(_verdicts));
    return _decodeVerdicts(rows.values).toList();
  }

  /// Checks saved proposals against later diary observations without loading
  /// the text of unrelated diaries or projecting every thread in the archive.
  Future<Set<String>> proposalsWithReplacedEvidence(
      Iterable<NarrativeProposal> proposals,
      {required DateTime asOf}) async {
    final byThread = <String, List<ThreadEvidence>>{};
    for (final proposal in proposals) {
      for (final id in proposal.threadIds) {
        byThread.putIfAbsent(id, () => []).addAll(proposal.sources);
      }
    }
    final replaced = await replacedEvidenceByThread(byThread, asOf: asOf);
    return {
      for (final proposal in proposals)
        if (proposal.threadIds.any((threadId) => proposal.sources
            .any((source) => replaced[threadId]?.contains(source.id) == true)))
          proposal.id,
    };
  }

  Future<Map<String, Set<String>>> replacedEvidenceByThread(
      Map<String, Iterable<ThreadEvidence>> sources,
      {required DateTime asOf}) async {
    final byThread = sources.map((id, evidence) =>
        MapEntry(id, {for (final item in evidence) item.id: item}));
    if (byThread.isEmpty) return const {};

    final storage = await diaries.synchronizationStorage();
    final candidates = <ThreadObservation>[];
    await for (final page in _pages(storage, threadIds: byThread.keys.toSet())) {
      for (final item in page) {
        final previous = byThread[item.threadId]?[item.supersedesEvidenceId];
        if (previous != null &&
            _replaces(item, previous) &&
            !dayAfter(item.evidence.date, asOf)) {
          candidates.add(item);
        }
      }
    }
    if (candidates.isEmpty) return const {};
    final current = {
      for (final entry in await diaries.getEntriesByIds(
          candidates.map((item) => item.evidence.entryId).toSet()))
        entry.id: entry,
    };
    final replaced = <String, Set<String>>{};
    for (final item in candidates) {
      if (item.evidence.matches(current[item.evidence.entryId])) {
        replaced
            .putIfAbsent(item.threadId, () => {})
            .add(item.supersedesEvidenceId!);
      }
    }
    return replaced;
  }

  static bool _replaces(ThreadObservation observation, ThreadEvidence prior) =>
      prior.date.isBefore(observation.evidence.date) &&
      (observation.evidence.increment == ThreadIncrement.stateChange ||
          observation.evidence.increment == ThreadIncrement.counterExample);

  static NarrativeThread _project(
      List<ThreadObservation> observations,
      DateTime asOf,
      DateTime? userEnded,
      Set<String> peers,
      List<NarrativeVerdict> verdicts) {
    observations.sort((a, b) {
      final date = a.evidence.date.compareTo(b.evidence.date);
      if (date != 0) return date;
      final diary = a.evidence.entryId.compareTo(b.evidence.entryId);
      return diary == 0 ? a.evidence.id.compareTo(b.evidence.id) : diary;
    });
    final first = observations.first;
    final last = observations.last.evidence.date;
    final observationsById = {
      for (final item in observations) item.evidence.id: item.evidence
    };
    final replacementById = <String, String>{};
    for (final item in observations) {
      final prior = observationsById[item.supersedesEvidenceId];
      if (prior != null && _replaces(item, prior)) {
        replacementById[prior.id] = item.evidence.id;
      }
    }
    final chain = <EvidenceCertificate>[];
    final byDiary = <String, List<ThreadObservation>>{};
    for (final item in observations) {
      byDiary.putIfAbsent(item.evidence.entryId, () => []).add(item);
    }
    var stage = ThreadStage.seed;
    var since = first.evidence.date;
    var consecutiveTurns = 0;
    DateTime? prior;
    String? tension;
    for (final (index, diary) in byDiary.values.indexed) {
      final date = diary.first.evidence.date;
      // A diary can mention the same thread in more than one passage. A
      // neutral passage cannot hide a verified change from another passage.
      final changed = diary.any((item) =>
          item.evidence.increment == ThreadIncrement.stateChange ||
          item.evidence.increment == ThreadIncrement.counterExample);
      consecutiveTurns = changed ? consecutiveTurns + 1 : 0;
      final ThreadStage next;
      if (prior != null && index >= 3 && _age(prior, date) > 60) {
        next = ThreadStage.echo;
      } else if (consecutiveTurns >= 2) {
        next = ThreadStage.turning;
      } else {
        next = index == 0 ? ThreadStage.seed : ThreadStage.active;
      }
      if (next != stage) {
        since = date;
        stage = next;
      }
      prior = date;
      for (final item in diary) {
        if (item.tension?.trim().isNotEmpty == true) {
          tension = item.tension!.trim();
        }
        final event = item.evidence;
        final replacement = replacementById[event.id];
        chain.add(EvidenceCertificate(
            event,
            stage,
            replacement != null
                ? EvidenceValidity.superseded
                : _months(event.date, asOf) >= 12
                    ? EvidenceValidity.historical
                    : EvidenceValidity.valid,
            supersededBy: replacement));
      }
    }
    final months = _months(last, asOf);
    final manuallyEnded = userEnded != null && !dayAfter(userEnded, asOf);
    if (manuallyEnded) {
      stage = ThreadStage.ended;
      since = userEnded;
    } else if (months >= 12 && byDiary.length >= 2 && tension == null) {
      stage = ThreadStage.ended;
      since = DateTime(last.year + 1, last.month, last.day);
    } else if (_age(last, asOf) > 60 && byDiary.length >= 3) {
      stage = ThreadStage.dormant;
      since = DateTime(last.year, last.month, last.day + 61);
    }
    return NarrativeThread(
      id: first.threadId,
      type: first.type,
      name: first.name,
      stage: stage,
      stateSince: since,
      chain: chain,
      silentMonths: months,
      crossThreads: peers,
      verdicts: verdicts,
      tension: tension,
      manuallyEnded: manuallyEnded,
    );
  }

  static bool dayAfter(DateTime date, DateTime other) => _age(other, date) > 0;
  static int _age(DateTime first, DateTime last) =>
      DateTime.utc(last.year, last.month, last.day)
          .difference(DateTime.utc(first.year, first.month, first.day))
          .inDays;
  static int _months(DateTime first, DateTime last) {
    final completed = (last.year - first.year) * 12 +
        last.month -
        first.month -
        (last.day < first.day ? 1 : 0);
    return completed < 0 ? 0 : completed;
  }

  static Map<String, dynamic>? _decodeObject(String? raw) {
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  static Iterable<ThreadObservation> _decodeObservations(String raw) sync* {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return;
    }
    if (decoded is! List) return;
    for (final row in decoded.whereType<Map<String, dynamic>>()) {
      try {
        yield ThreadObservation.fromJson(row);
      } on Object {
        continue;
      }
    }
  }
}

/// Prefix hashes only narrow the search. Collisions cost one extra read,
/// never a match. Twelve code units fit every eligible twelve-rune quote.
class _ThreadDirectory {
  _ThreadDirectory(this.revision);
  String? revision;
  final _locations = <Object, Set<String>>{};

  void add(ThreadObservation item) {
    final id = item.evidence.entryId;
    _locations.putIfAbsent(item.threadId, () => {}).add(id);
    final quote = item.evidence.quote;
    if (quote.length >= 12) {
      _locations.putIfAbsent(quote.substring(0, 12).hashCode, () => {}).add(id);
    }
  }

  Set<String> lookup(Set<String> threads, String? body) => {
    for (final thread in threads) ...?_locations[thread],
    if (body != null)
      for (var i = 0; i + 12 <= body.length; i++)
        ...?_locations[body.substring(i, i + 12).hashCode],
  };

  void remove(Set<String> changed) {
    _locations.removeWhere((_, ids) {
      ids.removeAll(changed);
      return ids.isEmpty;
    });
  }
}
