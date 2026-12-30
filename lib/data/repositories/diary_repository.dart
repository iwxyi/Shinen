import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:trace_stone/data/repositories/sync_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart' as raw_preferences;

import '../models/ai_embedding.dart';
import '../models/diary_entry.dart';
import '../models/diary_version.dart';
import '../models/diary_topic.dart';
import '../models/period_summary.dart';
import '../services/ai_queue_storage.dart';
import '../models/diary_analysis_status.dart';
import 'ai_analysis_queue_repository.dart';
import 'ai_embedding_repository.dart';
import 'ai_feedback_repository.dart';
import 'ai_profile_preference_repository.dart';
import 'ai_prompt_trace_repository.dart';
import 'ai_retrieval_trace_repository.dart';
import 'diary_change_bus.dart';
import 'diary_media_repository.dart';
import 'diary_media_store.dart';
import 'diary_sample_scope.dart';
import 'diary_storage.dart';
import 'diary_storage_migration.dart';
import 'entry_summary_repository.dart';
import 'insight_repository.dart';
import 'memory_repository.dart';
import 'period_summary_repository.dart';
import 'stone_task_repository.dart';
import '../services/profile_projection_service.dart';
import '../services/diary_background.dart';

class DiaryRepository {
  const DiaryRepository({DiaryStorage? storage, DiaryMediaStore? media})
      : _injectedStorage = storage,
        _media = media ?? const DiaryMediaRepository();

  final DiaryStorage? _injectedStorage;
  final DiaryMediaStore _media;

  static const _entryPrefix = 'diary.entries.';
  static const _trashPrefix = 'diary.trash.';
  static const _recoveryPrefix = 'diary.recovery.';
  static const trashRetention = Duration(days: 90);
  static Future<DiaryStorage>? _openingStorage;
  static DiaryStorage? _testStorage;

  /// A snapshot copied from an initialized database can omit migration keys.
  @visibleForTesting
  static void useStorageForTesting(DiaryStorage storage,
      {bool alreadyMigrated = false}) {
    _openingStorage = alreadyMigrated ? Future.value(storage) : null;
    _testStorage = storage;
  }

  Future<DiaryStorage> _storage() async {
    if (_injectedStorage case final storage?) return storage;
    if (DiarySampleScope.current case final sample?) return sample.storage;
    final opening = _openingStorage ??= _openMigratedStorage();
    try {
      return await opening;
    } on Object {
      if (identical(_openingStorage, opening)) _openingStorage = null;
      rethrow;
    }
  }

  static Future<DiaryStorage> _openMigratedStorage() async {
    final storage = _testStorage ?? await openDiaryStorage();
    final prefs = await raw_preferences.SharedPreferences.getInstance();
    await migrateDiaryPreferences(prefs, storage);
    await removeLegacyDiaryCopies(prefs, storage);
    return storage;
  }

  Future<DiaryStorage> synchronizationStorage() => _storage();

  Future<void> saveEntry(DiaryEntry entry,
      {bool notify = true,
      DateTime? expectedRevision,
      bool preserveManualMetadata = false,
      bool editingHistoricalVersion = false}) async {
    await _saveEntry(entry,
        notify: notify,
        expectedRevision: expectedRevision,
        preserveManualMetadata: preserveManualMetadata,
        editingHistoricalVersion: editingHistoricalVersion);
  }

  Future<bool> createEntryIfAbsent(DiaryEntry entry) =>
      _saveEntry(entry, notify: true, createIfAbsent: true);

  Future<bool> _saveEntry(DiaryEntry entry,
      {required bool notify, DateTime? expectedRevision,
      bool createIfAbsent = false, bool preserveManualMetadata = false,
      bool editingHistoricalVersion = false,
      int writeRetries = 2}) async {
    final prefs = await _storage();
    final key = '$_entryPrefix${entry.id}';
    final previousRaw = await prefs.read(key);
    final previous = previousRaw == null
        ? null
        : DiaryEntry.fromJson(jsonDecode(previousRaw) as Map<String, dynamic>);
    final json = entry.toJson();
    if (preserveManualMetadata && previous != null) {
      if (previous.backgroundColor == DiaryColor.none) {
        json.remove('backgroundColor');
      } else {
        json['backgroundColor'] = previous.backgroundColor.name;
      }
      if (previous.colorUpdatedAt case final time?) {
        json['colorUpdatedAt'] = time.toIso8601String();
      }
    }
    final changes = {
      key: jsonEncode(json),
      '$_recoveryPrefix${entry.id}': null,
    };
    final expected = {key: previousRaw};
    if (!createIfAbsent && previous != null &&
        (editingHistoricalVersion ||
            (entry.updatedAt.isAfter(previous.updatedAt) &&
                _editDay(previous.updatedAt) != _editDay(entry.updatedAt)))) {
      final versionKey =
          '${_versionKeys(entry.id)}day-${_editDay(previous.updatedAt)}';
      final archived = await prefs.read(versionKey);
      if (archived == null || !_versionTime(archived).isAfter(previous.updatedAt)) {
        final version = await _snapshot(previous, DiaryVersionKind.daily);
        expected[versionKey] = archived;
        changes[versionKey] = jsonEncode(version.toJson());
      }
    }
    if (createIfAbsent) {
      if (!await prefs.compareAndWrite(
          {key: null, '$_trashPrefix${entry.id}': null}, changes)) {
        return false;
      }
    } else if (expectedRevision != null &&
        (previous == null ||
            !previous.updatedAt.isAtSameMomentAs(expectedRevision))) {
      throw StateError('日记已被修改，请重新读取');
    } else if (!await prefs.compareAndWrite(expected, changes)) {
      if (expectedRevision != null || writeRetries == 0) {
        throw StateError('日记已被修改，请重新读取');
      }
      return _saveEntry(entry,
          notify: notify,
          preserveManualMetadata: preserveManualMetadata,
          editingHistoricalVersion: editingHistoricalVersion,
          writeRetries: writeRetries - 1);
    }
    if (previous == null) {
      await _markPeriodSummaryChanged(entry);
    } else if (previous.date.year != entry.date.year ||
        previous.date.month != entry.date.month) {
      await _markPeriodSummaryChanged(previous);
      await _markPeriodSummaryChanged(entry);
    } else if (previous.content != entry.content ||
        previous.title != entry.title ||
        previous.date != entry.date) {
      await markPeriodAnalysisChanged(entry);
    }
    if (notify) {
      DiaryChangeBus.bump();
    } else {
      DiaryChangeBus.requestSync();
    }
    return true;
  }

