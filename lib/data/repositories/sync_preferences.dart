import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart' as raw;
import 'package:uuid/uuid.dart';
import 'diary_repository.dart';
import 'diary_change_bus.dart';
import 'diary_storage_backend.dart';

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
    ].any(key.startsWith);

String cloudKey(String key) => base64Url.encode(utf8.encode(key));
String cloudName(String id) => utf8.decode(base64Url.decode(id));

// Existing repositories retain their typed preferences API. Every successful
// content mutation also leaves a durable coalesced journal entry in the DB.
class SharedPreferences implements raw.SharedPreferences {
  SharedPreferences._(this.delegate);
  final raw.SharedPreferences delegate;
  static raw.SharedPreferences? _owner;
  static Future<SharedPreferences> getInstance() async {
    final delegate = await raw.SharedPreferences.getInstance();
    if (!identical(delegate, _owner)) {
      _owner = delegate;
      _tail = Future.value();
    }
    return SharedPreferences._(delegate);
  }

  static Future<void> _tail = Future.value();
  static Future<void> flush() => _tail;
  static Future<void> initializeJournal({DiaryStorage? storage}) async {
    final prefs = await raw.SharedPreferences.getInstance();
    final store =
        storage ?? await const DiaryRepository().synchronizationStorage();
    final keys = prefs.getKeys().where(isCloudDataKey).toSet();
    for (final prefix in ['diary.trash.', 'diary.recovery.']) {
      keys.addAll(await store.keysWithPrefix(prefix));
    }
    for (final id in await store.keysWithPrefix('sync.aux.value.')) {
      keys.add(cloudName(id.substring('sync.aux.value.'.length)));
    }
    var n = 0;
    for (final key in keys) {
      final id = cloudKey(key);
      final value = jsonEncode(
          key.startsWith('diary.trash.') || key.startsWith('diary.recovery.')
              ? await store.read(key)
              : prefs.get(key));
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
    if (!isCloudDataKey(key)) return action();
    final future = _tail.then((_) async {
      if (!identical(delegate, _owner)) return false;
      final before = jsonEncode(delegate.get(key));
      final ok = await action();
      final value = jsonEncode(delegate.get(key));
      if (ok && before != value) {
        final id = cloudKey(key);
        final store = await const DiaryRepository().synchronizationStorage();
        final marker = const Uuid().v4();
        await store.write({
          'sync.aux.value.$id': value,
          'sync.aux.pending.$id': marker,
          for (final target in await store.keysWithPrefix('sync.aux.target.'))
            'webdav.aux.${target.substring('sync.aux.target.'.length)}.pending.$id':
                marker,
        });
        DiaryChangeBus.requestSync();
      }
      return ok;
    });
    _tail = future.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return future;
  }

  static Future<void> applyCloudValue(String key, String? encoded,
      {String? expected}) {
    final future =
        _tail.then((_) => _applyCloudValue(key, encoded, expected: expected));
    _tail = future.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return future;
  }

  static Future<void> _applyCloudValue(String key, String? encoded,
      {String? expected}) async {
    final prefs = await raw.SharedPreferences.getInstance();
    final current = jsonEncode(prefs.get(key));
    if (expected != null &&
        current != expected &&
        current != (encoded ?? 'null')) return;
    final value = encoded == null ? null : jsonDecode(encoded);
    final bool ok;
    if (value == null) {
      ok = await prefs.remove(key);
    } else if (value is String) {
      ok = await prefs.setString(key, value);
    } else if (value is bool) {
      ok = await prefs.setBool(key, value);
    } else if (value is int) {
      ok = await prefs.setInt(key, value);
    } else if (value is double) {
      ok = await prefs.setDouble(key, value);
    } else if (value is List) {
      ok = await prefs.setStringList(key, value.cast<String>());
    } else {
      throw const FormatException('云端数据类型无效');
    }
    if (!ok) throw StateError('云端数据保存失败');
  }

  @override
  Set<String> getKeys() => delegate.getKeys();
  @override
  Object? get(String key) => delegate.get(key);
  @override
  String? getString(String key) => delegate.getString(key);
  @override
  bool? getBool(String key) => delegate.getBool(key);
  @override
  int? getInt(String key) => delegate.getInt(key);
  @override
  double? getDouble(String key) => delegate.getDouble(key);
  @override
  List<String>? getStringList(String key) => delegate.getStringList(key);
  @override
  bool containsKey(String key) => delegate.containsKey(key);
  @override
  Future<void> reload() => delegate.reload();
  @override
  Future<bool> setString(String key, String value) =>
      _mutate(key, () => delegate.setString(key, value));
  @override
  Future<bool> setStringList(String key, List<String> value) =>
      _mutate(key, () => delegate.setStringList(key, value));
  @override
  Future<bool> setBool(String key, bool value) =>
      _mutate(key, () => delegate.setBool(key, value));
  @override
  Future<bool> setInt(String key, int value) =>
      _mutate(key, () => delegate.setInt(key, value));
  @override
  Future<bool> setDouble(String key, double value) =>
      _mutate(key, () => delegate.setDouble(key, value));
  @override
  Future<bool> remove(String key) => _mutate(key, () => delegate.remove(key));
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
