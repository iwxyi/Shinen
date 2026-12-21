import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart' as raw;
import 'package:uuid/uuid.dart';
import 'diary_repository.dart';
import 'diary_sample_scope.dart';
import 'diary_change_bus.dart';
import 'diary_storage_backend.dart';
import '../services/ui_work_budget.dart';

bool isCloudDataKey(String key) => [
      'memory.entries.',
      'calendar.memories.',
      'diary.insights.',
      'ai.entrySummaries.',
      'ai.entrySummaryRevisions.',
      'ai.entrySegments.',
      'ai.embeddings.',
      'ai.periodSummaries.',
      'ai.periodSummaryStatuses.',
      'theme.',
      'ai.profilePreferences.',
      'ai.relationshipMergeHistory.',
      'ai.researchSessions.',
      'stone.tasks.',
      'ai.feedback.',
      'diary.trash.',
      'diary.recovery.',
      diaryVersionPrefix,
      narrativeArchivePrefix,
    ].any(key.startsWith);

String cloudKey(String key) => base64Url.encode(utf8.encode(key));
String cloudName(String id) => utf8.decode(base64Url.decode(id));

// Existing repositories retain their typed preferences API. Every successful
// content mutation also leaves a durable coalesced journal entry in the DB.
class SharedPreferences implements raw.SharedPreferences {
  SharedPreferences._(this.delegate, [this._sample]);
  final raw.SharedPreferences delegate;
  final Map<String, Object>? _sample;
  static raw.SharedPreferences? _owner;
  static Future<void>? _hydrating;
  static final _databaseValues = <String, Object>{};
  static const _embeddingIndexReady = 'ai.embeddingEntryIndex.v1.ready';
  @visibleForTesting
  static bool useDatabaseForTesting = false;
  static bool _databaseKey(String key) =>
      (kIsWeb || useDatabaseForTesting) &&
      (key.startsWith('ai.') ||
          key.startsWith('diary.insights.') ||
          key.startsWith('memory.entries.') ||
          key.startsWith('calendar.memories.') ||
          key.startsWith('stone.tasks.'));

  static Future<void> _hydrate(raw.SharedPreferences prefs) async {
    final store = await const DiaryRepository().synchronizationStorage();
    final storedKeys = (await store.keysWithPrefix('preferences.v1.')).toSet();
    final paths = storedKeys.toList();
    for (var offset = 0; offset < paths.length; offset += 64) {
      final end = (offset + 64).clamp(0, paths.length);
      final stored = await store.readMany(paths.sublist(offset, end));
      for (final item in stored.entries) {
        await UiWorkBudget.checkpoint();
        final key = cloudName(item.key.substring('preferences.v1.'.length));
        final value = jsonDecode(item.value);
        if (value != null) _databaseValues[key] = value;
      }
    }
    var count = 0;
    for (final key in prefs.getKeys().where(_databaseKey).toList()) {
      final path = 'preferences.v1.${cloudKey(key)}';
      // Database wins after the first successful import. Never overwrite edits
      // with a leftover legacy copy after an interrupted cleanup.
      if (!storedKeys.contains(path)) {
        final value = prefs.get(key);
        if (value == null) continue;
        final encoded = jsonEncode(value);
        await store.write({path: encoded});
        if (await store.read(path) != encoded) throw StateError('数据迁移校验失败');
        _databaseValues[key] = value;
      }
      await prefs.remove(key);
      if (++count % 16 == 0) await Future<void>.delayed(Duration.zero);
    }
  }

  Future<bool> _writeValue(String key, Object? value) async {
    if (_sample case final sample?) {
      if (value == null) {
        sample.remove(key);
      } else {
        sample[key] = value;
      }
      return true;
    }
    if (!_databaseKey(key)) {
      if (value == null) return delegate.remove(key);
      if (value is String) return delegate.setString(key, value);
      if (value is bool) return delegate.setBool(key, value);
      if (value is int) return delegate.setInt(key, value);
      if (value is double) return delegate.setDouble(key, value);
      return delegate.setStringList(key, (value as List).cast<String>());
    }
    final store = await const DiaryRepository().synchronizationStorage();
    // Persist tombstones so interrupted legacy cleanup cannot resurrect deletes.
    await store.write({'preferences.v1.${cloudKey(key)}': jsonEncode(value)});
    if (value == null) {
      _databaseValues.remove(key);
    } else {
      _databaseValues[key] =
          value is List ? List<String>.of(value.cast<String>()) : value;
    }
    return true;
  }

