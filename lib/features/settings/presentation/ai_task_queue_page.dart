import 'dart:async';

import 'package:flutter/material.dart';

import '../../../data/models/ai_analysis_job.dart';
import '../../../data/models/diary_entry.dart';
import '../../../data/utils/diary_queue_display.dart';
import '../../../data/repositories/diary_repository.dart';
import '../../../data/repositories/ai_analysis_queue_repository.dart';
import '../../../data/repositories/ai_analysis_queue_bus.dart';
import '../../../data/services/ai_analysis_queue_runner.dart';

class AiTaskQueuePage extends StatefulWidget {
  const AiTaskQueuePage({super.key});

  @override
  State<AiTaskQueuePage> createState() => _AiTaskQueuePageState();
}

class _AiTaskQueuePageState extends State<AiTaskQueuePage> {
  final _queueRepository = const AiAnalysisQueueRepository();
  final _queueRunner = const AiAnalysisQueueRunner();

  late Future<_AiTaskQueueData> _dataFuture;
  bool _isStartingQueue = false;
  String _filter = '待处理';
  final _entries = <String, Future<DiaryEntry?>>{};
  Future<DiaryEntry?> _entry(String id) =>
      _entries.putIfAbsent(id, () => const DiaryRepository().getEntryById(id));
  Timer? _refreshDebounce;
  bool _isLoadingData = false;
  bool _refreshPending = false;

  @override
  void initState() {
    super.initState();
    _isLoadingData = true;
    _dataFuture = _loadData();
    unawaited(_finishInitialLoad(_dataFuture));
    AiAnalysisQueueBus.version.addListener(_refresh);
    AiAnalysisQueueBus.progressVersion.addListener(_refresh);
  }

  Future<void> _finishInitialLoad(Future<_AiTaskQueueData> future) async {
    try {
      await future;
    } catch (_) {
      // FutureBuilder renders the load error; do not create a second
      // unhandled asynchronous error in the web runtime.
    } finally {
      _isLoadingData = false;
      if (mounted && _refreshPending) _refresh();
    }
  }

  @override
  void dispose() {
    AiAnalysisQueueBus.version.removeListener(_refresh);
    AiAnalysisQueueBus.progressVersion.removeListener(_refresh);
    _refreshDebounce?.cancel();
    super.dispose();
  }

  Future<_AiTaskQueueData> _loadData() async {
    return _AiTaskQueueData(
      snapshot: await _queueRepository.snapshotForDisplay(),
    );
  }

  void _refresh() {
    if (!mounted) return;
    _refreshPending = true;
    _refreshDebounce?.cancel();
    _refreshDebounce = Timer(const Duration(milliseconds: 250), () {
      unawaited(_refreshDataIfIdle());
    });
  }

  Future<void> _refreshAsync() async {
    _refreshPending = false;
    _refreshDebounce?.cancel();
    await _refreshDataIfIdle(force: true);
  }

  Future<void> _refreshDataIfIdle({bool force = false}) async {
    if (!mounted) return;
    if (_isLoadingData) {
      _refreshPending = true;
      return;
    }
    if (!force && !_refreshPending) return;
    _refreshPending = false;
    _isLoadingData = true;
    final future = _loadData();
    setState(() {
      _dataFuture = future;
    });
    try {
      await future;
    } catch (_) {
      // FutureBuilder renders the error from the same future.
    } finally {
      _isLoadingData = false;
      if (mounted && _refreshPending) {
        _refresh();
      }
    }
  }

