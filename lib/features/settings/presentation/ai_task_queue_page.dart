import 'dart:async';
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:trace_stone/core/widgets/ai_queue_retry_countdown.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/widgets/animated_queue_progress.dart';
import '../../../data/models/ai_analysis_job.dart';
import '../../../data/models/diary_entry.dart';
import '../../../data/utils/diary_queue_display.dart';
import '../../../data/repositories/diary_repository.dart';
import '../../../data/repositories/ai_analysis_queue_repository.dart';
import '../../../data/repositories/ai_analysis_queue_bus.dart';
import '../../../data/services/ai_analysis_queue_runner.dart';
import '../../diary/presentation/diary_preview_dialog.dart';
import 'settings_tool_tiles.dart';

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
      concurrency: await _queueRepository.concurrencyLimit(),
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
      await _queueRunner.prepareToContinue();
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

  Future<void> _changeDiaryIgnore(AiAnalysisJob job) async {
    final restore = job.state == AiAnalysisJobState.ignored;
    try {
      final changed = restore
          ? await _queueRepository.retryJob(job.id)
          : await _queueRepository.ignoreFailedDiary(job.id);
      if (changed == null || !mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(restore ? '已重新加入整理' : '已忽略这篇日记的整理'),
      ));
      if (!await _queueRepository.isPaused()) {
        unawaited(_runInteractiveQueue());
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('无法更新任务：$error')),
      );
    } finally {
      if (mounted) await _refreshAsync();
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

  Future<void> _chooseThreadLimit() async {
    final current = await _queueRepository.concurrencyLimit();
    if (!mounted) return;
    final selected = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('线程上限'),
        children: [
          for (var limit = 1;
              limit <= AiAnalysisQueueRepository.maxConcurrency;
              limit++)
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(limit),
              child: Semantics(
                selected: limit == current,
                child: Row(
                  children: [
                    Expanded(child: Text('$limit 线程')),
                    if (limit == current) const Icon(Icons.check, size: 20),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
    if (selected != null) await _queueRepository.setConcurrencyLimit(selected);
  }

  Future<void> _repairMissingDiaries() async {
    if (_isStartingQueue) return;
    setState(() => _isStartingQueue = true);
    try {
      await _queueRepository.setPaused(true);
      await AiAnalysisQueueRunner.waitUntilIdle();
      final count =
          await _queueRunner.enqueueAllDailyAnalysis(onlyMissing: true);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content:
              Text(count == 0 ? '没有漏排的日记' : '已补齐 $count 篇待整理日记。继续后开始整理。')));
      await _refreshAsync();
    } on Object catch (error) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('无法补齐日记队列：$error')));
    } finally {
      if (mounted) setState(() => _isStartingQueue = false);
    }
  }

  Future<void> _rebuildQueue() async {
    if (_isStartingQueue) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('重建整理队列'),
        content:
            const Text('根据现有日记和 AI 资料重新排队，替换旧任务与进度记录。日记和已有分析会保留，队列会暂停，等你手动继续。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('重建队列'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _isStartingQueue) return;
    setState(() => _isStartingQueue = true);
    try {
      final count = await _queueRunner.rebuildQueue();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content:
            Text(count == 0 ? '队列已重建，目前没有待整理任务' : '已重新安排 $count 项任务。继续后开始整理。'),
      ));
      await _refreshAsync();
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('无法重建整理队列：$error')),
        );
      }
    } finally {
      if (mounted) setState(() => _isStartingQueue = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(DiaryQueueTile.title,
            style: Theme.of(context).textTheme.titleLarge),
        actions: [
          PopupMenuButton<String>(
            key: const ValueKey('ai-queue-concurrency'),
            tooltip: '更多选项',
            icon: const Icon(Icons.more_vert),
            onSelected: (action) => switch (action) {
              'threadLimit' => _chooseThreadLimit(),
              'rebuildQueue' => _rebuildQueue(),
              _ => _repairMissingDiaries(),
            },
            itemBuilder: (context) => const [
              PopupMenuItem(
                value: 'threadLimit',
                child: Text('线程上限'),
              ),
              PopupMenuItem(
                value: 'repairMissingDiaries',
                child: Text('补齐缺失日记'),
              ),
              PopupMenuItem(
                value: 'rebuildQueue',
                child: Text('重建整理队列'),
              ),
            ],
          ),
        ],
      ),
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
            final filtered = queue.jobs.where((job) => _matchesFilter(job, _filter)).toList();
            final runningJobs = queue.runningJobs;
            final waitingJob =
                (!queue.isPaused ? queue.nextScheduledRetry : null) ??
                    queue.currentJob ??
                    queue.jobs.where((job) => job.canRun).firstOrNull;
            final displayedJobs = runningJobs.isNotEmpty
                ? runningJobs
                : [if (waitingJob != null) waitingJob];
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
                                        concurrency: data.concurrency,
                                        onContinue: _continueQueue,
                                        onPause: () => _togglePaused(true),
                                        onRetry: _retryFailed),
                                    const SizedBox(height: 20),
                                    for (final job in displayedJobs)
                                      _CurrentTask(
                                        key:
                                            ValueKey('queue-current-${job.id}'),
                                        job: job,
                                        paused: queue.isPaused,
                                        entry: _entry(job.entryId),
                                      ),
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
                                        '已忽略',
                                        '已完成',
                                        '全部'
                                      ])
                                        ChoiceChip(
                                            labelStyle: Theme.of(context)
                                                .textTheme
                                                .bodyMedium,
                                            label: Text(
                                                '$label ${queue.jobs.where((job) => _matchesFilter(job, label)).length}'),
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
                                    entry: _entry(job.entryId),
                                    onChangeIgnore: () => _changeDiaryIgnore(job))));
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
  const _AiTaskQueueData({required this.snapshot, required this.concurrency});

  final int concurrency;

  final AiAnalysisQueueSnapshot snapshot;
}

