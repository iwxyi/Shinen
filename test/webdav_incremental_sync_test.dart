import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:image_picker/image_picker.dart';
import 'package:trace_stone/data/models/diary_attachment.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/models/webdav_config.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/data/repositories/diary_media_store.dart';
import 'package:trace_stone/data/repositories/webdav_config_repository.dart';
import 'package:trace_stone/data/services/webdav_client_port.dart';
import 'package:trace_stone/data/services/webdav_sync_service.dart';
import 'package:trace_stone/data/services/webdav_diary_merge.dart';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trace_stone/data/repositories/diary_storage_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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
  Future<List<int>> read(String path) async => files[path] ?? Uint8List(0);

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
