import 'dart:convert';

import 'package:trace_stone/data/repositories/sync_preferences.dart';

import '../models/ai_embedding.dart';
import '../models/diary_segment.dart';
import '../models/diary_entry.dart';
import '../models/entry_summary.dart';
import '../services/ai_embedding_text_builder.dart';
import '../services/embedding_service.dart';
import 'ai_embedding_repository.dart';
import 'diary_repository.dart';

class EntrySummaryRepository {
  const EntrySummaryRepository();

  Future<bool> verifyDayNarrative(EntrySummary? summary, DiaryEntry? source,
      {DiaryRepository diaries = const DiaryRepository()}) async {
    final proposal = summary?.dayProposal;
    if (summary == null || source == null || proposal == null) return false;
    final historicalIds = proposal.sources
        .map((item) => item.entryId)
        .where((id) => id != source.id)
        .toSet();
    return summary.hasVerifiedDayNarrative(source, historical: {
      if (historicalIds.isNotEmpty)
        for (final entry in await diaries.getEntriesByIds(historicalIds))
          entry.id: entry,
    });
  }

  static const _summaryPrefix = 'ai.entrySummaries.';
  static const _summaryRevisionIndexPrefix = 'ai.entrySummaryRevisions.index.';
  static const _summaryRevisionPrefix = 'ai.entrySummaryRevisions.';
  static const _segmentIndexPrefix = 'ai.entrySegments.index.';
  static const _segmentPrefix = 'ai.entrySegments.';

  Future<void> saveSummary(EntrySummary summary) async {
    final current = await getSummary(summary.entryId);
    await _writeSummary(current?.dayUserLine.isNotEmpty == true
        ? summary.copyWith(dayUserLine: current!.dayUserLine)
        : summary);
  }

