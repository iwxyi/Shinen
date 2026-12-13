import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb, listEquals;

import 'package:trace_stone/data/repositories/sync_preferences.dart';

import '../models/ai_embedding.dart';
import '../services/diary_background.dart';

class AiEmbeddingRepository {
  const AiEmbeddingRepository();

  static const _entryIndexPrefix = 'ai.embeddings.entryIndex.';
  static const _typeIndexPrefix = 'ai.embeddings.typeIndex.';
  static const _prefix = 'ai.embeddings.';

  Future<void> saveEmbedding(AiEmbedding embedding) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.editEmbeddingPreferences((edit) async {
      await _ensureEntryIndex(edit);
      final existing = _embeddingFromRaw(edit.get('$_prefix${embedding.id}'));
      if (existing != null && existing.entryId != embedding.entryId) {
        _removeFromIndex(
            edit, '$_entryIndexPrefix${existing.entryId}', {embedding.id});
      }
      if (existing != null && existing.sourceType != embedding.sourceType) {
        _removeFromIndex(edit, '$_typeIndexPrefix${existing.sourceType.name}',
            {embedding.id});
      }
      edit.set('$_prefix${embedding.id}', jsonEncode(embedding.toJson()));
      _addToIndex(edit, '$_entryIndexPrefix${embedding.entryId}', embedding.id);
      _addToIndex(
          edit, '$_typeIndexPrefix${embedding.sourceType.name}', embedding.id);
    });
  }

  Future<List<AiEmbedding>> listForEntry(String entryId) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.editEmbeddingPreferences((edit) async {
      final key = '$_entryIndexPrefix$entryId';
      final previousIds =
          edit.entryIndexReady ? const <String>[] : _stringList(edit.get(key));
      await _ensureEntryIndex(edit);
      for (final id in previousIds) {
        final raw = edit.get('$_prefix$id');
        if (raw is String && _embeddingFromRaw(raw) == null) {
          edit.set('$_prefix$id', null);
        }
      }
      final embeddings = [
        for (final id in _stringList(edit.get(key)))
          if (_embeddingFromRaw(edit.get('$_prefix$id')) case final embedding?)
            if (embedding.entryId == entryId) embedding,
      ]..sort((a, b) => a.sourceId.compareTo(b.sourceId));
      return embeddings;
    });
  }

  Future<List<AiEmbedding>> listByType(AiEmbeddingSourceType type) async {
    final prefs = await SharedPreferences.getInstance();
    final key = '$_typeIndexPrefix${type.name}';
    final ids = _safeGetStringList(prefs, key) ?? [];
    final embeddings = await _loadMany(prefs, ids);
    await _updateTypeIndex(
        prefs, key, ids, embeddings.map((embedding) => embedding.id).toList());
    return embeddings;
  }

  Stream<List<AiEmbedding>> scanByType(
    AiEmbeddingSourceType type, {
    int pageSize = 128,
  }) async* {
    final prefs = await SharedPreferences.getInstance();
    final key = '$_typeIndexPrefix${type.name}';
    final previousIds = _safeGetStringList(prefs, key) ?? [];
    final ids = previousIds.toSet().toList()..sort();
    final validIds = <String>[];
    final effectivePageSize = pageSize <= 0 ? 128 : pageSize;
    for (var offset = 0; offset < ids.length; offset += effectivePageSize) {
      final nextOffset = offset + effectivePageSize;
      final end = nextOffset > ids.length ? ids.length : nextOffset;
      final embeddings = await _loadMany(
        prefs,
        ids.sublist(offset, end),
        validIds: validIds,
      );
      if (embeddings.isNotEmpty) yield embeddings;
    }
    await _updateTypeIndex(prefs, key, previousIds, validIds);
  }

  Stream<List<AiEmbedding>> scanByTypes(
    Iterable<AiEmbeddingSourceType> types, {
    int pageSize = 128,
  }) async* {
    for (final type in types) {
      yield* scanByType(type, pageSize: pageSize);
    }
  }

  Future<List<String>> listOutdatedEntryIds({
    required String modelId,
    required String modelVersion,
    int? dimensions,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final entryIds = <String>{};
    for (final key in _embeddingObjectKeys(prefs.getKeys())) {
      final raw = _safeGetString(prefs, key);
      if (raw == null) continue;
      final embedding = _embeddingFromRaw(raw);
      if (embedding == null || embedding.entryId.isEmpty) continue;
      if (embedding.modelId != modelId ||
          embedding.modelVersion != modelVersion ||
          (dimensions != null && embedding.dimensions != dimensions)) {
        entryIds.add(embedding.entryId);
      }
    }
    return entryIds.toList()..sort();
  }

  Future<AiEmbedding?> getBySource({
    required AiEmbeddingSourceType sourceType,
    required String sourceId,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final key = '$_prefix${sourceType.name}:$sourceId';
    final raw = _safeGetString(prefs, key);
    if (raw == null) return null;
    final embedding = _embeddingFromRaw(raw);
    if (embedding == null) await _removeInvalidRecord(prefs, key, raw);
    return embedding;
  }

  Future<void> deleteBySource({
    required AiEmbeddingSourceType sourceType,
    required String sourceId,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final id = '${sourceType.name}:$sourceId';
    await prefs.editEmbeddingPreferences((edit) async {
      await _ensureEntryIndex(edit);
      final embedding = _embeddingFromRaw(edit.get('$_prefix$id'));
      if (embedding != null) {
        _removeFromIndex(edit, '$_entryIndexPrefix${embedding.entryId}', {id});
      }
      _removeFromIndex(edit, '$_typeIndexPrefix${sourceType.name}', {id});
      edit.set('$_prefix$id', null);
    });
  }

  Future<void> deleteForEntry(String entryId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.editEmbeddingPreferences((edit) async {
      await _ensureEntryIndex(edit);
      final entryKey = '$_entryIndexPrefix$entryId';
      final byType = <AiEmbeddingSourceType, Set<String>>{};
      for (final id in _stringList(edit.get(entryKey))) {
        final key = '$_prefix$id';
        final embedding = _embeddingFromRaw(edit.get(key));
        if (embedding?.entryId == entryId) {
          byType.putIfAbsent(embedding!.sourceType, () => {}).add(id);
          edit.set(key, null);
        }
      }
      for (final item in byType.entries) {
        _removeFromIndex(edit, '$_typeIndexPrefix${item.key.name}', item.value);
      }
      edit.set(entryKey, null);
    });
  }

  Future<AiEmbeddingIndexRepairResult> repairIndexes() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.editEmbeddingPreferences(
        (edit) => _repairIndexes(edit, repairTypes: true));
  }

  Future<void> _ensureEntryIndex(EmbeddingPreferenceEdit edit) async {
    if (edit.entryIndexReady) return;
    await _repairIndexes(edit, repairTypes: false);
  }

  Future<AiEmbeddingIndexRepairResult> _repairIndexes(
      EmbeddingPreferenceEdit edit,
      {required bool repairTypes}) async {
    final keys = edit.keys;
    final previousEntryIndexes = _readIndexes(edit, keys, _entryIndexPrefix);
    final previousTypeIndexes = repairTypes
        ? _readIndexes(edit, keys, _typeIndexPrefix)
        : const <String, Set<String>>{};
    final entryIndexes = <String, List<String>>{};
    final typeIndexes = <String, List<String>>{};
    var objectCount = 0;
    var invalidObjectCount = 0;
    var missingEntryReferences = 0;
    var missingTypeReferences = 0;

    final recordKeys = _embeddingObjectKeys(keys);
    for (var offset = 0; offset < recordKeys.length; offset += 64) {
      final page =
          recordKeys.sublist(offset, (offset + 64).clamp(0, recordKeys.length));
      final owners = await readEmbeddingOwners([
        for (final value in page.map(edit.get)) value is String ? value : '',
      ]);
      for (final (index, key) in page.indexed) {
        objectCount++;
        final owner = owners[index];
        if (owner == null || '$_prefix${owner[0]}' != key || owner[1].isEmpty) {
          invalidObjectCount++;
          if (repairTypes) edit.set(key, null);
          continue;
        }
        final id = owner[0], entryId = owner[1], sourceType = owner[2];
        entryIndexes.putIfAbsent(entryId, () => []).add(id);
        if (previousEntryIndexes[entryId]?.contains(id) != true) {
          missingEntryReferences++;
        }
        if (repairTypes) {
          final type = AiEmbeddingSourceType.values.firstWhere(
              (item) => item.name == sourceType,
              orElse: () => AiEmbeddingSourceType.entry);
          typeIndexes.putIfAbsent(type.name, () => []).add(id);
          if (previousTypeIndexes[type.name]?.contains(id) != true) {
            missingTypeReferences++;
          }
        }
      }
    }

    final removedIndexReferences = _staleIndexReferenceCount(
          previousEntryIndexes,
          entryIndexes,
        ) +
        _staleIndexReferenceCount(previousTypeIndexes, typeIndexes);
    _replaceIndexes(
        edit, _entryIndexPrefix, previousEntryIndexes, entryIndexes);
    if (repairTypes) {
      _replaceIndexes(edit, _typeIndexPrefix, previousTypeIndexes, typeIndexes);
    }
    edit.entryIndexReady = true;
    return AiEmbeddingIndexRepairResult(
      objectCount: objectCount,
      validObjectCount: objectCount - invalidObjectCount,
      invalidObjectCount: invalidObjectCount,
      entryIndexCount: entryIndexes.length,
      typeIndexCount: typeIndexes.length,
      missingEntryReferences: missingEntryReferences,
      missingTypeReferences: missingTypeReferences,
      removedIndexReferences: removedIndexReferences,
    );
  }

  Future<List<AiEmbedding>> _loadMany(
    SharedPreferences prefs,
    List<String> ids, {
    List<String>? validIds,
  }) async {
    final embeddings = <AiEmbedding>[];
    var loaded = 0;
    for (final id in ids) {
      if (kIsWeb && ++loaded % 8 == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      final key = '$_prefix$id';
      final raw = _safeGetString(prefs, key);
      if (raw == null) continue;
      final embedding = _embeddingFromRaw(raw);
      if (embedding == null) {
        await _removeInvalidRecord(prefs, key, raw);
        continue;
      }
      embeddings.add(embedding);
      validIds?.add(embedding.id);
    }
    embeddings.sort((a, b) => a.sourceId.compareTo(b.sourceId));
    return embeddings;
  }

  Future<void> _removeInvalidRecord(
          SharedPreferences prefs, String key, String raw) =>
      prefs.editEmbeddingPreferences((edit) async {
        if (edit.get(key) == raw) edit.set(key, null);
      });

  Future<void> _updateTypeIndex(SharedPreferences prefs, String key,
      List<String> previous, List<String> next) async {
    if (listEquals(previous, next)) return;
    await prefs.editEmbeddingPreferences((edit) async {
      if (listEquals(_stringList(edit.get(key)), previous)) edit.set(key, next);
    });
  }

  List<String> _embeddingObjectKeys(Set<String> keys) {
    return keys
        .where((key) =>
            key.startsWith(_prefix) &&
            !key.startsWith(_entryIndexPrefix) &&
            !key.startsWith(_typeIndexPrefix))
        .toList(growable: false)
      ..sort();
  }

  Map<String, Set<String>> _readIndexes(
    EmbeddingPreferenceEdit edit,
    Set<String> keys,
    String prefix,
  ) {
    final indexes = <String, Set<String>>{};
    for (final key in keys.where((key) => key.startsWith(prefix))) {
      indexes[key.substring(prefix.length)] =
          _stringList(edit.get(key)).toSet();
    }
    return indexes;
  }

  void _replaceIndexes(
    EmbeddingPreferenceEdit edit,
    String prefix,
    Map<String, Set<String>> previous,
    Map<String, List<String>> indexes,
  ) {
    for (final id in previous.keys.where((id) => !indexes.containsKey(id))) {
      edit.set('$prefix$id', null);
    }
    for (final entry in indexes.entries) {
      final ids = entry.value.toSet().toList()..sort();
      edit.set('$prefix${entry.key}', ids);
    }
  }

  int _staleIndexReferenceCount(
    Map<String, Set<String>> previous,
    Map<String, List<String>> repaired,
  ) {
    var count = 0;
    for (final entry in previous.entries) {
      final validIds = repaired[entry.key]?.toSet() ?? const <String>{};
      count += entry.value.where((id) => !validIds.contains(id)).length;
    }
    return count;
  }

  void _addToIndex(
    EmbeddingPreferenceEdit edit,
    String key,
    String id,
  ) {
    final ids = _stringList(edit.get(key));
    if (!ids.contains(id)) {
      ids.add(id);
      edit.set(key, ids);
    }
  }

  void _removeFromIndex(
      EmbeddingPreferenceEdit edit, String key, Set<String> ids) {
    final before = _stringList(edit.get(key));
    final after = before.where((id) => !ids.contains(id)).toList();
    if (after.length != before.length) edit.set(key, after);
  }

  AiEmbedding? _embeddingFromRaw(Object? raw) {
    if (raw is! String) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      return AiEmbedding.fromJson(decoded);
    } on Object {
      return null;
    }
  }

  List<String> _stringList(Object? value) =>
      value is List ? value.whereType<String>().toList() : <String>[];

  String? _safeGetString(SharedPreferences prefs, String key) {
    try {
      final value = prefs.get(key);
      return value is String ? value : null;
    } on Object {
      return null;
    }
  }

  List<String>? _safeGetStringList(SharedPreferences prefs, String key) {
    try {
      final value = prefs.get(key);
      if (value is List<String>) return List<String>.from(value);
      if (value is List) return value.whereType<String>().toList();
      return null;
    } on Object {
      return null;
    }
  }
}

class AiEmbeddingIndexRepairResult {
  const AiEmbeddingIndexRepairResult({
    required this.objectCount,
    required this.validObjectCount,
    required this.invalidObjectCount,
    required this.entryIndexCount,
    required this.typeIndexCount,
    required this.missingEntryReferences,
    required this.missingTypeReferences,
    required this.removedIndexReferences,
  });

  final int objectCount;
  final int validObjectCount;
  final int invalidObjectCount;
  final int entryIndexCount;
  final int typeIndexCount;
  final int missingEntryReferences;
  final int missingTypeReferences;
  final int removedIndexReferences;

  int get repairedReferenceCount =>
      missingEntryReferences + missingTypeReferences + removedIndexReferences;

  String get summary =>
      'objects=$objectCount valid=$validObjectCount invalid=$invalidObjectCount '
      'entryIndexes=$entryIndexCount typeIndexes=$typeIndexCount '
      'added=${missingEntryReferences + missingTypeReferences} '
      'removed=$removedIndexReferences';
}