  Future<void> _continueQueue() async {
    if (_isStartingQueue) return;
    setState(() {
      _isStartingQueue = true;
    });
    try {
      await _queueRepository.setPaused(false);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('开始整理')),
      );
      unawaited(_runInteractiveQueue());
      await _refreshAsync();
      if (mounted) setState(() => _isStartingQueue = false);
    } on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('启动整理失败：$error')),
      );
      setState(() {
        _isStartingQueue = false;
      });
    }
  }

  Future<void> _retryFailed() async {
    try {
      await _queueRepository.retryFailedJobs();
      await _continueQueue();
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('重试失败：$error')));
    }
  }

  Future<void> _runInteractiveQueue() async {
    try {
      await _queueRunner.processUntilIdle();
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('整理已停止：$error')),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isStartingQueue = false;
        });
        await _refreshAsync();
      }
    }
  }

  Future<void> _togglePaused(bool paused) async {
    await _queueRepository.setPaused(paused);
    if (!paused) {
      if (!_isStartingQueue) {
        setState(() {
          _isStartingQueue = true;
        });
        unawaited(_runInteractiveQueue());
      }
    }
    await _refreshAsync();
  }

  Future<void> _enqueueEmbeddingRebuild() async {
    final count = await _queueRunner.enqueueAllEmbeddingRebuild();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(count == 0 ? '没有可重建的日记' : '已加入后台整理：$count 篇日记'),
    ));
    unawaited(_runInteractiveQueue());
    await _refreshAsync();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
          title:
              Text('AI 整理进度', style: Theme.of(context).textTheme.titleLarge)),
      body: RefreshIndicator(
        onRefresh: _refreshAsync,
        child: FutureBuilder<_AiTaskQueueData>(
          future: _dataFuture,
          builder: (context, snapshot) {
            final data = snapshot.data;
            if (data == null) {
              if (snapshot.hasError)
                return Center(
                    child: Padding(
                        padding: const EdgeInsets.all(24),
                        child:
                            Column(mainAxisSize: MainAxisSize.min, children: [
                          const Icon(Icons.error_outline),
                          const SizedBox(height: 12),
                          const Text('整理记录暂时无法加载'),
                          const SizedBox(height: 8),
                          TextButton(
                              onPressed: _refreshAsync,
                              child: const Text('重新加载')),
                        ])));
              return const Center(child: CircularProgressIndicator());
            }
            final queue = data.snapshot;
            final filtered = queue.jobs
                .where((job) => switch (_filter) {
                      '待处理' =>
                        job.canRun || job.state == AiAnalysisJobState.running,
                      '失败' => job.state == AiAnalysisJobState.failed,
                      '已完成' => job.state == AiAnalysisJobState.completed,
                      _ => true,
                    })
                .toList();
            final current = queue.jobs
                    .where((j) => j.state == AiAnalysisJobState.running)
                    .firstOrNull ??
                queue.jobs.where((j) => j.canRun).firstOrNull;
            return CustomScrollView(slivers: [
              SliverPadding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                  sliver: SliverToBoxAdapter(
                      child: Center(
                          child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 1040),
                              child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    _QueueOverview(
                                        snapshot: queue,
                                        starting: _isStartingQueue,
                                        onContinue: _continueQueue,
                                        onPause: () => _togglePaused(true),
                                        onRetry: _retryFailed),
                                    const SizedBox(height: 20),
                                    if (current != null)
                                      _CurrentTask(
                                          job: current,
                                          paused: queue.isPaused,
                                          entry: _entry(current.entryId)),
                                    if (queue.batches.isNotEmpty) ...[
                                      const SizedBox(height: 16),
                                      Card(
                                          child: ExpansionTile(
                                              title: const Text('整理批次'),
                                              subtitle: Text(
                                                  '${queue.batches.length} 个批次'),
                                              children: [
                                            for (final batch in queue.batches)
                                              Padding(
                                                  padding:
                                                      const EdgeInsets.all(16),
                                                  child:
                                                      _BatchLine(batch: batch))
                                          ])),
                                    ],
                                    const SizedBox(height: 24),
                                    Text('任务记录',
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleLarge),
                                    const SizedBox(height: 4),
                                    Text('包含队列中保存的历史记录；每项日记或总结只计一次。',
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall),
                                    const SizedBox(height: 12),
                                    Wrap(spacing: 8, runSpacing: 8, children: [
                                      for (final label in [
                                        '待处理',
                                        '失败',
                                        '已完成',
                                        '全部'
                                      ])
                                        ChoiceChip(
                                            labelStyle: Theme.of(context)
                                                .textTheme
                                                .bodyMedium,
                                            label: Text(
                                                '$label ${queue.jobs.where((j) => switch (label) {
                                                      '待处理' => j.canRun ||
                                                          j.state ==
                                                              AiAnalysisJobState
                                                                  .running,
                                                      '失败' => j.state ==
                                                          AiAnalysisJobState
                                                              .failed,
                                                      '已完成' => j.state ==
                                                          AiAnalysisJobState
                                                              .completed,
                                                      _ => true,
                                                    }).length}'),
                                            selected: _filter == label,
                                            onSelected: (_) =>
                                                setState(() => _filter = label))
                                    ]),
                                    const SizedBox(height: 12),
                                    if (filtered.isEmpty)
                                      const Padding(
                                          padding: EdgeInsets.all(32),
                                          child:
                                              Center(child: Text('这里暂时没有任务'))),
                                  ]))))),
              SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  sliver: SliverList.builder(
                      itemCount: filtered.length,
                      itemBuilder: (context, index) {
                        final job = filtered[index];
                        return Center(
                            child: ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 1040),
                                child: _QueueJobCard(
                                    key: ValueKey(job.id),
                                    job: job,
                                    entry: _entry(job.entryId))));
                      })),
              SliverPadding(
                  padding: const EdgeInsets.all(20),
                  sliver: SliverToBoxAdapter(
                      child: Center(
                          child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 1040),
                              child: Card(
                                  child: ExpansionTile(
                                      title: const Text('维护工具'),
                                      subtitle: const Text('用于模型变更后的索引重建'),
                                      children: [
                                    Padding(
                                        padding: const EdgeInsets.all(16),
                                        child: OutlinedButton.icon(
                                            onPressed: _enqueueEmbeddingRebuild,
                                            icon: const Icon(Icons.refresh),
                                            label: const Text('全量重建向量'))),
                                  ])))))),
            ]);
          },
        ),
      ),
    );
  }
}

