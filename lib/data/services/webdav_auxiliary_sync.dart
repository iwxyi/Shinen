part of 'webdav_sync_service.dart';

String _auxDigest(String? value) => value == null || value == 'null'
    ? ''
    : sha256.convert(utf8.encode(value)).toString();

const _auxPageSize = 64;

Iterable<List<String>> _auxPages(List<String> ids) sync* {
  for (var offset = 0; offset < ids.length; offset += _auxPageSize) {
    yield ids.sublist(offset, (offset + _auxPageSize).clamp(0, ids.length));
  }
}

extension _AuxiliarySynchronization on WebDavSyncService {
  Future<bool> _syncAuxiliary({required bool downloadOnly}) async {
    await SharedPreferences.flush();
    final store = await _diaryRepository.synchronizationStorage();
    await _replayAuxiliary(store);
    final config = await _configRepository.loadConfig();
    final client = _backupClient(config);
    client.setTimeouts(const Duration(seconds: 30));
    final transport = client.client;
    if (transport is! WebDavConditionalClient)
      throw const WebDavSyncException('当前连接不支持条件同步');
    final conditional = transport as WebDavConditionalClient;
    final scope = sha256
        .convert(utf8.encode(jsonEncode(
            [config.normalizedUrl, config.username, config.normalizedRoot])))
        .toString();
    final prefix = 'webdav.aux.$scope.';
    final root = '${config.normalizedRoot}/sync/data';
    // One-time bootstrap per destination, not a scan on every synchronization.
    final initialized = await store.read('${prefix}initialized');
    if (initialized == null)
      await SharedPreferences.initializeJournal(storage: store);
    await _initializeThreadArchiveJournal(store);
    await store.write({'sync.aux.target.$scope': '1'});
    final oldCursor = await store.read('${prefix}cursor');
    final cursor = downloadOnly ? null : oldCursor;
    final revision = await conditional.readVersion('$root/head.json');
    String? head;
    if (revision != null) {
      if (revision.etag == null) throw const WebDavSyncException('云端未返回数据版本');
      final document = await decodeJsonInBackground(
          utf8.decode(await client.decode(revision.bytes)));
      if (document is! Map ||
          document['version'] != 1 ||
          document['commit'] is! String)
        throw const WebDavSyncException('云端数据版本无效');
      head = document['commit'] as String;
    }
    final incoming = <String, Map>{};
    final inbox =
        await store.readMany(await store.keysWithPrefix('${prefix}inbox.'));
    for (final item in inbox.entries) {
      incoming[item.key.substring('${prefix}inbox.'.length)] =
          Map<String, dynamic>.from(
              await decodeJsonInBackground(item.value) as Map);
    }
    final newIncoming = <String>{};
    final ownBaselines = <String, String>{};
    final publishedKeys = <String>[];
    final seen = <String>{};
    var next = head;
    while (next != cursor) {
      if (next == null) {
        if (cursor != null) throw const WebDavSyncException('云端数据历史已改变');
        break;
      }
      if (!RegExp(r'^[0-9a-f-]{36}$').hasMatch(next) || !seen.add(next))
        throw const WebDavSyncException('云端数据历史无效');
      final commit = await decodeJsonInBackground(
          utf8.decode(await client.read('$root/commits/$next.json')));
      if (commit is! Map || commit['version'] != 1 || commit['changes'] is! Map)
        throw const WebDavSyncException('云端数据记录无效');
      final ownKey = '${prefix}publication.$next';
      final own = await store.read(ownKey);
      final isOwn =
          own == sha256.convert(utf8.encode(jsonEncode(commit))).toString();
      if (isOwn) publishedKeys.add(ownKey);
      for (final change in (commit['changes'] as Map).entries) {
        if (change.key is! String ||
            change.value is! Map ||
            !isCloudDataKey(cloudName(change.key as String)))
          throw const WebDavSyncException('云端数据项目无效');
        if (isOwn)
          ownBaselines.putIfAbsent(change.key as String,
              () => (change.value as Map)['hash'] as String? ?? '');
        final item = change.key as String;
        if (newIncoming.add(item)) incoming[item] = change.value as Map;
      }
      next = commit['parent'] as String?;
    }
    final ids = incoming.keys.toSet();
    const nativePrefix = 'sync.aux.native.';
    final pendingPrefix = '${prefix}pending.';
    final localChanges = <String>{
      for (final key in await store.keysWithPrefix(nativePrefix))
        key.substring(nativePrefix.length),
      for (final key in await store.keysWithPrefix(pendingPrefix))
        key.substring(pendingPrefix.length),
    }.toList()
      ..sort();
    for (final page in _auxPages(localChanges)) {
      final values = await store.readMany([
        for (final item in page) ...[
          '$nativePrefix$item',
          '$pendingPrefix$item',
          '${prefix}ack.$item',
        ],
      ]);
      for (final item in page) {
        final ack = values['${prefix}ack.$item'];
        final native = values['$nativePrefix$item'];
        final pending = values['$pendingPrefix$item'];
        // Native mutations already have a durable marker. Rediscover them
        // until acknowledged instead of rewriting a second marker each pass.
        if ((native != null && native != ack) ||
            (pending != null && pending != ack)) {
          ids.add(item);
        }
      }
    }
    if (initialized == null || downloadOnly) {
      final allLocal = (await store.keysWithPrefix('sync.aux.value.'))
          .map((key) => key.substring('sync.aux.value.'.length))
          .toList();
      ids.addAll(allLocal);
      for (final page
          in downloadOnly ? const <List<String>>[] : _auxPages(allLocal)) {
        final values = await store.readMany([
          for (final item in page) ...[
            'sync.aux.pending.$item',
            '$pendingPrefix$item'
          ],
        ]);
        final bootstrap = <String, String?>{};
        final expected = <String, String?>{};
        for (final item in page) {
          final key = '$pendingPrefix$item';
          final source = 'sync.aux.pending.$item';
          final marker = values[source] ?? 'bootstrap';
          if (values[key] == marker) continue;
          expected[key] = values[key];
          expected[source] = values[source];
          bootstrap[key] = marker;
        }
        if (bootstrap.isNotEmpty &&
            !await store.compareAndWrite(expected, bootstrap)) {
          throw const WebDavSyncException('同步期间整理数据已更改，请重试');
        }
      }
    }
    // Only 64 objects per automatic pass, including incoming vectors. Remote
    // references not yet applied are checkpointed atomically with the cursor.
    final selected = (downloadOnly ? ids : ids.take(_auxPageSize)).toSet();
    final expected = <String, String?>{'${prefix}cursor': oldCursor};
    final changes = <String, String?>{
      for (final key in publishedKeys) key: null,
      for (final item in incoming.entries)
        '${prefix}inbox.${item.key}':
            selected.contains(item.key) ? null : jsonEncode(item.value)
    };
    final uploads = <String, Map>{};
    final id = const Uuid().v4();
    var completed = 0;
    final selectedIds = selected.toList(growable: false);
    var localRows = const <String, String>{};
    for (final (index, item) in selectedIds.indexed) {
      if (index % _auxPageSize == 0) {
        final page = selectedIds.sublist(
            index, (index + _auxPageSize).clamp(0, selectedIds.length));
        localRows = await store.readMany([
          for (final id in page) ...[
            'sync.aux.value.$id',
            'sync.aux.pending.$id',
            '${prefix}baseline.$id',
            '$pendingPrefix$id',
            '${prefix}remote.$id',
          ],
        ]);
      }
      final key = cloudName(item);
      final local = localRows['sync.aux.value.$item'];
      final pending = localRows['sync.aux.pending.$item'];
      final baseline =
          ownBaselines[item] ?? localRows['${prefix}baseline.$item'];
      expected['sync.aux.value.$item'] = local;
      expected['sync.aux.pending.$item'] = pending;
      expected['$pendingPrefix$item'] = localRows['$pendingPrefix$item'];
      changes['$pendingPrefix$item'] = null;
      var record = incoming[item];
      var remote = localRows['${prefix}remote.$item'];
      if (record != null) {
        if (record['deleted'] == true) {
          remote = null;
        } else {
          final path = record['path'];
          if (path is! String ||
              !path.startsWith('$root/objects/') ||
              path.contains('..')) throw const WebDavSyncException('云端数据路径无效');
          final payload = await decodeJsonInBackground(
              utf8.decode(await client.read(path)));
          if (payload is! Map ||
              payload['key'] != key ||
              payload['value'] is! String)
            throw const WebDavSyncException('云端数据内容无效');
          remote = payload['value'] as String;
          if (_auxDigest(remote) != record['hash'])
            throw const WebDavSyncException('云端数据校验失败');
        }
      }
      final localHash = _auxDigest(local), remoteHash = _auxDigest(remote);
      String? chosen;
      if (downloadOnly) {
        chosen = remote;
      } else if (key.startsWith(diaryVersionPrefix) &&
          localHash.isNotEmpty &&
          remoteHash.isNotEmpty &&
          localHash != remoteHash) {
        final order = _versionTime(local!).compareTo(_versionTime(remote!));
        // Use a stable tie break if two devices report the same timestamp.
        chosen =
            order > 0 || (order == 0 && localHash.compareTo(remoteHash) > 0)
                ? local
                : remote;
      } else if (localHash == remoteHash || remoteHash == (baseline ?? '')) {
        chosen = local;
      } else if (localHash == (baseline ?? '')) {
        chosen = remote;
      } else if (key.startsWith(diaryVersionPrefix) &&
          (local == 'null' || record?['deleted'] == true)) {
        // A cleanup beats a concurrent rewrite of the same history row.
        chosen = null;
      } else {
        // Indexes are references, and can safely union; deleted records remain
        // absent and repository validation removes their stale references.
        final a = local == null ? null : await decodeJsonInBackground(local);
        final b = remote == null ? null : await decodeJsonInBackground(remote);
        if (key.startsWith('diary.trash.') && a is String && b is String) {
          final left = await decodeJsonInBackground(a),
              right = await decodeJsonInBackground(b);
          if (left is Map &&
              right is Map &&
              jsonEncode(left['entry']) == jsonEncode(right['entry'])) {
            chosen = remote;
          } else {
            // Retain both recoverable trash versions instead of blocking diary sync.
            changes['sync.aux.conflict.$item.${const Uuid().v4()}'] = local;
            chosen = remote;
          }
        } else if (a is List && b is List) {
          chosen = jsonEncode({...a, ...b}.toList());
        } else if (localHash.isEmpty || remoteHash.isEmpty) {
          chosen = localHash.isEmpty ? remote : local;
        } else {
          // Never silently overwrite an independently edited value. Preserve
          // the journal and cursor, show a conflict that can be explicitly
          // resolved with "download from cloud" after making a manual backup.
          throw WebDavSyncException(
              '整理数据在两台设备上同时修改，请先备份本地，再从云端下载：${_auxLabel(key)}');
        }
      }
      final chosenHash = _auxDigest(chosen);
      if (downloadOnly || chosenHash != localHash) {
        if (isNativeAuxiliaryKey(key)) {
          expected[key] = await store.read(key);
          final value = chosen == null ? null : jsonDecode(chosen) as String?;
          if (value != null &&
              key.startsWith(narrativeArchivePrefix) &&
              !MemoryThreadArchive.acceptsBackupRecord(key, value)) {
            throw const WebDavSyncException('云端线索档案记录无效');
          }
          changes[key] = value;
          changes['sync.aux.value.$item'] = chosen ?? 'null';
        }
      }
      if (!downloadOnly && chosenHash != remoteHash) {
        if (chosenHash.isEmpty) {
          record = {'deleted': true};
        } else {
          final path = '$root/objects/$id/$item.json';
          await client.mkdirAll('$root/objects/$id');
          final bytes = _jsonBytes({'key': key, 'value': chosen});
          await client.write(path, bytes);
          if (base64Encode(await client.read(path)) != base64Encode(bytes))
            throw const WebDavSyncException('整理数据上传校验失败');
          record = {'path': path, 'hash': chosenHash};
        }
        uploads[item] = record!;
      }
      if (chosenHash != localHash && !isNativeAuxiliaryKey(key)) {
        changes['sync.aux.apply.$item'] =
            jsonEncode({'before': local, 'value': chosen});
        changes['sync.aux.value.$item'] = chosen ?? 'null';
      }
      changes['${prefix}baseline.$item'] = chosenHash;
      changes['${prefix}remote.$item'] = chosen;
      changes['${prefix}ack.$item'] = pending;
      completed++;
      WebDavSyncService.synchronizationStatus.value =
          '正在同步整理数据 $completed/${selected.length}';
    }
    String? newCursor = head;
    if (uploads.isNotEmpty) {
      await client.mkdirAll('$root/commits');
      final path = '$root/commits/$id.json';
      final bytes =
          _jsonBytes({'version': 1, 'parent': head, 'changes': uploads});
      await client.write(path, bytes);
      if (base64Encode(await client.read(path)) != base64Encode(bytes))
        throw const WebDavSyncException('整理数据提交校验失败');
      final published = await decodeJsonInBackground(utf8.decode(bytes));
      await store.write({
        '${prefix}publication.$id':
            sha256.convert(utf8.encode(jsonEncode(published))).toString()
      });
      await conditional.writeVersion('$root/head.json',
          await client.encode(_jsonBytes({'version': 1, 'commit': id})),
          etag: revision?.etag);
      newCursor = id;
    } else {
      final latest = await conditional.readVersion('$root/head.json');
      if (latest?.etag != revision?.etag)
        throw const WebDavSyncException('云端数据已更新，请重试');
    }
    changes['${prefix}cursor'] = newCursor;
    changes['${prefix}initialized'] = '1';
    if (!await store.compareAndWrite(expected, changes))
      throw const WebDavSyncException('同步期间整理数据已更改，请重试');
    await _replayAuxiliary(store);
    final more = ids.difference(selected).isNotEmpty;
    if (more) DiaryChangeBus.requestSync();
    return more;
  }

