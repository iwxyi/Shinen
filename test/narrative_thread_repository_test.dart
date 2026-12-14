import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/data/models/companion_answer.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/models/memory_entry.dart';
import 'package:trace_stone/data/models/narrative_proposal.dart';
import 'package:trace_stone/data/models/narrative_thread.dart';
import 'package:trace_stone/data/models/period_summary.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/data/repositories/entry_summary_repository.dart';
import 'package:trace_stone/data/repositories/ai_profile_preference_repository.dart';
import 'package:trace_stone/data/repositories/memory_repository.dart';
import 'package:trace_stone/data/services/narrative_evidence_service.dart';
import 'package:trace_stone/data/services/narrative_grounding.dart';
import 'package:trace_stone/data/services/narrative_companion_service.dart';
import 'package:trace_stone/data/services/companion_answer_service.dart';
import 'package:trace_stone/data/services/narrative_schema.dart';
import 'package:trace_stone/data/services/narrative_period_service.dart';
import 'package:trace_stone/data/services/ai_client_service.dart';
import 'package:trace_stone/data/services/ai_context_builder.dart';
import 'package:trace_stone/data/services/ai_search_service.dart';
import 'package:trace_stone/data/services/ai_user_profile_service.dart';
import 'package:trace_stone/data/services/diary_analysis_service.dart';
import 'package:trace_stone/data/services/entry_summary_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const diaries = DiaryRepository();
  final threads = const MemoryRepository().threads(diaries: diaries);
  const extractor = NarrativeEvidenceService();
  const type = NarrativeThreadType.event;
  const name = '学驾照';
  final id = ThreadObservation.idFor(type, name);

  DiaryEntry entry(String id, DateTime date,
          {String text = '今天练习倒库。',
          DateTime? revision,
          DateTime? firstSavedAt}) =>
      DiaryEntry(
          id: id,
          date: date,
          createdAt: date,
          firstSavedAt: firstSavedAt,
          updatedAt: revision ?? date,
          content: text,
          location: '',
          weather: '',
          temperature: null);

  Future<ThreadEvidence> record(
      DiaryEntry source, ThreadIncrement increment) async {
    await diaries.saveEntry(source);
    final evidence = ThreadEvidence.anchor(
        source, source.content, increment, '练习', source.date);
    expect(
        await threads.replaceObservations(source, [
          ThreadObservation(id, type, name, evidence, tension: '继续练习的安排'),
        ]),
        isTrue);
    return evidence;
  }

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('old memory contributes verified originals to the same archive',
      () async {
    final date = DateTime(2025, 10, 1);
    final source = entry('memory-diary', date,
        text: '# 学驾照 · 倒库\n\n林岚在倒库区的停车线旁边等我。\n\n晚上去超市买了菜。');
    await diaries.saveEntry(source);
    final memory = MemoryEntry(
      id: 'old-memory',
      sourceEntryId: source.id,
      date: date,
      createdAt: date,
      summary: '模型猜测用户已完成考试。',
      keywords: const ['学驾照'],
      emotion: '',
      people: const ['林岚', '小红'],
      tags: const [],
      sourceVersions: {source.id: source.updatedAt},
    );
    await threads.importVerifiedMemories([memory]);
    await threads.importVerifiedMemories([memory]);
    final archive = await threads.archive(asOf: date);
    expect(archive.map((item) => item.name), unorderedEquals(['学驾照', '关系·林岚']));
    expect(archive.expand((item) => item.chain), hasLength(2));
    final event = archive.singleWhere((thread) => thread.type == type);
    expect(event.chain.single.evidence.quote, '# 学驾照 · 倒库\n\n林岚在倒库区的停车线旁边等我。');
    expect(
        archive
            .expand((item) => item.chain)
            .every((item) => source.content.contains(item.evidence.quote)),
        isTrue);
  });

  test('a shared quote keeps its lifecycle and corrections per thread',
      () async {
    final before = await record(
        entry('older', DateTime(2025, 5, 4), text: '我准备重新开始学车。'),
        ThreadIncrement.newEvidence);
    final shared = entry('shared', DateTime(2025, 5, 9), text: '林岚说她在等我续报名。');
    await diaries.saveEntry(shared);
    final quote = ThreadEvidence.anchor(shared, shared.content,
        ThreadIncrement.newEvidence, '练车与林岚', shared.date);
    const relatedType = NarrativeThreadType.relationship;
    const relatedName = '与林岚';
    final relatedId = ThreadObservation.idFor(relatedType, relatedName);
    await threads.replaceObservations(shared, [
      ThreadObservation(id, type, name, quote),
      ThreadObservation(relatedId, relatedType, relatedName, quote),
    ]);
    final historical = await threads.archive(asOf: shared.date);
    final inOrder = [
      historical.singleWhere((item) => item.id == id),
      historical.singleWhere((item) => item.id == relatedId)
    ];
    final grounded = NarrativeGrounding(inOrder);
    final row =
        grounded.catalog.singleWhere((row) => row['evidence_id'] == quote.id);
    final memberships = row['certificates_by_thread'] as Map;
    expect(memberships[id]['lifecycle_at_time'], 'active');
    expect(memberships[relatedId]['lifecycle_at_time'], 'seed');
    expect(grounded.resolve([before.id, quote.id], {id}, deep: true),
        hasLength(2));
    expect(grounded.resolve([before.id], {id, relatedId}, coverThreads: true),
        isNull);

    final revised = entry('correction', DateTime(2025, 5, 20),
        text: '后来才知道我记错了，驾校报名已经续上了。');
    await diaries.saveEntry(revised);
    final increments = extractor.extract(
        revised,
        [
          for (final threadId in [id, relatedId])
            {
              'thread_id': threadId,
              'quote': revised.content,
              'increment_type': threadId == id ? 'state_change' : 'new',
              'context': '纠正续报名的记录',
              'supersedes_evidence_id': quote.id,
            },
        ],
        historical);
    expect(increments.first.supersedesEvidenceId, quote.id);
    expect(increments.last.supersedesEvidenceId, isNull);
    await threads.replaceObservations(revised, increments);

    final corrected = await threads.archive(asOf: revised.date);
    final driving = corrected.singleWhere((item) => item.id == id);
    final relationship = corrected.singleWhere((item) => item.id == relatedId);
    final replaced =
        driving.chain.singleWhere((item) => item.evidence.id == quote.id);
    expect(replaced.validity, EvidenceValidity.superseded);
    expect(replaced.supersededBy, increments.first.evidence.id);
    expect(relationship.chain.first.validity, EvidenceValidity.valid);
    expect(driving.confidence, 0.4);
    expect(relationship.confidence, 0.4);
    final latestGrounding = NarrativeGrounding(corrected);
    expect(latestGrounding.resolve([quote.id], {id}), isNull);
    expect(latestGrounding.resolve([quote.id], {relatedId}), hasLength(1));
    final earlierArchive = await threads.archive(asOf: shared.date);
    expect(
        earlierArchive.singleWhere((item) => item.id == id).chain.last.validity,
        EvidenceValidity.valid);

    ProfileObservation observation(String threadId, String text) =>
        ProfileObservation(
          text: text,
          kind: ProfileObservationKind.hypothesis,
          sourceIds: [shared.id],
          from: shared.date,
          through: shared.date,
          proposal: NarrativeProposal.create(
            scope: 'profile',
            hypothesis: text,
            claim: text,
            question: '你会怎么理解当时写下的这句话？',
            threadIds: {threadId},
            sources: [quote],
          ),
        );
    final original = observation(id, '旧的学车观察');
    final related = observation(relatedId, '另一条关系观察');
    final saved = MemoryEntry(
      id: AiUserProfileService.profileMemoryId,
      sourceEntryId: shared.id,
      date: shared.date,
      createdAt: shared.date,
      summary: '${original.text}\n${related.text}',
      keywords: const [],
      emotion: '',
      people: const [],
      tags: const [],
      sourceVersions: {shared.id: shared.updatedAt},
      profileObservations: [original, related],
    );
    await const MemoryRepository().saveMemory(saved, refreshEmbedding: false);

    const profiles = AiUserProfileService();
    final state = await profiles.currentState();
    expect(state.staleSourceIds, isEmpty);
    expect(state.replacedProposalIds, {original.proposal!.id});
    expect(state.profile!.profileObservations, hasLength(2));
    expect(state.needsReview(original), isTrue);
    expect(state.needsReview(related), isFalse);
    expect((await profiles.currentProfile())!.profileObservations.single.text,
        related.text);
    final matches = await const AiSearchService().search(original.text);
    expect(matches.any((item) => item.sourceId == saved.id), isFalse);
    final recall =
        await const AiContextBuilder().buildForQuestion(original.text);
    final recalledProfile = recall.relatedMemories
        .singleWhere((item) => item.memory.id == saved.id)
        .memory;
    expect(recalledProfile.summary, contains(related.text));
    expect(recalledProfile.summary, isNot(contains(original.text)));

    await diaries.saveEntry(entry(revised.id, revised.date,
        text: '后来又问了一遍，报名状态还不清楚。',
        revision: revised.updatedAt.add(const Duration(minutes: 1))));
    expect((await profiles.currentState()).replacedProposalIds, isEmpty);
  });

  test('relationship navigation joins confirmed aliases across seven years',
      () async {
    const original = '老林';
    const current = '林岚';
    const kind = NarrativeThreadType.relationship;
    for (var index = 0; index < 40; index++) {
      final name = index < 19 ? original : current;
      final offset = switch (index) {
        5 => 4 * 64 + 1,
        6 => 4 * 64 + 2,
        _ => index * 64,
      };
      final day = DateTime(2019, 1, 1 + offset);
      final increment = switch (index) {
        5 => ThreadIncrement.stateChange,
        6 => ThreadIncrement.counterExample,
        _ => ThreadIncrement.newEvidence,
      };
      final source = entry('relationship-$index', day,
          text: '$name陪我在站台等车，这次聊了第${index + 1}次排练。');
      await diaries.saveEntry(source);
      final title = '关系·$name';
      await threads.replaceObservations(source, [
        ThreadObservation(
            ThreadObservation.idFor(kind, title),
            kind,
            title,
            ThreadEvidence.anchor(
                source, source.content, increment, '站台上的互动', source.date)),
      ]);
    }
    await const AiProfilePreferenceRepository().setMergedRelationship(
        sourcePersonName: original, targetPersonName: current);
    expect(NarrativeCompanionService.classify('我和老林的关系是从什么时候开始变的？'),
        NarrativeQuestionKind.threadState);
    final service = CompanionAnswerService(
        client: const _NarrativeClient(), diaryRepository: diaries);
    final answer = await service.answer('我和老林的关系怎么样？');
    expect(answer.answer, contains('共有 40 段'));
    final snapshot =
        jsonDecode(answer.researchSteps.single.developerDetail) as Map;
    expect(snapshot['route'], 'threadState');
    expect(snapshot['thread_ids'], hasLength(2));
    final phases = snapshot['phases'] as List;
    expect(phases, hasLength(10));
    expect(phases.map((phase) => phase['stage']),
        containsAll(['turning', 'echo']));
    expect(
        (phases.first['sources'] as List).first['entry_id'], 'relationship-0');
    expect(
        (phases.last['sources'] as List).last['entry_id'], 'relationship-39');
    expect(answer.answer, contains('2019-01-01'));
    expect(answer.answer, contains('第40次排练'));
    expect(
        answer.sources
            .map((item) => item.diaryDate!.substring(0, 4))
            .toSet()
            .length,
        greaterThanOrEqualTo(3));
    expect(answer.sources.map((item) => item.sourceId),
        containsAll(['relationship-0', 'relationship-6', 'relationship-39']));
    expect(answer.usedFallback, isFalse);

    final askedDirectly = await service.answer('我和老林的关系是从什么时候开始变的？');
    final turningDate = DiaryEntry.dateKey(DateTime(2019, 1, 1 + 4 * 64 + 2));
    expect(askedDirectly.answer, startsWith('档案最早标出有原文支持的转折是在 $turningDate。'));
    expect(askedDirectly.sources.first.sourceId, 'relationship-6');
  });

  test('a repeated stage quote retains both dates and shows a distinct scene',
      () async {
    const repeated = '学车 · 倒库\n这一次照旧绕停车场练习倒库。';
    const distinct = '今天教练让我重新调过左边的后视镜。';
    await record(
        entry('start', DateTime(2025, 1, 1)), ThreadIncrement.newEvidence);
    await record(entry('active-first', DateTime(2025, 1, 8), text: repeated),
        ThreadIncrement.newEvidence);
    await record(
        entry('active-heading', DateTime(2025, 1, 12), text: '学车 · 倒库'),
        ThreadIncrement.newEvidence);
    await record(entry('active-scene', DateTime(2025, 1, 15), text: distinct),
        ThreadIncrement.newEvidence);
    await record(entry('active-last', DateTime(2025, 1, 22), text: repeated),
        ThreadIncrement.newEvidence);
    final answer =
        (await NarrativeCompanionService(diaries, const _NarrativeClient())
            .answer('学车学到哪了'))!;
    expect(answer.answer, contains('2025-01-08、2025-01-22「$repeated」'));
    expect(repeated.allMatches(answer.answer), hasLength(1));
    expect(answer.answer, contains(distinct));
    final trace =
        jsonDecode(answer.researchSteps.single.developerDetail) as Map;
    final active = (trace['phases'] as List)
        .singleWhere((phase) => phase['stage'] == 'active');
    expect((active['sources'] as List).map((source) => source['entry_id']),
        ['active-first', 'active-scene', 'active-last']);
  });

  test('学车 query reads the latest source of the 学驾照 thread', () async {
    await record(entry('driving-first', DateTime(2023, 2), text: '我第一次练习倒车。'),
        ThreadIncrement.newEvidence);
    await record(entry('driving-mid', DateTime(2024, 9), text: '我单独练了三遍倒库。'),
        ThreadIncrement.newEvidence);
    await record(entry('driving-last', DateTime(2025, 10), text: '我通过了科目二。'),
        ThreadIncrement.newEvidence);
    final answer =
        (await NarrativeCompanionService(diaries, const _NarrativeClient())
            .answer('学车学到哪了？'))!;
    expect(answer.answer, contains('我通过了科目二。'));
    expect(answer.sources.map((item) => item.sourceId),
        ['driving-first', 'driving-mid', 'driving-last']);
  });

  test('conversation follows verified threads and lets a new subject take over',
      () async {
    await record(
        entry('followup-driving-start', DateTime(2023, 2, 10),
            text: '第一次去驾校报了名。'),
        ThreadIncrement.newEvidence);
    await record(
        entry('followup-driving-later', DateTime(2025, 3, 8),
            text: '这次通过了科目二。'),
        ThreadIncrement.newEvidence);
    final relationship =
        entry('followup-lin', DateTime(2025, 3, 10), text: '林岚来找我一起等车。');
    await diaries.saveEntry(relationship);
    const personType = NarrativeThreadType.relationship;
    const personName = '关系·林岚';
    final personId = ThreadObservation.idFor(personType, personName);
    await threads.replaceObservations(relationship, [
      ThreadObservation(
        personId,
        personType,
        personName,
        ThreadEvidence.anchor(relationship, relationship.content,
            ThreadIncrement.newEvidence, '一起等车', relationship.date),
      )
    ]);
    final service = CompanionAnswerService(
        diaryRepository: diaries, client: const _NarrativeClient());
    final first = await service.answer('学车学到哪了？');
    expect(first.threadIds, [id]);
    final history = [
      (role: 'user', text: '学车学到哪了？'),
      (role: 'assistant', text: first.answer)
    ];
    final follow = await service.answerInConversation('那是什么时候开始的？',
        history: history, priorThreadIds: first.threadIds);
    expect(follow.answer, startsWith('这条线索最早可核对的记录是 2023-02-10。'));
    expect(follow.sources.first.sourceId, 'followup-driving-start');
    final scoped = await service.answerInConversation('那2025年呢？',
        history: history, priorThreadIds: first.threadIds);
    expect(scoped.answer, contains('回看范围为 2025-01-01 至 2025-12-31'));
    expect(scoped.sources.single.sourceId, 'followup-driving-later');
    final scopedHistory = [
      ...history,
      (role: 'user', text: '那2025年呢？'),
      (role: 'assistant', text: scoped.answer),
    ];
    final scopedStart = await service.answerInConversation('那是什么时候开始的？',
        history: scopedHistory, priorThreadIds: scoped.threadIds);
    expect(scopedStart.answer, contains('回看范围为 2025-01-01 至 2025-12-31'));
    expect(scopedStart.sources.single.sourceId, 'followup-driving-later');
    final followUpHistory = [
      ...scopedHistory,
      (role: 'user', text: '那是什么时候开始的？'),
      (role: 'assistant', text: scopedStart.answer),
    ];
    final scopedLater = await service.answerInConversation('后来怎么样？',
        history: followUpHistory, priorThreadIds: scopedStart.threadIds);
    expect(scopedLater.sources.single.sourceId, 'followup-driving-later');
    final allYears = await service.answerInConversation('那放到全部年份看呢？',
        history: followUpHistory, priorThreadIds: scopedStart.threadIds);
    expect(allYears.sources.map((source) => source.sourceId),
        containsAll(['followup-driving-start', 'followup-driving-later']));
    final firstAcrossYears = await service.answerInConversation('那是什么时候开始的？',
        history: [
          ...followUpHistory,
          (role: 'user', text: '那放到全部年份看呢？'),
          (role: 'assistant', text: allYears.answer),
        ],
        priorThreadIds: allYears.threadIds);
    expect(firstAcrossYears.answer, startsWith('这条线索最早可核对的记录是 2023-02-10。'));
    expect(scoped.answer, isNot(contains('2023-02-10')));
    final missing = await service.answerInConversation('2024年呢？',
        history: history, priorThreadIds: first.threadIds);
    expect(missing.answer, contains('2024-01-01 至 2024-12-31'));
    expect(missing.sources, isEmpty);
    expect(missing.threadIds, first.threadIds);
    final missingDifferentTopic = await service.answerInConversation(
        '2024年我和林岚的关系怎么样？',
        history: scopedHistory,
        priorThreadIds: scoped.threadIds,
        priorThreadContext: scoped.threadContext);
    expect(missingDifferentTopic.sources, isEmpty);
    expect(missingDifferentTopic.threadIds, isEmpty);
    final newTopic = await service.answerInConversation('那我和林岚的关系怎么样？',
        history: scopedHistory, priorThreadIds: first.threadIds);
    expect(newTopic.threadIds, [personId]);
    expect(newTopic.sources.single.sourceId, relationship.id);
    final unsure = await service.answerInConversation('那是什么时候开始的？',
        history: history, priorThreadIds: [id, personId]);
    expect(unsure.followUp, '你想接着核对哪一条线索？');
    expect(unsure.sources, isEmpty);
    final picked = await service.answerInConversation('学车',
        history: [
          ...history,
          (role: 'user', text: '那是什么时候开始的？'),
          (role: 'assistant', text: unsure.answer)
        ],
        priorThreadIds: unsure.threadIds);
    expect(picked.answer, startsWith('这条线索最早可核对的记录是 2023-02-10。'));
    expect(picked.threadIds, [id]);

    final scopedSelection = await service
        .answerInConversation('那2025年呢？', priorThreadIds: [id, personId]);
    expect(scopedSelection.followUp, '你想接着核对哪一条线索？');
    final scopedPick = await service.answerInConversation('学车',
        priorThreadIds: scopedSelection.threadIds,
        priorThreadContext: CompanionThreadContext.fromJson(
            scopedSelection.threadContext!.toJson()));
    expect(scopedPick.sources.single.sourceId, 'followup-driving-later');
    final scopedPickStart = await service.answerInConversation('那是什么时候开始的？',
        history: [(role: 'user', text: '学车')],
        priorThreadIds: scopedPick.threadIds,
        priorThreadContext: CompanionThreadContext.fromJson(
            scopedPick.threadContext!.toJson()));
    expect(scopedPickStart.sources.single.sourceId, 'followup-driving-later');
    expect(scopedPickStart.answer, contains('回看范围为 2025-01-01 至 2025-12-31'));
  });

  test('tree hollow distinguishes facts, trajectories, patterns and choices',
      () {
    const cases = <NarrativeQuestionKind, List<String>>{
      NarrativeQuestionKind.factual: [
        '陈师傅门禁卡坏掉是什么时候的事儿？',
        '第一次去新加坡是什么时候？',
        '我上回和林岚见面是哪天？',
        '我在哪一篇提到去医院？',
        '上次提到学车在几点？',
        '我有没有写过和外婆一起做饭？',
        '我有没有写过深夜 emo？',
        '去年的日记里，哪篇提到我该不该转行？',
        '哪天我写过「我是不是很懦弱」？',
        '上个月有没有写过和爸妈去体检？',
      ],
      NarrativeQuestionKind.threadState: [
        '学车学到哪了？',
        '我和老林的关系是从什么时候开始变的？',
        '我从何时开始加班的？',
        '这几年写作发生了哪些变化？',
        '转行走到哪一步了？',
        '作品集后来怎样了？',
        '这个月我下班越来越晚了吗？',
        '我哪年开始加班的？',
        '我哪天开始和家里联系变少的？',
        '从几月开始晚下班的？',
        '去年到今年，我跟爸妈的关系越来越疏远了吗？',
      ],
      NarrativeQuestionKind.pattern: [
        '我为什么总在关系里从具体事务进入？',
        '我每次遇见领导就先解释，怎么回事？',
        '我老是把话留到第二天说。',
        '我一遇到争执就沉默。',
        '我写下退缩的经历有什么模式？',
        '怎么总会为了别人推掉自己的安排？',
        '我是不是太在意别人的评价？',
        '为什么我和爸妈的关系最近越来越紧张？',
        '我为什么老是加班到越来越晚？',
        '为什么我每次见朋友都先说工作？',
      ],
      NarrativeQuestionKind.existential: [
        '我性格为什么这么懦弱？',
        '我到底想要什么？',
        '我应不应该离开这份工作？',
        '我到底要不要转行？',
        '我是不是在浪费时间？',
        '我为什么总是深夜 emo？',
        '要不要换一份工作呢？',
        '我是不是很差劲？',
        '我怎么这么没出息？',
        '我到底该怎么选？',
      ],
    };
    final mismatches = <String>[];
    for (final group in cases.entries) {
      for (final question in group.value) {
        final actual = NarrativeCompanionService.classify(question);
        if (actual != group.key) {
          mismatches.add('$question ${actual.name} → ${group.key.name}');
        }
      }
    }
    expect(mismatches, isEmpty);
  });

  test('shared schema rejects malformed stories and an extra verdict question',
      () async {
    final schema = await NarrativeSchema.load();
    final day = {
      'title': '想清楚停车线的位置',
      'narrative': '你在练车时回去看了一眼停车线。',
      'anchor': '回去看了一眼停车线',
      'hypothesis_key': '核对练车线索',
      'candidate_meaning_chain': '你可能想先找一个看得见的参照。',
      'verdict_question': '先找参照是你当时的想法吗？',
    };
    expect(schema.accepts('day', day), isTrue);
    expect(schema.accepts('day', {...day, 'verdict_question': '是这样吗？还是那样？'}),
        isFalse);
    expect(
        schema.firstViolation('month', {
          'stories': [{}],
          'closing_question': '先找参照是你当时的想法吗？',
          'previous_lines': [],
        }),
        r'$.stories 至少需要 2 项');
    final contract = jsonDecode(schema.promptContract('month', optionFields: {
      'properties.stories.items': ['thread_ids', 'evidence_ids'],
    })) as Map;
    final story = contract['properties']['stories']['items'] as Map;
    expect(story['required'], isNot(contains('thread_ids')));
    expect(story['anyOf'], [
      {
        'required': ['source_option']
      },
      {
        'required': ['thread_ids', 'evidence_ids']
      },
    ]);
  });

  test(
      'seven day analyses commit verified meaning chains and keep the writer’s note',
      () async {
    const repository = EntrySummaryRepository();
    const preparation = EntrySummaryService();
    final service = DiaryAnalysisService(client: const _DayNarrativeClient());
    late DiaryEntry latest;
    for (var index = 0; index < 7; index++) {
      final source = entry('day-test-$index', DateTime(2025, 8, 1 + index),
          text: '今天我把消息写在纸上。后来见面时，我还是先问她吃过饭没有。');
      await diaries.saveEntry(source);
      await repository.saveSummary(
          preparation.buildSummary(source, preparation.buildSegments(source)));
      await service.analyzeEntry(source);
      final summary = (await repository.getSummary(source.id))!;
      final proposal = summary.dayProposal!;
      expect(summary.dayTitle, '先把话留在纸上');
      expect(summary.dayAnchor, '我把消息写在纸上');
      expect(proposal.sources.single.matches(source), isTrue);
      expect(proposal.question, '先写在纸上，对你当时有这个意思吗？');
      expect(proposal.threadIds.single,
          ThreadObservation.idFor(NarrativeThreadType.pattern, '先写下再开口'));
      latest = source;
    }
    final before = (await repository.getSummary(latest.id))!;
    await repository.saveSummary(before.copyWith(dayUserLine: '我当时只是怕忘记。'));
    final original = before.dayProposal!;
    final decision = await threads.recordVerdict(
        proposalId: original.id,
        threadIds: original.threadIds,
        proposition: original.claim,
        verdict: ProposalVerdict.wrong,
        hypothesisKey: original.hypothesisKey);
    await expectLater(
        DiaryAnalysisService(
            client: _DayNarrativeClient(
                legacy: true,
                inspectPrompt: (prompt) {
                  final known = (jsonDecode(
                              prompt.substring(prompt.lastIndexOf('\n[') + 1))
                          as List)
                      .cast<Map>();
                  final thread = known.singleWhere(
                      (item) => item['thread_id'] == original.threadIds.single);
                  expect(thread['latest_source_entry_id'], 'day-test-5');
                  expect(
                      (thread['possible_correction_targets'] as List)
                          .map((item) => item['evidence_id']),
                      isNot(contains(original.sources.single.id)));
                  expect(
                      (thread['user_verdicts'] as List)
                          .map((item) => item['verdict_id']),
                      contains(decision.id));
                })).analyzeEntry(latest),
        throwsA(isA<AiClientException>()));
    final fallback = (await repository.getSummary(latest.id))!;
    expect(fallback.dayProposal?.id, original.id);
    expect(fallback.dayUserLine, '我当时只是怕忘记。');
    await expectLater(
        DiaryAnalysisService(
                client: const _DayNarrativeClient(repeatTitle: true))
            .analyzeEntry(latest),
        throwsA(isA<AiClientException>()));
  });

  test(
      'sparse month reads actual earlier anchors and attaches a verdict to each line',
      () async {
    await record(
        entry('previous-one', DateTime(2025, 1, 4), text: '停稳以后，转身找了停车线。'),
        ThreadIncrement.newEvidence);
    await record(
        entry('previous-two', DateTime(2025, 1, 6), text: '想了很久，还是先问了林岚。'),
        ThreadIncrement.stateChange);
    final sparse =
        entry('sparse', DateTime(2025, 2, 5), text: '练习前我先把镜子调好，等林岚一起出发。');
    await record(sparse, ThreadIncrement.stateChange);
    final result = await NarrativePeriodService(
            diaries, const _PeriodNarrativeClient(useContextOption: true))
        .build(
      id: 'month:2025-02',
      type: PeriodSummaryType.month,
      start: DateTime(2025, 2),
      end: DateTime(2025, 2, 28),
      entries: [sparse],
      previous: PeriodSummary(
        id: 'month:2025-01',
        type: PeriodSummaryType.month,
        startDate: DateTime(2025),
        endDate: DateTime(2025, 1, 31),
        generatedAt: DateTime(2025, 2),
        entryCount: 2,
        brief: '又想起练习时没对准停车线。',
        themes: const [],
        emotions: const [],
        representativeEntryIds: const [],
        generator: 'legacy',
      ),
      months: const [],
    );
    expect(result?.generator, 'ai-thread-v2');
    expect(result?.entryCount, 1);
    expect(result?.passages, hasLength(2));
    expect(result?.previousContext, ['又想起练习时没对准停车线。']);
    expect(result?.passages.every((item) => item.proposal != null), isTrue);
    expect(result?.passageSourceVersions.keys,
        unorderedEquals(['previous-one', 'previous-two', 'sparse']));
    expect(result?.quietThreads, isNotEmpty);
    expect(result?.brief.contains('无法判断'), isFalse);
    expect(result?.monthlyContext?.entryIds,
        unorderedEquals(['previous-one', 'previous-two', 'sparse']));
  });

  test('month uses alias matches as hints and reports unverified follow-up',
      () async {
    await record(
        entry('driving-start', DateTime(2025, 1, 4), text: '第一次绕进练习场。'),
        ThreadIncrement.newEvidence);
    await record(entry('driving-next', DateTime(2025, 1, 6), text: '折回去确认停车线。'),
        ThreadIncrement.stateChange);
    final personEntry =
        entry('person-prior', DateTime(2025, 1, 8), text: '林岚陪我试了一次倒库。');
    await diaries.saveEntry(personEntry);
    const kind = NarrativeThreadType.relationship;
    const person = '关系·林岚';
    final personId = ThreadObservation.idFor(kind, person);
    await threads.replaceObservations(personEntry, [
      ThreadObservation(
          personId,
          kind,
          person,
          ThreadEvidence.anchor(personEntry, personEntry.content,
              ThreadIncrement.newEvidence, '一起练车', personEntry.date)),
    ]);
    final current = DiaryEntry.fromJson({
      ...entry('alias-entry', DateTime(2025, 2, 5), text: '先把两边的镜子调好。')
          .toJson(),
      'title': '和老林一起练车',
    });
    await record(current, ThreadIncrement.stateChange);
    Future<PeriodSummary?> build({required bool mentioned}) =>
        NarrativePeriodService(
          diaries,
          _PeriodNarrativeClient(inspect: (prompt) {
            final subject = (prompt['threads'] as List)
                .singleWhere((item) => item['id'] == personId);
            expect(subject['in_period'], 0);
            expect(subject['mention_without_verified_increment'],
                mentioned ? true : null);
            expect(subject['allows_silent_direction'], isTrue);
          }),
        ).build(
            id: 'month:2025-02',
            type: PeriodSummaryType.month,
            start: DateTime(2025, 2),
            end: DateTime(2025, 2, 28),
            entries: [current],
            previous: null,
            months: const []);

    expect(
        (await build(mentioned: false))!.quietThreads.join(), contains(person));
    await const AiProfilePreferenceRepository()
        .setMergedRelationship(sourcePersonName: '老林', targetPersonName: '林岚');
    expect((await build(mentioned: true))!.quietThreads.join(),
        contains('${person}在这段记录里没有核验到新进展'));
  });

  test('sparse month uses the current exact text even without a thread match',
      () async {
    final earlier = [
      entry('older-first', DateTime(2026, 10, 25), text: '07011598'),
      entry('older-second', DateTime(2026, 10, 27), text: '终于快要周末了。'),
    ];
    const threadNames = ['记下数字', '等周末'];
    for (final (index, source) in earlier.indexed) {
      await diaries.saveEntry(source);
      final label = threadNames[index];
      await threads.replaceObservations(source, [
        ThreadObservation(
            ThreadObservation.idFor(NarrativeThreadType.state, label),
            NarrativeThreadType.state,
            label,
            ThreadEvidence.anchor(source, source.content,
                ThreadIncrement.newEvidence, '记下当天的一行', source.date)),
      ]);
    }
    final november =
        entry('nov-unlinked', DateTime(2026, 11, 26), text: '上班，午睡，下午上班。');
    await diaries.saveEntry(november);
    final december = entry('dec-only', DateTime(2026, 12, 2), text: '30197012');
    await diaries.saveEntry(december);
    late Future<void> Function() verifyBeforePublish;
    final attempts = <String>[];
    Future<PeriodSummary?> build(
            {bool omitEarlierQuote = false,
            bool ignoreRecentOriginal = false,
            String? endedThread,
            String endingDirection = 'ended'}) =>
        NarrativePeriodService(
                diaries,
                _PeriodNarrativeClient(
                    omitEarlierQuote: omitEarlierQuote,
                    ignoreRecentOriginal: ignoreRecentOriginal,
                    endedThread: endedThread,
                    endingDirection: endingDirection))
            .build(
                id: 'month:2026-12',
                type: PeriodSummaryType.month,
                start: DateTime(2026, 12),
                end: DateTime(2026, 12, 31),
                entries: [december],
                previous: null,
                months: const [],
                trace: (system, _, {response}) async {
                  if (response == null) attempts.add(system);
                },
                registerContextCheck: (check) => verifyBeforePublish = check);
    final result = (await build())!;
    expect(result.entryCount, 1);
    expect(
        result.passages.map((item) => item.direction), everyElement('dormant'));
    expect(result.quietThreads, hasLength(2));
    final context = PeriodSummary.fromJson(result.toJson()).monthlyContext!;
    expect(context.text, contains(december.content));
    for (final source in earlier) {
      expect(context.text, contains(source.content));
      expect(context.entryIds, contains(source.id));
    }
    expect(context.proposal, isNotNull);
    expect(context.text, contains(november.content));
    expect(context.entryIds, contains(november.id));
    expect(result.passageSourceVersions[november.id], november.updatedAt);
    expect(result.passages.expand((item) => item.entryIds),
        isNot(contains(november.id)));
    expect(result.passageSourceVersions.keys, contains(december.id));
    attempts.clear();
    await expectLater(build(omitEarlierQuote: true), throwsFormatException);
    expect(attempts, hasLength(2));
    expect(attempts.last, contains('上一轮未通过校验'));
    expect(attempts.last, contains('month_context'));
    await expectLater(
        build(ignoreRecentOriginal: true),
        throwsA(isA<FormatException>().having(
            (error) => error.message, 'message', contains('含上月原文（如有）'))));
    final closed =
        ThreadObservation.idFor(NarrativeThreadType.state, threadNames.first);
    await threads.markEnded(closed, DateTime(2026, 12, 3));
    final closedSummary = (await build(endedThread: closed))!;
    final ended =
        closedSummary.passages.singleWhere((item) => item.direction == 'ended');
    expect(ended.text, contains('你在 2026-12-03 标记「记下数字」结束。'));
    expect(ended.entryIds, [earlier.first.id]);
    final roundTrip = PeriodSummary.fromJson(closedSummary.toJson());
    expect(roundTrip.proposalUserEndings[ended.proposal!.id],
        {closed: DateTime(2026, 12, 3)});
    expect(
        await threads.proposalsWithChangedEndings(roundTrip.proposalUserEndings,
            asOf: closedSummary.endDate),
        isEmpty);
    expect(
        closedSummary.quietThreads.join(), isNot(contains(threadNames.first)));
    final verifyClosed = verifyBeforePublish;
    await verifyClosed();
    await expectLater(build(endedThread: closed, endingDirection: 'resolved'),
        throwsFormatException);
    await threads.clearEnding(closed);
    expect(
        await threads.proposalsWithChangedEndings(roundTrip.proposalUserEndings,
            asOf: closedSummary.endDate),
        {ended.proposal!.id});
    await expectLater(
        verifyClosed(), throwsA(isA<PeriodSummaryInputsChanged>()));
    final reopened = (await build())!;
    expect(reopened.quietThreads.join(), contains(threadNames.first));
  });

  test('month requires two historical citations in its story text', () async {
    await record(entry('history-one', DateTime(2025, 4, 1), text: '找不着地上的停车线。'),
        ThreadIncrement.newEvidence);
    await record(
        entry('history-two', DateTime(2025, 4, 12), text: '林岚等我一起练习倒库。'),
        ThreadIncrement.newEvidence);
    final entries = [
      entry('dense-one', DateTime(2025, 5, 2), text: '出发之前先调了后视镜。林岚陪我去练车。'),
      entry('dense-two', DateTime(2025, 5, 3), text: '练习倒库。老林今天也来等我。'),
      entry('dense-three', DateTime(2025, 5, 4)),
    ];
    const person = '关系·林岚';
    const alias = '关系·老林';
    const kind = NarrativeThreadType.relationship;
    final personId = ThreadObservation.idFor(kind, person);
    final aliasId = ThreadObservation.idFor(kind, alias);
    await const AiProfilePreferenceRepository()
        .setMergedRelationship(sourcePersonName: '老林', targetPersonName: '林岚');
    for (final source in entries.take(2)) {
      final driving = await record(source, ThreadIncrement.stateChange);
      final oldName = source.id == entries[1].id;
      await threads.replaceObservations(source, [
        ThreadObservation(id, type, name, driving),
        ThreadObservation(
            oldName ? aliasId : personId,
            kind,
            oldName ? alias : person,
            ThreadEvidence.anchor(source, source.content.split('。')[1],
                ThreadIncrement.newEvidence, '相约练车', source.date)),
      ]);
    }
    await diaries.saveEntry(entries.last);
    Future<PeriodSummary?> build({bool omitEarlierQuote = false}) =>
        NarrativePeriodService(diaries,
                _PeriodNarrativeClient(omitEarlierQuote: omitEarlierQuote))
            .build(
                id: 'month:2025-05',
                type: PeriodSummaryType.month,
                start: DateTime(2025, 5),
                end: DateTime(2025, 5, 31),
                entries: entries,
                previous: null,
                months: const []);
    final result = (await build())!;
    expect(result.passages, hasLength(2));
    expect(result.monthlyContext, isNull);
    expect(result.brief, contains('林岚等我一起练习倒库。'));
    final crossing = result.threadCrossings.single;
    expect(crossing.threadNames, unorderedEquals([name, person]));
    expect(crossing.entryIds, unorderedEquals(['dense-one', 'dense-two']));
    expect(crossing.evidenceByThread[personId]!.single.quote, '林岚陪我去练车');
    expect(crossing.evidenceByThread[aliasId]!.single.quote, '老林今天也来等我');
    expect(crossing.subjectThreadIds,
        contains(unorderedEquals([personId, aliasId])));
    expect(result.passageSourceVersions.keys, contains('dense-two'));
    expect(
        PeriodSummary.fromJson(result.toJson()).threadCrossings.single.toJson(),
        crossing.toJson());
    await expectLater(build(omitEarlierQuote: true), throwsFormatException);

    final correction = entry('crossing-correction', DateTime(2025, 6, 4),
        text: '记错了，5 月 3 日等我回来的是另一个人。');
    await diaries.saveEntry(correction);
    await threads.replaceObservations(correction, [
      ThreadObservation(
          aliasId,
          kind,
          alias,
          ThreadEvidence.anchor(correction, correction.content,
              ThreadIncrement.stateChange, '更正人物', correction.date),
          supersedesEvidenceId: crossing.evidenceByThread[aliasId]!.single.id),
    ]);
    final then = await threads.replacedEvidenceByThread(
        result.crossingEvidenceByThread,
        asOf: result.endDate);
    expect(crossing.replacedEntryIds(then), isEmpty);
    final now = await threads.replacedEvidenceByThread(
        result.crossingEvidenceByThread,
        asOf: correction.date);
    expect(crossing.replacedEntryIds(now), {entries[1].id});
  });

  test('annual arc uses two periods and distinguishes silence from resolution',
      () async {
    final oldDriving =
        entry('old-driving', DateTime(2024, 10), text: '倒库时反复找停车线。');
    final newDriving =
        entry('new-driving', DateTime(2025, 2), text: '还没完成考试，但先调好了镜子。');
    final silent =
        entry('old-portfolio', DateTime(2024, 12), text: '作品集第三页还要重写。');
    await record(oldDriving, ThreadIncrement.newEvidence);
    await record(newDriving, ThreadIncrement.stateChange);
    await diaries.saveEntry(silent);
    const silentName = '作品集';
    final silentId =
        ThreadObservation.idFor(NarrativeThreadType.event, silentName);
    await threads.replaceObservations(silent, [
      ThreadObservation(
          silentId,
          NarrativeThreadType.event,
          silentName,
          ThreadEvidence.anchor(silent, silent.content,
              ThreadIncrement.newEvidence, '等着重写', silent.date)),
    ]);
    final previous = PeriodSummary(
      id: 'year:2024',
      type: PeriodSummaryType.year,
      startDate: DateTime(2024),
      endDate: DateTime(2024, 12, 31),
      generatedAt: DateTime(2025),
      entryCount: 2,
      brief: '作品集第三页还要重写。驾照考试还没有完成。',
      themes: const [],
      emotions: const [],
      representativeEntryIds: const [],
      generator: 'legacy',
    );
    Future<PeriodSummary?> run({String? invalid, DiaryEntry? current}) =>
        NarrativePeriodService(
          diaries,
          _AnnualNarrativeClient(invalid: invalid),
        ).build(
            id: 'year:2025',
            type: PeriodSummaryType.year,
            start: DateTime(2025),
            end: DateTime(2025, 12, 31),
            entries: [current ?? newDriving],
            previous: previous,
            months: const []);

    final year = (await run())!;
    expect(year.passages.first.entryIds,
        containsAll(['old-driving', 'new-driving']));
    expect(year.annualContinuations.single.fate, AnnualThreadFate.silent);
    expect(year.annualContinuations.single.lastSeen, '2024-12-01');
    expect(year.annualContinuations.single.entryIds, ['old-portfolio']);
    final silence = year.annualContinuations.single.proposal!;
    expect(silence.question, '这一年里，你还写过这件事的后续吗？');
    expect(silence.sources.single.entryId, silent.id);
    final restored = PeriodSummary.fromJson(year.toJson());
    expect(restored.annualMainProposalId, restored.passages.first.proposal!.id);
    expect(restored.annualContinuations.single.toJson(),
        year.annualContinuations.single.toJson());
    expect(restored.passageSourceVersions.keys, contains('old-portfolio'));
    for (final invalid in [
      'closed_without_record',
      'claims_completion',
      'one_period',
      'invented_quote',
      'wrong_thread_quote',
      'omit_after_dispute',
    ]) {
      await expectLater(run(invalid: invalid), throwsFormatException);
    }
    final completed = entry(newDriving.id, newDriving.date,
        text: '驾照今天就在我手上。', revision: DateTime(2025, 2, 2));
    await record(completed, ThreadIncrement.stateChange);
    final yearWithCompletion =
        (await run(invalid: 'cites_completion', current: completed))!;
    expect(yearWithCompletion.annualContinuations.single.fate,
        AnnualThreadFate.resolved);
    expect(
        yearWithCompletion.annualContinuations.single.entryIds, [completed.id]);
    await threads.recordVerdict(
        proposalId: silence.id,
        threadIds: silence.threadIds,
        proposition: silence.claim,
        hypothesisKey: silence.hypothesisKey,
        verdict: ProposalVerdict.wrong);
    final rebuilt = (await run(current: completed))!;
    expect(rebuilt.annualContinuations, isEmpty);
    expect(rebuilt.passages, hasLength(2));
    final completion = yearWithCompletion.annualContinuations.single.proposal!;
    await threads.recordVerdict(
        proposalId: completion.id,
        threadIds: completion.threadIds,
        proposition: completion.claim,
        hypothesisKey: completion.hypothesisKey,
        verdict: ProposalVerdict.wrong);
    final omitted =
        (await run(invalid: 'omit_after_dispute', current: completed))!;
    expect(omitted.annualContinuations, isEmpty);
    expect(omitted.passages, hasLength(2));
  });

  test(
      'sparse year opens current originals without declaring historical lines resolved',
      () async {
    final earlier = entry('old-driving', DateTime(2024, 4), text: '倒库时反复找停车线。');
    final later =
        entry('later-old-driving', DateTime(2024, 5), text: '出发前先调好镜子。');
    final oldPortfolio =
        entry('old-portfolio', DateTime(2024, 10), text: '作品集第三页还要重写。');
    await record(earlier, ThreadIncrement.newEvidence);
    await record(later, ThreadIncrement.newEvidence);
    await diaries.saveEntry(oldPortfolio);
    const label = '作品集';
    const type = NarrativeThreadType.event;
    await threads.replaceObservations(oldPortfolio, [
      ThreadObservation(
          ThreadObservation.idFor(type, label),
          type,
          label,
          ThreadEvidence.anchor(oldPortfolio, oldPortfolio.content,
              ThreadIncrement.newEvidence, '还要重写', oldPortfolio.date)),
    ]);
    final current =
        entry('current-short', DateTime(2025, 11), text: '终于快要周末了。');
    await diaries.saveEntry(current);
    final previous = PeriodSummary(
        id: 'year:2024',
        type: PeriodSummaryType.year,
        startDate: DateTime(2024),
        endDate: DateTime(2024, 12, 31),
        generatedAt: DateTime(2025),
        entryCount: 3,
        brief: '作品集第三页还要重写。驾照考试还没有完成。',
        themes: const [],
        emotions: const [],
        representativeEntryIds: const [],
        generator: 'legacy');
    Future<PeriodSummary?> generate([String? invalid]) =>
        NarrativePeriodService(
                diaries, _AnnualNarrativeClient(invalid: invalid))
            .build(
                id: 'year:2025',
                type: PeriodSummaryType.year,
                start: DateTime(2025),
                end: DateTime(2025, 12, 31),
                entries: [current],
                previous: previous,
                months: const []);
    final result = (await generate())!;
    expect(result.passages.first.entryIds,
        containsAll([earlier.id, later.id, current.id]));
    expect(result.passages.first.text, contains(current.content));
    expect(result.annualContinuations.single.fate, AnnualThreadFate.silent);
    expect(result.passageSourceVersions[current.id], current.updatedAt);
    final byOption = (await generate('choice_only'))!;
    expect(byOption.passages.first.text, contains(current.content));
    expect(
        byOption.annualContinuations.single.priorQuote, oldPortfolio.content);
    await expectLater(generate('omit_current_quote'), throwsFormatException);
    await expectLater(generate('closed_without_record'), throwsFormatException);
  });

  test('annual context excludes stale prior and monthly proposals', () async {
    final oldDriving =
        entry('old-driving', DateTime(2024, 10), text: '倒库时反复找停车线。');
    final newDriving =
        entry('new-driving', DateTime(2025, 2), text: '后来先调好了镜子。');
    final disputed =
        entry('disputed-practice', DateTime(2024, 11), text: '记得上路练过一次。');
    final edited =
        entry('edited-month', DateTime(2025, 2, 12), text: '又去练了一次上路。');
    final correction =
        entry('practice-correction', DateTime(2025, 3), text: '原来那次只在模拟器上练过。');
    final before = await record(oldDriving, ThreadIncrement.newEvidence);
    final registration = await record(
        entry('driving-registration', DateTime(2024, 10, 16),
            text: '驾校登记材料已经办完了。'),
        ThreadIncrement.stateChange);
    final after = await record(newDriving, ThreadIncrement.stateChange);
    final replaced = await record(disputed, ThreadIncrement.newEvidence);
    final oldVersion = await record(edited, ThreadIncrement.newEvidence);
    await diaries.saveEntry(entry(edited.id, edited.date,
        revision: DateTime(2025, 2, 13), text: '那天在家整理资料。'));
    await diaries.saveEntry(correction);
    await threads.replaceObservations(correction, [
      ThreadObservation(
          id,
          type,
          name,
          ThreadEvidence.anchor(correction, correction.content,
              ThreadIncrement.counterExample, '更正练习场景', correction.date),
          supersedesEvidenceId: replaced.id),
    ]);
    const portfolioName = '作品集';
    final portfolioId = ThreadObservation.idFor(type, portfolioName);
    final portfolio =
        entry('old-portfolio', DateTime(2024, 12), text: '作品集第三页还要重写。');
    await diaries.saveEntry(portfolio);
    final portfolioSource = ThreadEvidence.anchor(portfolio, portfolio.content,
        ThreadIncrement.newEvidence, '需要重写', portfolio.date);
    await threads.replaceObservations(portfolio, [
      ThreadObservation(portfolioId, type, portfolioName, portfolioSource),
    ]);
    PeriodPassage passage(String scope, String text, ThreadEvidence source,
            String threadId, String direction) =>
        PeriodPassage(
            text: text,
            entryIds: [source.entryId],
            direction: direction,
            proposal: NarrativeProposal.create(
                scope: scope,
                hypothesis: text,
                claim: text,
                question: '你怎么看这段经历？',
                threadIds: {threadId},
                sources: [source]));
    PeriodSummary summary(String scope, PeriodSummaryType type, DateTime date,
            List<PeriodPassage> passages,
            {List<AnnualThreadContinuation> continuations = const []}) =>
        PeriodSummary(
            id: scope,
            type: type,
            startDate: date,
            endDate: date,
            generatedAt: date,
            entryCount: passages.length,
            brief: '早期总结',
            themes: const [],
            emotions: const [],
            representativeEntryIds: const [],
            generator: 'ai-thread-v2',
            passages: passages,
            annualContinuations: continuations);
    AnnualThreadContinuation continuation(String threadId, String name,
            ThreadEvidence source, AnnualThreadFate fate, String note) =>
        AnnualThreadContinuation(
          threadId: threadId,
          threadName: name,
          firstSeen: '2023-01-01',
          lastSeen: DiaryEntry.dateKey(source.date),
          priorQuote: '更早一年的旧说法。',
          fate: fate,
          note: note,
          entryIds: [source.entryId],
          proposal:
              passage('year:2024', note, source, threadId, fate.name).proposal,
        );
    final previous =
        summary('year:2024', PeriodSummaryType.year, DateTime(2024), [
      passage('year:2024', '驾照考试还没有完成。', before, id, 'continuing'),
      passage('year:2024', '上路已经练过一次。', replaced, id, 'resumed'),
    ], continuations: [
      continuation(portfolioId, portfolioName, portfolioSource,
          AnnualThreadFate.continued, '作品集第三页还要重写。'),
      continuation(
          id, name, registration, AnnualThreadFate.resolved, '驾校的登记材料已经办完了。'),
    ]);
    final month =
        summary('month:2025-02', PeriodSummaryType.month, DateTime(2025, 2), [
      passage('month:2025-02', '先调好了镜子。', after, id, 'turning'),
      passage('month:2025-02', '开始习惯上路。', oldVersion, id, 'echo'),
    ]);
    late Future<void> Function() verifyBeforePublish;
    final result = await NarrativePeriodService(diaries, _AnnualNarrativeClient(
      inspectPrompt: (request) {
        expect((request['previous_thread_texts'] as Map)[id], ['驾照考试还没有完成。']);
        expect((request['previous_thread_texts'] as Map)[portfolioId],
            ['作品集第三页还要重写。']);
        expect(request['previous_resolutions'], [
          {'thread_id': id, 'note': '驾校的登记材料已经办完了。'},
        ]);
        final months = request['monthly_threads'] as List;
        expect((months.single as Map)['threads'], [
          {
            'thread_ids': [id],
            'direction': 'turning'
          },
        ]);
      },
    )).build(
        id: 'year:2025',
        type: PeriodSummaryType.year,
        start: DateTime(2025),
        end: DateTime(2025, 12, 31),
        entries: [newDriving, correction],
        previous: previous,
        months: [month],
        registerContextCheck: (check) => verifyBeforePublish = check);
    expect(result?.annualContinuations.single.threadId, portfolioId);
    await verifyBeforePublish();
    await diaries.saveEntry(entry(portfolio.id, portfolio.date,
        revision: portfolio.updatedAt.add(const Duration(minutes: 1)),
        text: '第三页已经改过一轮。'));
    await expectLater(
        verifyBeforePublish(), throwsA(isA<PeriodSummaryInputsChanged>()));
  });

  test(
      'a dated deep question keeps its raw references and evidence boundary in range',
      () async {
    final earlier =
        entry('night-earlier', DateTime(2024, 11, 1), text: '深夜忙完很累，坐在楼下。');
    final later =
        entry('night-later', DateTime(2026, 4, 2), text: '深夜看书以后很放松。');
    await record(earlier, ThreadIncrement.newEvidence);
    await record(
        entry('late-one', DateTime(2025, 2, 1), text: '忙完觉得很难过，坐在楼下没有睡觉。'),
        ThreadIncrement.stateChange);
    await record(
        entry('late-two', DateTime(2025, 3, 8), text: '终于快要周末了，晚上看书时很高兴。'),
        ThreadIncrement.counterExample);
    await record(later, ThreadIncrement.newEvidence);
    final client = _NarrativeClient(inspectDraft: (prompt) {
      expect(prompt['time_range'], ['2025-01-01', '2025-03-31']);
      expect((prompt['evidence'] as List).map((item) => item['entry_id']),
          unorderedEquals(['late-one', 'late-two']));
    });
    final answer = await NarrativeCompanionService(diaries, client)
        .answer('2025年1月至3月，我为什么总是深夜 emo？');
    expect(answer?.proposals, hasLength(2));
    for (final reading in answer!.proposals) {
      expect(
          reading.evidenceBoundary, contains('回看范围为 2025-01-01 至 2025-03-31'));
      expect(reading.evidenceBoundary, contains('2025-01'));
      expect(reading.evidenceBoundary, isNot(contains('2026-04')));
    }
  });

  test(
      'existential route requires a gate and displays verified contrary evidence',
      () async {
    await record(
        entry('late-one', DateTime(2025, 1, 1), text: '忙完以后觉得很难过，坐在楼下没有睡觉。'),
        ThreadIncrement.newEvidence);
    await record(
        entry('late-two', DateTime(2025, 1, 8), text: '终于快要周末了，晚上看书时很高兴。'),
        ThreadIncrement.counterExample);
    final service = NarrativeCompanionService(diaries, _NarrativeClient());
    expect(NarrativeCompanionService.classify('我为什么总是深夜 emo？'),
        NarrativeQuestionKind.existential);
    final reading = (await service.answer('我为什么总是深夜 emo？'))!;
    expect(reading.proposals, hasLength(2));
    expect(
        reading.proposals.every((item) => item.counterEvidenceIds.isNotEmpty),
        isTrue);
    expect(reading.followUp, '深夜是哪一种时刻让你想起这个问题？');
    final rejected = (await NarrativeCompanionService(
            diaries, _NarrativeClient(reject: true))
        .answer('我为什么总是深夜 emo？'))!;
    expect(rejected.proposals, isEmpty);
    expect(rejected.usedFallback, isTrue);
    final gate =
        jsonDecode(rejected.researchSteps.single.developerDetail) as Map;
    expect(gate['route'], 'existential');
    expect((gate['gate_decisions'] as List).map((item) => item['blocked']),
        [true, true]);
    final unavailable = (await NarrativeCompanionService(
            diaries, const _NarrativeClient(invalidGate: true))
        .answer('我为什么总是深夜 emo？'))!;
    expect(unavailable.usedFallback, isTrue);
    final unavailableTrace =
        jsonDecode(unavailable.researchSteps.single.developerDetail) as Map;
    expect(unavailableTrace['clarification_cause'], 'unusableReview');
    expect(unavailableTrace['route'], 'existential');
    expect(unavailableTrace['label_translation'], 'emo');
    expect(unavailableTrace.containsKey('gate_decisions'), isFalse);
    final denied = reading.proposals.first;
    await threads.recordVerdict(
      proposalId: 'profile-old-name',
      hypothesisKey: '忙完以后会难过',
      threadIds: denied.threadIds,
      proposition: '忙碌停下来后，就会觉得空落。',
      verdict: ProposalVerdict.wrong,
    );
    final alternateKeyAnswer = (await NarrativeCompanionService(
      diaries,
      const _NarrativeClient(checkPriorVerdicts: true),
    ).answer('我为什么总是深夜 emo？'))!;
    expect(alternateKeyAnswer.usedFallback, isTrue);
    await threads.recordVerdict(
      proposalId: 'profile-origin',
      hypothesisKey: denied.hypothesisKey,
      threadIds: denied.threadIds,
      proposition: '深夜的情绪可能来自一天结束后的失落。',
      verdict: ProposalVerdict.wrong,
    );
    final afterProfileVerdict = (await service.answer('我为什么总是深夜 emo？'))!;
    expect(afterProfileVerdict.proposals, isEmpty);
    expect(afterProfileVerdict.usedFallback, isTrue);
  });

  test(
      'hollow maps a stated scene to an older original without the thread name',
      () async {
    await record(entry('first-practice', DateTime(2025, 1, 1)),
        ThreadIncrement.newEvidence);
    await record(entry('repeat-practice', DateTime(2025, 1, 2)),
        ThreadIncrement.newEvidence);
    final earlier = await record(
        entry('late-one', DateTime(2025, 1, 3), text: '忙完以后觉得很难过，坐在楼下没有睡觉。'),
        ThreadIncrement.stateChange);
    await record(
        entry('late-two', DateTime(2025, 1, 4), text: '终于快要周末了，晚上看书时很高兴。'),
        ThreadIncrement.counterExample);
    for (var index = 0; index < 15; index++) {
      await record(entry('latest-$index', DateTime(2025, 1, 7 + index)),
          ThreadIncrement.newEvidence);
    }
    final client = _NarrativeClient(inspectDraft: (prompt) {
      expect(prompt['matched_scene_evidence'], contains(earlier.id));
      expect((prompt['evidence'] as List).map((item) => item['entry_id']),
          contains('late-one'));
    });
    final result = await NarrativeCompanionService(diaries, client)
        .answer('我为什么总在忙完以后觉得很难过？');
    expect(result?.proposals, hasLength(2));
    expect(result?.threadIds, [id]);
  });

  test('hollow honors a profile verdict recorded while AI is reviewing',
      () async {
    await record(
        entry('late-one', DateTime(2025, 1, 1), text: '忙完以后觉得很难过，坐在楼下没有睡觉。'),
        ThreadIncrement.newEvidence);
    await record(
        entry('late-two', DateTime(2025, 1, 8), text: '终于快要周末了，晚上看书时很高兴。'),
        ThreadIncrement.counterExample);
    final client = _NarrativeClient(beforeReview: () async {
      await threads.recordVerdict(
        proposalId: 'profile-related-reading',
        threadIds: [id],
        hypothesisKey: '忙完后的落差',
        proposition: '可能是在忙碌结束以后才感到难过。',
        verdict: ProposalVerdict.wrong,
      );
    });
    final response = await NarrativeCompanionService(diaries, client)
        .answer('我为什么总是深夜 emo？');
    expect(response?.usedFallback, isTrue);
    expect(response?.proposals, isEmpty);
  });

  test('hollow drops a reading corrected while the model is reviewing it',
      () async {
    final earlier =
        entry('late-one', DateTime(2025, 1, 1), text: '忙完以后觉得很难过，坐在楼下没有睡觉。');
    final support = await record(earlier, ThreadIncrement.newEvidence);
    await record(
        entry('late-two', DateTime(2025, 1, 8), text: '终于快要周末了，晚上看书时很高兴。'),
        ThreadIncrement.counterExample);
    final corrected = entry('late-correction', DateTime(2025, 1, 10),
        text: '我记错了，那时难过并不是因为刚忙完。');
    final client = _NarrativeClient(beforeReview: () async {
      await diaries.saveEntry(corrected);
      await threads.replaceObservations(corrected, [
        ThreadObservation(
            id,
            type,
            name,
            ThreadEvidence.anchor(corrected, corrected.content,
                ThreadIncrement.stateChange, '更新记述', corrected.date),
            supersedesEvidenceId: support.id),
      ]);
    });
    final response = await NarrativeCompanionService(diaries, client)
        .answer('我为什么总是深夜 emo？');
    expect(response?.usedFallback, isTrue);
    expect(response?.proposals, isEmpty);
    expect(
        (await diaries.getEntryById(earlier.id))?.updatedAt, earlier.updatedAt);
  });

  test(
      'reconstructs stages as of the requested date and keeps cross-year evidence',
      () async {
    await record(
        entry('1', DateTime(2023, 11, 1)), ThreadIncrement.newEvidence);
    await record(
        entry('2', DateTime(2023, 11, 10)), ThreadIncrement.stateChange);
    await record(
        entry('3', DateTime(2023, 11, 20)), ThreadIncrement.stateChange);
    await record(
        entry('4', DateTime(2025, 3, 5)), ThreadIncrement.silenceBroken);
    final november =
        (await threads.archive(asOf: DateTime(2023, 11, 30))).single;
    expect(november.stage, ThreadStage.turning);
    expect(november.chain, hasLength(3));
    final silence = (await threads.archive(asOf: DateTime(2024, 2, 1))).single;
    expect(silence.stage, ThreadStage.dormant);
    expect(silence.silentMonths, 2);
    final echo = (await threads.archive(asOf: DateTime(2025, 3, 10))).single;
    expect(echo.stage, ThreadStage.echo);
    expect(echo.firstSeen.year, 2023);
    expect(echo.lastSeen.year, 2025);
    expect(echo.chain.first.validity, EvidenceValidity.historical);
    expect(echo.chain.first.supportsProposal, isTrue);
  });

  test('multiple passages in one diary share its verified lifecycle increment',
      () async {
    await record(entry('practice-start', DateTime(2025, 1, 1)),
        ThreadIncrement.newEvidence);
    await record(entry('practice-first-change', DateTime(2025, 1, 2)),
        ThreadIncrement.stateChange);
    final mixed = entry('practice-mixed', DateTime(2025, 1, 3),
        text: '练习时到得很早。今天临时换了新教练。');
    await diaries.saveEntry(mixed);
    ThreadEvidence anchor(String quote, ThreadIncrement increment) =>
        ThreadEvidence.anchor(mixed, quote, increment, '练车变化', mixed.date);
    final quotes = ['练习时到得很早', '今天临时换了新教练']..sort((a, b) =>
        anchor(a, ThreadIncrement.newEvidence)
            .id
            .compareTo(anchor(b, ThreadIncrement.newEvidence).id));
    await threads.replaceObservations(mixed, [
      ThreadObservation(
          id, type, name, anchor(quotes.first, ThreadIncrement.newEvidence)),
      ThreadObservation(
          id, type, name, anchor(quotes.last, ThreadIncrement.stateChange)),
    ]);
    final turning = (await threads.archive(asOf: mixed.date)).single;
    expect(turning.stage, ThreadStage.turning);
    expect(
        turning.chain
            .where((item) => item.evidence.entryId == mixed.id)
            .map((item) => item.stage),
        everyElement(ThreadStage.turning));

    await record(entry('mention-without-increment', DateTime(2025, 3, 15)),
        ThreadIncrement.none);
    final dormant = (await threads.archive(asOf: DateTime(2025, 4, 1))).single;
    expect(dormant.stage, ThreadStage.dormant);
    expect(dormant.lastSeen, mixed.date);
    expect(dormant.chain, hasLength(4));
    expect(dormant.confidence, 0.6);
  });

  test('tree hollow separates a counter search from gaps in diary coverage',
      () async {
    final first =
        entry('late-one', DateTime(2025, 1, 10), text: '忙完以后坐在楼下，我有点难过。');
    final next =
        entry('late-two', DateTime(2025, 4, 13), text: '看完书也没睡着，我又写了几行。');
    await record(first, ThreadIncrement.newEvidence);
    await record(next, ThreadIncrement.newEvidence);
    await diaries
        .saveEntry(entry('feb-other', DateTime(2025, 2, 14), text: '中午买了两斤梨。'));
    Future<CompanionAnswer?> answer(_NarrativeClient client) =>
        NarrativeCompanionService(diaries, client).answer('我为什么总是深夜 emo？');
    final result =
        (await answer(const _NarrativeClient(withoutCounter: true)))!;
    expect(result.proposals, hasLength(2));
    final reading =
        NarrativeProposal.tryFromJson(result.proposals.first.toJson())!;
    expect(reading.counterEvidenceIds, isEmpty);
    expect(reading.counterSearchNote, contains('没有找到反例'));
    expect(
        reading.silenceRanges
            .take(2)
            .map((range) => (range.startMonth, range.hasDiaries)),
        [('2025-02', true), ('2025-03', false)]);
    expect(reading.evidenceBoundary, contains('有日记但没找到相关线索的时段有 2025-02'));
    expect(reading.evidenceBoundary, contains('没有日记的时段有 2025-03'));
    expect(
        reading.evidenceBoundary, contains('2025-01-10 至 2025-04-13 的 2 篇原文'));
    final insufficient = (await answer(
        const _NarrativeClient(withoutCounter: true, oneSupport: true)))!;
    expect(insufficient.proposals, isEmpty);
    expect(insufficient.usedFallback, isTrue);

    const contrasting = '终于快要周末了，晚上看书时很高兴。';
    final third = entry('late-three', DateTime(2025, 4, 14), text: contrasting);
    final contrary = await record(third, ThreadIncrement.newEvidence);
    for (var i = 0; i < 12; i++) {
      await record(
        entry('late-later-$i', DateTime(2025, 4, 15 + i), text: '晚上又写了几行。'),
        ThreadIncrement.newEvidence,
      );
    }
    final recovered = (await answer(const _NarrativeClient(
        withoutCounter: true, reviewCounterQuote: contrasting)))!;
    expect(recovered.proposals.first.counterEvidenceIds, {contrary.id});
    expect(recovered.proposals.first.counterSearchNote, isNull);
    expect(recovered.proposals.first.evidenceBoundary, contains('3 篇原文'));
    expect(recovered.proposals.first.sources.map((item) => item.quote),
        contains(contrasting));

    final fabricated = (await answer(const _NarrativeClient(
        withoutCounter: true,
        reviewCounterQuote: contrasting,
        invalidCounter: true)))!;
    expect(fabricated.proposals, isEmpty);
    expect(fabricated.usedFallback, isTrue);
  });

  test('night evidence excludes unverified and backfilled save times',
      () async {
    await record(
      entry('late-one', DateTime(2025, 1, 10),
          text: '忙完以后坐在楼下，我有点难过。', firstSavedAt: DateTime(2025, 1, 10, 23, 15)),
      ThreadIncrement.newEvidence,
    );
    await record(
      entry('late-two', DateTime(2025, 1, 12),
          text: '看完书以后我很高兴。', firstSavedAt: DateTime(2025, 1, 12, 16)),
      ThreadIncrement.counterExample,
    );
    await record(
      entry('late-import', DateTime(2025, 1, 15, 23), text: '这篇从旧文档导入。'),
      ThreadIncrement.newEvidence,
    );
    await record(
      entry('late-backfilled', DateTime(2025, 1, 17),
          text: '今天补记上周发生的事。', firstSavedAt: DateTime(2025, 1, 24, 23)),
      ThreadIncrement.newEvidence,
    );
    final result = await NarrativeCompanionService(
      diaries,
      const _NarrativeClient(checkRecordingTimes: true),
    ).answer('我为什么总是深夜 emo？');
    expect(result?.proposals, hasLength(2));
    final trace =
        jsonDecode(result!.researchSteps.single.developerDetail) as Map;
    expect(trace['label_translation'], 'emo');
    expect(trace['recording_time_coverage'],
        containsPair('comparison_ready', false));
    expect(result.answer, contains('可核对保存时间的日记太少'));

    await diaries.saveEntry(entry('extra-late', DateTime(2025, 1, 18),
        text: '今天我还在画图，有些焦虑。', firstSavedAt: DateTime(2025, 1, 18, 23, 10)));
    await diaries.saveEntry(entry('extra-other', DateTime(2025, 1, 19),
        text: '下午在家整理抽屉。', firstSavedAt: DateTime(2025, 1, 19, 20)));
    await diaries.saveEntry(entry('out-of-range', DateTime(2025, 2, 1),
        text: '到了二月我收起了那本书。', firstSavedAt: DateTime(2025, 2, 1, 23)));
    final scoped = await NarrativeCompanionService(
      diaries,
      _NarrativeClient(inspectDraft: (request) {
        final temporal =
            (request['evidence_dimensions'] as Map)['temporal'] as Map;
        expect(temporal['eligible_record_count'], 4);
        expect(temporal['unknown_or_noncontemporaneous_count'], 2);
        expect(temporal['comparison_ready'], isTrue);
        expect(temporal['after_23'], containsPair('record_count', 2));
        expect(temporal['after_23'], containsPair('emotion_word_hits', 2));
        expect(temporal['before_23'], containsPair('record_count', 2));
        expect(
            (temporal['eligible_records'] as List)
                .map((row) => row['entry_id']),
            unorderedEquals(['late-one', 'late-two']));
      }),
    ).answer('2025年1月我为什么总是深夜 emo？');
    expect(scoped?.proposals, hasLength(2));
    expect(scoped?.answer, isNot(contains('可核对保存时间的日记太少')));
  });

  test('a new counterexample does not refresh the supporting profile window',
      () async {
    final earlier = entry('profile-support', DateTime(2025, 1, 10));
    final exception = entry('profile-exception', DateTime(2025, 5, 8),
        text: '今天陪家人出门，没有继续练车。');
    final support = await record(earlier, ThreadIncrement.newEvidence);
    final counter = await record(exception, ThreadIncrement.counterExample);
    final observation = ProfileObservation(
      text: '留出练车时间可能是一种想把事情继续下去的方式。',
      kind: ProfileObservationKind.stablePreference,
      sourceIds: [earlier.id, exception.id],
      from: earlier.date,
      through: exception.date,
      proposal: NarrativeProposal.create(
        scope: 'profile',
        hypothesis: '留出练车时间',
        claim: '留出练车时间可能是一种想把事情继续下去的方式。',
        question: '这个读法和你的经历接近吗？',
        threadIds: {id},
        sources: [support, counter],
        counterEvidenceIds: {counter.id},
      ),
    );
    final restored = ProfileObservation.fromJson(observation.toJson())!;
    expect(restored.lastSupportingDate, earlier.date);
    expect(restored.through, exception.date);
    AiUserProfileState on(DateTime day) => AiUserProfileState(
          profile: null,
          totalEntryCount: 2,
          sourceEntryCount: 2,
          changedEntryCount: 0,
          freshness: AiUserProfileFreshness.upToDate,
          evidenceAsOf: day,
        );
    expect(on(DateTime(2025, 5, 9)).needsRecentEvidence(restored), isFalse);
    expect(on(DateTime(2025, 5, 10)).needsRecentEvidence(restored), isTrue);
  });

  test('rejects unverifiable text and cannot publish a stale source revision',
      () async {
    final date = DateTime(2025, 1, 1);
    final old = entry('1', date);
    final evidence = await record(old, ThreadIncrement.newEvidence);
    expect(
        extractor.extract(old, [
          {
            'type': 'event',
            'name': name,
            'increment_type': 'new',
            'quote': '今天拿到驾照。',
            'context': '结束',
          }
        ], []),
        isEmpty);
    await diaries.saveEntry(entry('1', date,
        text: '下雨没有出门。', revision: date.add(const Duration(minutes: 1))));
    expect(
        await threads.replaceObservations(old, [
          ThreadObservation(id, type, name, evidence),
        ]),
        isFalse);
    expect(await threads.archive(asOf: date), isEmpty);
  });

  test('a personal intention follows only a later verified diary observation',
      () async {
    final now = DateTime.now();
    final later = now.add(const Duration(days: 2));
    final origin = entry('intent-origin', later, text: '今天我把那句话留到见面再问。');
    final revisit = DiaryEntry.fromJson({
      ...entry('intent-revisit', later, text: '见到她的时候，我把话说开了。').toJson(),
      'createdAt': now.subtract(const Duration(hours: 1)).toIso8601String(),
      'firstSavedAt': later.toIso8601String(),
    });
    final unrelated = entry('unrelated-later', later, text: '下午下雨了。');
    final second = entry('intent-second', later.add(const Duration(days: 1)),
        text: '又有机会把想问的话说出来。');
    final noChange = entry(
        'intent-no-change', later.subtract(const Duration(days: 1)),
        text: '这页只是提了一下先前的事。');
    await record(origin, ThreadIncrement.newEvidence);
    await record(revisit, ThreadIncrement.newEvidence);
    await diaries.saveEntry(unrelated);
    await record(second, ThreadIncrement.newEvidence);
    await record(noChange, ThreadIncrement.none);

    await threads.rememberIntent('proposal-intent', [id], '想等见了面再问',
        sourceEntryIds: {origin.id});
    await threads.rememberIntent('proposal-intent', [id], '想等见了面再问',
        sourceEntryIds: {origin.id});
    expect(await threads.priorIntentFor(origin), isNull);
    expect(await threads.priorIntentFor(unrelated), isNull);
    expect(await threads.priorIntentFor(noChange), isNull);
    expect(await threads.priorIntentFor(second), isNull);
    final intention = (await threads.priorIntentFor(revisit))!;
    expect(intention.text, '想等见了面再问');
    expect(intention.sourceEntryIds, {origin.id});
    expect(await threads.relatedIntents({id}, before: later), hasLength(1));

    final backdated = DiaryEntry.fromJson({
      ...revisit.toJson(),
      'id': 'backdated-match',
      'date': now.subtract(const Duration(days: 2)).toIso8601String(),
    });
    await record(backdated, ThreadIncrement.newEvidence);
    expect(await threads.priorIntentFor(backdated), isNull);

    final revised = entry(revisit.id, later,
        text: '我重新改写了内容。', revision: later.add(const Duration(minutes: 1)));
    await diaries.saveEntry(revised);
    expect(await threads.priorIntentFor(revised), isNull);
    expect(await threads.priorIntentFor(revisit), isNull);
    expect((await threads.priorIntentFor(second))?.id, intention.id);
  });

  test('a verdict on the same hypothesis pauses a saved intention recall',
      () async {
    final revisit = entry(
        'verdict-revisit', DateTime.now().add(const Duration(days: 2)),
        text: '练车回来，把想问的话留到下一次见面。');
    await threads.rememberIntent('daily-proposal', [id], '想当面问一句',
        hypothesisKey: '把想问的话留到见面');
    await record(revisit, ThreadIncrement.newEvidence);
    expect((await threads.priorIntentFor(revisit))?.text, '想当面问一句');

    Future<void> decide(ProposalVerdict verdict, String key,
        {String? note}) async {
      await threads.recordVerdict(
        proposalId: 'profile-proposal',
        threadIds: [id],
        proposition: '你有时会把想问的话留到见面。',
        verdict: verdict,
        hypothesisKey: key,
        note: note,
      );
    }

    await decide(ProposalVerdict.wrong, '这是另一条解释');
    expect(await threads.priorIntentFor(revisit), isNotNull);
    await decide(ProposalVerdict.wrong, '把想问的话留到见面');
    await decide(ProposalVerdict.supplement, '把想问的话留到见面', note: '只在一次对话中这样做。');
    expect(await threads.priorIntentFor(revisit), isNull);
    final saved =
        (await threads.relatedIntents({id}, before: revisit.date)).single;
    expect(saved.text, '想当面问一句');
    expect(saved.hypothesisKey, '把想问的话留到见面');

    await Future<void>.delayed(const Duration(milliseconds: 2));
    await decide(ProposalVerdict.correct, '把想问的话留到见面');
    expect((await threads.priorIntentFor(revisit))?.id, saved.id);
  });

  test('a corrected diary observation no longer triggers an intention recall',
      () async {
    final now = DateTime.now();
    final date = DateTime(now.year, now.month, now.day);
    final thread = ThreadObservation.idFor(type, '把话留到见面');
    await threads.rememberIntent('intent-correction', [thread], '想等见面再问');
    final revisit = DiaryEntry.fromJson({
      ...entry('revisit-corrected', date, text: '好像那天见面时问了她。').toJson(),
      'createdAt':
          DateTime.now().add(const Duration(minutes: 1)).toIso8601String(),
    });
    await diaries.saveEntry(revisit);
    final earlier = ThreadEvidence.anchor(
        revisit, revisit.content, ThreadIncrement.newEvidence, '见面', date);
    await threads.replaceObservations(revisit, [
      ThreadObservation(thread, type, '把话留到见面', earlier),
    ]);
    expect((await threads.priorIntentFor(revisit))?.text, '想等见面再问');

    final correction = entry(
        'revisit-correction', date.add(const Duration(hours: 1)),
        text: '后来我确认，那件事是在消息里问的。');
    await diaries.saveEntry(correction);
    await threads.replaceObservations(correction, [
      ThreadObservation(
          thread,
          type,
          '把话留到见面',
          ThreadEvidence.anchor(correction, correction.content,
              ThreadIncrement.counterExample, '更正沟通方式', correction.date),
          supersedesEvidenceId: earlier.id),
    ]);
    expect(await threads.priorIntentFor(revisit), isNull);
  });

  test('a rejected proposal remains rejected after wording changes', () async {
    final date = DateTime(2025, 1, 1);
    final evidence =
        await record(entry('1', date), ThreadIncrement.newEvidence);
    NarrativeProposal proposal(String claim,
            {String scope = 'profile', String? thread}) =>
        NarrativeProposal.create(
          scope: scope,
          hypothesis: '练习的压力',
          claim: claim,
          question: '你当时觉得这个读法贴近吗？',
          threadIds: {thread ?? id},
          sources: [evidence],
        );
    final initial = proposal('继续练习可能是想保持节奏。');
    await threads.recordVerdict(
        proposalId: initial.id,
        threadIds: initial.threadIds,
        proposition: initial.claim,
        hypothesisKey: initial.hypothesisKey,
        verdict: ProposalVerdict.wrong);
    await threads.recordVerdict(
        proposalId: initial.id,
        threadIds: initial.threadIds,
        proposition: initial.claim,
        hypothesisKey: initial.hypothesisKey,
        verdict: ProposalVerdict.supplement,
        note: '是想见到朋友。');
    final history = (await threads.archive(asOf: date)).single.verdicts;
    expect(history, hasLength(2));
    final elsewhere = proposal('可能是希望学习不中断。', scope: 'hollow');
    expect(elsewhere.id, isNot(initial.id));
    expect(elsewhere.respecting(history), isNull);
    expect(
        proposal('另一个场景里的练习压力。', thread: 'another-topic').respecting(history),
        isNotNull);
    final overstated = NarrativeVerdict('new-verdict', elsewhere.id, [id],
        elsewhere.claim, ProposalVerdict.overstated, DateTime(2100),
        note: '只有朋友一起练的时候。', hypothesisKey: elsewhere.hypothesisKey);
    final updated = [...history, overstated];
    expect(initial.respecting(updated), isNull);
    expect(
        proposal('你上次说这条说重了：${elsewhere.claim}').respecting(updated), isNull);
    final refined = proposal('朋友一起练的时候，保持节奏对你才有意义。').respecting(updated)!;
    final restored = NarrativeProposal.tryFromJson(refined.toJson())!;
    expect(restored.priorVerdicts.map((item) => item.note),
        ['只有朋友一起练的时候。', '是想见到朋友。']);
  });
}

