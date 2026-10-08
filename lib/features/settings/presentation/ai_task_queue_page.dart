import 'dart:async';

import 'package:flutter/material.dart';

import '../../../data/models/ai_analysis_job.dart';
import '../../../data/repositories/ai_analysis_queue_repository.dart';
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
  Timer? _queuePollTimer;
  Timer? _refreshDebounce;
  bool _isLoadingData = false;
  bool _refreshPending = false;

  @override
  void initState() {
    super.initState();
    _isLoadingData = true;
    _dataFuture = _loadData();
    unawaited(_finishInitialLoad(_dataFuture));
    _queuePollTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      _refresh();
    });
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
    _queuePollTimer?.cancel();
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
      final repaired =
          await _queueRepository.enqueueMissingPeriodDependencies();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(repaired > 0 ? '已补齐 $repaired 项依赖，开始整理' : '开始整理')),
      );
      unawaited(_runInteractiveQueue());
      await _refreshAsync();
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
      await _queueRepository.enqueueMissingPeriodDependencies();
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
    if (!_isStartingQueue) {
      setState(() {
        _isStartingQueue = true;
      });
      unawaited(_runInteractiveQueue());
    }
    await _refreshAsync();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('AI 整理进度')),
      body: RefreshIndicator(
        onRefresh: _refreshAsync,
        child: FutureBuilder<_AiTaskQueueData>(
          future: _dataFuture,
          builder: (context, snapshot) {
            final data = snapshot.data;
            if (data == null) {
              return const Center(child: CircularProgressIndicator());
            }
            return ListView(
              padding: const EdgeInsets.all(20),
              children: [
                _UnifiedQueueSection(
                  snapshot: data.snapshot,
                  onContinue: _continueQueue,
                  onRebuild: _enqueueEmbeddingRebuild,
                  onPauseChanged: _togglePaused,
                  isStarting: _isStartingQueue,
                ),
              ],
            );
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

class _UnifiedQueueSection extends StatelessWidget {
  const _UnifiedQueueSection({
    required this.snapshot,
    required this.onContinue,
    required this.onRebuild,
    required this.onPauseChanged,
    required this.isStarting,
  });

  final AiAnalysisQueueSnapshot snapshot;
  final VoidCallback onContinue;
  final VoidCallback onRebuild;
  final Future<void> Function(bool paused) onPauseChanged;
  final bool isStarting;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final visibleJobs = snapshot.jobs
        .where((job) =>
            job.canRun ||
            job.state == AiAnalysisJobState.running ||
            job.state == AiAnalysisJobState.incomplete ||
            job.state == AiAnalysisJobState.failed ||
            job.state == AiAnalysisJobState.completed)
        .toList(growable: false);
    final current = snapshot.currentJob;
    final runnableCount = visibleJobs.where((job) => job.canRun).length;
    final activeCount =
        runnableCount + (current?.state == AiAnalysisJobState.running ? 1 : 0);
    final completedCount = visibleJobs
        .where((job) => job.state == AiAnalysisJobState.completed)
        .length;
    final incompleteCount = visibleJobs
        .where((job) => job.state == AiAnalysisJobState.incomplete)
        .length;
    final failedCount = visibleJobs
        .where((job) => job.state == AiAnalysisJobState.failed)
        .length;
    final progress = visibleJobs.isEmpty
        ? 0.0
        : (completedCount / visibleJobs.length).clamp(0.0, 1.0).toDouble();
    final latestJobs = visibleJobs.take(6).toList(growable: false);

    return Card(
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.auto_awesome_motion_outlined),
                const SizedBox(width: 10),
                Expanded(
                  child: Text('AI 整理队列', style: theme.textTheme.titleMedium),
                ),
                TextButton(
                  onPressed: () => onPauseChanged(!snapshot.isPaused),
                  child: Text(snapshot.isPaused ? '继续' : '暂停'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            LinearProgressIndicator(value: progress, minHeight: 4),
            const SizedBox(height: 10),
            if (visibleJobs.isEmpty)
              Text('没有正在等待的整理任务。', style: theme.textTheme.bodyMedium)
            else
              Text(
                snapshot.isPaused
                    ? '后台整理已暂停'
                    : current == null
                        ? '等待继续'
                        : '${current.stageLabel}（已运行 ${_runningDurationLabel(current)}）',
              ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _CountChip(label: '运行/待处理', count: activeCount),
                _CountChip(label: '待恢复', count: incompleteCount),
                _CountChip(label: '失败', count: failedCount),
                _CountChip(label: '已完成', count: completedCount),
              ],
            ),
            if (snapshot.estimatedRemainingLabel.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('预计剩余 ${snapshot.estimatedRemainingLabel}',
                  style: theme.textTheme.bodySmall),
            ],
            if (snapshot.batches.isNotEmpty) ...[
              const SizedBox(height: 14),
              Text('批次进度', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              for (final batch in snapshot.batches.take(4))
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _BatchLine(batch: batch),
                ),
            ],
            if (latestJobs.isNotEmpty) ...[
              const SizedBox(height: 14),
              Text('最近任务', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              for (final job in latestJobs)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _QueueJobTile(job: job),
                ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: snapshot.hasVisibleWork && !isStarting
                      ? onContinue
                      : null,
                  icon: isStarting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.play_arrow),
                  label: Text(isStarting ? '整理中' : '继续整理'),
                ),
                OutlinedButton.icon(
                  onPressed: onRebuild,
                  icon: const Icon(Icons.refresh),
                  label: const Text('全量重建向量'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _runningDurationLabel(AiAnalysisJob job) {
    final elapsed = DateTime.now().difference(job.updatedAt);
    if (elapsed.inMinutes > 0) return '${elapsed.inMinutes} 分钟';
    return '${elapsed.inSeconds.clamp(0, 59)} 秒';
  }
}

class _QueueJobTile extends StatelessWidget {
  const _QueueJobTile({required this.job});

  final AiAnalysisJob job;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(_jobStateIcon(job.state), size: 18),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            '${_jobTypeLabel(job.type)} · ${job.stageLabel}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall,
          ),
        ),
      ],
    );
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

class _CountChip extends StatelessWidget {
  const _CountChip({required this.label, required this.count});

  final String label;
  final int count;

  @override
  Widget build(BuildContext context) {
    return Chip(label: Text('$label $count'));
  }
}

String _jobTypeLabel(AiAnalysisJobType type) {
  switch (type) {
    case AiAnalysisJobType.diary:
      return '日记';
    case AiAnalysisJobType.embeddingRebuild:
      return '向量';
    case AiAnalysisJobType.monthSummary:
      return '月报';
    case AiAnalysisJobType.yearSummary:
      return '年报';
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