  Future<void> _replayAuxiliary(DiaryStorage store) async {
    final keys = await store.keysWithPrefix('sync.aux.apply.');
    for (final key in keys) {
      final id = key.substring('sync.aux.apply.'.length);
      final request = await store.read(key);
      if (request == null) continue;
      final data = await decodeJsonInBackground(request) as Map;
      await SharedPreferences.applyCloudValue(
          cloudName(id), data['value'] as String?,
          expected: data['before'] as String? ?? 'null');
      await store.compareAndWrite({key: request}, {key: null});
    }
    if (keys.isNotEmpty) DiaryChangeBus.refreshPages();
  }

  Future<void> _initializeThreadArchiveJournal(DiaryStorage store) async {
    const marker = 'sync.aux.threadArchive.v2.initialized';
    if (await store.read(marker) != null) return;
    for (final page
        in _auxPages(await store.keysWithPrefix(narrativeArchivePrefix))) {
      final keys = [for (final key in page) 'sync.aux.value.${cloudKey(key)}'];
      final values = await store.readMany([...page, ...keys]);
      final expected = <String, String?>{};
      final write = <String, String?>{};
      for (final key in page) {
        final value = values[key];
        final mirror = 'sync.aux.value.${cloudKey(key)}';
        if (value == null || values[mirror] != null) continue;
        expected[key] = value;
        expected[mirror] = null;
        write[key] = value;
      }
      if (write.isNotEmpty && !await store.compareAndWrite(expected, write)) {
        throw const WebDavSyncException('同步期间线索档案已更改，请重试');
      }
    }
    await store.write({marker: '1'});
  }

  String _auxLabel(String key) => key.startsWith('ai.embeddings.')
      ? '检索索引'
      : key.startsWith('calendar.')
          ? '纪念日'
          : key.startsWith('memory.')
              ? '记忆'
              : '日记整理';
}

DateTime _versionTime(String encoded) {
  final value = jsonDecode(jsonDecode(encoded) as String) as Map;
  return DateTime.parse(value['recordedAt'] as String);
}
