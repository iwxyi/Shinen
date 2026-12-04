import 'package:idb_shim/idb_browser.dart' as idb;

const _store = 'dates';
Future<idb.Database>? _database;
Future<void>? _population;
int _generation = 0;

void invalidateDiaryDateIndex() {
  _generation++;
  _population = null;
}

Future<void> updateDiaryDates(Map<String, String?> changes) async {
  final population = _population;
  if (population == null || changes.isEmpty) return;
  try {
    await population;
    if (!identical(population, _population)) return;
    final database = await _database!;
    final transaction = database.transaction(_store, 'readwrite');
    final store = transaction.objectStore(_store);
    await Future.wait([
      transaction.completed,
      for (final change in changes.entries)
        if (change.value case final day?)
          store.put({'day': day}, change.key)
        else
          store.delete(change.key),
    ]);
  } catch (_) {
    invalidateDiaryDateIndex();
  }
}

Future<idb.Database> _open() async {
  return idb.idbFactoryNative.open(
    'shinen-diary-index',
    version: 1,
    onUpgradeNeeded: (event) {
      final database = event.database;
      database.createObjectStore(_store).createIndex('day', 'day');
    },
  );
}

Future<void> _populate(idb.Database database, Map<String, String> dates) async {
  final transaction = database.transaction(_store, 'readwrite');
  final store = transaction.objectStore(_store);
  await Future.wait([
    transaction.completed,
    store.clear(),
    for (final entry in dates.entries)
      store.put({'day': entry.value}, entry.key),
  ]);
}

Future<List<String>?> indexedDiaryIds(
  String start,
  String end,
  Future<Map<String, String>> Function() loadDates,
) async {
  try {
    final generation = _generation;
    final database = await (_database ??= _open());
    await (_population ??=
        loadDates().then((dates) => _populate(database, dates)));
    final transaction = database.transaction(_store, 'readonly');
    final cursors = await transaction
        .objectStore(_store)
        .index('day')
        .openCursor(
            range: idb.KeyRange.bound(start, end, false, true),
            autoAdvance: true)
        .map((cursor) => cursor.primaryKey as String)
        .toList();
    return generation == _generation ? cursors : null;
  } catch (_) {
    invalidateDiaryDateIndex();
    return null;
  }
}

Future<Map<String, int>?> indexedDiaryDayCounts(
  String start,
  String end,
  Future<Map<String, String>> Function() loadDates,
) async {
  try {
    final generation = _generation;
    final database = await (_database ??= _open());
    await (_population ??=
        loadDates().then((dates) => _populate(database, dates)));
    final transaction = database.transaction(_store, 'readonly');
    final counts = <String, int>{};
    await for (final cursor in transaction.objectStore(_store).index('day')
        .openKeyCursor(
          range: idb.KeyRange.bound(start, end, false, true),
          autoAdvance: true,
        )) {
      final day = cursor.key as String;
      counts.update(day, (count) => count + 1, ifAbsent: () => 1);
    }
    return generation == _generation ? counts : null;
  } catch (_) {
    invalidateDiaryDateIndex();
    return null;
  }
}
