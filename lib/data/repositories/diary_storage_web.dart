import 'package:idb_shim/idb_browser.dart' as idb;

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

class _IndexedDiaryStorage implements DiaryStorage {
  const _IndexedDiaryStorage(this.database);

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
    final transaction = database.transaction('dates', 'readonly');
    final index = transaction.objectStore('dates').index('day');
    final range = idb.KeyRange.bound(start, end, false, true);
    final results =
        await Future.wait([index.getAllKeys(range), index.getAll(range)]);
    return {
      for (var i = 0; i < results[0].length; i++)
        results[0][i] as String: (results[1][i] as Map)['day'] as String,
    };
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
    final dates = diaryDateChanges(changes);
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
    await Future.wait([
      transaction.completed,
      for (final date in dates.entries)
        if (date.value case final day?)
          transaction.objectStore('dates').put({'day': day}, date.key)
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
