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

typedef DiaryEntryOrder = ({String day, DateTime? createdAt});

const narrativeArchivePrefix = 'memory.threads.';
const diaryVersionPrefix = 'diary.versions.';
const nativeAuxiliaryPrefixes = [
  'diary.trash.',
  'diary.recovery.',
  diaryVersionPrefix,
  narrativeArchivePrefix
];

bool isNativeAuxiliaryKey(String key) =>
    key != 'diary.trash.index' && nativeAuxiliaryPrefixes.any(key.startsWith);

abstract interface class DiaryOrderIndex {
  Future<Map<String, DiaryEntryOrder>> readEntryOrder(List<String> ids);
}

/// Optional bounded projection. A missing timestamp is not a writing event.
abstract interface class DiaryCreationIndex {
  Future<List<DateTime>> creationTimes(List<String> ids);
}

Iterable<MapEntry<String, String?>> diaryEntryChanges(
    Map<String, String?> changes) sync* {
  const prefix = 'diary.entries.';
  for (final change in changes.entries) {
    if (change.key.startsWith(prefix)) {
      yield MapEntry(change.key.substring(prefix.length), change.value);
    }
  }
}

Map<String, String?> diaryDateChanges(Map<String, String?> changes) {
  return {
    for (final change in diaryEntryChanges(changes))
      change.key: change.value == null
          ? null
          : (jsonDecode(change.value!) as Map<String, dynamic>)['date']
              .toString()
              .substring(0, 10),
  };
}

Set<String> entriesOnSharedDays(List<String> ids, Map<String, String> days) {
  final counts = <String, int>{};
  for (final id in ids) {
    final day = days[id];
    if (day != null)
      counts.update(day, (count) => count + 1, ifAbsent: () => 1);
  }
  return {
    for (final id in ids)
      if ((counts[days[id]] ?? 0) > 1) id
  };
}

// Local only. The same transaction invalidates cached search results in
// other tabs, including edits which change neither the date nor the ID.
const diarySearchRevision = 'local.diarySearch.revision';
const threadSearchRevision = 'local.threadSearch.revision';
const observationPrefix = '${narrativeArchivePrefix}observations.v2.';

// The revision token is local to the database. Keep only a short in-memory
// chain of deltas so a missed write (e.g. another tab) forces a clean rebuild.
// An aborted transaction cannot be followed: its token never becomes current.
class SearchDelta {
  SearchDelta._(this.previous, this.ids);
  final String? previous;
  final Set<String> ids;
  static final _recent = <String, SearchDelta>{};

  static Future<void> track(Map<String, String?> records,
      Future<String?> Function(String) read) async {
    for (final (prefix, key) in const [
      ('diary.entries.', diarySearchRevision),
      (observationPrefix, threadSearchRevision),
    ]) {
      final ids = records.keys.where((k) => k.startsWith(prefix))
          .map((k) => k.substring(prefix.length)).take(129).toSet();
      if (ids.isEmpty) continue;
      final token = const Uuid().v4();
      records[key] = token;
      if (ids.length > 128) continue;
      final previous = await read(key);
      if (_recent.length >= 32) _recent.remove(_recent.keys.first);
      _recent[token] = SearchDelta._(previous, ids);
    }
  }

  static Set<String>? since(String? previous, String? current) {
    final ids = <String>{};
    while (current != previous) {
      final delta = _recent[current];
      if (delta == null) return null;
      ids.addAll(delta.ids);
      current = delta.previous;
    }
    return ids;
  }
}

Map<String, String?> diaryRecordChanges(Map<String, String?> changes) {
  final result = Map<String, String?>.of(changes);
  for (final change in changes.entries) {
    if (!isNativeAuxiliaryKey(change.key)) continue;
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
