import 'dart:async';

/// Serializes the AI pipeline's shared index reads, repairs and commits.
class AiQueueStorage {
  static Future<void>? _tail;

  static Future<T> run<T>(Future<T> Function() action) async {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    if (previous != null) await previous;
    try {
      return await action();
    } finally {
      if (identical(_tail, done.future)) _tail = null;
      done.complete();
    }
  }
}