class _QueueOverview extends StatelessWidget {
  const _QueueOverview(
      {required this.snapshot,
      required this.starting,
      required this.concurrency,
      required this.onContinue,
      required this.onPause,
      required this.onRetry});
  final AiAnalysisQueueSnapshot snapshot;
  final bool starting;
  final int concurrency;
  final VoidCallback onContinue, onPause, onRetry;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final total = snapshot.jobs.length - snapshot.ignoredCount;
    final done = snapshot.completedCount;
    final fraction = total == 0 ? 0.0 : done / total;
    final waitingForRetry =
        !snapshot.isPaused && snapshot.nextScheduledRetry != null;
    final hasScheduledRetry = snapshot.nextScheduledRetry != null;
    final runningCount = snapshot.runningJobs.length;
    final running = (runningCount > 0 || AiAnalysisQueueRunner.isRunning) &&
        !snapshot.isPaused;
    final canPause = running || waitingForRetry;
    final status = snapshot.isPaused
        ? '整理已暂停'
        : waitingForRetry && runningCount == 0
            ? '等待自动重试'
            : running
                ? '运行中 $runningCount/$concurrency'
                : '等待继续整理';
    final stats = Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(
        child: _QueueStat(
          label: '运行/待处理',
          count: snapshot.runnableCount + runningCount,
        ),
      ),
      Expanded(child: _QueueStat(label: '已完成', count: done)),
      Expanded(
        child: _QueueStat(
          label: '失败',
          count: snapshot.failedCount,
          emphasis: snapshot.failedCount > 0 ? theme.colorScheme.error : null,
        ),
      ),
    ]);
    final ring = SizedBox(
        width: 96,
        height: 96,
        child: Stack(alignment: Alignment.center, children: [
          SizedBox.expand(
            child: AnimatedQueueProgress(
              value: fraction,
              builder: (value) => CircularProgressIndicator(
                value: value,
                strokeWidth: 7,
                backgroundColor: theme.colorScheme.surfaceContainerHighest,
                semanticsLabel: '记录完成率',
                semanticsValue: '${(fraction * 100).round()}%',
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text('${(fraction * 100).round()}%',
                    style: theme.textTheme.titleLarge),
                Text('记录完成率', style: theme.textTheme.bodySmall),
              ]),
            ),
          ),
        ]));
    return Card(
        color: theme.colorScheme.primaryContainer.withValues(alpha: .35),
        child: Padding(
            padding: const EdgeInsets.all(20),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(
                children: [
                  Expanded(
                    child: Text(status, style: theme.textTheme.headlineSmall),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: starting
                        ? null
                        : canPause
                            ? onPause
                            : onContinue,
                    icon: Icon(canPause ? Icons.pause : Icons.play_arrow),
                    label: Text(starting
                        ? '启动中'
                        : canPause
                            ? '暂停整理'
                            : '继续整理'),
                  ),
                ],
              ),
              if (snapshot.isPaused && runningCount > 0)
                Text('已开始的任务会继续收尾', style: theme.textTheme.bodySmall),
              if (!snapshot.isPaused && AiAnalysisQueueRunner.pausedWorkers > 0)
                Text(
                  '本轮有 ${AiAnalysisQueueRunner.pausedWorkers} 个线程已暂停，可在失败项中查看原因',
                  style: theme.textTheme.bodySmall,
                ),
              const SizedBox(height: 12),
              Divider(height: 1, color: theme.colorScheme.outlineVariant),
              const SizedBox(height: 16),
              LayoutBuilder(
                  builder: (context, size) => size.maxWidth >=
                          120 +
                              250 *
                                  MediaQuery.textScalerOf(context).scale(12) /
                                  12
                      ? Row(children: [
                          ring,
                          const SizedBox(width: 24),
                          Expanded(child: stats)
                        ])
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                              Center(child: ring),
                              const SizedBox(height: 16),
                              stats
                            ])),
              if (snapshot.failedCount > 0 || hasScheduledRetry)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: OutlinedButton.icon(
                      onPressed: starting ? null : onRetry,
                      icon: const Icon(Icons.replay),
                      label: Text(hasScheduledRetry ? '立即重试' : '重试失败项'),
                    ),
                  ),
                ),
              if (concurrency == 1 &&
                  snapshot.estimatedRemainingLabel.isNotEmpty)
                Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text('预计剩余 ${snapshot.estimatedRemainingLabel}',
                        style: theme.textTheme.bodySmall)),
            ])));
  }
}

