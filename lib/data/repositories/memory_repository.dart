import 'dart:convert';
import 'dart:math' show max;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:uuid/uuid.dart';
import '../services/diary_background.dart';
import '../services/ui_work_budget.dart';

import 'package:trace_stone/data/repositories/sync_preferences.dart';

import '../models/ai_embedding.dart';
import '../models/ai_feedback.dart';
import '../models/diary_entry.dart';
import '../models/diary_insight.dart';
import '../models/memory_entry.dart';
import '../models/memory_retrieval_result.dart';
import '../models/narrative_proposal.dart';
import '../models/narrative_thread.dart';
import '../services/embedding_service.dart';
import '../services/ai_queue_storage.dart';
import 'ai_embedding_repository.dart';
import 'ai_feedback_repository.dart';
import 'diary_repository.dart';
import 'diary_change_bus.dart';
import 'diary_storage_backend.dart';

part 'memory_thread_archive.dart';

class MemoryRepository {
  const MemoryRepository({
    EmbeddingService? embeddingService,
    AiEmbeddingRepository? embeddingRepository,
  })  : _embeddingService = embeddingService ?? const EmbeddingService(),
        _embeddingRepository =
            embeddingRepository ?? const AiEmbeddingRepository();

  final EmbeddingService _embeddingService;
  final AiEmbeddingRepository _embeddingRepository;

  static const _indexKey = 'memory.entries.index';
  static const _prefix = 'memory.entries.';
  static const _mergePrefix = 'memory.merges.';

  MemoryThreadArchive threads(
          {DiaryRepository diaries = const DiaryRepository()}) =>
      MemoryThreadArchive._(diaries);

