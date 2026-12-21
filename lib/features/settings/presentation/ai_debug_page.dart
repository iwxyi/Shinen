import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../data/models/ai_analysis_job.dart';
import '../../../data/models/ai_embedding.dart';
import '../../../data/models/ai_prompt_trace.dart';
import '../../../data/models/ai_retrieval_trace.dart';
import '../../../data/models/ai_research_session.dart';
import '../../../data/models/diary_insight.dart';
import '../../../data/models/entry_summary.dart';
import '../../../data/models/period_summary.dart';
import '../../../data/repositories/ai_analysis_queue_bus.dart';
import '../../../data/repositories/ai_analysis_queue_repository.dart';
import '../../../data/repositories/ai_embedding_repository.dart';
import '../../../data/repositories/ai_feedback_repository.dart';
import '../../../data/repositories/ai_prompt_trace_repository.dart';
import '../../../data/repositories/ai_retrieval_trace_repository.dart';
import '../../../data/repositories/ai_research_session_repository.dart';
import '../../../data/repositories/diary_repository.dart';
import '../../../data/repositories/entry_summary_repository.dart';
import '../../../data/repositories/insight_repository.dart';
import '../../../data/repositories/memory_repository.dart';
import '../../../data/repositories/period_summary_repository.dart';
import '../../../data/services/ai_analysis_queue_runner.dart';
import '../../../data/services/ai_client_service.dart';
import '../../../data/services/ai_artifact_rebuild_service.dart';
import '../../../data/services/ai_data_inventory_service.dart';
import '../../../data/services/ai_embedding_text_builder.dart';
import '../../../data/services/ai_retrieval_evaluation_service.dart';
import '../../../data/services/dev_seed_data_service.dart';
import '../../../data/services/embedding_service.dart';
import '../../../data/utils/ai_source_formatter.dart';

class AiDebugPage extends StatefulWidget {
  const AiDebugPage({super.key});

  @override
  State<AiDebugPage> createState() => _AiDebugPageState();
}

class _AiDebugPageState extends State<AiDebugPage> {
  final _queueRepository = const AiAnalysisQueueRepository();
  final _queueRunner = const AiAnalysisQueueRunner();
  late Future<AiAnalysisQueueSnapshot> _snapshotFuture =
      _queueRepository.snapshot();
  int _debugRecordsVersion = 0;

  @override
  void initState() {
    super.initState();
    AiAnalysisQueueBus.version.addListener(_refresh);
  }

  @override
  void dispose() {
    AiAnalysisQueueBus.version.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (!mounted) return;
    setState(() {
      _snapshotFuture = _queueRepository.snapshot();
    });
  }