  static Future<SharedPreferences> getInstance() async {
    await UiWorkBudget.checkpoint();
    final delegate = await raw.SharedPreferences.getInstance();
    if (DiarySampleScope.current case final sample?) {
      return SharedPreferences._(delegate, sample.preferences);
    }
    if (!identical(delegate, _owner)) {
      _owner = delegate;
      _tail = Future.value();
      _hydrating = null;
      _databaseValues.clear();
    }
    if (kIsWeb || useDatabaseForTesting) {
      final opening = _hydrating ??= _hydrate(delegate);
      try {
        await opening;
      } catch (_) {
        _hydrating = null;
        rethrow;
      }
    }
    return SharedPreferences._(delegate);
  }

  static Future<void> _tail = Future.value();
  static Future<void> flush() => _tail;

  // Queue records are device-local. Keep the index and the affected records in
  // one transaction on IndexedDB, and retain row-before-index writes on native.
  Future<void> writeLocalAnalysisJobs(
      Map<String, String?> jobs, List<String> index) async {
    const prefix = 'ai.analysis.jobs.';
    const indexKey = '${prefix}index';
    if (_sample == null && _databaseKey(indexKey)) {
      final store = await const DiaryRepository().synchronizationStorage();
      await store.write({
        for (final job in jobs.entries)
          'preferences.v1.${cloudKey('$prefix${job.key}')}':
              jsonEncode(job.value),
        'preferences.v1.${cloudKey(indexKey)}': jsonEncode(index),
      });
      for (final job in jobs.entries) {
        final key = '$prefix${job.key}';
        if (job.value case final value?) {
          _databaseValues[key] = value;
        } else {
          _databaseValues.remove(key);
        }
      }
      _databaseValues[indexKey] = List<String>.of(index);
      return;
    }
    for (final job in jobs.entries) {
      if (!await _writeValue('$prefix${job.key}', job.value)) {
        throw StateError('无法保存队列任务');
      }
    }
    if (!await _writeValue(indexKey, index)) {
      throw StateError('无法保存队列索引');
    }
  }

  // Uses the same serialization as cloud replay, so read/modify/write
  // operations cannot lose updates to a shared index.
  Future<T> editEmbeddingPreferences<T>(
      Future<T> Function(EmbeddingPreferenceEdit) edit) {
    if (_sample != null) return _editSampleEmbeddings(edit);
    return _enqueue(() async {
      if (!identical(delegate, _owner)) {
        throw StateError('本地存储已更换');
      }
      final transaction = EmbeddingPreferenceEdit._(this);
      final result = await edit(transaction);
      await _commitEmbeddingEdit(transaction);
      return result;
    });
  }

  Future<T> _editSampleEmbeddings<T>(
      Future<T> Function(EmbeddingPreferenceEdit) edit) async {
    final transaction = EmbeddingPreferenceEdit._(this);
    final result = await edit(transaction);
    for (final change in transaction._changes.entries) {
      await _writeValue(change.key, change.value);
    }
    await _writeValue(_embeddingIndexReady, transaction.entryIndexReady);
    return result;
  }