class _DayNarrativeClient extends AiClientService {
  const _DayNarrativeClient(
      {this.legacy = false, this.repeatTitle = false, this.inspectPrompt});
  final bool legacy, repeatTitle;
  final void Function(String)? inspectPrompt;

  @override
  Future<String> completeJson(
      {required String systemPrompt,
      required String userPrompt,
      required int maxTokens,
      String? idempotencyKey,
      bool retryTransientFailures = true,
      bool requireJsonResponse = true}) async {
    inspectPrompt?.call(userPrompt);
    return jsonEncode({
      'day_summary': {
        'title': '先把话留在纸上',
        'narrative':
            '${repeatTitle ? '## 先把话留在纸上。' : ''}你先在纸上写下消息。后来见了面，开头却还是那句吃过饭没有。',
        'anchor': '我把消息写在纸上',
        if (!legacy) ...{
          'hypothesis_key': '写下后给开口留余地',
          'candidate_meaning_chain': '先写下来，可能让见面时仍有余地决定要不要说。',
          'verdict_question': '先写在纸上，对你当时有这个意思吗？',
        },
      },
      'thread_increments': [
        {
          'type': 'pattern',
          'name': '先写下再开口',
          'increment_type': 'new',
          'quote': '我把消息写在纸上',
          'context': '见面以前先写下那句话',
        }
      ],
      'reflection': '你在纸上先记下了消息。',
    });
  }
}