  Future<void> _continueQueue() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await _queueRepository.setPaused(false);
      final repaired =
          await _queueRepository.enqueueMissingPeriodDependencies();
      await _queueRunner.processUntilIdle();
      _refresh();
      if (!mounted) return;
      final snapshot = await _queueRepository.snapshot();
      messenger.showSnackBar(
        SnackBar(content: Text(_continueResultLabel(repaired, snapshot))),
      );
    } on Object catch (error) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text('队列执行失败：$error')));
    }
  }

  String _continueResultLabel(
    int repaired,
    AiAnalysisQueueSnapshot snapshot,
  ) {
    final firstDependency = snapshot.dependencyReasons.values.firstOrNull;
    final parts = [
      if (repaired > 0) '已补齐 $repaired 个依赖任务' else '没有新增依赖任务',
      'runnable=${snapshot.runnableCount}',
      'blocked=${snapshot.dependencyReasons.length}',
      if (firstDependency != null) firstDependency,
    ];
    return parts.join(' · ');
  }

  Future<void> _toggleQueuePaused(bool paused) async {
    try {
      await _queueRepository.setPaused(paused);
      if (!paused) {
        await _queueRepository.enqueueMissingPeriodDependencies();
        await _queueRunner.processUntilIdle();
      }
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('队列执行失败：$error')));
      }
    }
    _refresh();
  }

  Future<void> _enqueueBackfill() async {
    final count = await _queueRunner.enqueueBackfill();
    _refresh();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(count == 0 ? '没有需要补建的日记' : '已入队 $count 篇日记')),
    );
  }

  Future<void> _clearDebugRecords() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清除 AI 调试记录？'),
        content: const Text(
          '这只会清除 Prompt、检索 Trace 和 AI 反馈记录，不会删除日记、摘要、向量、洞察或队列任务。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final promptCount = await const AiPromptTraceRepository().deleteAllTraces();
    final retrievalCount =
        await const AiRetrievalTraceRepository().deleteAllTraces();
    final feedbackCount =
        await const AiFeedbackRepository().deleteAllFeedback();
    if (!mounted) return;
    setState(() {
      _debugRecordsVersion++;
      _snapshotFuture = _queueRepository.snapshot();
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '已清除 ${promptCount + retrievalCount + feedbackCount} 条 AI 调试记录',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('AI 调试'),
        actions: [
          IconButton(
            tooltip: '清除调试记录',
            onPressed: _clearDebugRecords,
            icon: const Icon(Icons.cleaning_services_outlined),
          ),
          IconButton(
            tooltip: '刷新',
            onPressed: _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: FutureBuilder<AiAnalysisQueueSnapshot>(
        future: _snapshotFuture,
        builder: (context, snapshot) {
          final queue = snapshot.data;
          if (queue == null) {
            return const Center(child: CircularProgressIndicator());
          }
          return CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.all(20),
                sliver: SliverList.list(
                  children: [
                    _QueueSummaryCard(
                      queue: queue,
                      onContinue: _continueQueue,
                      onBackfill: _enqueueBackfill,
                      onPauseChanged: _toggleQueuePaused,
                    ),
                    const SizedBox(height: 16),
                    _RecentRetrievalTraceCard(
                      key: ValueKey('retrieval-$_debugRecordsVersion'),
                    ),
                    const SizedBox(height: 16),
                    const _RecentPeriodSummaryCard(),
                    const SizedBox(height: 16),
                    _CompanionTraceCard(
                      key: ValueKey('companion-$_debugRecordsVersion'),
                    ),
                    const SizedBox(height: 16),
                    const _RetrievalEvaluationCard(),
                    const SizedBox(height: 16),
                    if (queue.jobs.isEmpty)
                      const Center(child: Text('暂无 AI 队列任务')),
                  ],
                ),
              ),
              if (queue.jobs.isNotEmpty)
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  sliver: SliverList.builder(
                    itemCount: queue.jobs.length,
                    itemBuilder: (context, index) {
                      final job = queue.jobs[index];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _JobCard(job: job, onChanged: _refresh),
                      );
                    },
                  ),
                ),
              const SliverPadding(
                padding: EdgeInsets.fromLTRB(20, 6, 20, 20),
                sliver: SliverToBoxAdapter(child: _AiDataInventoryCard()),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _RecentRetrievalTraceCard extends StatefulWidget {
  const _RecentRetrievalTraceCard({super.key});

  @override
  State<_RecentRetrievalTraceCard> createState() =>
      _RecentRetrievalTraceCardState();
}

class _RecentRetrievalTraceCardState extends State<_RecentRetrievalTraceCard> {
  late Future<_RecentRetrievalTraces> _future = _RecentRetrievalTraces.load();

  Future<void> _clear() async {
    const repository = AiRetrievalTraceRepository();
    await repository.deleteForEntry('search:last');
    await repository.deleteForEntry('question:last');
    await repository.deleteForEntry('period:last');
    if (!mounted) return;
    setState(() {
      _future = _RecentRetrievalTraces.load();
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已清除最近检索调试记录')),
    );
  }

  Future<void> _copy(
      BuildContext context, _RecentRetrievalTraces traces) async {
    final confirmed = await _confirmDebugContextCopy(context);
    if (!confirmed) return;
    await Clipboard.setData(ClipboardData(text: traces.toDebugText()));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制最近检索调试上下文')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _future,
      builder: (context, snapshot) {
        final traces = snapshot.data;
        if (traces == null || traces.items.isEmpty) {
          return const SizedBox.shrink();
        }
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text('最近检索上下文',
                          style: TextStyle(
                              fontSize: 18, fontWeight: FontWeight.w600)),
                    ),
                    TextButton.icon(
                      onPressed: () => _copy(context, traces),
                      icon: const Icon(Icons.copy),
                      label: const Text('复制'),
                    ),
                    TextButton.icon(
                      onPressed: _clear,
                      icon: const Icon(Icons.cleaning_services_outlined),
                      label: const Text('清除'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                for (final trace in traces.items) ...[
                  _DebugLine(label: trace.label, value: trace.summary),
                  if (trace.sourceSummary.isNotEmpty)
                    _DebugLine(label: 'sources', value: trace.sourceSummary),
                  if (trace.budgetSummary.isNotEmpty)
                    _DebugLine(label: 'budget', value: trace.budgetSummary),
                  if (trace.signalSummary.isNotEmpty)
                    _DebugLine(label: 'signals', value: trace.signalSummary),
                  for (final line in trace.lines.take(4))
                    _DebugLine(label: 'source', value: line),
                  if (trace != traces.items.last) const SizedBox(height: 8),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _RecentPeriodSummaryCard extends StatelessWidget {
  const _RecentPeriodSummaryCard();

  Future<void> _copy(
      BuildContext context, _RecentPeriodSummaries summaries) async {
    final confirmed = await _confirmDebugContextCopy(context);
    if (!confirmed) return;
    await Clipboard.setData(ClipboardData(text: summaries.toDebugText()));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制周期总结调试上下文')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _RecentPeriodSummaries.load(),
      builder: (context, snapshot) {
        final summaries = snapshot.data;
        if (summaries == null || summaries.items.isEmpty) {
          return const SizedBox.shrink();
        }
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text('最近周期总结',
                          style: TextStyle(
                              fontSize: 18, fontWeight: FontWeight.w600)),
                    ),
                    TextButton.icon(
                      onPressed: () => _copy(context, summaries),
                      icon: const Icon(Icons.copy),
                      label: const Text('复制总结'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                for (final summary in summaries.items) ...[
                  _DebugLine(label: summary.label, value: summary.brief),
                  for (final line in summary.lines)
                    _DebugLine(label: 'summary', value: line),
                  if (summary != summaries.items.last)
                    const SizedBox(height: 8),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _CompanionTraceCard extends StatefulWidget {
  const _CompanionTraceCard({super.key});

  @override
  State<_CompanionTraceCard> createState() => _CompanionTraceCardState();
}

class _CompanionTraceCardState extends State<_CompanionTraceCard> {
  late Future<AiPromptTrace?> _future =
      const AiPromptTraceRepository().getTrace('companion:last');
  late Future<AiResearchSession?> _sessionFuture =
      const AiResearchSessionRepository().getLastSession();

  Future<void> _copyTrace(
    BuildContext context,
    AiPromptTrace trace,
    AiResearchSession? session,
  ) async {
    final confirmed = await _confirmDebugContextCopy(context);
    if (!confirmed) return;
    final text = [
      '## Companion Prompt Trace',
      'scenario=${trace.scenario}',
      'createdAt=${trace.createdAt.toIso8601String()}',
      'context=${trace.contextSummary}',
      'systemLength=${trace.systemPromptLength}',
      'userLength=${trace.userPromptLength}',
      if (trace.rawResponseLength > 0) 'rawLength=${trace.rawResponseLength}',
      if ((trace.systemPrompt ?? '').isNotEmpty)
        'SYSTEM:\n${trace.systemPrompt}'
      else if (trace.systemPromptPreview.isNotEmpty)
        'SYSTEM PREVIEW:\n${trace.systemPromptPreview}',
      if ((trace.userPrompt ?? '').isNotEmpty)
        'USER:\n${trace.userPrompt}'
      else if (trace.userPromptPreview.isNotEmpty)
        'USER PREVIEW:\n${trace.userPromptPreview}',
      if ((trace.rawResponse ?? '').isNotEmpty)
        'RAW RESPONSE:\n${trace.rawResponse}'
      else if (trace.rawResponsePreview.isNotEmpty)
        'RAW RESPONSE PREVIEW:\n${trace.rawResponsePreview}',
      if (session != null) ...[
        '',
        '## Research Session',
        'id=${session.id}',
        'state=${session.state.name}',
        'question=${session.question}',
        'startedAt=${session.startedAt.toIso8601String()}',
        'updatedAt=${session.updatedAt.toIso8601String()}',
        'steps=${session.steps.length}',
        'evidence=${session.evidenceCount}',
        'compressedCandidates=${session.compressedCandidateCount}',
        if ((session.error ?? '').isNotEmpty) 'error=${session.error}',
        for (final step in session.steps) ...[
          '- ${step.title}｜${step.status}｜${step.detail}',
          if (step.developerDetail.isNotEmpty)
            '  developer=${step.developerDetail}',
          for (final batch in step.batchSummaries)
            '  batch=${batch.title} count=${batch.candidateCount} ${batch.summary}',
        ],
      ],
    ].join('\n');
    await Clipboard.setData(ClipboardData(text: text));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制陪伴问答调试上下文')),
    );
  }

  Future<void> _clearTrace(BuildContext context) async {
    await const AiPromptTraceRepository().deleteTrace('companion:last');
    await const AiResearchSessionRepository().deleteAllSessions();
    if (!context.mounted) return;
    setState(() {
      _future = const AiPromptTraceRepository().getTrace('companion:last');
      _sessionFuture = const AiResearchSessionRepository().getLastSession();
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已清除陪伴问答调试记录')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _future,
      builder: (context, snapshot) {
        final trace = snapshot.data;
        if (trace == null) return const SizedBox.shrink();
        return FutureBuilder(
          future: _sessionFuture,
          builder: (context, sessionSnapshot) {
            final session = sessionSnapshot.data;
            return Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Expanded(
                          child: Text('最近陪伴问答',
                              style: TextStyle(
                                  fontSize: 18, fontWeight: FontWeight.w600)),
                        ),
                        TextButton.icon(
                          onPressed: () => _copyTrace(context, trace, session),
                          icon: const Icon(Icons.copy),
                          label: const Text('复制'),
                        ),
                        TextButton.icon(
                          onPressed: () => _clearTrace(context),
                          icon: const Icon(Icons.cleaning_services_outlined),
                          label: const Text('清除'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    _DebugLine(label: 'scenario', value: trace.scenario),
                    _DebugLine(
                        label: 'createdAt',
                        value: trace.createdAt.toIso8601String()),
                    _DebugLine(label: 'context', value: trace.contextSummary),
                    _DebugLine(
                        label: 'prompt.length',
                        value:
                            'system=${trace.systemPromptLength} user=${trace.userPromptLength}'),
                    if (session != null) ...[
                      const SizedBox(height: 8),
                      _DebugLine(
                          label: 'research.state',
                          value:
                              '${session.state.name} steps=${session.steps.length} evidence=${session.evidenceCount} compressed=${session.compressedCandidateCount}'),
                      _DebugLine(
                          label: 'research.question', value: session.question),
                      for (final step in session.steps.take(8))
                        _DebugLine(
                          label: 'research.step',
                          value:
                              '${step.title}｜${step.status}${step.batchSummaries.isEmpty ? '' : '｜batches=${step.batchSummaries.length}'}',
                        ),
                    ],
                    if (trace.rawResponsePreview.isNotEmpty)
                      _DebugLine(
                          label: 'raw.response',
                          value: trace.rawResponsePreview),
                    if (trace.systemPromptPreview.isNotEmpty)
                      _DebugLine(
                          label: 'system.preview',
                          value: trace.systemPromptPreview),
                    if (trace.userPromptPreview.isNotEmpty)
                      _DebugLine(
                          label: 'user.preview',
                          value: trace.userPromptPreview),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _RetrievalEvaluationCard extends StatefulWidget {
  const _RetrievalEvaluationCard();

  @override
  State<_RetrievalEvaluationCard> createState() =>
      _RetrievalEvaluationCardState();
}

class _RetrievalEvaluationCardState extends State<_RetrievalEvaluationCard> {
  Future<AiRetrievalEvaluationReport?>? _future;

  void _run() {
    setState(() {
      _future = const AiRetrievalEvaluationService().evaluateDefaultCases();
    });
  }

  Future<void> _copy(
    BuildContext context,
    AiRetrievalEvaluationReport report,
  ) async {
    final confirmed = await _confirmDebugContextCopy(context);
    if (!confirmed) return;
    await Clipboard.setData(ClipboardData(text: report.toDebugText()));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制检索评测报告')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.fact_check_outlined),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '检索基准评测',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                FutureBuilder<AiRetrievalEvaluationReport?>(
                  future: _future,
                  builder: (context, snapshot) {
                    final running =
                        snapshot.connectionState == ConnectionState.waiting;
                    final report = snapshot.data;
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (report != null)
                          TextButton.icon(
                            onPressed: () => _copy(context, report),
                            icon: const Icon(Icons.copy_all_outlined),
                            label: const Text('复制'),
                          ),
                        TextButton.icon(
                          key: const ValueKey('run-retrieval-evaluation'),
                          onPressed: running ? null : _run,
                          icon: running
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.play_arrow),
                          label: Text(running ? '评测中' : '运行'),
                        ),
                      ],
                    );
                  },
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '用固定问题校验历史日记召回质量，适合调整向量模型、分段策略和排序权重后回归验证。',
              style: theme.textTheme.bodySmall,
            ),
            if (_future != null) ...[
              const SizedBox(height: 12),
              FutureBuilder<AiRetrievalEvaluationReport?>(
                future: _future,
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return const LinearProgressIndicator(minHeight: 3);
                  }
                  if (snapshot.hasError) {
                    return Text(
                      '评测失败：${snapshot.error}',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: theme.colorScheme.error),
                    );
                  }
                  final report = snapshot.data;
                  if (report == null) return const SizedBox.shrink();
                  final visibleResults = [
                    ...report.results.where((result) => !result.passed),
                    ...report.results.where((result) => result.passed),
                  ].take(5);
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _DebugLine(label: 'summary', value: report.summary),
                      for (final result in visibleResults)
                        _DebugLine(
                          label: result.passed ? 'case.pass' : 'case.fail',
                          value:
                              '${result.caseId} recall=${result.recall.toStringAsFixed(2)} precision=${result.precision.toStringAsFixed(2)} hit=${result.hitSourceIds.length}/${result.expectedSourceIds.length}',
                        ),
                    ],
                  );
                },
              ),
            ],
          ],
        ),
      ),
    );
  }
}

Future<bool> _confirmDebugContextCopy(BuildContext context) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('复制调试上下文？'),
      content: const Text(
        '调试上下文可能包含日记摘要、检索来源、完整 Prompt 和 AI 生成结果。'
        '这些内容只会复制到本机剪贴板，请确认不会粘贴到不可信的位置。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('复制'),
        ),
      ],
    ),
  );
  return confirmed == true;
}

class _QueueSummaryCard extends StatelessWidget {
  const _QueueSummaryCard({
    required this.queue,
    required this.onContinue,
    required this.onBackfill,
    required this.onPauseChanged,
  });

  final AiAnalysisQueueSnapshot queue;
  final Future<void> Function() onContinue;
  final Future<void> Function() onBackfill;
  final Future<void> Function(bool paused) onPauseChanged;

  @override
  Widget build(BuildContext context) {
    final running = queue.jobs
        .where((job) => job.state == AiAnalysisJobState.running)
        .length;
    final pending = queue.jobs
        .where((job) => job.state == AiAnalysisJobState.pending)
        .length;
    final incomplete = queue.jobs
        .where((job) => job.state == AiAnalysisJobState.incomplete)
        .length;
    final retryableFailed = queue.jobs.where((job) => job.canRetry).length;
    final blockedFailed = queue.jobs
        .where((job) => job.state == AiAnalysisJobState.failed && !job.canRetry)
        .length;
    final completed = queue.jobs
        .where((job) => job.state == AiAnalysisJobState.completed)
        .length;
    final canContinue = queue.hasVisibleWork;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text('队列概览',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                ),
                TextButton.icon(
                  onPressed: () => _copyQueueAudit(context),
                  icon: const Icon(Icons.copy_all_outlined),
                  label: const Text('复制队列'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _StatusChip(label: '运行中', count: running),
                _StatusChip(label: '待开始', count: pending),
                _StatusChip(label: '待恢复', count: incomplete),
                _StatusChip(label: '可重试失败', count: retryableFailed),
                _StatusChip(label: '失败', count: blockedFailed),
                _StatusChip(label: '完成', count: completed),
              ],
            ),
            const SizedBox(height: 12),
            _DebugLine(
              label: 'paused',
              value: queue.isPaused ? 'true' : 'false',
            ),
            _DebugLine(
              label: 'remainingStages',
              value: '${queue.remainingStageCount}',
            ),
            if (queue.estimatedRemainingLabel.isNotEmpty)
              _DebugLine(
                label: 'estimatedRemaining',
                value: queue.estimatedRemainingLabel,
              ),
            _DebugLine(
              label: 'estimateSamples',
              value: '${queue.estimateSampleCount}',
            ),
            _DebugLine(
              label: 'avgStageDuration',
              value: queue.averageStageDurationLabel,
            ),
            if (queue.stageCalibrationSummary.isNotEmpty)
              _DebugLine(
                label: 'stageDurations',
                value: queue.stageCalibrationSummary,
              ),
            if (queue.dependencyReasons.isNotEmpty)
              _DebugLine(
                label: 'dependencies',
                value: queue.dependencyReasons.entries
                    .take(3)
                    .map((entry) => '${entry.key}=${entry.value}')
                    .join('；'),
              ),
            if (queue.batches.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text('批次进度', style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 8),
              for (final batch in queue.batches.take(3))
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _BatchProgressLine(batch: batch),
                ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: canContinue ? onContinue : null,
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('继续队列'),
                ),
                OutlinedButton.icon(
                  onPressed: () => onPauseChanged(!queue.isPaused),
                  icon: Icon(queue.isPaused ? Icons.play_arrow : Icons.pause),
                  label: Text(queue.isPaused ? '恢复队列' : '暂停队列'),
                ),
                OutlinedButton.icon(
                  onPressed: onBackfill,
                  icon: const Icon(Icons.playlist_add_check),
                  label: const Text('补建缺失资料'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _copyQueueAudit(BuildContext context) async {
    final confirmed = await _confirmDebugContextCopy(context);
    if (!confirmed) return;
    await Clipboard.setData(ClipboardData(text: _queueAuditText()));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制队列审计')),
    );
  }

  String _queueAuditText() {
    final stateCounts = <AiAnalysisJobState, int>{
      for (final state in AiAnalysisJobState.values)
        state: queue.jobs.where((job) => job.state == state).length,
    };
    final lines = <String>[
      '## AI Analysis Queue Audit',
      'paused=${queue.isPaused}',
      'runner=${AiAnalysisQueueRunner.debugRunState}',
      'aiRequest=${AiClientService.debugRequestState}',
      'jobs=${queue.jobs.length}',
      'runnable=${queue.runnableCount}',
      'waiting=${queue.waitingCount}',
      'remainingStages=${queue.remainingStageCount}',
      if (queue.estimatedRemainingLabel.isNotEmpty)
        'estimatedRemaining=${queue.estimatedRemainingLabel}',
      'estimateSamples=${queue.estimateSampleCount}',
      'averageStageDuration=${queue.averageStageDurationLabel}',
      if (queue.stageCalibrationSummary.isNotEmpty)
        'stageDurations=${queue.stageCalibrationSummary}',
      if (queue.dependencyReasons.isNotEmpty) ...[
        '',
        '## Dependencies',
        for (final entry in queue.dependencyReasons.entries)
          '- ${entry.key}: ${entry.value}',
      ],
      'states=${stateCounts.entries.map((entry) => '${entry.key.name}:${entry.value}').join(',')}',
      if (queue.batches.isNotEmpty) ...[
        '',
        '## Batches',
        for (final batch in queue.batches)
          '- ${batch.id} ${batch.label} progress=${batch.progressLabel} runnable=${batch.runnableCount} running=${batch.runningCount} failed=${batch.failedCount}',
      ],
      '',
      '## Jobs',
      for (final job in queue.jobs) ...[
        '- ${job.id} entry=${job.entryId} state=${job.state.name} stage=${job.currentStage.name} canRun=${job.canRun} retry=${job.retryCount} updatedAt=${job.updatedAt.toIso8601String()}',
        if (job.batchId?.isNotEmpty ?? false) '  batch=${job.batchId}',
        if (job.lastError?.isNotEmpty ?? false) '  error=${job.lastError}',
        if (job.summaryId?.isNotEmpty ?? false) '  summary=${job.summaryId}',
        if (job.segmentIds.isNotEmpty) '  segments=${job.segmentIds.join(',')}',
        if (job.embeddingIds.isNotEmpty)
          '  embeddings=${job.embeddingIds.join(',')}',
        if (job.insightId?.isNotEmpty ?? false) '  insight=${job.insightId}',
        if (job.retrievalTraceId?.isNotEmpty ?? false)
          '  retrievalTrace=${job.retrievalTraceId}',
        if (job.completedStages.isNotEmpty)
          '  completedStages=${job.completedStages.map((stage) => stage.name).join(',')}',
        if (job.stageLogs.isNotEmpty) ...[
          '  stageLogs=${job.stageLogs.length}',
          for (final log in job.stageLogs.reversed.take(6))
            '  ${_queueStageLogLine(log)}',
        ],
      ],
    ];
    return lines.join('\n');
  }

  String _queueStageLogLine(AiAnalysisStageLog log) {
    final parts = [
      log.startedAt.toIso8601String(),
      log.stage.name,
      log.message,
      if (log.inputSummary.isNotEmpty) 'input=${log.inputSummary}',
      if (log.outputSummary.isNotEmpty) 'output=${log.outputSummary}',
      if (log.error?.isNotEmpty ?? false) 'error=${log.error}',
      'retry=${log.retryCount}',
    ];
    return parts.join(' | ');
  }
}

class _AiDataInventoryCard extends StatefulWidget {
  const _AiDataInventoryCard();

  @override
  State<_AiDataInventoryCard> createState() => _AiDataInventoryCardState();
}

class _AiDataInventoryCardState extends State<_AiDataInventoryCard> {
  late Future<AiDataInventory> _future =
      const AiDataInventoryService().buildInventory();
  bool _repairingEmbeddingIndexes = false;
  bool _rebuildingOutdatedEmbeddings = false;
  bool _importingSeedData = false;
  bool _clearingDiaryEntries = false;
  _InventoryFilter _filter = _InventoryFilter.all;

  void _reload() {
    setState(() {
      _future = const AiDataInventoryService().buildInventory();
    });
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<AiDataInventory>(
      future: _future,
      builder: (context, snapshot) {
        final inventory = snapshot.data;
        final filteredSections = inventory == null
            ? const <AiDataInventorySection>[]
            : _filteredSections(inventory);
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.inventory_2_outlined),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'AI 数据清单',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    TextButton.icon(
                      key: const ValueKey('copy-ai-data-inventory'),
                      onPressed: inventory == null
                          ? null
                          : () => _copy(context, inventory),
                      icon: const Icon(Icons.copy_all_outlined),
                      label: const Text('复制'),
                    ),
                    TextButton.icon(
                      key: const ValueKey('copy-filtered-ai-data-inventory'),
                      onPressed: inventory == null || filteredSections.isEmpty
                          ? null
                          : () => _copyFiltered(
                                context,
                                inventory,
                                filteredSections,
                              ),
                      icon: const Icon(Icons.filter_alt_outlined),
                      label: const Text('复制筛选'),
                    ),
                    TextButton.icon(
                      key: const ValueKey('repair-embedding-indexes'),
                      onPressed: _repairingEmbeddingIndexes
                          ? null
                          : _repairEmbeddingIndexes,
                      icon: _repairingEmbeddingIndexes
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.construction_outlined),
                      label: const Text('修复向量索引'),
                    ),
                    TextButton.icon(
                      key: const ValueKey('rebuild-outdated-embeddings'),
                      onPressed: _rebuildingOutdatedEmbeddings
                          ? null
                          : _rebuildOutdatedEmbeddings,
                      icon: _rebuildingOutdatedEmbeddings
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.hub_outlined),
                      label: const Text('重建旧向量'),
                    ),
                    TextButton.icon(
                      key: const ValueKey('import-dev-diary-seed-data'),
                      onPressed:
                          _importingSeedData ? null : _importDevDiarySeedData,
                      icon: _importingSeedData
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.dataset_outlined),
                      label: const Text('导入测试日记'),
                    ),
                    TextButton.icon(
                      key: const ValueKey('clear-existing-diary-entries'),
                      onPressed: _clearingDiaryEntries
                          ? null
                          : _clearExistingDiaryEntries,
                      icon: _clearingDiaryEntries
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.delete_sweep_outlined),
                      label: const Text('清空已有日记'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  '摘要、向量、记忆、队列和调试记录都按日记数据处理，备份、导出和删除策略应保持一致。',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                if (inventory == null)
                  const LinearProgressIndicator(minHeight: 3)
                else ...[
                  _DebugLine(label: 'total', value: '${inventory.totalCount}'),
                  _DebugLine(
                    label: '高敏感类别',
                    value: '${inventory.highSensitivitySectionCount}',
                  ),
                  _DebugLine(
                    label: '需核对类别',
                    value: '${inventory.reviewSectionCount}',
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '调试记录可能包含 prompt、上下文和原始响应；云备份或复制前需要用户明确确认。',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final filter in _InventoryFilter.values)
                        ChoiceChip(
                          label: Text(filter.label),
                          selected: _filter == filter,
                          onSelected: (_) {
                            setState(() {
                              _filter = filter;
                            });
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final section in filteredSections)
                        Chip(label: Text('${section.label} ${section.count}')),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (filteredSections.isEmpty)
                    Text(
                      '当前筛选下没有 AI 数据分区。',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  for (final section in filteredSections
                      .where((item) => item.details.isNotEmpty))
                    _InventoryDetailsSection(
                      section: section,
                      onCopy: () => _copySection(context, section),
                    ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _copy(BuildContext context, AiDataInventory inventory) async {
    final allowed = await _confirmDebugContextCopy(context);
    if (!allowed) return;
    await Clipboard.setData(ClipboardData(text: inventory.toDebugText()));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制 AI 数据清单')),
    );
  }

  Future<void> _copyFiltered(
    BuildContext context,
    AiDataInventory inventory,
    List<AiDataInventorySection> sections,
  ) async {
    final allowed = await _confirmDebugContextCopy(context);
    if (!allowed) return;
    await Clipboard.setData(ClipboardData(
      text: inventory.toDebugText(
        scope: _filter.label,
        selectedSections: sections,
      ),
    ));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已复制${_filter.label} AI 数据清单')),
    );
  }

  Future<void> _copySection(
    BuildContext context,
    AiDataInventorySection section,
  ) async {
    final allowed = await _confirmDebugContextCopy(context);
    if (!allowed) return;
    await Clipboard.setData(ClipboardData(text: section.toDebugText()));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已复制${section.label}清单')),
    );
  }

  List<AiDataInventorySection> _filteredSections(AiDataInventory inventory) {
    return inventory.sections.where((section) {
      return switch (_filter) {
        _InventoryFilter.all => true,
        _InventoryFilter.highSensitivity => section.isHighSensitivity,
        _InventoryFilter.withDetails => section.details.isNotEmpty,
        _InventoryFilter.needsReview => section.needsReview,
      };
    }).toList(growable: false);
  }

  Future<void> _repairEmbeddingIndexes() async {
    setState(() {
      _repairingEmbeddingIndexes = true;
    });
    try {
      final result = await const AiEmbeddingRepository().repairIndexes();
      if (!mounted) return;
      _reload();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已修复向量索引：${result.summary}')),
      );
    } on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('修复向量索引失败：$error')),
      );
    } finally {
      if (mounted) {
        setState(() {
          _repairingEmbeddingIndexes = false;
        });
      }
    }
  }

  Future<void> _rebuildOutdatedEmbeddings() async {
    setState(() {
      _rebuildingOutdatedEmbeddings = true;
    });
    try {
      final result =
          await const AiArtifactRebuildService().rebuildOutdatedEmbeddings();
      if (!mounted) return;
      _reload();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已重建旧向量：${result.summary}')),
      );
    } on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('重建旧向量失败：$error')),
      );
    } finally {
      if (mounted) {
        setState(() {
          _rebuildingOutdatedEmbeddings = false;
        });
      }
    }
  }

  Future<void> _importDevDiarySeedData() async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('导入开发者测试日记？'),
        content: const Text(
          '这会写入一批固定 ID 的测试日记，并加入 AI 分析队列。重复导入会更新同一批测试日记，不会无限追加。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('导入'),
          ),
        ],
      ),
    );
    if (accepted != true) return;
    setState(() {
      _importingSeedData = true;
    });
    try {
      final result = await DevSeedDataService().importDiaryDataset();
      if (!mounted) return;
      _reload();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已导入测试日记：${result.summary}')),
      );
    } on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导入测试日记失败：$error')),
      );
    } finally {
      if (mounted) {
        setState(() {
          _importingSeedData = false;
        });
      }
    }
  }

  Future<void> _clearExistingDiaryEntries() async {
    final entries = await const DiaryRepository().listEntryDates();
    if (!mounted) return;
    if (entries.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('当前没有可清空的日记')),
      );
      return;
    }
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清空已有日记？'),
        content: Text(
          '这会把当前 ${entries.length} 篇日记移入回收站。'
          '日记会从主列表消失，可在 90 天内从回收站恢复；永久删除时才会清理对应的 AI 摘要、向量、洞察和调试数据。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('移入回收站'),
          ),
        ],
      ),
    );
    if (accepted != true) return;
    setState(() {
      _clearingDiaryEntries = true;
    });
    try {
      await const DiaryRepository().moveManyToTrash(
        entries.keys,
      );
      if (!mounted) return;
      _reload();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已移入回收站：${entries.length} 篇日记')),
      );
    } on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('清空日记失败：$error')),
      );
    } finally {
      if (mounted) {
        setState(() {
          _clearingDiaryEntries = false;
        });
      }
    }
  }
}