class _QueueStat extends StatelessWidget {
  const _QueueStat({required this.label, required this.count, this.emphasis});
  final String label;
  final int count;
  final Color? emphasis;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(children: [
        Text('$count',
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall?.copyWith(
              color: emphasis,
              fontFeatures: const [FontFeature.tabularFigures()],
            )),
        const SizedBox(height: 2),
        Text(label,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            )),
      ]),
    );
  }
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

Widget _subjectTitle(
  BuildContext context,
  AiAnalysisJob job,
  DiaryEntry? entry, {
  String prefix = '',
}) {
  final label = '$prefix${_subject(job, entry)}';
  if (_isDiary(job) && entry != null) {
    return DiaryPreviewLink(entryId: entry.id, title: label);
  }
  return Text(
    label,
    maxLines: 2,
    overflow: TextOverflow.ellipsis,
    style: Theme.of(context).textTheme.bodyMedium,
  );
}

bool _matchesFilter(AiAnalysisJob job, String filter) => switch (filter) {
      '待处理' => job.canRun || job.state == AiAnalysisJobState.running,
      '失败' => job.state == AiAnalysisJobState.failed,
      '已忽略' => job.state == AiAnalysisJobState.ignored,
      '已完成' => job.state == AiAnalysisJobState.completed,
      _ => true,
    };

String _stateLabel(AiAnalysisJobState state) => switch (state) {
      AiAnalysisJobState.pending => '等待中',
      AiAnalysisJobState.incomplete => '待恢复',
      AiAnalysisJobState.running => '运行中',
      AiAnalysisJobState.completed => '已完成',
      AiAnalysisJobState.failed => '失败',
      AiAnalysisJobState.ignored => '已忽略',
    };

