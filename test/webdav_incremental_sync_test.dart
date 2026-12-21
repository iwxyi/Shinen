import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/data/repositories/sync_preferences.dart' as journal;
import 'package:image_picker/image_picker.dart';
import 'package:trace_stone/data/models/diary_attachment.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/models/diary_version.dart';
import 'package:trace_stone/data/models/narrative_thread.dart';
import 'package:trace_stone/data/models/webdav_config.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/data/repositories/diary_media_store.dart';
import 'package:trace_stone/data/repositories/diary_storage_backend.dart';
import 'package:trace_stone/data/repositories/memory_repository.dart';
import 'package:trace_stone/data/repositories/webdav_config_repository.dart';
import 'package:trace_stone/data/services/webdav_client_port.dart';
import 'package:trace_stone/data/services/webdav_sync_service.dart';
import 'package:trace_stone/data/services/webdav_diary_merge.dart';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trace_stone/data/repositories/diary_storage_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('import and incremental bootstrap each read 129 bodies in three calls',
      () async {
    SharedPreferences.setMockInitialValues({});
    final storage = _DiaryReadCounts(
        await const DiaryRepository().synchronizationStorage());
    final diary = DiaryRepository(storage: storage);
    final remote = _ConditionalFake();
    final config =
        WebDavConfigRepository(secretStore: _MemoryWebDavSecretStore());
    await config.saveConfig(_config());
    final sync = WebDavSyncService(
      diaryRepository: diary,
      configRepository: config,
      mediaRepository: _FakeDiaryMediaStore(),
      clientFactory: _FakeWebDavClientFactory(remote),
    );
    await diary.saveImportedEntries(List.generate(
        129,
        (index) => _entry(
            id: 'boot-$index',
            content: '首次同步 $index',
            updatedAt: DateTime.utc(2026))));
    expect(storage.entryReads, [64, 64, 1]);
    storage.entryReads.clear();

    expect(await sync.synchronize(), isEmpty);
    expect(storage.entryReads, [64, 64, 1]);
  });

  test(
      'auxiliary sync batches, resumes, deletes, rejects conflicts and downloads without uploading',
      () async {
    journal.SharedPreferences.useDatabaseForTesting = true;
    addTearDown(() => journal.SharedPreferences.useDatabaseForTesting = false);
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    Future<SqliteDiaryStorage> database() async {
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
          options: OpenDatabaseOptions(
              singleInstance: false,
              version: 2,
              onCreate: (db, _) async {
                await db.execute(
                    'CREATE TABLE records (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
                await db.execute(
                    'CREATE TABLE dates (id TEXT PRIMARY KEY, day TEXT NOT NULL)');
                await db.execute('CREATE INDEX dates_day ON dates(day)');
              }));
      addTearDown(db.close);
      return SqliteDiaryStorage(db);
    }

    final a = await database(), b = await database();
    final remote = _ConditionalFake();
    final config =
        WebDavConfigRepository(secretStore: _MemoryWebDavSecretStore());
    final saved = <String, Map<String, Object>>{};
    String? active;
    Future<void> activate(String name, SqliteDiaryStorage storage) async {
      await journal.SharedPreferences.flush();
      if (active != null) {
        final prefs = await SharedPreferences.getInstance();
        saved[active!] = {
          for (final key in prefs.getKeys()) key: prefs.get(key)!
        };
      }
      SharedPreferences.setMockInitialValues(saved[name] ?? {});
      DiaryRepository.useStorageForTesting(storage);
      active = name;
      await config.saveConfig(_config());
    }

    WebDavSyncService service(SqliteDiaryStorage storage) => WebDavSyncService(
        diaryRepository: DiaryRepository(storage: storage),
        configRepository: config,
        mediaRepository: _FakeDiaryMediaStore(),
        clientFactory: _FakeWebDavClientFactory(remote));
    final first = service(a), second = service(b);
    await activate('a', a);
    await DiaryRepository(storage: a).saveImportedEntries([
      _entry(id: 'entry', content: 'diary', updatedAt: DateTime(2026, 1, 1))
    ]);
    final diariesA = DiaryRepository(storage: a);
    final archiveA = const MemoryRepository().threads(diaries: diariesA);
    final source = (await diariesA.getEntryById('entry'))!;
    const theme = '写作记录';
    final threadId = ThreadObservation.idFor(NarrativeThreadType.event, theme);
    final evidence = ThreadEvidence.anchor(
        source, 'diary', ThreadIncrement.newEvidence, '原文', source.date);
    expect(
        await archiveA.replaceObservations(source, [
          ThreadObservation(
              threadId, NarrativeThreadType.event, theme, evidence),
        ]),
        isTrue);
    final verdict = await archiveA.recordVerdict(
        proposalId: 'proposal',
        threadIds: [threadId],
        proposition: '先留下写作片段可能对你有帮助。',
        verdict: ProposalVerdict.overstated,
        hypothesisKey: '留住写作片段的理由',
        note: '这只是偶尔记录。');
    await archiveA.rememberIntent('proposal', [threadId], '想先保留草稿',
        hypothesisKey: '留住写作片段的理由');
    var prefs = await journal.SharedPreferences.getInstance();
    for (var i = 0; i < 75; i++) {
      await prefs.setString('ai.entrySummaries.$i', 'summary-$i');
    }
    await prefs.setString(
        'ai.embeddings.vector',
        jsonEncode({
          'modelId': 'model',
          'modelVersion': 'v1',
          'dimensions': 3,
          'vector': [0.1, 0.2, 0.3]
        }));
    await prefs.setString('calendar.memories.birthday', 'birthday');
    await prefs.setStringList('calendar.memories.index', ['birthday']);
    await prefs.setString('memory.entries.memory', 'remember');
    await prefs.setString(
        'diary.insights.status.quota', '{"state":"analyzing"}');
    await prefs.setString('ai.analysis.jobs.quota', '{"state":"pending"}');
    expect(
        (await journal.SharedPreferences.getInstance())
            .containsKey('diary.insights.status.quota'),
        true);
    expect(
        (await journal.SharedPreferences.getInstance())
            .containsKey('ai.analysis.jobs.quota'),
        true);
    final rawPrefs = await SharedPreferences.getInstance();
    expect(rawPrefs.getString('diary.insights.status.quota'), isNull);
    expect(rawPrefs.getString('ai.analysis.jobs.quota'), isNull);
    expect(prefs.getString('diary.insights.status.quota'),
        '{"state":"analyzing"}');
    expect(prefs.getString('ai.analysis.jobs.quota'), '{"state":"pending"}');
    expect(
        (await SharedPreferences.getInstance())
            .containsKey('memory.entries.memory'),
        false);
    expect(prefs.getString('memory.entries.memory'), 'remember');
    var inspection = await first.inspectBackup();
    expect(inspection.first.items, contains(('摘要与总结', '0 / 75 项')));
    expect(inspection.first.items, contains(('搜索数据', '0 / 1 项')));
    await first.synchronize(automatic: true);
    inspection = await first.inspectBackup();
    final partial =
        inspection.first.items.firstWhere((row) => row.$1 == '摘要与总结').$2;
    expect(partial, isNot('75 / 75 项'));
    expect(partial, isNot('0 / 75 项'));
    await first.synchronize(automatic: true);
    final beforeInspection = Map.of(remote.files);
    remote.reads.clear();
    inspection = await first.inspectBackup();
    expect(inspection.first.items, contains(('摘要与总结', '75 / 75 项')));
    expect(inspection.first.items, contains(('搜索数据', '1 / 1 项')));
    expect(inspection.first.items, contains(('纪念日', '1 / 1 项')));
    expect(inspection.first.items, contains(('记忆', '4 / 4 项')));
    expect(remote.files, beforeInspection);
    expect(remote.reads.any((path) => path.contains("/objects/")), isFalse);

    final stableFiles = remote.files.length;
    await first.synchronize();
    expect(remote.files.length, stableFiles);
    await activate('b', b);
    await second.synchronize(automatic: true);
    await second.synchronize(automatic: true);
    prefs = await journal.SharedPreferences.getInstance();
    expect(prefs.getString('ai.entrySummaries.74'), 'summary-74');
    expect(prefs.getStringList('calendar.memories.index'), ['birthday']);
    expect(prefs.getString('ai.embeddings.vector'), contains('dimensions'));
    expect(prefs.getString('memory.entries.memory'), 'remember');
    final diariesB = DiaryRepository(storage: b);
    final archiveB = const MemoryRepository().threads(diaries: diariesB);
    final recovered =
        (await archiveB.archive(asOf: DateTime(2026, 1, 2))).single;
    expect(recovered.chain.single.evidence.id, evidence.id);
    expect(recovered.verdicts.single.id, verdict.id);
    expect(recovered.verdicts.single.note, '这只是偶尔记录。');
    expect(recovered.verdicts.single.hypothesisKey, '留住写作片段的理由');
    final intents =
        await archiveB.relatedIntents({threadId}, before: DateTime(2100));
    expect(intents.single.text, '想先保留草稿');
    expect(intents.single.hypothesisKey, '留住写作片段的理由');
    final snapshot = await diariesB.exportAuxiliaryRecords();
    expect(snapshot.keys.where((key) => key.startsWith(narrativeArchivePrefix)),
        hasLength(3));
    await diariesB.restoreAuxiliaryRecords(const {}, replaceExisting: true);
    expect((await diariesB.exportAuxiliaryRecords()).keys,
        containsAll(snapshot.keys));
    await activate('a', a);
    prefs = await journal.SharedPreferences.getInstance();
    await prefs.setString('ai.entrySummaries.0', 'changed-A');
    await prefs.remove('memory.entries.memory');
    inspection = await first.inspectBackup();
    expect(inspection.first.items, contains(('摘要与总结', '74 / 75 项')));
    await first.synchronize();
    await activate('b', b);
    inspection = await second.inspectBackup();
    expect(inspection.first.items, contains(('摘要与总结', '74 / 75 项')));
    await second.synchronize();
    inspection = await second.inspectBackup();
    expect(inspection.first.items, contains(('摘要与总结', '75 / 75 项')));
    expect(inspection.first.items, contains(('记忆', '3 / 3 项')));

    prefs = await journal.SharedPreferences.getInstance();
    expect(prefs.getString('ai.entrySummaries.0'), 'changed-A');
    expect(prefs.getString('memory.entries.memory'), isNull);

    const historyId = 'versioned-diary';
    const historyKey = '${diaryVersionPrefix}$historyId/day-2026-01-01';
    final attachment = _attachment(entryId: historyId, id: 'photo');
    final image = Uint8List(2 * 1024 * 1024)..[100] = 42;
    String version(int hour, String text) => jsonEncode(DiaryVersion(
          entryId: historyId,
          kind: DiaryVersionKind.daily,
          recordedAt: DateTime(2026, 1, 1, hour),
          title: null,
          content: text,
        ).toJson());
    final historyMedia = _FakeDiaryMediaStore()..seed(attachment, image);
    final versionedDiary = DiaryRepository(storage: b, media: historyMedia);
    await versionedDiary.saveEntry(_entry(
      id: historyId,
      content: '设备 B 的较新备份',
      updatedAt: DateTime(2026, 1, 1, 10),
      attachments: [attachment],
    ));
    await versionedDiary.saveEntry(_entry(
      id: historyId,
      content: '已经去掉照片的正文',
      updatedAt: DateTime(2026, 1, 2, 10),
    ));
    await historyMedia.deleteForEntry(historyId);
    await activate('a', a);
    await a.write({historyKey: version(9, '设备 A 的较旧备份')});
    await first.synchronize();
    await activate('b', b);
    await second.synchronize();
    await activate('a', a);
    await first.synchronize();
    final history = (await diariesA.listVersions(historyId)).single;
    expect(history.content, '设备 B 的较新备份');
    expect(history.attachments?.single.relativePath, attachment.relativePath);
    expect(history.imageBytes(attachment)?[100], 42);
    expect(history.imageBytes(attachment)?.length, image.length);

    await diariesA.clearVersions(DiaryVersionCleanup.all);
    await activate('b', b);
    await b.write({historyKey: version(11, '设备 B 离线改了同一条历史')});
    await second.synchronize();
    await activate('a', a);
    await first.synchronize();
    await activate('b', b);
    await second.synchronize();
    expect(await diariesA.listVersions(historyId), isEmpty);
    expect(await diariesB.listVersions(historyId), isEmpty);
    expect((await diariesB.getEntryById(historyId))?.content, '已经去掉照片的正文');

    prefs = await journal.SharedPreferences.getInstance();
    await prefs.setString('ai.entrySummaries.0', 'offline-B');
    await activate('a', a);
    await (await journal.SharedPreferences.getInstance())
        .setString('ai.entrySummaries.0', 'changed-again-A');
    await first.synchronize();
    await activate('b', b);
    await expectLater(
        second.synchronize(), throwsA(isA<WebDavSyncException>()));
    final before =
        remote.files.map((key, value) => MapEntry(key, base64Encode(value)));
    await second.synchronize(downloadOnly: true);
    expect(
        (await journal.SharedPreferences.getInstance())
            .getString('ai.entrySummaries.0'),
        'changed-again-A');
    expect(remote.files.map((key, value) => MapEntry(key, base64Encode(value))),
        before);
    await second.synchronize();
    expect(remote.files.map((key, value) => MapEntry(key, base64Encode(value))),
        before);

    // Simulate upgrading a device which wrote archive rows before they were journaled.
    await activate('a', a);
    final endingKey = '${narrativeArchivePrefix}endings.v2.$threadId';
    await a.database.insert('records', {
      'key': endingKey,
      'value': DateTime(2026, 1, 2).toIso8601String(),
    });
    await a.write({'sync.aux.threadArchive.v2.initialized': null});
    await first.synchronize();
    await activate('b', b);
    await second.synchronize();
    final afterUpgrade =
        (await archiveB.archive(asOf: DateTime(2026, 1, 3))).single;
    expect(afterUpgrade.manuallyEnded, isTrue);

    await activate('a', a);
    final corrected = _entry(
        id: 'correction',
        content: '此前记错了，草稿已经找到了。',
        updatedAt: DateTime(2026, 1, 4));
    await diariesA.saveImportedEntries([corrected]);
    final newEvidence = ThreadEvidence.anchor(corrected, corrected.content,
        ThreadIncrement.stateChange, '纠正草稿状态', corrected.date);
    await archiveA.replaceObservations(corrected, [
      ThreadObservation(threadId, NarrativeThreadType.event, theme, newEvidence,
          supersedesEvidenceId: evidence.id),
    ]);
    await first.synchronize();
    await activate('b', b);
    await second.synchronize();
    final afterCorrection =
        (await archiveB.archive(asOf: DateTime(2026, 1, 5))).single;
    expect(afterCorrection.chain.first.validity, EvidenceValidity.superseded);
    expect(afterCorrection.chain.first.supersededBy, newEvidence.id);
  });

  test(
      'restoring older content uploads when cloud is unchanged and conflicts when cloud changed',
      () {
    final restored = planWebDavDiaryMerge<String>(
        baseline: {'entry': 'current'},
        local: {'entry': 'old backup'},
        remote: {'entry': 'current'},
        revision: (value) => value);
    expect(restored.entries['entry'], 'old backup');
    expect(restored.conflicts, isEmpty);
    final conflict = planWebDavDiaryMerge<String>(
        baseline: {'entry': 'current'},
        local: {'entry': 'old backup'},
        remote: {'entry': 'other device edit'},
        revision: (value) => value);
    expect(conflict.conflicts.single.local, 'old backup');
    expect(conflict.conflicts.single.remote, 'other device edit');
    final removed = planWebDavDiaryMerge<String>(
        baseline: {'entry': 'current'},
        local: {},
        remote: {'entry': 'current'},
        revision: (value) => value);
    expect(removed.entries, isEmpty);
    expect(removed.conflicts, isEmpty);
  });

  test('inspection compares incremental diaries separately from old snapshots',
      () async {
    SharedPreferences.setMockInitialValues({});
    final config =
        WebDavConfigRepository(secretStore: _MemoryWebDavSecretStore());
    await config.saveConfig(_config());
    final remote = _ConditionalFake();
    const diaries = DiaryRepository();
    final service = WebDavSyncService(
        diaryRepository: diaries,
        configRepository: config,
        mediaRepository: _FakeDiaryMediaStore(),
        clientFactory: _FakeWebDavClientFactory(remote));
    final entries = List.generate(
        356,
        (i) => _entry(
            id: 'sample-$i',
            content: '日记 $i',
            updatedAt: DateTime(2026, 1, 1)));
    await diaries.saveImportedEntries(entries.take(3).toList());
    await service.backupAll();
    await diaries.saveImportedEntries(entries);
    await service.synchronize();
    var report = await service.inspectBackup();
    expect(report.first.items, contains(('日记', '356 / 356 篇')));
    expect(report.last.items, contains(('日记', '3 / 356 篇')));
    await diaries.saveImportedEntries([
      _entry(
          id: 'sample-0', content: 'updated', updatedAt: DateTime(2026, 1, 2))
    ]);
    report = await service.inspectBackup();
    expect(report.first.items, contains(('日记', '355 / 356 篇')));
    await service.synchronize();
    await diaries.moveToTrash('sample-0');
    await service.synchronize();
    report = await service.inspectBackup();
    expect(report.first.items, contains(('日记', '355 / 355 篇')));
    await diaries.restoreFromTrash('sample-0');
    await service.synchronize();
    report = await service.inspectBackup();
    expect(report.first.items, contains(('日记', '356 / 356 篇')));
  });

  test(
      'incremental two-device changes, deletion, restore and reviewed conflicts',
      () async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    Future<DiaryRepository> device() async {
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
          options: OpenDatabaseOptions(
              singleInstance: false,
              version: 2,
              onCreate: (db, _) async {
                await db.execute(
                    'CREATE TABLE records (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
                await db.execute(
                    'CREATE TABLE dates (id TEXT PRIMARY KEY, day TEXT NOT NULL)');
                await db.execute('CREATE INDEX dates_day ON dates(day)');
              }));
      addTearDown(db.close);
      return DiaryRepository(storage: SqliteDiaryStorage(db));
    }

    final a = await device();
    final b = await device();
    final remote = _ConditionalFake();
    final config =
        WebDavConfigRepository(secretStore: _MemoryWebDavSecretStore());
    await config.saveConfig(_config());
    WebDavSyncService service(DiaryRepository repository) => WebDavSyncService(
          diaryRepository: repository,
          configRepository: config,
          mediaRepository: _FakeDiaryMediaStore(),
          clientFactory: _FakeWebDavClientFactory(remote),
        );
    final first = service(a);
    final second = service(b);
    DiaryEntry entry(String content) =>
        _entry(id: 'shared', content: content, updatedAt: DateTime(2026, 1, 1));
    await a.saveImportedEntries([entry('original')]);
    expect(await first.synchronize(), isEmpty);
    final initialFiles = remote.files.length;
    expect(remote.files.containsKey('/Shinen/manifest.json'), isFalse);
    expect(await first.synchronize(), isEmpty);
    expect(remote.files.length, initialFiles);
    expect(await second.synchronize(), isEmpty);
    expect((await b.getEntryById('shared'))!.content, 'original');
    await b.saveImportedEntries([entry('wrong restored backup')]);
    final filesBeforeDownload =
        remote.files.map((key, value) => MapEntry(key, base64Encode(value)));
    await second.synchronize(downloadOnly: true);
    expect((await b.getEntryById('shared'))!.content, 'original');
    expect(remote.files.map((key, value) => MapEntry(key, base64Encode(value))),
        filesBeforeDownload);
    expect(await second.synchronize(), isEmpty);

    await a.saveImportedEntries([entry('device A')]);
    await b.saveImportedEntries([entry('device B')]);
    expect(await first.synchronize(), isEmpty);
    final conflicts = await second.synchronize();
    expect(conflicts.single.local!.content, 'device B');
    expect(conflicts.single.remote!.content, 'device A');
    expect(
        await second.synchronize(choices: {
          'shared': WebDavConflictChoice.both
        }, reviewed: {
          'shared': WebDavSyncService.conflictRevision(conflicts.single)
        }),
        isEmpty);
    expect((await b.listEntries()).map((e) => e.content),
        unorderedEquals(['device A', 'device B']));
    expect(await first.synchronize(), isEmpty);
    expect(await a.listEntries(), hasLength(2));
    await a.moveToTrash('shared');
    expect(await first.synchronize(), isEmpty);
    expect(await second.synchronize(), isEmpty);
    expect(await b.getEntryById('shared'), isNull);
    expect((await b.listTrashEntries()).single.entry.id, 'shared');
    await b.restoreFromTrash('shared');
    expect(await second.synchronize(), isEmpty);
    expect(await first.synchronize(), isEmpty);
    expect(await a.getEntryById('shared'), isNotNull);
    final settledFiles = remote.files.length;
    expect(await first.synchronize(), isEmpty);
    expect(await second.synchronize(), isEmpty);
    expect(remote.files.length, settledFiles);
    await a.saveImportedEntries([entry('retry after rejected publication')]);
    remote.rejectNextHead = true;
    await expectLater(first.synchronize(), throwsStateError);
    expect(await first.synchronize(), isEmpty);
    expect(await second.synchronize(), isEmpty);
    expect((await b.getEntryById('shared'))!.content,
        'retry after rejected publication');
    await a.saveImportedEntries([entry('published while editing')]);
    remote.beforeNextHead =
        () => a.saveImportedEntries([entry('concurrent edit')]);
    await expectLater(first.synchronize(), throwsA(isA<WebDavSyncException>()));
    expect((await a.getEntryById('shared'))!.content, 'concurrent edit');
    expect(await first.synchronize(), isEmpty);
    expect(await second.synchronize(), isEmpty);
    expect((await b.getEntryById('shared'))!.content, 'concurrent edit');
    // A deletion and an offline edit must ask the user instead of discarding
    // either side. Choosing the remote deletion keeps a recoverable trash copy.
    await a.moveToTrash('shared');
    await b
        .saveImportedEntries([entry('offline edited before deletion arrived')]);
    await first.synchronize();
    final deletedConflict = (await second.synchronize()).single;
    expect(deletedConflict.remote, isNull);
    expect(deletedConflict.local?.content,
        'offline edited before deletion arrived');
    await second.synchronize(choices: {
      'shared': WebDavConflictChoice.remote
    }, reviewed: {
      'shared': WebDavSyncService.conflictRevision(deletedConflict)
    });
    expect(await b.getEntryById('shared'), isNull);
  });
}