enum _InventoryFilter {
  all('全部'),
  highSensitivity('高敏感'),
  withDetails('有详情'),
  needsReview('需核对');

  const _InventoryFilter(this.label);

  final String label;
}

class _InventoryDetailsSection extends StatelessWidget {
  const _InventoryDetailsSection({
    required this.section,
    required this.onCopy,
  });

  final AiDataInventorySection section;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final warningCount = section.reviewDetailCount;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: theme.colorScheme.outlineVariant),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      section.label,
                      style: theme.textTheme.labelLarge,
                    ),
                  ),
                  if (warningCount > 0)
                    Text(
                      '需核对 $warningCount',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  IconButton(
                    tooltip: '复制${section.label}清单',
                    onPressed: onCopy,
                    icon: const Icon(Icons.copy_all_outlined),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final detail in section.details)
                    _InventoryDetailChip(detail: detail),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _InventoryDetailChip extends StatelessWidget {
  const _InventoryDetailChip({required this.detail});

  final String detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isWarning = detail.startsWith('warning=') ||
        detail.startsWith('malformed=') ||
        detail.startsWith('invalid') ||
        detail.startsWith('missing') ||
        detail.startsWith('stale') ||
        detail.startsWith('lowQuality=') ||
        detail.startsWith('lowConfidence=') ||
        detail.startsWith('highDecay=') ||
        detail.startsWith('claimsWithoutEvidence=');
    final colors = theme.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color:
            isWarning ? colors.errorContainer : colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        child: Text(
          detail,
          style: theme.textTheme.bodySmall?.copyWith(
            color: isWarning ? colors.onErrorContainer : null,
          ),
        ),
      ),
    );
  }
}

