import 'dart:convert';
import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import 'package:crypto/crypto.dart';

import '../repositories/ai_analysis_queue_repository.dart';
import '../repositories/ai_embedding_repository.dart';
import '../models/diary_entry.dart';
import '../models/webdav_config.dart';
import '../repositories/diary_media_repository.dart';
import '../repositories/diary_media_store.dart';
import '../repositories/diary_repository.dart';
import '../repositories/entry_summary_repository.dart';
import '../repositories/insight_repository.dart';
import '../repositories/webdav_config_repository.dart';
import 'ai_analysis_queue_runner.dart';
import 'webdav_client_factory.dart';
import 'webdav_client_port.dart';
import 'webdav_encrypted_client.dart';
import 'webdav_diary_merge.dart';

class WebDavSyncService {
  static bool _syncing = false;
  static bool get isSyncing => _syncing;

  Future<List<WebDavDiaryConflict<DiaryEntry>>> synchronize({
    Map<String, WebDavConflictChoice> choices = const {},
    Map<String, String> reviewed = const {},
  }) async {
    if (_syncing) throw const WebDavSyncException('同步正在进行');
    _syncing = true;
    try {
      final root = await _configRepository.loadConfig();
      _requireConfigured(root);
      final client = _backupClient(root);
      final transport = client.client;
      if (transport is! WebDavConditionalClient) {
        throw const WebDavSyncException('当前连接不支持条件同步');
      }
      await client.mkdirAll(root.normalizedRoot);
      final revision = await (transport as WebDavConditionalClient)
          .readVersion(_manifestPath(root));
      final preview = await previewRestore();
      if (preview.invalidFiles.isNotEmpty) {
        throw const WebDavSyncException('云端日记文件损坏');
      }
      final local = {
        for (final item in await _diaryRepository.listEntries()) item.id: item
      };
      final remote = {
        for (final item in preview.allRemoteEntries) item.id: item
      };
      String digest(DiaryEntry item) =>
          sha256.convert(utf8.encode(jsonEncode(item.toJson()))).toString();
      final prefs = await SharedPreferences.getInstance();
      final scope = sha256.convert(utf8.encode(jsonEncode(
          [root.normalizedUrl, root.username, root.normalizedRoot])));
      final key = 'webdav.baseline.$scope';
      final baseline = Map<String, String>.from(
          jsonDecode(prefs.getString(key) ?? '{}') as Map);
      final plan = planWebDavDiaryMerge(
          baseline: baseline, local: local, remote: remote, revision: digest);
      final unresolved = plan.conflicts
          .where((item) =>
              !choices.containsKey(item.id) ||
              reviewed[item.id] != conflictRevision(item))
          .toList();
      if (unresolved.isNotEmpty) return plan.conflicts;
      final merged = Map.of(plan.entries);
      final remoteSources = <String, DiaryEntry>{};
      for (final item in plan.conflicts) {
        final choice = choices[item.id]!;
        final selected =
            choice == WebDavConflictChoice.remote ? item.remote : item.local;
        if (selected != null) merged[item.id] = selected;
        if (choice == WebDavConflictChoice.both && item.remote != null) {
          final id = const Uuid().v4();
          final original = item.remote!;
          final attachments = original.attachments.map((attachment) {
            final name = attachment.relativePath.split('/').last;
            return {
              ...attachment.toJson(),
              'entryId': id,
              'relativePath': 'media/$id/$name'
            };
          }).toList();
          merged[id] = DiaryEntry.fromJson(
              {...original.toJson(), 'id': id, 'attachments': attachments});
          remoteSources[id] = original;
        }
      }
      final media = <String, Uint8List>{};
      final updates = <DiaryEntry>[];
      for (final item in merged.values) {
        if (local[item.id] != null && digest(local[item.id]!) == digest(item))
          continue;
        updates.add(item);
        final original = remoteSources[item.id] ?? remote[item.id]!;
        for (var index = 0; index < original.attachments.length; index++) {
          final source = original.attachments[index];
          final bytes = await client
              .read(_remoteMediaPath(preview.config, source.relativePath));
          if (bytes.isEmpty) throw const WebDavSyncException('云端备份缺少附件');
          media[item.attachments[index].relativePath] =
              Uint8List.fromList(bytes);
        }
      }
      final current = {
        for (final item in await _diaryRepository.listEntries())
          item.id: digest(item)
      };
      if (current.length != local.length ||
          local.entries
              .any((item) => current[item.key] != digest(item.value))) {
        throw const WebDavSyncException('同步期间本机日记已更改，请重试');
      }
      final remoteChanged = merged.length != remote.length ||
          merged.entries.any((item) =>
              remote[item.key] == null ||
              digest(remote[item.key]!) != digest(item.value));
      if (remoteChanged) {
        await _backupAll(
            entriesOverride: merged.values.toList(),
            mediaOverride: media,
            expected: (root: root, etag: revision?.etag));
      }
      for (final item in updates) {
        final live = await _diaryRepository.getEntryById(item.id);
        if ((live == null ? null : digest(live)) != current[item.id]) {
          throw const WebDavSyncException('同步期间本机日记已更改，请重试');
        }
        for (final attachment in item.attachments) {
          await _mediaRepository.saveAttachmentBytes(
              attachment: attachment, bytes: media[attachment.relativePath]!);
        }
        await _diaryRepository.saveImportedEntries([item]);
      }
      for (final item in local.values) {
        if (merged.containsKey(item.id)) continue;
        final live = await _diaryRepository.getEntryById(item.id);
        if (live != null && digest(live) == digest(item)) {
          await _diaryRepository.moveToTrash(item.id);
        }
      }
      await prefs.setString(key,
          jsonEncode(merged.map((id, item) => MapEntry(id, digest(item)))));
      return [];
    } finally {
      _syncing = false;
    }
  }

