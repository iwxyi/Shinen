abstract final class RetryBackoff {
  static const _quickDelays = [
    Duration(seconds: 1),
    Duration(seconds: 5),
    Duration(seconds: 30),
    Duration(minutes: 3),
    Duration(minutes: 15),
  ];

  static int get quickAttemptCount => _quickDelays.length;

  /// [failures] counts consecutive failed attempts, starting at one.
  /// A provider's Retry-After can extend the wait.
  static Duration delayFor(int failures, {Duration? retryAfter}) {
    final delay = failures > quickAttemptCount
        ? const Duration(hours: 1)
        : _quickDelays[(failures - 1).clamp(0, quickAttemptCount - 1)];
    return retryAfter != null && retryAfter > delay ? retryAfter : delay;
  }
}