  Future<void> saveMemory(MemoryEntry memory,
      {bool refreshEmbedding = true}) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(
        '$_prefix${memory.id}', jsonEncode(memory.toJson()))) {
      await prefs.reload();
      throw StateError('本地存储拒绝写入记忆正文');
    }
    final index = _safeGetStringList(prefs, _indexKey) ?? [];
    if (!index.contains(memory.id)) {
      index.add(memory.id);
      if (!await prefs.setStringList(_indexKey, index)) {
        await prefs.reload();
        throw StateError('本地存储拒绝写入记忆索引');
      }
    }
    if (!refreshEmbedding) return;
    try {
      await _saveEmbeddingIfNeeded(memory);
    } on Object {
      // Memory text is the durable artifact; embeddings can be rebuilt later.
    }
  }

  Future<MemoryEntry?> getUserCorrection(String target) async {
    final prefs = await SharedPreferences.getInstance();
    return _getMemory(prefs, 'user-correction:$target');
  }

  Future<bool> saveUserCorrection({
    required String target,
    required String label,
    required String text,
    required Iterable<String> sourceIds,
  }) async {
    final id = 'user-correction:$target';
    final note = text.trim();
    if (note.isEmpty) {
      await deleteMemory(id);
      return true;
    }
    final sources =
        await const DiaryRepository().getEntriesByIds(sourceIds.toSet());
    if (sources.isEmpty) return false;
    final corrections = await const AiFeedbackRepository().listCorrections();
    final now = DateTime.now();
    await saveMemory(
        MemoryEntry(
          id: id,
          sourceEntryId: sources.first.id,
          date: sources.first.date,
          createdAt: now,
          summary: note,
          keywords: [label],
          emotion: '',
          people: const [],
          tags: ['作者补充', label],
          evidenceEntryIds: sources.map((entry) => entry.id).toList(),
          sourceVersions: {
            for (final entry in sources) entry.id: entry.updatedAt
          },
          correctionVersions: {
            for (final entry in sources)
              if (corrections[entry.id] case final correction?)
                entry.id: correction.createdAt,
          },
          userImportant: true,
        ),
        refreshEmbedding: false);
    return true;
  }

  Future<void> saveGeneratedMemory(MemoryEntry memory) async {
    final prefs = await SharedPreferences.getInstance();
    final existing = await _getMemory(prefs, memory.id);
    if (existing == null) {
      await saveMemory(memory);
      return;
    }
    await saveMemory(MemoryEntry(
      id: memory.id,
      sourceEntryId: memory.sourceEntryId,
      date: memory.date,
      createdAt: existing.createdAt,
      updatedAt: DateTime.now(),
      lastReferencedAt: existing.lastReferencedAt,
      summary: memory.summary,
      keywords: memory.keywords,
      emotion: memory.emotion,
      people: memory.people,
      tags: memory.tags,
      evidenceEntryIds: memory.sourceVersions.isEmpty
          ? {...existing.allSourceEntryIds, ...memory.allSourceEntryIds}
              .toList()
          : memory.evidenceEntryIds,
      sourceVersions: memory.sourceVersions,
      correctionVersions: memory.correctionVersions,
      profileObservations: memory.profileObservations,
      conflictSources: existing.conflictSources,
      importance: existing.importance,
      confidence: existing.confidence,
      referenceCount: existing.referenceCount,
      decay: existing.decay,
      archived: existing.archived,
      userImportant: existing.userImportant,
    ));
  }

  Future<List<MemoryEntry>> listMemories() async {
    final prefs = await SharedPreferences.getInstance();
    final index = _safeGetStringList(prefs, _indexKey) ?? [];
    final memories = <MemoryEntry>[];
    for (final id in index) {
      final memory = await _getMemory(prefs, id);
      if (memory != null) memories.add(memory);
    }
    await prefs.setStringList(
        _indexKey, memories.map((memory) => memory.id).toList());
    memories.sort((a, b) => b.date.compareTo(a.date));
    return memories;
  }

  Future<void> updateMemory(MemoryEntry memory) async {
    await saveMemory(memory.copyWith(updatedAt: DateTime.now()));
  }

  Future<Map<String, MemorySourceStatus>> sourceStatuses(
      Iterable<MemoryEntry> memories) async {
    final scoped = memories.toList();
    final stale = await staleSources(scoped);
    return {
      for (final memory in scoped)
        memory.id: memory.sourceVersions.isEmpty
            ? MemorySourceStatus.unverified
            : stale[memory.id]!.isNotEmpty
                ? MemorySourceStatus.needsReview
                : MemorySourceStatus.current,
    };
  }

  Future<Map<String, Set<String>>> staleSources(
      Iterable<MemoryEntry> memories) async {
    final scoped = memories.toList();
    final ids = {
      for (final memory in scoped) ...memory.sourceVersions.keys,
    }.toList();
    final active = <String, DateTime>{};
    final corrections = ids.isEmpty
        ? const <String, AiFeedback>{}
        : await const AiFeedbackRepository().listCorrections();
    const diaries = DiaryRepository();
    for (var offset = 0; offset < ids.length; offset += 64) {
      final entries = await diaries.getEntriesByIds(ids.skip(offset).take(64));
      for (final entry in entries) {
        active[entry.id] = entry.updatedAt;
      }
    }
    return {
      for (final memory in scoped)
        memory.id: memory.sourceVersions.entries
            .where((source) {
              final recorded = memory.correctionVersions[source.key];
              final current = corrections[source.key]?.createdAt;
              return active[source.key]?.isAtSameMomentAs(source.value) !=
                      true ||
                  (recorded == null
                      ? current != null
                      : current?.isAtSameMomentAs(recorded) != true);
            })
            .map((source) => source.key)
            .toSet(),
    };
  }

  Future<List<MemoryEntry>> listUsableMemories() async {
    // Profile narratives are recalled through the profile service, which
    // checks each observation before returning it to the model.
    final memories = (await listMemories())
        .where((item) => !item.profileObservations
            .any((observation) => observation.proposal != null))
        .toList();
    final statuses = await sourceStatuses(memories);
    final usable = memories
        .where((item) => statuses[item.id] != MemorySourceStatus.needsReview)
        .toList();
    final groups = await activeMergeGroups(usable);
    final hidden = <String>{};
    final projected = <String, MemoryEntry>{};
    final byId = {for (final item in usable) item.id: item};
    for (final group in groups.entries) {
      projected[group.key] =
          _projectMerge(byId[group.key]!, byId[group.value]!);
      hidden.add(group.value);
    }
    return [
      for (final memory in usable)
        if (!hidden.contains(memory.id)) projected[memory.id] ?? memory,
    ];
  }

  Future<Map<String, String>> activeMergeGroups(
      List<MemoryEntry> memories) async {
    final prefs = await SharedPreferences.getInstance();
    final byId = {for (final memory in memories) memory.id: memory};
    final groups = <String, String>{};
    final used = <String>{};
    final keys = prefs
        .getKeys()
        .where((key) => key.startsWith(_mergePrefix))
        .toList()
      ..sort();
    for (final key in keys) {
      final raw = _safeGetStringList(prefs, key);
      if (raw == null || raw.length < 5 || raw.length.isEven) continue;
      final primary = byId[key.substring(_mergePrefix.length)];
      final secondary = byId[raw[0]];
      if (primary == null ||
          secondary == null ||
          primary.id == secondary.id ||
          primary.archived ||
          secondary.archived ||
          used.contains(primary.id) ||
          used.contains(secondary.id) ||
          primary.updatedAt.toIso8601String() != raw[1] ||
          secondary.updatedAt.toIso8601String() != raw[2]) continue;
      final versions = {
        for (var i = 3; i < raw.length; i += 2) raw[i]: raw[i + 1],
      };
      final sources =
          await const DiaryRepository().getEntriesByIds(versions.keys);
      if (sources.length != versions.length ||
          sources.any((source) =>
              source.updatedAt.toIso8601String() != versions[source.id]))
        continue;
      used.addAll([primary.id, secondary.id]);
      groups[primary.id] = secondary.id;
    }
    return groups;
  }

  Future<bool> mergeMemories(MemoryEntry first, MemoryEntry second) async {
    final sources = {...first.allSourceEntryIds, ...second.allSourceEntryIds};
    if (first.id == second.id ||
        first.allSourceEntryIds.isEmpty ||
        second.allSourceEntryIds.isEmpty ||
        [first, second]
            .any((item) => item.id == 'ai-user-profile' || item.archived)) {
      return false;
    }
    return AiQueueStorage.run(() async {
      final all = await listMemories();
      final states = await sourceStatuses(
          all.where((item) => item.id == first.id || item.id == second.id));
      final byId = {for (final item in all) item.id: item};
      final groups = await activeMergeGroups(all);
      if ([first, second].any((item) {
        final active = byId[item.id];
        return active == null ||
            active.updatedAt != item.updatedAt ||
            active.archived ||
            states[item.id] == MemorySourceStatus.needsReview ||
            groups.containsKey(item.id) ||
            groups.containsValue(item.id);
      })) return false;
      final raw = await const DiaryRepository().getEntriesByIds(sources);
      if (raw.length != sources.length) return false;
      final prefs = await SharedPreferences.getInstance();
      return prefs.setStringList('$_mergePrefix${first.id}', [
        second.id,
        first.updatedAt.toIso8601String(),
        second.updatedAt.toIso8601String(),
        for (final source in raw) ...[
          source.id,
          source.updatedAt.toIso8601String()
        ],
      ]);
    });
  }

  List<MemoryEntry> suggestMergeCandidates(
      MemoryEntry selected, Iterable<MemoryEntry> available) {
    final terms = _tokens(
        [selected.summary, ...selected.keywords, ...selected.people].join(' '));
    final scored = [
      for (final item in available)
        (
          item: item,
          overlap: terms
              .intersection(_tokens(
                  [item.summary, ...item.keywords, ...item.people].join(' ')))
              .length
        ),
    ]..sort((a, b) => b.overlap.compareTo(a.overlap));
    return scored.map((item) => item.item).toList();
  }

  Future<void> undoMemoryMerge(String primaryId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('$_mergePrefix$primaryId');
  }

  MemoryEntry _projectMerge(MemoryEntry first, MemoryEntry second) {
    final later = first.date.isAfter(second.date) ? first : second;
    return MemoryEntry(
      id: first.id,
      sourceEntryId: later.sourceEntryId,
      date: later.date,
      createdAt: first.createdAt,
      updatedAt: first.updatedAt,
      summary: {first.summary, second.summary}.join('\n\n'),
      emotion: {first.emotion, second.emotion}
          .where((item) => item.isNotEmpty)
          .join('、'),
      keywords: {...first.keywords, ...second.keywords}.toList(),
      people: {...first.people, ...second.people}.toList(),
      tags: {...first.tags, ...second.tags}.toList(),
      evidenceEntryIds:
          {...first.allSourceEntryIds, ...second.allSourceEntryIds}.toList(),
      sourceVersions: {...first.sourceVersions, ...second.sourceVersions},
      correctionVersions: {
        ...first.correctionVersions,
        ...second.correctionVersions
      },
      mergedMemoryIds: [first.id, second.id],
      importance: first.importance >= second.importance
          ? first.importance
          : second.importance,
      confidence: first.confidence <= second.confidence
          ? first.confidence
          : second.confidence,
      decay: first.decay >= second.decay ? first.decay : second.decay,
      userImportant: first.userImportant || second.userImportant,
    );
  }

  Future<int> countMemories() async {
    final prefs = await SharedPreferences.getInstance();
    final ids = (_safeGetStringList(prefs, _indexKey) ?? []).toSet();
    return ids.where((id) => prefs.containsKey('$_prefix$id')).length;
  }

  Future<void> deleteMemory(String id) async {
    final prefs = await SharedPreferences.getInstance();
    await _removeMergeRecipes(prefs, memoryId: id);
    await prefs.remove('$_prefix$id');
    final index = _safeGetStringList(prefs, _indexKey) ?? [];
    index.remove(id);
    await prefs.setStringList(_indexKey, index);
    await _embeddingRepository.deleteBySource(
      sourceType: AiEmbeddingSourceType.memory,
      sourceId: id,
    );
  }

  Future<List<String>> memoryIdsForSourceEntry(String entryId) async {
    final value = entryId.trim();
    if (value.isEmpty) return const [];
    final prefs = await SharedPreferences.getInstance();
    final index = _safeGetStringList(prefs, _indexKey) ?? [];
    final ids = <String>[];
    for (final id in index) {
      final memory = await _getMemory(prefs, id);
      if (memory == null) continue;
      if (memory.allSourceEntryIds.contains(value)) ids.add(memory.id);
    }
    return ids;
  }

  Future<void> deleteForSourceEntry(String entryId) async {
    final prefs = await SharedPreferences.getInstance();
    await _removeMergeRecipes(prefs, entryId: entryId);
    final index = _safeGetStringList(prefs, _indexKey) ?? [];
    final nextIndex = <String>[];
    for (final id in index) {
      final memory = await _getMemory(prefs, id);
      if (memory == null) continue;
      if (memory.allSourceEntryIds.contains(entryId)) {
        final remainingSources = memory.allSourceEntryIds
            .where((sourceId) => sourceId != entryId)
            .toList(growable: false);
        if (remainingSources.isNotEmpty && memory.sourceVersions.isEmpty) {
          final updated = memory.copyWith(
            sourceEntryId: memory.sourceEntryId == entryId
                ? remainingSources.first
                : memory.sourceEntryId,
            evidenceEntryIds: remainingSources,
            confidence: (memory.confidence - 0.08).clamp(0, 1).toDouble(),
            updatedAt: DateTime.now(),
          );
          await prefs.setString('$_prefix$id', jsonEncode(updated.toJson()));
          nextIndex.add(id);
          await _saveEmbeddingIfNeeded(updated);
          continue;
        }
        await prefs.remove('$_prefix$id');
        await _embeddingRepository.deleteBySource(
          sourceType: AiEmbeddingSourceType.memory,
          sourceId: id,
        );
      } else {
        if (memory.conflictSources.containsKey(entryId)) {
          final conflicts = {...memory.conflictSources}..remove(entryId);
          final updated = memory.copyWith(conflictSources: conflicts);
          await prefs.setString('$_prefix$id', jsonEncode(updated.toJson()));
        }
        nextIndex.add(id);
      }
    }
    await prefs.setStringList(_indexKey, nextIndex);
  }

  Future<List<MemoryEntry>> findRelated({
    required DiaryEntry entry,
    int limit = 8,
  }) async {
    final results = await findRelatedWithReasons(entry: entry, limit: limit);
    return results.map((result) => result.memory).toList();
  }

  Future<void> _removeMergeRecipes(SharedPreferences prefs,
      {String? memoryId, String? entryId}) async {
    final keys =
        prefs.getKeys().where((key) => key.startsWith(_mergePrefix)).toList();
    for (final key in keys) {
      final raw = _safeGetStringList(prefs, key);
      if (raw == null || raw.isEmpty) continue;
      if ((memoryId != null &&
              (key == '$_mergePrefix$memoryId' || raw.first == memoryId)) ||
          (entryId != null &&
              Iterable<int>.generate((raw.length - 3).clamp(0, raw.length) ~/ 2)
                  .any((index) => raw[3 + index * 2] == entryId))) {
        await prefs.remove(key);
      }
    }
  }

  Future<List<MemoryRetrievalResult>> findRelatedWithReasons({
    required DiaryEntry entry,
    int limit = 8,
    bool Function(MemoryEntry)? include,
    Iterable<String> matchingDiaryIds = const [],
  }) async {
    if (limit < 1) return const [];
    final memories = await listUsableMemories();
    AiEmbeddingResult? queryEmbedding;
    Map<String, AiEmbedding> memoryEmbeddings = const {};
    try {
      queryEmbedding = await _embeddingService.embedForAi(
        '${entry.content} ${entry.location} ${entry.weather}',
      );
      memoryEmbeddings = {
        for (final embedding in await _embeddingRepository
            .listByType(AiEmbeddingSourceType.memory))
          embedding.sourceId: embedding,
      };
    } on Object {
      queryEmbedding = null;
    }
    final queryText = '${entry.content} ${entry.location} ${entry.weather}';
    final queryTokens = kIsWeb
        ? (await tokenizeInBackground([queryText])).single.toSet()
        : _tokens(queryText);
    final scored = <MemoryRetrievalResult>[];

    for (final memory in memories) {
      await UiWorkBudget.checkpoint();
      if (memory.allSourceEntryIds.contains(entry.id)) continue;
      if (memory.archived || memory.confidence < 0.2) continue;
      if (include != null && !include(memory)) continue;
      final memoryText = [
        memory.summary,
        memory.emotion,
        ...memory.keywords,
        ...memory.people,
        ...memory.tags,
      ].join(' ');
      final memoryTokens = kIsWeb
          ? (await tokenizeInBackground([memoryText])).single.toSet()
          : _tokens(memoryText);
      var score = 0;
      var keywordScore = 0;
      final matchedTokens = <String>[];
      final reasons = <String>[];
      for (final token in queryTokens) {
        if (memoryTokens.contains(token)) {
          final tokenScore = token.length > 1 ? 2 : 1;
          keywordScore += tokenScore;
          score += tokenScore;
          matchedTokens.add(token);
        }
      }
      if (matchedTokens.isNotEmpty) {
        reasons.add('关键词重合：${matchedTokens.take(6).join('、')}');
      }
      final dayDistance = entry.date.difference(memory.date).inDays.abs();
      var timeScore = 0;
      if (dayDistance <= 14) {
        timeScore = 2;
        score += timeScore;
        reasons.add('时间接近：$dayDistance 天内');
      } else if (dayDistance <= 60) {
        timeScore = 1;
        score += timeScore;
        reasons.add('时间较近：$dayDistance 天内');
      }
      var peopleScore = 0;
      if (memory.people.isNotEmpty) {
        final peopleMatches = memory.people
            .where((person) => entry.content.contains(person))
            .toList();
        if (peopleMatches.isNotEmpty) {
          peopleScore = peopleMatches.length * 2;
          score += peopleScore;
          reasons.add('人物重合：${peopleMatches.join('、')}');
        }
      }
      var semanticSimilarity = 0.0;
      var semanticScore = 0;
      final query = queryEmbedding;
      if (query != null) {
        final ids = memory.mergedMemoryIds.isEmpty
            ? [memory.id]
            : memory.mergedMemoryIds;
        final vectors = ids
            .map((id) => memoryEmbeddings[id])
            .nonNulls
            .where((embedding) =>
                embedding.modelId == query.modelId &&
                embedding.modelVersion == query.modelVersion &&
                embedding.dimensions == query.dimensions)
            .map((embedding) => embedding.vector)
            .toList();
        final similarities = vectors.isEmpty
            ? const <double>[]
            : kIsWeb
                ? await scoreVectorsInBackground(query.vector, vectors)
                : vectors.map((vector) =>
                    _embeddingService.cosineSimilarity(query.vector, vector));
        final similarity = similarities.fold(
            0.0, (best, value) => value > best ? value : best);
        if (similarity > 0.12) {
          semanticSimilarity = similarity;
          semanticScore = (similarity * 10).round();
          score += semanticScore;
          reasons.add('语义相似：${similarity.toStringAsFixed(2)}');
        }
      }
      final lifecycleScore = _lifecycleScore(memory, entry.date);
      if (lifecycleScore > 0) {
        score += lifecycleScore;
        reasons.add(
            '记忆权重：重要度 ${memory.importance.toStringAsFixed(2)}，置信度 ${memory.confidence.toStringAsFixed(2)}');
      }
      var decayPenalty = 0;
      if (memory.decay > 0) {
        final penalty = (memory.decay * 4).round();
        decayPenalty = penalty;
        score -= penalty;
        if (penalty > 0) {
          reasons.add('记忆降权：-$penalty');
        }
      }
      if (score > 0) {
        scored.add(MemoryRetrievalResult(
          memory: memory,
          score: score,
          reasons: reasons,
          matchedTokens: matchedTokens.take(12).toList(),
          rerankSignals: {
            if (keywordScore > 0) 'keyword': keywordScore.toDouble(),
            if (timeScore > 0) 'time': timeScore.toDouble(),
            if (peopleScore > 0) 'people': peopleScore.toDouble(),
            if (semanticScore > 0) 'semantic': semanticSimilarity,
            if (lifecycleScore > 0) 'lifecycle': lifecycleScore.toDouble(),
            if (decayPenalty > 0) 'decay': -decayPenalty.toDouble(),
          },
        ));
      }
    }

    scored.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      return b.memory.date.compareTo(a.memory.date);
    });
    final originals = scored.take(limit).toList();
    await _markReferenced(originals.map((result) => result.memory));
    final byDiary = <String, int>{};
    for (final result in originals.reversed) {
      for (final id in result.memory.allSourceEntryIds) {
        byDiary[id] = result.score;
      }
    }
    // Search already verified these diary matches against the query. Seed the
    // archive from them even when the diary has no legacy memory record.
    final searchScores = <String, int>{};
    var rank = 0;
    for (final id in matchingDiaryIds.toSet()) {
      if (id == entry.id) continue;
      searchScores[id] = (12 - rank++).clamp(1, 12);
    }
    if (byDiary.isEmpty && searchScores.isEmpty) return originals;
    final archiveStore = threads();
    await archiveStore
        .importVerifiedMemories(originals.map((item) => item.memory));
    final archive = await archiveStore.archive(
        asOf: entry.date, sourceIds: {...byDiary.keys, ...searchScores.keys});
    final projections = <MemoryRetrievalResult>[];
    for (final thread in archive) {
      final direct = thread.chain
          .where((item) =>
              item.evidence.entryId != entry.id && item.supportsProposal)
          .toList();
      final directIds = direct.map((item) => item.evidence.entryId).toSet();
      if (directIds.isEmpty ||
          (directIds.length == 1 &&
              !searchScores.containsKey(directIds.single))) {
        continue;
      }
      final latest = direct.last.evidence;
      final memory = MemoryEntry(
        id: 'thread:${thread.id}',
        date: latest.date,
        sourceEntryId: latest.entryId,
        createdAt: thread.firstSeen,
        summary: direct.reversed
            .take(3)
            .map((item) =>
                '${DiaryEntry.dateKey(item.evidence.date)}「${item.evidence.quote}」')
            .join('\n'),
        keywords: [thread.name],
        emotion: '',
        people: const [],
        tags: [thread.name],
        evidenceEntryIds: directIds.toList(),
        sourceVersions: {
          for (final item in direct)
            item.evidence.entryId:
                DateTime.fromMicrosecondsSinceEpoch(item.evidence.version),
        },
        confidence: thread.confidence,
      );
      if (include != null && !include(memory)) continue;
      final score = directIds
          .map((id) => max(byDiary[id] ?? 0, searchScores[id] ?? 0))
          .reduce((a, b) => a > b ? a : b);
      projections.add(MemoryRetrievalResult(
        memory: memory,
        score: score + 1,
        reasons: [directIds.length > 1 ? '来自同一条线索的多篇原文' : '来自线索档案的原文'],
        matchedTokens: [thread.name],
      ));
    }
    if (projections.isEmpty) return originals;
    final result = [...projections, ...originals]..sort((a, b) {
        final byScore = b.score.compareTo(a.score);
        return byScore == 0 ? b.memory.date.compareTo(a.memory.date) : byScore;
      });
    return result.take(limit).toList();
  }

  Future<void> archiveMemory(String id, {required bool archived}) async {
    final prefs = await SharedPreferences.getInstance();
    final memory = await _getMemory(prefs, id);
    if (memory == null) return;
    await saveMemory(memory.copyWith(
      archived: archived,
      updatedAt: DateTime.now(),
    ));
  }

  Future<void> markImportant(String id, {required bool important}) async {
    final prefs = await SharedPreferences.getInstance();
    final memory = await _getMemory(prefs, id);
    if (memory == null) return;
    final updated = memory.copyWith(userImportant: important);
    await prefs.setString('$_prefix$id', jsonEncode(updated.toJson()));
  }

  Future<void> correctSummary({
    required String id,
    required String summary,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final memory = await _getMemory(prefs, id);
    if (memory == null) return;
    final value = summary.trim();
    if (value.isEmpty) return;
    await saveMemory(memory.copyWith(
      summary: value,
      profileObservations: const [],
      confidence: (memory.confidence + 0.12).clamp(0, 1).toDouble(),
      archived: false,
      updatedAt: DateTime.now(),
    ));
  }

  Future<void> applyFeedback({
    required String sourceEntryId,
    required AiFeedbackValue value,
  }) async {
    final memories = await listMemories();
    final related = memories
        .where((memory) => memory.allSourceEntryIds.contains(sourceEntryId));
    for (final memory in related) {
      switch (value) {
        case AiFeedbackValue.helpful:
          await saveMemory(memory.copyWith(
            importance: (memory.importance + 0.08).clamp(0, 1).toDouble(),
            confidence: (memory.confidence + 0.08).clamp(0, 1).toDouble(),
            decay: (memory.decay * 0.7).clamp(0, 1).toDouble(),
            archived: false,
            updatedAt: DateTime.now(),
          ));
        case AiFeedbackValue.inaccurate:
          final confidence = (memory.confidence - 0.18).clamp(0, 1).toDouble();
          await saveMemory(memory.copyWith(
            importance: (memory.importance - 0.12).clamp(0, 1).toDouble(),
            confidence: confidence,
            decay: (memory.decay + 0.22).clamp(0, 1).toDouble(),
            archived: confidence < 0.25,
            updatedAt: DateTime.now(),
          ));
        case AiFeedbackValue.unclear:
          await saveMemory(memory.copyWith(
            confidence: (memory.confidence - 0.05).clamp(0, 1).toDouble(),
            decay: (memory.decay + 0.08).clamp(0, 1).toDouble(),
            updatedAt: DateTime.now(),
          ));
      }
    }
  }

  Future<void> applyContradictions({
    required Iterable<InsightContradiction> contradictions,
    required DiaryEntry source,
  }) async {
    final meaningful = contradictions
        .where((item) => item.oldMemoryId.trim().isNotEmpty)
        .toList(growable: false);
    if (meaningful.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    for (final contradiction in meaningful) {
      final memory = await _getMemory(
        prefs,
        _normalizeMemoryId(contradiction.oldMemoryId),
      );
      if (memory == null) continue;
      final link =
          (diaryVersion: source.updatedAt, memoryVersion: memory.updatedAt);
      if (memory.conflictSources[source.id] == link) continue;
      final updated = memory.copyWith(
        conflictSources: {...memory.conflictSources, source.id: link},
      );
      await prefs.setString(
          '$_prefix${memory.id}', jsonEncode(updated.toJson()));
    }
  }

  String _normalizeMemoryId(String id) {
    final trimmed = id.trim();
    const prefix = 'memory:';
    if (trimmed.startsWith(prefix)) return trimmed.substring(prefix.length);
    return trimmed;
  }

  int _lifecycleScore(MemoryEntry memory, DateTime referenceDate) {
    final base = (memory.importance.clamp(0, 1) * 4) +
        (memory.confidence.clamp(0, 1) * 4);
    final age = referenceDate.difference(memory.date).inDays.abs();
    final recencyBonus = age <= 30
        ? 1.5
        : age <= 180
            ? 0.8
            : 0;
    return (base + recencyBonus + (memory.userImportant ? 3 : 0)).round();
  }

  Future<void> _markReferenced(Iterable<MemoryEntry> memories) async {
    final prefs = await SharedPreferences.getInstance();
    final now = DateTime.now();
    for (final id in memories.map((memory) => memory.id).toSet()) {
      final original = await _getMemory(prefs, id);
      if (original == null) continue;
      final updated = original.copyWith(
        lastReferencedAt: now,
        referenceCount: original.referenceCount + 1,
      );
      await prefs.setString('$_prefix$id', jsonEncode(updated.toJson()));
    }
  }

  Future<void> _saveEmbeddingIfNeeded(MemoryEntry memory) async {
    final text = [
      memory.summary,
      memory.emotion,
      ...memory.keywords,
      ...memory.people,
      ...memory.tags,
    ].join('\n');
    final result = await _embeddingService.embedForAi(text);
    final existing = await _embeddingRepository.getBySource(
      sourceType: AiEmbeddingSourceType.memory,
      sourceId: memory.id,
    );
    if (existing?.textHash == result.textHash &&
        existing?.modelId == result.modelId &&
        existing?.modelVersion == result.modelVersion &&
        existing?.entryId == memory.sourceEntryId) {
      return;
    }
    await _embeddingRepository.saveEmbedding(AiEmbedding(
      id: '${AiEmbeddingSourceType.memory.name}:${memory.id}',
      sourceType: AiEmbeddingSourceType.memory,
      sourceId: memory.id,
      entryId: memory.sourceEntryId,
      modelId: result.modelId,
      modelVersion: result.modelVersion,
      dimensions: result.dimensions,
      vector: result.vector,
      generatedAt: DateTime.now(),
      textHash: result.textHash,
    ));
  }

  Future<MemoryEntry?> _getMemory(SharedPreferences prefs, String id) async {
    final key = '$_prefix$id';
    final raw = _safeGetString(prefs, key);
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        await prefs.remove(key);
        return null;
      }
      final memory = MemoryEntry.fromJson(decoded);
      return memory.id.isEmpty ? null : memory;
    } on Object {
      await prefs.remove(key);
      return null;
    }
  }

  String? _safeGetString(SharedPreferences prefs, String key) {
    try {
      final value = prefs.get(key);
      return value is String ? value : null;
    } on Object {
      return null;
    }
  }

  List<String>? _safeGetStringList(SharedPreferences prefs, String key) {
    try {
      final value = prefs.get(key);
      if (value is List<String>) return List<String>.from(value);
      if (value is List) return value.whereType<String>().toList();
      return null;
    } on Object {
      return null;
    }
  }

  Set<String> _tokens(String text) {
    final cleaned = text
        .replaceAll(
            RegExp(r'[\s\n\r\t，。！？；：、“”‘’（）《》【】,.!?;:#>*_`\[\](){}/\\-]+'), ' ')
        .trim();
    final tokens = <String>{};
    for (final part in cleaned.split(' ')) {
      final value = part.trim();
      if (value.length >= 2) tokens.add(value);
      if (value.length >= 4) {
        for (var i = 0; i <= value.length - 2; i++) {
          tokens.add(value.substring(i, i + 2));
        }
      }
    }
    return tokens;
  }
}