  static String conflictRevision(
          WebDavDiaryConflict<DiaryEntry> conflict) =>
      sha256
          .convert(utf8.encode(jsonEncode(
              [conflict.local?.toJson(), conflict.remote?.toJson()])))
          .toString();
  static String sessionPassword = '';

  Future<String> migrateBackupPassword(
    WebDavConfig config, {
    required String oldPassword,
    required String newPassword,
  }) async {
    _requireConfigured(config);
    if (newPassword.isEmpty || newPassword == oldPassword) {
      throw const WebDavSyncException('请输入不同的新备份密码');
    }
    final raw = _clientFactory.create(config);
    raw.setTimeouts(const Duration(seconds: 30));
    final source = WebDavEncryptedClient(raw, oldPassword);
    final target = WebDavEncryptedClient(raw, newPassword);
    final rootManifest = _manifestPath(config);
    final original = await raw.read(rootManifest);
    final snapshotConfig = await _resolveSnapshot(source, config);
    final oldRoot = snapshotConfig.normalizedRoot;
    final newRoot = '${config.normalizedRoot}-password-${const Uuid().v4()}';
    final manifestPath = _manifestPath(snapshotConfig);
    final manifest = jsonDecode(utf8.decode(await source.read(manifestPath)));
    if (manifest is! Map<String, dynamic> || manifest['entries'] is! List) {
      throw const WebDavSyncException('云端备份清单无效');
    }
    final paths = <String>{};
    for (final item in manifest['entries'] as List) {
      final path = item is Map ? item['path'] : null;
      final entryPath =
          path is String ? _manifestEntryPath(snapshotConfig, path) : null;
      if (entryPath == null) throw const WebDavSyncException('云端日记路径无效');
      final bytes = await source.read(entryPath);
      final entry = _decodeEntry(bytes);
      if (entry == null) throw const WebDavSyncException('云端日记文件无效');
      paths.add(entryPath);
      item['path'] = entryPath.substring(oldRoot.length + 1);
      for (final attachment in entry.attachments) {
        paths.add(_remoteMediaPath(snapshotConfig, attachment.relativePath));
      }
    }
    if ((manifest['dataItemCount'] as num? ?? 0) > 0) {
      paths.add(_recoverablePreferencesPath(snapshotConfig));
    }
    Future<void> copyVerified(String path, List<int> bytes) async {
      final relative = path.substring(oldRoot.length + 1);
      if (relative
          .split('/')
          .any((part) => part.isEmpty || part == '..' || part == '.')) {
        throw const WebDavSyncException('云端备份文件路径无效');
      }
      final destination = '$newRoot/$relative';
      await target
          .mkdirAll(destination.substring(0, destination.lastIndexOf('/')));
      await target.write(destination, Uint8List.fromList(bytes));
      if (base64Encode(await target.read(destination)) != base64Encode(bytes)) {
        throw const WebDavSyncException('新备份校验失败');
      }
    }

    await target.mkdirAll('$newRoot/entries');
    for (final path in paths) {
      if (!path.startsWith('$oldRoot/'))
        throw const WebDavSyncException('云端备份文件路径无效');
      final bytes = await source.read(path);
      if (bytes.isEmpty) throw const WebDavSyncException('云端备份缺少文件');
      await copyVerified(path, bytes);
    }
    if (base64Encode(await raw.read(rootManifest)) != base64Encode(original)) {
      throw const WebDavSyncException('原备份已更新，请重新迁移');
    }
    await copyVerified(manifestPath, _jsonBytes(manifest));
    return newRoot;
  }

