import '../models/ai_context_package.dart';
import '../models/ai_embedding.dart';
import '../models/ai_profile.dart';
import '../models/diary_entry.dart';
import '../models/diary_insight.dart';
import '../models/memory_entry.dart';
import '../models/stone_task.dart';
import '../repositories/ai_embedding_repository.dart';
import '../repositories/ai_profile_preference_repository.dart';
import '../repositories/diary_repository.dart';
import '../repositories/entry_summary_repository.dart';
import '../repositories/insight_repository.dart';
import '../repositories/memory_repository.dart';
import '../repositories/stone_task_repository.dart';
import '../utils/profile_display_formatter.dart';
import 'embedding_service.dart';
import 'ai_embedding_text_builder.dart';
import 'diary_background.dart';
import 'diary_recall_index.dart';
import 'profile_projection_service.dart';

class AiSearchService {
  const AiSearchService({
    AiEmbeddingRepository? embeddingRepository,
    DiaryRepository? diaryRepository,
    EntrySummaryRepository? summaryRepository,
    MemoryRepository? memoryRepository,
    InsightRepository? insightRepository,
    AiProfilePreferenceRepository? profilePreferenceRepository,
    ProfileProjectionService? profileProjectionService,
    StoneTaskRepository? stoneTaskRepository,
    EmbeddingService? embeddingService,
  })  : _embeddingRepository =
            embeddingRepository ?? const AiEmbeddingRepository(),
        _diaryRepository = diaryRepository ?? const DiaryRepository(),
        _summaryRepository =
            summaryRepository ?? const EntrySummaryRepository(),
        _memoryRepository = memoryRepository ?? const MemoryRepository(),
        _insightRepository = insightRepository ?? const InsightRepository(),
        _profilePreferenceRepository = profilePreferenceRepository ??
            const AiProfilePreferenceRepository(),
        _profileProjectionService =
            profileProjectionService ?? const ProfileProjectionService(),
        _stoneTaskRepository =
            stoneTaskRepository ?? const StoneTaskRepository(),
        _embeddingService = embeddingService ?? const EmbeddingService();

  final AiEmbeddingRepository _embeddingRepository;
  final DiaryRepository _diaryRepository;
  final EntrySummaryRepository _summaryRepository;
  final MemoryRepository _memoryRepository;
  final InsightRepository _insightRepository;
  final AiProfilePreferenceRepository _profilePreferenceRepository;
  final ProfileProjectionService _profileProjectionService;
  final StoneTaskRepository _stoneTaskRepository;
  final EmbeddingService _embeddingService;

  Future<List<AiSearchMatch>> search(String query, {int limit = 12}) async {
    return (await searchWithDiagnostics(query, limit: limit)).matches;
  }

  /// Reuses the current diary's index for historical evidence. The caller
  /// supplies eligible IDs in newest-first order for the bounded fallback.
  Future<List<AiSearchMatch>> searchDiaryEvidence({
    required DiaryEntry entry,
    required Set<String> eligibleEntryIds,
    int limit = 4,
  }) async {
    if (eligibleEntryIds.isEmpty || limit <= 0) return const [];
    final queryTokens = _diaryTokens(entry.content);
    if (queryTokens.isEmpty) return const [];
    final indexed = await _embeddingRepository.getBySource(
      sourceType: AiEmbeddingSourceType.entry,
      sourceId: entry.id,
    );
    final current = indexed != null && indexed.modelId != EmbeddingService.modelId
        ? await _summaryRepository.getSummary(entry.id)
        : null;
    final allowSemantic = current != null &&
        current.entryUpdatedAt.isAtSameMomentAs(entry.updatedAt) &&
        indexed!.textHash == _embeddingService.textHashFor(
            const AiEmbeddingTextBuilder().entryText(entry, current));
    final candidates = <AiSearchMatch>[
      if (indexed != null)
        ...await _vectorMatches(
          entry.content,
          queryTokens,
          limit: limit,
          diagnostics: _AiSearchDiagnosticsBuilder(),
          allowSemanticPassage: allowSemantic,
          indexedQuery: AiEmbeddingResult(
            modelId: indexed.modelId,
            modelVersion: indexed.modelVersion,
            dimensions: indexed.dimensions,
            vector: indexed.vector,
            textHash: indexed.textHash,
          ),
          onlyDiaryIds: eligibleEntryIds,
        ),
    ];
    final indexedIds = candidates.map((match) => match.entryId).toSet();
    // Older diaries may have no embeddings at all. Keep a separate route
    // to the originals even when vector matches already fill every slot.
    final leads = await DiaryRecallIndex.shortlist(
        _diaryRepository, eligibleEntryIds, entry.content);
    final ids = <String>{
      ...leads,
      if (indexedIds.length < limit) ...eligibleEntryIds.take(24),
    }..removeAll(indexedIds);

    for (final earlier in await _diaryRepository.getEntriesByIds(ids)) {
      final excerpt = matchingPassage(earlier.content, queryTokens,
          currentText: entry.content);
      if (excerpt == null) continue;
      final match = _matchSource(
        queryTokens: queryTokens,
        precomputedTokens: _diaryTokens(excerpt),
        source: _SearchSource(
          sourceType: 'entry', sourceId: earlier.id, entryId: earlier.id,
          title: earlier.title ?? earlier.excerpt, summary: excerpt,
          importance: 0, date: earlier.date, text: excerpt,
        ),
      );
      if (match != null) candidates.add(match);
    }
    candidates.sort((a,b) => b.score.compareTo(a.score));
    final selected = <AiSearchMatch>{};
    if (limit > 1 && eligibleEntryIds.length > 24) {
      // Preserve the most distinctive verified lead, even when many recent
      // copies of the same wording score higher on raw overlap.
      final byId = {for (final hit in candidates) hit.entryId: hit};
      final rare = leads.map((id) => byId[id]).whereType<AiSearchMatch>().firstOrNull;
      if (rare != null) selected.add(rare);
    }
    if (limit > 2) {
      selected.addAll(candidates.where((m) => m.semanticPassage != null).take(1));
    }
    // Leave room for another scene before repeated wording takes every
    // slot. Keep spare copies available for dated comparisons.
    final seen = selected.map((hit) => hit.summary).toSet();
    for (final hit in candidates) {
      if (selected.length >= limit) break;
      if (seen.add(hit.summary)) selected.add(hit);
    }
    selected.addAll(candidates.take(limit));
    return selected.take(limit).toList()..sort((a, b) => a.date!.compareTo(b.date!));
  }

  Set<String> _diaryTokens(String text) {
    final tokens = _tokens(text.toLowerCase());
    // The general tokenizer only splits runs of four or more characters.
    for (final word in tokens.where((word) => word.length == 3).toList()) {
      tokens.add(word.substring(0, 2));
      tokens.add(word.substring(1));
    }
    return tokens;
  }

