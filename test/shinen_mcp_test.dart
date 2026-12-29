import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/data/models/ai_analysis_job.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/models/period_summary.dart';
import 'package:trace_stone/data/models/narrative_thread.dart';
import 'package:trace_stone/data/repositories/period_summary_repository.dart';
import 'package:trace_stone/data/repositories/ai_analysis_queue_bus.dart';
import 'package:trace_stone/data/repositories/ai_analysis_queue_repository.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/data/repositories/memory_repository.dart';
import 'package:trace_stone/data/services/shinen_mcp_bridge.dart';
import 'package:trace_stone/features/settings/presentation/shinen_mcp_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('get_state reports a stable UTC launch time to read-only clients', () async {
    const reader = ShinenMcpTools(writable: false);
    AppRuntimeInfo.markStarted();
    final first = (await reader.call('get_state', {}))['structuredContent'] as Map;
    expect(DateTime.parse(first['appStartedAt'] as String).isUtc, isTrue);
    AppRuntimeInfo.markStarted();
    expect((await reader.call('get_state', {}))['structuredContent'], first);
    expect(first.keys, unorderedEquals(['appStartedAt', 'builtAt', 'buildId']));
  });

  test('AI session inspection reveals no credentials and does not refresh', () async {
    const reader = ShinenMcpTools(writable:false);
    Future<Object?> inspect() async =>
        (await reader.call('ai_session_status', {}))['structuredContent'];
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    expect(await inspect(), {'backend':'official','session':'missing','can_refresh':false,'account_endpoint':'default_local'});
    SharedPreferences.setMockInitialValues({'app.backend.baseUrl':'https://private.example.test/secret?key=private','app.auth.session':jsonEncode({
      'token':'private','userId':1,'mobile':'personal','appId':'1003','refreshToken':'refresh',
    })});
    expect(await inspect(), {'backend':'official','session':'valid','can_refresh':true,'account_endpoint':'custom_other'});
    for (final sample in {
      'http://127.0.0.1:9000': 'custom_loopback',
      'http://[::1]:9000': 'custom_loopback',
      'https://127.example.test': 'custom_other',
      'missing-scheme': 'invalid',
    }.entries) {
      SharedPreferences.setMockInitialValues({'app.backend.baseUrl': sample.key});
      expect((await inspect() as Map)['account_endpoint'], sample.value);
    }
    SharedPreferences.setMockInitialValues({'ai.useOfficial':false,'ai.apiKey':'private'});
    expect(await inspect(), {'backend':'custom','session':'not_required'});
  });

  test('MCP distinguishes a finished queue job from failed AI and does not retry on read', () async {
    SharedPreferences.setMockInitialValues({});
    const reader=ShinenMcpTools(writable:false);
    const queue=AiAnalysisQueueRepository();
    const id='year:2025';
    final now=DateTime.now();
    await queue.saveJob(AiAnalysisJob(id:id,entryId:id,pipelineVersion:1,
      type:AiAnalysisJobType.yearSummary,state:AiAnalysisJobState.completed,
      currentStage:AiAnalysisStage.completed,createdAt:now,updatedAt:now,
      stageLogs:[AiAnalysisStageLog(stage:AiAnalysisStage.completed,startedAt:now,
        message:'快速整理',outputSummary:'generator=local-fallback-v2')]));
    await const PeriodSummaryRepository().saveStatus(PeriodSummaryStatus(id:id,
      state:PeriodSummaryState.failed,updatedAt:now,message:'AI 服务器异常（HTTP 500）'));
    Future<Map> query(String name,[Map<String,dynamic> args=const {}]) async =>
        (await reader.call(name,args))['structuredContent'] as Map;
    expect((await query('queue_status'))['generationFailedIds'],[id]);
    final report=await query('queue_diagnostics');
    final item=report['items'].single;
    expect(item['outcome'],'generation_failed');
    expect(item['state'],'completed');
    expect(item['fallback'],true);
    expect(item['httpStatus'],500);
    expect(item['recovery']['arguments'],{'kind':'year','target':'2025'});
    expect((await query('queue_list'))['items'].single['diagnosis']['category'],'server');
    for(final name in ['queue_get','queue_wait']){
      expect((await query(name,{'id':id}))['diagnosis']['nextStep'],'wait_then_retry');
    }
    expect((await const ShinenMcpTools(writable:true).call('queue_retry',{'id':id}))['isError'],true);
    expect((await queue.getJob(id))!.state,AiAnalysisJobState.completed);
    expect((await query('queue_diagnostics',{'batch_id':'other'}))['total'],0);
  });

  test('MCP appends a relationship from verified crossings with dated citations', () async {
    SharedPreferences.setMockInitialValues({});
    const repo = PeriodSummaryRepository();
    const writer = ShinenMcpTools(writable: true);
    final evidence = <ThreadEvidence>[];
    for (final month in [1, 9]) {
      final date = DateTime(2025, month, 1);
      final entry = DiaryEntry(id: 'id$month', date: date, createdAt: date,
          updatedAt: date, content: '一起散步。', location: '', weather: '', temperature: null);
      await const DiaryRepository().saveEntry(entry);
      evidence.add(ThreadEvidence.anchor(entry, entry.content, ThreadIncrement.newEvidence, '', date));
    }
    await repo.saveSummary(PeriodSummary.fromJson({
      'id': 'year:2025', 'type': 'year', 'brief': 'first',
      'coveredEntryIds': ['id1','id9'],
      'thread_crossings': [PeriodThreadCrossing(['walking','friend'],
          {'t':evidence,'friend':evidence}, subjectThreadIds: const [['t'],['friend']]).toJson()],
      'passages': [
        {'text': 'first', 'entryIds': ['id1'], 'proposal': {
          'proposal_id':'p','thread_ids':['t'],'claim':'first','evidence':[evidence.first.toJson()],
        }},
      ],
    }));
    final result = await writer.call('analysis_edit_passage', {
      'kind':'year','target':'2025','proposal_id':'p','expected_text':'first',
      'text':'两次散步','question':'你还记得哪次散步？','append_thread':'friend',
      'citations':[for (final e in evidence) {'entry_id':e.entryId,'quote':e.quote}],
    });
    expect(result['isError'], isNot(true), reason: result.toString());
    final summary = (await repo.getSummary('year:2025'))!;
    expect(summary.brief, 'first\n\n两次散步');
    expect(summary.passages.last.localBoundary, contains('2 篇'));
    expect(summary.passages.last.proposal!.sources.last.role, EvidenceRole.historicalComparison);
    expect(summary.passageSourceVersions, hasLength(2));
  });

  test('MCP passage edit notifies the reader and guards against stale edits', () async {
    SharedPreferences.setMockInitialValues({});
    const repo = PeriodSummaryRepository();
    const writer = ShinenMcpTools(writable: true);
    const reader = ShinenMcpTools(writable: false);
    await repo.saveSummary(PeriodSummary.fromJson({
      'id': 'year:2025', 'type': 'year', 'brief': 'first\n\nold',
      'passages': [
        {'text': 'first', 'entryIds': ['a']},
        {'text': 'old', 'entryIds': ['b'], 'proposal': {
          'proposal_id': 'p', 'thread_ids': ['t'], 'claim': 'old', 'evidence': [],
        }},
      ],
    }));
    const edit = 'analysis_edit_passage';
    final args = {'kind': 'year', 'target': '2025', 'proposal_id': 'p',
      'expected_text': 'old', 'text': 'corrected'};
    final before = AiAnalysisQueueBus.version.value;
    expect((await reader.call(edit, args))['isError'], true);
    final result = await writer.call(edit, args);
    expect(result['isError'], isNot(true), reason: result.toString());
    expect((await writer.call(edit, args))['isError'], true);
    expect(AiAnalysisQueueBus.version.value, before + 1);
    final saved = (await repo.getSummary('year:2025'))!;
    expect(saved.brief, 'first\n\ncorrected');
    expect(saved.passages.map((p) => p.text), ['first', 'corrected']);
    expect(saved.passages.last.proposal!.claim, 'corrected');
    expect(saved.passages.last.entryIds, ['b']);
    final updated = await writer.call(edit, {
      ...args, 'expected_text': 'corrected', 'direction': 'transformed',
      'question': 'What changed?',
    });
    expect(updated['isError'], isNot(true));
    expect((await repo.getSummary('year:2025'))!.passages.last.direction, 'transformed');
    final json = (await repo.getSummary('year:2025'))!.toJson();
    expect(json['silences'], isEmpty);
    expect(json['previous_year_threads'], isEmpty);
    expect((await writer.call(edit, {
      ...args, 'expected_text': 'corrected',
      'citations': [{'entry_id':'missing', 'quote':'invented'}],
    }))['isError'], true);
  });

  test('MCP exposes ignored diary state across diary, analysis and queue reads', () async {
    SharedPreferences.setMockInitialValues({'ai.analysis.jobs.paused': true});
    const writer = ShinenMcpTools(writable: true);
    const reader = ShinenMcpTools(writable: false);
    const diaries = DiaryRepository();
    const queue = AiAnalysisQueueRepository();
    final date = DateTime(2026, 12, 2);
    final entry = DiaryEntry(id: 'numeric-entry', date: date, createdAt: date,
        updatedAt: date, content: '123456', location: '', weather: '', temperature: null);
    await diaries.saveEntry(entry);
    final job = await queue.enqueueEntry(entry);
    await queue.saveJob(job.copyWith(state: AiAnalysisJobState.failed));
    Future<Map> read(String tool, Map<String, dynamic> args) async =>
        (await reader.call(tool, args))['structuredContent'] as Map;

    expect((await writer.call('queue_ignore_diary', {'id': entry.id}))['isError'], isNot(true));
    expect((await read('diary_get', {'id': entry.id, 'include_analysis': false}))['analysisIgnored'], true);
    final page = await read('diary_list', {'include_metadata': false, 'analysis_ignored': true});
    expect((page['items'] as List).single['analysisQueueState'], 'ignored');
    expect((await read('diary_search', {'query': '123456'}))['items'].single['analysisIgnored'], true);
    final period = await read('analysis_get', {'kind': 'month', 'target': '2026-12'});
    expect(period['ignoredDiaries'].single['id'], entry.id);
    final listed = await read('queue_list', {'state': 'ignored'});
    expect(listed['items'].single['ignored'], true);
    expect(listed['counts']['ignored'], 1);
    expect((await read('queue_wait', {'id': entry.id, 'timeout_seconds': 0}))['outcome'], 'ignored');
    final batch = (await writer.call('analysis_refresh_batch', {'day_ids': [entry.id]}))['structuredContent'] as Map;
    expect(batch['jobs'].single['ignored'], true);
    expect(await queue.isPaused(), true);
  });

  test('month refresh keeps a correction scoped to its selected month', () async {
    SharedPreferences.setMockInitialValues({'ai.analysis.jobs.paused': true});
    const writer = ShinenMcpTools(writable: true);
    await writer.call('diary_create', {
      'date': '2025-12-14',
      'content': '我当时没说话。回家才想到可以问一句。',
      'operation_id': 'month-correction-entry',
    });
    final response = await writer.call('analysis_refresh', {
      'kind': 'month',
      'target': '2025-12',
      'correction': '核对账目和考虑怎么开口是两件事。',
    });
    expect(response['isError'], isNot(true));
    expect((await const MemoryRepository().getUserCorrection('period:month:2025-12'))?.summary,
        '核对账目和考虑怎么开口是两件事。');
    expect(await const MemoryRepository().getUserCorrection('period:month:2025-11'), isNull);
  });

  test(
      'MCP pages diary metadata and queues explicit refreshes without unpausing',
      () async {
    SharedPreferences.setMockInitialValues({'ai.analysis.jobs.paused': true});
    const reader = ShinenMcpTools(writable: false);
    const writer = ShinenMcpTools(writable: true);
    Map result(Map response) => response['structuredContent'] as Map;
    for (final (id, date) in [
      ('first-diary', '2025-11-01'),
      ('next-diary', '2025-12-01')
    ]) {
      await writer.call('diary_create', {
        'date': date,
        'title': id,
        'content': 'private body',
        'operation_id': id,
      });
    }
    final first = result(await reader.call('diary_list', {'limit': 1}));
    final pageItem = (first['items'] as List).single as Map;
    expect(pageItem['title'], 'next-diary');
    expect(pageItem.containsKey('content'), false);
    expect(first['total'], 2);
    expect(first['nextOffset'], 1);
    final next = result(await reader.call('diary_list', {
      'limit': 1,
      'offset': first['nextOffset'],
      'include_metadata': false,
    }));
    expect((next['items'] as List).single['date'], '2025-11-01');
    expect(next['nextOffset'], isNull);
    final id = pageItem['id'];
    final scoped = result(await reader.call('diary_list', {
      'from': '2025-12-01',
      'through': '2025-12-01',
    }));
    expect((scoped['items'] as List).single['id'], id);
    final full = result(await reader.call('diary_get', {'id': id}));
    expect(full['entry']['content'], 'private body');
    expect(full['analysis'], contains('summary'));
    expect(
        result(await reader
            .call('diary_get', {'id': id, 'include_analysis': false})),
        isNot(contains('analysis')));

    final args = {
      'day_ids': [id, id],
      'months': ['2025-12'],
      'years': ['2025'],
      'profile': true,
      'start': true
    };
    expect(
        (await reader.call('analysis_refresh_batch', args))['isError'], true);
    expect(
        (await writer.call('analysis_refresh_batch', {
          ...args,
          'months': ['2025-10']
        }))['isError'],
        true);
    expect(await const AiAnalysisQueueRepository().listJobs(), isEmpty);
    final batch = result(await writer.call('analysis_refresh_batch', args));
    expect(batch['pauseState'], 'manual');
    expect(batch['startRequested'], false);
    expect((batch['jobs'] as List).map((job) => job['type']), [
      'diary',
      'monthSummary',
      'yearSummary',
      'userProfile',
    ]);
    expect(
        result(await reader.call('queue_status', {}))['pauseState'], 'manual');
    final details = result(await reader
        .call('queue_get', {'id': 'year:2025', 'include_dependencies': true}));
    expect(details['job']['batchId'], batch['batchId']);
    expect(details['dependencyReason'], isNotEmpty);
    final beforeClear = await const AiAnalysisQueueRepository().listJobs();
    final clear = {'kinds': ['month'], 'confirm': true};
    expect((await reader.call('analysis_clear', clear))['isError'], true);
    expect((await writer.call('analysis_clear', {...clear, 'confirm': false}))['isError'], true);
    expect((await writer.call('analysis_clear', {...clear, 'kinds': ['day', 'diaries']}))['isError'], true);
    expect(result(await writer.call('analysis_clear', clear))['cleared'], ['month']);
    final remaining = await const AiAnalysisQueueRepository().listJobs();
    expect(remaining.map((job) => job.id), unorderedEquals(beforeClear
        .where((job) => job.type.name != 'monthSummary').map((job) => job.id)));
    expect(result(await reader.call('diary_get', {'id': id}))['entry']['content'], 'private body');
    expect(result(await reader.call('queue_status', {}))['pauseState'], 'manual');
  });

  test('MCP sample runs in isolation and publishes a receipt', () async {
    SharedPreferences.setMockInitialValues({});
    const reader = ShinenMcpTools(writable: false);
    const writer = ShinenMcpTools(writable: true);
    final date = DateTime(2026, 12, 2);
    await const DiaryRepository().saveEntry(DiaryEntry(
      id: 'isolated-month-diary',
      date: date,
      createdAt: date,
      updatedAt: date,
      content: '下班时我和林岚绕过了熟悉的公交站，步行回家。',
      location: '',
      weather: '',
      temperature: null,
    ));
    const target = {'kind': 'month', 'target': '2026-12'};
    final before = await reader.call('analysis_get', target);
    final start = {
      ...target,
      'simulate_outage': true,
      'reference_memories': [
        {
          'entry_id': 'isolated-month-diary',
          'version': date.microsecondsSinceEpoch,
          'people': ['林岚']
        },
        {
          'entry_id': 'stale-diary',
          'version': 1,
          'people': ['虚构名字']
        },
      ],
    };
    expect(
        (await reader.call('narrative_sample_start', start))['isError'], true);
    final accepted = await writer.call('narrative_sample_start', start);
    Future<Map> waitForSample(String id) async {
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      Map result;
      do {
        final response = await reader.call('narrative_sample_get', {'id': id});
        result = response['structuredContent'] as Map;
        if (result['state'] != 'running') break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      } while (DateTime.now().isBefore(deadline));
      return result;
    }

    final id = (accepted['structuredContent'] as Map)['run_id'] as String;
    final result = await waitForSample(id);
    expect(result['state'], 'completed', reason: result['error']?.toString());
    final receipt = result['receipt'] as Map;
    expect(
        (receipt['month'] as Map)['generator'], startsWith('local-fallback'));
    expect(receipt['entry_count'], 1);
    expect(result['source_counts']['reference_revisions_verified'], 1);
    expect(result['source_counts']['threads'], 1);
    final continued = await writer.call('narrative_sample_start', {
      ...target,
      'continue_from': id,
      'simulate_outage': true,
    });
    final second = await waitForSample(
        (continued['structuredContent'] as Map)['run_id'] as String);
    expect(second['source_counts']['threads'], 1);
    expect((second['receipt'] as Map)['corpus_revision'],
        receipt['corpus_revision']);
    const verdict = {
      'kind': 'verdict',
      'target': 'missing-proposal',
      'verdict_note': '我当时只是在确认时间。',
    };
    expect((await writer.call('narrative_sample_start', verdict))['isError'],
        true);
    final verdictAttempt = await writer.call('narrative_sample_start', {
      ...verdict,
      'continue_from': second['run_id'],
    });
    final verdictResult = await waitForSample(
      (verdictAttempt['structuredContent'] as Map)['run_id'] as String,
    );
    expect(verdictResult['state'], 'failed');
    expect(verdictResult['error'], contains('抽样副本里没有这条画像提案'));
    const comparison = {
      'kind': 'profile', 'target': 'compare-pairs', 'simulate_outage': true,
    };
    expect((await writer.call('narrative_sample_start', comparison))['isError'], true);
    final probe = await writer.call('narrative_sample_start', {
      ...comparison, 'include_model_response': true,
    });
    final trial = await waitForSample(
        (probe['structuredContent'] as Map)['run_id'] as String);
    expect(trial['target'], 'compare-pairs');
    final liveThreads = await reader.call('threads_list', {});
    expect((liveThreads['structuredContent'] as Map)['items'], isEmpty);
    expect(await reader.call('analysis_get', target), before);
    expect(await const AiAnalysisQueueRepository().listJobs(), isEmpty);
  });

  testWidgets('a stalled queue status response keeps polling without stacking reads',
      (tester) async {
    SharedPreferences.setMockInitialValues({'settings.developerMode': true});
    FlutterSecureStorage.setMockInitialValues({});
    final bridge = ShinenMcpBridge.instance;
    bridge.canAccess = () => true;
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(navigatorKey:navigator, home:const SizedBox()));
    final hold = Completer<http.Response>();
    final polls = <Completer<http.Response>>[];
    final replies = <String,Map>{};
    final client = MockClient((request) async {
      if (request.url.path == '/bridge/poll') {
        final next = Completer<http.Response>();
        polls.add(next);
        return next.future;
      }
      if (request.url.path == '/bridge/finish') {
        final body = jsonDecode(request.body) as Map;
        replies[body['id'] as String] = body['result'] as Map;
        if (body['id'] == 'first') return hold.future;
      }
      return http.Response('{}',200);
    });
    Future<void> send(String id, String name) async {
      polls.last.complete(http.Response(jsonEncode({
        'id':id,'name':name,'arguments':{},
      }),200));
      await tester.pump();
    }
    await http.runWithClient(() async {
      try {
        await bridge.connect(port:8765,token:'test-pair',writable:false,
            navigator:navigator.currentState!);
        await tester.pump();
        await send('first','queue_status');
        expect(replies['first']?['structuredContent'],isA<Map>());
        expect(polls,hasLength(2));
        await send('second','queue_status');
        expect(replies['second']?['isError'],true);
        await send('state','get_state');
        expect(replies['state']?['structuredContent'],isA<Map>());
        hold.complete(http.Response('{}',200));
        await tester.pump();
        await send('next','queue_status');
        expect(replies['next']?['structuredContent'],isA<Map>());
      } finally {
        await bridge.disconnect();
        bridge.canAccess=null;
        if (!hold.isCompleted) hold.complete(http.Response('{}',200));
        for (final poll in polls) {
          if (!poll.isCompleted) poll.complete(http.Response('{}',200));
        }
        await tester.pump();
      }
    },()=>client);
  });

  testWidgets('MCP reconnect backs off, retries hourly, and resets on success',
      (tester) async {
    SharedPreferences.setMockInitialValues({'settings.developerMode': true});
    FlutterSecureStorage.setMockInitialValues({});
    final bridge = ShinenMcpBridge.instance;
    bridge.canAccess = () => true;
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigator,
      home: const SizedBox(),
    ));
    var available = false;
    var attempts = 0;
    Completer<http.Response>? poll;
    final client = MockClient((request) async {
      if (request.url.path != '/bridge/poll') return http.Response('{}', 200);
      attempts++;
      if (!available) return http.Response('{}', 503);
      final body = jsonDecode(request.body) as Map;
      if (body['wait'] != true) return http.Response('{}', 200);
      final pending = poll = Completer<http.Response>();
      return pending.future;
    });
    await http.runWithClient(() async {
      try {
        await bridge.connect(
            port: 8765,
            token: 'test-pair',
            writable: false,
            navigator: navigator.currentState!);
        await tester.pump();
        expect(attempts, 1);
        const delays = [1, 5, 30, 180, 900, 3600, 3600];
        for (var index = 0; index < delays.length; index++) {
          await tester.pump(Duration(milliseconds: delays[index] * 1000 - 1));
          expect(attempts, index + 1);
          await tester.pump(const Duration(milliseconds: 1));
          expect(attempts, index + 2);
        }
        available = true;
        expect(bridge.canReconnectNow, true);
        // Returning to an unlocked app bypasses even the hourly retry delay.
        await bridge.restore(navigator.currentState);
        await tester.pump();
        expect(bridge.value, '已连接 · 只读');

        final stalled = poll!;
        final beforeTimeout = attempts;
        await tester.pump(const Duration(seconds: 21));
        await tester.pump();
        expect(attempts, beforeTimeout + 2);
        expect(bridge.canReconnectNow, false);
        stalled.complete(http.Response('{}', 200));
        await tester.pump();
        expect(attempts, beforeTimeout + 2);
        available = false;
        poll!.complete(http.Response('{}', 503));
        await tester.pump();
        final failed = attempts;
        await tester.pump(const Duration(milliseconds: 999));
        expect(attempts, failed);
        await tester.pump(const Duration(milliseconds: 1));
        expect(attempts, failed + 1);
        await bridge.disconnect();
        await tester.pump(const Duration(hours: 2));
        expect(attempts, failed + 1);
      } finally {
        await bridge.disconnect();
        bridge.canAccess = null;
        if (poll?.isCompleted == false)
          poll!.complete(http.Response('{}', 200));
      }
    }, () => client);
  });

  testWidgets('MCP access can change in an open pairing and survives restore',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({'settings.developerMode': true});
    FlutterSecureStorage.setMockInitialValues({});
    final bridge = ShinenMcpBridge.instance;
    bridge.canAccess = () => true;
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigator,
      home: const ShinenMcpPage(),
    ));
    final updates = <Map<String, dynamic>>[];
    final connections = <Map<String, dynamic>>[];
    final waiting = <Completer<http.Response>>[];
    final client = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      if (request.url.path == '/bridge/history') {
        final page = body['page'] as int;
        return http.Response(
            jsonEncode({
              'page': page,
              'total': 21,
              'hasNext': page == 1,
              'items': [
                {
                  'tool': page == 1 ? 'diary_get' : 'queue_status',
                  'startedAt': '2026-12-15T04:30:00Z',
                  'durationMs': 12,
                  'status': 'ok',
                  'arguments': {'limit': 1},
                  'resultKeys': ['items'],
                }
              ],
            }),
            200);
      }
      if (request.url.path == '/bridge/tools') updates.add(body);
      if (body['wait'] == true) {
        final pending = Completer<http.Response>();
        waiting.add(pending);
        return pending.future;
      }
      if (request.url.path == '/bridge/poll') connections.add(body);
      return http.Response('{}', 200);
    });
    await http.runWithClient(() async {
      try {
        await bridge.connect(
            port: 8765,
            token: 'test-pair',
            writable: false,
            navigator: navigator.currentState!);
        await tester.pumpAndSettle();
        final permission = find.widgetWithText(SwitchListTile, '允许修改数据');
        expect(tester.widget<SwitchListTile>(permission).onChanged, isNotNull);
        expect(
            find.descendant(
                of: find.byType(AppBar), matching: find.text('已连接 · 只读')),
            findsOneWidget);
        expect(find.text('配对令牌'), findsNothing);
        expect(tester.getCenter(find.byTooltip('复制 MCP 地址')).dy,
            closeTo(tester.getCenter(find.text('断开并忘记配对')).dy, 1));

        await tester.tap(permission);
        await tester.pumpAndSettle();
        expect(find.text('已连接 · 可修改'), findsOneWidget);
        expect((updates.last['tools'] as List).map((tool) => tool['name']),
            contains('diary_create'));
        expect(updates.last['owner'], connections.single['owner']);
        expect(updates.last['revision'],
            greaterThan(connections.single['revision'] as int));

        await bridge.disconnect(forget: false);
        await bridge.restore(navigator.currentState);
        await tester.pumpAndSettle();
        expect(find.text('已连接 · 可修改'), findsOneWidget);
        expect(tester.widget<SwitchListTile>(permission).value, true);

        await tester.tap(permission);
        await tester.pumpAndSettle();
        expect(find.text('已连接 · 只读'), findsOneWidget);
        await tester.scrollUntilVisible(find.byTooltip('下一页'), 250,
            scrollable: find
                .descendant(
                    of: find.byType(ListView),
                    matching: find.byType(Scrollable))
                .first);
        await tester.tap(find.byTooltip('下一页'));
        await tester.pumpAndSettle();
        expect(find.text('第 2 页 · 共 21 条'), findsOneWidget);
        await tester.ensureVisible(find.text('queue_status'));
        await tester.tap(find.text('queue_status'));
        await tester.pumpAndSettle();
        expect(find.text('参数摘要'), findsOneWidget);
        expect(
            tester
                .widgetList<SelectableText>(find.byType(SelectableText))
                .map((text) => text.data),
            contains(contains('"limit": 1')));
        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();
        expect((updates.last['tools'] as List).map((tool) => tool['name']),
            isNot(contains('diary_create')));
        expect(updates.last['owner'], connections.last['owner']);

        await bridge.disconnect(forget: false);
        await bridge.restore(navigator.currentState);
        await tester.pumpAndSettle();
        expect(find.text('已连接 · 只读'), findsOneWidget);
      } finally {
        await bridge.disconnect();
        bridge.canAccess = null;
        for (final pending in waiting) {
          pending.complete(http.Response('{}', 200));
        }
        await tester.pumpAndSettle();
      }
    }, () => client);
  });

  test('MCP reads and edits a diary and its analysis through app storage',
      () async {
    SharedPreferences.setMockInitialValues({});
    const reader = ShinenMcpTools(writable: false);
    const writer = ShinenMcpTools(writable: true);
    expect(writer.isWriteTool('page_open'), false);
    expect(writer.isWriteTool('diary_create'), true);
    expect(reader.isWriteTool('page_open'), false);
    expect(
      (await reader.call('diary_create',
          {'date': '2025-12-01', 'content': 'text'}))['isError'],
      true,
    );

    Map<String, dynamic> content(Map<String, Object> response) =>
        Map<String, dynamic>.from(response['structuredContent']! as Map);
    final request = {
      'date': '2025-12-01',
      'title': 'Original',
      'content': 'test diary',
      'operation_id': 'unattended-create-test',
    };
    final created =
        content(await writer.call('diary_create', request))['entry'] as Map;
    final id = created['id'] as String;
    final replay = content(await writer.call('diary_create', request));
    expect(replay['replayed'], true);
    expect((replay['entry'] as Map)['id'], id);
    final version = created['updatedAt'] as String;
    expect(content(await reader.call('diary_list', {}))['items'], hasLength(1));
    expect(
        content(await reader.call('diary_get', {'id': id}))['entry'], created);
    expect(
        content(await reader.call('diary_search', {'query': 'test diary'}))[
            'items'],
        hasLength(1));

    expect(
        (await writer.call('diary_update', {
          'id': id,
          'title': 'Changed',
          'if_updated_at': version,
        }))['isError'],
        isNull);
    expect(
        (await writer.call('diary_update', {
          'id': id,
          'title': 'Conflict',
          'if_updated_at': version,
        }))['isError'],
        true);

    final day = {'kind': 'day', 'target': id};
    final month = {'kind': 'month', 'target': '2025-12'};
    for (final scope in [day, month]) {
      final put = await writer
          .call('analysis_put', {...scope, 'text': 'manual analysis'});
      expect(put['isError'], isNull, reason: put.toString());
      final read = content(await reader.call('analysis_get', scope));
      expect(read.toString(), contains('manual analysis'));
      expect(content(await reader.call('analysis_verify', scope))['outcome'],
          'no_verified_proposal');
      expect((await writer.call('analysis_delete', scope))['isError'], isNull);
      expect(
          content(await reader.call('analysis_get', scope))['status'], isNull);
    }
    const queue = AiAnalysisQueueRepository();
    final now = DateTime.now();
    await queue.setPaused(true);
    await queue.saveJob(AiAnalysisJob(
      id: id,
      entryId: id,
      pipelineVersion: 1,
      state: AiAnalysisJobState.failed,
      currentStage: AiAnalysisStage.generatingInsight,
      createdAt: now,
      updatedAt: now,
      lastError: 'temporary test failure',
    ));
    expect(content(await reader.call('queue_wait', {'id': id}))['outcome'],
        'failed');
    expect(
        content(await reader.call('queue_list', {'state': 'failed'}))['items'],
        hasLength(1));
    expect(content(await writer.call('queue_retry', {'id': id}))['pauseState'],
        'manual');
    expect(content(await reader.call('queue_wait', {'id': id}))['outcome'],
        'paused');
    expect(content(await writer.call('queue_cancel', {'id': id}))['cancelled'],
        true);
    expect(content(await reader.call('queue_wait', {'id': id}))['outcome'],
        'missing');
    expect(content(await writer.call('diary_delete', {'id': id}))['trashed'],
        true);
    expect(content(await reader.call('trash_list', {}))['items'], hasLength(1));
    expect((await reader.call('diary_get', {'id': id}))['isError'], true);
    expect(
        (content(await writer.call('diary_restore', {'id': id}))['entry']
            as Map)['content'],
        'test diary');
  });
}