  WebDavEncryptedClient _backupClient(WebDavConfig config) =>
      WebDavEncryptedClient(_clientFactory.create(config), sessionPassword);

  Future<WebDavConfig> _resolveSnapshot(
    WebDavClient client,
    WebDavConfig config,
  ) async {
    final List<int> bytes;
    try {
      bytes = await client.read(_manifestPath(config));
    } on WebDavEncryptionException {
      rethrow;
    } on Exception {
      final files = await client.readDir(config.normalizedRoot);
      if (files.any((file) => file.name == 'manifest.json')) rethrow;
      return config;
    }
    if (bytes.isEmpty) return config;
    final manifest = jsonDecode(utf8.decode(bytes));
    if (manifest is! Map || !manifest.containsKey('snapshot')) return config;
    final snapshot = manifest['snapshot'];
    if (snapshot is! String || !RegExp(r'^[0-9a-f-]{36}$').hasMatch(snapshot)) {
      throw const WebDavSyncException('云端备份版本无效');
    }
    return config.copyWith(
        remoteRoot: '${config.normalizedRoot}/snapshots/$snapshot');
  }

  const WebDavSyncService({
    DiaryRepository? diaryRepository,
    DiaryMediaStore? mediaRepository,
    WebDavConfigRepository? configRepository,
    WebDavClientFactory? clientFactory,
  })  : _diaryRepository = diaryRepository ?? const DiaryRepository(),
        _mediaRepository = mediaRepository ?? const DiaryMediaRepository(),
        _configRepository = configRepository ?? const WebDavConfigRepository(),
        _clientFactory = clientFactory ?? const PackageWebDavClientFactory();

  final DiaryRepository _diaryRepository;
  final DiaryMediaStore _mediaRepository;
  final WebDavConfigRepository _configRepository;
  final WebDavClientFactory _clientFactory;

  Future<void> testConnection(WebDavConfig config) async {
    _requireConfigured(config);
    final client = _clientFactory.create(config);
    client.setTimeouts(const Duration(seconds: 12));
    await client.ping();
    await client.mkdirAll(config.normalizedRoot);
    await client.mkdirAll(_entriesPath(config));
    await client.mkdirAll(_mediaPath(config));
    await client.mkdirAll(_dataPath(config));
  }

  Future<WebDavBackupResult> backupAll({
    WebDavProgressCallback? onProgress,
  }) =>
      _backupAll(onProgress: onProgress);