  static String _versionKeys(String id) =>
      '$diaryVersionPrefix${Uri.encodeComponent(id)}/';

  static String _editDay(DateTime time) => DiaryEntry.dateKey(time.toLocal());

  static DateTime _versionTime(String raw) => DateTime.parse(
      (jsonDecode(raw) as Map<String, dynamic>)['recordedAt'] as String);

  Future<List<DiaryVersion>> listVersions(String id) async {
    final storage = await _storage();
    final keys = await storage.keysWithPrefix(_versionKeys(id));
    final records = await storage.readMany(keys);
    return records.values
        .map((raw) =>
            DiaryVersion.fromJson(jsonDecode(raw) as Map<String, dynamic>))
        .toList()
      ..sort((a, b) => b.recordedAt.compareTo(a.recordedAt));
  }

  Future<DiaryVersion> _snapshot(DiaryEntry entry, DiaryVersionKind kind,
      {DiaryVersion? source}) async {
    final images = <String, String>{};
    for (final attachment in entry.attachments) {
      if (source?.images[attachment.relativePath] case final cached?) {
        images[attachment.relativePath] = cached;
      } else if (await _media.readAttachment(attachment) case final bytes?) {
        images[attachment.relativePath] = base64Encode(bytes);
      }
    }
    return DiaryVersion.snapshot(entry, kind, images: images);
  }

  Future<void> saveBeforeAiRepair(DiaryEntry entry, {DiaryVersion? source}) async {
    final version = await _snapshot(entry, DiaryVersionKind.beforeAiRepair, source: source);
    final storage = await _storage();
    final key = '${_versionKeys(entry.id)}ai';
    final trashKey = '$_trashPrefix${entry.id}';
    for (var attempt = 0; attempt < 3; attempt++) {
      final records = await storage.readMany([key, trashKey]);
      if (records.containsKey(trashKey)) throw StateError('日记已移入回收站');
      final previous = records[key];
      if (previous != null && _versionTime(previous).isAfter(version.recordedAt)) return;
      if (await storage.compareAndWrite({key: previous, trashKey: null}, {
        key: jsonEncode(version.toJson()),
      })) {
        DiaryChangeBus.requestSync();
        return;
      }
    }
    throw StateError('版本记录正在更新，请重试');
  }

  Future<int> countVersions() async =>
      (await (await _storage()).keysWithPrefix(diaryVersionPrefix)).length;

  Future<void> clearVersions(DiaryVersionCleanup mode, {DateTime? now}) async {
    final storage = await _storage();
    final keys = await storage.keysWithPrefix(diaryVersionPrefix);
    if (keys.isEmpty) return;
    if (mode == DiaryVersionCleanup.all) {
      await storage.write({for (final key in keys) key: null});
      DiaryChangeBus.bump();
      return;
    }
    final cutoff = (now ?? DateTime.now()).subtract(const Duration(days: 7));
    final removals = <String, DateTime>{};
    final latest = <String, (String, DateTime)>{};
    const pageSize = 4;
    for (var offset = 0; offset < keys.length; offset += pageSize) {
      final records = await storage.readMany(
          keys.sublist(offset, (offset + pageSize).clamp(0, keys.length)));
      if (mode == DiaryVersionCleanup.olderThanWeek) {
        for (final record in records.entries) {
          final date = _versionTime(record.value);
          if (date.isBefore(cutoff)) removals[record.key] = date;
        }
      } else {
        for (final record in records.entries) {
          final id = record.key.substring(0, record.key.lastIndexOf('/'));
          final date = _versionTime(record.value);
          final previous = latest[id];
          if (previous == null || date.isAfter(previous.$2) ||
              (date.isAtSameMomentAs(previous.$2) &&
                  record.key.compareTo(previous.$1) > 0)) {
            latest[id] = (record.key, date);
          }
          removals[record.key] = date;
        }
      }
    }
    for (final (key, _) in latest.values) {
      removals.remove(key);
    }
    if (removals.isEmpty) return;

    final removalKeys = removals.keys.toList();
    try {
      for (var offset = 0; offset < removalKeys.length; offset += pageSize) {
        final page = removalKeys.sublist(
            offset, (offset + pageSize).clamp(0, removalKeys.length));
        var committed = false;
        for (var attempt = 0; attempt < 3 && !committed; attempt++) {
          final records = await storage.readMany(page);
          records.removeWhere((key, raw) =>
              !_versionTime(raw).isAtSameMomentAs(removals[key]!));
          committed = records.isEmpty || await storage.compareAndWrite(records, {
            for (final key in records.keys) key: null,
          });
        }
        if (!committed) throw StateError('版本记录正在更新，请重试');
      }
    } finally {
      DiaryChangeBus.bump();
    }
  }