  Future<void> _writeSummary(EntrySummary summary) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        '$_summaryPrefix${summary.entryId}', jsonEncode(summary.toJson()));
  }

  Future<EntrySummary?> getSummary(String entryId) async {
    final prefs = await SharedPreferences.getInstance();
    final key = '$_summaryPrefix$entryId';
    final raw = _safeGetString(prefs, key);
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        await prefs.remove(key);
        return null;
      }
      return EntrySummary.fromJson(decoded);
    } on Object {
      await prefs.remove(key);
      return null;
    }
  }

  Future<EntrySummary?> correctBrief({
    required String entryId,
    required String brief,
  }) async {
    return correctSummaryPackage(entryId: entryId, brief: brief);
  }

  Future<EntrySummary?> correctSummaryPackage({
    required String entryId,
    required String brief,
    String? title,
    String? emotion,
    double? importance,
    List<String>? keyPoints,
    List<String>? importantQuotes,
  }) async {
    final value = brief.trim();
    if (value.isEmpty) return getSummary(entryId);
    final current = await getSummary(entryId);
    if (current == null) return null;
    final correctedAt = DateTime.now();
    final quality = _qualityFor(
      brief: value,
      keyPoints: keyPoints ?? current.keyPoints,
      topics: current.topics,
      emotion: emotion ?? current.emotion,
      importantQuotes: importantQuotes ?? current.importantQuotes,
    );
    final updated = current.copyWith(
      title: title ?? current.title,
      brief: value,
      emotion: emotion ?? current.emotion,
      importance: importance ?? current.importance,
      keyPoints: keyPoints ?? current.keyPoints,
      importantQuotes: importantQuotes ?? current.importantQuotes,
      generatedAt: correctedAt,
      generator: 'user-corrected',
      qualityScore: quality.score,
      qualityWarnings: quality.warnings,
      revision: current.revision + 1,
      correctedAt: correctedAt,
      dayTitle: '',
      dayNarrative: '',
      dayQuote: '',
      dayAnchor: '',
      clearDayProposal: true,
    );
    await saveSummary(updated);
    await _saveSummaryRevision(
      previous: current,
      updated: updated,
      createdAt: correctedAt,
    );
    await _refreshSummaryEmbedding(updated);
    return updated;
  }

  Future<List<EntrySummaryRevision>> listSummaryRevisions(
    String entryId,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final indexKey = '$_summaryRevisionIndexPrefix$entryId';
    final ids = _safeGetStringList(prefs, indexKey) ?? [];
    final revisions = <EntrySummaryRevision>[];
    for (final id in ids) {
      final revision = await _getSummaryRevisionById(prefs, id);
      if (revision == null) continue;
      if (revision.entryId == entryId && revision.id.isNotEmpty) {
        revisions.add(revision);
      }
    }
    revisions.sort((a, b) {
      final time = b.createdAt.compareTo(a.createdAt);
      return time == 0 ? b.revision.compareTo(a.revision) : time;
    });
    await prefs.setStringList(
      indexKey,
      revisions.map((item) => item.id).toList(growable: false),
    );
    return revisions;
  }

  Future<void> saveSegments(String entryId, List<DiarySegment> segments) async {
    final prefs = await SharedPreferences.getInstance();
    final oldIds =
        _safeGetStringList(prefs, '$_segmentIndexPrefix$entryId') ?? [];
    const embeddingRepository = AiEmbeddingRepository();
    for (final id in oldIds) {
      await prefs.remove('$_segmentPrefix$id');
      await embeddingRepository.deleteBySource(
        sourceType: AiEmbeddingSourceType.segment,
        sourceId: id,
      );
    }
    final ids = <String>[];
    for (final segment in segments) {
      ids.add(segment.id);
      await prefs.setString(
          '$_segmentPrefix${segment.id}', jsonEncode(segment.toJson()));
    }
    await prefs.setStringList('$_segmentIndexPrefix$entryId', ids);
  }

  Future<List<DiarySegment>> listSegments(String entryId) async {
    final prefs = await SharedPreferences.getInstance();
    final indexKey = '$_segmentIndexPrefix$entryId';
    final ids = _safeGetStringList(prefs, indexKey) ?? [];
    final segments = <DiarySegment>[];
    for (final id in ids) {
      final key = '$_segmentPrefix$id';
      final raw = _safeGetString(prefs, key);
      if (raw == null) continue;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! Map<String, dynamic>) {
          await prefs.remove(key);
          continue;
        }
        segments.add(DiarySegment.fromJson(decoded));
      } on Object {
        await prefs.remove(key);
      }
    }
    segments.sort((a, b) => a.index.compareTo(b.index));
    await prefs.setStringList(
        indexKey, segments.map((item) => item.id).toList());
    return segments;
  }

  Future<void> deleteForEntry(String entryId) async {
    final prefs = await SharedPreferences.getInstance();
    const embeddingRepository = AiEmbeddingRepository();
    await prefs.remove('$_summaryPrefix$entryId');
    final revisionIds =
        _safeGetStringList(prefs, '$_summaryRevisionIndexPrefix$entryId') ?? [];
    for (final id in revisionIds) {
      await prefs.remove('$_summaryRevisionPrefix$id');
    }
    await prefs.remove('$_summaryRevisionIndexPrefix$entryId');
    await embeddingRepository.deleteBySource(
      sourceType: AiEmbeddingSourceType.summary,
      sourceId: entryId,
    );
    final ids = _safeGetStringList(prefs, '$_segmentIndexPrefix$entryId') ?? [];
    for (final id in ids) {
      await prefs.remove('$_segmentPrefix$id');
      await embeddingRepository.deleteBySource(
        sourceType: AiEmbeddingSourceType.segment,
        sourceId: id,
      );
    }
    await prefs.remove('$_segmentIndexPrefix$entryId');
  }

  Future<void> _refreshSummaryEmbedding(EntrySummary summary) async {
    const embeddingService = EmbeddingService();
    const textBuilder = AiEmbeddingTextBuilder();
    const embeddingRepository = AiEmbeddingRepository();
    final text = textBuilder.summaryText(summary);
    final result = await embeddingService.embedForAi(text);
    await embeddingRepository.saveEmbedding(AiEmbedding(
      id: '${AiEmbeddingSourceType.summary.name}:${summary.entryId}',
      sourceType: AiEmbeddingSourceType.summary,
      sourceId: summary.entryId,
      entryId: summary.entryId,
      modelId: result.modelId,
      modelVersion: result.modelVersion,
      dimensions: result.dimensions,
      vector: result.vector,
      generatedAt: DateTime.now(),
      textHash: result.textHash,
    ));
  }

  Future<void> _saveSummaryRevision({
    required EntrySummary previous,
    required EntrySummary updated,
    required DateTime createdAt,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final id =
        '${updated.entryId}:${updated.revision}:${createdAt.microsecondsSinceEpoch}';
    final revision = EntrySummaryRevision(
      id: id,
      entryId: updated.entryId,
      revision: updated.revision,
      createdAt: createdAt,
      previousTitle: previous.title,
      updatedTitle: updated.title,
      previousBrief: previous.brief,
      updatedBrief: updated.brief,
      previousQualityScore: previous.qualityScore,
      updatedQualityScore: updated.qualityScore,
    );
    await prefs.setString(
      '$_summaryRevisionPrefix$id',
      jsonEncode(revision.toJson()),
    );
    final indexKey = '$_summaryRevisionIndexPrefix${updated.entryId}';
    final ids = _safeGetStringList(prefs, indexKey) ?? [];
    if (!ids.contains(id)) {
      ids.add(id);
      await prefs.setStringList(indexKey, ids);
    }
  }

  Future<EntrySummaryRevision?> _getSummaryRevisionById(
    SharedPreferences prefs,
    String id,
  ) async {
    final key = '$_summaryRevisionPrefix$id';
    final raw = _safeGetString(prefs, key);
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        await prefs.remove(key);
        return null;
      }
      final revision = EntrySummaryRevision.fromJson(decoded);
      return revision.id.isEmpty ? null : revision;
    } on Object {
      await prefs.remove(key);
      return null;
    }
  }

  _SummaryQuality _qualityFor({
    required String brief,
    required List<String> keyPoints,
    required List<String> topics,
    required String emotion,
    required List<String> importantQuotes,
  }) {
    var score = 0.36;
    final warnings = <String>[];
    if (brief.trim().length >= 20) {
      score += 0.22;
    } else {
      warnings.add('摘要过短');
    }
    if (keyPoints.length >= 2) {
      score += 0.18;
    } else if (keyPoints.isNotEmpty) {
      score += 0.1;
    } else {
      warnings.add('缺少关键点');
    }
    if (topics.isNotEmpty) {
      score += 0.1;
    } else {
      warnings.add('缺少主题');
    }
    if (emotion.isNotEmpty) score += 0.06;
    if (importantQuotes.isNotEmpty) score += 0.08;
    return _SummaryQuality(
      score: score.clamp(0.05, 1).toDouble(),
      warnings: warnings.take(4).toList(growable: false),
    );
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
}

class _SummaryQuality {
  const _SummaryQuality({
    required this.score,
    required this.warnings,
  });

  final double score;
  final List<String> warnings;
}