class _DiaryReadCounts implements DiaryStorage {
  _DiaryReadCounts(this.delegate);

  final DiaryStorage delegate;
  final entryReads = <int>[];

  @override
  Future<String?> read(String key) {
    if (key.startsWith('diary.entries.')) entryReads.add(1);
    return delegate.read(key);
  }

  @override
  Future<Map<String, String>> readMany(Iterable<String> keys) {
    final page = keys.toList(growable: false);
    final entries =
        page.where((key) => key.startsWith('diary.entries.')).length;
    if (entries != 0) entryReads.add(entries);
    return delegate.readMany(page);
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
  Future<void> write(Map<String, String?> changes) => delegate.write(changes);
}

WebDavConfig _config() => const WebDavConfig(
      url: 'https://dav.example.com',
      username: 'user',
      password: 'pass',
      remoteRoot: '/Shinen',
    );

DiaryEntry _entry({
  required String id,
  required String content,
  required DateTime updatedAt,
  List<DiaryAttachment> attachments = const [],
}) {
  return DiaryEntry(
    id: id,
    date: DateTime(updatedAt.year, updatedAt.month, updatedAt.day),
    createdAt: updatedAt,
    content: content,
    location: '未选择地点',
    weather: '天气',
    temperature: null,
    updatedAt: updatedAt,
    attachments: attachments,
  );
}

DiaryAttachment _attachment({
  required String entryId,
  required String id,
}) {
  return DiaryAttachment(
    id: id,
    entryId: entryId,
    type: DiaryAttachmentType.image,
    fileName: '$id.jpg',
    mimeType: 'image/jpeg',
    relativePath: 'media/$entryId/$id.jpg',
    createdAt: DateTime(2026, 1, 1),
    sizeBytes: 3,
  );
}

class _FakeWebDavClientFactory implements WebDavClientFactory {
  const _FakeWebDavClientFactory(this.client);