  // Keep original whitespace and spelling for the final citation check.
  String? matchingPassage(String body, Set<String> queryTokens,
      {String? currentText}) {
    String? best;
    var bestScore = 0;
    String? repeated;
    var repeatedScore = 0;
    // Score only text that can reach the writer. Overlap keeps a scene
    // straddling a window boundary together, including at the end of a line.
    const width = 320;
    for (final line in body.split(RegExp(r'[\r\n]+'))) {
      final last = line.length > width ? line.length - width : 0;
      for (var offset = 0; ; offset += width ~/ 2) {
        var start = offset.clamp(0, last);
        var end = (start + width).clamp(0, line.length);
        if (start > 0 && (line.codeUnitAt(start) & 0xfc00) == 0xdc00) start++;
        if (end < line.length && (line.codeUnitAt(end) & 0xfc00) == 0xdc00) end--;
        final quote = line.substring(start, end).trim();
        final shared = _diaryTokens(quote).intersection(queryTokens);
        if (shared.length >= 2 || (shared.length == 1 && shared.first.length >= 4)) {
          final score = _keywordScore(shared, shared);
          if (score > bestScore) {
            // A verbatim copy is useful for wording comparisons only. Keep
            // it as a fallback if no other window meets the same threshold.
            if (currentText != null && currentText.contains(quote)) {
              if (score > repeatedScore) {
                repeated = quote;
                repeatedScore = score;
              }
            } else {
              best = quote;
              bestScore = score;
            }
          }
        }
        if (offset >= last) break;
      }
    }
    return best ?? repeated;
  }

  Future<AiSearchResponse> searchWithDiagnostics(
    String query, {
    int limit = 12,
  }) =>
      _rank(query, limit: limit);

  Future<List<AiSearchMatch>> searchWithinDiaries(String query,
      {required Set<String> diaryIds, int limit = 12}) async {
    if (diaryIds.isEmpty || limit <= 0) return const [];
    return (await _rank(query, limit: limit, onlyDiaryIds: diaryIds)).matches;
  }

  Future<AiSearchResponse> _rank(String query,
      {required int limit, Set<String>? onlyDiaryIds}) async {
    final queryTokens = _tokens(query);
    if (queryTokens.isEmpty) {
      return const AiSearchResponse(
        matches: [],
        diagnostics: AiSearchDiagnostics(),
      );
    }
    final diagnostics = _AiSearchDiagnosticsBuilder();
    final vectorMatches = await _vectorMatches(
      query,
      queryTokens,
      limit: limit,
      diagnostics: diagnostics,
      onlyDiaryIds: onlyDiaryIds,
    );
    final keywordMatches = await _keywordMatches(
      queryTokens,
      proximity: onlyDiaryIds == null ? null : _nearbyTerms(query),
      limit: limit,
      diagnostics: diagnostics,
      onlyDiaryIds: onlyDiaryIds,
    );
    final merged = <String, AiSearchMatch>{};
    for (final match in [...vectorMatches, ...keywordMatches]) {
      final key = onlyDiaryIds == null
          ? '${match.sourceType}:${match.sourceId}'
          : match.entryId;
      final previous = merged[key];
      if (previous == null || match.score > previous.score) {
        merged[key] = match;
      } else {
        merged[key] = _mergeReasons(previous, match);
      }
    }
    final matches = merged.values.toList()
      ..sort((a, b) {
        final byScore = b.score.compareTo(a.score);
        if (byScore != 0) return byScore;
        return a.title.compareTo(b.title);
      });
    return AiSearchResponse(
      matches: matches.take(limit).toList(growable: false),
      diagnostics: diagnostics.build(
        vectorCandidatesKept: vectorMatches.length,
        keywordCandidatesKept: keywordMatches.length,
        finalMatches: matches.length,
        returnedMatches: matches.take(limit).length,
      ),
    );
  }