class _BatchProgressLine extends StatelessWidget {
  const _BatchProgressLine({required this.batch});

  final AiAnalysisBatchSnapshot batch;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text(batch.label)),
            Text(batch.progressLabel, style: theme.textTheme.bodySmall),
          ],
        ),
        const SizedBox(height: 4),
        LinearProgressIndicator(value: batch.progress, minHeight: 3),
        const SizedBox(height: 4),
        Text(
          '待处理 ${batch.runnableCount}｜运行中 ${batch.runningCount}｜失败 ${batch.failedCount}',
          style: theme.textTheme.bodySmall,
        ),
      ],
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.label, required this.count});

  final String label;
  final int count;

  @override
  Widget build(BuildContext context) {
    return Chip(label: Text('$label $count'));
  }
}

class _JobCard extends StatefulWidget {
  const _JobCard({required this.job, required this.onChanged});

  final AiAnalysisJob job;
  final VoidCallback onChanged;

  @override
  State<_JobCard> createState() => _JobCardState();
}

class _JobCardState extends State<_JobCard> {
  bool _expanded = false;
  Future<_JobArtifacts>? _artifactsFuture;

  AiAnalysisJob get job => widget.job;
  VoidCallback get onChanged => widget.onChanged;

  @override
  void didUpdateWidget(covariant _JobCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.job.entryId != widget.job.entryId) {
      _expanded = false;
      _artifactsFuture = null;
    } else if (oldWidget.job.updatedAt != widget.job.updatedAt ||
        oldWidget.job.stageLogs.length != widget.job.stageLogs.length ||
        oldWidget.job.summaryId != widget.job.summaryId ||
        oldWidget.job.insightId != widget.job.insightId ||
        oldWidget.job.retrievalTraceId != widget.job.retrievalTraceId) {
      _artifactsFuture =
          _expanded ? _JobArtifacts.load(widget.job.entryId) : null;
    }
  }

  void _toggleExpanded() {
    setState(() {
      _expanded = !_expanded;
      if (_expanded) {
        _artifactsFuture ??= _JobArtifacts.load(widget.job.entryId);
      }
    });
  }

  void _refreshArtifacts() {
    if (!_expanded) return;
    setState(() {
      _artifactsFuture = _JobArtifacts.load(widget.job.entryId);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isFailed = job.state == AiAnalysisJobState.failed;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              onTap: _toggleExpanded,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  children: [
                    Icon(
                      _stateIcon(job.state),
                      color: isFailed ? theme.colorScheme.error : null,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(job.state.name,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                    ),
                    Text(job.stageLabel, style: theme.textTheme.bodySmall),
                    const SizedBox(width: 8),
                    Icon(
                      _expanded
                          ? Icons.keyboard_arrow_up
                          : Icons.keyboard_arrow_down,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
            _DebugLine(label: 'entryId', value: job.entryId),
            _DebugLine(
                label: 'pipelineVersion', value: '${job.pipelineVersion}'),
            _DebugLine(label: 'retryCount', value: '${job.retryCount}'),
            _DebugLine(
                label: 'updatedAt', value: job.updatedAt.toIso8601String()),
            if (job.completedStages.isNotEmpty)
              _DebugLine(
                label: 'completedStages',
                value:
                    '${job.completedStages.length}/${AiAnalysisStage.values.length}',
              ),
            if (job.stageLogs.isNotEmpty)
              _DebugLine(label: 'stageLogs', value: '${job.stageLogs.length}'),
            if (job.lastError != null && job.lastError!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  job.lastError!,
                  maxLines: _expanded ? null : 3,
                  overflow:
                      _expanded ? TextOverflow.visible : TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.error),
                ),
              ),
            if (!_expanded) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: _toggleExpanded,
                  icon: const Icon(Icons.unfold_more),
                  label: const Text('展开调试资料'),
                ),
              ),
            ],
            if (_expanded) ...[
              const Divider(height: 20),
              FutureBuilder<_JobArtifacts>(
                future: _artifactsFuture,
                builder: (context, snapshot) {
                  final artifacts = snapshot.data;
                  if (artifacts == null) {
                    return const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: LinearProgressIndicator(minHeight: 3),
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (job.summaryId?.isNotEmpty ?? false)
                        _DebugLine(
                            label: 'artifact.summary', value: job.summaryId!),
                      if (job.segmentIds.isNotEmpty)
                        _DebugLine(
                          label: 'artifact.segments',
                          value: job.segmentIds.join(', '),
                        ),
                      if (job.embeddingIds.isNotEmpty)
                        _DebugLine(
                          label: 'artifact.embeddings',
                          value: job.embeddingIds.join(', '),
                        ),
                      if (job.insightId?.isNotEmpty ?? false)
                        _DebugLine(
                            label: 'artifact.insight', value: job.insightId!),
                      if (job.retrievalTraceId?.isNotEmpty ?? false)
                        _DebugLine(
                          label: 'artifact.retrieval',
                          value: job.retrievalTraceId!,
                        ),
                      if (job.stageLogs.isNotEmpty)
                        for (final log in job.stageLogs.reversed.take(4))
                          _DebugLine(
                              label: 'stageLog', value: _stageLogLine(log)),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        alignment: WrapAlignment.end,
                        children: [
                          TextButton.icon(
                            onPressed: () =>
                                _showDebugDetails(context, artifacts),
                            icon: const Icon(Icons.article_outlined),
                            label: const Text('详情'),
                          ),
                          TextButton.icon(
                            onPressed: () =>
                                _copyPipelineContext(context, artifacts),
                            icon: const Icon(Icons.copy_all_outlined),
                            label: const Text('复制上下文'),
                          ),
                          TextButton.icon(
                            onPressed: artifacts.hasSummary
                                ? () => _correctSummary(context, artifacts)
                                : null,
                            icon: const Icon(Icons.edit_note_outlined),
                            label: const Text('修正摘要'),
                          ),
                          TextButton.icon(
                            onPressed: job.state == AiAnalysisJobState.running
                                ? null
                                : () => _reenqueue(context),
                            icon: const Icon(Icons.restart_alt),
                            label: const Text('继续/重试'),
                          ),
                          TextButton.icon(
                            onPressed: job.state == AiAnalysisJobState.running
                                ? null
                                : () => _rebuildArtifacts(context),
                            icon: const Icon(Icons.refresh_outlined),
                            label: const Text('重建资料'),
                          ),
                          TextButton.icon(
                            onPressed: job.state == AiAnalysisJobState.running
                                ? null
                                : () => _showPartialRebuildDialog(context),
                            icon: const Icon(Icons.tune_outlined),
                            label: const Text('局部重建'),
                          ),
                          TextButton.icon(
                            onPressed: job.state == AiAnalysisJobState.running
                                ? null
                                : () => _deleteJob(context),
                            icon: const Icon(Icons.delete_outline),
                            label: const Text('删除任务'),
                          ),
                          TextButton.icon(
                            onPressed: () => _clearDebugTraces(context),
                            icon: const Icon(Icons.cleaning_services_outlined),
                            label: const Text('清除调试'),
                          ),
                        ],
                      ),
                      _DebugLine(
                          label: 'summary.brief', value: artifacts.brief),
                      if (artifacts.summaryMeta.isNotEmpty)
                        _DebugLine(
                            label: 'summary.meta',
                            value: artifacts.summaryMeta),
                      _DebugLine(
                          label: 'segments',
                          value: '${artifacts.segmentCount}'),
                      if (artifacts.firstSegment.isNotEmpty)
                        _DebugLine(
                            label: 'segments[0]',
                            value: artifacts.firstSegment),
                      _DebugLine(
                          label: 'embeddings',
                          value:
                              '${artifacts.embeddingCount} ${artifacts.embeddingModel}'),
                      if (artifacts.embeddingTypes.isNotEmpty)
                        _DebugLine(
                            label: 'embedding.types',
                            value: artifacts.embeddingTypes),
                      for (final line in artifacts.embeddingLines.take(3))
                        _DebugLine(label: 'embedding', value: line),
                      if (artifacts.contextSummary.isNotEmpty)
                        _DebugLine(
                            label: 'context', value: artifacts.contextSummary),
                      if (artifacts.promptSummary.isNotEmpty)
                        _DebugLine(
                            label: 'prompt', value: artifacts.promptSummary),
                      if (artifacts.promptPreview.isNotEmpty)
                        _DebugLine(
                            label: 'prompt.preview',
                            value: artifacts.promptPreview),
                      if (artifacts.claimSummary.isNotEmpty)
                        _DebugLine(
                            label: 'insight.claims',
                            value: artifacts.claimSummary),
                      for (final line in artifacts.claimLines.take(4))
                        _DebugLine(label: 'claim', value: line),
                      if (artifacts.updateCandidateSummary.isNotEmpty)
                        _DebugLine(
                          label: 'insight.updateCandidates',
                          value: artifacts.updateCandidateSummary,
                        ),
                      for (final line in artifacts.updateCandidateLines.take(4))
                        _DebugLine(label: 'updateCandidate', value: line),
                      if (artifacts.feedback.isNotEmpty)
                        _DebugLine(
                            label: 'feedback', value: artifacts.feedback),
                      if (artifacts.memoryLifecycle.isNotEmpty)
                        _DebugLine(
                            label: 'memory.lifecycle',
                            value: artifacts.memoryLifecycle),
                      _DebugLine(
                          label: 'retrieval.sources',
                          value: '${artifacts.retrievalCount}'),
                      if (artifacts.calendarCount > 0)
                        _DebugLine(
                            label: 'calendar.sources',
                            value: '${artifacts.calendarCount}'),
                      for (final line in artifacts.retrievalLines.take(3))
                        _DebugLine(label: 'retrieval', value: line),
                    ],
                  );
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _showPartialRebuildDialog(BuildContext context) async {
    final target = await showDialog<AiArtifactRebuildTarget>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('局部重建本篇资料'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.of(context)
                .pop(AiArtifactRebuildTarget.summaryPackage),
            child: const ListTile(
              leading: Icon(Icons.summarize_outlined),
              title: Text('摘要和片段'),
              subtitle: Text('重建摘要包、日记片段，并刷新关联向量'),
            ),
          ),
          SimpleDialogOption(
            onPressed: () =>
                Navigator.of(context).pop(AiArtifactRebuildTarget.embeddings),
            child: const ListTile(
              leading: Icon(Icons.hub_outlined),
              title: Text('多级向量'),
              subtitle: Text('保留摘要和洞察，只重建 entry/summary/segment 向量'),
            ),
          ),
          SimpleDialogOption(
            onPressed: () =>
                Navigator.of(context).pop(AiArtifactRebuildTarget.insight),
            child: const ListTile(
              leading: Icon(Icons.auto_awesome_outlined),
              title: Text('今日分析'),
              subtitle: Text('重新检索上下文并生成分析，不改原始日记'),
            ),
          ),
        ],
      ),
    );
    if (target == null) return;
    if (!context.mounted) return;
    await _partialRebuild(context, target);
  }

  Future<void> _partialRebuild(
    BuildContext context,
    AiArtifactRebuildTarget target,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      const service = AiArtifactRebuildService();
      final result = switch (target) {
        AiArtifactRebuildTarget.summaryPackage =>
          await service.rebuildSummaryPackage(job.entryId),
        AiArtifactRebuildTarget.embeddings =>
          await service.rebuildEmbeddings(job.entryId),
        AiArtifactRebuildTarget.insight =>
          await service.rebuildInsight(job.entryId),
      };
      if (!context.mounted) return;
      if (result == null) {
        messenger.showSnackBar(
          const SnackBar(content: Text('日记不存在或内容为空，无法局部重建')),
        );
        return;
      }
      onChanged();
      _refreshArtifacts();
      messenger.showSnackBar(SnackBar(content: Text(result.message)));
    } on Object catch (error) {
      if (!context.mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('局部重建失败：$error')),
      );
    }
  }

  Future<void> _reenqueue(BuildContext context) async {
    const diaryRepository = DiaryRepository();
    const queueRunner = AiAnalysisQueueRunner();
    final entry = await diaryRepository.getEntryById(job.entryId);
    if (!context.mounted) return;
    if (entry == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('日记不存在，无法重新入队')),
      );
      return;
    }
    await queueRunner.enqueue(entry, start: false);
    if (!context.mounted) return;
    onChanged();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已加入队列，将继续或重试未完成阶段')),
    );
  }

  Future<void> _rebuildArtifacts(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('重建本篇 AI 资料？'),
        content: const Text(
          '这会清除本篇已生成的摘要、分段、向量、今日分析和调试记录，然后重新加入队列。原始日记不会被修改。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('重建'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    const diaryRepository = DiaryRepository();
    final entry = await diaryRepository.getEntryById(job.entryId);
    if (!context.mounted) return;
    if (entry == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('日记不存在，无法重建')),
      );
      return;
    }
    await const InsightRepository().deleteForEntry(entry.id);
    await const AiEmbeddingRepository().deleteForEntry(entry.id);
    await const EntrySummaryRepository().deleteForEntry(entry.id);
    await const AiPromptTraceRepository().deleteTrace(entry.id);
    await const AiRetrievalTraceRepository().deleteForEntry(entry.id);
    await const AiAnalysisQueueRunner().enqueue(entry, start: false);
    if (!context.mounted) return;
    onChanged();
    _refreshArtifacts();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已清除本篇 AI 资料并重新加入队列')),
    );
  }

  Future<void> _deleteJob(BuildContext context) async {
    const repository = AiAnalysisQueueRepository();
    await repository.deleteJob(job.id);
    if (!context.mounted) return;
    onChanged();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已删除队列任务')),
    );
  }

  Future<void> _clearDebugTraces(BuildContext context) async {
    const promptRepository = AiPromptTraceRepository();
    const retrievalRepository = AiRetrievalTraceRepository();
    await promptRepository.deleteTrace(job.entryId);
    await retrievalRepository.deleteForEntry(job.entryId);
    if (!context.mounted) return;
    onChanged();
    _refreshArtifacts();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已清除本篇调试记录')),
    );
  }

  Future<void> _correctSummary(
    BuildContext context,
    _JobArtifacts artifacts,
  ) async {
    final corrected = await showDialog<_SummaryCorrectionResult>(
      context: context,
      builder: (context) =>
          _SummaryCorrectionDialog(summary: artifacts.summary!),
    );
    if (corrected == null || corrected.brief.isEmpty) {
      return;
    }
    final current = artifacts.summary;
    if (current != null &&
        corrected.brief == current.brief.trim() &&
        corrected.title == current.title.trim() &&
        corrected.emotion == current.emotion.trim() &&
        corrected.importance == current.importance &&
        _sameList(corrected.keyPoints, current.keyPoints) &&
        _sameList(corrected.importantQuotes, current.importantQuotes)) {
      return;
    }
    final updated = await const EntrySummaryRepository().correctSummaryPackage(
      entryId: job.entryId,
      brief: corrected.brief,
      title: corrected.title,
      emotion: corrected.emotion,
      importance: corrected.importance,
      keyPoints: corrected.keyPoints,
      importantQuotes: corrected.importantQuotes,
    );
    if (!context.mounted) return;
    if (updated == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('摘要不存在，无法修正')),
      );
      return;
    }
    await _refreshEntryEmbedding(updated);
    await _appendSummaryCorrectionLog(updated);
    if (!context.mounted) return;
    onChanged();
    _refreshArtifacts();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已修正摘要并刷新摘要向量')),
    );
  }

  Future<void> _copyPipelineContext(
    BuildContext context,
    _JobArtifacts artifacts,
  ) async {
    final allowed = await _confirmCopyDebugContext(context);
    if (allowed != true) return;
    final text = [
      '## AI Pipeline Job',
      'id=${job.id}',
      'entryId=${job.entryId}',
      'state=${job.state.name}',
      'stage=${job.currentStage.name}',
      'pipelineVersion=${job.pipelineVersion}',
      'createdAt=${job.createdAt.toIso8601String()}',
      'updatedAt=${job.updatedAt.toIso8601String()}',
      'retryCount=${job.retryCount}',
      if (job.lastError?.isNotEmpty ?? false) 'lastError=${job.lastError}',
      if (job.completedStages.isNotEmpty)
        'completedStages=${job.completedStages.map((item) => item.name).join(',')}',
      if (job.summaryId?.isNotEmpty ?? false) 'summaryId=${job.summaryId}',
      if (job.segmentIds.isNotEmpty) 'segmentIds=${job.segmentIds.join(',')}',
      if (job.embeddingIds.isNotEmpty)
        'embeddingIds=${job.embeddingIds.join(',')}',
      if (job.insightId?.isNotEmpty ?? false) 'insightId=${job.insightId}',
      if (job.retrievalTraceId?.isNotEmpty ?? false)
        'retrievalTraceId=${job.retrievalTraceId}',
      if (job.stageLogs.isNotEmpty) ...[
        '',
        '## Stage Logs',
        for (final log in job.stageLogs) _stageLogExportLine(log),
      ],
      '',
      artifacts.toDebugText(),
    ].join('\n');
    await Clipboard.setData(ClipboardData(text: text));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制 Pipeline 调试上下文')),
    );
  }

  Future<void> _appendSummaryCorrectionLog(EntrySummary summary) async {
    const repository = AiAnalysisQueueRepository();
    final latest = await repository.getJob(job.id) ?? job;
    final log = AiAnalysisStageLog(
      stage: AiAnalysisStage.generatingSummary,
      startedAt: DateTime.now(),
      message: '用户修正摘要包',
      inputSummary: 'entryId=${summary.entryId}',
      outputSummary: [
        'generator=${summary.generator}',
        'importance=${summary.importance.toStringAsFixed(2)}',
        'keyPoints=${summary.keyPoints.length}',
        'quotes=${summary.importantQuotes.length}',
      ].join(' '),
      retryCount: latest.retryCount,
    );
    final logs = [...latest.stageLogs, log];
    await repository.saveJob(latest.copyWith(
      updatedAt: DateTime.now(),
      stageLogs: logs.length <= 80 ? logs : logs.sublist(logs.length - 80),
    ));
  }

  Future<void> _refreshEntryEmbedding(EntrySummary summary) async {
    final entry = await const DiaryRepository().getEntryById(summary.entryId);
    if (entry == null) return;
    const textBuilder = AiEmbeddingTextBuilder();
    const embeddingService = EmbeddingService();
    const embeddingRepository = AiEmbeddingRepository();
    final result = await embeddingService
        .embedForAi(textBuilder.entryText(entry, summary));
    await embeddingRepository.saveEmbedding(AiEmbedding(
      id: '${AiEmbeddingSourceType.entry.name}:${entry.id}',
      sourceType: AiEmbeddingSourceType.entry,
      sourceId: entry.id,
      entryId: entry.id,
      modelId: result.modelId,
      modelVersion: result.modelVersion,
      dimensions: result.dimensions,
      vector: result.vector,
      generatedAt: DateTime.now(),
      textHash: result.textHash,
    ));
  }

  bool _sameList(List<String> first, List<String> second) {
    if (first.length != second.length) return false;
    for (var index = 0; index < first.length; index++) {
      if (first[index] != second[index]) return false;
    }
    return true;
  }

  void _showDebugDetails(BuildContext context, _JobArtifacts artifacts) {
    showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760, maxHeight: 720),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 12, 8),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text('AI 调试详情',
                          style: TextStyle(
                              fontSize: 20, fontWeight: FontWeight.w600)),
                    ),
                    TextButton.icon(
                      onPressed: () => _copyDebugDetails(context, artifacts),
                      icon: const Icon(Icons.copy),
                      label: const Text('复制'),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    _DebugSection(
                      title: '上下文',
                      lines: [
                        artifacts.contextSummary,
                        if (artifacts.summaryMeta.isNotEmpty)
                          'summary meta: ${artifacts.summaryMeta}',
                        'summary: ${artifacts.brief}',
                        ...artifacts.summaryPackageLines,
                        'segments: ${artifacts.segmentCount}',
                        'embeddings: ${artifacts.embeddingCount} ${artifacts.embeddingModel}',
                        if (artifacts.embeddingTypes.isNotEmpty)
                          'embedding types: ${artifacts.embeddingTypes}',
                        ...artifacts.embeddingLines,
                      ],
                    ),
                    _DebugSection(
                      title: 'Prompt',
                      lines: [
                        artifacts.promptSummary,
                        artifacts.systemPrompt,
                        artifacts.userPrompt,
                        artifacts.rawResponse,
                      ],
                    ),
                    _DebugSection(
                      title: '结论分层',
                      lines: [
                        artifacts.claimSummary,
                        ...artifacts.claimLines,
                      ],
                    ),
                    _DebugSection(
                      title: '更新候选',
                      lines: [
                        artifacts.updateCandidateSummary,
                        ...artifacts.updateCandidateLines,
                      ],
                    ),
                    _DebugSection(
                      title: '检索来源',
                      lines: [
                        'retrieval=${artifacts.retrievalCount} calendar=${artifacts.calendarCount}',
                        ...artifacts.retrievalLines,
                      ],
                    ),
                    _DebugSection(
                      title: '记忆与反馈',
                      lines: [
                        artifacts.memoryLifecycle,
                        artifacts.feedback,
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _copyDebugDetails(
    BuildContext context,
    _JobArtifacts artifacts,
  ) async {
    final allowed = await _confirmCopyDebugContext(context);
    if (allowed != true) return;
    final text = artifacts.toDebugText();
    await Clipboard.setData(ClipboardData(text: text));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制调试上下文')),
    );
  }

  Future<bool?> _confirmCopyDebugContext(BuildContext context) {
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('复制调试上下文？'),
        content: const Text(
          '调试上下文可能包含日记摘要、检索来源、完整 Prompt 和 AI 生成结果。'
          '这些内容只会复制到本机剪贴板，请确认不会粘贴到不可信的位置。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('复制'),
          ),
        ],
      ),
    );
  }

  IconData _stateIcon(AiAnalysisJobState state) {
    switch (state) {
      case AiAnalysisJobState.pending:
        return Icons.schedule;
      case AiAnalysisJobState.running:
        return Icons.sync;
      case AiAnalysisJobState.incomplete:
        return Icons.pause_circle_outline;
      case AiAnalysisJobState.failed:
        return Icons.error_outline;
      case AiAnalysisJobState.completed:
        return Icons.check_circle_outline;
      case AiAnalysisJobState.ignored:
        return Icons.remove_circle_outline;
    }
  }

  String _stageLogLine(AiAnalysisStageLog log) {
    final parts = [
      log.stage.name,
      log.message,
      if (log.outputSummary.isNotEmpty) log.outputSummary,
      if (log.error?.isNotEmpty ?? false) 'error=${log.error}',
      'retry=${log.retryCount}',
    ];
    return parts.join(' | ');
  }

  String _stageLogExportLine(AiAnalysisStageLog log) {
    final parts = [
      '- ${log.startedAt.toIso8601String()} ${log.stage.name}',
      log.message,
      if (log.inputSummary.isNotEmpty) 'input=${log.inputSummary}',
      if (log.outputSummary.isNotEmpty) 'output=${log.outputSummary}',
      if (log.error?.isNotEmpty ?? false) 'error=${log.error}',
      'retry=${log.retryCount}',
    ];
    return parts.join(' | ');
  }
}