  Future<void> _commitEmbeddingEdit(EmbeddingPreferenceEdit edit) async {
    bool changed(String key, Object? after) {
      final before = get(key);
      return before is List && after is List
          ? !listEquals(before, after)
          : before != after;
    }

    final values = <String, String>{
      for (final change in edit._changes.entries)
        if (changed(change.key, change.value))
          change.key: jsonEncode(change.value),
    };
    final ready = edit.entryIndexReady;
    final wasReady = get(_embeddingIndexReady) == true;
    if (values.isEmpty && ready == wasReady) {
      return;
    }
    final store = await const DiaryRepository().synchronizationStorage();
    final targets = values.isEmpty
        ? const <String>[]
        : await store.keysWithPrefix('sync.aux.target.');
    final journal = <String, String?>{};
    for (final change in values.entries) {
      _addJournalChange(journal, targets, change.key, change.value);
    }
    if (_databaseKey(_embeddingIndexReady)) {
      await store.write({
        ...journal,
        'preferences.v1.${cloudKey(_embeddingIndexReady)}': jsonEncode(ready),
        for (final change in values.entries)
          'preferences.v1.${cloudKey(change.key)}': change.value,
      });
      _databaseValues[_embeddingIndexReady] = ready;
      for (final key in values.keys) {
        final value = edit._changes[key];
        if (value == null) {
          _databaseValues.remove(key);
        } else {
          _databaseValues[key] = value;
        }
      }
    } else {
      // Native preferences and the sync journal use separate stores.
      // Leave the index untrusted if either write is interrupted.
      final changesOwnership = values.keys.any(_affectsEmbeddingOwnership);
      if (changesOwnership) await _invalidateEmbeddingIndex();
      for (final key in values.keys) {
        if (!await _writeValue(key, edit._changes[key])) {
          throw StateError('向量保存失败');
        }
      }
      await store.write(journal);
      if (ready &&
          (changesOwnership || !wasReady) &&
          !await _writeValue(_embeddingIndexReady, true)) {
        throw StateError('向量索引状态保存失败');
      }
    }
    if (values.isNotEmpty) DiaryChangeBus.requestSync();
  }

  Future<void> _invalidateEmbeddingIndex() async {
    if (get(_embeddingIndexReady) == true &&
        !await _writeValue(_embeddingIndexReady, false)) {
      throw StateError('向量索引状态保存失败');
    }
  }

  static bool _affectsEmbeddingOwnership(String key) =>
      key.startsWith('ai.embeddings.') &&
      !key.startsWith('ai.embeddings.typeIndex.');

  static void _addJournalChange(Map<String, String?> changes,
      List<String> targets, String key, String value) {
    final id = cloudKey(key);
    final marker = const Uuid().v4();
    changes['sync.aux.value.$id'] = value;
    changes['sync.aux.pending.$id'] = marker;
    for (final target in targets) {
      final scope = target.substring('sync.aux.target.'.length);
      changes['webdav.aux.$scope.pending.$id'] = marker;
    }
  }

  static Future<T> _enqueue<T>(Future<T> Function() action) {
    final future = _tail.then((_) => action());
    _tail = future.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return future;
  }

  static Future<void> initializeJournal({DiaryStorage? storage}) async {
    final prefs = await getInstance();
    final store =
        storage ?? await const DiaryRepository().synchronizationStorage();
    final keys = prefs.getKeys().where(isCloudDataKey).toSet();
    for (final prefix in nativeAuxiliaryPrefixes) {
      keys.addAll(
          (await store.keysWithPrefix(prefix)).where(isNativeAuxiliaryKey));
    }
    for (final id in await store.keysWithPrefix('sync.aux.value.')) {
      keys.add(cloudName(id.substring('sync.aux.value.'.length)));
    }
    var n = 0;
    for (final key in keys) {
      final id = cloudKey(key);
      final value = jsonEncode(
          isNativeAuxiliaryKey(key) ? await store.read(key) : prefs.get(key));
      if (await store.read('sync.aux.value.$id') != value) {
        await store.write({
          'sync.aux.value.$id': value,
          'sync.aux.pending.$id': const Uuid().v4(),
          for (final target in await store.keysWithPrefix('sync.aux.target.'))
            'webdav.aux.${target.substring('sync.aux.target.'.length)}.pending.$id':
                const Uuid().v4(),
        });
      }
      if (++n % 64 == 0) await Future<void>.delayed(Duration.zero);
    }
  }

