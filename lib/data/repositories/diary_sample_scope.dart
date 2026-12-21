import 'dart:async';

import 'diary_storage_backend.dart';

/// Keeps a diagnostic run's repositories separate from the running app.
class DiarySampleScope {
  DiarySampleScope(this.storage, this.preferences);

  static final _key = Object();

  final DiaryStorage storage;
  final Map<String, Object> preferences;

  static DiarySampleScope? get current =>
      Zone.current[_key] as DiarySampleScope?;

  Future<T> run<T>(Future<T> Function() action) =>
      runZoned(action, zoneValues: {_key: this});
}