  Future<WebDavBackupResult> _backupAll({
    WebDavProgressCallback? onProgress,
    List<DiaryEntry>? entriesOverride,
    Map<String, Uint8List> mediaOverride = const {},
    ({WebDavConfig root, String? etag})? expected,
  }) async {
    final root = await _configRepository.loadConfig();
    final snapshot = const Uuid().v4();
    final config =
        root.copyWith(remoteRoot: '${root.normalizedRoot}/snapshots/$snapshot');
    _requireConfigured(config);
    final client = _backupClient(config);
    client.setTimeouts(const Duration(seconds: 30));
    await client.mkdirAll(root.normalizedRoot);
    final rootFiles = await client.readDir(root.normalizedRoot);
    final manifest = _manifestPath(root);
    final transport = client.client;
    final conditional = transport is WebDavConditionalClient
        ? transport as WebDavConditionalClient
        : null;
    final revision = await conditional?.readVersion(manifest);
    if (expected != null &&
        (root.normalizedUrl != expected.root.normalizedUrl ||
            root.normalizedRoot != expected.root.normalizedRoot ||
            root.username != expected.root.username ||
            revision?.etag != expected.etag)) {
      throw const WebDavSyncException('云端备份已更新，请重新同步');
    }
    final hadManifest =
        rootFiles.any((file) => !file.isDir && file.name == 'manifest.json');
    final previous = conditional != null
        ? (revision == null
            ? null
            : base64Encode(await client.decode(revision.bytes)))
        : (hadManifest ? base64Encode(await client.read(manifest)) : null);
    await client.mkdirAll(_entriesPath(config));
    await client.mkdirAll(_mediaPath(config));
    await client.mkdirAll(_dataPath(config));
    Future<void> writeVerified(String path, Uint8List bytes) async {
      await client.write(path, bytes);
      if (base64Encode(await client.read(path)) != base64Encode(bytes)) {
        throw const WebDavSyncException('云端备份校验失败');
      }
    }

    final entries = entriesOverride ?? await _diaryRepository.listEntries();
    final dataSnapshot = await _recoverablePreferencesSnapshot();
    final ordered = entries.toList()
      ..sort((a, b) {
        final byDate = a.date.compareTo(b.date);
        if (byDate != 0) return byDate;
        return a.createdAt.compareTo(b.createdAt);
      });
    final mediaTotal = ordered.fold<int>(
      0,
      (total, entry) => total + entry.attachments.length,
    );
    final total = ordered.length + mediaTotal + (dataSnapshot.isEmpty ? 0 : 1);
    var completed = 0;
    for (final entry in ordered) {
      await writeVerified(
        _entryPath(config, entry.id),
        _jsonBytes(_entryPayload(entry)),
      );
      completed++;
      onProgress?.call(
        WebDavSyncProgress(
          stage: '备份日记',
          completed: completed,
          total: total,
        ),
      );
      for (final attachment in entry.attachments) {
        final bytes = mediaOverride[attachment.relativePath] ??
            await _mediaRepository.readAttachment(attachment);
        if (bytes == null) {
          throw const WebDavSyncException('本机缺少附件，备份已取消');
        }
        final path = _remoteMediaPath(config, attachment.relativePath);
        await client.mkdirAll(path.substring(0, path.lastIndexOf('/')));
        await writeVerified(path, Uint8List.fromList(bytes));
        completed++;
        onProgress?.call(
          WebDavSyncProgress(
            stage: '备份图片',
            completed: completed,
            total: total,
          ),
        );
      }
    }
    if (dataSnapshot.isNotEmpty) {
      await writeVerified(
        _recoverablePreferencesPath(config),
        _jsonBytes({
          'schemaVersion': 1,
          'generatedAt': DateTime.now().toIso8601String(),
          'items': dataSnapshot,
        }),
      );
      completed++;
      onProgress?.call(
        WebDavSyncProgress(
          stage: '备份数据',
          completed: completed,
          total: total,
        ),
      );
    }
    final now = DateTime.now();
    await writeVerified(
      _manifestPath(config),
      _jsonBytes({
        'app': 'Shinen',
        'schemaVersion': 1,
        'generatedAt': now.toIso8601String(),
        'entryCount': ordered.length,
        'mediaCount': mediaTotal,
        'dataItemCount': dataSnapshot.length,
        'entries': ordered
            .map((entry) => {
                  'id': entry.id,
                  'date': DiaryEntry.dateKey(entry.date),
                  'updatedAt': entry.updatedAt.toIso8601String(),
                  'path': 'entries/${entry.id}.json',
                  'attachments': entry.attachments
                      .map((attachment) => {
                            'id': attachment.id,
                            'path': attachment.relativePath,
                            'mimeType': attachment.mimeType,
                            'sizeBytes': attachment.sizeBytes,
                          })
                      .toList(),
                })
            .toList(),
      }),
    );
    final currentFiles = await client.readDir(root.normalizedRoot);
    final hasManifest =
        currentFiles.any((file) => !file.isDir && file.name == 'manifest.json');
    final current =
        hasManifest ? base64Encode(await client.read(manifest)) : null;
    if (previous != current) {
      throw const WebDavSyncException('云端备份已更新，请重新备份');
    }
    final pointer = _jsonBytes({'schemaVersion': 2, 'snapshot': snapshot});
    if (conditional != null) {
      final etag = revision?.etag;
      if (revision != null &&
          (etag == null || !etag.startsWith('"') || !etag.endsWith('"'))) {
        throw const WebDavSyncException('服务器未提供可用的 ETag，无法安全提交备份');
      }
      await conditional.writeVersion(manifest, await client.encode(pointer),
          etag: etag);
    } else {
      await writeVerified(manifest, pointer);
    }
    await _configRepository.saveLastBackupAt(now);
    return WebDavBackupResult(
      entryCount: ordered.length,
      mediaCount: mediaTotal,
      dataItemCount: dataSnapshot.length,
      completedAt: now,
    );
  }

  Future<WebDavRestoreResult> restoreNewer({
    WebDavProgressCallback? onProgress,
  }) async {
    final plan = await previewRestore(onProgress: onProgress);
    return restorePreview(plan, onProgress: onProgress);
  }