  Future<List<AiSearchMatch>> _vectorMatches(
    String query,
    Set<String> queryTokens, {
    required int limit,
    required _AiSearchDiagnosticsBuilder diagnostics,
    AiEmbeddingResult? indexedQuery,
    bool allowSemanticPassage = false,
    Set<String>? onlyDiaryIds,
  }) async {
    final queryEmbedding =
        indexedQuery ?? await _embeddingService.embedForAi(query);
    final profileSources = onlyDiaryIds == null
        ? await _profileSearchSources()
        : const _ProfileSearchSources();
    final stoneSources = onlyDiaryIds == null
        ? await _stoneSearchSources()
        : const <String, StoneTask>{};
    if (onlyDiaryIds == null) {
      await _ensureProfileEmbeddings(profileSources);
      await _ensureStoneEmbeddings(stoneSources);
    }
    final memories = {
      if (onlyDiaryIds == null)
        for (final memory in await _memoryRepository.listUsableMemories()) ...{
          memory.id: memory,
          for (final id in memory.mergedMemoryIds) id: memory,
        },
    };
    final candidates = <AiSearchMatch>[];
    final candidateBudget = _vectorCandidateBudget(limit);
    AiSearchMatch? strongest;
    var bestSimilarity = 0.80;
    final stream = _embeddingRepository.scanByTypes(
      [
        AiEmbeddingSourceType.summary,
        AiEmbeddingSourceType.segment,
        AiEmbeddingSourceType.entry,
        if (onlyDiaryIds == null) ...[
          AiEmbeddingSourceType.memory,
          AiEmbeddingSourceType.profile,
          AiEmbeddingSourceType.relationship,
          AiEmbeddingSourceType.stone,
        ],
      ],
    );
    final isLocalEmbedding = _isLocalEmbedding(queryEmbedding);
    // Daily recall also searches the original text independently. Shortlist
    // vectors before opening diaries, keeping separate room for segments.
    // Interactive searches still rerank every eligible source.
    Stream<List<(AiEmbedding, double)>> scoredPages() async* {
      final pools = <AiEmbeddingSourceType, Map<String, (AiEmbedding, double)>>{};
      await for (final page in stream) {
        diagnostics.vectorPages++;
        diagnostics.vectorEmbeddingsScanned += page.length;
        final eligible = page
            .where((embedding) =>
                embedding.modelId == queryEmbedding.modelId &&
                embedding.modelVersion == queryEmbedding.modelVersion &&
                embedding.dimensions == queryEmbedding.dimensions &&
                (onlyDiaryIds == null ||
                    onlyDiaryIds.contains(embedding.entryId)))
            .toList();
        if (eligible.isEmpty) continue;
        final similarities = await scoreVectorsInBackground(queryEmbedding.vector,
            eligible.map((embedding) => embedding.vector).toList());
        final scored = [
          for (var i = 0; i < eligible.length; i++)
            if (similarities[i] >= (isLocalEmbedding ? 0.22 : 0.18))
              (eligible[i], similarities[i]),
        ];
        if (indexedQuery == null) {
          yield scored;
          continue;
        }
        for (final hit in scored) {
          final pool = pools.putIfAbsent(hit.$1.sourceType, () => {});
          final id = hit.$1.entryId;
          if (hit.$2 > (pool[id]?.$2 ?? -1)) pool[id] = hit;
        }
        for (final pool in pools.values) {
          if (pool.length <= candidateBudget) continue;
          final sorted = pool.values.toList()..sort((a, b) => b.$2.compareTo(a.$2));
          for (final hit in sorted.skip(candidateBudget)) {
            pool.remove(hit.$1.entryId);
          }
        }
      }
      for (final pool in pools.values) {
        yield pool.values.toList();
      }
    }

    final excerpts = <String, String?>{};
    await for (final page in scoredPages()) {
      for (final (embedding, similarity) in page) {
        final source = await _sourceForEmbedding(
          embedding,
          memories: memories,
          profileSources: profileSources,
          stoneSources: stoneSources,
          requireCurrentDiarySource: onlyDiaryIds != null,
          checkSegment: allowSemanticPassage && similarity >= bestSimilarity,
        );
        if (source == null) continue;
        // The display token list is truncated. Select the original passage
        // with the whole query before a result can occupy a daily slot.
        final excerpt = indexedQuery == null ? null : excerpts.putIfAbsent(
          source.entryId,
          () => matchingPassage(source.original, queryTokens, currentText: query),
        );
        if (indexedQuery != null && excerpt == null && source.verifiedSegment == null) {
          continue;
        }
        final tokenized =
            await tokenizeInBackground([source.text, _searchableText(source)]);
        final sourceTokens = tokenized[0].toSet();
        final keywordScore = _keywordScore(queryTokens, sourceTokens);
        final structuredScore = _structuredScore(queryTokens, source);
        final minSimilarity = isLocalEmbedding
            ? (keywordScore > 0 || structuredScore > 0 ? 0.22 : 0.34)
            : 0.18;
        if (similarity < minSimilarity) continue;
        if (isLocalEmbedding && keywordScore == 0 && structuredScore == 0) {
          continue;
        }
        final importanceBonus = _importanceBonus(source.importance);
        final recencyBonus = _recencyBonus(source.date);
        final lifecycleScore = _memoryLifecycleScore(source);
        final score = (similarity * 12).round() +
            keywordScore +
            structuredScore +
            importanceBonus +
            recencyBonus +
            lifecycleScore;
        // Keep one alternative to term overlap. Plain hashing vectors and
        // summaries are never sufficient to nominate an original passage.
        final passage = source.verifiedSegment;
        final semanticOnly = passage != null && excerpt == null;
        final match = AiSearchMatch(
          semanticPassage: semanticOnly ? passage : null,
          sourceType: source.sourceType,
          sourceId: source.sourceId,
          entryId: source.entryId,
          title: source.title,
          summary: excerpt ?? passage ?? (onlyDiaryIds == null
              ? source.summary
              : _historicalExcerpt(
                  source.sourceType == 'segment' ? source.summary : source.text,
                  queryTokens,
                )),
          date: source.date,
          score: score,
          reasons: [
            '向量相似度 ${similarity.toStringAsFixed(2)}',
            if (keywordScore > 0) '关键词校准 +$keywordScore',
            ..._structuredReasons(queryTokens, source),
            if (importanceBonus > 0)
              '摘要重要度 ${source.importance.toStringAsFixed(2)}',
            if (recencyBonus > 0) '近期记录校准 +$recencyBonus',
            ..._memoryLifecycleReasons(source),
          ],
          matchedTokens: _matchedTokens(queryTokens, tokenized[1].toSet()),
          rerankSignals: _signals(
            semantic: similarity,
            keyword: keywordScore,
            structured: _structuredSignals(queryTokens, source),
            importance: importanceBonus,
            recency: recencyBonus,
            lifecycle: _memoryLifecycleSignals(source),
          ),
        );
        if (semanticOnly) {
          strongest = match;
          bestSimilarity = similarity;
          continue;
        }
        if (onlyDiaryIds == null) {
          candidates.add(match);
        } else {
          final existing =
              candidates.indexWhere((item) => item.entryId == match.entryId);
          if (existing < 0) {
            candidates.add(match);
          } else if (match.score > candidates[existing].score) {
            candidates[existing] = match;
          }
        }
      }
      diagnostics.vectorCandidatesTrimmed +=
          _trimVectorCandidates(candidates, candidateBudget);
    }
    diagnostics.vectorCandidatesTrimmed +=
        _trimVectorCandidates(candidates, candidateBudget);
    if (strongest case final lead?) {
      candidates.removeWhere((m) => m.entryId == lead.entryId);
      candidates.add(lead);
    }
    return candidates;
  }

  String _historicalExcerpt(String text, Set<String> queryTokens) {
    final normalized = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    const width = 320;
    if (normalized.length <= width) return normalized;
    final words = queryTokens.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    var center = 0;
    for (final word in words) {
      final offset = normalized.indexOf(word);
      if (offset < 0) continue;
      center = offset;
      break;
    }
    final start = (center - 64).clamp(0, normalized.length - width);
    final end = start + width;
    return '${start == 0 ? '' : '…'}${normalized.substring(start, end)}${end == normalized.length ? '' : '…'}';
  }

  // In a scoped lookup a short query can omit the middle of a compound,
  // or put a verb before an object which came first in the diary. Keep
  // just one extra lead, and give the reader the actual continuous text.
  RegExp? _nearbyTerms(String query) {
    final pair = RegExp(r'^[一-鿿]{2}$');
    final terms = query.split(RegExp(r'[\s、，,]+'))
        .where(pair.hasMatch).toSet().take(8);
    if (terms.length < 2) return null;
    final alternatives = <String>[];
    for (final term in terms) {
      final a = term[0], b = term[1];
      alternatives.add('($term|($a[一-鿿]{1,2}$b|$b[一-鿿]{0,2}$a))');
    }
    return RegExp(alternatives.join('|'));
  }

  String? _nearbyExcerpt(String text, RegExp pattern) {
    final recent = <int, ({int start, bool exact})>{};
    final boundary = RegExp(r'[。！？；.!?;\r\n]');
    for (final match in pattern.allMatches(text)) {
      var index = 1;
      while (match.group(index) == null) { index += 2; }
      final exact = match.group(index + 1) == null;
      for (final other in recent.entries) {
        if (other.key == index || (exact && other.value.exact) ||
            match.end - other.value.start > 48) continue;
        final span = text.substring(other.value.start, match.end);
        if (!span.contains(boundary)) return span;
      }
      recent[index] = (start:match.start, exact:exact);
    }
    return null;
  }