class _DebugSection extends StatelessWidget {
  const _DebugSection({required this.title, required this.lines});

  final String title;
  final List<String> lines;
  static const _collapsedMaxLines = 10;

  @override
  Widget build(BuildContext context) {
    final visibleLines =
        lines.map((line) => line.trim()).where((line) => line.isNotEmpty);
    if (visibleLines.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          for (final line in visibleLines)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: _CollapsibleDebugText(
                text: line,
                collapsedMaxLines: _collapsedMaxLines,
              ),
            ),
        ],
      ),
    );
  }
}

class _JobArtifacts {
  const _JobArtifacts({
    required this.summary,
    required this.brief,
    required this.summaryMeta,
    required this.segmentCount,
    required this.firstSegment,
    required this.embeddingCount,
    required this.embeddingModel,
    required this.embeddingTypes,
    required this.embeddingLines,
    required this.contextSummary,
    required this.promptSummary,
    required this.promptPreview,
    required this.systemPrompt,
    required this.userPrompt,
    required this.rawResponse,
    required this.claimSummary,
    required this.claimLines,
    required this.updateCandidateSummary,
    required this.updateCandidateLines,
    required this.feedback,
    required this.memoryLifecycle,
    required this.retrievalCount,
    required this.calendarCount,
    required this.retrievalLines,
    required this.summaryRevisionLines,
  });