  Future<WebDavRestorePreview> previewRestore({
    WebDavProgressCallback? onProgress,
  }) async {
    final root = await _configRepository.loadConfig();
    _requireConfigured(root);
    final client = _backupClient(root);
    client.setTimeouts(const Duration(seconds: 30));
    final config = await _resolveSnapshot(client, root);
    final entryFiles = await _entryFilesForRestore(client, config);
    final localEntries = await _diaryRepository.listEntries();
    final localById = {for (final entry in localEntries) entry.id: entry};
    final importEntries = <DiaryEntry>[];
    final updateEntries = <WebDavRestoreEntryChange>[];
    final skippedEntries = <DiaryEntry>[];
    final invalidFiles = <String>[];
    final remoteIds = <String>{};
    var scanned = 0;
    for (final file in entryFiles) {
      final bytes = await client.read(file.path);
      scanned++;
      final entry = _decodeEntry(bytes);
      if (entry == null) {
        invalidFiles.add(file.name);
      } else {
        remoteIds.add(entry.id);
        final local = localById[entry.id];
        if (local == null) {
          importEntries.add(entry);
        } else if (entry.updatedAt.isAfter(local.updatedAt)) {
          updateEntries.add(WebDavRestoreEntryChange(
            remote: entry,
            local: local,
          ));
        } else {
          skippedEntries.add(entry);
        }
      }
      onProgress?.call(
        WebDavSyncProgress(
          stage: '读取备份',
          completed: scanned,
          total: entryFiles.length,
        ),
      );
    }
    final restoreEntries = [
      ...importEntries,
      for (final item in updateEntries) item.remote,
    ];
    final mediaCount = restoreEntries.fold<int>(
      0,
      (total, entry) => total + entry.attachments.length,
    );
    final dataItemCount = await _previewRecoverablePreferences(client, config);
    return WebDavRestorePreview(
      scannedCount: entryFiles.length,
      importEntries: importEntries,
      updateEntries: updateEntries,
      skippedEntries: skippedEntries,
      localOnlyEntries: localEntries
          .where((entry) => !remoteIds.contains(entry.id))
          .toList(growable: false),
      invalidFiles: invalidFiles,
      mediaCount: mediaCount,
      dataItemCount: dataItemCount,
      config: config,
    );
  }

  Future<WebDavRestoreResult> restorePreview(
    WebDavRestorePreview preview, {
    WebDavProgressCallback? onProgress,
    bool overwriteLocal = false,
    Set<String>? selectedEntryIds,
    Set<String>? selectedLocalOnlyIds,
  }) async {
    final root = await _configRepository.loadConfig();
    _requireConfigured(root);
    final client = _backupClient(root);
    client.setTimeouts(const Duration(seconds: 30));
    final config = await _resolveSnapshot(client, root);
    if (config.normalizedRoot != preview.config.normalizedRoot ||
        config.url != preview.config.url ||
        config.username != preview.config.username) {
      throw const WebDavSyncException('备份位置已变更，请重新预览后恢复');
    }
    final selected = selectedEntryIds?.toSet();
    final allRemoteEntries = preview.allRemoteEntries;
    final toSave = (selected == null
            ? (overwriteLocal ? allRemoteEntries : preview.entriesToRestore)
            : allRemoteEntries.where((entry) => selected.contains(entry.id)))
        .toList(growable: false);
    final queue = const AiAnalysisQueueRepository();
    final queueWasPaused = await queue.isPaused();
    await queue.setPaused(true);
    await AiAnalysisQueueRunner.waitUntilIdle();
    try {
      return await _restoreSelected(
        preview,
        config,
        client,
        toSave,
        overwriteLocal: overwriteLocal,
        selectedLocalOnlyIds: selectedLocalOnlyIds,
        onProgress: onProgress,
        queueWasPaused: queueWasPaused,
      );
    } catch (_) {
      if (!queueWasPaused) await queue.setPaused(false);
      rethrow;
    }
  }

