// Opt-in benchmark for a dedicated WebDAV test directory.
// Pass SHINEN_BENCH_DAV_URL, SHINEN_BENCH_DAV_ROOT, and credentials through
// the process environment. The benchmark creates a fresh child per sample.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trace_stone/data/models/ai_analysis_job.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/models/webdav_config.dart';
import 'package:trace_stone/data/repositories/ai_analysis_queue_repository.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/data/repositories/diary_storage_io.dart';
import 'package:trace_stone/data/repositories/sync_preferences.dart' as journal;
import 'package:trace_stone/data/repositories/webdav_config_repository.dart';
import 'package:trace_stone/data/services/webdav_sync_service.dart';
import 'package:uuid/uuid.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  final env = Platform.environment;
  final url = env['SHINEN_BENCH_DAV_URL'];
  test('WebDAV text workload over real HTTP', () async {
    final endpoint = Uri.parse(url!);
    final loopback =
        endpoint.host == '127.0.0.1' || endpoint.host == 'localhost';
    final root = env['SHINEN_BENCH_DAV_ROOT'];
    if ((!loopback && endpoint.scheme != 'https') ||
        endpoint.userInfo.isNotEmpty ||
        endpoint.hasQuery ||
        endpoint.hasFragment ||
        root == null ||
        !RegExp(r'^(/[A-Za-z0-9_-]+)+$').hasMatch(root)) {
      fail(
          'An explicit WebDAV test directory and a safe endpoint are required.');
    }

    final fixture = jsonDecode(await File(env['SHINEN_BENCH_DAV_FIXTURE'] ??
            'samples/import/diary-scenarios-100k.json')
        .readAsString()) as Map<String, dynamic>;
    final withPreferences = env['SHINEN_BENCH_DAV_WITH_PREFERENCES'] == '1';
    final rows = (fixture['entries'] as List).cast<Map<String, dynamic>>();
    final entries = [
      for (final (i, row) in rows.indexed)
        DiaryEntry(
          id: 'bench-$i',
          date: DateTime.parse(row['date'] as String),
          createdAt: DateTime.utc(2026, 1, 1, 0, 0, i),
          updatedAt: DateTime.utc(2026, 1, 2),
          title: row['title'] as String?,
          content: row['content'] as String,
          location: '',
          weather: '',
          temperature: null,
        ),
    ];
    final expected = {for (final e in entries) e.id: e.toJson()};
    final queuedIds = {
      for (final e in entries)
        if (e.content.trim().isNotEmpty) e.id,
    };
    sqfliteFfiInit();
    journal.SharedPreferences.useDatabaseForTesting = true;
    addTearDown(() => journal.SharedPreferences.useDatabaseForTesting = false);

    for (var run = 0; run < 3; run++) {
      final directory = await Directory.systemTemp.createTemp('shinen-dav-');
      final separator = Platform.pathSeparator;
      final sourcePath = '${directory.path}${separator}source.sqlite';
      final restoredPath = '${directory.path}${separator}restored.sqlite';
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      messenger.setMockMethodCallHandler(pathProvider, (call) async {
        expect(call.method, 'getApplicationDocumentsDirectory');
        return directory.path;
      });
      try {
        SharedPreferences.setMockInitialValues({});
        final diary = await _openDiary(sourcePath);
        await diary.saveImportedEntries(entries);
        final secrets = _RunSecrets();
        final configs = WebDavConfigRepository(secretStore: secrets);
        final config = WebDavConfig(
          url: url,
          username: env['SHINEN_BENCH_DAV_USER'] ?? (loopback ? 'bench' : ''),
          password:
              env['SHINEN_BENCH_DAV_PASSWORD'] ?? (loopback ? 'bench' : ''),
          remoteRoot: '$root/shinen-bench-${const Uuid().v4()}',
        );
        if (!config.isConfigured) fail('Test credentials are required.');
        await configs.saveConfig(config);
        if (withPreferences) {
          final prefs = await journal.SharedPreferences.getInstance();
          await prefs.setString('theme.benchmark', 'light');
        }
        final service = WebDavSyncService(
            diaryRepository: diary, configRepository: configs);
        final times = <String, int>{};
        Future<T> measure<T>(String name, Future<T> Function() action) async {
          final timer = Stopwatch()..start();
          try {
            final result = await action();
            times[name] = timer.elapsedMicroseconds;
            return result;
          } on Object catch (error) {
            if (loopback) rethrow;
            fail('$name failed (${error.runtimeType}).');
          }
        }

        await measure('connect', () => service.testConnection(config));
        expect(await measure('firstSync', service.synchronize), isEmpty);
        expect(await measure('noChangeSync', service.synchronize), isEmpty);
        final backup = await measure('backup', service.backupAll);
        expect(backup.entryCount, entries.length);
        await journal.SharedPreferences.flush();

        SharedPreferences.setMockInitialValues({});
        final restored = await _openDiary(restoredPath);
        expect(await restored.listEntries(), isEmpty);
        await configs.saveConfig(config);
        // Time the WebDAV restore and its queue reconciliation, without running
        // the new AI jobs or sending fixture text to an AI provider.
        await const AiAnalysisQueueRepository().setPaused(true);
        final restoreService = WebDavSyncService(
            diaryRepository: restored, configRepository: configs);
        final preview =
            await measure('restorePreview', restoreService.previewRestore);
        expect(preview.invalidFiles, isEmpty);
        expect(preview.importCount, entries.length);
        expect(preview.dataItemCount, withPreferences ? 1 : 0);
        final result = await measure(
            'restoreApply', () => restoreService.restorePreview(preview));
        expect(result.importedCount, entries.length);
        expect(result.dataItemCount, withPreferences ? 1 : 0);
        await journal.SharedPreferences.flush();
        final persisted = await restored.listEntries();
        expect({for (final e in persisted) e.id: e.toJson()}, expected);
        final restoredPrefs = await journal.SharedPreferences.getInstance();
        expect(restoredPrefs.getString('theme.benchmark'),
            withPreferences ? 'light' : isNull);
        // Force a fresh hydration so the queue assertions read SQLite records.
        SharedPreferences.setMockInitialValues({});
        final jobs = await const AiAnalysisQueueRepository().listJobs();
        expect(jobs, hasLength(queuedIds.length));
        expect(jobs.map((job) => job.id).toSet(), queuedIds);
        expect(jobs.every((job) => job.state == AiAnalysisJobState.pending),
            isTrue);
        // ignore: avoid_print
        print(jsonEncode({
          'run': run + 1,
          'entries': entries.length,
          'preferences': withPreferences,
          'us': times,
        }));
      } finally {
        messenger.setMockMethodCallHandler(pathProvider, null);
        await databaseFactoryFfi.deleteDatabase(sourcePath);
        await databaseFactoryFfi.deleteDatabase(restoredPath);
        final mediaRoot = Directory('${directory.path}${separator}shinen');
        if (await mediaRoot.exists()) await mediaRoot.delete();
        await directory.delete();
      }
    }
  }, skip: url == null, timeout: const Timeout(Duration(minutes: 6)));
}

Future<DiaryRepository> _openDiary(String path) async {
  final db = await databaseFactoryFfi.openDatabase(path,
      options: OpenDatabaseOptions(
        version: 2,
        onCreate: (db, _) async {
          await db.execute(
              'CREATE TABLE records (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
          await db.execute(
              'CREATE TABLE dates (id TEXT PRIMARY KEY, day TEXT NOT NULL)');
          await db.execute('CREATE INDEX dates_day ON dates(day)');
        },
      ));
  final storage = SqliteDiaryStorage(db);
  DiaryRepository.useStorageForTesting(storage);
  await const DiaryRepository().synchronizationStorage();
  return DiaryRepository(storage: storage);
}

class _RunSecrets implements WebDavSecretStore {
  String? _value;

  @override
  Future<void> write(String key, String value) async => _value = value;

  @override
  Future<String?> read(String key) async => _value;

  @override
  Future<void> delete(String key) async => _value = null;
}