  Future<List<AiSearchMatch>> _keywordMatches(
    Set<String> queryTokens, {
    RegExp? proximity,
    required int limit,
    required _AiSearchDiagnosticsBuilder diagnostics,
    Set<String>? onlyDiaryIds,
  }) async {
    final matches = <AiSearchMatch>[];
    AiSearchMatch? nearby;
    final candidateBudget = _keywordCandidateBudget(limit);
    final sources = <_SearchSource>[];
    // The tokenizer emits whole runs and bigrams. Check longer query
    // phrases against the diary itself, including text omitted by a summary.
    final phrases = onlyDiaryIds == null ? const <String>[] :
        queryTokens.where((term) => term.length > 2).toList();
    final literalHits = <String, List<String>>{};
    Future<void> flushSources() async {
      if (sources.isEmpty) return;
      final tokens =
          await tokenizeInBackground(sources.map(_searchableText).toList());
      for (final (index, source) in sources.indexed) {
        final match = _matchSource(
            queryTokens: queryTokens,
            source: source,
            precomputedTokens: {
              ...tokens[index],
              if (source.sourceType != 'segment') ...?literalHits[source.entryId],
            });
        if (match != null) matches.add(match);
      }
      sources.clear();
      literalHits.clear();
    }

    await for (final page
        in _diaryRepository.scanEntries(entryIds: onlyDiaryIds)) {
      diagnostics.keywordPages++;
      diagnostics.keywordEntriesScanned += page.length;
      for (final entry in page) {
        if (phrases.isNotEmpty) {
          final body = entry.content.toLowerCase();
          literalHits[entry.id] = phrases.where(body.contains).toList();
        }
        if (proximity != null) {
          final span = _nearbyExcerpt(entry.content, proximity);
          if (span != null && (nearby == null || span.length < nearby.summary.length)) {
            nearby = AiSearchMatch(
              sourceType: 'entry', sourceId: entry.id, entryId: entry.id,
              title: entry.title ?? entry.excerpt, summary: span, date: entry.date,
              score: 3, reasons: const ['同句中有两处近似表达，需核对原文'],
              matchedTokens: [span], rerankSignals: const {'proximity': 3},
            );
          }
        }
        final stored = await _summaryRepository.getSummary(entry.id);
        final summary = onlyDiaryIds == null ||
                stored?.entryUpdatedAt.isAtSameMomentAs(entry.updatedAt) == true
            ? stored
            : null;
        if (summary != null) {
          final text = [
            summary.title,
            summary.brief,
            ...summary.keyPoints,
            ...summary.topics,
            ...summary.people,
            ...summary.places,
            summary.emotion,
            ...summary.importantQuotes,
          ].join(' ');
          sources.add(_SearchSource(
            sourceType: 'entry_summary',
            sourceId: entry.id,
            entryId: entry.id,
            title: entry.title ?? summary.brief,
            summary: summary.brief,
            importance: summary.importance,
            date: entry.date,
            topics: summary.topics,
            people: summary.people,
            emotion: summary.emotion,
            text: text,
          ));
        } else {
          sources.add(_SearchSource(
            sourceType: 'entry',
            sourceId: entry.id,
            entryId: entry.id,
            title: entry.title ?? entry.excerpt,
            summary: entry.excerpt,
            importance: 0,
            date: entry.date,
            text: entry.bodyPreview,
          ));
        }
        if (sources.length >= 32) await flushSources();

        if (onlyDiaryIds != null && summary == null) continue;
        final segments = await _summaryRepository.listSegments(entry.id);
        for (final segment in segments) {
          sources.add(_SearchSource(
            sourceType: 'segment',
            sourceId: segment.id,
            entryId: entry.id,
            title: segment.summary,
            summary: segment.text,
            importance: 0,
            date: entry.date,
            topics: segment.topics,
            people: segment.people,
            text: [
              segment.summary,
              segment.text,
              ...segment.topics,
              ...segment.people,
            ].join(' '),
          ));
          if (sources.length >= 32) await flushSources();
        }
      }
      await flushSources();
      diagnostics.keywordCandidatesTrimmed +=
          _trimCandidates(matches, candidateBudget);
    }
    if (nearby != null) matches.add(nearby);
    if (onlyDiaryIds == null) {
      for (final memory in await _memoryRepository.listUsableMemories()) {
        final source = _sourceForMemory(memory);
        if (source == null) continue;
        final match = _matchSource(queryTokens: queryTokens, source: source);
        if (match != null) matches.add(match);
      }
      matches.addAll(await _profileMatches(queryTokens));
      matches.addAll(await _stoneMatches(queryTokens));
    }
    diagnostics.keywordCandidatesTrimmed +=
        _trimCandidates(matches, candidateBudget);
    return matches;
  }

  Future<List<AiSearchMatch>> _profileMatches(Set<String> queryTokens) async {
    final profileSources = await _profileSearchSources();
    final matches = <AiSearchMatch>[];
    for (final fact in profileSources.profileFacts.values) {
      final match = _profileFactMatch(queryTokens, fact);
      if (match != null) matches.add(match);
    }
    for (final profile in profileSources.relationshipProfiles.values) {
      final match = _relationshipMatch(queryTokens, profile);
      if (match != null) matches.add(match);
    }
    return matches;
  }

  Future<_ProfileSearchSources> _profileSearchSources() async {
    final projection = _profileProjectionService
        .build(await _insightRepository.listInsights());
    final relationshipProfiles =
        await _profilePreferenceRepository.applyToRelationshipProfiles(
      projection.relationshipProfiles,
    );
    return _ProfileSearchSources(
      profileFacts: const {},
      relationshipProfiles: {
        for (final profile in relationshipProfiles) profile.personName: profile,
      },
    );
  }

  Future<void> _ensureProfileEmbeddings(
    _ProfileSearchSources profileSources,
  ) async {
    await _deleteObsoleteDerivedEmbeddings(
      sourceType: AiEmbeddingSourceType.profile,
      validSourceIds: profileSources.profileFacts.keys,
    );
    await _deleteObsoleteDerivedEmbeddings(
      sourceType: AiEmbeddingSourceType.relationship,
      validSourceIds: profileSources.relationshipProfiles.keys,
    );
    for (final fact in profileSources.profileFacts.values) {
      await _saveDerivedEmbedding(
        sourceType: AiEmbeddingSourceType.profile,
        sourceId: fact.id,
        entryId: _firstEvidenceEntryId(fact.evidence),
        text: _profileFactText(fact),
      );
    }
    for (final profile in profileSources.relationshipProfiles.values) {
      await _saveDerivedEmbedding(
        sourceType: AiEmbeddingSourceType.relationship,
        sourceId: profile.personName,
        entryId: _firstEvidenceEntryId(profile.evidence),
        text: _relationshipText(profile),
      );
    }
  }

