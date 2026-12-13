import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:image_picker/image_picker.dart';
import 'package:trace_stone/data/models/diary_attachment.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/models/webdav_config.dart';
import 'package:trace_stone/data/repositories/ai_analysis_queue_repository.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/data/repositories/diary_media_store.dart';
import 'package:trace_stone/data/repositories/webdav_config_repository.dart';
import 'package:trace_stone/data/services/webdav_client_port.dart';
import 'package:trace_stone/data/services/webdav_encrypted_client.dart';
import 'package:trace_stone/data/services/webdav_sync_service.dart';
import 'package:trace_stone/data/services/webdav_diary_merge.dart';
import 'package:trace_stone/data/services/webdav_auto_sync.dart';

void main() {
  test('backup waits for sync commit and reserves priority over new sync',
      () async {
    SharedPreferences.setMockInitialValues({});
    WebDavAutoSync.enabled.value = false;
    final remote = _ConditionalFake();
    final config =
        WebDavConfigRepository(secretStore: _MemoryWebDavSecretStore());
    await config.saveConfig(_config());
    final service = WebDavSyncService(
        diaryRepository: const DiaryRepository(),
        configRepository: config,
        mediaRepository: _FakeDiaryMediaStore(),
        clientFactory: _FakeWebDavClientFactory(remote));
    final entered = Completer<void>(), release = Completer<void>();
    remote.beforeReadVersion = (path) async {
      if (path.endsWith('/sync/head.json') && !entered.isCompleted) {
        entered.complete();
        await release.future;
      }
    };
    final sync = service.synchronize(automatic: true);
    await entered.future;
    final backup = service.backupAll();
    expect(WebDavSyncService.backupStatus.value, '等待当前同步完成');
    expect(WebDavSyncService.isBackingUp, isTrue);
    expect(remote.files.keys.any((p) => p.contains('/snapshots/')), isFalse);
    await expectLater(
        service.synchronize(), throwsA(isA<WebDavSyncException>()));
    await expectLater(service.backupAll(), throwsA(isA<WebDavSyncException>()));
    release.complete();
    await sync;
    await backup;
    expect(WebDavSyncService.backupStatus.value, '手动备份完成');
    expect(
        WebDavSyncService.synchronizationStatus.value, isNot(contains('备份')));
    expect(WebDavSyncService.isSyncing, isFalse);
    await service.synchronize();
    expect(WebDavSyncService.synchronizationStatus.value, '同步完成');
  });

  test(
      'historical snapshots remain restorable and restore disables automatic sync',
      () async {
    SharedPreferences.setMockInitialValues({});
    final remote = _FakeWebDavClient();
    final config =
        WebDavConfigRepository(secretStore: _MemoryWebDavSecretStore());
    await config.saveConfig(_config());
    const diaries = DiaryRepository();
    final service = WebDavSyncService(
        diaryRepository: diaries,
        configRepository: config,
        mediaRepository: _FakeDiaryMediaStore(),
        clientFactory: _FakeWebDavClientFactory(remote));
    await diaries.saveImportedEntries([
      _entry(
          id: 'old', content: 'first snapshot', updatedAt: DateTime(2026, 1, 1))
    ]);
    await service.backupAll();
    final pointer =
        jsonDecode(utf8.decode(remote.files['/Shinen/manifest.json']!));
    final id = pointer['snapshot'] as String;
    await diaries.saveImportedEntries([
      _entry(
          id: 'old',
          content: 'second snapshot',
          updatedAt: DateTime(2026, 1, 2))
    ]);
    await service.backupAll();
    final history = await service.listBackupHistory();
    expect(history, hasLength(2));
    expect(history.map((item) => item.id), contains(id));
    final preview = await service.previewRestore(snapshotId: id);
    WebDavAutoSync.enabled.value = true;
    await (await SharedPreferences.getInstance())
        .setBool('webdav.autoSync', true);
    await service.restorePreview(preview, selectedEntryIds: {'old'});
    expect((await diaries.getEntryById('old'))?.content, 'first snapshot');
    expect(WebDavAutoSync.enabled.value, false);
    expect((await SharedPreferences.getInstance()).getBool('webdav.autoSync'),
        false);
  });

  test(
      'promotes legacy snapshots into incremental sync and keeps manual backup immutable',
      () async {
    SharedPreferences.setMockInitialValues({});
    final remote = _ConditionalFake();
    final config =
        WebDavConfigRepository(secretStore: _MemoryWebDavSecretStore());
    await config.saveConfig(_config());
    const diaries = DiaryRepository();
    final service = WebDavSyncService(
      diaryRepository: diaries,
      configRepository: config,
      mediaRepository: _FakeDiaryMediaStore(),
      clientFactory: _FakeWebDavClientFactory(remote),
    );
    DiaryEntry entry(String content) =>
        _entry(id: 'shared', content: content, updatedAt: DateTime(2026, 1, 1));
    await diaries.saveImportedEntries([entry('original')]);
    await service.backupAll();
    final pointer =
        jsonDecode(utf8.decode(remote.files['/Shinen/manifest.json']!));
    final path = '/Shinen/snapshots/${pointer['snapshot']}/entries/shared.json';
    await remote.write(path,
        Uint8List.fromList(utf8.encode(jsonEncode(entry('remote').toJson()))));
    await diaries.saveImportedEntries([entry('local')]);
    final conflicts = await service.synchronize();
    expect(conflicts.single.local?.content, 'local');
    expect(conflicts.single.remote?.content, 'remote');
    expect(
        await service.synchronize(
          choices: {'shared': WebDavConflictChoice.both},
          reviewed: {
            'shared': WebDavSyncService.conflictRevision(conflicts.single)
          },
        ),
        isEmpty);
    expect((await diaries.listEntries()).map((item) => item.content),
        unorderedEquals(['local', 'remote']));
    final snapshotPointer = remote.files['/Shinen/manifest.json']!.toList();
    await diaries.moveToTrash('shared');
    expect(await service.synchronize(), isEmpty);
    expect((await diaries.listTrashEntries()).single.entry.id, 'shared');
    final head =
        jsonDecode(utf8.decode(remote.files['/Shinen/sync/head.json']!));
    final commit = jsonDecode(utf8
        .decode(remote.files['/Shinen/sync/commits/${head['commit']}.json']!));
    expect(commit['changes']['shared']['entry'], isNull);
    expect(remote.files['/Shinen/manifest.json'], snapshotPointer);
  });

  test(
      'password migration preserves the old backup and publishes a verified copy',
      () async {
    SharedPreferences.setMockInitialValues({});
    final remote = _FakeWebDavClient();
    final config = _config();
    final repository =
        WebDavConfigRepository(secretStore: _MemoryWebDavSecretStore());
    await repository.saveConfig(config);
    final service = WebDavSyncService(
      configRepository: repository,
      clientFactory: _FakeWebDavClientFactory(remote),
    );
    addTearDown(() => WebDavSyncService.sessionPassword = '');
    final manifest = '${config.normalizedRoot}/manifest.json';
    final source = WebDavEncryptedClient(remote, 'old-password');
    final payload = Uint8List.fromList(utf8.encode('{"entries":[]}'));
    await source.write(manifest, payload);
    final original = remote.files[manifest]!.toList();
    await expectLater(
      service.migrateBackupPassword(config,
          oldPassword: 'wrong', newPassword: 'new-password'),
      throwsA(isA<WebDavEncryptionException>()),
    );
    expect(
        (await repository.loadConfig()).normalizedRoot, config.normalizedRoot);
    expect(remote.files.keys, [manifest]);
    final root = await service.migrateBackupPassword(
      config,
      oldPassword: 'old-password',
      newPassword: 'new-password',
    );
    expect(
        (await repository.loadConfig()).normalizedRoot, config.normalizedRoot);
    expect(remote.files[manifest], original);
    expect(
        await WebDavEncryptedClient(remote, 'new-password')
            .read('$root/manifest.json'),
        isNotEmpty);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('encrypted WebDAV files reject wrong passwords and accept legacy files',
      () async {
    final remote = _FakeWebDavClient();
    final bytes = Uint8List.fromList(utf8.encode('diary'));
    final writer = WebDavEncryptedClient(remote, 'correct');
    await remote.write('/legacy', bytes);
    await writer.write('/encrypted', bytes);
    final stored = remote.files['/encrypted']!.toList();
    final wrong = WebDavEncryptedClient(remote, 'wrong');
    expect(await wrong.read('/legacy'), bytes);
    await expectLater(
        wrong.read('/encrypted'), throwsA(isA<WebDavEncryptionException>()));
    expect(remote.files['/encrypted'], stored);
    expect(await WebDavEncryptedClient(remote, 'correct').read('/encrypted'),
        bytes);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('packs 356 diaries into 4 requests and restores each container once',
      () async {
    SharedPreferences.setMockInitialValues({});
    final remote = _FakeWebDavClient()..failOnMissingPreferences = true;
    final config =
        WebDavConfigRepository(secretStore: _MemoryWebDavSecretStore());
    await config.saveConfig(_config());
    const diaries = DiaryRepository();
    final service = WebDavSyncService(
        diaryRepository: diaries,
        configRepository: config,
        mediaRepository: _FakeDiaryMediaStore(),
        clientFactory: _FakeWebDavClientFactory(remote));
    await diaries.saveImportedEntries(List.generate(
        356,
        (i) => _entry(
            id: 'sample-$i',
            content: '日记内容 $i',
            updatedAt: DateTime(2026, 1, 1))));
    final states = <String>[];
    void changed() => states.add(WebDavSyncService.backupStatus.value);
    WebDavSyncService.backupStatus.addListener(changed);
    addTearDown(() => WebDavSyncService.backupStatus.removeListener(changed));
    await service.backupAll();
    final containers =
        remote.files.keys.where((p) => p.contains('/entries/')).toList();
    expect(containers, hasLength(4));
    expect(states, contains('备份日记 100/356'));
    expect(states.last, '手动备份完成');
    expect(WebDavSyncService.isSyncing, isFalse);
    remote.reads.clear();
    final preview = await service.previewRestore();
    expect(preview.scannedCount, 356);
    expect(preview.allRemoteEntries, hasLength(356));
    expect(remote.reads.where((p) => p.contains('/entries/')), hasLength(4));
    expect(remote.reads.where((p) => p.endsWith('/data/preferences.json')),
        isEmpty);
    expect(preview.invalidFiles, isEmpty);
    await const AiAnalysisQueueRepository().setPaused(true);
    final restored = await service.restorePreview(
      preview,
      selectedEntryIds: {'sample-1'},
    );
    expect(restored.importedCount, 1);
    expect(remote.reads.where((p) => p.endsWith('/data/preferences.json')),
        isEmpty);
  });

  test('splits batches by UTF8 size and preserves oversized diaries', () async {
    SharedPreferences.setMockInitialValues({});
    final remote = _FakeWebDavClient();
    final config =
        WebDavConfigRepository(secretStore: _MemoryWebDavSecretStore());
    await config.saveConfig(_config());
    const diaries = DiaryRepository();
    final service = WebDavSyncService(
        diaryRepository: diaries,
        configRepository: config,
        mediaRepository: _FakeDiaryMediaStore(),
        clientFactory: _FakeWebDavClientFactory(remote));
    final contents = ['短篇', '长' * 100000, '文' * 100000, '超长' * 200000, '结尾'];
    await diaries.saveImportedEntries(List.generate(
        contents.length,
        (i) => _entry(
            id: 'length-$i',
            content: contents[i],
            updatedAt: DateTime(2026, 1, 1))));
    await service.backupAll();
    final containers =
        remote.files.entries.where((p) => p.key.contains('/entries/')).toList();
    expect(containers, hasLength(4));
    for (final file in containers) {
      final data = jsonDecode(utf8.decode(file.value)) as Map;
      if (data['entries'] != null)
        expect(file.value.length, lessThanOrEqualTo(512 * 1024));
    }
    final preview = await service.previewRestore();
    expect(preview.allRemoteEntries.map((e) => e.content),
        unorderedEquals(contents));
    await diaries.saveImportedEntries(List.generate(
        contents.length,
        (i) => _entry(
            id: 'length-$i',
            content: '本地改动',
            updatedAt: DateTime(2026, 1, 2))));
    await service.restorePreview(preview, overwriteLocal: true);
    expect((await diaries.listEntries()).map((e) => e.content),
        unorderedEquals(contents));
  });

  test('backs up diary entries as per-entry json files and manifest', () async {
    final remote = _FakeWebDavClient();
    final mediaRepository = _FakeDiaryMediaStore();
    final configRepository = WebDavConfigRepository(
      secretStore: _MemoryWebDavSecretStore(),
    );
    await configRepository.saveConfig(_config());
    final diaryRepository = const DiaryRepository();
    final entry = _entry(
      id: 'entry-1',
      content: '# 新年\n今天开始记录。',
      updatedAt: DateTime(2026, 1, 1, 12),
      attachments: [
        _attachment(entryId: 'entry-1', id: 'image-1'),
        _attachment(entryId: 'entry-1', id: 'image-2'),
      ],
    );
    mediaRepository.seed(entry.attachments[0], [1, 2, 3]);
    mediaRepository.seed(entry.attachments[1], [4, 5, 6]);
    await diaryRepository.saveEntry(entry);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('ai.entrySummaries.entry-1', '{"summary":"ok"}');
    await prefs.setString('app.auth.session', '{"token":"secret"}');
    final service = WebDavSyncService(
      diaryRepository: diaryRepository,
      mediaRepository: mediaRepository,
      configRepository: configRepository,
      clientFactory: _FakeWebDavClientFactory(remote),
    );

    final result = await service.backupAll();

    expect(result.entryCount, 1);
    expect(remote.directories, contains('/Shinen'));
    final pointer =
        jsonDecode(utf8.decode(remote.files['/Shinen/manifest.json']!));
    final root = '/Shinen/snapshots/${pointer['snapshot']}';
    expect(remote.files.keys, contains('$root/media/entry-1/image-1.jpg'));
    expect(remote.files.keys, contains('$root/media/entry-1/image-2.jpg'));
    final payload = jsonDecode(
      utf8.decode(remote.files['$root/entries/entry-1.json']!),
    ) as Map<String, dynamic>;
    expect(payload['entry']['content'], contains('今天开始记录'));
    expect(payload['entry']['attachments'], hasLength(2));
    final manifest = jsonDecode(
      utf8.decode(remote.files['$root/manifest.json']!),
    ) as Map<String, dynamic>;
    expect(manifest['mediaCount'], 2);
    expect(manifest['dataItemCount'], 1);
    final data = jsonDecode(
      utf8.decode(remote.files['$root/data/preferences.json']!),
    ) as Map<String, dynamic>;
    expect(data['items']['ai.entrySummaries.entry-1'], '{"summary":"ok"}');
    expect((data['items'] as Map).keys, isNot(contains('app.auth.session')));
    expect((await service.previewRestore()).scannedCount, 1);
    final published = remote.files['/Shinen/manifest.json']!.toList();
    await mediaRepository.deleteForEntry('entry-1');
    await expectLater(service.backupAll(), throwsA(isA<WebDavSyncException>()));
    expect(remote.files['/Shinen/manifest.json'], published);
    expect((await service.previewRestore()).scannedCount, 1);
  });

  test('restores only missing or newer remote entries', () async {
    final remote = _FakeWebDavClient();
    final mediaRepository = _FakeDiaryMediaStore();
    final configRepository = WebDavConfigRepository(
      secretStore: _MemoryWebDavSecretStore(),
    );
    await configRepository.saveConfig(_config());
    final diaryRepository = const DiaryRepository();
    await diaryRepository.saveEntry(
      _entry(
        id: 'entry-1',
        content: '本地较旧',
        updatedAt: DateTime(2026, 1, 1, 8),
      ),
    );
    await diaryRepository.saveEntry(
      _entry(
        id: 'entry-2',
        content: '本地较新',
        updatedAt: DateTime(2026, 1, 2, 18),
      ),
    );
    remote.seedEntry(
      _entry(
        id: 'entry-1',
        content: '云端较新',
        updatedAt: DateTime(2026, 1, 1, 12),
      ),
    );
    remote.seedEntry(
      _entry(
        id: 'entry-2',
        content: '云端较旧',
        updatedAt: DateTime(2026, 1, 2, 8),
      ),
    );
    remote.seedEntry(
      _entry(
        id: 'entry-3',
        content: '云端新增',
        updatedAt: DateTime(2026, 1, 3, 8),
        attachments: [_attachment(entryId: 'entry-3', id: 'image-3')],
      ),
    );
    remote.files['/Shinen/media/entry-3/image-3.jpg'] =
        Uint8List.fromList([7, 8, 9]);
    remote.files['/Shinen/data/preferences.json'] = Uint8List.fromList(
      utf8.encode(jsonEncode({
        'schemaVersion': 1,
        'items': {
          'ai.researchSessions.last': 'session-1',
          'webdav.config': '{"password":"secret"}',
        },
      })),
    );
    final service = WebDavSyncService(
      diaryRepository: diaryRepository,
      mediaRepository: mediaRepository,
      configRepository: configRepository,
      clientFactory: _FakeWebDavClientFactory(remote),
    );

    final preview = await service.previewRestore();
    expect(preview.importCount, 1);
    expect(preview.updateCount, 1);
    expect(preview.skippedCount, 1);
    expect(preview.mediaCount, 1);
    expect(preview.dataItemCount, 1);
    expect(preview.localOnlyCount, 0);

    final result = await service.restorePreview(preview);
    final entries = await diaryRepository.listEntries();
    final byId = {for (final entry in entries) entry.id: entry};

    expect(result.scannedCount, 3);
    expect(result.importedCount, 2);
    expect(byId['entry-1']?.content, '云端较新');
    expect(byId['entry-2']?.content, '本地较新');
    expect(byId['entry-3']?.content, '云端新增');
    expect(byId['entry-3']?.attachments, hasLength(1));
    expect(mediaRepository.bytesFor('media/entry-3/image-3.jpg'), [7, 8, 9]);
    expect(result.dataItemCount, 1);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('ai.researchSessions.last'), 'session-1');
    expect(prefs.getString('webdav.config'), isNot(contains('secret')));
  });

  test('restores from manifest without listing the remote entries directory',
      () async {
    final remote = _FakeWebDavClient()..failReadDir = true;
    final configRepository = WebDavConfigRepository(
      secretStore: _MemoryWebDavSecretStore(),
    );
    await configRepository.saveConfig(_config());
    final diaryRepository = const DiaryRepository();
    final entry = _entry(
      id: 'manifest-entry',
      content: '通过清单恢复',
      updatedAt: DateTime(2026, 2, 1, 10),
    );
    remote.seedEntry(entry);
    remote.files['/Shinen/manifest.json'] = Uint8List.fromList(
      utf8.encode(jsonEncode({
        'schemaVersion': 1,
        'entries': [
          {
            'id': entry.id,
            'path': 'entries/${entry.id}.json',
          },
        ],
      })),
    );
    final service = WebDavSyncService(
      diaryRepository: diaryRepository,
      mediaRepository: _FakeDiaryMediaStore(),
      configRepository: configRepository,
      clientFactory: _FakeWebDavClientFactory(remote),
    );

    final preview = await service.previewRestore();

    expect(preview.importCount, 1);
    expect(preview.importEntries.single.id, entry.id);
  });

  test('overwrite restore replaces local data with remote backup set',
      () async {
    final remote = _FakeWebDavClient();
    final mediaRepository = _FakeDiaryMediaStore();
    final configRepository = WebDavConfigRepository(
      secretStore: _MemoryWebDavSecretStore(),
    );
    await configRepository.saveConfig(_config());
    final diaryRepository = const DiaryRepository();
    await diaryRepository.saveEntry(
      _entry(
        id: 'entry-1',
        content: '本地较新但要被覆盖',
        updatedAt: DateTime(2026, 1, 1, 18),
      ),
    );
    await diaryRepository.saveEntry(
      _entry(
        id: 'local-only',
        content: '云端没有的本地日记',
        updatedAt: DateTime(2026, 1, 4, 8),
      ),
    );
    remote.seedEntry(
      _entry(
        id: 'entry-1',
        content: '云端备份内容',
        updatedAt: DateTime(2026, 1, 1, 8),
      ),
    );
    final service = WebDavSyncService(
      diaryRepository: diaryRepository,
      mediaRepository: mediaRepository,
      configRepository: configRepository,
      clientFactory: _FakeWebDavClientFactory(remote),
    );

    final preview = await service.previewRestore();
    final result = await service.restorePreview(preview, overwriteLocal: true);
    final entries = await diaryRepository.listEntries();
    final byId = {for (final entry in entries) entry.id: entry};

    expect(result.importedCount, 1);
    expect(result.skippedCount, 0);
    expect(byId['entry-1']?.content, '云端备份内容');
    expect(byId.containsKey('local-only'), isFalse);
  });

  test('restore preview applies selected entries and local-only deletions',
      () async {
    final remote = _FakeWebDavClient();
    final configRepository = WebDavConfigRepository(
      secretStore: _MemoryWebDavSecretStore(),
    );
    await configRepository.saveConfig(_config());
    final diaryRepository = const DiaryRepository();
    await diaryRepository.saveEntry(
      _entry(
        id: 'entry-1',
        content: '本地较旧',
        updatedAt: DateTime(2026, 1, 1, 8),
      ),
    );
    await diaryRepository.saveEntry(
      _entry(
        id: 'local-only',
        content: '云端没有',
        updatedAt: DateTime(2026, 1, 5, 8),
      ),
    );
    remote.seedEntry(
      _entry(
        id: 'entry-1',
        content: '云端更新但未选择',
        updatedAt: DateTime(2026, 1, 1, 12),
      ),
    );
    remote.seedEntry(
      _entry(
        id: 'entry-2',
        content: '云端新增且选择',
        updatedAt: DateTime(2026, 1, 2, 12),
      ),
    );
    final service = WebDavSyncService(
      diaryRepository: diaryRepository,
      mediaRepository: _FakeDiaryMediaStore(),
      configRepository: configRepository,
      clientFactory: _FakeWebDavClientFactory(remote),
    );

    final preview = await service.previewRestore();
    await service.restorePreview(
      preview,
      overwriteLocal: true,
      selectedEntryIds: {'entry-2'},
      selectedLocalOnlyIds: const {},
    );
    final entries = await diaryRepository.listEntries();
    final byId = {for (final entry in entries) entry.id: entry};

    expect(byId['entry-1']?.content, '本地较旧');
    expect(byId['entry-2']?.content, '云端新增且选择');
    expect(byId.containsKey('local-only'), isTrue);
  });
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
  bool failOnMissingPreferences = false;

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
    final parts = path.split('/').where((part) => part.isNotEmpty).toList();
    for (var i = 1; i < parts.length; i++) {
      directories.add('/${parts.take(i).join('/')}');
    }
  }

  @override
  Future<List<WebDavRemoteFile>> readDir(String path) async {
    if (failReadDir) {
      throw StateError('directory listing should not be used');
    }
    final prefix = path.endsWith('/') ? path : '$path/';
    return [
      if (path.endsWith('/snapshots'))
        for (final directory in directories.where((dir) =>
            dir.startsWith(prefix) &&
            RegExp(r'^[0-9a-f-]{36}$').hasMatch(dir.substring(prefix.length))))
          WebDavRemoteFile(
              path: directory,
              name: directory.substring(prefix.length),
              isDir: true),
      ...files.keys
          .where((key) => key.startsWith(prefix))
          .map(
            (key) => WebDavRemoteFile(
              path: key,
              name: key.substring(prefix.length),
              isDir: false,
            ),
          )
          .toList(growable: false)
    ];
  }

  @override
  Future<List<int>> read(String path) async {
    reads.add(path);
    if (failOnMissingPreferences &&
        path.endsWith('/data/preferences.json') &&
        !files.containsKey(path)) {
      throw StateError('404 Not Found');
    }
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
  Future<void> Function(String)? beforeReadVersion;

  @override
  Future<({List<int> bytes, String? etag})?> readVersion(String path) async {
    await beforeReadVersion?.call(path);
    return files[path] == null
        ? null
        : (bytes: files[path]!, etag: '"$_version"');
  }

  @override
  Future<void> writeVersion(String path, Uint8List data,
      {required String? etag}) async {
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
