import '../repositories/diary_repository.dart';
import '../repositories/diary_storage_backend.dart';

/// A shortlist, never a source of quotations. Each storage (including an
/// isolated sample) has its own index. Common pairs drop out of the index.
class DiaryRecallIndex {
  DiaryRecallIndex._(this._revision);
  static final _cache = Expando<DiaryRecallIndex>();
  String? _revision;
  final _seen = <String>{};
  final _postings = <int, List<String>?>{};
  static final _runs = RegExp(r'[\p{L}\p{N}]+', unicode: true);

  static Iterable<int> _pairs(String text) sync* {
    final lower = text.toLowerCase();
    for (final run in _runs.allMatches(lower)) {
      for (var i = run.start + 1; i < run.end; i++) {
        yield lower.codeUnitAt(i - 1) * 65536 + lower.codeUnitAt(i);
      }
    }
  }

  static Future<List<String>> shortlist(
      DiaryRepository diaries, Set<String> eligible, String query,
      {int limit = 24}) async {
    if (eligible.length <= limit) return eligible.toList();
    final storage = await diaries.synchronizationStorage();
    final revision = await storage.read(diarySearchRevision);
    var index = _cache[storage];
    final changes = SearchDelta.since(index?._revision, revision);
    if (index == null || changes == null) {
      index = DiaryRecallIndex._(revision);
    } else if (changes.isNotEmpty) {
      if (changes.any(index._seen.contains)) {
        index._seen.removeAll(changes);
        index._postings.removeWhere((_, ids) {
          ids?.removeWhere(changes.contains);
          return ids != null && ids.isEmpty;
        });
      }
      index._revision = revision;
    }
    final missing = eligible.difference(index._seen);
    if (missing.isNotEmpty) {
      // Do not expose a partly refreshed index to concurrent requests.
      _cache[storage] = null;
      await for (final page in diaries.scanEntries(entryIds: missing)) {
        for (final entry in page) {
          if (!index._seen.add(entry.id)) continue;
          for (final key in _pairs(entry.content).toSet()) {
            final ids = index._postings.putIfAbsent(key, () => <String>[]);
            if (ids == null) continue;
            if (ids.length == 64) {
              index._postings[key] = null;
            } else {
              ids.add(entry.id);
            }
          }
        }
      }
    }
    _cache[storage] = index;
    final scores = <String, double>{};
    for (final key in _pairs(query).toSet()) {
      final ids = index._postings[key];
      if (ids == null || ids.isEmpty) continue;
      final weight = 1 / ids.length;
      for (final id in ids) {
        if (eligible.contains(id)) scores[id] = (scores[id] ?? 0) + weight;
      }
    }
    final ranked = scores.keys.toList()
      ..sort((a, b) => scores[b]!.compareTo(scores[a]!));
    return ranked.take(limit).toList();
  }
}