class _AiTaskQueueData {
  const _AiTaskQueueData({required this.snapshot});

  final AiAnalysisQueueSnapshot snapshot;
}

class _QueueOverview extends StatelessWidget {
  const _QueueOverview(
      {required this.snapshot,
      required this.starting,
      required this.onContinue,
      required this.onPause,
      required this.onRetry});
  final AiAnalysisQueueSnapshot snapshot;
  final bool starting;
  final VoidCallback onContinue, onPause, onRetry;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final total = snapshot.jobs.length;
    final done = snapshot.completedCount;
    final fraction = total == 0 ? 0.0 : done / total;
    final running = AiAnalysisQueueRunner.isRunning && !snapshot.isPaused;
    final stats = LayoutBuilder(builder: (context, size) {
      final width = size.maxWidth < 520 ? (size.maxWidth - 16) / 3 : 150.0;
      return Wrap(spacing: 8, runSpacing: 8, children: [
        _StatTile(
            label: '运行/待处理',
            count: snapshot.runnableCount +
                snapshot.jobs
                    .where((j) => j.state == AiAnalysisJobState.running)
                    .length,
            icon: Icons.hourglass_empty,
            width: width),
        _StatTile(
            label: '已完成',
            count: done,
            icon: Icons.check_circle_outline,
            width: width),
        _StatTile(
            label: '失败',
            count: snapshot.failedCount,
            icon: Icons.error_outline,
            width: width),
      ]);
    });
    final ring = SizedBox(
        width: 120,
        height: 120,
        child: Stack(alignment: Alignment.center, children: [
          SizedBox.expand(
              child: CircularProgressIndicator(
                  value: fraction,
                  strokeWidth: 9,
                  backgroundColor: theme.colorScheme.surfaceContainerHighest)),
          Column(mainAxisSize: MainAxisSize.min, children: [
            Text('${(fraction * 100).round()}%',
                style: theme.textTheme.headlineMedium),
            const Text('记录完成率')
          ]),
        ]));
    return Card(
        color: theme.colorScheme.primaryContainer.withValues(alpha: .35),
        child: Padding(
            padding: const EdgeInsets.all(24),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('AI 整理队列', style: theme.textTheme.headlineSmall),
              const SizedBox(height: 4),
              Text(snapshot.isPaused
                  ? snapshot.jobs
                          .any((job) => job.state == AiAnalysisJobState.running)
                      ? '暂停中 · 当前任务完成后停止领取新任务'
                      : '整理已暂停，可随时继续'
                  : running
                      ? '正在后台整理，可以离开此页面'
                      : '等待继续整理'),
              const SizedBox(height: 24),
              LayoutBuilder(
                  builder: (context, size) => size.maxWidth >= 600
                      ? Row(children: [
                          ring,
                          const SizedBox(width: 32),
                          Expanded(child: stats)
                        ])
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                              Center(child: ring),
                              const SizedBox(height: 24),
                              stats
                            ])),
              const SizedBox(height: 20),
              Text('已完成 $done / $total 项 · 全部任务记录',
                  style: theme.textTheme.titleMedium),
              const SizedBox(height: 16),
              Wrap(spacing: 12, runSpacing: 8, children: [
                FilledButton.icon(
                    onPressed: starting
                        ? null
                        : running
                            ? onPause
                            : onContinue,
                    icon: Icon(running ? Icons.pause : Icons.play_arrow),
                    label: Text(starting
                        ? '启动中'
                        : running
                            ? '暂停整理'
                            : '继续整理')),
                if (snapshot.failedCount > 0)
                  OutlinedButton.icon(
                      onPressed: starting ? null : onRetry,
                      icon: const Icon(Icons.replay),
                      label: const Text('重试失败项')),
              ]),
              if (snapshot.estimatedRemainingLabel.isNotEmpty)
                Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text('预计剩余 ${snapshot.estimatedRemainingLabel}',
                        style: theme.textTheme.bodySmall)),
            ])));
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile(
      {required this.label,
      required this.count,
      required this.icon,
      required this.width});
  final String label;
  final int count;
  final IconData icon;
  final double width;
  @override
  Widget build(BuildContext context) => Container(
      width: width,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(16)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 20),
        const SizedBox(height: 8),
        Text('$count', style: Theme.of(context).textTheme.headlineSmall),
        Text(label, style: Theme.of(context).textTheme.bodySmall)
      ]));
}