  Future<Map<String, StoneTask>> _stoneSearchSources() async {
    return {
      for (final task in await _stoneTaskRepository.listTasks()) task.id: task,
    };
  }

  Future<void> _ensureStoneEmbeddings(Map<String, StoneTask> tasks) async {
    await _deleteObsoleteDerivedEmbeddings(
      sourceType: AiEmbeddingSourceType.stone,
      validSourceIds: tasks.keys,
    );
    for (final task in tasks.values) {
      await _saveDerivedEmbedding(
        sourceType: AiEmbeddingSourceType.stone,
        sourceId: task.id,
        entryId: task.sourceEntryId,
        text: _stoneTaskText(task),
      );
    }
  }

  Future<void> _deleteObsoleteDerivedEmbeddings({
    required AiEmbeddingSourceType sourceType,
    required Iterable<String> validSourceIds,
  }) async {
    final valid = validSourceIds.toSet();
    final existing = await _embeddingRepository.listByType(sourceType);
    for (final embedding in existing) {
      if (valid.contains(embedding.sourceId)) continue;
      await _embeddingRepository.deleteBySource(
        sourceType: sourceType,
        sourceId: embedding.sourceId,
      );
    }
  }

  Future<void> _saveDerivedEmbedding({
    required AiEmbeddingSourceType sourceType,
    required String sourceId,
    required String entryId,
    required String text,
  }) async {
    final result = await _embeddingService.embedForAi(text);
    final existing = await _embeddingRepository.getBySource(
      sourceType: sourceType,
      sourceId: sourceId,
    );
    if (existing?.textHash == result.textHash &&
        existing?.modelId == result.modelId &&
        existing?.modelVersion == result.modelVersion) {
      return;
    }
    await _embeddingRepository.saveEmbedding(AiEmbedding(
      id: '${sourceType.name}:$sourceId',
      sourceType: sourceType,
      sourceId: sourceId,
      entryId: entryId.isEmpty ? sourceId : entryId,
      modelId: result.modelId,
      modelVersion: result.modelVersion,
      dimensions: result.dimensions,
      vector: result.vector,
      generatedAt: DateTime.now(),
      textHash: result.textHash,
    ));
  }

  AiSearchMatch? _profileFactMatch(
    Set<String> queryTokens,
    ProfileFact fact,
  ) {
    final text = [
      fact.field,
      fact.value,
      fact.status.name,
      for (final evidence in fact.evidence) ...[
        evidence.summary ?? '',
        evidence.quote ?? '',
        evidence.relevance ?? '',
      ],
    ].join(' ');
    final sourceTokens = _tokens(text);
    final matchedTokens = _matchedTokens(queryTokens, sourceTokens);
    if (matchedTokens.isEmpty) return null;
    final score = _keywordScore(queryTokens, sourceTokens) +
        _profileStatusScore(fact.status) +
        (fact.confidence * 4).round() +
        fact.evidenceCount.clamp(0, 3).toInt() +
        (fact.userConfirmed ? 3 : 0) +
        _recencyBonus(fact.lastSeenAt);
    return AiSearchMatch(
      sourceType: 'profile',
      sourceId: fact.id,
      entryId: _firstEvidenceEntryId(fact.evidence),
      title: fact.value,
      summary: fact.value,
      score: score,
      reasons: [
        '画像匹配：${matchedTokens.take(6).join('、')}',
        '${fact.evidenceCount} 条证据',
        '${fact.distinctDays} 天',
        '置信度 ${fact.confidence.toStringAsFixed(2)}',
        if (fact.userConfirmed) '用户确认',
      ],
      matchedTokens: matchedTokens.take(12).toList(),
      rerankSignals: {
        'keyword': _keywordScore(queryTokens, sourceTokens).toDouble(),
        'status': _profileStatusScore(fact.status).toDouble(),
        'confidence': fact.confidence,
        'evidence': fact.evidenceCount.clamp(0, 3).toDouble(),
        if (fact.userConfirmed) 'userConfirmed': 1,
        if (_recencyBonus(fact.lastSeenAt) > 0)
          'time': _recencyBonus(fact.lastSeenAt).toDouble(),
      },
    );
  }

  AiSearchMatch? _relationshipMatch(
    Set<String> queryTokens,
    RelationshipProfile profile,
  ) {
    final text = [
      profile.personName,
      ...profile.names,
      profile.relationship ?? '',
      ...profile.emotions,
      ...profile.patterns,
      for (final interaction in profile.recentInteractions)
        '${interaction.summary} ${interaction.emotion ?? ''}',
      for (final evidence in profile.evidence) ...[
        evidence.summary ?? '',
        evidence.quote ?? '',
        evidence.relevance ?? '',
      ],
    ].join(' ');
    final sourceTokens = _tokens(text);
    final matchedTokens = _matchedTokens(queryTokens, sourceTokens);
    if (matchedTokens.isEmpty) return null;
    final score = _keywordScore(queryTokens, sourceTokens) +
        _profileStatusScore(profile.status) +
        (profile.confidence * 4).round() +
        profile.interactionCount.clamp(0, 4).toInt() +
        (profile.userConfirmed ? 3 : 0) +
        _recencyBonus(profile.lastInteractionAt);
    return AiSearchMatch(
      sourceType: 'relationship',
      sourceId: profile.personName,
      entryId: _firstEvidenceEntryId(profile.evidence),
      title: profile.personName,
      summary: [
        if (profile.relationship?.isNotEmpty ?? false) profile.relationship,
        ...profile.patterns.take(2),
        ...profile.emotions.take(2),
      ].whereType<String>().join('；'),
      score: score,
      reasons: [
        '关系匹配：${matchedTokens.take(6).join('、')}',
        '${profile.interactionCount} 次互动',
        '${profile.distinctDays} 天',
        '置信度 ${profile.confidence.toStringAsFixed(2)}',
        if (profile.userConfirmed) '用户确认',
      ],
      matchedTokens: matchedTokens.take(12).toList(),
      rerankSignals: {
        'keyword': _keywordScore(queryTokens, sourceTokens).toDouble(),
        'status': _profileStatusScore(profile.status).toDouble(),
        'confidence': profile.confidence,
        'evidence': profile.interactionCount.clamp(0, 4).toDouble(),
        if (profile.userConfirmed) 'userConfirmed': 1,
        if (_recencyBonus(profile.lastInteractionAt) > 0)
          'time': _recencyBonus(profile.lastInteractionAt).toDouble(),
      },
    );
  }

  Future<List<AiSearchMatch>> _stoneMatches(Set<String> queryTokens) async {
    final matches = <AiSearchMatch>[];
    for (final task in (await _stoneSearchSources()).values) {
      final source = _sourceForStoneTask(task);
      if (source == null) continue;
      final match = _matchSource(queryTokens: queryTokens, source: source);
      if (match != null) matches.add(match);
    }
    return matches;
  }

