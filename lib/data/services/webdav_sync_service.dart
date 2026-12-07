import 'diary_background.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:trace_stone/data/repositories/sync_preferences.dart';
import 'package:uuid/uuid.dart';
import 'package:crypto/crypto.dart';

import '../repositories/ai_analysis_queue_repository.dart';
import '../repositories/ai_embedding_repository.dart';
import '../models/diary_entry.dart';
import '../models/webdav_config.dart';
import '../repositories/diary_media_repository.dart';
import '../repositories/diary_media_store.dart';
import '../repositories/diary_repository.dart';
import '../repositories/diary_change_bus.dart';
import '../repositories/diary_storage_backend.dart';
import '../repositories/entry_summary_repository.dart';
import '../repositories/insight_repository.dart';
import '../repositories/webdav_config_repository.dart';
import 'ai_analysis_queue_runner.dart';
import 'webdav_client_factory.dart';
import 'webdav_client_port.dart';
import 'webdav_encrypted_client.dart';
import 'webdav_diary_merge.dart';
import 'webdav_auto_sync.dart';

part 'webdav_incremental_sync.dart';
part 'webdav_auxiliary_sync.dart';

class WebDavSyncService {
  static final synchronizationStatus = ValueNotifier<String>('');
  static bool _restoringBackup = false;
  static bool _syncing = false;
  static Completer<void>? _syncFinished;
  static bool _backingUp = false;
  static bool get isBackingUp => _backingUp;
  static final backupStatus = ValueNotifier<String>('');
  static final backupProgress = ValueNotifier<WebDavSyncProgress?>(null);
  static String? backupDiagnostic;
  static bool get isSyncing => _syncing || _backingUp;