bool _isDiary(AiAnalysisJob job) =>
    job.type == AiAnalysisJobType.diary ||
    job.type == AiAnalysisJobType.embeddingRebuild;
String _subject(AiAnalysisJob job, DiaryEntry? entry) {
  if (_isDiary(job)) {
    if (entry == null) return '日记已移除或正在读取';
    return '日记：${diaryQueueDisplay(entry).heading}';
  }
  final period = job.targetId.replaceFirst(RegExp(r'^(month:|year:)'), '');
  return switch (job.type) {
    AiAnalysisJobType.monthSummary => '${period.replaceFirst('-', '年')}月',
    AiAnalysisJobType.yearSummary => '$period年',
    _ => '用户画像',
  };
}

String _stateLabel(AiAnalysisJobState state) => switch (state) {
      AiAnalysisJobState.pending => '等待中',
      AiAnalysisJobState.incomplete => '待恢复',
      AiAnalysisJobState.running => '运行中',
      AiAnalysisJobState.completed => '已完成',
      AiAnalysisJobState.failed => '失败',
    };

class _CurrentTask extends StatelessWidget {
  const _CurrentTask(
      {required this.job, required this.paused, required this.entry});
  final AiAnalysisJob job;
  final bool paused;
  final Future<DiaryEntry?> entry;
  @override
  Widget build(BuildContext context) {
    final stages = switch (job.type) {
      AiAnalysisJobType.diary => [
          AiAnalysisStage.preparing,
          AiAnalysisStage.segmenting,
          AiAnalysisStage.generatingSummary,
          AiAnalysisStage.embedding,
          AiAnalysisStage.retrieving,
          AiAnalysisStage.generatingInsight,
          AiAnalysisStage.updatingMemory
        ],
      AiAnalysisJobType.embeddingRebuild => [
          AiAnalysisStage.preparing,
          AiAnalysisStage.generatingSummary,
          AiAnalysisStage.embedding
        ],
      AiAnalysisJobType.userProfile => [
          AiAnalysisStage.preparing,
          AiAnalysisStage.generatingSummary
        ],
      _ => [
          AiAnalysisStage.preparing,
          AiAnalysisStage.segmenting,
          AiAnalysisStage.embedding,
          AiAnalysisStage.generatingSummary
        ],
    };
    const labels = {
      AiAnalysisStage.preparing: '准备资料',
      AiAnalysisStage.segmenting: '拆分片段',
      AiAnalysisStage.generatingSummary: '生成摘要',
      AiAnalysisStage.embedding: '相似记忆索引',
      AiAnalysisStage.retrieving: '检索记忆',
      AiAnalysisStage.generatingInsight: '日记洞察',
      AiAnalysisStage.updatingMemory: '更新记忆'
    };
    return Card(
        child: Padding(
            padding: const EdgeInsets.all(20),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(paused ? '待继续的任务' : '当前任务',
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 12),
              FutureBuilder<DiaryEntry?>(
                  future: entry,
                  builder: (context, value) => Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                                _isDiary(job)
                                    ? '${paused ? '待继续' : '正在整理'}${_subject(job, value.data)}'
                                    : _subject(job, value.data),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context)
                                    .textTheme
                                    .bodyMedium
                                    ?.copyWith(
                                        fontWeight: FontWeight.normal,
                                        color: Theme.of(context)
                                            .colorScheme
                                            .onSurface)),
                            if (value.data != null &&
                                diaryQueueDisplay(value.data!)
                                    .preview
                                    .isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(diaryQueueDisplay(value.data!).preview,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onSurfaceVariant)),
                            ],
                          ])),
              const SizedBox(height: 16),
              ValueListenableBuilder<AiQueueTaskProgress?>(
                  valueListenable: AiQueueProgressBus.current,
                  builder: (context, progress, _) {
                    final matches = job.state == AiAnalysisJobState.running &&
                        progress?.jobId == job.id &&
                        progress?.stage == job.currentStage.name;
                    return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(matches
                              ? '${progress!.label} · ${progress.completed}/${progress.total}${_isDiary(job) ? ' 个索引' : ' 篇日记'}'
                              : job.stageLabel),
                          if (matches && progress!.total > 0)
                            Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: LinearProgressIndicator(
                                    value:
                                        progress.completed / progress.total)),
                        ]);
                  }),
              const SizedBox(height: 16),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final stage in stages)
                  Chip(
                      labelStyle: Theme.of(context).textTheme.bodySmall,
                      avatar: Icon(
                          job.completedStages.contains(stage)
                              ? Icons.check_circle
                              : job.currentStage == stage
                                  ? Icons.autorenew
                                  : Icons.circle_outlined,
                          size: 16),
                      backgroundColor: job.currentStage == stage
                          ? Theme.of(context).colorScheme.secondaryContainer
                          : null,
                      label: Text(stage == AiAnalysisStage.generatingSummary &&
                              !_isDiary(job)
                          ? '生成总结'
                          : labels[stage]!))
              ]),
            ])));
  }
}

