import 'dart:async';

import 'package:flutter/material.dart';

import '../../data/models/ai_analysis_job.dart';
import '../constants/retry_backoff.dart';

class AiQueueRetryCountdown extends StatefulWidget {
  const AiQueueRetryCountdown({super.key, required this.job});

  final AiAnalysisJob job;

  @override
  State<AiQueueRetryCountdown> createState() => _AiQueueRetryCountdownState();
}

class _AiQueueRetryCountdownState extends State<AiQueueRetryCountdown> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _startTimer();
  }

  @override
  void didUpdateWidget(covariant AiQueueRetryCountdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.job.nextRetryAt != widget.job.nextRetryAt) _startTimer();
  }

  void _startTimer() {
    _timer?.cancel();
    final retryAt = widget.job.nextRetryAt;
    if (retryAt == null || !retryAt.isAfter(DateTime.now())) return;
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!retryAt.isAfter(DateTime.now())) timer.cancel();
      setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final retryAt = widget.job.nextRetryAt;
    if (retryAt == null) return const SizedBox.shrink();
    final milliseconds = retryAt.difference(DateTime.now()).inMilliseconds;
    final seconds = (milliseconds / 1000).ceil();
    final remaining = Duration(seconds: seconds);
    final countdown = switch (seconds) {
      <= 0 => '即将继续',
      >= 3600 => '等待 ${remaining.inHours} 小时 ${remaining.inMinutes % 60} 分钟',
      >= 60 =>
        '等待 ${remaining.inMinutes}:${(seconds % 60).toString().padLeft(2, '0')}',
      _ => '等待 $seconds 秒',
    };
    final attempt = widget.job.retryCount;
    final label =
        attempt == 0 || widget.job.lastError?.startsWith('上次任务中断') == true
            ? '等待恢复'
            : attempt <= RetryBackoff.quickAttemptCount
                ? '自动重试 $attempt/${RetryBackoff.quickAttemptCount}'
                : '定时重试 · 第 $attempt 次';
    final time = TimeOfDay.fromDateTime(retryAt.toLocal()).format(context);
    return Text('$label · $countdown · 下次尝试 $time');
  }
}