  Future<List<WebDavDiaryConflict<DiaryEntry>>> synchronize({
    Map<String, WebDavConflictChoice> choices = const {},
    Map<String, String> reviewed = const {},
    bool downloadOnly = false,
    bool automatic = false,
  }) async {
    if (isSyncing || _restoringBackup)
      throw const WebDavSyncException('同步或恢复正在进行');
    _syncing = true;
    final finished = Completer<void>();
    _syncFinished = finished;
    synchronizationStatus.value = '正在检查云端更新';
    try {
      final conflicts = await _synchronizeIncrementally(choices, reviewed,
          downloadOnly: downloadOnly);
      if (conflicts.isEmpty && !_backingUp) {
        var more = await _syncAuxiliary(downloadOnly: downloadOnly);
        while (more && !automatic && !_backingUp) {
          await Future<void>.delayed(Duration.zero);
          more = await _syncAuxiliary(downloadOnly: false);
        }
      }
      synchronizationStatus.value =
          conflicts.isEmpty ? '同步完成' : '有 ${conflicts.length} 篇日记冲突，点击处理';
      return conflicts;
    } on Object catch (error) {
      synchronizationStatus.value = '同步失败：$error';
      rethrow;
    } finally {
      _syncing = false;
      _syncFinished = null;
      finished.complete();
      if (_backingUp && WebDavAutoSync.enabled.value)
        synchronizationStatus.value = '等待手动备份完成';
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
    final manifest = await decodeJsonInBackground(
        utf8.decode(await source.read(manifestPath)));
    if (manifest is! Map<String, dynamic> || manifest['entries'] is! List) {
      throw const WebDavSyncException('云端备份清单无效');
    }
    final paths = <String>{};
    for (final item in manifest['entries'] as List) {
      final path = item is Map ? item['path'] : null;
      final entryPath =
          path is String ? _manifestEntryPath(snapshotConfig, path) : null;
      if (entryPath == null) throw const WebDavSyncException('云端日记路径无效');
      item['path'] = entryPath.substring(oldRoot.length + 1);
      if (!paths.add(entryPath)) continue;
      final entries = await _decodeBackupEntries(await source.read(entryPath));
      if (entries == null) throw const WebDavSyncException('云端日记文件无效');
      for (final entry in entries) {
        for (final attachment in entry.attachments) {
          paths.add(_remoteMediaPath(snapshotConfig, attachment.relativePath));
        }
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
    final manifest = await decodeJsonInBackground(utf8.decode(bytes));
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
  }) async {
    if (_backingUp || _restoringBackup)
      throw const WebDavSyncException('备份或恢复正在进行');
    _backingUp = true;
    backupProgress.value = null;
    backupDiagnostic = null;
    final activeSync = _syncFinished?.future;
    backupStatus.value = activeSync == null ? '正在准备手动备份' : '等待当前同步完成';
    WebDavAutoSync.pauseForBackup();
    try {
      await activeSync;
      backupStatus.value = '正在准备手动备份';
      final result = await _backupAll(onProgress: (progress) {
        backupProgress.value = progress;
        backupStatus.value =
            '${progress.stage} ${progress.completed}/${progress.total}';
        onProgress?.call(progress);
      });
      backupStatus.value = '手动备份完成';
      return result;
    } on Object catch (error, stack) {
      backupDiagnostic =
          'Shinen WebDAV error\ntime=${DateTime.now().toIso8601String()}\noperation=备份\nerror=$error\nstackTrace=\n$stack';
      backupStatus.value = '手动备份失败：$error';
      rethrow;
    } finally {
      _backingUp = false;
      backupProgress.value = null;
      WebDavAutoSync.resumeAfterBackup();
    }
  }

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
    final entryPaths = <String, String>{};
    final pending = <DiaryEntry>[];
    var pendingBytes = 0, batchIndex = 0;
    Future<void> flushEntries() async {
      if (pending.isEmpty) return;
      final relative = pending.length == 1
          ? 'entries/${pending.single.id}.json'
          : 'entries/batches/${batchIndex++}.json';
      final payload = pending.length == 1
          ? _entryPayload(pending.single)
          : {
              'schemaVersion': 2,
              'entries': pending.map((entry) => entry.toJson()).toList(),
            };
      if (pending.length > 1)
        await client.mkdirAll('${_entriesPath(config)}/batches');
      await writeVerified(
          '${config.normalizedRoot}/$relative', _jsonBytes(payload));
      for (final entry in pending) entryPaths[entry.id] = relative;
      completed += pending.length;
      onProgress?.call(WebDavSyncProgress(
          stage: '备份日记', completed: completed, total: total));
      pending.clear();
      pendingBytes = 0;
      await Future<void>.delayed(Duration.zero);
    }

    // Bound both count and UTF-8 size. An oversized diary remains a single file.
    for (final entry in ordered) {
      final size = _jsonBytes(_entryPayload(entry)).length;
      if (pending.isNotEmpty &&
          (pending.length >= 100 || pendingBytes + size > 512 * 1024)) {
        await flushEntries();
      }
      pending.add(entry);
      pendingBytes += size;
      if (pending.length >= 100 || pendingBytes >= 512 * 1024)
        await flushEntries();
    }
    await flushEntries();
    for (final entry in ordered) {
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
    onProgress?.call(
        WebDavSyncProgress(stage: '校验备份', completed: completed, total: total));
    final now = DateTime.now();
    await writeVerified(
      _manifestPath(config),
      _jsonBytes({
        'app': 'Shinen',
        'schemaVersion': 3,
        'generatedAt': now.toIso8601String(),
        'entryCount': ordered.length,
        'mediaCount': mediaTotal,
        'dataItemCount': dataSnapshot.length,
        'entries': ordered
            .map((entry) => {
                  'id': entry.id,
                  'date': DiaryEntry.dateKey(entry.date),
                  'updatedAt': entry.updatedAt.toIso8601String(),
                  'path': entryPaths[entry.id],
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

  WebDavConfig _snapshotConfig(WebDavConfig root, String id) {
    if (!RegExp(r'^[0-9a-f-]{36}$').hasMatch(id))
      throw const WebDavSyncException('备份位置无效');
    return root.copyWith(remoteRoot: '${root.normalizedRoot}/snapshots/$id');
  }

  Future<List<({String id, DateTime? date, int count})>>
      listBackupHistory() async {
    final root = await _configRepository.loadConfig();
    _requireConfigured(root);
    final client = _backupClient(root);
    final items = <({String id, DateTime? date, int count})>[];
    final directories =
        await client.readDir('${root.normalizedRoot}/snapshots');
    for (final directory in directories.where((item) => item.isDir)) {
      final id = directory.name.replaceAll('/', '');
      if (!RegExp(r'^[0-9a-f-]{36}$').hasMatch(id)) continue;
      final config = _snapshotConfig(root, id);
      final data = await decodeJsonInBackground(
          utf8.decode(await client.read(_manifestPath(config))));
      if (data is Map)
        items.add((
          id: id,
          date: DateTime.tryParse('${data['generatedAt']}'),
          count: data['entryCount'] as int? ?? 0
        ));
    }
    items.sort((a, b) =>
        (b.date ?? DateTime(1970)).compareTo(a.date ?? DateTime(1970)));
    return items;
  }

  Future<WebDavRestoreResult> restoreNewer({
    WebDavProgressCallback? onProgress,
  }) async {
    final plan = await previewRestore(onProgress: onProgress);
    return restorePreview(plan, onProgress: onProgress);
  }

  Future<WebDavRestorePreview> previewRestore({
    String? snapshotId,
    WebDavProgressCallback? onProgress,
  }) async {
    final root = await _configRepository.loadConfig();
    _requireConfigured(root);
    final client = _backupClient(root);
    client.setTimeouts(const Duration(seconds: 30));
    final config = snapshotId == null
        ? await _resolveSnapshot(client, root)
        : _snapshotConfig(root, snapshotId);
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
      final decoded = await _decodeBackupEntries(await client.read(file.path));
      if (decoded == null) {
        invalidFiles.add(file.name);
      }
      for (final entry in decoded ?? <DiaryEntry>[]) {
        scanned++;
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
          completed: entryFiles.indexOf(file) + 1,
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
      scannedCount: scanned,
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
    final snapshotPrefix = '${root.normalizedRoot}/snapshots/';
    final config = preview.config.normalizedRoot.startsWith(snapshotPrefix)
        ? _snapshotConfig(root,
            preview.config.normalizedRoot.substring(snapshotPrefix.length))
        : await _resolveSnapshot(client, root);
    if (config.normalizedRoot != preview.config.normalizedRoot ||
        config.url != preview.config.url ||
        config.username != preview.config.username) {
      throw const WebDavSyncException('备份位置已变更，请重新预览后恢复');
    }
    await WebDavAutoSync.setEnabled(false);
    if (isSyncing) throw const WebDavSyncException('同步正在进行，请稍后恢复');
    final selected = selectedEntryIds?.toSet();
    final allRemoteEntries = preview.allRemoteEntries;
    final toSave = (selected == null
            ? (overwriteLocal ? allRemoteEntries : preview.entriesToRestore)
            : allRemoteEntries.where((entry) => selected.contains(entry.id)))
        .toList(growable: false);
    _restoringBackup = true;
    final queue = const AiAnalysisQueueRepository();
    var queueWasPaused = true;
    try {
      queueWasPaused = await queue.isPaused();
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
    } finally {
      _restoringBackup = false;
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
      final decoded = await decodeJsonInBackground(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) return null;
      final rawEntries = decoded['entries'];
      if (rawEntries is! List) return null;

      final files = <WebDavRemoteFile>[];
      final seen = <String>{};
      for (final rawEntry in rawEntries) {
        if (rawEntry is! Map) continue;
        final rawPath = rawEntry['path'];
        if (rawPath is! String) continue;
        final path = _manifestEntryPath(config, rawPath);
        if (path == null || !seen.add(path)) continue;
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
    final items = <String, Object?>{
      ...await _diaryRepository.exportAuxiliaryRecords(),
    };
    for (final key in prefs.getKeys()) {
      if (!_isRecoverablePreferenceKey(key) || _isDiaryAuxiliaryKey(key))
        continue;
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
      final decoded = await decodeJsonInBackground(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) return 0;
      final rawItems = decoded['items'];
      if (rawItems is! Map) return 0;
      final prefs = await SharedPreferences.getInstance();
      final remoteKeys = rawItems.keys.map((key) => key.toString()).toSet();
      if (replaceExisting) {
        for (final key in prefs.getKeys().where(_isRecoverablePreferenceKey)) {
          if (!remoteKeys.contains(key) && !_isDiaryAuxiliaryKey(key)) {
            await prefs.remove(key);
          }
        }
      }
      final diaryRecords = <String, String>{
        for (final item in rawItems.entries)
          if (_isDiaryAuxiliaryKey(item.key.toString()) && item.value is String)
            item.key.toString(): item.value as String,
      };
      await _diaryRepository.restoreAuxiliaryRecords(diaryRecords,
          replaceExisting: replaceExisting);
      var restored = diaryRecords.length;
      for (final item in rawItems.entries) {
        final key = item.key.toString();
        if (!_isRecoverablePreferenceKey(key) || _isDiaryAuxiliaryKey(key))
          continue;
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

  Future<List<WebDavInspectionSection>> inspectBackup() async {
    final root = await _configRepository.loadConfig();
    _requireConfigured(root);
    final client = _backupClient(root);
    client.setTimeouts(const Duration(seconds: 30));
    final local = await _diaryRepository.listEntryDates();
    final transport = client.client;
    final head = transport is WebDavConditionalClient
        ? await (transport as WebDavConditionalClient)
            .readVersion('${root.normalizedRoot}/sync/head.json')
        : null;
    final rows = <WebDavInspectionSection>[];
    if (head != null) {
      final document = await decodeJsonInBackground(
          utf8.decode(await client.decode(head.bytes)));
      if (document is! Map ||
          document['version'] != 1 ||
          document['commit'] is! String) {
        throw const WebDavSyncException('云端同步版本无效');
      }
      final remote = <String, Map>{};
      final seen = <String>{};
      String? next = document['commit'] as String;
      while (next != null) {
        if (!RegExp(r'^[0-9a-f-]{36}$').hasMatch(next) || !seen.add(next)) {
          throw const WebDavSyncException('云端同步历史无效');
        }
        final commit = await decodeJsonInBackground(utf8.decode(await client
            .read('${root.normalizedRoot}/sync/commits/$next.json')));
        if (commit is! Map ||
            commit['version'] != 1 ||
            commit['changes'] is! Map) {
          throw const WebDavSyncException('云端变更记录无效');
        }
        for (final change in (commit['changes'] as Map).entries) {
          if (change.key is! String || change.value is! Map) {
            throw const WebDavSyncException('云端变更记录无效');
          }
          remote.putIfAbsent(change.key as String, () => change.value as Map);
        }
        next = commit['parent'] as String?;
      }
      final store = await _diaryRepository.synchronizationStorage();
      final scope = sha256
          .convert(utf8.encode(jsonEncode(
              [root.normalizedUrl, root.username, root.normalizedRoot])))
          .toString();
      final prefix = 'webdav.incremental.$scope.';
      var synced = 0, cloudOnly = 0, deletions = 0, attachments = 0;
      for (final item in remote.entries) {
        final entry = item.value['entry'];
        if (entry == null) {
          deletions++;
          continue;
        }
        if (entry is! Map) throw const WebDavSyncException('云端日记无效');
        attachments += (entry['attachments'] as List? ?? []).length;
        if (!local.containsKey(item.key)) {
          cloudOnly++;
          continue;
        }
        final marker = await store.read('diary.sync.pending.${item.key}');
        final ack = await store.read('${prefix}ack.${item.key}');
        final baseline = await store.read('${prefix}baseline.${item.key}');
        final cached = await store.read('${prefix}remote.${item.key}');
        // Count acknowledged identical versions, not just IDs present remotely.
        final cachedRecord =
            cached == null ? null : await decodeJsonInBackground(cached);
        if (marker == ack &&
            baseline != null &&
            cachedRecord is Map &&
            jsonEncode(cachedRecord['entry']) == jsonEncode(entry)) synced++;
      }
      rows.add(WebDavInspectionSection(
        title: '云同步',
        caption: '已同步 / 本地',
        items: [
          ('日记', '$synced / ${local.length} 篇'),
          if (local.length > synced) ('待同步', '${local.length - synced} 篇'),
          if (cloudOnly > 0) ('待下载', '$cloudOnly 篇'),
          if (attachments > 0) ('云端附件', '$attachments 个'),
        ],
      ));
    } else {
      rows.add(WebDavInspectionSection(
          title: '云同步',
          caption: '已同步 / 本地',
          items: [('日记', '0 / ${local.length} 篇')],
          emptyMessage: '尚未同步'));
    }
    final auxiliary = await _inspectAuxiliary(client, root);
    final cloud = rows.removeAt(0);
    rows.insert(
        0,
        WebDavInspectionSection(
          title: cloud.title,
          caption: cloud.caption,
          items: [...cloud.items, ...auxiliary],
          emptyMessage: auxiliary.isEmpty ? cloud.emptyMessage : null,
        ));
    final files = await client.readDir(root.normalizedRoot);
    if (files.any((file) => file.name == 'manifest.json')) {
      final config = await _resolveSnapshot(client, root);
      final manifest = await decodeJsonInBackground(
          utf8.decode(await client.read(_manifestPath(config))));
      if (manifest is! Map) throw const WebDavSyncException('云端备份清单无效');
      final remoteData = (manifest['dataItemCount'] as int? ?? 0) > 0
          ? await decodeJsonInBackground(utf8
              .decode(await client.read(_recoverablePreferencesPath(config))))
          : null;
      final remoteKeys = remoteData is Map && remoteData['items'] is Map
          ? (remoteData['items'] as Map).keys.cast<String>()
          : const <String>[];
      final prefs = await SharedPreferences.getInstance();
      final store = await _diaryRepository.synchronizationStorage();
      final localKeys = <String>{
        ...prefs.getKeys().where((key) => !_isDiaryAuxiliaryKey(key)),
        ...await store.keysWithPrefix('diary.trash.'),
        ...await store.keysWithPrefix('diary.recovery.')
      };
      final backedUp = _inspectionCategories(remoteKeys),
          current = _inspectionCategories(localKeys);
      final generatedAt =
          DateTime.tryParse('${manifest['generatedAt']}')?.toLocal();
      rows.add(WebDavInspectionSection(
        title: '最近一次手动备份',
        caption: '备份 / 本地',
        updatedAt: generatedAt,
        items: [
          (
            '日记',
            '${manifest['entryCount'] ?? (manifest['entries'] as List? ?? []).length} / ${local.length} 篇'
          ),
          if ((manifest['mediaCount'] as int? ?? 0) > 0)
            ('照片与附件', '${manifest['mediaCount']} 个'),
          for (final label in _inspectionLabels)
            if ((backedUp[label] ?? 0) > 0 || (current[label] ?? 0) > 0)
              (label, '${backedUp[label] ?? 0} / ${current[label] ?? 0} 项'),
        ],
      ));
    } else {
      rows.add(const WebDavInspectionSection(
          title: '最近一次手动备份', items: [], emptyMessage: '暂无备份'));
    }
    return rows;
  }

  static const _inspectionLabels = [
    '摘要与总结',
    '日记感悟',
    '记忆',
    '纪念日',
    '行动计划',
    '回收站',
    '恢复草稿',
    '搜索数据',
    '探索记录',
    '个性化设置',
  ];

  String? _inspectionCategory(String key) {
    if (key.endsWith('.index') ||
        key.endsWith('.latest') ||
        key.endsWith('.last') ||
        key.startsWith('ai.embeddings.entryIndex.') ||
        key.startsWith('ai.embeddings.typeIndex.')) return null;
    for (final group in <String, List<String>>{
      '摘要与总结': ['ai.entrySummaries.', 'ai.periodSummaries.'],
      '日记感悟': ['diary.insights.'],
      '记忆': ['memory.entries.'],
      '纪念日': ['calendar.memories.'],
      '行动计划': ['stone.tasks.'],
      '回收站': ['diary.trash.'],
      '恢复草稿': ['diary.recovery.'],
      '搜索数据': ['ai.embeddings.'],
      '探索记录': ['ai.researchSessions.'],
      '个性化设置': [
        'theme.',
        'ai.profilePreferences.',
        'ai.feedback.',
        'ai.relationshipMergeHistory.'
      ],
    }.entries) {
      if (group.value.any(key.startsWith)) return group.key;
    }
    return null;
  }

  Map<String, int> _inspectionCategories(Iterable<String> keys) {
    final counts = <String, int>{};
    for (final key in keys) {
      final label = _inspectionCategory(key);
      if (label != null) counts.update(label, (n) => n + 1, ifAbsent: () => 1);
    }
    return counts;
  }

  Future<List<(String, String)>> _inspectAuxiliary(
      WebDavEncryptedClient client, WebDavConfig config) async {
    final transport = client.client;
    final remote = <String, Map>{};
    if (transport is WebDavConditionalClient) {
      final revision = await (transport as WebDavConditionalClient)
          .readVersion('${config.normalizedRoot}/sync/data/head.json');
      if (revision != null) {
        final head = await decodeJsonInBackground(
            utf8.decode(await client.decode(revision.bytes)));
        if (head is! Map || head['version'] != 1 || head['commit'] is! String)
          throw const WebDavSyncException('云端数据版本无效');
        String? next = head['commit'] as String;
        final seen = <String>{};
        while (next != null) {
          if (!RegExp(r'^[0-9a-f-]{36}$').hasMatch(next) || !seen.add(next))
            throw const WebDavSyncException('云端数据历史无效');
          final commit = await decodeJsonInBackground(utf8.decode(await client
              .read('${config.normalizedRoot}/sync/data/commits/$next.json')));
          if (commit is! Map ||
              commit['version'] != 1 ||
              commit['changes'] is! Map)
            throw const WebDavSyncException('云端数据记录无效');
          for (final item in (commit['changes'] as Map).entries) {
            if (item.key is! String ||
                item.value is! Map ||
                !isCloudDataKey(cloudName(item.key as String)))
              throw const WebDavSyncException('云端数据项目无效');
            remote.putIfAbsent(item.key as String, () => item.value as Map);
          }
          next = commit['parent'] as String?;
        }
      }
    }
    await SharedPreferences.flush();
    final prefs = await SharedPreferences.getInstance();
    final store = await _diaryRepository.synchronizationStorage();
    final localKeys = <String>{
      ...prefs
          .getKeys()
          .where((key) => isCloudDataKey(key) && !_isDiaryAuxiliaryKey(key)),
      ...await store.keysWithPrefix('diary.trash.'),
      ...await store.keysWithPrefix('diary.recovery.'),
    };
    final current = _inspectionCategories(localKeys);
    final synced = <String, int>{}, downloads = <String, int>{};
    final scope = sha256
        .convert(utf8.encode(jsonEncode(
            [config.normalizedUrl, config.username, config.normalizedRoot])))
        .toString();
    final prefix = 'webdav.aux.$scope.';
    final records = await store.readMany([
      for (final id in remote.keys) ...[
        'sync.aux.pending.$id',
        '${prefix}ack.$id',
        '${prefix}baseline.$id',
      ],
    ]);
    // Read only commit metadata and acknowledgements; never fetch vector bodies.
    for (final item in remote.entries) {
      if (item.value['deleted'] == true) continue;
      final key = cloudName(item.key),
          label = _inspectionCategory(cloudName(item.key));
      if (label == null) continue;
      if (!localKeys.contains(key)) {
        downloads.update(label, (n) => n + 1, ifAbsent: () => 1);
      } else if (records['${prefix}baseline.${item.key}'] != null &&
          records['${prefix}baseline.${item.key}'] == item.value['hash'] &&
          records['sync.aux.pending.${item.key}'] ==
              records['${prefix}ack.${item.key}']) {
        synced.update(label, (n) => n + 1, ifAbsent: () => 1);
      }
    }
    return [
      for (final label in _inspectionLabels) ...[
        if ((current[label] ?? 0) > 0 || (downloads[label] ?? 0) > 0)
          (label, '${synced[label] ?? 0} / ${current[label] ?? 0} 项'),
        if ((downloads[label] ?? 0) > 0) ('$label待下载', '${downloads[label]} 项'),
      ],
    ];
  }

  Future<int> _previewRecoverablePreferences(
    WebDavClient client,
    WebDavConfig config,
  ) async {
    final bytes = await client.read(_recoverablePreferencesPath(config));
    if (bytes.isEmpty) return 0;
    try {
      final decoded = await decodeJsonInBackground(utf8.decode(bytes));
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

  bool _isDiaryAuxiliaryKey(String key) =>
      (key.startsWith('diary.trash.') && key != 'diary.trash.index') ||
      key.startsWith('diary.recovery.');

  bool _isRecoverablePreferenceKey(String key) {
    if (isCloudDataKey(key)) return true;
    if (_isDiaryAuxiliaryKey(key)) return true;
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

  Future<List<DiaryEntry>?> _decodeBackupEntries(List<int> bytes) async {
    try {
      final decoded = await decodeJsonInBackground(utf8.decode(bytes));
      if (decoded is! Map) return null;
      if (decoded['schemaVersion'] == 2 && decoded['entries'] is List) {
        final items = decoded['entries'] as List;
        if (items.isEmpty || items.length > 100) return null;
        final entries = <DiaryEntry>[];
        final ids = <String>{};
        for (final item in items) {
          if (item is! Map) return null;
          final entry = DiaryEntry.fromJson(Map<String, dynamic>.from(item));
          if (entry.id.isEmpty || !ids.add(entry.id)) return null;
          entries.add(entry);
        }
        return entries;
      }
      final entry = await _decodeEntry(bytes);
      return entry == null ? null : [entry];
    } on Object {
      return null;
    }
  }

  Future<DiaryEntry?> _decodeEntry(List<int> bytes) async {
    try {
      final decoded = await decodeJsonInBackground(utf8.decode(bytes));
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

class WebDavInspectionSection {
  const WebDavInspectionSection(
      {required this.title,
      required this.items,
      this.caption,
      this.updatedAt,
      this.emptyMessage});

  final String title;
  final String? caption;
  final DateTime? updatedAt;
  final String? emptyMessage;
  final List<(String, String)> items;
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