  Future<_SearchSource?> _sourceForEmbedding(
    AiEmbedding embedding, {
    Map<String, MemoryEntry> memories = const {},
    _ProfileSearchSources profileSources = const _ProfileSearchSources(),
    Map<String, StoneTask> stoneSources = const {},
    bool requireCurrentDiarySource = false,
    bool checkSegment = false,
  }) async {
    if (embedding.sourceType == AiEmbeddingSourceType.memory) {
      return _sourceForMemory(memories[embedding.sourceId]);
    }
    if (embedding.sourceType == AiEmbeddingSourceType.profile) {
      return _sourceForProfileFact(
        profileSources.profileFacts[embedding.sourceId],
      );
    }
    if (embedding.sourceType == AiEmbeddingSourceType.relationship) {
      return _sourceForRelationship(
        profileSources.relationshipProfiles[embedding.sourceId],
      );
    }
    if (embedding.sourceType == AiEmbeddingSourceType.stone) {
      return _sourceForStoneTask(stoneSources[embedding.sourceId]);
    }
    final entry = await _diaryRepository.getEntryById(embedding.entryId);
    if (entry == null) return null;
    switch (embedding.sourceType) {
      case AiEmbeddingSourceType.summary:
        final summary = await _summaryRepository.getSummary(embedding.entryId);
        if (summary == null ||
            (requireCurrentDiarySource &&
                !summary.entryUpdatedAt.isAtSameMomentAs(entry.updatedAt)))
          return null;
        return _SearchSource(
          original: entry.content,
          sourceType: 'entry_summary',
          sourceId: embedding.sourceId,
          entryId: embedding.entryId,
          title: entry.title ?? summary.brief,
          summary: summary.brief,
          importance: summary.importance,
          date: entry.date,
          topics: summary.topics,
          people: summary.people,
          emotion: summary.emotion,
          text: [
            summary.title,
            summary.brief,
            ...summary.keyPoints,
            ...summary.topics,
            summary.emotion,
            ...summary.importantQuotes,
          ].join(' '),
        );
      case AiEmbeddingSourceType.segment:
        final segments = await _summaryRepository.listSegments(
          embedding.entryId,
        );
        final segment =
            segments.where((item) => item.id == embedding.sourceId).firstOrNull;
        if (segment == null ||
            (requireCurrentDiarySource &&
                segment.createdAt.isBefore(entry.updatedAt))) return null;
        final verified = checkSegment && segment.text.trim().isNotEmpty &&
            segment.text.length <= 320 && entry.content.contains(segment.text) &&
            embedding.textHash == _embeddingService.textHashFor(
                const AiEmbeddingTextBuilder().segmentText(segment));
        return _SearchSource(
          original: entry.content,
          verifiedSegment: verified ? segment.text : null,
          sourceType: 'segment',
          sourceId: segment.id,
          entryId: embedding.entryId,
          title: segment.summary,
          summary: segment.text,
          importance: 0,
          date: entry.date,
          topics: segment.topics,
          people: segment.people,
          text: [
            segment.summary,
            segment.text,
            ...segment.topics,
            ...segment.people,
          ].join(' '),
        );
      case AiEmbeddingSourceType.entry:
        return _SearchSource(
          original: entry.content,
          sourceType: 'entry',
          sourceId: embedding.sourceId,
          entryId: embedding.entryId,
          title: entry.title ?? entry.excerpt,
          summary: entry.excerpt,
          importance: 0,
          date: entry.date,
          text: entry.bodyPreview,
        );
      case AiEmbeddingSourceType.memory:
        return null;
      case AiEmbeddingSourceType.profile:
        return null;
      case AiEmbeddingSourceType.relationship:
        return null;
      case AiEmbeddingSourceType.stone:
        return null;
    }
  }

  _SearchSource? _sourceForProfileFact(ProfileFact? fact) {
    if (fact == null) return null;
    return _SearchSource(
      sourceType: 'profile',
      sourceId: fact.id,
      entryId: _firstEvidenceEntryId(fact.evidence),
      title: fact.value,
      summary: fact.value,
      importance: fact.confidence,
      date: fact.lastSeenAt,
      topics: [profileFieldLabel(fact.field), fact.field, fact.status.name],
      confidence: fact.confidence,
      referenceCount: fact.evidenceCount,
      text: _profileFactText(fact),
    );
  }

  _SearchSource? _sourceForRelationship(RelationshipProfile? profile) {
    if (profile == null) return null;
    return _SearchSource(
      sourceType: 'relationship',
      sourceId: profile.personName,
      entryId: _firstEvidenceEntryId(profile.evidence),
      title: profile.personName,
      summary: [
        if (profile.relationship?.isNotEmpty ?? false) profile.relationship,
        ...profile.patterns.take(2),
        ...profile.emotions.take(2),
      ].whereType<String>().join('；'),
      importance: profile.confidence,
      date: profile.lastInteractionAt,
      topics: [
        if (profile.relationship?.isNotEmpty ?? false) profile.relationship!,
        ...profile.patterns,
        profile.status.name,
      ],
      people: [profile.personName, ...profile.names],
      emotion: profile.emotions.join(' '),
      confidence: profile.confidence,
      referenceCount: profile.interactionCount,
      text: _relationshipText(profile),
    );
  }

  _SearchSource? _sourceForStoneTask(StoneTask? task) {
    if (task == null) return null;
    return _SearchSource(
      sourceType: 'stone',
      sourceId: task.id,
      entryId: task.sourceEntryId,
      title: task.title,
      summary: [
        task.description,
        if (task.checkIns.isNotEmpty) '最近进展：${task.checkIns.first.note}',
      ].where((item) => item.trim().isNotEmpty).join('；'),
      importance: task.status == StoneTaskStatus.active ? 0.72 : 0.48,
      date: task.updatedAt,
      topics: [
        ...task.tags,
        task.status.name,
      ],
      text: _stoneTaskText(task),
    );
  }

  _SearchSource? _sourceForMemory(MemoryEntry? memory) {
    if (memory == null) return null;
    return _SearchSource(
      sourceType: 'memory',
      sourceId: memory.id,
      entryId: memory.sourceEntryId,
      title: memory.title,
      summary: memory.summary,
      importance: memory.importance,
      date: memory.date,
      topics: memory.tags,
      people: memory.people,
      emotion: memory.emotion,
      confidence: memory.confidence,
      userImportant: memory.userImportant,
      decay: memory.decay,
      archived: memory.archived,
      text: [
        memory.summary,
        ...memory.keywords,
        ...memory.tags,
        ...memory.people,
        memory.emotion,
      ].join(' '),
    );
  }

