import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

class AppErrorReport {
  const AppErrorReport({
    required this.error,
    required this.stackTrace,
    required this.source,
    required this.occurredAt,
  });

  final Object error;
  final StackTrace stackTrace;
  final String source;
  final DateTime occurredAt;

  String get diagnosticText => [
        'TraceStone error report',
        'time=${occurredAt.toIso8601String()}',
        'source=$source',
        'error=$error',
        'stackTrace=$stackTrace',
      ].join('\n');
}

class AppErrorReporter {
  AppErrorReporter._();

  static final ValueNotifier<AppErrorReport?> latest =
      ValueNotifier<AppErrorReport?>(null);
  static AppErrorReport? _pending;
  static bool _scheduled = false;

  static void install() {
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      report(
        details.exception,
        details.stack ?? StackTrace.current,
        source: 'Flutter framework',
      );
    };
    PlatformDispatcher.instance.onError = (error, stackTrace) {
      report(error, stackTrace, source: 'Platform dispatcher');
      return true;
    };
    ErrorWidget.builder = (details) {
      report(
        details.exception,
        details.stack ?? StackTrace.current,
        source: 'Widget build',
      );
      return _ErrorFallback(message: details.exceptionAsString());
    };
  }

  static void report(
    Object error,
    StackTrace stackTrace, {
    required String source,
  }) {
    final report = AppErrorReport(
      error: error,
      stackTrace: stackTrace,
      source: source,
      occurredAt: DateTime.now(),
    );
    final scheduler = SchedulerBinding.instance;
    if (scheduler.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      _pending = report;
      if (_scheduled) return;
      _scheduled = true;
      scheduler.addPostFrameCallback((_) {
        _scheduled = false;
        final pending = _pending;
        _pending = null;
        if (pending != null) latest.value = pending;
      });
      return;
    }
    _pending = null;
    latest.value = report;
  }

  static void clear() {
    _pending = null;
    latest.value = null;
  }
}

class _ErrorFallback extends StatelessWidget {
  const _ErrorFallback({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          '页面发生错误：$message',
          style:
              TextStyle(color: Theme.of(context).colorScheme.onErrorContainer),
        ),
      ),
    );
  }
}
