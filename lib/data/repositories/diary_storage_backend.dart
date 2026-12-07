import 'dart:convert';

import 'package:uuid/uuid.dart';

abstract interface class DiaryStorage {
  Future<String?> read(String key);
  Future<Map<String, String>> readMany(Iterable<String> keys);
  Future<List<String>> keysWithPrefix(String prefix);
  Future<void> write(Map<String, String?> changes);
  Future<bool> compareAndWrite(
      Map<String, String?> expected, Map<String, String?> changes);
  Future<Map<String, String>> dates(String start, String end);
}

Map<String, String?> diaryDateChanges(Map<String, String?> changes) {
  return {
    for (final change in changes.entries)
      if (change.key.startsWith('diary.entries.'))
        change.key.substring('diary.entries.'.length): change.value == null
            ? null
            : (jsonDecode(change.value!) as Map<String, dynamic>)['date']
                .toString()
                .substring(0, 10),
  };
}

Map<String, String?> diaryRecordChanges(Map<String, String?> changes) {
  final result = Map<String, String?>.of(changes);
  for (final change in changes.entries) {
    if (!change.key.startsWith('diary.trash.') &&
        !change.key.startsWith('diary.recovery.')) continue;
    final id = base64Url.encode(utf8.encode(change.key));
    // Cloud replay supplies its own mirror to avoid echoing remote writes.
    if (changes.containsKey('sync.aux.value.$id')) continue;
    result['sync.aux.value.$id'] = jsonEncode(change.value);
    result['sync.aux.pending.$id'] = const Uuid().v4();
    result['sync.aux.native.$id'] = result['sync.aux.pending.$id'];
  }

  for (final change in changes.entries) {
    if (!change.key.startsWith('diary.entries.')) continue;
    final id = change.key.substring('diary.entries.'.length);
    final marker = jsonEncode({
      'id': id,
      'revision': const Uuid().v4(),
      'deleted': change.value == null,
    });
    result.putIfAbsent('diary.sync.pending.$id', () => marker);
    result['diary.sync.deleted.$id'] = change.value == null ? marker : null;
  }
  return result;
}
