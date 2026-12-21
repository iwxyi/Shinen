import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../data/models/diary_entry.dart';
import '../../../data/models/diary_insight.dart';
import '../../../data/models/entry_summary.dart';
import '../../../data/models/period_summary.dart';
import '../../../data/utils/ai_source_formatter.dart';

class SummaryCopyButton extends StatelessWidget {
  const SummaryCopyButton({
    super.key,
    required this.title,
    required this.buildText,
    this.style,
  });

  final String title;
  final String Function() buildText;
  final ButtonStyle? style;

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: '复制$title',
        style: style,
        icon: const Icon(Icons.copy_outlined),
        onPressed: () async {
          var status = '已复制$title';
          try {
            await Clipboard.setData(ClipboardData(text: buildText()));
          } on PlatformException {
            status = '复制失败，请重试';
          }
          if (context.mounted) {
            ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text(status)));
          }
        },
      );
}

String diaryAnalysisCopyText({
  required DiaryEntry source,
  required String analysis,
  EntrySummary? summary,
  DiaryInsight? insight,
  String? status,
}) {
  final title = source.title?.trim().replaceAll(RegExp(r'\s+'), ' ') ?? '';
  return [
    '# 日记与 AI 分析 · ${source.dayKey}',
    [
      if (title.isNotEmpty) '- 标题 $title',
      '- 日记 ${formatAiSourceId('entry', source.id)}',
      '- 原文版本 ${source.updatedAt.toIso8601String()}',
      if (status?.isNotEmpty == true) '- 分析状态 $status',
    ].join('\n'),
    '## 日记原文\n\n${_literalBlock(source.content, 'text')}',
    '## AI 分析\n\n${_literalBlock(analysis.isEmpty ? '暂无可展示的分析。' : analysis, 'text')}',
    if (summary != null || insight != null)
      '## 开发者调试\n\n${narrativeEvidenceCopyBlock({
            if (summary != null) 'day': summary.toJson(),
            if (insight != null)
              'insight': insight.toJson()
                ..removeWhere((key, value) =>
                    const {
                      'stoneTitle',
                      'stoneDescription',
                      'suggestions',
                      'profileUpdateCandidates'
                    }.contains(key) &&
                    (value == '' || value is List && value.isEmpty)),
          })}',
  ].join('\n\n');
}

String _literalBlock(String text, String language) {
  var fenceLength = 3;
  for (final run in RegExp(r'`+').allMatches(text)) {
    final length = run.end - run.start;
    if (length >= fenceLength) fenceLength = length + 1;
  }
  final fence = '`' * fenceLength;
  return '$fence$language\n$text\n$fence';
}

String periodSummaryCopyText(PeriodSummary summary,
        {String update = '',
        PeriodSummaryStatus? status}) =>
    [
      '${summary.type == PeriodSummaryType.month ? '月度总结' : '年度总结'} · '
          '${_day(summary.startDate)} 至 ${_day(summary.endDate)} · ${summary.entryCount} 篇日记',
      if (summary.archiveOnly)
        summary.archiveNotice
      else if (summary.readerPassages.isNotEmpty)
        for (final passage in summary.readerPassages)
          [
            passage.text,
            if (summary.type == PeriodSummaryType.month &&
                (passage.proposal?.question.isNotEmpty ?? false))
              passage.proposal!.question,
            if (summary.type == PeriodSummaryType.month) '来源 ${passage.entryIds.map((id) => formatAiSourceId('entry', id)).join('、')}',
          ].join('\n')
      else if (summary.brief.isNotEmpty)
        summary.brief,
      if (update.isNotEmpty) update,
      if (summary.themes.isNotEmpty) '主题 ${summary.themes.join('、')}',
      if (summary.emotions.isNotEmpty) '情绪 ${summary.emotions.join('、')}',
      if (summary.relationshipHighlights.isNotEmpty)
        if (summary.type == PeriodSummaryType.month && summary.passages.isNotEmpty)
          ...summary.relationshipHighlights
        else
          _section('关系变化', summary.relationshipHighlights),
      if (summary.growthHighlights.isNotEmpty)
        _section('成长线索', summary.growthHighlights),
      if (summary.notableChanges.isNotEmpty)
        _section('值得注意的变化', summary.notableChanges),
      if (summary.quietThreads.isNotEmpty && summary.type == PeriodSummaryType.month)
        _section('本期未再写到的线索', summary.quietThreads),
      if (summary.type == PeriodSummaryType.month && summary.threadCrossings.isNotEmpty)
        _section('线索交叉', [
          for (final crossing in summary.threadCrossings)
            '${crossing.text}\n来源 ${crossing.entryIds.map((id) => formatAiSourceId('entry', id)).join('、')}',
        ]),
      if (summary.stoneHighlights.isNotEmpty)
        _section('成长记录', summary.stoneHighlights),
      if (summary.type == PeriodSummaryType.year && !summary.archiveOnly) ...[
        if (summary.passages.isNotEmpty && summary.evidenceBoundary.isNotEmpty)
          summary.evidenceBoundary,
        if (summary.outlook.isNotEmpty) summary.outlook,
      ],
      if (summary.type == PeriodSummaryType.month && summary.representativeEntryIds.isNotEmpty)
        _section(
            '代表日记',
            summary.representativeEntryIds
                .map((id) => formatAiSourceId('entry', id))),
      '总结 ID ${summary.id}\n'
          '生成时间 ${summary.generatedAt.toIso8601String()}\n'
          '生成方式 ${summary.generator}',
      if (summary.contextDebugSummary.isNotEmpty ||
          summary.contextSourceLines.isNotEmpty)
        [
          '开发者来源',
          if (summary.contextDebugSummary.isNotEmpty)
            summary.contextDebugSummary,
          ...summary.contextSourceLines,
        ].join('\n'),
      narrativeEvidenceCopyBlock({
        summary.type.name: summary.toJson()
          ..remove('contextSourceLines')
          ..remove('contextDebugSummary'),
        if (status != null) 'status': status.toJson(),
      }),
    ].join('\n\n');

String _day(DateTime date) => date.toIso8601String().split('T').first;

String _section(String title, Iterable<String> values) =>
    '$title\n${values.map((value) => '- $value').join('\n')}';