class _QueueJobCard extends StatefulWidget {
  const _QueueJobCard({super.key, required this.job, required this.entry});
  final AiAnalysisJob job;
  final Future<DiaryEntry?> entry;
  @override
  State<_QueueJobCard> createState() => _QueueJobCardState();
}

class _QueueJobCardState extends State<_QueueJobCard> {
  bool _showLogs = false;

  @override
  Widget build(BuildContext context) {
    final job = widget.job;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final failed = job.state == AiAnalysisJobState.failed;
    final active = job.state == AiAnalysisJobState.running;
    final accent = failed
        ? scheme.error
        : active
            ? scheme.primary
            : scheme.onSurfaceVariant;
    final logs = job.stageLogs.reversed.take(12).toList();
    final labelStyle =
        theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: FutureBuilder<DiaryEntry?>(
            future: widget.entry,
            builder: (context, value) {
              final display =
                  value.data == null ? null : diaryQueueDisplay(value.data!);
              return ExpansionTile(
                  key: PageStorageKey('queue-record-${job.id}'),
                  tilePadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                  expandedCrossAxisAlignment: CrossAxisAlignment.start,
                  shape: const Border(),
                  collapsedShape: const Border(),
                  leading: Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                          color: accent.withValues(alpha: .08),
                          borderRadius: BorderRadius.circular(12)),
                      child: Icon(_jobStateIcon(job.state),
                          color: accent, size: 20)),
                  title: Text(_subject(job, value.data),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.normal,
                          color: scheme.onSurface)),
                  subtitle: Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                    color: accent.withValues(alpha: .08),
                                    borderRadius: BorderRadius.circular(6)),
                                child: Text(_stateLabel(job.state),
                                    style:
                                        labelStyle?.copyWith(color: accent))),
                            if (job.type == AiAnalysisJobType.embeddingRebuild)
                              Text('相似记忆索引', style: labelStyle),
                          ])),
                  children: [
                    Divider(
                        height: 1,
                        color: scheme.outlineVariant.withValues(alpha: .5)),
                    const SizedBox(height: 16),
                    if (display != null && display.preview.isNotEmpty) ...[
                      Text(display.preview,
                          maxLines: 4,
                          overflow: TextOverflow.ellipsis,
                          style: labelStyle?.copyWith(height: 1.6)),
                      const SizedBox(height: 16),
                    ],
                    Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                            color: scheme.surfaceContainerHighest
                                .withValues(alpha: .35),
                            borderRadius: BorderRadius.circular(12)),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                  job.state == AiAnalysisJobState.completed
                                      ? '整理结果'
                                      : '当前进展',
                                  style: labelStyle),
                              const SizedBox(height: 6),
                              Text(job.stageLabel,
                                  style: theme.textTheme.bodyMedium),
                              if (job.batchLabel?.trim().isNotEmpty ??
                                  false) ...[
                                const SizedBox(height: 10),
                                Text('所属批次 · ${job.batchLabel}',
                                    style: labelStyle),
                              ],
                              const SizedBox(height: 10),
                              Text('最近更新 · ${_queueTime(job.updatedAt)}',
                                  style: labelStyle),
                            ])),
                    if (failed && job.lastError?.trim().isNotEmpty == true) ...[
                      const SizedBox(height: 12),
                      Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                              color:
                                  scheme.errorContainer.withValues(alpha: .35),
                              borderRadius: BorderRadius.circular(12)),
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(children: [
                                  Icon(Icons.error_outline,
                                      size: 16, color: scheme.error),
                                  const SizedBox(width: 6),
                                  Text('失败原因',
                                      style: labelStyle?.copyWith(
                                          color: scheme.error))
                                ]),
                                const SizedBox(height: 8),
                                SelectableText(job.lastError!,
                                    key:
                                        PageStorageKey('queue-error-${job.id}'),
                                    style: theme.textTheme.bodySmall?.copyWith(
                                        color: scheme.onErrorContainer,
                                        height: 1.5)),
                              ])),
                    ],
                    if (logs.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      TextButton.icon(
                          onPressed: () =>
                              setState(() => _showLogs = !_showLogs),
                          icon: Icon(
                              _showLogs ? Icons.expand_less : Icons.history,
                              size: 18),
                          label: Text(_showLogs ? '收起阶段记录' : '查看阶段记录')),
                      if (_showLogs) ...[
                        const SizedBox(height: 8),
                        for (var i = 0; i < logs.length; i++)
                          _QueueLogRow(
                              log: logs[i],
                              last: i == logs.length - 1,
                              latest: i == 0),
                        if (job.stageLogs.length > 12)
                          Padding(
                              padding: const EdgeInsets.only(top: 8, left: 20),
                              child: Text('显示最近 12 条记录', style: labelStyle)),
                      ],
                    ],
                  ]);
            }),
      ),
    );
  }
}