  AiSearchMatch? _matchSource({
    required Set<String> queryTokens,
    required _SearchSource source,
    Set<String>? precomputedTokens,
  }) {
    final sourceTokens = precomputedTokens ?? _tokens(_searchableText(source));
    final matchedTokens = _matchedTokens(queryTokens, sourceTokens);
    if (matchedTokens.isEmpty) return null;
    final importanceBonus = _importanceBonus(source.importance);
    final structuredScore = _structuredScore(queryTokens, source);
    final recencyBonus = _recencyBonus(source.date);
    final lifecycleScore = _memoryLifecycleScore(source);
    final score = _keywordScore(queryTokens, sourceTokens) +
        structuredScore +
        importanceBonus +
        recencyBonus +
        lifecycleScore;
    return AiSearchMatch(
      sourceType: source.sourceType,
      sourceId: source.sourceId,
      entryId: source.entryId,
      title: source.title,
      summary: source.summary,
      date: source.date,
      score: score,
      reasons: [
        '关键词重合：${matchedTokens.take(6).join('、')}',
        ..._structuredReasons(queryTokens, source),
        if (importanceBonus > 0)
          '${source.sourceType == 'memory' ? '记忆重要度' : '摘要重要度'} ${source.importance.toStringAsFixed(2)}',
        if (recencyBonus > 0) '近期记录校准 +$recencyBonus',
        ..._memoryLifecycleReasons(source),
      ],
      matchedTokens: matchedTokens.take(12).toList(),
      rerankSignals: _signals(
        keyword: _keywordScore(queryTokens, sourceTokens),
        structured: _structuredSignals(queryTokens, source),
        importance: importanceBonus,
        recency: recencyBonus,
        lifecycle: _memoryLifecycleSignals(source),
      ),
    );
  }

  AiSearchMatch _mergeReasons(AiSearchMatch first, AiSearchMatch second) {
    return AiSearchMatch(
      sourceType: first.sourceType,
      sourceId: first.sourceId,
      entryId: first.entryId,
      title: first.title,
      summary: first.summary,
      date: first.date,
      score: first.score,
      reasons: {...first.reasons, ...second.reasons}.toList(),
      matchedTokens: {...first.matchedTokens, ...second.matchedTokens}.toList(),
      rerankSignals: _mergeSignals(first.rerankSignals, second.rerankSignals),
    );
  }

  int _vectorCandidateBudget(int limit) {
    var budget = limit * 8;
    if (budget < 48) budget = 48;
    if (budget > 160) budget = 160;
    return budget;
  }

  int _keywordCandidateBudget(int limit) {
    var budget = limit * 10;
    if (budget < 60) budget = 60;
    if (budget > 180) budget = 180;
    return budget;
  }

  int _trimVectorCandidates(List<AiSearchMatch> candidates, int budget) {
    return _trimCandidates(candidates, budget);
  }

  int _trimCandidates(List<AiSearchMatch> candidates, int budget) {
    if (candidates.length <= budget) return 0;
    final removed = candidates.length - budget;
    candidates.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      return a.title.compareTo(b.title);
    });
    candidates.removeRange(budget, candidates.length);
    return removed;
  }

  int _keywordScore(Set<String> queryTokens, Set<String> sourceTokens) {
    var score = 0;
    for (final token in queryTokens) {
      if (!sourceTokens.contains(token)) continue;
      score += token.length >= 4 ? 3 : 2;
    }
    return score;
  }

  int _importanceBonus(double importance) {
    if (importance >= 0.75) return 2;
    if (importance >= 0.6) return 1;
    return 0;
  }

  int _profileStatusScore(ProfileFactStatus status) {
    switch (status) {
      case ProfileFactStatus.stable:
        return 6;
      case ProfileFactStatus.emerging:
        return 4;
      case ProfileFactStatus.weak:
        return 2;
    }
  }

  int _memoryLifecycleScore(_SearchSource source) {
    if (source.sourceType != 'memory') return 0;
    final confidenceBonus = source.confidence >= 0.8
        ? 2
        : source.confidence >= 0.55
            ? 1
            : 0;
    final referenceBonus = source.referenceCount.clamp(0, 2).toInt();
    final decayPenalty = (source.decay * 3).round();
    final archivedPenalty = source.archived ? 4 : 0;
    final confidencePenalty = source.confidence < 0.2 ? 2 : 0;
    return confidenceBonus +
        referenceBonus -
        decayPenalty -
        archivedPenalty -
        confidencePenalty +
        (source.userImportant ? 3 : 0);
  }

  List<String> _memoryLifecycleReasons(_SearchSource source) {
    if (source.sourceType != 'memory') return const [];
    return [
      if (source.confidence >= 0.55)
        '记忆置信度 ${source.confidence.toStringAsFixed(2)}',
      if (source.referenceCount > 0)
        '历史引用 ${source.referenceCount.clamp(0, 2).toInt()}',
      if ((source.decay * 3).round() > 0) '记忆衰减 -${(source.decay * 3).round()}',
      if (source.archived) '已归档记忆',
      if (source.userImportant) '用户标为重要',
      if (source.confidence < 0.2) '低置信记忆',
    ];
  }

  Map<String, double> _memoryLifecycleSignals(_SearchSource source) {
    if (source.sourceType != 'memory') return const {};
    final decayPenalty = (source.decay * 3).round();
    return {
      'confidence': source.confidence,
      if (source.referenceCount > 0)
        'reference': source.referenceCount.clamp(0, 2).toDouble(),
      if (decayPenalty > 0) 'decay': -decayPenalty.toDouble(),
      if (source.archived) 'archived': -1,
      if (source.userImportant) 'userImportant': 3,
      if (source.confidence < 0.2) 'lowConfidence': -1,
    };
  }

  int _structuredScore(Set<String> queryTokens, _SearchSource source) {
    return _structuredSignals(queryTokens, source)
        .values
        .fold<int>(0, (total, value) => total + value.round());
  }

  Map<String, double> _structuredSignals(
    Set<String> queryTokens,
    _SearchSource source,
  ) {
    return {
      if (_matchedTokens(queryTokens, _tokens(source.people.join(' ')))
          .isNotEmpty)
        'people': 3,
      if (_matchedTokens(queryTokens, _tokens(source.topics.join(' ')))
          .isNotEmpty)
        'topic': 2,
      if (_matchedTokens(queryTokens, _tokens(source.emotion)).isNotEmpty)
        'emotion': 1,
    };
  }

  List<String> _structuredReasons(
    Set<String> queryTokens,
    _SearchSource source,
  ) {
    final people =
        _matchedTokens(queryTokens, _tokens(source.people.join(' ')));
    final topics =
        _matchedTokens(queryTokens, _tokens(source.topics.join(' ')));
    final emotions = _matchedTokens(queryTokens, _tokens(source.emotion));
    return [
      if (people.isNotEmpty) '人物匹配：${people.take(3).join('、')}',
      if (topics.isNotEmpty) '主题匹配：${topics.take(3).join('、')}',
      if (emotions.isNotEmpty) '情绪匹配：${emotions.take(3).join('、')}',
    ];
  }

  int _recencyBonus(DateTime date) {
    final age = DateTime.now().difference(date).inDays;
    if (age < 0) return 0;
    if (age <= 30) return 2;
    if (age <= 180) return 1;
    return 0;
  }

  Map<String, double> _signals({
    double? semantic,
    int keyword = 0,
    Map<String, double> structured = const {},
    int importance = 0,
    int recency = 0,
    Map<String, double> lifecycle = const {},
  }) {
    return {
      if (semantic != null) 'semantic': semantic,
      if (keyword > 0) 'keyword': keyword.toDouble(),
      ...structured,
      if (importance > 0) 'importance': importance.toDouble(),
      if (recency > 0) 'time': recency.toDouble(),
      ...lifecycle,
    };
  }

  Map<String, double> _mergeSignals(
    Map<String, double> first,
    Map<String, double> second,
  ) {
    return {
      ...first,
      for (final entry in second.entries)
        entry.key: entry.value > (first[entry.key] ?? 0)
            ? entry.value
            : first[entry.key]!,
    };
  }

  List<String> _matchedTokens(
    Set<String> queryTokens,
    Set<String> sourceTokens,
  ) {
    return queryTokens.where(sourceTokens.contains).take(12).toList();
  }

  bool _isLocalEmbedding(AiEmbeddingResult embedding) {
    return embedding.modelId == EmbeddingService.modelId &&
        embedding.modelVersion == EmbeddingService.modelVersion;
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

  String _searchableText(_SearchSource source) {
    return [
      source.text,
      ...source.topics,
      ...source.people,
      source.emotion,
    ].join(' ');
  }

  String _profileFactText(ProfileFact fact) {
    return [
      fact.field,
      fact.value,
      fact.status.name,
      for (final evidence in fact.evidence) ...[
        evidence.summary ?? '',
        evidence.quote ?? '',
        evidence.relevance ?? '',
      ],
    ].join(' ');
  }

  String _relationshipText(RelationshipProfile profile) {
    return [
      profile.personName,
      ...profile.names,
      profile.relationship ?? '',
      ...profile.emotions,
      ...profile.patterns,
      for (final interaction in profile.recentInteractions)
        '${interaction.summary} ${interaction.emotion ?? ''}',
      for (final evidence in profile.evidence) ...[
        evidence.summary ?? '',
        evidence.quote ?? '',
        evidence.relevance ?? '',
      ],
    ].join(' ');
  }

  String _stoneTaskText(StoneTask task) {
    return [
      task.title,
      task.description,
      task.status.name,
      ...task.tags,
      for (final checkIn in task.checkIns) checkIn.note,
    ].join(' ');
  }

  String _firstEvidenceEntryId(List<InsightEvidence> evidence) {
    for (final item in evidence) {
      final id = item.id.trim();
      if (id.isEmpty) continue;
      return id.split('#').first;
    }
    return '';
  }
}

