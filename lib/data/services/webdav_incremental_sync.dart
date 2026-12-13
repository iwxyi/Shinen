part of 'webdav_sync_service.dart';

String _diaryDigest(DiaryEntry? entry) => entry == null
    ? ''
    : sha256.convert(utf8.encode(jsonEncode(entry.toJson()))).toString();

extension _IncrementalSynchronization on WebDavSyncService {
  Future<List<WebDavDiaryConflict<DiaryEntry>>> _synchronizeIncrementally(
    Map<String, WebDavConflictChoice> choices,
    Map<String, String> reviewed, {
    bool downloadOnly = false,
  }) async {
    final config = await _configRepository.loadConfig();
    _requireConfigured(config);
    final client = _backupClient(config);
    client.setTimeouts(const Duration(seconds: 30));
    final transport = client.client;
    if (transport is! WebDavConditionalClient) {
      throw const WebDavSyncException('当前连接不支持条件同步');
    }
    final conditional = transport as WebDavConditionalClient;
    final store = await _diaryRepository.synchronizationStorage();
    final scope = sha256
        .convert(utf8.encode(jsonEncode([
          config.normalizedUrl,
          config.username,
          config.normalizedRoot,
        ])))
        .toString();
    final prefix = 'webdav.incremental.$scope.';
    final savedCursor = await store.read('${prefix}cursor');
    final cursor = downloadOnly ? null : savedCursor;
    final syncRoot = '${config.normalizedRoot}/sync';
    final headPath = '$syncRoot/head.json';
    final headVersion = await conditional.readVersion(headPath);
    if (headVersion != null && headVersion.etag == null) {
      throw const WebDavSyncException('服务器未返回 ETag，无法安全同步');
    }
    if (downloadOnly && headVersion == null)
      throw const WebDavSyncException('云端暂无同步数据');
    String? head;
    if (headVersion != null) {
      final document = await decodeJsonInBackground(
          utf8.decode(await client.decode(headVersion.bytes))) as Map;
      if (document['version'] != 1 || document['commit'] is! String) {
        throw const WebDavSyncException('云端同步版本无效');
      }
      head = document['commit'] as String;
    }
    final incoming = <String, Map<String, dynamic>>{};
    final seen = <String>{};
    final ownBaselines = <String, String>{};
    final publications = <String>[];
    var next = head;
    while (next != cursor) {
      if (next == null) {
        if (cursor != null) throw const WebDavSyncException('云端同步历史已改变');
        break;
      }
      if (!RegExp(r'^[0-9a-f-]{36}$').hasMatch(next) || !seen.add(next)) {
        throw const WebDavSyncException('云端同步历史无效');
      }
      final commit = await decodeJsonInBackground(
              utf8.decode(await client.read('$syncRoot/commits/$next.json')))
          as Map;
      if (commit['version'] != 1 || commit['changes'] is! Map) {
        throw const WebDavSyncException('云端变更记录无效');
      }
      final publicationKey = '${prefix}publication.$next';
      final ownPublication = await store.read(publicationKey);
      final isOwnPublication = ownPublication ==
          sha256.convert(utf8.encode(jsonEncode(commit))).toString();
      if (isOwnPublication) publications.add(publicationKey);
      var decodedRecords = 0;
      for (final item in (commit['changes'] as Map).entries) {
        if (++decodedRecords % 16 == 0)
          await Future<void>.delayed(Duration.zero);
        final id = item.key as String;
        final record = Map<String, dynamic>.from(item.value as Map);
        if (record['entry'] != null) {
          final entry = DiaryEntry.fromJson(
              Map<String, dynamic>.from(record['entry'] as Map));
          if (entry.id != id) throw const WebDavSyncException('云端日记 ID 无效');
        }
        if (isOwnPublication) {
          final entry = record['entry'] == null
              ? null
              : DiaryEntry.fromJson(
                  Map<String, dynamic>.from(record['entry'] as Map));
          ownBaselines.putIfAbsent(id, () => _diaryDigest(entry));
        }
        incoming.putIfAbsent(id, () => record);
      }
      next = commit['parent'] as String?;
    }
    // Import existing snapshot archives once when establishing the log.
    if (!downloadOnly && head == null && cursor == null) {
      final legacyManifest =
          await conditional.readVersion(_manifestPath(config));
      if (legacyManifest != null) {
        final preview = await previewRestore();
        if (preview.invalidFiles.isNotEmpty)
          throw const WebDavSyncException('云端日记文件损坏');
        for (final entry in preview.allRemoteEntries) {
          incoming[entry.id] = {
            'entry': entry.toJson(),
            'mediaRoot': preview.config.normalizedRoot
          };
        }
      }
    }
    final ids = incoming.keys.toSet();
    final pending = <String, String?>{};
    final pendingKeys = await store.keysWithPrefix('diary.sync.pending.');
    final markers = await store.readMany(pendingKeys);
    final acknowledgements = await store.readMany([
      for (final key in pendingKeys)
        '${prefix}ack.${key.substring('diary.sync.pending.'.length)}',
    ]);
    for (final key in pendingKeys) {
      final id = key.substring('diary.sync.pending.'.length);
      final marker = markers[key];
      if (marker != acknowledgements['${prefix}ack.$id']) ids.add(id);
    }
    if (cursor == null)
      ids.addAll((await _diaryRepository.listEntryDates()).keys);
    final expected = <String, String?>{'${prefix}cursor': savedCursor};
    final local = <String, DiaryEntry>{};
    final remote = <String, DiaryEntry>{};
    final remoteRecords = <String, Map<String, dynamic>>{};
    final baseline = <String, String>{};
    var prepared = 0;
    final orderedIds = ids.toList(growable: false);
    for (var offset = 0; offset < orderedIds.length; offset += 64) {
      final page =
          orderedIds.sublist(offset, (offset + 64).clamp(0, orderedIds.length));
      final records = await store.readMany([
        for (final id in page) ...[
          'diary.entries.$id',
          'diary.sync.pending.$id',
          if (!ownBaselines.containsKey(id)) '${prefix}baseline.$id',
          if (!incoming.containsKey(id)) '${prefix}remote.$id',
        ],
      ]);
      for (final id in page) {
        if (++prepared % 16 == 0) await Future<void>.delayed(Duration.zero);
        final key = 'diary.entries.$id';
        final raw = records[key];
        expected[key] = raw;
        if (raw != null) {
          local[id] =
              DiaryEntry.fromJson(jsonDecode(raw) as Map<String, dynamic>);
        }
        final marker = records['diary.sync.pending.$id'];
        pending[id] = marker;
        expected['diary.sync.pending.$id'] = marker;
        final common = ownBaselines[id] ?? records['${prefix}baseline.$id'];
        if (common != null && common.isNotEmpty) baseline[id] = common;
        final cached = records['${prefix}remote.$id'];
        final record = incoming[id] ??
            (cached == null
                ? null
                : Map<String, dynamic>.from(jsonDecode(cached) as Map));
        if (record != null) {
          remoteRecords[id] = record;
          if (record['entry'] != null) {
            remote[id] = DiaryEntry.fromJson(
                Map<String, dynamic>.from(record['entry'] as Map));
          }
        }
      }
    }
    final digests = Map<DiaryEntry, String>.identity();
    String digest(DiaryEntry? entry) => entry == null
        ? ''
        : digests.putIfAbsent(entry, () => _diaryDigest(entry));
    var hashed = 0;
    for (final entry in [...local.values, ...remote.values]) {
      digest(entry);
      if (++hashed % 16 == 0) await Future<void>.delayed(Duration.zero);
    }
    final plan = planWebDavDiaryMerge(
        baseline: baseline, local: local, remote: remote, revision: digest);
    if (!downloadOnly &&
        plan.conflicts.any((conflict) =>
            !choices.containsKey(conflict.id) ||
            reviewed[conflict.id] !=
                WebDavSyncService.conflictRevision(conflict))) {
      return plan.conflicts;
    }
    final merged =
        Map<String, DiaryEntry>.of(downloadOnly ? remote : plan.entries);
    final copies = <String, String>{};
    for (final conflict in downloadOnly
        ? <WebDavDiaryConflict<DiaryEntry>>[]
        : plan.conflicts) {
      final choice = choices[conflict.id]!;
      final chosen = choice == WebDavConflictChoice.remote
          ? conflict.remote
          : conflict.local;
      if (chosen != null) merged[conflict.id] = chosen;
      if (choice == WebDavConflictChoice.both && conflict.remote != null) {
        final id = const Uuid().v4();
        final original = conflict.remote!;
        merged[id] = DiaryEntry.fromJson({
          ...original.toJson(),
          'id': id,
          'attachments': original.attachments
              .map((attachment) => {
                    ...attachment.toJson(),
                    'entryId': id,
                    'relativePath':
                        'media/$id/${attachment.relativePath.split('/').last}',
                  })
              .toList(),
        });
        copies[id] = conflict.id;
        ids.add(id);
        expected['diary.entries.$id'] = null;
        expected['diary.sync.pending.$id'] = null;
      }
    }
    final commitId = const Uuid().v4();
    final mediaRoot = '$syncRoot/media/$commitId';
    WebDavSyncService.synchronizationStatus.value = '正在同步 0/${ids.length} 篇';
    var processedEntries = 0;
    final uploads = <String, Map<String, dynamic>>{};
    final downloads = <String, Uint8List>{};
    for (final id in ids) {
      if (++prepared % 16 == 0) await Future<void>.delayed(Duration.zero);
      final entry = merged[id];
      final remoteEntry = remote[id];
      final sourceId = copies[id] ?? id;
      final source = remote[sourceId];
      final fromRemote = source != null &&
          (copies.containsKey(id) || digest(entry) == digest(source));
      if (entry != null &&
          ((fromRemote && digest(entry) != digest(local[id])) ||
              digest(entry) != digest(remoteEntry) ||
              head == null)) {
        for (var i = 0; i < entry.attachments.length; i++) {
          final attachment = entry.attachments[i];
          final Uint8List? bytes;
          if (fromRemote) {
            final sourceRoot = remoteRecords[sourceId]!['mediaRoot'] as String;
            if (!sourceRoot.startsWith('${config.normalizedRoot}/') &&
                sourceRoot != config.normalizedRoot) {
              throw const WebDavSyncException('云端附件路径无效');
            }
            bytes = Uint8List.fromList(await client.read(_remoteMediaPath(
                config.copyWith(remoteRoot: sourceRoot),
                source.attachments[i].relativePath)));
            downloads[attachment.relativePath] = bytes;
          } else {
            bytes = await _mediaRepository.readAttachment(attachment);
          }
          if (bytes == null) throw const WebDavSyncException('日记缺少附件');
          if (!downloadOnly &&
              (digest(entry) != digest(remoteEntry) || head == null)) {
            final path = _remoteMediaPath(
                config.copyWith(remoteRoot: mediaRoot),
                attachment.relativePath);
            await client.mkdirAll(path.substring(0, path.lastIndexOf('/')));
            await client.write(path, bytes);
            if (base64Encode(await client.read(path)) != base64Encode(bytes)) {
              throw const WebDavSyncException('云端附件校验失败');
            }
          }
        }
      }
      if (!downloadOnly &&
          (digest(entry) != digest(remoteEntry) || head == null)) {
        uploads[id] = {'entry': entry?.toJson(), 'mediaRoot': mediaRoot};
      }
      processedEntries++;
      WebDavSyncService.synchronizationStatus.value =
          '正在同步 $processedEntries/${ids.length} 篇';
    }
    WebDavSyncService.synchronizationStatus.value = '正在确认同步结果';
    String? committedHead = head;
    if (uploads.isNotEmpty) {
      await client.mkdirAll('$syncRoot/commits');
      final commitPath = '$syncRoot/commits/$commitId.json';
      final body =
          _jsonBytes({'version': 1, 'parent': head, 'changes': uploads});
      await client.write(commitPath, body);
      if (base64Encode(await client.read(commitPath)) != base64Encode(body)) {
        throw const WebDavSyncException('云端变更校验失败');
      }
      final publishedDocument = jsonDecode(utf8.decode(body));
      await store.write({
        '${prefix}publication.$commitId': sha256
            .convert(utf8.encode(jsonEncode(publishedDocument)))
            .toString()
      });
      await conditional.writeVersion(headPath,
          await client.encode(_jsonBytes({'version': 1, 'commit': commitId})),
          etag: headVersion?.etag);
      committedHead = commitId;
    } else {
      final currentHead = await conditional.readVersion(headPath);
      if (currentHead?.etag != headVersion?.etag) {
        throw const WebDavSyncException('云端同步版本已更改，请重试');
      }
    }
    final changes = <String, String?>{
      '${prefix}cursor': committedHead,
      for (final publication in publications) publication: null,
      if (downloadOnly)
        for (final key in await store.keysWithPrefix('${prefix}publication.'))
          key: null,
    };
    for (final id in ids) {
      if (++prepared % 16 == 0) await Future<void>.delayed(Duration.zero);
      final entry = merged[id];
      if (digest(entry) != digest(local[id])) {
        changes['diary.entries.$id'] =
            entry == null ? null : jsonEncode(entry.toJson());
        changes['diary.sync.pending.$id'] = pending[id];
        if (entry == null && local[id] != null) {
          changes['diary.trash.$id'] = jsonEncode({
            'entry': local[id]!.toJson(),
            'deletedAt': DateTime.now().toIso8601String(),
          });
        }
        if (entry != null) {
          changes['diary.trash.$id'] = null;
          for (final attachment in entry.attachments) {
            final bytes = downloads[attachment.relativePath];
            if (bytes != null)
              await _mediaRepository.saveAttachmentBytes(
                  attachment: attachment, bytes: bytes);
          }
        }
      }
      final record = uploads[id] ??
          remoteRecords[id] ??
          {'entry': null, 'mediaRoot': mediaRoot};
      changes['${prefix}remote.$id'] = jsonEncode(record);
      changes['${prefix}baseline.$id'] = digest(entry);
      changes['${prefix}ack.$id'] = pending[id];
    }
    if (!await store.compareAndWrite(expected, changes)) {
      throw const WebDavSyncException('同步期间本机日记已更改，请重试');
    }
    if (changes.keys.any((key) => key.startsWith('diary.entries.'))) {
      DiaryChangeBus.bump();
    }
    return [];
  }
}