String _queueTime(DateTime time) {
  final local = time.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${local.year}/${two(local.month)}/${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
}

class _QueueLogRow extends StatelessWidget {
  const _QueueLogRow(
      {required this.log, required this.last, required this.latest});
  final AiAnalysisStageLog log;
  final bool last, latest;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasError = log.error?.trim().isNotEmpty ?? false;
    final color = hasError
        ? scheme.error
        : latest
            ? scheme.primary
            : scheme.outlineVariant;
    return IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(
          width: 20,
          child: Column(children: [
            const SizedBox(height: 5),
            Container(
                width: 7,
                height: 7,
                decoration:
                    BoxDecoration(color: color, shape: BoxShape.circle)),
            const SizedBox(height: 4),
            if (!last)
              Expanded(
                  child: Container(
                      width: 1,
                      color: scheme.outlineVariant.withValues(alpha: .6))),
          ])),
      Expanded(
          child: Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 16),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(log.message,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(height: 1.5, color: scheme.onSurface)),
                    const SizedBox(height: 3),
                    Text(_queueTime(log.startedAt),
                        style: theme.textTheme.labelSmall
                            ?.copyWith(color: scheme.onSurfaceVariant)),
                    if (hasError)
                      Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: SelectableText(log.error!,
                              key: PageStorageKey(
                                  'queue-log-${log.startedAt.microsecondsSinceEpoch}'),
                              style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.error, height: 1.5))),
                  ]))),
    ]));
  }
}

class _BatchLine extends StatelessWidget {
  const _BatchLine({required this.batch});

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
      ],
    );
  }
}

String _jobTypeLabel(AiAnalysisJobType type) {
  switch (type) {
    case AiAnalysisJobType.diary:
      return '日记';
    case AiAnalysisJobType.embeddingRebuild:
      return '相似记忆索引';
    case AiAnalysisJobType.monthSummary:
      return '月总结';
    case AiAnalysisJobType.yearSummary:
      return '年总结';
    case AiAnalysisJobType.userProfile:
      return '画像';
  }
}

IconData _jobStateIcon(AiAnalysisJobState state) {
  switch (state) {
    case AiAnalysisJobState.pending:
    case AiAnalysisJobState.incomplete:
      return Icons.schedule;
    case AiAnalysisJobState.running:
      return Icons.autorenew;
    case AiAnalysisJobState.completed:
      return Icons.check_circle_outline;
    case AiAnalysisJobState.failed:
      return Icons.error_outline;
  }
}