  final EntrySummary? summary;
  final String brief;
  final String summaryMeta;
  final int segmentCount;
  final String firstSegment;
  final int embeddingCount;
  final String embeddingModel;
  final String embeddingTypes;
  final List<String> embeddingLines;
  final String contextSummary;
  final String promptSummary;
  final String promptPreview;
  final String systemPrompt;
  final String userPrompt;
  final String rawResponse;
  final String claimSummary;
  final List<String> claimLines;
  final String updateCandidateSummary;
  final List<String> updateCandidateLines;
  final String feedback;
  final String memoryLifecycle;
  final int retrievalCount;
  final int calendarCount;
  final List<String> retrievalLines;
  final List<String> summaryRevisionLines;

  bool get hasSummary => summary != null;

  List<String> get summaryPackageLines {
    final value = summary;
    if (value == null) return const [];
    return [
      'summary revision: ${value.revision}',
      'summary generator: ${value.generator}',
      'summary quality: ${value.qualityScore.toStringAsFixed(2)}',
      if (value.qualityWarnings.isNotEmpty)
        'summary qualityWarnings: ${value.qualityWarnings.join('、')}',
      if (value.correctedAt != null)
        'summary correctedAt: ${value.correctedAt!.toIso8601String()}',
      if (value.keyPoints.isNotEmpty)
        'summary keyPoints: ${value.keyPoints.join('；')}',
      if (value.importantQuotes.isNotEmpty)
        'summary quotes: ${value.importantQuotes.join('；')}',
      if (value.topics.isNotEmpty) 'summary topics: ${value.topics.join('、')}',
      if (value.people.isNotEmpty) 'summary people: ${value.people.join('、')}',
      if (value.places.isNotEmpty) 'summary places: ${value.places.join('、')}',
      if (summaryRevisionLines.isNotEmpty) ...[
        'summary revisionHistory:',
        ...summaryRevisionLines,
      ],
    ];
  }