  Future<void> discardUnsavedVersions(String id) async {
    final storage = await _storage();
    if (await storage.read('$_entryPrefix$id') != null) return;
    final keys = await storage.keysWithPrefix(_versionKeys(id));
    if (keys.isEmpty) return;
    if (await storage.compareAndWrite(
        {'$_entryPrefix$id': null, '$_trashPrefix$id': null},
        {for (final key in keys) key: null})) {
      DiaryChangeBus.requestSync();
    }
  }

  Future<List<DiaryEntry>> searchTopic(String value) async {
    final topic = DiaryTopic.normalizeQuery(value).toLowerCase();
    if (topic.isEmpty) return const [];
    final matches = <DiaryEntry>[];
    await for (final page in scanEntries()) {
      matches.addAll(page.where(
        (entry) => DiaryTopic.contains(entry.content, topic),
      ));
    }
    matches.sort((a, b) => b.date.compareTo(a.date));
    return matches;
  }

  Future<void> setBackgroundColor(Iterable<String> ids, DiaryColor color) async {
    final keys = ids.map((id) => '$_entryPrefix$id').toSet();
    if (keys.isEmpty) return;
    final storage = await _storage();
    for (var attempt = 0; attempt < 3; attempt++) {
      final records = await storage.readMany(keys);
      final expected = <String, String?>{};
      final changes = <String, String?>{};
      final now = DateTime.now().toIso8601String();
      for (final item in records.entries) {
        final json = jsonDecode(item.value) as Map<String, dynamic>;
        if ((json['backgroundColor'] ?? DiaryColor.none.name) == color.name) continue;
        expected[item.key] = item.value;
        if (color == DiaryColor.none) {
          json.remove('backgroundColor');
        } else {
          json['backgroundColor'] = color.name;
        }
        json['colorUpdatedAt'] = now;
        changes[item.key] = jsonEncode(json);
      }
      if (changes.isEmpty) return;
      if (await storage.compareAndWrite(expected, changes)) {
        DiaryChangeBus.bump();
        return;
      }
    }
    throw StateError('日记正在更新，请重试');
  }

  Future<void> saveImportedEntries(List<DiaryEntry> entries) async {
    if (entries.isEmpty) return;
    final prefs = await _storage();
    final changes = <String, String?>{};
    final periodChangedEntries = <DiaryEntry>[];
    for (var offset = 0; offset < entries.length; offset += 64) {
      final page =
          entries.sublist(offset, (offset + 64).clamp(0, entries.length));
      final previousRecords =
          await prefs.readMany(page.map((entry) => '$_entryPrefix${entry.id}'));
      for (final entry in page) {
        final previousRaw = previousRecords['$_entryPrefix${entry.id}'];
        final previous = previousRaw == null
            ? null
            : DiaryEntry.fromJson(
                jsonDecode(previousRaw) as Map<String, dynamic>,
              );
        changes['$_entryPrefix${entry.id}'] = jsonEncode(entry.toJson());
        changes['$_recoveryPrefix${entry.id}'] = null;
        if (previous == null) {
          periodChangedEntries.add(entry);
        } else if (previous.date.year != entry.date.year ||
            previous.date.month != entry.date.month) {
          periodChangedEntries
            ..add(previous)
            ..add(entry);
        }
      }
    }
    await prefs.write(changes);
    await _markPeriodSummariesChangedForEntries(periodChangedEntries);
    DiaryChangeBus.bump();
  }

