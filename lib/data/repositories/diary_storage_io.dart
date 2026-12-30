import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart' as sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'diary_storage_backend.dart';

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
  final directory = await getApplicationSupportDirectory();
  await directory.create(recursive: true);
  final useFfi = Platform.isWindows || Platform.isLinux;
  if (useFfi) sqfliteFfiInit();
  final factory = useFfi ? databaseFactoryFfi : sqflite.databaseFactory;
  final database = await factory.openDatabase(
    '${directory.path}${Platform.pathSeparator}shinen-diary.sqlite',
    options: OpenDatabaseOptions(
      version: 2,
      onCreate: (database, _) async {
        await database.execute(
          'CREATE TABLE records (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
        );
        await _createDates(database);
      },
      onUpgrade: (database, oldVersion, _) async {
        if (oldVersion < 2) await _createDates(database);
      },
    ),
  );
  return SqliteDiaryStorage(database);
}

class SqliteDiaryStorage implements DiaryStorage, DiaryCreationIndex {
  const SqliteDiaryStorage(this.database);

  @override
  Future<List<DateTime>> creationTimes(List<String> ids) async {
    if (ids.isEmpty) return [];
    final rows = await database.rawQuery('''
      SELECT CASE WHEN json_valid(value) THEN json_extract(value, '\$.createdAt')
      END AS stamp FROM records
      WHERE key IN (${List.filled(ids.length, '?').join(',')})
    ''', [for (final id in ids) 'diary.entries.$id']);
    return [
      for (final row in rows)
        if (DateTime.tryParse(row['stamp']?.toString() ?? '') case final time?)
          time.toLocal(),
    ];
  }

  final Database database;
  static const _readChunkSize = 128 * 1024;

  @override
  Future<String?> read(String key) async {
    final rows = await database.rawQuery('''
      SELECT CASE WHEN length(CAST(value AS BLOB)) <= $_readChunkSize
        THEN value END AS small FROM records WHERE key = ?
    ''', [key]);
    if (rows.isEmpty) return null;
    if (rows.single['small'] case final String small) return small;
    return database
        .transaction((tx) async => (await _readPage(tx, [key]))[key]);
  }

  @override
  Future<Map<String, String>> readMany(Iterable<String> keys) async {
    final requested = keys.toSet().toList();
    final result = <String, String>{};
    await database.transaction((transaction) async {
      for (var offset = 0; offset < requested.length; offset += 400) {
        final page = requested.skip(offset).take(400).toList();
        result.addAll(await _readPage(transaction, page));
      }
    });
    return result;
  }

  Future<Map<String, String>> _readPage(
      DatabaseExecutor transaction, List<String> keys) async {
    final rows = await transaction.rawQuery('''
      SELECT key,
        CASE WHEN length(CAST(value AS BLOB)) <= $_readChunkSize THEN value END AS small,
        length(CAST(value AS BLOB)) AS size
      FROM records WHERE key IN (${List.filled(keys.length, '?').join(',')})
    ''', keys);
    final result = <String, String>{};
    for (final row in rows) {
      final key = row['key'] as String;
      if (row['small'] case final String small) {
        result[key] = small;
      } else {
        // Android's CursorWindow cannot return an entire large image snapshot.
        final buffer = BytesBuilder(copy: false);
        final size = row['size'] as int;
        for (var offset = 1; offset <= size; offset += _readChunkSize) {
          final slice = await transaction.rawQuery(
              'SELECT substr(CAST(value AS BLOB), ?, ?) AS part FROM records WHERE key = ?',
              [offset, _readChunkSize, key]);
          buffer.add(slice.single['part'] as Uint8List);
        }
        result[key] = utf8.decode(buffer.takeBytes());
      }
    }
    return result;
  }

  @override
  Future<List<String>> keysWithPrefix(String prefix) async {
    final last = prefix.codeUnitAt(prefix.length - 1);
    final end =
        prefix.substring(0, prefix.length - 1) + String.fromCharCode(last + 1);
    final rows = await database.query(
      'records',
      columns: ['key'],
      where: 'key >= ? AND key < ?',
      whereArgs: [prefix, end],
    );
    return rows.map((row) => row['key'] as String).toList();
  }

  @override
  Future<Map<String, String>> dates(String start, String end) async {
    final rows = await database.query('dates',
        where: 'day >= ? AND day < ?',
        whereArgs: [start, end],
        orderBy: 'day DESC, id');
    return {for (final row in rows) row['id'] as String: row['day'] as String};
  }

  @override
  Future<void> write(Map<String, String?> changes) async {
    if (changes.isEmpty) return;
    await compareAndWrite({}, changes);
  }

  @override
  Future<bool> compareAndWrite(
      Map<String, String?> expected, Map<String, String?> changes) {
    final records = diaryRecordChanges(changes);
    final dates = diaryDateChanges(changes);
    return database.transaction((transaction) async {
      const pageSize = 64;
      final keys = expected.keys.toList(growable: false);
      for (var offset = 0; offset < keys.length; offset += pageSize) {
        final page =
            keys.sublist(offset, (offset + pageSize).clamp(0, keys.length));
        final values = await _readPage(transaction, page);
        if (page.any((key) => values[key] != expected[key])) return false;
      }
      await SearchDelta.track(records,
          (key) async => (await _readPage(transaction, [key]))[key]);
      final batch = transaction.batch();
      for (final change in records.entries) {
        if (change.value case final value?) {
          batch.insert('records', {'key': change.key, 'value': value},
              conflictAlgorithm: ConflictAlgorithm.replace);
        } else {
          batch.delete('records', where: 'key = ?', whereArgs: [change.key]);
        }
      }
      for (final date in dates.entries) {
        if (date.value case final day?) {
          batch.insert('dates', {'id': date.key, 'day': day},
              conflictAlgorithm: ConflictAlgorithm.replace);
        } else {
          batch.delete('dates', where: 'id = ?', whereArgs: [date.key]);
        }
      }
      await batch.commit(noResult: true);
      return true;
    });
  }
}

Future<void> _createDates(Database database) async {
  await database
      .execute('CREATE TABLE dates (id TEXT PRIMARY KEY, day TEXT NOT NULL)');
  await database.execute('CREATE INDEX dates_day ON dates(day)');
}