  static Future<_JobArtifacts> load(String entryId) async {
    const summaryRepository = EntrySummaryRepository();
    const embeddingRepository = AiEmbeddingRepository();
    const feedbackRepository = AiFeedbackRepository();
    const traceRepository = AiRetrievalTraceRepository();
    const promptTraceRepository = AiPromptTraceRepository();
    const memoryRepository = MemoryRepository();
    const insightRepository = InsightRepository();
    final summary = await summaryRepository.getSummary(entryId);
    final summaryRevisions =
        await summaryRepository.listSummaryRevisions(entryId);
    final segments = await summaryRepository.listSegments(entryId);
    final embeddings = await embeddingRepository.listForEntry(entryId);
    final trace = await traceRepository.getTrace(entryId);
    final promptTrace = await promptTraceRepository.getTrace(entryId);
    final feedback = await feedbackRepository.getFeedback(entryId);
    final insight = await insightRepository.getInsight(entryId);
    final memories = await memoryRepository.listMemories();
    final sourceMemory = memories
        .where((memory) => memory.allSourceEntryIds.contains(entryId))
        .firstOrNull;
    final typeCounts = <String, int>{};
    for (final embedding in embeddings) {
      typeCounts[embedding.sourceType.name] =
          (typeCounts[embedding.sourceType.name] ?? 0) + 1;
    }
    return _JobArtifacts(
      summary: summary,
      brief: summary?.brief ?? '未生成',
      segmentCount: segments.length,
      firstSegment: segments.isEmpty ? '' : segments.first.summary,
      embeddingCount: embeddings.length,
      embeddingModel: embeddings.isEmpty
          ? '未生成'
          : '${embeddings.first.modelId}/${embeddings.first.modelVersion}/${embeddings.first.dimensions}d',
      embeddingTypes: typeCounts.entries
          .map((entry) => '${entry.key}:${entry.value}')
          .join(', '),
      embeddingLines: [
        for (final embedding in embeddings)
          '${formatAiSourceId(embedding.sourceType.name, embedding.sourceId)} entry=${embedding.entryId} '
              '${embedding.dimensions}d hash=${embedding.textHash} '
              'generatedAt=${embedding.generatedAt.toIso8601String()}',
      ],
      contextSummary: trace?.contextSummary ??
          (trace?.scenario == null
              ? ''
              : '${trace!.scenario} sources=${trace.sourceCount}'),
      promptSummary: promptTrace == null
          ? ''
          : '${promptTrace.scenario} system=${promptTrace.systemPromptLength} user=${promptTrace.userPromptLength}',
      promptPreview: promptTrace?.userPromptPreview ?? '',
      systemPrompt:
          promptTrace?.systemPrompt ?? promptTrace?.systemPromptPreview ?? '',
      userPrompt:
          promptTrace?.userPrompt ?? promptTrace?.userPromptPreview ?? '',
      rawResponse:
          promptTrace?.rawResponse ?? promptTrace?.rawResponsePreview ?? '',
      claimSummary: insight == null
          ? ''
          : 'facts=${insight.facts.length} signals=${insight.signals.length} hypotheses=${insight.hypotheses.length} suggestions=${insight.suggestions.length}',
      claimLines: [
        for (final item in insight?.facts ?? []) _claimLine('fact', item),
        for (final item in insight?.signals ?? []) _claimLine('signal', item),
        for (final item in insight?.hypotheses ?? [])
          _claimLine('hypothesis', item),
        for (final item in insight?.suggestions ?? [])
          _claimLine('suggestion', item),
      ],
      updateCandidateSummary: insight == null
          ? ''
          : 'profile=${insight.profileUpdateCandidates.length} relationship=${insight.relationshipUpdates.length} contradictions=${insight.contradictions.length}',
      updateCandidateLines: [
        for (final item in insight?.profileUpdateCandidates ?? [])
          'profile: ${item.field}=${item.value} confidence=${item.confidence ?? ''}',
        for (final item in insight?.relationshipUpdates ?? [])
          'relationship: ${item.personName} ${item.summary} confidence=${item.confidence ?? ''}',
        for (final item in insight?.contradictions ?? [])
          'contradiction: ${item.oldMemoryId} ${item.newEvidence} ${item.interpretation} confidence=${item.confidence ?? ''}',
      ],
      feedback: feedback == null
          ? ''
          : [
              'value=${feedback.value.name}',
              'createdAt=${feedback.createdAt.toIso8601String()}',
              if (feedback.note?.isNotEmpty ?? false)
                'note=${_compactDebugValue(feedback.note!)}',
              if (feedback.previousInsightSummary?.isNotEmpty ?? false)
                'previous=${_compactDebugValue(feedback.previousInsightSummary!)}',
              if (feedback.previousInsightSources.isNotEmpty)
                'previousSources=${feedback.previousInsightSources.take(8).join(',')}',
            ].join(' '),
      memoryLifecycle: sourceMemory == null
          ? ''
          : [
              'importance=${sourceMemory.importance.toStringAsFixed(2)}',
              'confidence=${sourceMemory.confidence.toStringAsFixed(2)}',
              'referenceCount=${sourceMemory.referenceCount}',
              'decay=${sourceMemory.decay.toStringAsFixed(2)}',
              'archived=${sourceMemory.archived}',
              'lastReferencedAt=${sourceMemory.lastReferencedAt.toIso8601String()}',
            ].join(' '),
      retrievalCount: trace?.items.length ?? 0,
      calendarCount: (trace?.items ?? const [])
          .where((item) => item.sourceType == 'calendar')
          .length,
      retrievalLines: [
        for (final item in trace?.items ?? [])
          '${formatAiSourceId(item.sourceType, item.sourceId)} score=${item.score} ${item.title} ${item.reasons.join('；')}${item.matchedTokens.isEmpty ? '' : ' tokens=${item.matchedTokens.join(',')}'}${item.rerankSignals.isEmpty ? '' : ' signals=${_signalLine(item.rerankSignals)}'}',
      ],
      summaryRevisionLines: [
        for (final revision in summaryRevisions.take(3))
          '  r${revision.revision} ${revision.previousQualityScore.toStringAsFixed(2)} -> ${revision.updatedQualityScore.toStringAsFixed(2)} ${_compactDebugValue(revision.previousBrief)} => ${_compactDebugValue(revision.updatedBrief)}',
      ],
      summaryMeta: summary == null
          ? ''
          : [
              if (summary.title.isNotEmpty) 'title=${summary.title}',
              'date=${summary.date.toIso8601String()}',
              if (summary.emotion.isNotEmpty) 'emotion=${summary.emotion}',
              'importance=${summary.importance.toStringAsFixed(2)}',
              'generator=${summary.generator}',
            ].join(' '),
    );
  }

  String toDebugText() {
    final sections = <String>[
      _section('Context', [
        contextSummary,
        if (summaryMeta.isNotEmpty) 'summary meta: $summaryMeta',
        'summary: $brief',
        ...summaryPackageLines,
        'segments: $segmentCount',
        'embeddings: $embeddingCount $embeddingModel',
        if (embeddingTypes.isNotEmpty) 'embedding types: $embeddingTypes',
        ...embeddingLines,
      ]),
      _section('Prompt', [
        promptSummary,
        if (systemPrompt.isNotEmpty) 'SYSTEM:\n$systemPrompt',
        if (userPrompt.isNotEmpty) 'USER:\n$userPrompt',
        if (rawResponse.isNotEmpty) 'RAW RESPONSE:\n$rawResponse',
        if (systemPrompt.isEmpty && promptPreview.isNotEmpty) promptPreview,
      ]),
      _section('Claims', [claimSummary, ...claimLines]),
      _section('Update Candidates',
          [updateCandidateSummary, ...updateCandidateLines]),
      _section('Retrieval', [
        'retrieval=$retrievalCount calendar=$calendarCount',
        ...retrievalLines,
      ]),
      _section('Memory And Feedback', [memoryLifecycle, feedback]),
    ];
    return sections.where((section) => section.trim().isNotEmpty).join('\n\n');
  }

  String _section(String title, List<String> lines) {
    final visible =
        lines.map((line) => line.trim()).where((line) => line.isNotEmpty);
    if (visible.isEmpty) return '';
    return ['## $title', ...visible].join('\n');
  }

  static String _compactDebugValue(String value) {
    final normalized = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (normalized.length <= 240) return normalized;
    return '${normalized.substring(0, 240)}...';
  }

  static String _claimLine(String type, InsightClaim claim) {
    final evidence = claim.evidence
        .map(formatInsightEvidenceId)
        .where((value) => value.trim().isNotEmpty)
        .join(',');
    return [
      '$type: ${claim.text}',
      if (claim.confidence != null)
        'confidence=${claim.confidence!.toStringAsFixed(2)}',
      'evidence=${evidence.isEmpty ? 'missing' : evidence}',
    ].join(' ');
  }

  static String _signalLine(Map<String, double> signals) {
    return signals.entries
        .map((entry) => '${entry.key}:${entry.value.toStringAsFixed(2)}')
        .join(',');
  }
}

class _RecentRetrievalTraces {
  const _RecentRetrievalTraces({required this.items});

  final List<_RecentRetrievalTraceItem> items;

  static Future<_RecentRetrievalTraces> load() async {
    const repository = AiRetrievalTraceRepository();
    final traces = <AiRetrievalTrace?>[
      await repository.getTrace('search:last'),
      await repository.getTrace('question:last'),
      await repository.getTrace('period:last'),
    ].whereType<AiRetrievalTrace>().toList()
      ..sort((a, b) => b.generatedAt.compareTo(a.generatedAt));
    return _RecentRetrievalTraces(
      items: traces.map(_RecentRetrievalTraceItem.fromTrace).toList(),
    );
  }

  String toDebugText() {
    return [
      '## Recent Retrieval Traces',
      for (final item in items) ...[
        '',
        '### ${item.label}',
        item.summary,
        if (item.sourceSummary.isNotEmpty) 'sources=${item.sourceSummary}',
        if (item.budgetSummary.isNotEmpty) 'budget=${item.budgetSummary}',
        if (item.signalSummary.isNotEmpty) 'signals=${item.signalSummary}',
        ...item.lines,
      ],
    ].join('\n');
  }
}