  Future<bool> _mutate(String key, Future<bool> Function() action) {
    if (_sample != null || !isCloudDataKey(key)) return action();
    return _enqueue(() async {
      if (!identical(delegate, _owner)) return false;
      final before = jsonEncode(get(key));
      if (_affectsEmbeddingOwnership(key)) await _invalidateEmbeddingIndex();
      final ok = await action();
      final value = jsonEncode(get(key));
      if (ok && before != value) {
        final store = await const DiaryRepository().synchronizationStorage();
        final changes = <String, String?>{};
        _addJournalChange(changes,
            await store.keysWithPrefix('sync.aux.target.'), key, value);
        await store.write(changes);
        DiaryChangeBus.requestSync();
      }
      return ok;
    });
  }

  static Future<void> applyCloudValue(String key, String? encoded,
      {String? expected}) {
    return _enqueue(() => _applyCloudValue(key, encoded, expected: expected));
  }

  static Future<void> _applyCloudValue(String key, String? encoded,
      {String? expected}) async {
    final prefs = await getInstance();
    final current = jsonEncode(prefs.get(key));
    if (expected != null &&
        current != expected &&
        current != (encoded ?? 'null')) return;
    final value = encoded == null ? null : jsonDecode(encoded);
    if (value != null &&
        value is! String &&
        value is! bool &&
        value is! num &&
        value is! List) {
      throw const FormatException('云端数据类型无效');
    }
    if (_affectsEmbeddingOwnership(key) && current != (encoded ?? 'null')) {
      await prefs._invalidateEmbeddingIndex();
    }
    final ok = await prefs._writeValue(key, value);
    if (!ok) throw StateError('云端数据保存失败');
  }

  @override
  Set<String> getKeys() => _sample?.keys.toSet() ?? {
        ...delegate.getKeys().where((key) => !_databaseKey(key)),
        ..._databaseValues.keys
      };
  @override
  Object? get(String key) {
    if (_sample case final sample?) return sample[key];
    return _databaseKey(key) ? _databaseValues[key] : delegate.get(key);
  }
  @override
  String? getString(String key) => get(key) as String?;
  @override
  bool? getBool(String key) => get(key) as bool?;
  @override
  int? getInt(String key) => get(key) as int?;
  @override
  double? getDouble(String key) => get(key) as double?;
  @override
  List<String>? getStringList(String key) =>
      (get(key) as List?)?.cast<String>().toList();
  @override
  bool containsKey(String key) {
    if (_sample case final sample?) return sample.containsKey(key);
    return _databaseKey(key) ? _databaseValues.containsKey(key) : delegate.containsKey(key);
  }
  @override
  Future<void> reload() async {
    if (_sample == null) await delegate.reload();
  }
  @override
  Future<bool> setString(String key, String value) =>
      _mutate(key, () => _writeValue(key, value));
  @override
  Future<bool> setStringList(String key, List<String> value) =>
      _mutate(key, () => _writeValue(key, value));
  @override
  Future<bool> setBool(String key, bool value) =>
      _mutate(key, () => _writeValue(key, value));
  @override
  Future<bool> setInt(String key, int value) =>
      _mutate(key, () => _writeValue(key, value));
  @override
  Future<bool> setDouble(String key, double value) =>
      _mutate(key, () => _writeValue(key, value));
  @override
  Future<bool> remove(String key) => _mutate(key, () => _writeValue(key, null));
  @override
  Future<bool> clear() async {
    for (final key in getKeys().toList()) {
      await remove(key);
    }
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class EmbeddingPreferenceEdit {
  EmbeddingPreferenceEdit._(this._prefs)
      : entryIndexReady =
            _prefs.get(SharedPreferences._embeddingIndexReady) == true;

  final SharedPreferences _prefs;
  final _changes = <String, Object?>{};
  bool entryIndexReady;

  Object? get(String key) =>
      _changes.containsKey(key) ? _changes[key] : _prefs.get(key);

  Set<String> get keys => _prefs.getKeys();

  void set(String key, Object? value) {
    if (!key.startsWith('ai.embeddings.')) {
      throw ArgumentError.value(key, 'key');
    }
    _changes[key] = value;
  }
}
