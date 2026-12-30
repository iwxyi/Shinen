import 'dart:convert';

import 'package:trace_stone/data/services/ai_embedding_text_builder.dart';
import 'package:trace_stone/data/services/embedding_service.dart';
import 'package:trace_stone/data/services/entry_summary_service.dart';
import 'package:trace_stone/data/repositories/entry_summary_repository.dart';

import 'flutter_test_config.dart' show TestDiaryStorage;
import 'package:trace_stone/data/models/narrative_thread.dart';
import 'package:trace_stone/data/repositories/diary_storage_backend.dart';
import 'package:trace_stone/data/repositories/memory_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/models/ai_embedding.dart';
import 'package:trace_stone/data/repositories/ai_embedding_repository.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/data/services/ai_search_service.dart';
import 'package:trace_stone/data/services/diary_analysis_service.dart';
import 'package:trace_stone/data/services/diary_recall_index.dart';

DiaryEntry entry(String id, String text, int year) {
  final date = DateTime(year, 1, 1);
  return DiaryEntry(
      id: id,
      date: date,
      createdAt: date,
      updatedAt: date,
      content: text,
      location: '',
      weather: '',
      temperature: null);
}

class _Archive extends DiaryRepository {
  int reads = 0;
  @override
  Stream<List<DiaryEntry>> scanEntries(
      {int pageSize = 64, Set<String>? entryIds}) async* {
    final page = <DiaryEntry>[];
    for (final id in entryIds!) {
      reads++;
      page.add(entry(
          id, id == 'old' ? '我把渡轮票夹在手册里。' : '早上坐公交去上班，晚上买菜回家。第$id篇。', 2010));
      if (page.length == pageSize) {
        yield page.toList();
        page.clear();
      }
    }
    if (page.isNotEmpty) yield page;
  }
}

class _VectorArchive extends _Archive {
  int fetched = 0;
  @override
  Future<DiaryEntry?> getEntryById(String id) async {
    fetched++;
    return entry(id, '公交换渡轮票后回家。', 2010);
  }
}

class _Vectors extends AiEmbeddingRepository {
  _Vectors(this.count);
  final int count;
  AiEmbedding vector(String id, double similarity) => AiEmbedding(
      id: 'entry:$id',
      sourceType: AiEmbeddingSourceType.entry,
      sourceId: id,
      entryId: id,
      modelId: 'fixture',
      modelVersion: '1',
      dimensions: 2,
      vector: [similarity, 1 - similarity],
      generatedAt: DateTime(2025),
      textHash: 'fixture');
  @override
  Future<AiEmbedding?> getBySource(
          {required AiEmbeddingSourceType sourceType,
          required String sourceId}) async =>
      vector(sourceId, 1);
  @override
  Stream<List<AiEmbedding>> scanByTypes(Iterable<AiEmbeddingSourceType> types,
      {int pageSize = 128}) async* {
    for (int i = 0; i < count; i += pageSize) {
      yield [
        for (int j = i; j < count && j < i + pageSize; j++)
          vector('d$j', j == count - 1 ? 1 : 0.4)
      ];
    }
  }
}

