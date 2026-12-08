import '../models/diary_entry.dart';

/// Older diaries keep their heading on the first content line.
/// Keep that heading out of the body preview without changing stored content.
({String heading, String preview}) diaryQueueDisplay(DiaryEntry entry) {
  final lines = entry.bodyPreview
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();
  final explicitTitle = entry.title?.trim() ?? '';
  final title = explicitTitle.isNotEmpty
      ? explicitTitle
      : lines.isNotEmpty
          ? lines.first
          : '空白日记';
  if (lines.isNotEmpty &&
      (explicitTitle.isEmpty || lines.first == explicitTitle)) {
    lines.removeAt(0);
  }
  final date = '${entry.date.year}年${entry.date.month}月${entry.date.day}日';
  return (heading: '$date $title', preview: lines.join('\n'));
}