class _PeriodNarrativeClient extends AiClientService {
  const _PeriodNarrativeClient(
      {this.omitEarlierQuote = false,
      this.ignoreRecentOriginal = false,
      this.useContextOption = false,
      this.inspect,
      this.endedThread,
      this.endingDirection = 'ended'});
  final bool omitEarlierQuote, ignoreRecentOriginal;
  final bool useContextOption;
  final void Function(Map)? inspect;
  final String? endedThread;
  final String endingDirection;

  @override
  Future<String> completeJson({
    required String systemPrompt,
    required String userPrompt,
    required int maxTokens,
    String? idempotencyKey,
    bool retryTransientFailures = true,
    bool requireJsonResponse = true,
  }) async {
    final request = jsonDecode(userPrompt) as Map;
    inspect?.call(request);
    final evidence = (request['source_catalog'] as List).cast<Map>();
    final sparse =
        (request['sparse_period_originals'] as List?)?.single as Map?;
    final current = sparse ??
        evidence.firstWhere((item) => item['entry_id'] == 'dense-one');
    final earlier = evidence
        .where((item) =>
            (item['date'] as String)
                .compareTo((request['period'] as List).first) <
            0)
        .toList();
    final mainThread = (earlier.first['threads'] as List).first;
    final reference = evidence
        .where((item) =>
            item['entry_id'] == current['entry_id'] &&
            (item['threads'] as List).contains(mainThread))
        .firstOrNull;
    final contextQuotes = [
      ...earlier.take(omitEarlierQuote ? 1 : 2),
      if (request['recent_period_originals'] case final List recent
          when !omitEarlierQuote && !ignoreRecentOriginal)
        ...recent.cast<Map>().take(1),
    ];
    final option = useContextOption
        ? (request['month_context_source_options'] as Map).entries.first
        : null;
    final contextText = option == null
        ? '本月写下「${current['quote']}」。把它放回前期的短记录里，'
            '${contextQuotes.map((item) => '「${item['quote']}」').join('和')}，可以比较记录的长短与具体程度。'
        : '本月写下「{{本月原文}}」。与前期的「{{前期原文1}}」和「{{前期原文2}}」并排看，可以比较记录的长短与具体程度。';
    return jsonEncode({
      'stories': [
        for (final (index, item) in earlier.indexed)
          {
            'hypothesis_key': '练习处境$index',
            'text': (item['threads'] as List).contains(endedThread)
                ? '这条线索由你标记为结束。'
                : sparse == null && omitEarlierQuote && index == 0
                    ? '这个月对照前期日记，可以比较开始练习前的动作。'
                    : reference == null
                        ? '先前写下「${item['quote']}」，这条线索本月安静下来。'
                        : '和先前写下的「${item['quote']}」相比，这一次先把镜子调好。',
            'tension': '先准备一个能核对的动作，可能让开始更稳，也可能让你把注意力留在准备上。',
            'direction': (item['threads'] as List).contains(endedThread)
                ? endingDirection
                : reference == null
                    ? 'dormant'
                    : 'turning',
            'evidence_level': 'inferred',
            'evidence_ids': [
              if (reference != null) reference['evidence_id'],
              item['evidence_id']
            ],
            'thread_ids': item['threads'],
            if (sparse == null)
              'historical_quotes': [
                {'evidence_id': item['evidence_id'], 'quote': item['quote']},
              ],
            'verdict_question': '当时先调镜子对你有这个意义吗？',
          },
      ],
      'closing_question': '这次开始练习前，你留意到了什么不同？',
      'previous_lines': [
        if ((request['previous_quote_catalog'] as Map).containsKey('M1')) 'M1',
      ],
      if (sparse != null)
        'month_context': {
          'current_entry_id': current['entry_id'],
          'current_quote': current['quote'],
          'text': contextText,
          if (option != null) 'source_option': option.key,
          if (option == null)
            'thread_ids': contextQuotes
                .expand(
                    (item) => (item['threads'] as List? ?? []).cast<String>())
                .toSet()
                .toList(),
          if (option == null)
            'earlier_quotes': [
              for (final item in contextQuotes)
                {'evidence_id': item['evidence_id'], 'quote': item['quote']}
            ],
          'verdict_question': '这样并排看，是否贴近你当时的记录方式？',
        },
    });
  }
}