class _RecentRetrievalTraceItem {
  const _RecentRetrievalTraceItem({
    required this.label,
    required this.summary,
    required this.sourceSummary,
    required this.budgetSummary,
    required this.signalSummary,
    required this.lines,
  });

  final String label;
  final String summary;
  final String sourceSummary;
  final String budgetSummary;
  final String signalSummary;
  final List<String> lines;

  static _RecentRetrievalTraceItem fromTrace(AiRetrievalTrace trace) {
    final scenario = trace.scenario ?? '';
    final label = switch (scenario) {
      'search' => '搜索',
      'question' => '问答',
      'periodSummary' => '周期总结',
      _ => scenario.isEmpty ? '检索' : scenario,
    };
    final context = (trace.contextSummary?.toString() ?? '').trim();
    final summary = [
      if (context.isNotEmpty) context else 'sources=${trace.sourceCount}',
      trace.generatedAt.toIso8601String(),
    ].join(' | ');
    return _RecentRetrievalTraceItem(
      label: label,
      summary: summary,
      sourceSummary: _sourceSummary(trace),
      budgetSummary: _budgetSummary(context),
      signalSummary: _signalSummary(trace),
      lines: [
        for (final item in trace.items)
          '${formatAiSourceId(item.sourceType, item.sourceId)} score=${item.score} '
              '${item.title} ${item.reasons.join('；')}'
              '${item.matchedTokens.isEmpty ? '' : ' tokens=${item.matchedTokens.join(',')}'}'
              '${item.rerankSignals.isEmpty ? '' : ' signals=${_signalLine(item.rerankSignals)}'}',
      ],
    );
  }

  static String _signalLine(Map<String, double> signals) {
    return signals.entries
        .map((entry) => '${entry.key}:${entry.value.toStringAsFixed(2)}')
        .join(',');
  }

  static String _sourceSummary(AiRetrievalTrace trace) {
    final counts = <String, int>{};
    for (final item in trace.items) {
      counts.update(item.sourceType, (value) => value + 1, ifAbsent: () => 1);
    }
    if (counts.isEmpty) return '';
    final entries = counts.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        if (byCount != 0) return byCount;
        return a.key.compareTo(b.key);
      });
    return entries.map((entry) => '${entry.key}:${entry.value}').join(',');
  }

  static String _budgetSummary(String contextSummary) {
    final marker = 'budget=';
    final index = contextSummary.indexOf(marker);
    if (index < 0) return '';
    final value = contextSummary.substring(index + marker.length).trim();
    if (value.isEmpty) return '';
    final nextField = RegExp(r'\s[a-zA-Z][a-zA-Z0-9_]*=').firstMatch(value);
    final budget =
        nextField == null ? value : value.substring(0, nextField.start).trim();
    return budget.trim();
  }

  static String _signalSummary(AiRetrievalTrace trace) {
    final buckets = <String, _SignalBucket>{};
    for (final item in trace.items) {
      for (final signal in item.rerankSignals.entries) {
        buckets.putIfAbsent(signal.key, _SignalBucket.new).add(signal.value);
      }
    }
    if (buckets.isEmpty) return '';
    final entries = buckets.entries.toList()
      ..sort((a, b) {
        final byAverage = b.value.average.compareTo(a.value.average);
        if (byAverage != 0) return byAverage;
        return a.key.compareTo(b.key);
      });
    return entries
        .map((entry) =>
            '${entry.key}:avg=${entry.value.average.toStringAsFixed(2)},max=${entry.value.max.toStringAsFixed(2)},n=${entry.value.count}')
        .join(' | ');
  }
}

class _SignalBucket {
  var count = 0;
  var total = 0.0;
  var max = double.negativeInfinity;

  double get average => count == 0 ? 0 : total / count;

  void add(double value) {
    count += 1;
    total += value;
    if (value > max) max = value;
  }
}

class _RecentPeriodSummaries {
  const _RecentPeriodSummaries({required this.items});

  final List<_RecentPeriodSummaryItem> items;

  static Future<_RecentPeriodSummaries> load() async {
    const repository = PeriodSummaryRepository();
    final summaries = await repository.listSummaries();
    return _RecentPeriodSummaries(
      items:
          summaries.take(3).map(_RecentPeriodSummaryItem.fromSummary).toList(),
    );
  }

  String toDebugText() {
    return [
      '## Recent Period Summaries',
      for (final item in items) ...[
        '',
        '### ${item.label}',
        item.brief,
        ...item.lines,
      ],
    ].join('\n');
  }
}

class _RecentPeriodSummaryItem {
  const _RecentPeriodSummaryItem({
    required this.label,
    required this.brief,
    required this.lines,
  });

  final String label;
  final String brief;
  final List<String> lines;

  static _RecentPeriodSummaryItem fromSummary(PeriodSummary summary) {
    final label = summary.type == PeriodSummaryType.month
        ? '月度总结 ${summary.startDate.year}-${summary.startDate.month.toString().padLeft(2, '0')}'
        : '年度总结 ${summary.startDate.year}';
    return _RecentPeriodSummaryItem(
      label: label,
      brief: [
        '${summary.entryCount}篇',
        'generatedAt=${summary.generatedAt.toIso8601String()}',
        'generator=${summary.generator}',
      ].join(' | '),
      lines: [
        if (summary.contextDebugSummary.isNotEmpty)
          'context=${summary.contextDebugSummary}',
        if (summary.themes.isNotEmpty) 'themes=${summary.themes.join('、')}',
        if (summary.emotions.isNotEmpty)
          'emotions=${summary.emotions.join('、')}',
        if (summary.representativeEntryIds.isNotEmpty)
          'representative=${summary.representativeEntryIds.join(',')}',
        for (final line in summary.contextSourceLines.take(12)) 'source=$line',
        for (final line in summary.relationshipHighlights.take(2))
          'relationship=$line',
        for (final line in summary.stoneHighlights.take(2)) 'stone=$line',
      ],
    );
  }
}

class _SummaryCorrectionDialog extends StatefulWidget {
  const _SummaryCorrectionDialog({required this.summary});

  final EntrySummary summary;

  @override
  State<_SummaryCorrectionDialog> createState() =>
      _SummaryCorrectionDialogState();
}

class _SummaryCorrectionDialogState extends State<_SummaryCorrectionDialog> {
  late final TextEditingController _briefController =
      TextEditingController(text: widget.summary.brief);
  late final TextEditingController _titleController =
      TextEditingController(text: widget.summary.title);
  late final TextEditingController _emotionController =
      TextEditingController(text: widget.summary.emotion);
  late final TextEditingController _importanceController =
      TextEditingController(text: widget.summary.importance.toStringAsFixed(2));
  late final TextEditingController _keyPointsController =
      TextEditingController(text: widget.summary.keyPoints.join('\n'));
  late final TextEditingController _quotesController =
      TextEditingController(text: widget.summary.importantQuotes.join('\n'));

  @override
  void dispose() {
    _briefController.dispose();
    _titleController.dispose();
    _emotionController.dispose();
    _importanceController.dispose();
    _keyPointsController.dispose();
    _quotesController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('修正摘要'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _briefController,
                autofocus: true,
                minLines: 3,
                maxLines: 6,
                decoration: const InputDecoration(
                  labelText: '更准确的日记摘要',
                  alignLabelWithHint: true,
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _titleController,
                decoration: const InputDecoration(labelText: '摘要标题'),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _emotionController,
                      decoration: const InputDecoration(labelText: '情绪'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 140,
                    child: TextField(
                      controller: _importanceController,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(labelText: '重要度 0-1'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _keyPointsController,
                minLines: 3,
                maxLines: 7,
                decoration: const InputDecoration(
                  labelText: '关键点（每行一条）',
                  alignLabelWithHint: true,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _quotesController,
                minLines: 2,
                maxLines: 5,
                decoration: const InputDecoration(
                  labelText: '重要原文短句（每行一条）',
                  alignLabelWithHint: true,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _briefController.text.trim().isEmpty
              ? null
              : () => Navigator.of(context).pop(_SummaryCorrectionResult(
                    brief: _briefController.text.trim(),
                    title: _titleController.text.trim(),
                    emotion: _emotionController.text.trim(),
                    importance: _importance(),
                    keyPoints: _lines(_keyPointsController.text),
                    importantQuotes: _lines(_quotesController.text),
                  )),
          child: const Text('保存'),
        ),
      ],
    );
  }

  List<String> _lines(String value) {
    return value
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
  }

  double _importance() {
    final parsed = double.tryParse(_importanceController.text.trim());
    return (parsed ?? widget.summary.importance).clamp(0, 1).toDouble();
  }
}

class _SummaryCorrectionResult {
  const _SummaryCorrectionResult({
    required this.brief,
    required this.title,
    required this.emotion,
    required this.importance,
    required this.keyPoints,
    required this.importantQuotes,
  });

  final String brief;
  final String title;
  final String emotion;
  final double importance;
  final List<String> keyPoints;
  final List<String> importantQuotes;
}

class _DebugLine extends StatelessWidget {
  const _DebugLine({required this.label, required this.value});

  final String label;
  final String value;
  static const _collapsedMaxLines = 6;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: _CollapsibleDebugText(
        text: '$label: $value',
        collapsedMaxLines: _collapsedMaxLines,
      ),
    );
  }
}

class _CollapsibleDebugText extends StatefulWidget {
  const _CollapsibleDebugText({
    required this.text,
    required this.collapsedMaxLines,
  });

  final String text;
  final int collapsedMaxLines;

  @override
  State<_CollapsibleDebugText> createState() => _CollapsibleDebugTextState();
}

class _CollapsibleDebugTextState extends State<_CollapsibleDebugText> {
  static const _longTextThreshold = 520;
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final lineBreaks = '\n'.allMatches(widget.text).length;
    final shouldCollapse = widget.text.length > _longTextThreshold ||
        lineBreaks >= widget.collapsedMaxLines;
    if (!shouldCollapse) {
      return SelectableText(widget.text);
    }

    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(
          alpha: 0.42,
        ),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText(
              widget.text,
              maxLines: _expanded ? null : widget.collapsedMaxLines,
            ),
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () {
                  setState(() {
                    _expanded = !_expanded;
                  });
                },
                icon: Icon(
                  _expanded
                      ? Icons.keyboard_arrow_up
                      : Icons.keyboard_arrow_down,
                  size: 18,
                ),
                label: Text(_expanded ? '收起' : '展开完整内容'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
