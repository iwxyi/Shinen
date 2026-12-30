import 'dart:convert';

import 'package:idb_shim/idb_browser.dart' as idb;

import '../models/diary_entry.dart';
import 'diary_storage_backend.dart';

const _records = 'records';
Future<DiaryStorage>? _opening;

Future<DiaryStorage> openDiaryStorage() async {
  try {
    return await (_opening ??= _open());
  } on Object {
    _opening = null;
    rethrow;
  }
}

Future<DiaryStorage> _open() async {
  final factory = idb.idbFactoryNative;
  final database = await factory.open(
    'shinen-diary',
    version: 2,
    onUpgradeNeeded: (event) {
      final database = event.database;
      if (!database.objectStoreNames.contains('dates')) {
        database.createObjectStore('dates').createIndex('day', 'day');
      }
      if (!database.objectStoreNames.contains(_records)) {
        database.createObjectStore(_records);
      }
    },
  );
  database.onVersionChange.listen((_) {
    database.close();
    _opening = null;
  });
  return _IndexedDiaryStorage(database);
}

class _IndexedDiaryStorage implements DiaryStorage, DiaryOrderIndex, DiaryCreationIndex {
  const _IndexedDiaryStorage(this.database);

  @override
  Future<List<DateTime>> creationTimes(List<String> ids) async {
    final store = database.transaction('dates', 'readonly').objectStore('dates');
    final rows = await Future.wait(ids.map((id) => store.getObject(id)));
    return [
      for (final row in rows.whereType<Map>().where((r) => r['inferredTime'] != true))
        if (row['createdAtMicros'] case final int micros)
          DateTime.fromMicrosecondsSinceEpoch(micros),
    ];
  }

  final idb.Database database;

  @override
  Future<String?> read(String key) async {
    final transaction = database.transaction(_records, 'readonly');
    return await transaction.objectStore(_records).getObject(key) as String?;
  }

  @override
  Future<Map<String, String>> readMany(Iterable<String> keys) async {
    final requested = keys.toList();
    if (requested.isEmpty) return {};
    final transaction = database.transaction(_records, 'readonly');
    final store = transaction.objectStore(_records);
    final values = await Future.wait(requested.map(store.getObject));
    await transaction.completed;
    return {
      for (var i = 0; i < requested.length; i++)
        if (values[i] case final String value) requested[i]: value,
    };
  }

  @override
  Future<List<String>> keysWithPrefix(String prefix) async {
    final transaction = database.transaction(_records, 'readonly');
    final store = transaction.objectStore(_records);
    final last = prefix.codeUnitAt(prefix.length - 1);
    final end =
        prefix.substring(0, prefix.length - 1) + String.fromCharCode(last + 1);
    return (await store
            .getAllKeys(idb.KeyRange.bound(prefix, end, false, true)))
        .cast<String>();
  }

  @override
  Future<Map<String, String>> dates(String start, String end) async {
    final rows = await _dateRows(start, end);
    return {
      for (final (index, key) in rows[0].indexed)
        key as String: (rows[1][index] as Map)['day'] as String,
    };
  }

  Future<List<List<Object?>>> _dateRows(String start, String end) {
    final transaction = database.transaction('dates', 'readonly');
    final index = transaction.objectStore('dates').index('day');
    final range = idb.KeyRange.bound(start, end, false, true);
    return Future.wait([index.getAllKeys(range), index.getAll(range)]);
  }

  @override
  Future<Map<String, DiaryEntryOrder>> readEntryOrder(List<String> ids) async {
    final requested = ids.toSet();
    final rows = await _dateRows('0000-01-01', '9999-12-32');
    final order = <String, DiaryEntryOrder>{};
    for (final (index, key) in rows[0].indexed) {
      if (!requested.contains(key)) continue;
      final row = rows[1][index] as Map;
      order[key as String] = (
        day: row['day'] as String,
        createdAt: row['createdAtMicros'] is int
            ? DateTime.fromMicrosecondsSinceEpoch(row['createdAtMicros'] as int)
            : null,
      );
    }
    final shared = entriesOnSharedDays(
        ids, order.map((id, order) => MapEntry(id, order.day)));
    final missing = shared.where((id) => order[id]!.createdAt == null).toList();
    for (var offset = 0; offset < missing.length; offset += 64) {
      final page =
          missing.sublist(offset, (offset + 64).clamp(0, missing.length));
      await _fillLegacyCreationTimes(page, order);
    }
    return order;
  }

  // Each page reads the authoritative diary and updates just its local date
  // index in one transaction. A concurrent edit can't publish stale metadata.
  Future<void> _fillLegacyCreationTimes(
      List<String> ids, Map<String, DiaryEntryOrder> order) async {
    final transaction =
        database.transactionList([_records, 'dates'], 'readwrite');
    final records = transaction.objectStore(_records);
    final dates = transaction.objectStore('dates');
    final values = await Future.wait(
        ids.map((id) => records.getObject('diary.entries.$id')));
    final writes = <Future<Object?>>[];
    for (final (index, id) in ids.indexed) {
      final raw = values[index] as String?;
      if (raw == null) {
        order.remove(id);
        continue;
      }
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final row = _dateRecord(json);
      final micros = row['createdAtMicros'];
      if (json['id'] == id && micros is int) {
        order[id] = (
          day: row['day'] as String,
          createdAt: DateTime.fromMicrosecondsSinceEpoch(micros),
        );
        writes.add(dates.put(row, id));
      } else {
        final entry = DiaryEntry.fromJson(json);
        if (entry.id == id) {
          order[id] = (day: row['day'] as String, createdAt: entry.createdAt);
        }
      }
    }
    await Future.wait([transaction.completed, ...writes]);
  }

  @override
  Future<void> write(Map<String, String?> changes) async {
    if (changes.isEmpty) return;
    await compareAndWrite({}, changes);
  }

  @override
  Future<bool> compareAndWrite(
      Map<String, String?> expected, Map<String, String?> changes) async {
    final records = diaryRecordChanges(changes);
    final dates = {
      for (final change in diaryEntryChanges(changes))
        change.key: change.value == null
            ? null
            : _dateRecord(jsonDecode(change.value!) as Map<String, dynamic>)
    };
    final transaction =
        database.transactionList([_records, 'dates'], 'readwrite');
    final store = transaction.objectStore(_records);
    final matches = await Future.wait([
      for (final item in expected.entries)
        store.getObject(item.key).then((value) => value == item.value),
    ]);
    if (matches.contains(false)) {
      await transaction.completed;
      return false;
    }
    await SearchDelta.track(records, (key) async => await store.getObject(key) as String?);
    await Future.wait([
      transaction.completed,
      for (final date in dates.entries)
        if (date.value case final row?)
          transaction.objectStore('dates').put(row, date.key)
        else
          transaction.objectStore('dates').delete(date.key),
      for (final change in records.entries)
        if (change.value case final value?)
          store.put(value, change.key)
        else
          store.delete(change.key),
    ]);
    return true;
  }
}

Map<String, Object> _dateRecord(Map<String, dynamic> entry) {
  final original = DateTime.tryParse(entry['createdAt']?.toString() ?? '');
  final createdAt = original ??
      DateTime.tryParse(entry['updatedAt']?.toString() ?? '');
  return {
    'day': entry['date'].toString().substring(0, 10),
    if (original == null) 'inferredTime': true,
    if (createdAt != null) 'createdAtMicros': createdAt.microsecondsSinceEpoch,
  };
}