class _AnnualNarrativeClient extends AiClientService {
  const _AnnualNarrativeClient({this.invalid, this.inspectPrompt});
  final String? invalid;
  final void Function(Map request)? inspectPrompt;

  @override
  Future<String> completeJson({
    required String systemPrompt,
    required String userPrompt,
    required int maxTokens,
    String? idempotencyKey,
    bool retryTransientFailures = true,
    bool requireJsonResponse = true,
  }) async {
    final request = jsonDecode(userPrompt) as Map;
    inspectPrompt?.call(request);
    final evidence = (request['source_catalog'] as List).cast<Map>();
    Map forEntry(String id) =>
        evidence.singleWhere((item) => item['entry_id'] == id);
    final before = forEntry('old-driving');
    final raw = (request['annual_period_originals'] as List?)?.first as Map?;
    final after = forEntry(raw == null ? 'new-driving' : 'later-old-driving');
    final portfolio = forEntry('old-portfolio');
    final priorThreads = request['previous_thread_texts'] as Map;
    expect(priorThreads[portfolio['threads'].single], ['作品集第三页还要重写。']);
    expect(priorThreads[before['threads'].single], ['驾照考试还没有完成。']);
    Map<String, Object?> story(String key, String text, String direction,
            Map source, List<Map> references) =>
        {
          'hypothesis_key': key,
          'text': text,
          'direction': direction,
          'tension': '先抓住可确认的部分，剩下的取舍还有待你命名。',
          'evidence_level': 'inferred',
          'thread_ids': source['threads'],
          'evidence_ids':
              references.map((item) => item['evidence_id']).toList(),
          'verdict_question': '这个变化和你的感受对得上吗？',
        };
    final drivingResolved =
        invalid == 'claims_completion' || invalid == 'cites_completion';
    final continuity = drivingResolved ? after : portfolio;
    if (invalid == 'choice_only') {
      final options = request['story_source_options'] as Map;
      String option(String prefix, Map source) => options.entries
          .firstWhere((row) =>
              row.key.toString().startsWith(prefix) &&
              (row.value['thread_ids'] as List)
                  .contains(source['threads'].single))
          .key;
      Map selectedStory(String key, String prose, String ref) =>
          story(key, prose, 'dormant', before, [])
            ..remove('direction')
            ..remove('thread_ids')
            ..remove('evidence_ids')
            ..['source_option'] = ref;
      final prior = (request['continuation_source_options'] as Map)
          .entries
          .firstWhere((row) => row.value['previous_words'] == '作品集第三页还要重写。');
      return jsonEncode({
        'stories': [
          selectedStory('学车', '今年的片段与去年的驾校记录写的是不同的事。', option('K', before)),
          selectedStory('作品集', '这一年的记录少了作品集第三页的后续。', option('S', portfolio)),
        ],
        'main_melody': '学车',
        'closing_question': '这一年你留下的哪个问题还想再打开？',
        'previous_year_threads': [
          {'source_option': prior.key, 'note': '这次记录没有接着写这件事。'},
        ],
      });
    }
    return jsonEncode({
      'stories': [
        story('旧作品', '这一年少了作品集第三页的后续。', 'dormant', portfolio, [portfolio]),
        if (raw == null)
          story('学车方向', '从找停车线到出发前先调镜子，练习多了一点准备。', 'turning', after,
              [if (invalid != 'one_period') before, after])
        else
          story(
              '记录方式',
              invalid == 'omit_current_quote'
                  ? '去年的驾校场景没有在今年的记录里出现。'
                  : '去年的日记有停车线和后视镜，今年只留下「{{本年原文}}」。',
              'dormant',
              after,
              [before, after, raw]),
      ],
      'main_melody': raw == null ? '学车方向' : '记录方式',
      'closing_question': '这一年你留下的哪个问题还想再打开？',
      'previous_year_threads': [
        if (invalid != 'omit_after_dispute')
          {
            'thread_id': continuity['threads'].single,
            'prior_unresolved': invalid == 'invented_quote'
                ? '去年做完了整份作品集。'
                : drivingResolved || invalid == 'wrong_thread_quote'
                    ? '驾照考试还没有完成。'
                    : 'A1',
            'fate': invalid == 'closed_without_record' || drivingResolved
                ? 'resolved'
                : 'silent',
            'note': '试着把没写到和已解决分开。',
            if (invalid == 'cites_completion')
              'completion_quote': after['quote'],
            'evidence_ids': [continuity['evidence_id']],
          },
      ],
    });
  }
}