  Future<WebDavRestoreResult> _restoreSelected(
    WebDavRestorePreview preview,
    WebDavConfig config,
    WebDavClient client,
    List<DiaryEntry> toSave, {
    required bool overwriteLocal,
    required Set<String>? selectedLocalOnlyIds,
    required WebDavProgressCallback? onProgress,
    required bool queueWasPaused,
  }) async {
    final queue = const AiAnalysisQueueRepository();
    final localOnlyIds = selectedLocalOnlyIds ??
        preview.localOnlyEntries.map((entry) => entry.id).toSet();
    final attachmentBytes = <String, Uint8List>{};
    for (final entry in toSave) {
      for (final attachment in entry.attachments) {
        final bytes = await client.read(
          _remoteMediaPath(config, attachment.relativePath),
        );
        if (bytes.isEmpty && (attachment.sizeBytes ?? 0) > 0) {
          throw const WebDavSyncException('云端备份缺少附件，恢复已取消');
        }
        attachmentBytes[attachment.relativePath] = Uint8List.fromList(bytes);
      }
    }
    await _previewRecoverablePreferences(client, config);
    if (overwriteLocal) {
      final localEntries = await _diaryRepository.listEntries();
      for (final entry in localEntries) {
        if (!localOnlyIds.contains(entry.id)) continue;
        await _diaryRepository.moveToTrash(entry.id);
        await _diaryRepository.permanentlyDeleteFromTrash(entry.id);
      }
    }
    final remoteMedia = toSave
        .where((entry) => entry.attachments.isNotEmpty)
        .toList(growable: false);
    for (final entry in toSave) {
      await _mediaRepository.deleteForEntry(entry.id);
    }
    var mediaCompleted = 0;
    var restoredMedia = 0;
    final mediaTotal = remoteMedia.fold<int>(
      0,
      (total, entry) => total + entry.attachments.length,
    );
    for (final entry in remoteMedia) {
      for (final attachment in entry.attachments) {
        final bytes = attachmentBytes[attachment.relativePath]!;
        await _mediaRepository.saveAttachmentBytes(
          attachment: attachment,
          bytes: bytes,
        );
        restoredMedia++;
        mediaCompleted++;
        onProgress?.call(
          WebDavSyncProgress(
            stage: '恢复图片',
            completed: mediaCompleted,
            total: mediaTotal,
          ),
        );
      }
    }
    await _diaryRepository.saveImportedEntries(toSave);
    final restoredDataCount = await _restoreRecoverablePreferences(
      client,
      config,
      replaceExisting: overwriteLocal,
    );
    final now = DateTime.now();
    await _configRepository.saveLastRestoreAt(now);
    await _reconcileAiJobsAfterRestore(toSave);
    if (!queueWasPaused) {
      await queue.setPaused(false);
      await const AiAnalysisQueueRunner().processNext();
    }
    return WebDavRestoreResult(
      scannedCount: preview.scannedCount,
      importedCount: toSave.length,
      mediaCount: restoredMedia,
      dataItemCount: restoredDataCount,
      skippedCount: overwriteLocal
          ? preview.invalidFiles.length
          : preview.skippedEntries.length +
              preview.invalidFiles.length +
              preview.allRemoteEntries
                  .where((entry) => !toSave.any((item) => item.id == entry.id))
                  .length,
      completedAt: now,
    );
  }

  Future<void> _reconcileAiJobsAfterRestore(
    Iterable<DiaryEntry> entries,
  ) async {
    const queue = AiAnalysisQueueRepository();
    const summaryRepository = EntrySummaryRepository();
    const insightRepository = InsightRepository();
    const embeddingRepository = AiEmbeddingRepository();
    for (final entry in entries) {
      final summary = await summaryRepository.getSummary(entry.id);
      final segments = await summaryRepository.listSegments(entry.id);
      final insight = await insightRepository.getInsight(entry.id);
      await queue.deleteJob(entry.id);
      if (summary != null && segments.isNotEmpty && insight != null) {
        await queue.deleteJob('embedding:${entry.id}');
        await queue.enqueueEmbeddingRebuildEntry(
          entry,
          batchId: 'restore:${DateTime.now().microsecondsSinceEpoch}',
          batchLabel: '恢复后重建历史相似度',
        );
        continue;
      }
      final embeddings = await embeddingRepository.listForEntry(entry.id);
      if (embeddings.isEmpty) {
        await queue.enqueueEntry(
          entry,
          batchId: 'restore:${DateTime.now().microsecondsSinceEpoch}',
          batchLabel: '恢复后继续整理日记',
        );
      }
    }
  }

  void _requireConfigured(WebDavConfig config) {
    if (!config.isConfigured) {
      throw const WebDavSyncException('请先填写 WebDAV 地址、账号和密码');
    }
  }

  String _entriesPath(WebDavConfig config) =>
      '${config.normalizedRoot}/entries';

  Future<List<WebDavRemoteFile>> _entryFilesForRestore(
    WebDavClient client,
    WebDavConfig config,
  ) async {
    final manifestFiles = await _entryFilesFromManifest(client, config);
    if (manifestFiles != null) return manifestFiles;

    final files = await client.readDir(_entriesPath(config));
    return files
        .where((file) => !file.isDir && file.name.endsWith('.json'))
        .toList(growable: false);
  }