  final _FakeWebDavClient client;

  @override
  WebDavClient create(WebDavConfig config) => client;
}

class _FakeWebDavClient implements WebDavClient {
  final directories = <String>{};
  final files = <String, Uint8List>{};
  final reads = <String>[];
  bool failReadDir = false;

  void seedEntry(DiaryEntry entry) {
    mkdirAll('/Shinen/entries');
    files['/Shinen/entries/${entry.id}.json'] = Uint8List.fromList(
      utf8.encode(jsonEncode({
        'schemaVersion': 1,
        'entry': entry.toJson(),
      })),
    );
  }

  @override
  void setTimeouts(Duration timeout) {}

  @override
  Future<void> ping() async {}

  @override
  Future<void> mkdirAll(String path) async {
    directories.add(path);
  }

  @override
  Future<List<WebDavRemoteFile>> readDir(String path) async {
    if (failReadDir) {
      throw StateError('directory listing should not be used');
    }
    final prefix = path.endsWith('/') ? path : '$path/';
    return files.keys
        .where((key) => key.startsWith(prefix))
        .map(
          (key) => WebDavRemoteFile(
            path: key,
            name: key.substring(prefix.length),
            isDir: false,
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<List<int>> read(String path) async {
    reads.add(path);
    return files[path] ?? Uint8List(0);
  }

  @override
  Future<void> write(String path, Uint8List data) async {
    files[path] = data;
  }
}

class _ConditionalFake extends _FakeWebDavClient
    implements WebDavConditionalClient {
  int _version = 0;
  bool rejectNextHead = false;
  Future<void> Function()? beforeNextHead;

  @override
  Future<({List<int> bytes, String? etag})?> readVersion(String path) async =>
      files[path] == null ? null : (bytes: files[path]!, etag: '"$_version"');

  @override
  Future<void> writeVersion(String path, Uint8List data,
      {required String? etag}) async {
    if (rejectNextHead) {
      rejectNextHead = false;
      throw StateError('412');
    }
    final hook = beforeNextHead;
    beforeNextHead = null;
    if (hook != null) await hook();
    if ((await readVersion(path))?.etag != etag) throw StateError('412');
    await write(path, data);
    _version++;
  }
}

class _FakeDiaryMediaStore implements DiaryMediaStore {
  final _bytes = <String, Uint8List>{};

  void seed(DiaryAttachment attachment, List<int> bytes) {
    _bytes[attachment.relativePath] = Uint8List.fromList(bytes);
  }

  List<int>? bytesFor(String relativePath) => _bytes[relativePath]?.toList();

  @override
  Future<void> deleteForEntry(String entryId) async {
    _bytes.removeWhere((key, _) => key.startsWith('media/$entryId/'));
  }

  @override
  Future<Uint8List?> readAttachment(DiaryAttachment attachment) async =>
      _bytes[attachment.relativePath];

  @override
  Future<void> saveAttachmentBytes({
    required DiaryAttachment attachment,
    required Uint8List bytes,
  }) async {
    _bytes[attachment.relativePath] = bytes;
  }

  @override
  Future<DiaryAttachment> saveImage({
    required String entryId,
    required XFile file,
  }) {
    throw UnimplementedError();
  }
}

class _MemoryWebDavSecretStore implements WebDavSecretStore {
  final _values = <String, String>{};

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }
}