class _CurrentTask extends StatelessWidget {
  const _CurrentTask(
      {super.key,
      required this.job,
      required this.paused,
      required this.entry});
  final AiAnalysisJob job;
  final bool paused;
  final Future<DiaryEntry?> entry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final running = job.state == AiAnalysisJobState.running;
    final retrying = !paused && job.canRun && job.nextRetryAt != null;
    final stages = job.plannedStages;
    final status = running
        ? '运行中'
        : retrying
            ? '等待重试的任务'
            : paused
                ? '待继续的任务'
                : '待处理';
    const labels = {
      AiAnalysisStage.preparing: '准备资料',
      AiAnalysisStage.segmenting: '拆分片段',
      AiAnalysisStage.generatingSummary: '生成摘要',
      AiAnalysisStage.embedding: '相似记忆索引',
      AiAnalysisStage.retrieving: '检索记忆',
      AiAnalysisStage.generatingInsight: '分析日记',
      AiAnalysisStage.updatingMemory: '更新记忆'
    };
    return Card(
        child: Padding(
            padding: const EdgeInsets.all(20),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(
                  flex: 3,
                  child: FutureBuilder<DiaryEntry?>(
                    future: entry,
                    builder: (context, value) => _subjectTitle(
                      context,
                      job,
                      value.data,
                      prefix: !_isDiary(job) || retrying
                          ? ''
                          : paused
                              ? '待继续'
                              : running
                                  ? '正在整理'
                                  : '待整理',
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Flexible(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Text(status,
                        textAlign: TextAlign.end,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: running
                              ? theme.colorScheme.primary
                              : theme.colorScheme.onSurfaceVariant,
                        )),
                  ),
                ),
              ]),
              const SizedBox(height: 6),
              if (retrying) ...[
                AiQueueRetryCountdown(job: job),
                const SizedBox(height: 12),
              ],
              ValueListenableBuilder<Map<String, AiQueueTaskProgress>>(
                  valueListenable: AiQueueProgressBus.byJob,
                  builder: (context, progressByJob, _) {
                    final progress = progressByJob[job.id];
                    final matches = job.state == AiAnalysisJobState.running &&
                        progress?.jobId == job.id &&
                        progress?.stage == job.currentStage.name;
                    final analyzing = running &&
                        job.currentStage == AiAnalysisStage.generatingInsight;
                    return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (analyzing)
                            _DiaryAnalysisStatus(
                              startedAt: job.updatedAt,
                              label: matches ? progress!.label : null,
                            )
                          else
                            Text(
                              matches
                                  ? '${progress!.label} · ${progress.completed}/${progress.total}${_isDiary(job) ? ' 个索引' : ' 篇日记'}'
                                  : job.stageLabel,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          if (matches && progress!.total > 0)
                            Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: AnimatedQueueProgress(
                                  key: ValueKey(progress.stage),
                                  value: progress.completed / progress.total,
                                  builder: (value) =>
                                      LinearProgressIndicator(value: value),
                                )),
                        ]);
                  }),
              const SizedBox(height: 10),
              Wrap(spacing: 3, runSpacing: 6, children: [
                for (final stage in stages)
                  _StageArrow(
                    label: stage == AiAnalysisStage.generatingSummary &&
                            !_isDiary(job)
                        ? '生成总结'
                        : labels[stage]!,
                    current: job.currentStage == stage,
                    completed: job.completedStages.contains(stage),
                    first: stage == stages.first,
                    last: stage == stages.last,
                  ),
              ]),
            ])));
  }
}

class _DiaryAnalysisStatus extends StatefulWidget {
  const _DiaryAnalysisStatus({required this.startedAt, required this.label});

  final DateTime startedAt;
  final String? label;

  @override
  State<_DiaryAnalysisStatus> createState() => _DiaryAnalysisStatusState();
}

class _DiaryAnalysisStatusState extends State<_DiaryAnalysisStatus> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _updateTimer();
  }

  @override
  void didUpdateWidget(covariant _DiaryAnalysisStatus oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.label == null) != (widget.label == null)) _updateTimer();
  }

  void _updateTimer() {
    _timer?.cancel();
    _timer = widget.label == null
        ? null
        : Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final label = widget.label;
    final elapsed = DateTime.now().difference(widget.startedAt).inSeconds;
    final seconds = elapsed < 0 ? 0 : elapsed;
    final time = '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
    final theme = Theme.of(context);
    return Text(
      label == null ? '等待确认任务状态' : '$label · 已用时 $time',
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }
}

class _StageArrow extends StatelessWidget {
  const _StageArrow({
    required this.label,
    required this.current,
    required this.completed,
    required this.first,
    required this.last,
  });

  final String label;
  final bool current;
  final bool completed;
  final bool first;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (fill, ink, status) = switch ((current, completed)) {
      (true, _) => (colors.primary, colors.onPrimary, '当前阶段'),
      (_, true) => (
          colors.secondaryContainer,
          colors.onSecondaryContainer,
          '已完成',
        ),
      _ => (colors.surfaceContainer, colors.onSurfaceVariant, '待执行'),
    };
    return Semantics(
      label: '$label，$status',
      excludeSemantics: true,
      child: ClipPath(
        clipper: _StageArrowClip(first: first, last: last),
        clipBehavior: Clip.antiAlias,
        child: AnimatedContainer(
          duration: AppMotion.duration(context, AppMotion.response),
          curve: AppMotion.settle,
          color: fill,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(color: ink),
          ),
        ),
      ),
    );
  }
}