class _SearchSource {
  final String original;
  final String? verifiedSegment;
  const _SearchSource({
    this.original = '',
    this.verifiedSegment,
    required this.sourceType,
    required this.sourceId,
    required this.entryId,
    required this.title,
    required this.summary,
    required this.importance,
    required this.date,
    this.topics = const [],
    this.people = const [],
    this.emotion = '',
    this.confidence = 1,
    this.referenceCount = 0,
    this.decay = 0,
    this.archived = false,
    this.userImportant = false,
    required this.text,
  });

  final String sourceType;
  final String sourceId;
  final String entryId;
  final String title;
  final String summary;
  final double importance;
  final DateTime date;
  final List<String> topics;
  final List<String> people;
  final String emotion;
  final double confidence;
  final int referenceCount;
  final double decay;
  final bool archived;
  final bool userImportant;
  final String text;
}

class _ProfileSearchSources {
  const _ProfileSearchSources({
    this.profileFacts = const {},
    this.relationshipProfiles = const {},
  });

  final Map<String, ProfileFact> profileFacts;
  final Map<String, RelationshipProfile> relationshipProfiles;
}

class AiSearchResponse {
  const AiSearchResponse({
    required this.matches,
    required this.diagnostics,
  });

  final List<AiSearchMatch> matches;
  final AiSearchDiagnostics diagnostics;
}

class AiSearchDiagnostics {
  const AiSearchDiagnostics({
    this.vectorPages = 0,
    this.vectorEmbeddingsScanned = 0,
    this.vectorCandidatesKept = 0,
    this.vectorCandidatesTrimmed = 0,
    this.keywordPages = 0,
    this.keywordEntriesScanned = 0,
    this.keywordCandidatesKept = 0,
    this.keywordCandidatesTrimmed = 0,
    this.finalMatches = 0,
    this.returnedMatches = 0,
  });

  final int vectorPages;
  final int vectorEmbeddingsScanned;
  final int vectorCandidatesKept;
  final int vectorCandidatesTrimmed;
  final int keywordPages;
  final int keywordEntriesScanned;
  final int keywordCandidatesKept;
  final int keywordCandidatesTrimmed;
  final int finalMatches;
  final int returnedMatches;

  String get debugSummary => 'searchDiagnostics='
      'vectorPages=$vectorPages '
      'vectorEmbeddings=$vectorEmbeddingsScanned '
      'vectorKept=$vectorCandidatesKept '
      'vectorTrimmed=$vectorCandidatesTrimmed '
      'keywordPages=$keywordPages '
      'keywordEntries=$keywordEntriesScanned '
      'keywordKept=$keywordCandidatesKept '
      'keywordTrimmed=$keywordCandidatesTrimmed '
      'merged=$finalMatches '
      'returned=$returnedMatches';
}

class _AiSearchDiagnosticsBuilder {
  int vectorPages = 0;
  int vectorEmbeddingsScanned = 0;
  int vectorCandidatesTrimmed = 0;
  int keywordPages = 0;
  int keywordEntriesScanned = 0;
  int keywordCandidatesTrimmed = 0;

  AiSearchDiagnostics build({
    required int vectorCandidatesKept,
    required int keywordCandidatesKept,
    required int finalMatches,
    required int returnedMatches,
  }) {
    return AiSearchDiagnostics(
      vectorPages: vectorPages,
      vectorEmbeddingsScanned: vectorEmbeddingsScanned,
      vectorCandidatesKept: vectorCandidatesKept,
      vectorCandidatesTrimmed: vectorCandidatesTrimmed,
      keywordPages: keywordPages,
      keywordEntriesScanned: keywordEntriesScanned,
      keywordCandidatesKept: keywordCandidatesKept,
      keywordCandidatesTrimmed: keywordCandidatesTrimmed,
      finalMatches: finalMatches,
      returnedMatches: returnedMatches,
    );
  }
}