class _NarrativeClient extends AiClientService {
  const _NarrativeClient(
      {this.reject = false,
      this.checkPriorVerdicts = false,
      this.invalidGate = false,
      this.withoutCounter = false,
      this.oneSupport = false,
      this.reviewCounterQuote,
      this.invalidCounter = false,
      this.checkRecordingTimes = false,
      this.beforeReview,
      this.inspectDraft});
  final bool reject;
  final bool checkPriorVerdicts;
  final bool invalidGate, invalidCounter;
  final String? reviewCounterQuote;
  final bool checkRecordingTimes;
  final Future<void> Function()? beforeReview;
  final void Function(Map)? inspectDraft;
  final bool withoutCounter, oneSupport;

  @override
  Future<String> completeJson({
    required String systemPrompt,
    required String userPrompt,
    required int maxTokens,
    String? idempotencyKey,
    bool retryTransientFailures = true,
    bool requireJsonResponse = true,
  }) async {
    final request = jsonDecode(userPrompt) as Map;
    if (request['readings'] case final List readings) {
      await beforeReview?.call();
      if (checkRecordingTimes) {
        expect((request['temporal'] as Map)['eligible_record_count'], 2);
      }
      if (invalidGate)
        return jsonEncode({
          'accepted': ['unknown-id']
        });
      if (withoutCounter) {
        expect(readings.first['counter_search'], 'not_found');
        expect(readings.first['possible_counterexamples'], isA<List>());
      }
      if (checkPriorVerdicts) {
        final reviewed =
            (readings.first['prior_verdicts'] as List).single as Map;
        expect(reviewed['target_proposal_id'], 'profile-old-name');
        expect(reviewed['verdict'], 'wrong');
        expect(reviewed['hypothesis_key'], '忙完以后会难过');
      }
      final candidates = readings.first['possible_counterexamples'];
      return jsonEncode({
        'accepted': reject
            ? []
            : readings
                .skip(checkPriorVerdicts ? 1 : 0)
                .map((item) => item['id'])
                .toList(),
        if (reviewCounterQuote != null)
          'counter_matches': [
            {
              'id': readings.first['id'],
              'evidence_ids': [
                if (invalidCounter)
                  'invented-counter-id'
                else
                  (candidates as List).singleWhere((item) =>
                      item['quote'] == reviewCounterQuote)['evidence_id'],
              ],
            },
          ],
      });
    }
    inspectDraft?.call(request);
    final evidence = (request['evidence'] as List).cast<Map>();
    if (checkRecordingTimes) {
      final temporal =
          (request['evidence_dimensions'] as Map)['temporal'] as Map;
      expect(temporal['eligible_record_count'], 2);
      expect(temporal['unknown_or_noncontemporaneous_count'], 2);
      expect(temporal['comparison_ready'], isFalse);
      expect(temporal['after_23'], containsPair('record_count', 1));
      expect(temporal['before_23'], containsPair('record_count', 1));
      final records = {
        for (final item in temporal['eligible_records'] as List)
          item['entry_id']: item,
      };
      expect(records.keys, unorderedEquals(['late-one', 'late-two']));
      expect(records['late-one']['emotion_word_hits'], 1);
      expect(records['late-two']['after_23'], isFalse);
    }
    if (reviewCounterQuote != null) {
      expect(
          evidence.any((item) => item['quote'] == reviewCounterQuote), isFalse);
    }
    final first =
        evidence.singleWhere((item) => item['entry_id'] == 'late-one');
    final second =
        evidence.singleWhere((item) => item['entry_id'] == 'late-two');
    return jsonEncode({
      'readings': [
        for (final (key, claim) in [
          ('忙完后的落差', '忙完坐在楼下时的难过，可能和刚从一天的忙碌里停下来有关。'),
          ('深夜安排', '忙完之后和看书之后写下的心情不同，可能和晚上的安排有关。'),
        ])
          {
            'hypothesis_key': key,
            'claim': claim,
            'thread_ids': first['threads'],
            'support_refs': [
              first['evidence_id'],
              if (withoutCounter && !oneSupport) second['evidence_id']
            ],
            'counter_refs': [if (!withoutCounter) second['evidence_id']],
            if (withoutCounter) 'counter_search': 'not_found',
            'verdict_question': '这和你当时的感觉相近吗？',
          },
      ],
      'externalizing_question': '深夜是哪一种时刻让你想起这个问题？',
    });
  }
}