class _StageArrowClip extends CustomClipper<Path> {
  const _StageArrowClip({required this.first, required this.last});

  final bool first;
  final bool last;

  @override
  Path getClip(Size size) {
    const tip = 4.5;
    const inset = 3.0;
    final shoulder = last ? size.width : size.width - tip;
    final corners = [
      Offset.zero,
      Offset(shoulder, 0),
      if (!last) Offset(size.width, size.height / 2),
      Offset(shoulder, size.height),
      Offset(0, size.height),
      if (!first) Offset(tip, size.height / 2),
    ];
    final path = Path();
    for (var i = 0; i < corners.length; i++) {
      final corner = corners[i];
      final incoming = corners[(i - 1) % corners.length] - corner;
      final outgoing = corners[(i + 1) % corners.length] - corner;
      final start = corner + incoming * (inset / incoming.distance);
      final end = corner + outgoing * (inset / outgoing.distance);
      if (i == 0) {
        path.moveTo(start.dx, start.dy);
      } else {
        path.lineTo(start.dx, start.dy);
      }
      path.quadraticBezierTo(corner.dx, corner.dy, end.dx, end.dy);
    }
    return path..close();
  }

  @override
  bool shouldReclip(_StageArrowClip oldClipper) =>
      first != oldClipper.first || last != oldClipper.last;
}

class _QueueJobCard extends StatefulWidget {
  const _QueueJobCard({super.key, required this.job, required this.entry,
    required this.onChangeIgnore});
  final AiAnalysisJob job;
  final Future<DiaryEntry?> entry;
  final VoidCallback onChangeIgnore;
  @override
  State<_QueueJobCard> createState() => _QueueJobCardState();
}

