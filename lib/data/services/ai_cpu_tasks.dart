// Pure Dart CPU operations shared by the native isolate and the Web Worker.
// Keep Flutter, repositories, credentials and network clients out of this file.
import 'dart:convert';
import '../models/ai_analysis_job.dart';
import '../models/diary_entry.dart';
import '../models/diary_segment.dart';
import 'entry_summary_service.dart';
import 'local_embedding_service.dart';

Object? executeAiCpuTask(Map<String, dynamic> request) {
  switch (request['operation']) {
    case 'segments':
      final entry =
          DiaryEntry.fromJson(request['entry'] as Map<String, dynamic>);
      return const EntrySummaryService()
          .buildSegments(entry)
          .map((s) => s.toJson())
          .toList();
    case 'summary':
      final entry =
          DiaryEntry.fromJson(request['entry'] as Map<String, dynamic>);
      final segments = (request['segments'] as List)
          .map((s) => DiarySegment.fromJson(s as Map<String, dynamic>))
          .toList();
      return const EntrySummaryService().buildSummary(entry, segments).toJson();
    case 'localEmbedding':
      final result =
          const LocalEmbeddingService().embed(request['text'] as String);
      return {
        'modelId': result.modelId,
        'modelVersion': result.modelVersion,
        'dimensions': result.dimensions,
        'vector': result.vector,
        'textHash': result.textHash
      };
    case 'estimate':
      final jobs = (request['jobs'] as List)
          .map((raw) => AiAnalysisJob.fromJson(
              jsonDecode(raw as String) as Map<String, dynamic>))
          .toList();
      return AiAnalysisQueueSnapshot(jobs: jobs)
          .estimatedRemainingDuration
          ?.inMilliseconds;
    default:
      throw ArgumentError('Unknown AI CPU operation: ${request['operation']}');
  }
}