  Future<List<WebDavRemoteFile>?> _entryFilesFromManifest(
    WebDavClient client,
    WebDavConfig config,
  ) async {
    try {
      final bytes = await client.read(_manifestPath(config));
      if (bytes.isEmpty) return null;
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) return null;
      final rawEntries = decoded['entries'];
      if (rawEntries is! List) return null;

      final files = <WebDavRemoteFile>[];
      for (final rawEntry in rawEntries) {
        if (rawEntry is! Map) continue;
        final rawPath = rawEntry['path'];
        if (rawPath is! String) continue;
        final path = _manifestEntryPath(config, rawPath);
        if (path == null) continue;
        files.add(
          WebDavRemoteFile(
            path: path,
            name: _fileName(path),
            isDir: false,
          ),
        );
      }
      return files;
    } on WebDavEncryptionException {
      rethrow;
    } on Object {
      return null;
    }
  }

  String? _manifestEntryPath(WebDavConfig config, String rawPath) {
    final normalizedPath = rawPath.replaceAll('\\', '/');
    if (normalizedPath.isEmpty) return null;
    final root = config.normalizedRoot;
    final path = normalizedPath.startsWith('/')
        ? normalizedPath
        : '$root/$normalizedPath';
    final entriesPrefix = '${_entriesPath(config)}/';
    if (!path.startsWith(entriesPrefix) ||
        !path.endsWith('.json') ||
        path.contains('/../') ||
        path.endsWith('/..')) {
      return null;
    }
    return path;
  }

  String _fileName(String path) {
    final separator = path.lastIndexOf('/');
    return separator < 0 ? path : path.substring(separator + 1);
  }

  String _mediaPath(WebDavConfig config) => '${config.normalizedRoot}/media';

  String _dataPath(WebDavConfig config) => '${config.normalizedRoot}/data';

  String _manifestPath(WebDavConfig config) =>
      '${config.normalizedRoot}/manifest.json';

  String _entryPath(WebDavConfig config, String id) =>
      '${_entriesPath(config)}/$id.json';

  String _recoverablePreferencesPath(WebDavConfig config) =>
      '${_dataPath(config)}/preferences.json';

  String _remoteMediaPath(WebDavConfig config, String relativePath) {
    final normalized = relativePath
        .replaceAll('\\', '/')
        .split('/')
        .where((part) => part.isNotEmpty && part != '..')
        .join('/');
    return '${config.normalizedRoot}/$normalized';
  }

  Map<String, dynamic> _entryPayload(DiaryEntry entry) => {
        'schemaVersion': 1,
        'entry': entry.toJson(),
      };

  Uint8List _jsonBytes(Map<String, dynamic> value) => Uint8List.fromList(
      utf8.encode(const JsonEncoder.withIndent('  ').convert(value)));

  Future<Map<String, Object?>> _recoverablePreferencesSnapshot() async {
    final prefs = await SharedPreferences.getInstance();
    final items = <String, Object?>{};
    for (final key in prefs.getKeys()) {
      if (!_isRecoverablePreferenceKey(key)) continue;
      final value = prefs.get(key);
      if (value is String ||
          value is bool ||
          value is int ||
          value is double ||
          value is List<String>) {
        items[key] = value;
      }
    }
    return items;
  }

  Future<int> _restoreRecoverablePreferences(
      WebDavClient client, WebDavConfig config,
      {bool replaceExisting = false}) async {
    final bytes = await client.read(_recoverablePreferencesPath(config));
    if (bytes.isEmpty) return 0;
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) return 0;
      final rawItems = decoded['items'];
      if (rawItems is! Map) return 0;
      final prefs = await SharedPreferences.getInstance();
      final remoteKeys = rawItems.keys.map((key) => key.toString()).toSet();
      if (replaceExisting) {
        for (final key in prefs.getKeys().where(_isRecoverablePreferenceKey)) {
          if (!remoteKeys.contains(key)) {
            await prefs.remove(key);
          }
        }
      }
      var restored = 0;
      for (final item in rawItems.entries) {
        final key = item.key.toString();
        if (!_isRecoverablePreferenceKey(key)) continue;
        final value = item.value;
        if (value is String) {
          await prefs.setString(key, value);
        } else if (value is bool) {
          await prefs.setBool(key, value);
        } else if (value is int) {
          await prefs.setInt(key, value);
        } else if (value is double) {
          await prefs.setDouble(key, value);
        } else if (value is List) {
          await prefs.setStringList(key, value.whereType<String>().toList());
        } else {
          continue;
        }
        restored++;
      }
      return restored;
    } on Object {
      return 0;
    }
  }

  Future<List<String>> inspectBackup() async {
    final root = await _configRepository.loadConfig();
    _requireConfigured(root);
    final client = _backupClient(root);
    client.setTimeouts(const Duration(seconds: 30));
    final config = await _resolveSnapshot(client, root);
    final files = await _entryFilesForRestore(client, config);
    final rows = <String>['日记 · ${files.length} 篇'];
    final bytes = await client.read(_manifestPath(config));
    if (bytes.isEmpty) return rows;
    final manifest = jsonDecode(utf8.decode(bytes));
    if (manifest is! Map) return rows;
    if (manifest['mediaCount'] is int) {
      rows.add('附件 · ${manifest['mediaCount']} 个');
    }
    if (manifest['dataItemCount'] is int) {
      rows.add('附加数据 · ${manifest['dataItemCount']} 项');
    }
    for (final item in (manifest['entries'] as List? ?? []).take(100)) {
      if (item is Map && item['id'] is String) {
        rows.add('${item['date'] ?? '日记'} · ${item['id']}');
      }
    }
    return rows;
  }

  Future<int> _previewRecoverablePreferences(
    WebDavClient client,
    WebDavConfig config,
  ) async {
    final bytes = await client.read(_recoverablePreferencesPath(config));
    if (bytes.isEmpty) return 0;
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) return 0;
      final rawItems = decoded['items'];
      if (rawItems is! Map) return 0;
      return rawItems.keys
          .map((key) => key.toString())
          .where(_isRecoverablePreferenceKey)
          .length;
    } on Object {
      return 0;
    }
  }

  bool _isRecoverablePreferenceKey(String key) {
    const exactKeys = {
      'memory.entries.index',
      'calendar.memories.index',
      'diary.insights.index',
      'diary.insights.latest',
      'ai.profilePreferences.index',
      'ai.relationshipMergeHistory.index',
      'ai.researchSessions.index',
      'ai.researchSessions.last',
      'stone.tasks.index',
    };
    const prefixes = [
      'memory.entries.',
      'calendar.memories.',
      'diary.insights.',
      'ai.entrySummaries.',
      'ai.entrySummaryRevisions.',
      'ai.entrySegments.',
      'ai.embeddings.',
      'ai.periodSummaries.',
      'ai.periodSummaryStatuses.',
      'ai.profilePreferences.',
      'ai.relationshipMergeHistory.',
      'ai.researchSessions.',
      'stone.tasks.',
    ];
    if (exactKeys.contains(key)) return true;
    return prefixes.any(key.startsWith);
  }

  DiaryEntry? _decodeEntry(List<int> bytes) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) return null;
      final entryJson = decoded['entry'];
      if (entryJson is Map<String, dynamic>) {
        return DiaryEntry.fromJson(entryJson);
      }
      return DiaryEntry.fromJson(decoded);
    } on Object {
      return null;
    }
  }
}

