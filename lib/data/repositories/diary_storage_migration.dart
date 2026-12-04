import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/diary_entry.dart';
import 'diary_storage.dart';

const _completeKey = 'migration.preferences.v2.complete';
const _batchSize = 64;

Future<void> migrateDiaryPreferences(
  SharedPreferences preferences,
  DiaryStorage storage,
) async {
  if (await storage.read(_completeKey) == '1') return;

  final keys = preferences.getKeys().where(_isDiaryRecord).toList()..sort();
  final sourceKeys = keys.toSet();
  final pending = <String, String>{};
  final records = <String, String>{};
  final rejected = <String, String>{};
  for (final key in keys) {
    String raw;
    try {
      raw = _legacyRecord(preferences, key);
    } on Object {
      // Invalid trash must not prevent opening otherwise healthy diaries.
      // Archive the original value in the same database before legacy cleanup.
      // Active diaries and recovery drafts remain strict to avoid data loss.
      if (!key.startsWith('diary.trash.')) rethrow;
      final archiveKey = 'migration.preferences.rejected.$key';
      final archived = jsonEncode({'value': preferences.get(key)});
      rejected[archiveKey] = archived;
      pending[archiveKey] = archived;
      continue;
    }
    records[key] = raw;
    final json = jsonDecode(raw) as Map<String, dynamic>;
    final entryJson = key.startsWith('diary.trash.') && json['entry'] is Map
        ? json['entry'] as Map<String, dynamic>
        : json;
    final entry = DiaryEntry.fromJson(entryJson);
    final storedId = key.substring(key.indexOf('.', 6) + 1);
    if (storedId != entry.id) {
      throw FormatException('Legacy diary ID does not match its key: $key');
    }
    pending[key] = raw;
    if (pending.length >= _batchSize) {
      await storage.write(pending);
      pending.clear();
    }
  }
  await storage.write(pending);

  for (final prefix in ['diary.entries.', 'diary.trash.', 'diary.recovery.']) {
    final staged = await storage.keysWithPrefix(prefix);
    await storage.write({
      for (final key in staged)
        if (!records.containsKey(key)) key: null,
    });
  }

  final verifiedDates = await storage.dates('0000-01-01', '9999-12-32');
  var activeCount = 0;
  for (final item in rejected.entries) {
    if (await storage.read(item.key) != item.value) {
      throw StateError('Rejected legacy record was not archived: ${item.key}');
    }
  }
  for (final key in records.keys) {
    if (await storage.read(key) != records[key] ||
        _legacyRecord(preferences, key) != records[key]) {
      throw StateError('Diary migration verification failed: $key');
    }
    if (key.startsWith('diary.entries.')) {
      activeCount++;
      final entry = DiaryEntry.fromJson(
          jsonDecode(_legacyRecord(preferences, key)) as Map<String, dynamic>);
      if (verifiedDates[entry.id] != entry.dayKey) {
        throw StateError('Diary date index verification failed: $key');
      }
    }
  }
  if (verifiedDates.length != activeCount) {
    throw StateError('Diary date index count verification failed');
  }
  final currentKeys = preferences.getKeys().where(_isDiaryRecord).toSet();
  if (currentKeys.length != sourceKeys.length ||
      !currentKeys.containsAll(sourceKeys)) {
    throw StateError('Legacy diary data changed during migration');
  }
  await storage.write({_completeKey: '1'});
}

bool _isDiaryRecord(String key) {
  if (key == 'diary.entries.index' || key == 'diary.trash.index') return false;
  return key.startsWith('diary.entries.') ||
      key.startsWith('diary.trash.') ||
      key.startsWith('diary.recovery.');
}

String _legacyRecord(SharedPreferences preferences, String key) {
  final raw = preferences.get(key);
  if (raw is! String) {
    throw FormatException('Invalid legacy diary record: $key');
  }
  final json = jsonDecode(raw) as Map<String, dynamic>;
  final entry = key.startsWith('diary.trash.') && json['entry'] is Map
      ? json['entry'] as Map<String, dynamic>
      : json;
  final storedId = key.substring(key.indexOf('.', 6) + 1);
  final missingId = entry['id'] == null;
  if (missingId) entry['id'] = storedId;
  final decoded = DiaryEntry.fromJson(entry);
  if (decoded.id != storedId) {
    throw FormatException('Legacy diary ID does not match its key: $key');
  }
  return missingId ? jsonEncode(json) : raw;
}

/// Runs after the verified database migration, including for existing installs.
Future<void> removeLegacyDiaryCopies(
  SharedPreferences preferences,
  DiaryStorage storage,
) async {
  const cleanupKey = 'migration.preferences.cleanup.v1.complete';
  if (await storage.read(cleanupKey) == '1') return;
  if (await storage.read(_completeKey) != '1') {
    throw StateError('Legacy cleanup requires a verified diary migration');
  }
  final keys = preferences
      .getKeys()
      .where((key) =>
          _isDiaryRecord(key) ||
          key == 'diary.entries.index' ||
          key == 'diary.trash.index')
      .toList();
  for (final key in keys) {
    if (!await preferences.remove(key)) {
      throw StateError('Could not remove legacy diary copy: $key');
    }
  }
  await storage.write({cleanupKey: '1'});
}