class _CountedStore extends TestDiaryStorage {
  int bodies = 0, observations = 0;
  @override
  Future<Map<String, String>> readMany(Iterable<String> keys) {
    bodies += keys.where((k) => k.startsWith('diary.entries.')).length;
    observations += keys.where((k) => k.startsWith(observationPrefix)).length;
    return super.readMany(keys);
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('dense daily vector search bounds body reads and sees the last page',
      () async {
    const n = 1000;
    final repo = _VectorArchive();
    final ids = {for (int i = 0; i < n; i++) 'd$i'};
    final timer = Stopwatch()..start();
    final matches = await AiSearchService(
            diaryRepository: repo, embeddingRepository: _Vectors(n))
        .searchDiaryEvidence(
            entry: entry('today', '又翻到渡轮票。', 2025), eligibleEntryIds: ids);
    print('dense=$n reads=${repo.fetched} ms=${timer.elapsedMilliseconds}');
    expect(matches.map((m) => m.entryId), contains('d${n - 1}'));
    expect(repo.fetched, lessThanOrEqualTo(48));
  });
  test(
      'semantic-only recall offers one verified scene across years as an optional source',
      () async {
    const earlier = '妈妈说不用请假，门诊自己去。';
    final old = entry('old', earlier, 2011);
    final now = entry('now', '她让我照常上班，说一个人能到医院。', 2025);
    final weak = entry('weak', '姑姑下午要去药房取药。', 2015);
    final stale = entry('stale', '外婆独自出门买菜。', 2014);
    final copies = [
      for (var i = 0; i < 8; i++) entry('repeat$i', '平常上班，说一个人也能到医院。', 2020)
    ];
    await const DiaryRepository()
        .saveImportedEntries([old, now, weak, stale, ...copies]);
    const store = EntrySummaryRepository();
    const builder = AiEmbeddingTextBuilder();
    const embeddings = EmbeddingService();
    Future<void> index(DiaryEntry e, List<double> vector,
        {bool current = false,
        bool expired = false,
        bool local = false}) async {
      final segments = const EntrySummaryService().buildSegments(e);
      final summary = const EntrySummaryService().buildSummary(e, segments);
      await store.saveSummary(summary);
      await store.saveSegments(e.id, segments);
      final id = current ? e.id : segments.single.id;
      final type =
          current ? AiEmbeddingSourceType.entry : AiEmbeddingSourceType.segment;
      final text = current
          ? builder.entryText(e, summary)
          : builder.segmentText(segments.single);
      await const AiEmbeddingRepository().saveEmbedding(AiEmbedding(
          id: '${type.name}:$id',
          sourceType: type,
          sourceId: id,
          entryId: e.id,
          modelId: local ? EmbeddingService.modelId : 'semantic-test',
          modelVersion: local ? EmbeddingService.modelVersion : '1',
          dimensions: 2,
          vector: vector,
          generatedAt: DateTime.now(),
          textHash: expired ? 'outdated' : embeddings.textHashFor(text)));
    }

    Future<String> prompt() async =>
        (await const DiaryAnalysisService().dayTrialPrompts(now)).combined;
    await index(now, [1, 0], current: true);

    await index(weak, [0.6, 0.8]);
    await index(stale, [1, 0], expired: true);
    await index(copies.first, [1, 0], expired: true);
    final lexical = await const AiSearchService()
        .searchDiaryEvidence(entry: now, eligibleEntryIds: {copies.first.id});
    expect(lexical.single.semanticPassage, isNull);
    final unrelated = await prompt();
    expect(unrelated, isNot(contains(weak.content)));
    expect(unrelated, isNot(contains(stale.content)));
    await index(old, [0.96, 0.28]);
    for (final copy in copies) {
      await index(copy, [0.8, 0.6]);
    }
    final first = await prompt();
    expect(first, contains(earlier));
    expect(first, isNot(contains(weak.content)));
    expect(first, isNot(contains(stale.content)));
    await index(now, [1, 0], current: true, expired: true);
    expect(await prompt(), isNot(contains(earlier)));
    await index(now, [1, 0], current: true, local: true);
    await index(old, [1, 0], local: true);
    expect(await prompt(), isNot(contains(earlier)));
  });
  test('append and edit load only changed diaries, missed revisions rebuild',
      () async {
    final store = _CountedStore();
    final repo = DiaryRepository(storage: store);
    final ids = {for (var i = 0; i < 1000; i++) 'd$i'};
    await store.write({
      for (final id in ids)
        'diary.entries.$id': jsonEncode(entry(id, '乘车回家。', 2010))
    });
    Future<List<String>> find() => DiaryRecallIndex.shortlist(repo, ids, '渡轮票');
    expect(await find(), isEmpty);
    expect(store.bodies, 1000);
    ids.add('new');
    await store
        .write({'diary.entries.new': jsonEncode(entry('new', '找到渡轮票。', 2020))});
    expect(await find(), ['new']);
    expect(store.bodies, 1001);
    await store
        .write({'diary.entries.new': jsonEncode(entry('new', '打车。', 2020))});
    await store
        .write({'diary.entries.d42': jsonEncode(entry('d42', '渡轮票。', 2010))});
    expect(await find(), ['d42']);
    expect(store.bodies, 1003);
    await store.write({'diary.entries.d42': null});
    ids.remove('d42');
    expect(await find(), isEmpty);
    expect(store.bodies, 1003);
    await store.write({diarySearchRevision: 'external'});
    expect(await find(), isEmpty);
    expect(store.bodies, 2003);
  });

  test('thread directory narrows reads, rechecks repeated quotes and removals',
      () async {
    final store = _CountedStore();
    final repo = DiaryRepository(storage: store);
    final archive = const MemoryRepository().threads(diaries: repo);
    const quote = '今天回去看了那棵刚移过来的老树。';
    const type = NarrativeThreadType.event;
    String key(String name) => ThreadObservation.idFor(type, name);
    final data = <String, String?>{};
    for (var i = 0; i < 300; i++) {
      final old = entry('old$i', i == 0 ? quote : '其余记录第$i篇。', 2010);
      data['diary.entries.${old.id}'] = jsonEncode(old.toJson());
      data['$observationPrefix${old.id}'] = jsonEncode([
        ThreadObservation(
                key('t$i'),
                type,
                't$i',
                ThreadEvidence.anchor(old, old.content,
                    ThreadIncrement.newEvidence, '', old.date))
            .toJson()
      ]);
    }
    await store.write(data);
    final now = entry('now', '今天想起这句话。$quote', 2026);
    Future<Set<String>> lookup({bool repeat = false}) async =>
        (await archive.archive(
                asOf: now.date,
                throughEntry: now,
                threadIds: {key('t7')},
                includeRepeatedScenes: repeat))
            .map((t) => t.id)
            .toSet();
    expect(await lookup(), {key('t7')});
    expect(store.observations, 300);
    expect(await lookup(repeat: true), {key('t7'), key('t0')});
    expect(store.observations, 302);
    await store.write({'${observationPrefix}old7': null});
    expect(await lookup(), isEmpty);
    expect(store.observations, 303);
    await store
        .write({'${observationPrefix}old7': data['${observationPrefix}old7']});
    expect(await lookup(), {key('t7')});
    expect(store.observations, 304);
    await store.write({'diary.entries.old7': null});
    expect(await lookup(), isEmpty);
  });

  test('daily prompt keeps a late scene beyond twelve incidental matches',
      () async {
    const words = '日历 钥匙 车站 天气 电脑 书桌 卧室 水壶 杯子 口袋 电梯 窗户';
    const quote = '渡轮票还夹在旧手册里。';
    final old = entry('old', '${words.replaceAll(" ", "\n")}\n$quote', 2011);
    final now = entry('now', '$words\n从旧手册里翻到渡轮票。', 2025);
    await const DiaryRepository().saveImportedEntries([
      old,
      now,
      for (var i = 0; i < 9; i++) entry('other$i', '今天有雨。', 2023)
    ]);
    for (final e in [old, now]) {
      await const AiEmbeddingRepository()
          .saveEmbedding(_Vectors(2).vector(e.id, 1));
    }
    final result = await const DiaryAnalysisService().dayTrialPrompts(now);
    expect(result.combined, contains(quote));
  });

  test(
      'repeated scenes cannot crowd a second original out of the writing prompt',
      () async {
    const repeated = '晨跑回来把钥匙放到窗台上，洗完手再吃早饭。';
    const distinct = '修表师傅把旧怀表交给我。';
    final today = entry('today', '晨跑回来把钥匙放到窗台上，洗完手发现旧怀表停了。', 2025);
    final old = entry('old', distinct, 2010);
    final copies = [
      for (var i = 0; i < 8; i++) entry('copy$i', repeated, 2024)
    ];
    await const DiaryRepository().saveImportedEntries([today, old, ...copies]);
    final prompt =
        (await const DiaryAnalysisService().dayTrialPrompts(today)).combined;
    expect(prompt, contains(distinct));
    expect(prompt.split(repeated), hasLength(2));
  });

  for (final indexed in [false, true]) {
    test('repeated wording keeps a distinct earlier outcome (indexed=$indexed)',
        () async {
      const repeat = '晚上回来把车停在院门旁，照例关了厨房的灯，再给窗台的花浇水。';
      const earlier = '海岛渡轮停航，码头通知退票，我只好取消行程。';
      final old = entry('old', '$repeat\n$earlier', 2012);
      final now = entry('now', '$repeat\n海岛渡轮终于复航，我在码头上了船。', 2025);
      await const DiaryRepository().saveImportedEntries([old, now]);
      if (indexed) {
        for (final item in [old, now]) {
          await const AiEmbeddingRepository()
              .saveEmbedding(_Vectors(2).vector(item.id, 1));
        }
      }
      final prompt = (await const DiaryAnalysisService().dayTrialPrompts(now)).combined;
      expect(prompt.contains(earlier), isTrue, reason: 'previous cancellation');
      expect(prompt.split(repeat), hasLength(3)); // today and wording reference
    });
  }

  test('identical wording alone stays a single wording reference', () async {
    const repeat = '晚上回来把车停在院门旁，照例关了厨房的灯，再给窗台的花浇水。';
    final old = entry('old', '$repeat\n别处没有相关记录。', 2012);
    final now = entry('now', repeat, 2025);
    await const DiaryRepository().saveImportedEntries([old, now]);
    final matches = await const AiSearchService()
        .searchDiaryEvidence(entry: now, eligibleEntryIds: {old.id});
    expect(matches.single.summary, repeat);
    final prompt = (await const DiaryAnalysisService().dayTrialPrompts(now)).combined;
    expect(prompt.split(repeat), hasLength(3));
    expect(prompt, isNot(contains('别处没有相关记录')));
    expect(prompt, isNot(contains('可能有关的原段')));
  });

  test('an unrelated archived quote does not hide another scene from that diary',
      () async {
    const quoted = '我给画室换了一盏灯。';
    const contrast = '这趟海岛渡轮从码头准点开船。';
    final old = entry('old', '$quoted\n$contrast', 2018);
    final now = entry('now', '海岛渡轮在码头等到天黑，今天还是没开船。', 2025);
    await const DiaryRepository().saveImportedEntries([old, now]);
    const type = NarrativeThreadType.event;
    await const MemoryRepository().threads().replaceObservations(old, [
      ThreadObservation(ThreadObservation.idFor(type, '画室换灯'), type, '画室换灯',
          ThreadEvidence.anchor(old, quoted, ThreadIncrement.newEvidence, '', old.date)),
    ]);
    final prompt = (await const DiaryAnalysisService().dayTrialPrompts(now)).combined;
    expect(prompt, contains(quoted));
    expect(prompt.contains(contrast), isTrue, reason: 'prior departure');
    final trial = await const DiaryAnalysisService().scopeTrialPrompts(now);
    expect(trial.quotes, 2);
    expect(trial.arms['full_history']!.user, contains(quoted));
    expect(trial.arms['full_history']!.user, contains(contrast));
  });

  test('old unindexed original reaches the writer, respecting edits and dates',
      () async {
    const repo = DiaryRepository();
    const quote = '我把渡轮票夹在手册里。';
    final old = entry('old', '无关的段落。\n$quote', 2010);
    final today = entry('today', '${"晴。" * 1900}\n在手册里翻出了那张渡轮票。', 2025);
    await repo.saveImportedEntries([
      old,
      today,
      entry('future', '渡轮票夹在手册里，后来送人了。', 2026),
      for (var i = 0; i < 110; i++) entry('new-$i', '今天在车站等车。', 2024),
    ]);
    Future<String> prompt() async =>
        (await const DiaryAnalysisService().dayTrialPrompts(today)).combined;
    final first = await prompt();
    expect(first, contains(quote));
    expect(first, isNot(contains('后来送人了')));
    expect(first, isNot(contains('无关的段落')));
    await repo.saveEntry(entry('old', '车已经开走。', 2010));
    expect(await prompt(), isNot(contains(quote)));
    await repo.saveEntry(old);
    expect(await prompt(), contains(quote));
  });
  test('full vector results still leave room for a distant unindexed source',
      () async {
    final today = entry('query', '散步回家，在手册里翻出渡轮票。', 2025);
    final old = entry('old', '我把渡轮票夹在手册里。', 2008);
    final nearby = [
      for (var i = 0; i < 30; i++) entry('walk-$i', '散步回家，路上碰到小猫。', 2024)
    ];
    await const DiaryRepository().saveImportedEntries([today, old, ...nearby]);
    for (final item in [today, ...nearby.take(5)]) {
      await const AiEmbeddingRepository().saveEmbedding(AiEmbedding(
        id: 'entry:${item.id}',
        sourceType: AiEmbeddingSourceType.entry,
        sourceId: item.id,
        entryId: item.id,
        modelId: 'recall-test',
        modelVersion: '1',
        dimensions: 2,
        vector: const [1, 0],
        generatedAt: item.date,
        textHash: item.id,
      ));
    }
    final matches = await const AiSearchService().searchDiaryEvidence(
        entry: today,
        eligibleEntryIds: {for (final item in nearby) item.id, old.id});
    expect(matches, hasLength(4));
    expect(matches.first.entryId, old.id);
    expect(matches.first.summary, old.content);
    expect(matches.map((m) => m.entryId).toSet(), hasLength(4));
  });
  test('a short phrase can match inside a longer diary without a vector',
      () async {
    final old = entry('ticket', '整理旧物，找到了渡轮票。', 2012);
    await const DiaryRepository().saveEntry(old);
    final matches = await const AiSearchService().searchDiaryEvidence(
        entry: entry('now', '渡轮票', 2025), eligibleEntryIds: {old.id});
    expect(matches.single.summary, old.content);
  });
  test('a long paragraph needs matches inside the actual quoted window', () {
    const service = AiSearchService();
    const tokens = {'手册', '渡轮', '码头'};
    final gap = '晴。' * 200;
    expect(service.matchingPassage('手册。${gap}渡轮。', tokens), isNull);
    const tail = '码头买的渡轮票收进手册里。';
    final body = '整理手册。$gap$tail';
    final quote = service.matchingPassage(body, tokens)!;
    expect(quote, contains(tail));
    expect(quote.length, lessThanOrEqualTo(320));
    expect(body, contains(quote));
  });

  test('a paragraph cannot borrow a second match from another scene', () {
    expect(
        const AiSearchService().matchingPassage('我拿了手册。\n看见了渡轮。', {'手册', '渡轮'}),
        isNull);
  });
  test('rare evidence survives volume and warm searches avoid old body reads',
      () async {
    final repo = _Archive();
    for (final n in [100, 1000, 10000, 50000]) {
      final ids = {for (var i = 1; i < n; i++) 'd$i', 'old'};
      Future<List<String>> find() =>
          DiaryRecallIndex.shortlist(repo, ids, '在手册里翻出了那张渡轮票。');
      final timer = Stopwatch()..start();
      expect(await find(), ['old']);
      final cold = timer.elapsedMilliseconds;
      final before = repo.reads;
      timer.reset();
      expect(await find(), ['old']);
      expect(repo.reads, before);
      print(
          'entries=$n incremental_ms=$cold warm_ms=${timer.elapsedMilliseconds} reads=$before');
    }
  });
}
