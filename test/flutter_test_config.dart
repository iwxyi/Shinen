import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/data/repositories/diary_storage_backend.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  setUp(() => DiaryRepository.useStorageForTesting(TestDiaryStorage()));
  await testMain();
}

class TestDiaryStorage implements DiaryStorage {
  final _records = <String, String>{};
  final _dates = <String, String>{};

  @override
  Future<String?> read(String key) async => _records[key];

  @override
  Future<Map<String, String>> readMany(Iterable<String> keys) async => {
        for (final key in keys)
          if (_records[key] case final value?) key: value,
      };

  @override
  Future<List<String>> keysWithPrefix(String prefix) async =>
      _records.keys.where((key) => key.startsWith(prefix)).toList();

  @override
  Future<Map<String, String>> dates(String start, String end) async => {
        for (final item in _dates.entries)
          if (item.value.compareTo(start) >= 0 && item.value.compareTo(end) < 0)
            item.key: item.value,
      };

  @override
  Future<void> write(Map<String, String?> changes) async {
    await compareAndWrite({}, changes);
  }

  @override
  Future<bool> compareAndWrite(
      Map<String, String?> expected, Map<String, String?> changes) async {
    if (expected.entries.any((item) => _records[item.key] != item.value))
      return false;
    final dates = diaryDateChanges(changes);
    final records = diaryRecordChanges(changes);
    await SearchDelta.track(records, read);
    for (final item in records.entries) {
      if (item.value case final value?) {
        _records[item.key] = value;
      } else {
        _records.remove(item.key);
      }
    }
    for (final item in dates.entries) {
      if (item.value case final day?) {
        _dates[item.key] = day;
      } else {
        _dates.remove(item.key);
      }
    }
    return true;
  }
}
