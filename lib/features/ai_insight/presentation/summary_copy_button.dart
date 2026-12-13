import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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

String diarySummaryCopyText(EntrySummary summary,
        {required bool narrativeVerified}) =>
    [
      if (summary.dayNarrative.isNotEmpty && narrativeVerified) ...[
        '日总结 · ${_day(summary.date)}',
        if (summary.dayTitle.isNotEmpty) summary.dayTitle,
        summary.dayNarrative,
        if (summary.dayProposal case final proposal?) ...[
          proposal.claim,
          proposal.question,
        ],
        if (summary.dayQuote.isNotEmpty) '值得留下一句\n${summary.dayQuote}',
        if (summary.dayUserLine.isNotEmpty) '你留下的一句话\n${summary.dayUserLine}',
        '来源日记 ${formatAiSourceId('entry', summary.entryId)}',
      ] else ...[
        '日记摘要 · ${_day(summary.date)}',
        if (summary.dayNarrative.isNotEmpty) '日总结待复核',
        if (summary.title.isNotEmpty) summary.title,
        if (summary.brief.isNotEmpty) summary.brief,
        if (summary.keyPoints.isNotEmpty) _section('要点', summary.keyPoints),
        if (summary.importantQuotes.isNotEmpty)
          _section('日记引文', summary.importantQuotes),
        if (summary.people.isNotEmpty) '人物 ${summary.people.join('、')}',
        if (summary.places.isNotEmpty) '地点 ${summary.places.join('、')}',
        if (summary.emotion.isNotEmpty) '情绪 ${summary.emotion}',
        '来源日记 ${formatAiSourceId('entry', summary.entryId)}\n'
            '生成时间 ${summary.generatedAt.toIso8601String()}\n'
            '生成方式 ${summary.generator} · 修订 ${summary.revision}',
        if (summary.qualityWarnings.isNotEmpty)
          _section('摘要提示', summary.qualityWarnings),
      ],
      narrativeEvidenceCopyBlock({'day': summary.toJson()}),
    ].join('\n\n');

String periodSummaryCopyText(PeriodSummary summary,
        {String update = '',
        String userNote = '',
        PeriodSummaryStatus? status}) =>
    [
      '${summary.type == PeriodSummaryType.month ? '月度总结' : '年度总结'} · '
          '${_day(summary.startDate)} 至 ${_day(summary.endDate)} · ${summary.entryCount} 篇日记',
      if (summary.passages.isNotEmpty)
        for (final passage in summary.passages)
          '${passage.text}\n来源 ${passage.entryIds.map((id) => formatAiSourceId('entry', id)).join('、')}'
      else if (summary.brief.isNotEmpty)
        summary.brief,
      if (update.isNotEmpty) update,
      if (userNote.isNotEmpty) '你的补充\n$userNote',
      if (summary.themes.isNotEmpty) '主题 ${summary.themes.join('、')}',
      if (summary.emotions.isNotEmpty) '情绪 ${summary.emotions.join('、')}',
      if (summary.relationshipHighlights.isNotEmpty)
        _section('关系变化', summary.relationshipHighlights),
      if (summary.growthHighlights.isNotEmpty)
        _section('成长线索', summary.growthHighlights),
      if (summary.notableChanges.isNotEmpty)
        _section('值得注意的变化', summary.notableChanges),
      if (summary.quietThreads.isNotEmpty)
        _section('本期未再写到的线索', summary.quietThreads),
      if (summary.threadCrossings.isNotEmpty)
        _section('线索交叉', [
          for (final crossing in summary.threadCrossings)
            '${crossing.text}\n来源 ${crossing.entryIds.map((id) => formatAiSourceId('entry', id)).join('、')}',
        ]),
      if (summary.stoneHighlights.isNotEmpty)
        _section('成长记录', summary.stoneHighlights),
      if (summary.outlook.isNotEmpty) '接下来\n${summary.outlook}',
      if (summary.representativeEntryIds.isNotEmpty)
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
