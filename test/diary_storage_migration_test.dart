import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/data/repositories/diary_storage.dart';
import 'package:trace_stone/data/repositories/diary_storage_io.dart';
import 'package:trace_stone/data/repositories/diary_storage_migration.dart';

class InterruptedStorage implements DiaryStorage {
  InterruptedStorage(this.delegate);
  final DiaryStorage delegate;
  var batches = 0;
  var reads = 0;
  @override
  Future<String?> read(String key) {
    reads++;
    return delegate.read(key);
  }

  @override
  Future<Map<String, String>> readMany(Iterable<String> keys) {
    final requested = keys.toList();
    reads += requested.length;
    return delegate.readMany(requested);
  }

  @override
  Future<List<String>> keysWithPrefix(String prefix) =>
      delegate.keysWithPrefix(prefix);
  @override
  Future<Map<String, String>> dates(String start, String end) =>
      delegate.dates(start, end);
  @override
  Future<bool> compareAndWrite(
          Map<String, String?> expected, Map<String, String?> changes) =>
      delegate.compareAndWrite(expected, changes);

  @override
  Future<void> write(Map<String, String?> changes) async {
    if (++batches == 3) throw StateError('Simulated interruption');
    await delegate.write(changes);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('archives damaged trash before cleanup without blocking healthy diaries',
      () async {
    final entry = DiaryEntry(
        id: 'healthy',
        date: DateTime(2026, 12, 3),
        createdAt: DateTime(2026, 12, 3),
        updatedAt: DateTime(2026, 12, 3),
        content: '保留正常日记',
        location: '',
        weather: '',
        temperature: null);
    final invalid = <String, Object>{
      'diary.trash.broken-json': '{broken',
      'diary.trash.wrong-type': <String>['corrupted'],
      'diary.trash.invalid-entry': jsonEncode({
        'entry': {'id': 'invalid-entry', 'date': 'bad'}
      }),
    };
    SharedPreferences.setMockInitialValues({
      'diary.entries.healthy': jsonEncode(entry.toJson()),
      'diary.trash.index': invalid.keys.toList(),
      ...invalid,
    });
    const repository = DiaryRepository();
    final storage = await repository.synchronizationStorage();
    final prefs = await SharedPreferences.getInstance();
    expect((await repository.getEntryById(entry.id))?.content, entry.content);
    expect(await repository.listTrashEntries(), isEmpty);
    for (final item in invalid.entries) {
      expect(
          jsonDecode((await storage
              .read('migration.preferences.rejected.${item.key}'))!),
          {'value': item.value});
      expect(prefs.containsKey(item.key), isFalse);
    }
    await migrateDiaryPreferences(prefs, storage);
    expect((await repository.listEntryDates()).keys, [entry.id]);
  });
  test('does not switch or delete originals when an active diary is damaged',
      () async {
    SharedPreferences.setMockInitialValues({'diary.entries.broken': '{broken'});
    await expectLater(const DiaryRepository().synchronizationStorage(),
        throwsFormatException);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('diary.entries.broken'), '{broken');
  });
  test(
      '356 samples migrate, resume, update, trash, restore and retain legacy data',
      () async {
    sqfliteFfiInit();
    final database = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(
            version: 2,
            onCreate: (db, _) async {
              await db.execute(
                  'CREATE TABLE records (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
              await db.execute(
                  'CREATE TABLE dates (id TEXT PRIMARY KEY, day TEXT NOT NULL)');
              await db.execute('CREATE INDEX dates_day ON dates(day)');
            }));
    addTearDown(database.close);
    final storage = SqliteDiaryStorage(database);
    final sample = jsonDecode(
        await File('samples/import/diary-scenarios-100k.json')
            .readAsString()) as Map;
    final rows = sample['entries'] as List;
    expect(rows, hasLength(356));
    final legacy = <String, Object>{};
    final entries = <DiaryEntry>[];
    for (var i = 0; i < rows.length; i++) {
      final entry = DiaryEntry.fromJson({
        ...rows[i] as Map<String, dynamic>,
        'id': 'sample-$i',
        'createdAt': '2026-01-01T12:00:00.000',
        'updatedAt': '2026-01-01T12:00:00.000',
      });
      entries.add(entry);
      legacy['diary.entries.${entry.id}'] = jsonEncode(entry.toJson());
    }
    legacy['diary.recovery.draft.with.dots'] = jsonEncode({
      ...entries.first.toJson(),
      'id': 'draft.with.dots',
    });
    legacy['diary.trash.old-trash'] = jsonEncode({
      'entry': {...entries.first.toJson(), 'id': 'old-trash'},
      'deletedAt': DateTime.now().toIso8601String(),
    });
    SharedPreferences.setMockInitialValues(legacy);
    final prefs = await SharedPreferences.getInstance();
    await expectLater(
        migrateDiaryPreferences(prefs, InterruptedStorage(storage)),
        throwsStateError);
    expect(await storage.read('migration.preferences.v2.complete'), isNull);
    await expectLater(
        removeLegacyDiaryCopies(prefs, storage), throwsStateError);
    expect(prefs.getString('diary.entries.sample-0'), isNotNull);
    expect((await storage.keysWithPrefix('diary.entries.')).length, 128);
    await migrateDiaryPreferences(prefs, storage);
    await migrateDiaryPreferences(prefs, storage);
    final repository = DiaryRepository(storage: storage);
    for (final record in legacy.entries) {
      expect(prefs.get(record.key), record.value);
    }
    await prefs.setString('settings.theme', 'dark');
    await prefs.setString('diary.media.test', 'attachment');
    await prefs.setString('diary.insights.test', 'analysis');
    await prefs.setStringList(
        'diary.entries.index', entries.map((entry) => entry.id).toList());
    await removeLegacyDiaryCopies(prefs, storage);
    await removeLegacyDiaryCopies(prefs, storage);
    for (final key in legacy.keys) {
      expect(prefs.get(key), isNull);
    }
    expect(prefs.get('diary.entries.index'), isNull);
    expect(prefs.getString('settings.theme'), 'dark');
    expect(prefs.getString('diary.media.test'), 'attachment');
    expect(prefs.getString('diary.insights.test'), 'analysis');
    expect(
        await storage.read('migration.preferences.cleanup.v1.complete'), '1');
    final countedStorage = InterruptedStorage(storage);
    final indexedRepository = DiaryRepository(storage: countedStorage);
    expect(await indexedRepository.listEntryDates(), hasLength(356));
    final expectedYearCounts = <String, int>{};
    for (final entry in entries.where((entry) => entry.date.year == 2025)) {
      expectedYearCounts.update(entry.dayKey, (count) => count + 1,
          ifAbsent: () => 1);
    }
    expect(await indexedRepository.countEntriesByDayForYear(2025),
        expectedYearCounts);
    expect(countedStorage.reads, 0);
    final latestMonth =
        entries.map((entry) => entry.dayKey.substring(0, 7)).toList()..sort();
    final subset =
        await indexedRepository.listEntriesFromMonth(latestMonth.last);
    expect(
        subset.length,
        entries
            .where((entry) => entry.dayKey.startsWith(latestMonth.last))
            .length);
    expect(countedStorage.reads, subset.length);
    final migrated = await repository.listEntries();
    expect(migrated, hasLength(356));
    for (final entry in entries) {
      expect(
          (await repository.getEntryById(entry.id))!.toJson(), entry.toJson());
    }
    expect(await repository.getRecoverySnapshot('draft.with.dots'), isNotNull);
    expect((await repository.listTrashEntries()).single.entry.id, 'old-trash');
    final changed = DiaryEntry.fromJson({
      ...entries.first.toJson(),
      'date': '2026-06-15T00:00:00.000',
      'content': 'Updated sample',
      'updatedAt': DateTime.now().toIso8601String(),
    });
    await repository.saveEntry(changed);
    expect(
        (await repository.getEntriesForDate(DateTime(2026, 6, 15)))
            .map((e) => e.id),
        contains(changed.id));
    final counts = await repository.countEntriesByDayForYear(2026);
    final before = counts['2026-06-15']!;
    final pendingBefore =
        await storage.read('diary.sync.pending.${changed.id}');
    expect(pendingBefore, isNotNull);
    await repository.moveToTrash(changed.id);
    expect(await storage.read('diary.sync.deleted.${changed.id}'), isNotNull);
    expect(
        await storage.compareAndWrite(
          {'diary.sync.pending.${changed.id}': pendingBefore},
          {'diary.sync.pending.${changed.id}': null},
        ),
        isFalse);
    expect(await repository.getEntryById(changed.id), isNull);
    expect((await repository.countEntriesByDayForYear(2026))['2026-06-15'] ?? 0,
        before - 1);
    await repository.restoreFromTrash(changed.id);
    expect(
        (await repository.getEntryById(changed.id))!.content, 'Updated sample');
    expect((await repository.countEntriesByDayForYear(2026))['2026-06-15'],
        before);
    expect(await repository.listEntries(), hasLength(356));
    expect(await storage.read('diary.sync.deleted.${changed.id}'), isNull);
    final auxiliary = await repository.exportAuxiliaryRecords();
    await repository.deleteRecoverySnapshot('draft.with.dots');
    await repository.restoreAuxiliaryRecords(auxiliary);
    expect((await repository.getRecoverySnapshot('draft.with.dots'))!.id,
        'draft.with.dots');
    expect((await repository.recordCounts())['trash'], 1);
    await migrateDiaryPreferences(prefs, storage);
    expect(
        (await repository.getEntryById(changed.id))!.content, 'Updated sample');
    for (final item in legacy.entries) {
      expect(prefs.get(item.key), isNull);
    }
  });
}