  Future<DiaryEntry?> getEntryById(String id) async {
    final prefs = await _storage();
    final raw = await prefs.read('$_entryPrefix$id');
    if (raw == null) return null;
    return DiaryEntry.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  Future<List<DiaryEntry>> listEntries() async {
    final prefs = await _storage();
    final reconciledIndex = await _activeEntryIds(prefs);
    final rawRecords = <String>[];
    for (var offset = 0; offset < reconciledIndex.length; offset += 64) {
      final page = reconciledIndex.skip(offset).take(64);
      rawRecords.addAll(
          (await prefs.readMany(page.map((id) => '$_entryPrefix$id'))).values);
      await yieldDiaryWork();
    }
    final decoded = await decodeDiaryRecords(rawRecords);
    final entries = <DiaryEntry>[];
    for (var offset = 0; offset < decoded.length; offset += 32) {
      entries.addAll(decoded.skip(offset).take(32).map(DiaryEntry.fromJson));
      await yieldDiaryWork();
    }
    return entries;
  }

  Stream<List<DiaryEntry>> scanEntries(
      {int pageSize = 64, Set<String>? entryIds}) async* {
    final prefs = await _storage();
    final ids =
        entryIds?.toList(growable: false) ?? await _activeEntryIds(prefs);
    final effectivePageSize = pageSize <= 0 ? 64 : pageSize;
    for (var offset = 0; offset < ids.length; offset += effectivePageSize) {
      final nextOffset = offset + effectivePageSize;
      final end = nextOffset > ids.length ? ids.length : nextOffset;
      final entries = <DiaryEntry>[];
      final records = await prefs
          .readMany(ids.sublist(offset, end).map((id) => '$_entryPrefix$id'));
      final decoded = await decodeDiaryRecords(records.values.toList());
      entries.addAll(decoded.map(DiaryEntry.fromJson));
      if (entries.isNotEmpty) yield entries;
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<DiaryEntry?> getEntry(DateTime date) async {
    final entries = await getEntriesForDate(date);
    return entries.firstOrNull;
  }

  Future<List<DiaryEntry>> getEntriesForDate(DateTime date) async {
    return _entriesInRange(date, DateTime(date.year, date.month, date.day + 1));
  }

  Future<String> exportInBackground(String format, String exportedAt) async {
    final storage = await _storage();
    final ids = await _activeEntryIds(storage);
    final records = <String>[];
    for (var offset = 0; offset < ids.length; offset += 128) {
      records.addAll((await storage.readMany(
              ids.skip(offset).take(128).map((id) => '$_entryPrefix$id')))
          .values);
      await Future<void>.delayed(Duration.zero);
    }
    return encodeDiaryExport(records, format, exportedAt);
  }

  Future<Map<String, String>> listEntryDates({DateTime? from, DateTime? through}) async {
    return (await _storage()).dates(
      from == null ? '0000-01-01' : DiaryEntry.dateKey(from),
      through == null || DiaryEntry.dateKey(through) == '9999-12-31'
          ? '9999-12-32'
          : DiaryEntry.dateKey(DateTime(through.year, through.month, through.day + 1)),
    );
  }

  Future<List<DateTime>> recentCreationTimes(Iterable<String> ids) async {
    final storage = await _storage();
    if (storage is! DiaryCreationIndex) return const [];
    return (storage as DiaryCreationIndex).creationTimes(ids.take(128).toList());
  }

  Future<Map<String, DiaryEntryOrder>> entryOrder(List<String> ids) async {
    final storage = await _storage();
    if (storage is DiaryOrderIndex) {
      return (storage as DiaryOrderIndex).readEntryOrder(ids);
    }
    final dates = await listEntryDates();
    final sameDayIds = entriesOnSharedDays(ids, dates);
    final creationTimes = {
      if (sameDayIds.isNotEmpty)
        for (final entry in await getEntriesByIds(sameDayIds))
          entry.id: entry.createdAt,
    };
    return {
      for (final id in ids)
        if (dates[id] case final day?)
          id: (day: day, createdAt: creationTimes[id]),
    };
  }

  Future<List<String>> chronologicalIds(Map<String, String> dates) async {
    final ids = dates.keys.toList();
    final sharedDays = entriesOnSharedDays(ids, dates);
    final times = {
      if (sharedDays.isNotEmpty)
        for (final entry in await getEntriesByIds(sharedDays))
          entry.id: entry.createdAt,
    };
    return ids..sort((a, b) {
        final day = dates[a]!.compareTo(dates[b]!);
        if (day != 0) return day;
        final first = times[a];
        final second = times[b];
        if (first == null || second == null) {
          if (first == second) return a.compareTo(b);
          return first == null ? -1 : 1;
        }
        return compareWithinDay(first, a, second, b);
      });
  }

  Future<Map<String, String>> entryDatesForMonth(DateTime month) async {
    return (await _storage()).dates(
      DiaryEntry.dateKey(DateTime(month.year, month.month)),
      DiaryEntry.dateKey(DateTime(month.year, month.month + 1)),
    );
  }

  Future<List<DiaryEntry>> entriesBetween(DateTime start, DateTime end) =>
      _entriesInRange(start, end);

  Future<List<DiaryEntry>> recentEntries(
      {int limit = 5, String? excludingId, DiaryEntry? beforeEntry}) async {
    final dates = await listEntryDates();
    final sameDay = beforeEntry == null
        ? const <String>{}
        : await earlierEntriesOnSameDay(beforeEntry, dates);
    final candidates = dates.entries
        .where((item) => item.key != excludingId)
        .where((item) =>
            beforeEntry == null ||
            item.value.compareTo(beforeEntry.dayKey) < 0 ||
            sameDay.contains(item.key))
        .toList()
      ..sort((a, b) {
        final day = b.value.compareTo(a.value);
        return day == 0 ? b.key.compareTo(a.key) : day;
      });
    return getEntriesByIds(candidates.take(limit).map((item) => item.key));
  }

  Future<Set<String>> earlierEntriesOnSameDay(
      DiaryEntry entry, Map<String, String> dates) async {
    final ids =
        dates.keys.where((id) => id != entry.id && dates[id] == entry.dayKey);
    if (ids.isEmpty) return const {};
    final entries = await getEntriesByIds(ids);
    return {
      for (final earlier in entries)
        if (compareWithinDay(
                earlier.createdAt, earlier.id, entry.createdAt, entry.id) <
            0)
          earlier.id,
    };
  }

  static int compareWithinDay(
      DateTime at, String id, DateTime otherAt, String otherId) {
    final time = at.compareTo(otherAt);
    return time != 0 ? time : id.compareTo(otherId);
  }

  Future<List<DiaryEntry>> getEntriesByIds(Iterable<String> ids) async {
    final records = await (await _storage())
        .readMany(ids.toSet().map((id) => '$_entryPrefix$id'));
    return records.values
        .map((raw) =>
            DiaryEntry.fromJson(jsonDecode(raw) as Map<String, dynamic>))
        .toList()
      ..sort((a, b) {
        final date = b.date.compareTo(a.date);
        return date == 0 ? b.createdAt.compareTo(a.createdAt) : date;
      });
  }

  Future<List<DiaryEntry>> listEntriesFromMonth(String month) async {
    final start = DateTime.parse('$month-01');
    return _entriesInRange(start, DateTime(9999, 12, 31));
  }

  Future<List<DiaryEntry>> listEntriesForYear(int year) async {
    return _entriesInRange(DateTime(year), DateTime(year + 1));
  }

  Future<Map<String, int>> countEntriesByDayForYear(int year) async {
    final dates = await (await _storage()).dates(
      DiaryEntry.dateKey(DateTime(year)),
      DiaryEntry.dateKey(DateTime(year + 1)),
    );
    final counts = <String, int>{};
    for (final day in dates.values) {
      counts.update(day, (count) => count + 1, ifAbsent: () => 1);
    }
    return counts;
  }

  Future<List<DiaryEntry>> listEntriesForMonth(DateTime date) async {
    return _entriesInRange(
        DateTime(date.year, date.month), DateTime(date.year, date.month + 1));
  }

  Future<List<DiaryEntry>> _entriesInRange(DateTime start, DateTime end) async {
    final first = DiaryEntry.dateKey(start);
    final last = DiaryEntry.dateKey(end);
    final ids = await (await _storage()).dates(first, last);
    final records = await (await _storage())
        .readMany(ids.keys.map((id) => '$_entryPrefix$id'));
    final entries = records.values.map(
        (raw) => DiaryEntry.fromJson(jsonDecode(raw) as Map<String, dynamic>));
    return entries
        .where((entry) =>
            entry.dayKey.compareTo(first) >= 0 &&
            entry.dayKey.compareTo(last) < 0)
        .toList()
      ..sort((a, b) {
        final byDate = b.date.compareTo(a.date);
        return byDate == 0 ? b.createdAt.compareTo(a.createdAt) : byDate;
      });
  }

  Future<void> initializeDateIndex() async {
    await _storage();
  }

  Future<void> moveToTrash(String id, {DateTime? expectedRevision}) =>
      AiQueueStorage.run(() async {
        final prefs = await _storage();
        final key = '$_entryPrefix$id';
        final raw = await prefs.read(key);
        if (raw == null) {
          if (expectedRevision != null) throw StateError('日记已被移除');
          return;
        }
        final deletedEntry =
            DiaryEntry.fromJson(jsonDecode(raw) as Map<String, dynamic>);
        final deletedAt = DateTime.now();
        final trashPayload = {
          'entry': jsonDecode(raw),
          'deletedAt': deletedAt.toIso8601String(),
        };
        final changes = {
          '$_trashPrefix$id': jsonEncode(trashPayload),
          key: null,
          '$_recoveryPrefix$id': null,
        };
        if (expectedRevision == null) {
          await prefs.write(changes);
        } else if (!deletedEntry.updatedAt.isAtSameMomentAs(expectedRevision) ||
            !await prefs.compareAndWrite({key: raw}, changes)) {
          throw StateError('日记已被修改，请重新读取');
        }
        await _stopAiQueueForTrashedEntry(id);
        await _markPeriodSummaryChanged(deletedEntry);
        await _reconcilePeriodJobsAfterRemoval(deletedEntry);
        DiaryChangeBus.bump();
      });

  Future<void> moveManyToTrash(Iterable<String> ids) async {
    for (final id in ids) {
      await moveToTrash(id);
    }
  }

  Future<List<DiaryTrashItem>> listTrashEntries() async {
    await purgeExpiredTrash();
    final prefs = await _storage();
    final ids = await _trashIds(prefs);
    final items = <DiaryTrashItem>[];
    for (final id in ids) {
      final item = await _trashItem(prefs, id);
      if (item != null) {
        items.add(item);
      } else {
        await _removeTrashItem(prefs, id);
      }
    }
    items.sort((a, b) => b.deletedAt.compareTo(a.deletedAt));
    return items;
  }

  Future<void> restoreFromTrash(String id) async {
    final prefs = await _storage();
    final item = await _trashItem(prefs, id);
    if (item == null) return;
    await prefs.write({
      '$_entryPrefix${item.entry.id}': jsonEncode(item.entry.toJson()),
      '$_trashPrefix$id': null,
    });
    await _markPeriodSummaryChanged(item.entry);
    if (await _needsAiRebuild(item.entry)) {
      await const AiAnalysisQueueRepository().enqueueEntry(item.entry);
      await const InsightRepository().saveStatus(DiaryAnalysisStatus(
        entryId: item.entry.id,
        state: DiaryAnalysisState.queued,
        updatedAt: DateTime.now(),
        message: '已从回收站恢复，等待重新整理 AI 资料',
      ));
    }
    DiaryChangeBus.bump();
  }

  Future<void> clearAllDiaries({bool includeTrash = true}) async {
    final prefs = await _storage();
    final trashIds = (await _trashIds(prefs)).toSet();
    final ids = <String>{
      ...await _activeEntryIds(prefs),
      if (includeTrash) ...trashIds,
      for (final key
          in await (await _storage()).keysWithPrefix(_recoveryPrefix))
        key.substring(_recoveryPrefix.length),
    };
    if (!includeTrash) ids.removeAll(trashIds);
    for (final id in ids) {
      await const DiaryMediaRepository().deleteForEntry(id);
      await _deleteAiArtifactsForEntry(id);
      await const PeriodSummaryRepository().deleteForEntry(id);
      await prefs.write({
        '$_entryPrefix$id': null,
        if (includeTrash) '$_trashPrefix$id': null,
        '$_recoveryPrefix$id': null,
        for (final key in await prefs.keysWithPrefix(_versionKeys(id))) key: null,
      });
    }
    if (includeTrash) {
      final remainingVersions = await prefs.keysWithPrefix(diaryVersionPrefix);
      if (remainingVersions.isNotEmpty) {
        await prefs.write({for (final key in remainingVersions) key: null});
      }
    }
    DiaryChangeBus.bump();
  }

  Future<void> clearTrash() async {
    final prefs = await _storage();
    for (final id in await _trashIds(prefs)) {
      await permanentlyDeleteFromTrash(id);
    }
  }

  Future<void> permanentlyDeleteFromTrash(String id) async {
    final prefs = await _storage();
    final key = '$_trashPrefix$id';
    final raw = await prefs.read(key);
    if (raw == null || !await _deleteTrashRecord(prefs, key, raw)) return;
    await _deleteAiArtifactsForEntry(id);
    DiaryChangeBus.bump();
  }

  Future<void> purgeExpiredTrash() async {
    final prefs = await _storage();
    final keys = await prefs.keysWithPrefix(_trashPrefix);
    final now = DateTime.now();
    for (var offset = 0; offset < keys.length; offset += 64) {
      final page = keys.sublist(offset, (offset + 64).clamp(0, keys.length));
      final values = await prefs.readMany(page);
      for (final key in page) {
        final raw = values[key];
        if (raw == null) continue;
        final item = _parseTrashItem(raw);
        if (item != null && !now.isAfter(item.expiresAt)) continue;
        if (await _deleteTrashRecord(prefs, key, raw) && item != null) {
          final id = key.substring(_trashPrefix.length);
          await _deleteAiArtifactsForEntry(id);
        }
      }
    }
  }

  Future<bool> _deleteTrashRecord(
      DiaryStorage storage, String key, String raw) async {
    final id = key.substring(_trashPrefix.length);
    final versions = await storage.keysWithPrefix(_versionKeys(id));
    return storage.compareAndWrite({key: raw}, {
      key: null,
      for (final versionKey in versions) versionKey: null,
    });
  }

  Future<List<DiaryEntry>> listRecoverySnapshots() async {
    final storage = await _storage();
    final entries = <DiaryEntry>[];
    for (final key in await storage.keysWithPrefix(_recoveryPrefix)) {
      final raw = await storage.read(key);
      if (raw != null)
        entries
            .add(DiaryEntry.fromJson(jsonDecode(raw) as Map<String, dynamic>));
    }
    return entries;
  }

  Future<Map<String, String>> exportAuxiliaryRecords() async {
    final storage = await _storage();
    final records = <String, String>{};
    for (final prefix in nativeAuxiliaryPrefixes) {
      final keys = await storage.keysWithPrefix(prefix);
      records.addAll(await storage.readMany(keys.where(isNativeAuxiliaryKey)));
    }
    return records;
  }

  Future<void> restoreAuxiliaryRecords(Map<String, String> records,
      {bool replaceExisting = false}) async {
    final storage = await _storage();
    final changes = <String, String?>{};
    for (final record in records.entries) {
      if (record.key.startsWith(diaryVersionPrefix)) {
        final version = DiaryVersion.fromJson(
            jsonDecode(record.value) as Map<String, dynamic>);
        if (!record.key.startsWith(_versionKeys(version.entryId))) {
          throw const FormatException('日记历史版本备份记录无效');
        }
        final local = await storage.read(record.key);
        if (replaceExisting || local == null ||
            version.recordedAt.isAfter(_versionTime(local))) {
          changes[record.key] = record.value;
        }
        continue;
      }
      if (record.key.startsWith(narrativeArchivePrefix)) {
        if (!MemoryThreadArchive.acceptsBackupRecord(
            record.key, record.value)) {
          throw const FormatException('线索档案备份记录无效');
        }
        if (replaceExisting || await storage.read(record.key) == null) {
          changes[record.key] = record.value;
        }
        continue;
      }
      final prefix =
          record.key.startsWith(_trashPrefix) ? _trashPrefix : _recoveryPrefix;
      if (!record.key.startsWith(prefix)) {
        throw FormatException('Invalid diary backup key: ${record.key}');
      }
      final json = jsonDecode(record.value) as Map<String, dynamic>;
      final entryJson = prefix == _trashPrefix && json['entry'] is Map
          ? json['entry'] as Map<String, dynamic>
          : json;
      final id = record.key.substring(prefix.length);
      final entry =
          DiaryEntry.fromJson({...entryJson, 'id': entryJson['id'] ?? id});
      if (entry.id != id) throw FormatException('Invalid diary backup ID: $id');
      if (replaceExisting || await storage.read(record.key) == null) {
        changes[record.key] = record.value;
      }
    }
    if (replaceExisting) {
      for (final key in (await exportAuxiliaryRecords()).keys) {
        // Backups created before structured memory contain no verdict keys.
        // Restore matching archive records without erasing newer user decisions.
        if (!key.startsWith(narrativeArchivePrefix) &&
            !key.startsWith(diaryVersionPrefix) &&
            !records.containsKey(key)) {
          changes[key] = null;
        }
      }
    }
    await storage.write(changes);
    DiaryChangeBus.bump();
  }

  Future<Map<String, int>> recordCounts() async {
    final storage = await _storage();
    final active = await _activeEntryIds(storage);
    final trash = await _trashIds(storage);
    final drafts = await storage.keysWithPrefix(_recoveryPrefix);
    return {
      'diaries': {
        ...active,
        ...drafts.map((key) => key.substring(_recoveryPrefix.length))
      }.difference(trash.toSet()).length,
      'trash': trash.length,
    };
  }

  Future<void> saveRecoverySnapshot(DiaryEntry entry) async {
    final storage = await _storage();
    await storage
        .write({'$_recoveryPrefix${entry.id}': jsonEncode(entry.toJson())});
  }

  Future<DiaryEntry?> getRecoverySnapshot(String id) async {
    final raw = await (await _storage()).read('$_recoveryPrefix$id');
    if (raw == null) return null;
    return DiaryEntry.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  Future<void> deleteRecoverySnapshot(String id) async {
    await (await _storage()).write({'$_recoveryPrefix$id': null});
  }

  Future<DiaryEntry?> recoverLatestSnapshot() async {
    final storage = await _storage();
    final snapshots = <DiaryEntry>[];
    for (final key in await storage.keysWithPrefix(_recoveryPrefix)) {
      final raw = await storage.read(key);
      if (raw == null) continue;
      snapshots
          .add(DiaryEntry.fromJson(jsonDecode(raw) as Map<String, dynamic>));
    }
    snapshots.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return snapshots.firstOrNull;
  }

  Future<List<String>> _trashIds(DiaryStorage storage) async {
    return (await storage.keysWithPrefix(_trashPrefix))
        .map((key) => key.substring(_trashPrefix.length))
        .toList();
  }

  Future<List<String>> _activeEntryIds(DiaryStorage storage) async {
    return (await storage.keysWithPrefix(_entryPrefix))
        .map((key) => key.substring(_entryPrefix.length))
        .toList();
  }

  Future<DiaryTrashItem?> _trashItem(DiaryStorage storage, String id) async {
    final value = await storage.read('$_trashPrefix$id');
    return value == null ? null : _parseTrashItem(value);
  }

  DiaryTrashItem? _parseTrashItem(String value) {
    try {
      final parsed = jsonDecode(value) as Map<String, dynamic>;
      final hasMetadata = parsed['entry'] is Map<String, dynamic>;
      final entryJson =
          hasMetadata ? parsed['entry'] as Map<String, dynamic> : parsed;
      final entry = DiaryEntry.fromJson(entryJson);
      final deletedAtRaw = parsed['deletedAt'];
      final deletedAt =
          deletedAtRaw is String ? DateTime.tryParse(deletedAtRaw) : null;
      return DiaryTrashItem(
        entry: entry,
        deletedAt: deletedAt ?? entry.updatedAt,
        expiresAt: (deletedAt ?? entry.updatedAt).add(trashRetention),
      );
    } on Object {
      return null;
    }
  }

  Future<void> _deleteAiArtifactsForEntry(String id) async {
    const memoryRepository = MemoryRepository();
    const promptTraceRepository = AiPromptTraceRepository();
    const retrievalTraceRepository = AiRetrievalTraceRepository();
    final memoryIds = await memoryRepository.memoryIdsForSourceEntry(id);
    await const InsightRepository().deleteForEntry(id);
    await _pruneProfilePreferences();
    await promptTraceRepository.deleteForSourceIds(memoryIds);
    await retrievalTraceRepository.deleteForSourceIds(memoryIds);
    await memoryRepository.deleteForSourceEntry(id);
    await const StoneTaskRepository().deleteForSourceEntry(id);
    await _stopAiQueueForTrashedEntry(id);
    await const AiEmbeddingRepository().deleteForEntry(id);
    await const AiFeedbackRepository().deleteFeedback(id);
    await promptTraceRepository.deleteForEntry(id);
    await const EntrySummaryRepository().deleteForEntry(id);
    await const MemoryRepository()
        .threads(diaries: this)
        .removeDiaryEvidence(id);
    await retrievalTraceRepository.deleteForEntry(id);
    try {
      await const DiaryMediaRepository().deleteForEntry(id);
    } on Object {
      // Media files are auxiliary. Metadata and AI artifacts should still be
      // deleted even if the platform file store is temporarily unavailable.
    }
  }

  Future<void> _stopAiQueueForTrashedEntry(String id) async {
    await const AiAnalysisQueueRepository().deleteJob(id);
    await const AiAnalysisQueueRepository().deleteJob('embedding:$id');
  }

  Future<void> _reconcilePeriodJobsAfterRemoval(DiaryEntry removed) async {
    const queue = AiAnalysisQueueRepository();
    const summaries = PeriodSummaryRepository();
    final monthId = PeriodSummaryRepository.monthId(removed.date);
    for (final periodId in [
      monthId,
      PeriodSummaryRepository.yearId(removed.date.year)
    ]) {
      final job = await queue.getJob(periodId);
      if (job == null) continue;
      final entries = periodId == monthId
          ? await listEntriesForMonth(removed.date)
          : await listEntriesForYear(removed.date.year);
      final remaining = {
        for (final entry in entries)
          if (entry.content.trim().isNotEmpty) entry.id,
      };
      final saved = await summaries.getSummary(periodId);
      if (remaining.isEmpty) {
        await queue.deleteJob(periodId);
        if (saved == null) await summaries.deleteStatus(periodId);
        continue;
      }
      final status = await summaries.getStatus(periodId);
      final coverage = saved?.coveredEntryIds.toSet();
      if (job.canRun &&
          coverage != null &&
          coverage.length == remaining.length &&
          coverage.containsAll(remaining) &&
          status?.changedEntryIds.length == 1 &&
          status?.changedEntryIds.single == removed.id) {
        await queue.deleteJob(periodId);
        await summaries.saveStatus(PeriodSummaryStatus(
          id: periodId,
          state: saved!.generator.startsWith('ai-')
              ? PeriodSummaryState.completed
              : PeriodSummaryState.failed,
          updatedAt: DateTime.now(),
          message: '已有总结覆盖当前日记',
        ));
      }
    }
  }

  Future<bool> _needsAiRebuild(DiaryEntry entry) async {
    final summary = await const EntrySummaryRepository().getSummary(entry.id);
    final segments =
        await const EntrySummaryRepository().listSegments(entry.id);
    if (summary == null || segments.isEmpty) return true;
    final embeddings =
        await const AiEmbeddingRepository().listForEntry(entry.id);
    final hasEntryEmbedding = embeddings.any(
      (embedding) => embedding.sourceType == AiEmbeddingSourceType.entry,
    );
    final hasSummaryEmbedding = embeddings.any(
      (embedding) => embedding.sourceType == AiEmbeddingSourceType.summary,
    );
    final segmentEmbeddingIds = embeddings
        .where((embedding) =>
            embedding.sourceType == AiEmbeddingSourceType.segment)
        .map((embedding) => embedding.sourceId)
        .toSet();
    final hasSegmentEmbeddings =
        segments.every((segment) => segmentEmbeddingIds.contains(segment.id));
    if (!hasEntryEmbedding || !hasSummaryEmbedding || !hasSegmentEmbeddings) {
      return true;
    }
    final insight = await const InsightRepository().getInsight(entry.id);
    return insight == null;
  }

  Future<void> _markPeriodSummaryChanged(DiaryEntry entry) async {
    final counts = await countEntriesByDayForYear(entry.date.year);
    final month = DiaryEntry.dateKey(
      DateTime(entry.date.year, entry.date.month),
    ).substring(0, 7);
    var monthCount = 0;
    var yearCount = 0;
    for (final day in counts.entries) {
      yearCount += day.value;
      if (day.key.startsWith(month)) monthCount += day.value;
    }
    await const PeriodSummaryRepository().markEntryChanged(
      entry: entry,
      currentMonthEntryCount: monthCount,
      currentYearEntryCount: yearCount,
    );
  }

  Future<void> markPeriodAnalysisChanged(DiaryEntry entry) async {
    const summaries = PeriodSummaryRepository();
    final month =
        await summaries.getSummary(PeriodSummaryRepository.monthId(entry.date));
    final year = await summaries
        .getSummary(PeriodSummaryRepository.yearId(entry.date.year));
    if (month != null || year != null) await _markPeriodSummaryChanged(entry);
  }

  Future<void> _markPeriodSummariesChangedForEntries(
    List<DiaryEntry> changedEntries,
  ) async {
    if (changedEntries.isEmpty) return;
    final dates = await listEntryDates();
    final monthCounts = <String, int>{};
    final yearCounts = <String, int>{};
    for (final day in dates.values) {
      final date = DateTime.parse(day);
      final monthId = PeriodSummaryRepository.monthId(date);
      final yearId = PeriodSummaryRepository.yearId(date.year);
      monthCounts[monthId] = (monthCounts[monthId] ?? 0) + 1;
      yearCounts[yearId] = (yearCounts[yearId] ?? 0) + 1;
    }
    final changedMonthIds = <String, Set<String>>{};
    final changedYearIds = <String, Set<String>>{};
    for (final entry in changedEntries) {
      final monthId = PeriodSummaryRepository.monthId(entry.date);
      final yearId = PeriodSummaryRepository.yearId(entry.date.year);
      (changedMonthIds[monthId] ??= <String>{}).add(entry.id);
      (changedYearIds[yearId] ??= <String>{}).add(entry.id);
    }
    const repository = PeriodSummaryRepository();
    for (final item in changedMonthIds.entries) {
      await repository.markEntriesChangedForPeriod(
        id: item.key,
        entryIds: item.value,
        currentEntryCount: monthCounts[item.key] ?? 0,
      );
    }
    for (final item in changedYearIds.entries) {
      await repository.markEntriesChangedForPeriod(
        id: item.key,
        entryIds: item.value,
        currentEntryCount: yearCounts[item.key] ?? 0,
      );
    }
  }

  Future<void> _pruneProfilePreferences() async {
    final insights = await const InsightRepository().listInsights();
    final projection = const ProfileProjectionService().build(insights);
    await const AiProfilePreferenceRepository().deleteObsoletePreferences(
      profileFactIds: projection.profileFacts.map((fact) => fact.id),
      relationshipIds:
          projection.relationshipProfiles.map((profile) => profile.personName),
    );
  }

  Future<void> _removeTrashItem(DiaryStorage storage, String id) async {
    await storage.write({'$_trashPrefix$id': null});
  }
}

class DiaryTrashItem {
  const DiaryTrashItem({
    required this.entry,
    required this.deletedAt,
    required this.expiresAt,
  });

  final DiaryEntry entry;
  final DateTime deletedAt;
  final DateTime expiresAt;

  int get daysRemaining {
    final remaining = expiresAt.difference(DateTime.now()).inDays + 1;
    return remaining < 0 ? 0 : remaining;
  }
}
