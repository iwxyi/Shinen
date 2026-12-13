import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart' as raw;
import 'package:trace_stone/data/models/ai_embedding.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/repositories/ai_embedding_repository.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/data/repositories/sync_preferences.dart';
import 'package:trace_stone/data/services/ai_diary_timeline_service.dart';
import 'package:trace_stone/data/services/diary_background.dart';

const _vectors = AiEmbeddingRepository();
final _date = DateTime.utc(2025);

AiEmbedding _vector(String id, String entryId, List<double> vector) =>
    AiEmbedding(
      id: 'summary:$id',
      sourceType: AiEmbeddingSourceType.summary,
      sourceId: id,
      entryId: entryId,
      modelId: 'test',
      modelVersion: '1',
      dimensions: vector.length,
      vector: vector,
      generatedAt: _date,
      textHash: 'hash',
    );

void main() {
  test('bounded keyword batches preserve every token and its order', () async {
    final sources = List.generate(
        384,
        (index) => index.isEven
            ? '晚饭后散步，读了两章。午后开会 $index'
            : '会议纪要：Dart/Flutter，准备下周计划 $index');
    await tokenizeInBackground([sources.first]);
    final sequentialTimer = Stopwatch()..start();
    final sequential = [
      for (final source in sources)
        (await tokenizeInBackground([source])).single,
    ];
    sequentialTimer.stop();
    final batchTimer = Stopwatch()..start();
    final batched = [
      for (var offset = 0; offset < sources.length; offset += 32)
        ...await tokenizeInBackground(sources.sublist(offset, offset + 32)),
    ];
    batchTimer.stop();
    expect(batched, sequential);
    // ignore: avoid_print
    print('Keyword tokenizer 384 sources: '
        '${sequentialTimer.elapsedMilliseconds} ms sequential, '
        '${batchTimer.elapsedMilliseconds} ms batched (384 → 12 calls)');
  });

  test('repairs legacy and cloud ownership without deleting other diaries',
      () async {
    SharedPreferences.useDatabaseForTesting = true;
    addTearDown(() => SharedPreferences.useDatabaseForTesting = false);
    final old = _vector('old', 'first', [1]);
    final other = _vector('other', 'second', [2]);
    raw.SharedPreferences.setMockInitialValues({
      'ai.embeddings.${old.id}': jsonEncode(old.toJson()),
      'ai.embeddings.${other.id}': jsonEncode(other.toJson()),
      'ai.embeddings.entryIndex.first': [other.id],
      'ai.embeddings.typeIndex.summary': [old.id, other.id],
    });
    expect((await _vectors.listForEntry('first')).single.id, old.id);

    final incoming = _vector('incoming', 'first', [3]);
    await SharedPreferences.applyCloudValue(
        'ai.embeddings.${incoming.id}', jsonEncode(jsonEncode(incoming)));
    final store = await const DiaryRepository().synchronizationStorage();
    final incomingId = cloudKey('ai.embeddings.${incoming.id}');
    expect(await store.read('sync.aux.pending.$incomingId'), isNull);

    await Future.wait([
      _vectors.deleteForEntry('first'),
      _vectors.saveEmbedding(_vector('new', 'second', [4])),
    ]);
    expect(await _vectors.listForEntry('first'), isEmpty);
    expect((await _vectors.listForEntry('second')).map((e) => e.id),
        unorderedEquals(['summary:new', other.id]));
    expect(
        (await _vectors.listByType(AiEmbeddingSourceType.summary))
            .map((e) => e.id),
        unorderedEquals(['summary:new', other.id]));
    expect(await store.read('sync.aux.value.$incomingId'), 'null');
  });

  for (final (diaryCount, dimensions) in [
    (2400, 128),
    (2400, 1536),
    (10000, 128)
  ]) {
    test('single-diary cleanup after migration ($diaryCount × $dimensions)',
        () async {
      final vector = List.generate(dimensions, (index) => (index % 97) / 128);
      final fixtures = <String, Object>{};
      final allIds = <String>[];
      for (var index = 0; index < diaryCount; index++) {
        final entryId = 'entry-$index';
        final ids = <String>[];
        for (var part = 0; part < 4; part++) {
          final embedding = _vector('$entryId-$part', entryId, vector);
          fixtures['ai.embeddings.${embedding.id}'] =
              jsonEncode(embedding.toJson());
          ids.add(embedding.id);
        }
        allIds.addAll(ids);
        fixtures['ai.embeddings.entryIndex.$entryId'] = ids;
      }
      fixtures['ai.embeddings.typeIndex.summary'] = allIds;
      raw.SharedPreferences.setMockInitialValues(fixtures);
      final migration = Stopwatch()..start();
      expect(await _vectors.listForEntry('entry-0'), hasLength(4));
      migration.stop();

      final scanMicros = <int>[];
      final indexedMicros = <int>[];
      // Reference reproduces the prior native cleanup's all-record parse.
      // Only the current path includes actual writes and journal updates.
      for (var sample = 0; sample < 6; sample++) {
        final target = 'entry-${diaryCount - 1 - sample}';
        final reference = Stopwatch()..start();
        final hits = [
          for (final id in allIds)
            if (AiEmbedding.fromJson(
                        jsonDecode(fixtures['ai.embeddings.$id']! as String)
                            as Map<String, dynamic>)
                    .entryId ==
                target)
              id,
        ];
        reference.stop();
        expect(hits, hasLength(4));
        final lookup = Stopwatch()..start();
        await _vectors.deleteForEntry(target);
        lookup.stop();
        expect(await _vectors.listForEntry(target), isEmpty);
        final prefs = await SharedPreferences.getInstance();
        for (final id in hits) {
          expect(prefs.get('ai.embeddings.$id'), isNull);
        }
        if (sample > 0) {
          scanMicros.add(reference.elapsedMicroseconds);
          indexedMicros.add(lookup.elapsedMicroseconds);
        }
      }
      scanMicros.sort();
      indexedMicros.sort();
      printOnFailure('Reference samples: $scanMicros. Indexed: $indexedMicros');
      // The regression checks functionality and affected records. Timings are
      // reported for comparison without a threshold tied to the runner.
      // ignore: avoid_print
      print('Cleanup $diaryCount × $dimensions: migration '
          '${migration.elapsedMilliseconds} ms, reference scan '
          '${scanMicros[2] / 1000} ms, indexed delete '
          '${indexedMicros[2] / 1000} ms');
    });
  }

  test('same-range timeline probes keep evidence and share diary reads',
      () async {
    raw.SharedPreferences.setMockInitialValues({});
    final repo = _CountingDiaryRepository();
    await repo.saveImportedEntries(List.generate(
        2400,
        (index) => DiaryEntry(
              id: 'timeline-$index',
              date: _date.add(Duration(days: index)),
              content: index % 4 == 0 ? '今天 20:00 才下班' : '今晚散步后早睡。',
              createdAt: _date,
              updatedAt: _date,
              location: '',
              weather: '',
              temperature: null,
            )));
    final service = AiDiaryTimelineService(diaryRepository: repo);
    const requests = <AiTimelineQuery>[
      (
        terms: ['下班'],
        personNames: [],
        measureWorkEnd: true,
        matchAllTerms: false
      ),
      (
        terms: ['散步'],
        personNames: [],
        measureWorkEnd: false,
        matchAllTerms: false
      ),
      (
        terms: ['散步', '早睡'],
        personNames: [],
        measureWorkEnd: false,
        matchAllTerms: true
      ),
      (
        terms: ['加班'],
        personNames: [],
        measureWorkEnd: false,
        matchAllTerms: false
      ),
    ];
    final reference = Stopwatch()..start();
    final sequential = [
      for (final request in requests)
        await service.query(
          terms: request.terms,
          measureWorkEnd: request.measureWorkEnd,
          matchAllTerms: request.matchAllTerms,
        ),
    ];
    reference.stop();
    expect(repo.bodyReads, 4 * 2400);
    repo.bodyReads = 0;
    final timed = Stopwatch()..start();
    final batch = await service.queryBatch(requests);
    timed.stop();
    expect(repo.bodyReads, 2400);
    for (final (i, actual) in batch.indexed) {
      final expected = sequential[i];
      expect(actual.periods, expected.periods);
      expect(actual.evidence, expected.evidence);
      expect(actual.matchingPhases, expected.matchingPhases);
      expect(actual.firstMatch, expected.firstMatch);
      expect(actual.lastMatch, expected.lastMatch);
    }
    // ignore: avoid_print
    print('Timeline 2400 diaries, four probes: '
        '${reference.elapsedMilliseconds} ms sequential, '
        '${timed.elapsedMilliseconds} ms shared');
  });
}

class _CountingDiaryRepository extends DiaryRepository {
  int bodyReads = 0;

  @override
  Future<List<DiaryEntry>> getEntriesByIds(Iterable<String> ids) {
    final page = ids.toList(growable: false);
    bodyReads += page.length;
    return super.getEntriesByIds(page);
  }
}
