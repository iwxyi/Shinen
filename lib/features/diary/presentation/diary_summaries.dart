import '../../../core/theme/memory_cards.dart';
import '../../../data/repositories/diary_repository.dart';

Future<Map<String, MemorySummary>> loadDiarySummaries(List<String> ids) async {
  final entries = await const DiaryRepository().getEntriesByIds(ids);
  return {
    for (final entry in entries)
      entry.id: (
        title: entry.title,
        excerpt: entry.content.trim().isEmpty && entry.attachments.isNotEmpty
            ? '含 ${entry.attachments.length} 个附件'
            : entry.excerpt
      )
  };
}