typedef WebDavProgressCallback = void Function(WebDavSyncProgress progress);

class WebDavSyncProgress {
  const WebDavSyncProgress({
    required this.stage,
    required this.completed,
    required this.total,
  });

  final String stage;
  final int completed;
  final int total;

  double? get fraction => total <= 0 ? null : completed / total;
}

class WebDavBackupResult {
  const WebDavBackupResult({
    required this.entryCount,
    this.mediaCount = 0,
    this.dataItemCount = 0,
    required this.completedAt,
  });

  final int entryCount;
  final int mediaCount;
  final int dataItemCount;
  final DateTime completedAt;
}

class WebDavRestorePreview {
  const WebDavRestorePreview({
    required this.scannedCount,
    required this.importEntries,
    required this.updateEntries,
    required this.skippedEntries,
    required this.localOnlyEntries,
    required this.invalidFiles,
    required this.mediaCount,
    required this.dataItemCount,
    required this.config,
  });

  final int scannedCount;
  final List<DiaryEntry> importEntries;
  final List<WebDavRestoreEntryChange> updateEntries;
  final List<DiaryEntry> skippedEntries;
  final List<DiaryEntry> localOnlyEntries;
  final List<String> invalidFiles;
  final int mediaCount;
  final int dataItemCount;
  final WebDavConfig config;

  int get importCount => importEntries.length;
  int get updateCount => updateEntries.length;
  int get skippedCount => skippedEntries.length + invalidFiles.length;
  int get localOnlyCount => localOnlyEntries.length;
  int get restoreEntryCount => importCount + updateCount;
  bool get hasChanges =>
      restoreEntryCount > 0 || mediaCount > 0 || dataItemCount > 0;

  List<DiaryEntry> get entriesToRestore => [
        ...importEntries,
        for (final item in updateEntries) item.remote,
      ];

  List<DiaryEntry> get allRemoteEntries => [
        ...importEntries,
        for (final item in updateEntries) item.remote,
        ...skippedEntries,
      ];
}

class WebDavRestoreEntryChange {
  const WebDavRestoreEntryChange({
    required this.remote,
    required this.local,
  });

  final DiaryEntry remote;
  final DiaryEntry local;
}

class WebDavRestoreResult {
  const WebDavRestoreResult({
    required this.scannedCount,
    required this.importedCount,
    this.mediaCount = 0,
    this.dataItemCount = 0,
    required this.skippedCount,
    required this.completedAt,
  });

  final int scannedCount;
  final int importedCount;
  final int mediaCount;
  final int dataItemCount;
  final int skippedCount;
  final DateTime completedAt;
}

class WebDavSyncException implements Exception {
  const WebDavSyncException(this.message);

  final String message;

  @override
  String toString() => message;
}