class _QueueJobCardState extends State<_QueueJobCard> {
  bool _showLogs = false;
  bool _expanded = false;
  bool _loadedExpansion = false;
  String get _expansionId => 'queue-record-${widget.job.id}';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loadedExpansion) return;
    _expanded = PageStorage.maybeOf(context)
            ?.readState(context, identifier: _expansionId) ==
        true;
    _loadedExpansion = true;
  }

  void _toggleDetails() {
    setState(() => _expanded = !_expanded);
    PageStorage.maybeOf(context)
        ?.writeState(context, _expanded, identifier: _expansionId);
  }

  @override
  Widget build(BuildContext context) {
    final job = widget.job;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final failed = job.state == AiAnalysisJobState.failed;
    final ignored = job.state == AiAnalysisJobState.ignored;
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
              final entry = value.data;
              return Column(
                  key: PageStorageKey('queue-record-${job.id}'),
                  children: [
                    ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 8),
                      onTap: _toggleDetails,
                      leading: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                              color: accent.withValues(alpha: .08),
                              borderRadius: BorderRadius.circular(12)),
                          child: Icon(_jobStateIcon(job.state),
                              color: accent, size: 20)),
                      title: _isDiary(job) && entry != null && display != null
                          ? Row(children: [
                              const Text('日记：'),
                              Flexible(
                                child: DiaryPreviewLink(
                                  entryId: entry.id,
                                  title: display.heading,
                                  inline: true,
                                ),
                              ),
                            ])
                          : _subjectTitle(context, job, entry),
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        IconButton(
                          onPressed: _toggleDetails,
                          tooltip: _expanded ? '收起任务详情' : '展开任务详情',
                          icon: Icon(_expanded ? Icons.expand_less : Icons.expand_more),
                        ),
                        if (job.type == AiAnalysisJobType.diary && (failed || ignored))
                          PopupMenuButton<bool>(
                            tooltip: '任务操作',
                            icon: const Icon(Icons.more_vert),
                            onSelected: (_) => widget.onChangeIgnore(),
                            itemBuilder: (_) => [
                              PopupMenuItem(value: true, child: Text(ignored ? '取消忽略并重试' : '忽略')),
                            ],
                          ),
                      ]),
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
                                        style: labelStyle?.copyWith(
                                            color: accent))),
                                if (job.type ==
                                    AiAnalysisJobType.embeddingRebuild)
                                  Text('相似记忆索引', style: labelStyle),
                              ])),
                    ),
                    AnimatedSize(
                      duration: AppMotion.duration(context, AppMotion.response),
                      curve: AppMotion.settle,
                      alignment: Alignment.topCenter,
                      child: !_expanded
                          ? const SizedBox.shrink()
                          : Padding(
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Divider(
                                      height: 1,
                                      color: scheme.outlineVariant
                                          .withValues(alpha: .5)),
                                  const SizedBox(height: 16),
                                  if (display != null &&
                                      display.preview.isNotEmpty) ...[
                                    Text(display.preview,
                                        maxLines: 4,
                                        overflow: TextOverflow.ellipsis,
                                        style:
                                            labelStyle?.copyWith(height: 1.6)),
                                    const SizedBox(height: 16),
                                  ],
                                  Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.all(14),
                                      decoration: BoxDecoration(
                                          color: scheme.surfaceContainerHighest
                                              .withValues(alpha: .35),
                                          borderRadius:
                                              BorderRadius.circular(12)),
                                      child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                                job.state ==
                                                        AiAnalysisJobState
                                                            .completed
                                                    ? '整理结果'
                                                    : '当前进展',
                                                style: labelStyle),
                                            const SizedBox(height: 6),
                                            Text(job.stageLabel,
                                                style:
                                                    theme.textTheme.bodyMedium),
                                            if (job.canRun &&
                                                job.nextRetryAt != null) ...[
                                              const SizedBox(height: 8),
                                              AiQueueRetryCountdown(job: job),
                                            ],
                                            if (job.batchLabel
                                                    ?.trim()
                                                    .isNotEmpty ??
                                                false) ...[
                                              const SizedBox(height: 10),
                                              Text('所属批次 · ${job.batchLabel}',
                                                  style: labelStyle),
                                            ],
                                            const SizedBox(height: 10),
                                            Text(
                                                '最近更新 · ${_queueTime(job.updatedAt)}',
                                                style: labelStyle),
                                          ])),
                                  if ((failed || ignored) &&
                                      job.lastError?.trim().isNotEmpty ==
                                          true) ...[
                                    const SizedBox(height: 12),
                                    Container(
                                        width: double.infinity,
                                        padding: const EdgeInsets.all(14),
                                        decoration: BoxDecoration(
                                            color: scheme.errorContainer
                                                .withValues(alpha: .35),
                                            borderRadius:
                                                BorderRadius.circular(12)),
                                        child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Row(children: [
                                                Icon(Icons.error_outline,
                                                    size: 16,
                                                    color: scheme.error),
                                                const SizedBox(width: 6),
                                                Text('失败原因',
                                                    style: labelStyle?.copyWith(
                                                        color: scheme.error))
                                              ]),
                                              const SizedBox(height: 8),
                                              SelectableText(job.lastError!,
                                                  key: PageStorageKey(
                                                      'queue-error-${job.id}'),
                                                  style: theme
                                                      .textTheme.bodySmall
                                                      ?.copyWith(
                                                          color: scheme
                                                              .onErrorContainer,
                                                          height: 1.5)),
                                            ])),
                                  ],
                                  if (logs.isNotEmpty) ...[
                                    const SizedBox(height: 8),
                                    TextButton.icon(
                                        onPressed: () => setState(
                                            () => _showLogs = !_showLogs),
                                        icon: Icon(
                                            _showLogs
                                                ? Icons.expand_less
                                                : Icons.history,
                                            size: 18),
                                        label: Text(
                                            _showLogs ? '收起阶段记录' : '查看阶段记录')),
                                    if (_showLogs) ...[
                                      const SizedBox(height: 8),
                                      for (var i = 0; i < logs.length; i++)
                                        _QueueLogRow(
                                            log: logs[i],
                                            last: i == logs.length - 1,
                                            latest: i == 0),
                                      if (job.stageLogs.length > 12)
                                        Padding(
                                            padding: const EdgeInsets.only(
                                                top: 8, left: 20),
                                            child: Text('显示最近 12 条记录',
                                                style: labelStyle)),
                                    ],
                                  ],
                                ],
                              ),
                            ),
                    ),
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
        AnimatedQueueProgress(
          key: ValueKey(batch.id),
          value: batch.progress,
          builder: (value) =>
              LinearProgressIndicator(value: value, minHeight: 3),
        ),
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
    case AiAnalysisJobState.ignored:
      return Icons.remove_circle_outline;
  }
}
