import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart' show sha256;
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/models/diary_analysis_status.dart';
import 'package:trace_stone/data/models/diary_insight.dart';
import 'package:trace_stone/data/models/diary_segment.dart';
import 'package:trace_stone/data/models/entry_summary.dart';
import 'package:trace_stone/data/models/ai_embedding.dart';
import 'package:trace_stone/data/models/ai_feedback.dart';
import 'package:trace_stone/data/models/ai_profile.dart';
import 'package:trace_stone/data/models/ai_profile_preference.dart';
import 'package:trace_stone/data/models/ai_prompt_trace.dart';
import 'package:trace_stone/data/models/ai_retrieval_trace.dart';
import 'package:trace_stone/data/models/ai_research_session.dart';
import 'package:trace_stone/data/models/app_auth_session.dart';
import 'package:trace_stone/data/models/calendar_memory.dart';
import 'package:trace_stone/data/models/companion_answer.dart';
import 'package:trace_stone/data/models/ai_analysis_job.dart';
import 'package:trace_stone/data/models/ai_context_package.dart';
import 'package:trace_stone/data/models/memory_entry.dart';
import 'package:trace_stone/data/models/memory_retrieval_result.dart';
import 'package:trace_stone/data/models/period_summary.dart';
import 'package:trace_stone/data/models/narrative_proposal.dart';
import 'package:trace_stone/data/models/narrative_thread.dart';
import 'package:trace_stone/data/services/narrative_companion_service.dart';
import 'package:trace_stone/data/services/narrative_period_service.dart';
import 'package:trace_stone/data/services/narrative_evidence_service.dart';
import 'package:trace_stone/data/services/period_writing_plan.dart';
import 'package:trace_stone/data/services/claim_review.dart';
import 'claim_review_fixture.dart';
import 'package:trace_stone/data/models/stone_task.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/data/repositories/ai_analysis_queue_repository.dart';
import 'package:trace_stone/data/repositories/ai_analysis_queue_bus.dart';
import 'package:trace_stone/data/repositories/ai_embedding_repository.dart';
import 'package:trace_stone/data/repositories/ai_feedback_repository.dart';
import 'package:trace_stone/data/repositories/ai_prompt_trace_repository.dart';
import 'package:trace_stone/data/repositories/ai_retrieval_trace_repository.dart';
import 'package:trace_stone/data/repositories/ai_research_session_repository.dart';
import 'package:trace_stone/data/repositories/ai_profile_preference_repository.dart';
import 'package:trace_stone/data/repositories/app_auth_repository.dart';
import 'package:trace_stone/data/repositories/calendar_memory_repository.dart';
import 'package:trace_stone/data/repositories/developer_settings_repository.dart';
import 'package:trace_stone/data/repositories/entry_summary_repository.dart';
import 'package:trace_stone/data/repositories/insight_repository.dart';
import 'package:trace_stone/data/repositories/memory_repository.dart';
import 'package:trace_stone/data/repositories/period_summary_repository.dart';
import 'package:trace_stone/data/repositories/stone_task_repository.dart';
import 'package:trace_stone/data/services/ai_context_builder.dart';
import 'package:trace_stone/data/services/ai_analysis_queue_runner.dart';
import 'package:trace_stone/data/services/ai_artifact_rebuild_service.dart';
import 'package:trace_stone/data/services/ai_client_service.dart';
import 'package:trace_stone/data/services/narrative_sample_service.dart';
import 'package:trace_stone/data/services/ai_data_inventory_service.dart';
import 'package:trace_stone/data/services/ai_feedback_service.dart';
import 'package:trace_stone/data/services/ai_diary_timeline_service.dart';
import 'package:trace_stone/data/services/ai_profile_decision_service.dart';
import 'package:trace_stone/data/services/ai_retrieval_evaluation_service.dart';
import 'package:trace_stone/data/services/ai_search_service.dart';
import 'package:trace_stone/data/services/app_account_service.dart';
import 'package:trace_stone/data/services/app_auth_service.dart';
import 'package:trace_stone/data/services/app_startup_service.dart';
import 'package:trace_stone/data/services/companion_answer_service.dart';
import 'package:trace_stone/data/services/paragraph_context.dart';
import 'package:trace_stone/data/services/companion_summary_reader.dart';
import 'package:trace_stone/data/services/dev_seed_data_service.dart';
import 'package:trace_stone/data/services/ai_user_profile_service.dart';
import 'package:trace_stone/data/services/diary_analysis_service.dart';
import 'package:trace_stone/data/services/embedding_service.dart';
import 'package:trace_stone/data/services/official_ai_service.dart';
import 'package:trace_stone/data/services/local_data_cleanup.dart';
import 'package:trace_stone/data/services/entry_summary_service.dart';
import 'package:trace_stone/data/services/period_editor.dart';
import 'package:trace_stone/data/services/narrative_voice.dart' as voice;
import 'package:trace_stone/data/services/period_summary_service.dart';
import 'package:trace_stone/data/services/profile_projection_service.dart';
import 'package:trace_stone/data/utils/ai_source_formatter.dart';

Future<void> _throwStartupCleanupError() async {
  throw StateError('cleanup failed');
}

const _localAiConfig = <String, Object>{
  'ai.useOfficial': false,
  'ai.baseUrl': 'https://example.invalid/v1',
  'ai.apiKey': 'test-key',
  'ai.model': 'test-model',
  'ai.embeddingRemoteAvailable': false,
};

class _NoPriorInsights extends InsightRepository {
  @override
  Future<List<DiaryInsight>> listInsights() => throw StateError('full scan');

  @override
  Future<DiaryInsight?> getInsight(String entryId) =>
      throw StateError('prior insight: $entryId');
}

class _NoPriorCorrections extends AiFeedbackRepository {
  @override
  Future<AiFeedback?> getCorrection(String entryId) =>
      throw StateError('prior feedback: $entryId');
}

void main() {
  test('portrait presents one paragraph once while preserving separate source links', () {
    const scene = '昨晚没等到车。后来散步回家了。';
    final first = _entry(id: 'a', content: '$scene\n也有一次直接打了车。');
    final other = _entry(id: 'b', content: scene);
    Map<String, Object?> row(String id, String entry, String quote) =>
        {'evidence_id': id, 'entry_id': entry, 'quote': quote, 'threads': [id]};
    final rows = [row('E1', 'a', '没等到车'), row('E2', 'a', '散步回家'),
      row('E3', 'a', '打了车'), row('E4', 'b', '没等到车')];
    final catalog = AiUserProfileService.portraitCatalog(rows, {'a': first, 'b': other});
    expect(catalog.map((r) => r['evidence_id']), ['E1', 'E3']);
    expect(catalog.first['scene'], scene);
    final refs = (catalog.first['same_scene_refs'] as List).cast<Map>();
    expect(refs.map((r) => r['evidence_id']), ['E2','E4']);
    expect(refs.last['entry_id'], 'b');
    expect(refs.last['threads'], ['E4']);
    expect(refs.any((r) => r.containsKey('quote')),isFalse);
    expect(rows[3]['quote'], '没等到车');
    expect(rows.first.containsKey('same_scene_refs'), isFalse);
    final copies = {
      for (final id in ['a','b']) id: _entry(id:id,content:'青禾来接我。\n$id\n她站在门口。'),
    };
    final one = AiUserProfileService.portraitCatalog([row('E5','a','站在门口')],copies).single;
    expect(one['shared_before'],'青禾来接我。');
    expect(one['scene'],'她站在门口。');
  });

  test('portrait keeps distinct endings and ambiguous or clipped sources independent', () {
    const start = '她说不来。';
    const arrived = '${start}她赶上了末班车。';
    const absent = '${start}她留在家里。';
    final long = start + '等' * 421;
    final pages = [arrived, absent, '$arrived\n$absent', long, long, arrived];
    final catalog = AiUserProfileService.portraitCatalog([
      for (final i in pages.asMap().keys)
        {'entry_id':'p$i','date':'2025-0${i+1}-01','evidence_id':'E$i',
         'quote': i == 5 ? arrived : start},
    ], {for (final (i,body) in pages.indexed) 'p$i':_entry(id:'p$i',content:body)});
    expect(catalog.map((row) => row['entry_id']), ['p0','p1','p2','p3','p4']);
    expect((catalog.first['same_scene_refs'] as List).single['date'],'2025-06-01');
    expect(catalog[1]['scene'],absent);
    expect(catalog.skip(2).every((row) => !row.containsKey('scene')),isTrue);
  });

  test('portrait reads the outcome only from an unambiguous source paragraph', () {
    const quote = '她没来。';
    const scene = '她没来。后来她到了。';
    expect(AiUserProfileService.sourceParagraph('前文\r\n$scene\n另一个人。', quote), scene);
    expect(AiUserProfileService.sourceParagraph('$scene\n她没来。后来取消了。', quote), isNull);
    expect(AiUserProfileService.sourceParagraph(quote, quote), isNull);
  });

  test('profile excludes two snippets from a repeated scene, not distinct outcomes', () {
    const scene = '准备好了第一句话，见面时先问了吃没吃饭。';
    expect(AiUserProfileService.sameRecordedScene(
        '周一\n$scene', '准备好了', '周三\n$scene', '吃没吃饭'), isTrue);
    expect(AiUserProfileService.sameRecordedScene(
        scene, '准备好了', '准备好了第一句话，见面时直接问了日期。', '直接问'), isFalse);
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  group('AiClientService', () {
    test('official chat keys bind a queued retry to its actual request body',
        () async {
      SharedPreferences.setMockInitialValues({});
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final keys = <String?>[];
      final payloads = <Map<String, dynamic>>[];
      server.listen((request) async {
        keys.add(request.headers.value('idempotency-key'));
        payloads.add(jsonDecode(await utf8.decoder.bind(request).join())
            as Map<String, dynamic>);
        request.response.write(jsonEncode({
          'code': 200,
          'data': {'content': '{"ok":true}'},
        }));
        await request.response.close();
      });
      const auth = AppAuthRepository();
      await auth.saveBaseUrl('http://127.0.0.1:${server.port}');
      await auth.saveSession(const AppAuthSession(
          token: 'test-token', userId: 42, mobile: 'test', appId: '1003'));

      const official = OfficialAiService();
      Future<OfficialAiChatResult> request(String text,
              {bool requireJsonResponse = true}) =>
          official.chatJson(
            const OfficialAiModel('test-model', 2, null),
            systemPrompt: 'Return JSON.',
            userPrompt: text,
            maxCompletionTokens: 128,
            idempotencyKey: 'same-queued-diary',
            requireJsonResponse: requireJsonResponse,
          );
      await request('old context');
      await request('old context');
      await request('new context');
      await request('new context', requireJsonResponse: false);

      expect(keys.first, isNotEmpty);
      expect(keys[0], keys[1]);
      expect(keys[2], isNot(keys[0]));
      expect(keys[3], isNot(keys[2]));
      expect(payloads[2]['response_format'], {'type': 'json_object'});
      expect(payloads[3].containsKey('response_format'), isFalse);
      expect(payloads[3]['messages'], payloads[2]['messages']);
    });

    test('rejects a 2xx response without JSON content', () async {
      final client = AiClientService(
        httpClient: MockClient((request) async {
          expect(request.url.path, '/v1/chat/completions');
          final requestBody = jsonDecode(request.body) as Map<String, dynamic>;
          expect(requestBody['max_tokens'], 32);
          expect(requestBody['response_format'], {'type': 'json_object'});
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': 'OK'}
                }
              ],
            }),
            200,
          );
        }),
      );

      await expectLater(
        client.completeJsonWithConfig(
          config: const AiClientConfig(
            platform: 'DeepSeek',
            baseUrl: 'https://api.deepseek.com/v1',
            apiKey: 'test-key',
            model: 'retired-model',
          ),
          systemPrompt: 'Return a JSON object only.',
          userPrompt: 'Return {"ok": true}.',
          maxTokens: 32,
        ),
        throwsA(
          isA<AiClientException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('AI 响应未完成或格式错误：返回内容没有形成完整 JSON'),
              contains('原始响应：{"choices"'),
            ),
          ),
        ),
      );
    });

    test('reports empty assistant content with response diagnostics', () async {
      final client = AiClientService(
        httpClient: MockClient((request) async {
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'finish_reason': 'length',
                  'message': {'content': ''}
                }
              ],
            }),
            200,
          );
        }),
      );

      await expectLater(
        client.completeJsonWithConfig(
          config: const AiClientConfig(
            platform: 'DeepSeek',
            baseUrl: 'https://api.deepseek.com/v1',
            apiKey: 'test-key',
            model: 'deepseek-chat',
          ),
          systemPrompt: 'system',
          userPrompt: 'user',
          maxTokens: 4096,
        ),
        throwsA(
          isA<AiClientException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('HTTP 200'),
              contains('choices[0].message.content 为空'),
              contains('finish_reason=length'),
              contains('model=deepseek-chat'),
              contains('maxTokens=4096'),
              contains('原始响应'),
            ),
          ),
        ),
      );
    });

    test('explains transport failures without inventing an HTTP status',
        () async {
      final client = AiClientService(
        httpClient: MockClient((request) async {
          throw http.ClientException('network error');
        }),
      );

      await expectLater(
        client.completeJsonWithConfig(
          config: const AiClientConfig(
            platform: 'DeepSeek',
            baseUrl: 'https://api.deepseek.com/v1',
            apiKey: 'test-key',
            model: 'deepseek-chat',
          ),
          systemPrompt: 'system',
          userPrompt: 'user',
          maxTokens: 4096,
        ),
        throwsA(
          isA<AiClientException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('未收到 HTTP 响应'),
              contains('没有 HTTP 状态码'),
              contains('network error'),
              contains('endpoint=https://api.deepseek.com/v1/chat/completions'),
            ),
          ),
        ),
      );
    });

    test('reports malformed JSON with the model content and position',
        () async {
      final client = AiClientService(
        httpClient: MockClient((request) async {
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'finish_reason': 'length',
                  'message': {
                    'content': '{"reflection":"bad" "emotion":"anxiety"}'
                  }
                }
              ],
            }),
            200,
          );
        }),
      );

      await expectLater(
        client.completeJsonWithConfig(
          config: const AiClientConfig(
            platform: 'DeepSeek',
            baseUrl: 'https://api.deepseek.com/v1',
            apiKey: 'test-key',
            model: 'deepseek-chat',
          ),
          systemPrompt: 'system',
          userPrompt: 'user',
          maxTokens: 4096,
        ),
        throwsA(
          isA<AiClientException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('模型返回的 JSON 无法解析'),
              contains('finish_reason=length'),
              contains('模型内容'),
              contains('HTTP 200'),
              contains('原始响应'),
            ),
          ),
        ),
      );
    });
  });

  group('AppAuthService', () {
    test('shared refresh failure exposes only its category and keeps the session', () async {
      SharedPreferences.setMockInitialValues({});
      const repo = AppAuthRepository();
      await repo.saveSession(const AppAuthSession(
          token:'access', refreshToken:'refresh', userId:1, mobile:'private', appId:'1003'));
      for (final category in ['network', 'http_503', 'rejected', 'invalid_response']) {
        var calls = 0;
        final service = AppAuthService(client: MockClient((request) async {
          calls++;
          if (category == 'network') throw http.ClientException('private');
          if (category == 'http_503') return http.Response('private', 503);
          if (category == 'rejected') return http.Response('{"code":1,"message":"private"}', 200);
          return http.Response('{}', 200);
        }));
        final errors = <String>[];
        final results = await Future.wait([
          service.restoreSession(forceRefresh:true),
          service.restoreSession(forceRefresh:true, onRefreshFailure:errors.add),
        ]);
        expect(results, [null,null]);
        expect(calls, 1);
        expect(errors, [category]);
        expect((await repo.loadSession())?.refreshToken, 'refresh');
      }
    });

    test('resets a password with the bound mobile and SMS code', () async {
      SharedPreferences.setMockInitialValues({});
      final client = MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, '/api/auth/password/reset');
        expect(request.headers['authorization'], isNull);
        expect(jsonDecode(request.body), {
          'appId': '1003',
          'mobile': '13800138000',
          'code': '123456',
          'newPassword': 'new-secret',
        });
        return http.Response('{"code":0,"data":null}', 200);
      });
      addTearDown(client.close);
      await AppAuthService(client: client).resetPassword(
        mobile: '13800138000',
        code: '123456',
        newPassword: 'new-secret',
      );
    });

    test('sends code and logs in with configured app id', () async {
      SharedPreferences.setMockInitialValues({});
      final requests = <Map<String, dynamic>>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((request) async {
        final body = await utf8.decoder.bind(request).join();
        requests.add({
          'path': request.uri.path,
          'body': jsonDecode(body),
        });
        request.response.headers.contentType = ContentType.json;
        if (request.uri.path == '/api/auth/send-code') {
          request.response.write(jsonEncode({
            'code': 0,
            'message': 'OK',
            'data': {
              'sent': true,
              'expireSeconds': 90,
              'debugCode': '123456',
            },
          }));
        } else if (request.uri.path == '/api/auth/login') {
          request.response.write(jsonEncode({
            'code': 0,
            'message': 'OK',
            'data': {
              'token': 'jwt-token',
              'userId': 42,
              'mobile': '13800138000',
              'appId': '1003',
            },
          }));
        } else {
          request.response.statusCode = 404;
        }
        await request.response.close();
      });
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'app.backend.baseUrl',
        'http://127.0.0.1:${server.port}',
      );

      final service = const AppAuthService();
      final codeResult = await service.sendCode('13800138000');
      final session = await service.login(
        mobile: '13800138000',
        code: '123456',
      );
      final saved = await const AppAuthRepository().loadSession();

      expect(codeResult.debugCode, '123456');
      expect(session.token, 'jwt-token');
      expect(saved?.userId, 42);
      expect(requests.map((item) => item['path']), [
        '/api/auth/send-code',
        '/api/auth/login',
      ]);
      expect(requests.first['body']['appId'], '1003');
      expect(requests.last['body']['appId'], '1003');
      expect(requests.last['body']['code'], '123456');
    });

    test('logs in with password account field', () async {
      SharedPreferences.setMockInitialValues({});
      final requests = <Map<String, dynamic>>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((request) async {
        final body = await utf8.decoder.bind(request).join();
        requests.add({
          'path': request.uri.path,
          'body': jsonDecode(body),
        });
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'code': 0,
          'message': 'ok',
          'data': {
            'token': 'password-token',
            'userId': 42,
            'mobile': '13800138000',
            'appId': '1003',
          },
        }));
        await request.response.close();
      });
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'app.backend.baseUrl',
        'http://127.0.0.1:${server.port}',
      );

      final session = await const AppAuthService().passwordLogin(
        account: '13800138000',
        password: 'abc123456',
      );

      expect(session.token, 'password-token');
      expect(requests.single['path'], '/api/auth/password-login');
      expect(requests.single['body']['appId'], '1003');
      expect(requests.single['body']['account'], '13800138000');
      expect(requests.single['body']['password'], 'abc123456');
    });

    test('surfaces backend auth errors', () async {
      SharedPreferences.setMockInitialValues({});
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'code': 404,
          'message': 'APP 不存在',
          'data': null,
        }));
        await request.response.close();
      });
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'app.backend.baseUrl',
        'http://127.0.0.1:${server.port}',
      );

      expect(
        () => const AppAuthService().sendCode('13800138000'),
        throwsA(isA<AppAuthException>()
            .having((error) => error.message, 'message', 'APP 不存在')),
      );
    });

    test('loads account profile and member status with bearer token', () async {
      SharedPreferences.setMockInitialValues({});
      final requests = <Map<String, Object?>>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((request) async {
        requests.add({
          'path': request.uri.path,
          'authorization': request.headers.value('authorization'),
        });
        request.response.headers.contentType = ContentType.json;
        if (request.uri.path == '/api/user/profile') {
          request.response.write(jsonEncode({
            'code': 0,
            'message': 'ok',
            'data': {
              'id': 42,
              'mobile': '13800138000',
              'nickname': '拾年用户',
              'status': 'ENABLED',
              'lastLoginAt': '2026-07-29T17:30:35.346623',
              'mustChangePassword': false,
            },
          }));
        } else if (request.uri.path == '/api/member/status') {
          request.response.write(jsonEncode({
            'code': 0,
            'message': 'ok',
            'data': {
              'active': true,
              'status': 'ACTIVE',
              'expireAt': '2026-12-31T23:59:59',
            },
          }));
        } else {
          request.response.statusCode = 404;
          request.response.write(jsonEncode({
            'code': 404,
            'message': 'missing',
            'data': null,
          }));
        }
        await request.response.close();
      });
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'app.backend.baseUrl',
        'http://127.0.0.1:${server.port}',
      );
      await const AppAuthRepository().saveSession(const AppAuthSession(
        token: 'jwt-token',
        userId: 42,
        mobile: '13800138000',
        appId: '1003',
      ));

      final snapshot = await const AppAccountService().loadSnapshot();

      expect(snapshot.profile?.nickname, '拾年用户');
      expect(snapshot.memberStatus?.active, isTrue);
      expect(snapshot.remoteError, isEmpty);
      expect(requests.map((item) => item['path']), [
        '/api/user/profile',
        '/api/member/status',
      ]);
      expect(requests.first['authorization'], 'Bearer jwt-token');
      expect(requests.last['authorization'], 'Bearer jwt-token');
    });

    test('sets password with bearer token', () async {
      SharedPreferences.setMockInitialValues({});
      final requests = <Map<String, Object?>>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((request) async {
        final body = await utf8.decoder.bind(request).join();
        requests.add({
          'path': request.uri.path,
          'authorization': request.headers.value('authorization'),
          'body': jsonDecode(body),
        });
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'code': 0,
          'message': 'ok',
          'data': null,
        }));
        await request.response.close();
      });
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'app.backend.baseUrl',
        'http://127.0.0.1:${server.port}',
      );
      await const AppAuthRepository().saveSession(const AppAuthSession(
        token: 'jwt-token',
        userId: 42,
        mobile: '13800138000',
        appId: '1003',
      ));

      await const AppAccountService().setPassword('abc123456');

      expect(requests.single['path'], '/api/user/password/set');
      expect(requests.single['authorization'], 'Bearer jwt-token');
      expect((requests.single['body'] as Map)['password'], 'abc123456');
    });

    test('updates account nickname with bearer token', () async {
      SharedPreferences.setMockInitialValues({});
      final requests = <Map<String, Object?>>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((request) async {
        final body = await utf8.decoder.bind(request).join();
        requests.add({
          'method': request.method,
          'path': request.uri.path,
          'authorization': request.headers.value('authorization'),
          'body': jsonDecode(body),
        });
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'code': 0,
          'message': 'ok',
          'data': {
            'id': 42,
            'mobile': '13800138000',
            'nickname': '新的昵称',
            'status': 'ENABLED',
          },
        }));
        await request.response.close();
      });
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'app.backend.baseUrl',
        'http://127.0.0.1:${server.port}',
      );
      await const AppAuthRepository().saveSession(const AppAuthSession(
        token: 'jwt-token',
        userId: 42,
        mobile: '13800138000',
        appId: '1003',
      ));

      final profile = await const AppAccountService().updateProfile(
        nickname: ' 新的昵称 ',
      );

      expect(profile?.nickname, '新的昵称');
      expect(requests.single['method'], 'PUT');
      expect(requests.single['path'], '/api/user/profile');
      expect(requests.single['authorization'], 'Bearer jwt-token');
      expect((requests.single['body'] as Map)['nickname'], '新的昵称');
    });

    test('clears session when account request is unauthorized', () async {
      SharedPreferences.setMockInitialValues({});
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((request) async {
        request.response.statusCode = 401;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'code': 401,
          'message': '未登录',
          'data': null,
        }));
        await request.response.close();
      });
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'app.backend.baseUrl',
        'http://127.0.0.1:${server.port}',
      );
      await const AppAuthRepository().saveSession(const AppAuthSession(
        token: 'jwt-token',
        userId: 42,
        mobile: '13800138000',
        appId: '1003',
      ));

      final snapshot = await const AppAccountService().loadSnapshot();

      expect(snapshot.session, isNull);
      expect(snapshot.remoteError, contains('登录已过期'));
      expect(await const AppAuthRepository().loadSession(), isNull);
    });
  });

  group('DevSeedDataService', () {
    test('uses built in seed dataset when asset is unavailable', () async {
      SharedPreferences.setMockInitialValues({});
      final service = DevSeedDataService(assetBundle: _MapAssetBundle({}));

      final result = await service.importDiaryDataset();

      expect(result.totalCount, greaterThanOrEqualTo(30));
      expect(
        await const DiaryRepository().getEntryById('dev-seed-fallback-00'),
        isNotNull,
      );
      expect(
        await const AiAnalysisQueueRepository().getJob('dev-seed-fallback-00'),
        isNotNull,
      );
      final entries = (await const DiaryRepository().listEntries())
          .where((entry) => entry.id.startsWith('dev-seed-fallback-'))
          .toList()
        ..sort((a, b) => a.date.compareTo(b.date));
      for (var index = 1; index < entries.length; index++) {
        expect(entries[index].content, isNot(entries[index - 1].content));
      }
    });
  });

  group('AppStartupService', () {
    test(
        'retries service failures once AI is available and respects manual pause',
        () async {
      SharedPreferences.setMockInitialValues({'ai.useOfficial': false});
      const queue = AiAnalysisQueueRepository();
      const startup = AppStartupService();
      final entry = _entry(id: 'recover-after-ai-available');
      await const DiaryRepository().saveEntry(entry);
      final job = await queue.enqueueEmbeddingRebuildEntry(entry);
      await queue.saveJob(job.copyWith(
        state: AiAnalysisJobState.failed,
        retryWhenAiAvailable: true,
        lastError: 'AI 暂不可用',
      ));
      await queue.pauseForUnavailableAi();
      await startup.resumeAiQueue();
      expect(await queue.pauseState(), AiQueuePauseState.aiUnavailable);
      expect((await queue.getJob(job.id))?.state, AiAnalysisJobState.failed);

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('ai.baseUrl', 'https://example.invalid/v1');
      await prefs.setString('ai.apiKey', 'test-key');
      await prefs.setString('ai.model', 'test-model');
      await prefs.setBool('ai.embeddingRemoteAvailable', false);
      await queue.setPaused(true);
      await queue.pauseForUnavailableAi();
      await startup.resumeAiQueue();
      expect(await queue.pauseState(), AiQueuePauseState.manual);
      expect((await queue.getJob(job.id))?.state, AiAnalysisJobState.failed);

      await queue.setPaused(false);
      await queue.pauseForUnavailableAi();
      await startup.resumeAiQueue(recoverAiFailures: false);
      expect(await queue.isPaused(), isTrue);
      await startup.resumeAiQueue();
      expect(await queue.isPaused(), isFalse);
      expect((await queue.getJob(job.id))?.state, AiAnalysisJobState.completed);
    });

    test('resumes the whole unpaused queue and leaves a paused queue alone',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaries = DiaryRepository();
      const queue = AiAnalysisQueueRepository();
      const startup = AppStartupService();
      final entries = [
        _entry(id: 'restart-first', date: DateTime(2025, 1, 1)),
        _entry(id: 'restart-second', date: DateTime(2025, 1, 2)),
      ];
      await diaries.saveImportedEntries(entries);
      for (final entry in entries) {
        await queue.enqueueEmbeddingRebuildEntry(entry);
      }
      await queue.setPaused(true);
      await startup.resumeAiQueue();
      expect((await queue.listJobs()).map((job) => job.state),
          everyElement(AiAnalysisJobState.pending));

      await queue.setPaused(false);
      await startup.resumeAiQueue();
      expect(
          (await queue.listJobs()).map((job) => job.state),
          orderedEquals([
            AiAnalysisJobState.completed,
            AiAnalysisJobState.completed,
          ]));
    });

    test('runs blocking cleanup before app and resumes AI queue after start',
        () async {
      final events = <String>[];
      final service = AppStartupService(
        purgeExpiredTrash: () async {
          events.add('purge');
        },
        resumeAiQueue: () async {
          events.add('resume');
        },
      );

      await service.runBeforeApp();
      service.runAfterAppStart();
      await Future<void>.delayed(Duration.zero);

      expect(events, ['purge', 'resume']);
    });

    test('does not block launch when trash cleanup fails', () async {
      const service = AppStartupService(
        purgeExpiredTrash: _throwStartupCleanupError,
      );

      await service.runBeforeApp();
    });
  });

  group('AiPromptTrace', () {
    test('AI source formatter avoids duplicate typed prefixes', () {
      expect(formatAiSourceId('memory', 'memory:walk'), 'memory:walk');
      expect(formatAiSourceId('stone', 'stone:walk'), 'stone:walk');
      expect(formatAiSourceId('entry_summary', 'entry-1'),
          'entry_summary:entry-1');
      expect(
        formatInsightEvidenceId(const InsightEvidence(
          type: 'current_entry',
          id: 'current_entry:entry-1',
        )),
        'current_entry:entry-1',
      );
    });

    test('round trips full prompts and remains legacy compatible', () {
      final date = DateTime(2026, 7, 3);
      final trace = AiPromptTrace(
        id: 'entry',
        scenario: 'todayInsight',
        createdAt: date,
        contextSummary: 'sources=1',
        systemPromptPreview: 'system preview',
        userPromptPreview: 'user preview',
        systemPromptLength: 6,
        userPromptLength: 4,
        rawResponsePreview: '{"reflection":"preview"}',
        rawResponseLength: 25,
        systemPrompt: '完整 system prompt',
        userPrompt: '完整 user prompt',
        rawResponse: '{"reflection":"raw"}',
      );

      final restored = AiPromptTrace.fromJson(trace.toJson());
      final legacy = AiPromptTrace.fromJson({
        'id': 'legacy',
        'scenario': 'todayInsight',
        'createdAt': date.toIso8601String(),
        'contextSummary': 'sources=0',
        'systemPromptPreview': 'old system',
        'userPromptPreview': 'old user',
        'systemPromptLength': 10,
        'userPromptLength': 20,
      });

      expect(restored.systemPrompt, '完整 system prompt');
      expect(restored.userPrompt, '完整 user prompt');
      expect(restored.rawResponse, '{"reflection":"raw"}');
      expect(restored.rawResponseLength, 25);
      expect(legacy.systemPrompt, isNull);
      expect(legacy.rawResponse, isNull);
      expect(legacy.rawResponsePreview, isEmpty);
      expect(legacy.userPromptPreview, 'old user');
    });

    test('can clear prompt and retrieval traces for an entry', () async {
      SharedPreferences.setMockInitialValues({});
      const promptRepository = AiPromptTraceRepository();
      const retrievalRepository = AiRetrievalTraceRepository();
      final date = DateTime(2026, 7, 3);
      await promptRepository.saveTrace(AiPromptTrace(
        id: 'entry',
        scenario: 'todayInsight',
        createdAt: date,
        contextSummary: 'sources=1',
        systemPromptPreview: 'system',
        userPromptPreview: 'user',
        systemPromptLength: 6,
        userPromptLength: 4,
        systemPrompt: 'full system',
        userPrompt: 'full user',
      ));
      await retrievalRepository.saveTrace(AiRetrievalTrace(
        entryId: 'entry',
        generatedAt: date,
        items: const [],
      ));

      await promptRepository.deleteTrace('entry');
      await retrievalRepository.deleteForEntry('entry');

      expect(await promptRepository.getTrace('entry'), isNull);
      expect(await retrievalRepository.getTrace('entry'), isNull);
    });

    test('clears prompt and retrieval traces that reference an entry',
        () async {
      SharedPreferences.setMockInitialValues({});
      const promptRepository = AiPromptTraceRepository();
      const retrievalRepository = AiRetrievalTraceRepository();
      final date = DateTime(2026, 7, 3);
      await promptRepository.saveTrace(AiPromptTrace(
        id: 'companion:last',
        scenario: 'question',
        createdAt: date,
        contextSummary: 'sources=1',
        systemPromptPreview: 'system',
        userPromptPreview: 'entry_summary:deleted-entry',
        systemPromptLength: 6,
        userPromptLength: 28,
        userPrompt: 'source_id=entry_summary:deleted-entry｜散步摘要',
      ));
      await promptRepository.saveTrace(AiPromptTrace(
        id: 'unrelated',
        scenario: 'question',
        createdAt: date,
        contextSummary: 'sources=0',
        systemPromptPreview: 'system',
        userPromptPreview: 'unrelated-entry',
        systemPromptLength: 6,
        userPromptLength: 15,
      ));
      await retrievalRepository.saveTrace(AiRetrievalTrace(
        entryId: 'search:last',
        generatedAt: date,
        scenario: 'search',
        items: const [
          AiRetrievalTraceItem(
            sourceType: 'entry_summary',
            sourceId: 'deleted-entry',
            title: '旧摘要',
            summary: '这条 trace 引用了已删除日记',
            score: 8,
            reasons: ['关键词重合'],
            matchedTokens: ['散步'],
          ),
        ],
      ));
      await retrievalRepository.saveTrace(AiRetrievalTrace(
        entryId: 'question:last',
        generatedAt: date,
        scenario: 'question',
        items: const [
          AiRetrievalTraceItem(
            sourceType: 'entry_summary',
            sourceId: 'kept-entry',
            title: '保留摘要',
            summary: '未引用删除日记',
            score: 8,
            reasons: ['关键词重合'],
            matchedTokens: ['散步'],
          ),
        ],
      ));

      await promptRepository.deleteForEntry('deleted-entry');
      await retrievalRepository.deleteForEntry('deleted-entry');

      expect(await promptRepository.getTrace('companion:last'), isNull);
      expect(await promptRepository.getTrace('unrelated'), isNotNull);
      expect(await retrievalRepository.getTrace('search:last'), isNull);
      expect(await retrievalRepository.getTrace('question:last'), isNotNull);
    });

    test('ignores invalid prompt and retrieval trace storage values', () async {
      SharedPreferences.setMockInitialValues({
        'ai.promptTraces.list': <String>['not-json'],
        'ai.retrievalTraces.list': <String>['not-json'],
        'ai.promptTraces.broken': '{broken',
        'ai.retrievalTraces.broken': '{broken',
        'ai.promptTraces.array': '[]',
        'ai.retrievalTraces.array': '[]',
      });
      const promptRepository = AiPromptTraceRepository();
      const retrievalRepository = AiRetrievalTraceRepository();

      expect(await promptRepository.getTrace('list'), isNull);
      expect(await retrievalRepository.getTrace('list'), isNull);
      expect(await promptRepository.getTrace('broken'), isNull);
      expect(await retrievalRepository.getTrace('broken'), isNull);
      expect(await promptRepository.getTrace('array'), isNull);
      expect(await retrievalRepository.getTrace('array'), isNull);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.get('ai.promptTraces.list'), ['not-json']);
      expect(prefs.get('ai.retrievalTraces.list'), ['not-json']);
      expect(prefs.get('ai.promptTraces.broken'), isNull);
      expect(prefs.get('ai.retrievalTraces.broken'), isNull);
      expect(prefs.get('ai.promptTraces.array'), isNull);
      expect(prefs.get('ai.retrievalTraces.array'), isNull);
    });

    test('reads malformed retrieval trace fields with safe defaults', () {
      final trace = AiRetrievalTrace.fromJson({
        'entryId': 42,
        'generatedAt': <String>['bad'],
        'scenario': <String>['search'],
        'contextSummary': 99,
        'sourceCount': '3',
        'items': [
          {
            'sourceType': 'memory',
            'sourceId': 77,
            'title': 12,
            'summary': null,
            'score': '8',
            'reasons': ['语义相似', 3],
            'matchedTokens': 'bad',
            'rerankSignals': {
              'semantic': '0.75',
              'keyword': 3,
              12: 'ignored',
              'bad': 'x',
            },
          },
          'bad-item',
          {12: 'ignored', 'sourceType': 'segment'},
        ],
      });

      expect(trace.entryId, '42');
      expect(trace.scenario, isNull);
      expect(trace.contextSummary, isNull);
      expect(trace.sourceCount, 3);
      expect(trace.items, hasLength(2));
      expect(trace.items.first.sourceType, 'memory');
      expect(trace.items.first.sourceId, '77');
      expect(trace.items.first.title, '12');
      expect(trace.items.first.score, 8);
      expect(trace.items.first.reasons, ['语义相似', '3']);
      expect(trace.items.first.matchedTokens, isEmpty);
      expect(trace.items.first.rerankSignals, {
        'semantic': 0.75,
        'keyword': 3.0,
      });
      expect(trace.items.last.sourceType, 'segment');
    });

    test('reads malformed prompt trace fields with safe defaults', () {
      final trace = AiPromptTrace.fromJson({
        'id': 42,
        'scenario': <String>['todayInsight'],
        'createdAt': <String>['bad'],
        'contextSummary': 12,
        'systemPromptPreview': null,
        'userPromptPreview': true,
        'systemPromptLength': '128',
        'userPromptLength': 64.8,
        'systemPrompt': ['bad'],
        'userPrompt': '完整 user prompt',
      });

      expect(trace.id, '42');
      expect(trace.scenario, '[todayInsight]');
      expect(trace.contextSummary, '12');
      expect(trace.systemPromptPreview, '');
      expect(trace.userPromptPreview, 'true');
      expect(trace.systemPromptLength, 128);
      expect(trace.userPromptLength, 64);
      expect(trace.systemPrompt, isNull);
      expect(trace.userPrompt, '完整 user prompt');
    });
  });

  group('AI settings and feedback', () {
    test('feedback repository ignores invalid stored values', () async {
      SharedPreferences.setMockInitialValues({
        'ai.feedback.list': <String>['bad'],
        'ai.feedback.broken': '{broken',
        'ai.feedback.array': '[]',
      });
      const repository = AiFeedbackRepository();

      expect(await repository.getFeedback('list'), isNull);
      expect(await repository.getFeedback('broken'), isNull);
      expect(await repository.getFeedback('array'), isNull);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.get('ai.feedback.list'), ['bad']);
      expect(prefs.get('ai.feedback.broken'), isNull);
      expect(prefs.get('ai.feedback.array'), isNull);
    });

    test('feedback repository keeps malformed field values safely', () async {
      SharedPreferences.setMockInitialValues({
        'ai.feedback.malformed': jsonEncode({
          'entryId': 42,
          'value': ['inaccurate'],
          'createdAt': <String>['bad'],
          'note': {'text': 'bad'},
        }),
      });

      final feedback =
          await const AiFeedbackRepository().getFeedback('malformed');
      final prefs = await SharedPreferences.getInstance();

      expect(feedback?.entryId, '42');
      expect(feedback?.value, AiFeedbackValue.unclear);
      expect(feedback?.note, isNull);
      expect(prefs.getString('ai.feedback.malformed'), isNotNull);
    });

    test('inaccurate insight feedback requeues analysis with a trace log',
        () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(
        id: 'feedback-entry',
        date: DateTime(2026, 7, 3),
        content: '今天的洞察需要重新整理。',
      );
      await const DiaryRepository().saveEntry(entry);
      await const InsightRepository().saveInsight(DiaryInsight(
        entryId: entry.id,
        entryDate: entry.date,
        generatedAt: entry.date,
        reflection: '上一版把轻松误读成焦虑。',
        relatedMemories: const [
          RelatedMemoryInsight(
            title: '旧散步记忆',
            reason: '同样提到散步',
            entryId: 'old-walk-entry',
          ),
        ],
        emotion: '焦虑',
        keywords: const ['散步', '焦虑'],
        people: const [],
        stoneTitle: '',
        stoneDescription: '',
        memorySummary: '',
        memoryTags: const [],
        facts: const [
          InsightClaim(
            text: '今天散步了。',
            evidence: [
              InsightEvidence(
                type: 'current_entry',
                id: 'feedback-entry',
              ),
            ],
          ),
        ],
      ));

      final feedback = await const AiFeedbackService().submitInsightFeedback(
        entryId: entry.id,
        value: AiFeedbackValue.inaccurate,
        note: '把情绪判断错了',
      );

      final savedFeedback =
          await const AiFeedbackRepository().getFeedback(entry.id);
      final job = await const AiAnalysisQueueRepository().getJob(entry.id);
      final status = await const InsightRepository().getStatus(entry.id);

      expect(feedback.value, AiFeedbackValue.inaccurate);
      expect(savedFeedback?.note, '把情绪判断错了');
      expect(savedFeedback?.previousInsightSummary, contains('上一版把轻松误读成焦虑'));
      expect(savedFeedback?.previousInsightSummary, contains('情绪：焦虑'));
      expect(
          savedFeedback?.previousInsightSources,
          containsAll(
              ['related:old-walk-entry', 'current_entry:feedback-entry']));
      expect(await const InsightRepository().getInsight(entry.id), isNull);
      expect(await const InsightRepository().getLatestInsight(), isNull);
      expect(job?.state, AiAnalysisJobState.incomplete);
      expect(job?.currentStage, AiAnalysisStage.generatingInsight);
      expect(job?.lastError, contains('用户标记分析不准确'));
      expect(
        job?.stageLogs.map((log) => log.message),
        contains('用户标记分析不准确，重新生成今日分析'),
      );
      expect(job?.stageLogs.last.outputSummary, contains('把情绪判断错了'));
      expect(job?.stageLogs.last.outputSummary,
          contains('previousInsight=attached'));
      expect(status?.state, DiaryAnalysisState.queued);
      expect(status?.message, contains('重新整理队列'));
    });

    test('inaccurate feedback note is included in regenerated insight prompt',
        () async {
      SharedPreferences.setMockInitialValues({});
      const feedbackRepository = AiFeedbackRepository();
      const promptRepository = AiPromptTraceRepository();
      const insightRepository = InsightRepository();
      const preferenceRepository = AiProfilePreferenceRepository();
      const projectionService = ProfileProjectionService();
      final client = _CapturingAiClientService();
      final entry = _entry(
        id: 'feedback-prompt-entry',
        date: DateTime(2026, 7, 3),
        content: '今天散步以后，状态轻松了一些。',
      );
      final recent = _entry(
        id: 'recent-source-entry',
        date: DateTime(2026, 7, 2),
        content: '这是一段很长的最近日记原文，不应该直接进入今日洞察历史上下文。',
      );
      await const DiaryRepository().saveEntry(entry);
      await const DiaryRepository().saveEntry(recent);
      final segments = const EntrySummaryService().buildSegments(entry);
      await const EntrySummaryRepository().saveSummary(
        const EntrySummaryService().buildSummary(entry, segments),
      );
      await const EntrySummaryRepository().saveSegments(entry.id, segments);
      await const EntrySummaryRepository().saveSummary(_summaryForTest(
        entry: recent,
        brief: '昨天也写到散步后的恢复。',
        importance: 0.72,
        topics: const ['散步', '恢复'],
      ));
      await const MemoryRepository().saveMemory(MemoryEntry(
        id: 'memory-walk-source',
        sourceEntryId: 'memory-entry-source',
        date: DateTime(2026, 6, 30),
        createdAt: DateTime(2026, 6, 30),
        summary: '散步后状态更轻松。',
        keywords: const ['散步'],
        emotion: '轻松',
        people: const [],
        tags: const ['恢复'],
        evidenceEntryIds: const ['memory-entry-source', 'older-evidence'],
      ));
      final visibleInsight = _insight(
        entryId: 'today-visible-profile',
        date: DateTime(2026, 6, 28),
        profileCandidate: const ProfileUpdateCandidate(
          field: 'self_regulation',
          value: '散步后压力下降',
          confidence: 0.7,
        ),
        relationshipUpdate: const RelationshipUpdateCandidate(
          personName: '妈妈',
          relationship: 'family',
          summary: '晚饭后沟通更平和',
          emotion: '平和',
          confidence: 0.66,
        ),
      );
      final hiddenInsight = _insight(
        entryId: 'today-hidden-profile',
        date: DateTime(2026, 6, 29),
        profileCandidate: const ProfileUpdateCandidate(
          field: 'private_pattern',
          value: '隐藏的压力模式',
          confidence: 0.75,
        ),
        relationshipUpdate: const RelationshipUpdateCandidate(
          personName: '小王',
          relationship: 'coworker',
          summary: '隐藏的协作摩擦',
          emotion: '紧张',
          confidence: 0.72,
        ),
      );
      await insightRepository.saveInsight(visibleInsight);
      await insightRepository.saveInsight(hiddenInsight);
      final projection =
          projectionService.build([visibleInsight, hiddenInsight]);
      final visibleFact = projection.profileFacts
          .firstWhere((fact) => fact.field == 'self_regulation');
      final hiddenFact = projection.profileFacts
          .firstWhere((fact) => fact.field == 'private_pattern');
      await preferenceRepository.setCorrectedValue(
        targetType: AiProfilePreferenceTargetType.profileFact,
        targetId: visibleFact.id,
        correctedValue: '晚饭后散步更容易帮助我卸下压力',
      );
      await preferenceRepository.setHidden(
        targetType: AiProfilePreferenceTargetType.profileFact,
        targetId: hiddenFact.id,
        hidden: true,
      );
      await preferenceRepository.setCorrectedValue(
        targetType: AiProfilePreferenceTargetType.relationship,
        targetId: '妈妈',
        correctedValue: '家人',
      );
      await preferenceRepository.setHidden(
        targetType: AiProfilePreferenceTargetType.relationship,
        targetId: '小王',
        hidden: true,
      );
      await const StoneTaskRepository().saveTask(StoneTask(
        id: 'stone-walk-source',
        sourceEntryId: 'stone-entry-source',
        title: '晚饭后散步',
        description: '每天走一小圈。',
        createdAt: DateTime(2026, 7, 1),
        updatedAt: DateTime(2026, 7, 1),
        tags: const ['散步'],
      ));
      await feedbackRepository.saveFeedback(AiFeedback(
        entryId: entry.id,
        value: AiFeedbackValue.inaccurate,
        createdAt: DateTime(2026, 7, 3),
        note: '不要把轻松判断成焦虑',
        previousInsightSummary: '读后感：上一版把散步后的轻松说成焦虑。\n情绪：焦虑\n建议：立刻处理压力',
        previousInsightSources: const [
          'current_entry:feedback-prompt-entry',
          'memory:memory-walk-source',
        ],
      ));

      await DiaryAnalysisService(client: client).analyzeEntry(entry);

      final trace = await promptRepository.getTrace(entry.id);
      final insight = await const InsightRepository().getInsight(entry.id);
      expect(client.lastSystemPrompt, contains('用户关怀'));
      expect(client.lastSystemPrompt, contains('危机安全'));
      expect(client.lastUserPrompt, contains('用户反馈：'));
      expect(client.lastUserPrompt, contains('上一版洞察被用户标记为不准确'));
      expect(client.lastUserPrompt, contains('不要把轻松判断成焦虑'));
      expect(client.lastUserPrompt, contains('上一版洞察快照'));
      expect(client.lastUserPrompt, contains('上一版把散步后的轻松说成焦虑'));
      expect(client.lastUserPrompt, contains('上一版使用过的来源'));
      expect(client.lastUserPrompt, contains('memory:memory-walk-source'));
      expect(client.lastUserPrompt, isNot(contains('entry:recent-source-entry')));
      expect(client.lastUserPrompt, isNot(contains(recent.content)));
      expect(client.lastUserPrompt, isNot(contains('本地分段')));
      expect(client.lastUserPrompt, isNot(contains('signals:')));
      expect(client.lastUserPrompt, isNot(contains('stone:stone-walk-source')));
      expect(client.lastUserPrompt, isNot(contains('profile:p1')));
      expect(client.lastUserPrompt, isNot(contains('散步后压力下降')));
      expect(client.lastUserPrompt, isNot(contains('private_pattern')));
      expect(client.lastUserPrompt, isNot(contains('隐藏的压力模式')));
      expect(client.lastUserPrompt, isNot(contains('小王')));
      expect(client.lastUserPrompt, isNot(contains('隐藏的协作摩擦')));
      expect(trace?.userPrompt, contains('不要把轻松判断成焦虑'));
      expect(trace?.rawResponse, contains('"reflection"'));
      expect(trace?.rawResponsePreview, contains('"reflection"'));
      expect(trace?.contextSummary, contains('evidenceFiltered=3'));
      expect(trace?.contextSummary, contains('relatedSourceFiltered=1'));
      expect(insight?.relatedMemories.map((item) => item.entryId), [
        'memory-entry-source',
        'recent-source-entry',
        null,
      ]);
      expect(insight?.facts.single.evidence.map((item) => item.id), [
        'feedback-prompt-entry',
        'recent-source-entry',
      ]);
      expect(insight?.hypotheses.single.evidence.map((item) => item.id),
          ['memory-walk-source']);
      expect(insight?.suggestions.single.evidence.map((item) => item.id),
          ['stone-walk-source']);
      final oldMemory = (await const MemoryRepository().listMemories())
          .firstWhere((memory) => memory.id == 'memory-walk-source');
      expect(oldMemory.confidence, 0.58);
      expect(oldMemory.conflictSources, contains('feedback-prompt-entry'));
    });

    test('day narrative keeps a verified quote off the search index', () async {
      SharedPreferences.setMockInitialValues({});
      final entry =
          _entry(id: 'day-narrative-entry', content: '核对了交班本。下楼这趟不算白走。');
      await const DiaryRepository().saveEntry(entry);
      const repository = EntrySummaryRepository();
      final preparation = const EntrySummaryService().buildSummary(entry, []);
      await repository.saveSummary(preparation);
      final client = _AgentClient([
        for (final (quote, anchor) in [
          ('下楼这趟不算白走。', '核对了交班本'),
          ('没有写在原文里的句子。', '核对了交班本'),
          ('下楼这趟不算白走。', '没有写在原文里的动作'),
        ])
          {
            'reflection': '你用实际细节把这一天重新理清。',
            'memory_update': {'summary': '模型写的第二份记忆。'},
            'day_summary': {
              'title': '先核对能确认的事',
              'narrative': '你用交班本把还能确定的事情理清。',
              'anchor': anchor,
              'quote': quote,
              'hypothesis_key': '从能确认的地方开始',
              'candidate_meaning_chain': '核对交班本可能让你更容易开始。',
              'verdict_question': '那时先核对交班本对你有这个意义吗？',
            },
            'thread_increments': [
              {
                'type': 'pattern',
                'name': '核对交班本',
                'increment_type': 'new',
                'quote': '核对了交班本',
                'context': '核对记录'
              }
            ],
          },
      ]);
      final service = DiaryAnalysisService(client: client);
      await service.analyzeEntry(entry);
      final updated = (await repository.getSummary(entry.id))!;
      expect(updated.dayTitle, '先核对能确认的事');
      expect(updated.dayQuote, '下楼这趟不算白走。');
      expect(updated.brief, preparation.brief);
      expect(updated.topics, isEmpty);
      expect(await const MemoryRepository().listMemories(), isEmpty);
      final later = _entry(
        id: 'day-narrative-next',
        date: entry.date.add(const Duration(days: 1)),
        content: '今天继续核对交班本。',
      );
      await const DiaryRepository().saveEntry(later);
      final context =
          await const AiContextBuilder().buildForTodayInsight(later);
      final recalled = context.relatedMemories.single.memory;
      expect(recalled.sourceEntryId, entry.id);
      expect(recalled.id, startsWith('thread:'));
      expect(recalled.summary, contains('核对了交班本'));
      expect(recalled.summary, isNot(contains('第二份记忆')));
      await service.analyzeEntry(entry);
      expect((await repository.getSummary(entry.id))?.dayQuote, isEmpty);
      expect(client.prompts.last, contains('不要把一次做法写成人的能力或性格'));
      await expectLater(
          service.analyzeEntry(entry),
          throwsA(isA<AiClientException>().having(
              (error) => error.message, 'message', contains('都无法在日记中核对'))));
      final rejected = (await repository.getSummary(entry.id))!;
      expect(rejected.dayNarrative, updated.dayNarrative);
      expect(rejected.dayProposal?.id, updated.dayProposal?.id);
      expect(rejected.brief, preparation.brief);
      final abstaining = DiaryAnalysisService(client: _AgentClient([
        {
          'day_summary': {'insufficient_evidence': '这一段缺少可核对的场景。'},
          'thread_increments': [],
        },
      ]));
      await expectLater(
        abstaining.analyzeEntry(entry),
        throwsA(isA<AiClientException>().having(
          (error) => error.message, 'message', contains('这一段缺少可核对的场景。'),
        )),
      );
      expect((await repository.getSummary(entry.id))?.dayProposal?.id,
          updated.dayProposal?.id);
      await repository.saveSummary(updated.copyWith(dayUserLine: '我想记住那一趟。'));
      await repository.saveSummary(preparation);
      expect((await repository.getSummary(entry.id))?.dayUserLine, '我想记住那一趟。');
      final modern = DiaryAnalysisService(
          client: _AgentClient([
        {
          'day_summary': {
            'title': '从能核对的地方开始',
            'analysis': '先核对交班本。这一刻，你给自己留了一个能确定的起点。',
            'tension': '这个起点或许让那天的经过容易回看，也把还说不清的细节暂时留在了外面。',
            'anchor': '核对了交班本',
            'verdict_question': '核对交班本让你安心了一点吗？',
            'hypothesis_key': 'start_with_what_can_be_checked'
          },
          'thread_increments': [
            {
              'type': 'pattern',
              'name': '核对交班本',
              'increment_type': 'new',
              'quote': '核对了交班本',
              'context': '核对记录'
            }
          ]
        },
      ]));
      final insight = await modern.analyzeEntry(entry);
      final saved = (await repository.getSummary(entry.id))!;
      expect(saved.hasVerifiedDayNarrative(entry), isTrue);
      expect(saved.dayAnalysisText,
          '先核对交班本。这一刻，你给自己留了一个能确定的起点。'
          '这个起点或许让那天的经过容易回看，也把还说不清的细节暂时留在了外面。');
      expect(saved.dayAnalysisText, saved.dayNarrative);
      expect(saved.dayProposal?.question, isEmpty);
      expect(saved.dayQuote, isEmpty);
      expect(insight.suggestions, isEmpty);
    });

    test('day reading replaces both draft and ending without a second conclusion', () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(id:'one-reading',content:'她请孩子自己确认。');
      await const DiaryRepository().saveEntry(entry);
      const summaries = EntrySummaryRepository();
      await summaries.saveSummary(const EntrySummaryService().buildSummary(entry, []));
      final client = _AgentClient([{'day_summary':{
        'title':'自己确认','analysis':'她请孩子确认。','tension':'初稿收尾。',
        'anchor':'她请孩子自己确认。','hypothesis_key':'checking_with_children',
        'anchor_thread':{'type':'event','name':'确认','increment_type':'new','context':'请孩子确认'}}}]);
      client.reading = '也许你留意的是她说的「自己确认」。';
      await DiaryAnalysisService(client:client).analyzeEntry(entry);
      final saved = (await summaries.getSummary(entry.id))!;
      expect(saved.dayNarrative, client.reading);
      expect(saved.dayProposal!.claim, client.reading);
    });

    test('empty optional thread metadata preserves a grounded day reading', () async {
      SharedPreferences.setMockInitialValues({});
      const summaries = EntrySummaryRepository();
      final entry = _entry(id: 'single-choice', date: DateTime(2025, 6, 4),
          content: '我没留下那张票。临走又拍了张照片。');
      await const DiaryRepository().saveEntry(entry);
      await summaries.saveSummary(const EntrySummaryService().buildSummary(entry, []));
      const reading = '没带走那张票，倒把它拍下来了。';
      final client = _AgentClient([{'day_summary': {
        'title': '临走那张照片', 'analysis': reading, 'anchor': entry.content,
        'hypothesis_key': 'keeping_an_image', 'anchor_thread': '',
        'evidence': [{'entry_id': entry.id, 'quote': entry.content}],
      }, 'thread_increments': []}]);
      await DiaryAnalysisService(client: client).analyzeEntry(entry);
      final saved = (await summaries.getSummary(entry.id))!;
      expect(saved.dayNarrative, reading);
      expect(await summaries.verifyDayNarrative(saved, entry), isTrue);
      expect(saved.dayProposal!.sources.single.quote, entry.content);
    });

    test('same-day entries keep independent readings and review all local paragraphs', () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      const summaries = EntrySummaryRepository();
      final entries = [
        _entry(id: 'early', date: DateTime(2025, 8, 9, 8),
            content: '我没敢开口。\n走到门口又回去问了。'),
        _entry(id: 'noon', date: DateTime(2025, 8, 9, 12), content: '午饭买了一碗面。'),
        _entry(id: 'late', date: DateTime(2025, 8, 9, 21), content: '晚上去了书屋。'),
      ];
      for (final e in entries) {
        await diaries.saveEntry(e);
        await summaries.saveSummary(const EntrySummaryService().buildSummary(e, []));
      }
      for (final e in entries) {
        final client = _AgentClient([{'day_summary': {
          'title': '这一刻', 'analysis': '只读这一篇 ${e.id}',
          'anchor': e.content.split('\n').first,
          'hypothesis_key': 'reading_${e.id}',
          'anchor_thread': {'type':'event','name':e.id,'increment_type':'new','context':'本篇记录'}
        }}]);
        await DiaryAnalysisService(client: client).analyzeEntry(e);
        expect(client.prompts.single, contains(e.content));
        for (final future in entries.where((other) => other.date.isAfter(e.date))) {
          expect(client.prompts.single, isNot(contains(future.content)));
        }
        final scenes = jsonDecode(client.reviewInput!)['today'] as List;
        expect(scenes.map((s) => s['text']), e.content.split('\n'));
        expect(scenes.every((s) => s['entry_id'] == e.id), isTrue);
      }
      for (final e in entries) {
        final saved = (await summaries.getSummary(e.id))!;
        expect(saved.dayAnalysisText, '只读这一篇 ${e.id}');
        expect(await summaries.verifyDayNarrative(saved, e), isTrue);
        expect(saved.dayProposal!.sources.map((s) => s.entryId).toSet(), {e.id});
      }
      final late = (await summaries.getSummary('late'))!;
      final earlier = (await summaries.getSummary('early'))!.dayProposal!.sources.first;
      final original = late.dayProposal!;
      for (final role in [EvidenceRole.dayObservation, EvidenceRole.historicalComparison]) {
        final copy = late.copyWith(dayProposal: NarrativeProposal.create(
          scope: 'day:late', hypothesis: original.hypothesisKey!,
          threadIds: original.threadIds.toSet(), claim: original.claim,
          question: '', sources: [...original.sources, earlier.withRole(role)],
        ));
        expect(await summaries.verifyDayNarrative(copy, entries.last),
            role == EvidenceRole.historicalComparison);
      }
    });

    test('day keeps a grounded reading when optional refinement fails', () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(id: 'refinement-outage', content: '她请孩子自己确认。');
      await const DiaryRepository().saveEntry(entry);
      const summaries = EntrySummaryRepository();
      await summaries.saveSummary(const EntrySummaryService().buildSummary(entry, []));
      const draft = '也许你留意的是她说的「自己确认」。';
      final client = _AgentClient([{'day_summary': {
        'title': '自己确认', 'analysis': draft, 'anchor': entry.content,
        'hypothesis_key': 'checking_with_children',
        'anchor_thread': {'type':'event','name':'确认','increment_type':'new','context':'请孩子确认'}
      }}])..readingError = const AiClientException('HTTP 500', retryable: false);
      await DiaryAnalysisService(client: client).analyzeEntry(entry);
      final saved = (await summaries.getSummary(entry.id))!;
      expect(saved.dayNarrative, draft);
      expect(saved.dayProposal!.sources.first.entryId, entry.id);
    });

    test('day analysis needs no separate tension request and keeps grounded increments', () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(id:'two-scenes',content:'小红拿铅笔把日期改了。\n我见面先问吃没吃饭。');
      await const DiaryRepository().saveEntry(entry);
      const summaries = EntrySummaryRepository();
      await summaries.saveSummary(const EntrySummaryService().buildSummary(entry, []));
      final client = _AgentClient([
        {'day_summary':{'title':'从问吃饭开始','analysis':'小红拿铅笔把日期改了，见面时你先问吃没吃饭。',
          'anchor':'我见面先问吃没吃饭','hypothesis_key':'start_with_care',
          'anchor_thread':{'type':'pattern','name':'开场白','increment_type':'new','context':'问吃饭'}},
         'thread_increments':[
           {'type':'relationship','name':'小红','increment_type':'new','quote':'小红拿铅笔把日期改了','context':'日期更正'},
           {'type':'event','name':'虚构','increment_type':'new','quote':'捏造的事实','context':'忽略'},
         ]},
      ]);
      await DiaryAnalysisService(client:client).analyzeEntry(entry);
      final saved = (await summaries.getSummary(entry.id))!;
      expect(saved.dayAnalysisText, '小红拿铅笔把日期改了，见面时你先问吃没吃饭。');
      expect(saved.dayProposal!.threadIds, hasLength(2));
      expect(saved.dayProposal!.sources.any((s)=>s.quote.contains('小红')), isTrue);
      expect(client.prompts, hasLength(1));
    });

    test('profile scope holds excerpts fixed without leaking the original reading', () async {
      final catalog = [
        for (var i = 1; i <= 4; i++)
          {'entry_id': 'entry$i', 'evidence_id': 'E$i', 'date': '2025-01-0$i',
            'quote': '开头', 'scene': '开头和结果$i', 'threads': ['旧标签']},
      ];
      final draft = jsonEncode({'observations': [
        for (final ids in [['E3'], ['E1', 'E4'], ['E2', 'E3', 'EX']])
          {'form': 'narrative', 'text': '旧读法', 'evidence_ids': ids}
      ]});
      final inputs = <Map>[];
      final trial = await NarrativeSampleService.compareProfileScope(
          '旧标签\n原文证据：${jsonEncode(catalog)}', draft, (input) async {
        expect(input, isNot(contains('旧')));
        expect(input, isNot(contains('entry')));
        inputs.add(jsonDecode(input) as Map);
        return '{}';
      });
      expect(trial['groups'], hasLength(2));
      expect(inputs, hasLength(4));
      for (final pair in [inputs.take(2), inputs.skip(2)]) {
        expect(pair.first['selection'], pair.last['selection']);
        final subset = pair.singleWhere((input) => input['records'].length < 4);
        final all = pair.singleWhere((input) => input['records'].length == 4);
        expect(subset['records'], (all['records'] as List)
            .where((row) => subset['selection'].contains(row['id'])).toList());
        expect(subset['records'].first['original'], startsWith('开头和结果'));
      }
    });

    test('profile voice comparison reuses identical input even with a single record', () async {
      final result = await NarrativeSampleService.compareProfileScope(
          '\n原文证据：[{"evidence_id":"E1","quote":"原话"}]',
          '{"observations":[{"form":"narrative","evidence_ids":["E1"]}]}',
          (input) async => input, direct: (input) async => input);
      final group = (result['groups'] as List).single as Map;
      expect(group['selected'], isNotNull);
      expect(group['direct'], group['selected']);
      expect(group.containsKey('full'), isFalse);
    });

    test('fixed profile trial reads matching scenes once and never imports old conclusions', () async {
      final entry = _entry(id:'a',content:'她问要不要等，后来自己先走了。\n这一段与问题无关。');
      final client = _AgentClient([
        {'question':'谁先走了？','answer':'她','quotes':['后来自己先走了。']},
        {'text':'甲'},{'text':'乙'},
      ]);
      final sources = [
        {'entry_id':'a','quote':'她问要不要等','text':'旧判断'},
        {'entry_id':'a','quote':'自己先走了'},
      ];
      await expectLater(NarrativeSampleService.fixedProfileScenes(client,{'a':entry},
          [...sources,{'entry_id':'a','quote':'后来等到了'}]),throwsFormatException);
      expect(client.prompts,isEmpty);
      final result = await NarrativeSampleService.fixedProfileScenes(client,{'a':entry},sources);
      expect(((result['experiment'] as Map)['reading'] as Map)['answer'],'她');
      expect(client.prompts,hasLength(3));
      expect(client.systemPrompts.skip(1).toSet(),hasLength(1));
      expect(client.prompts.where((s)=>s.contains('谁先走了')),hasLength(1));
      expect(client.prompts.skip(1).every((s)=>s.endsWith(client.prompts.first)),isTrue);
      final row = (jsonDecode(client.prompts.first) as List).single as Map;
      expect(row.keys,unorderedEquals(['date','original']));
      expect(row['original'],'她问要不要等，后来自己先走了。');
      expect(client.prompts.join(),isNot(contains('旧判断')));
    });

    test('isolated profile audit sees only cited paragraphs and leaves sound drafts alone', () async {
      final entry = _entry(id:'a',content:'她说不来了。后来她到了。\n隔壁在修窗。');
      final selected = [{'entry_id':'a','quote':'她说不来了。'}];
      final client = _AgentClient([
        {'issues':[]},
        {'issues':[{'span':'没有来','reason':'后来到了'}]},
        {'text':'她后来到了。'},
      ]);
      Future<Map> run(String draft) async => (await NarrativeSampleService.fixedProfileScenes(
          client,{'a':entry},selected,draft:draft))['experiment'] as Map;
      await expectLater(run('  '), throwsFormatException);
      expect((await run('她后来到了。'))['revised'],'她后来到了。');
      expect(client.prompts,hasLength(1));
      final changed = await run('她没有来。');
      expect(changed['draft'],'她没有来。');
      expect(changed['revised'],'她后来到了。');
      expect(client.prompts,hasLength(3));
      for (final prompt in client.prompts) {
        expect(prompt,contains('后来她到了'));
        expect(prompt,isNot(contains('修窗')));
      }
    });

    test('lean profile replay keeps scenes and corrections without thread interpretations', () {
      const prompt = '保留开头\n线索索引只帮助定位，不给正文提供事实：'
          '{"T":{"name":"旧解释"},"U":{"user_verdicts":["原文限定"]}}\n核对要求'
          '\n原文证据：[{"entry_id":"a","date":"2025-05-01","evidence_id":"E5",'
          '"quote":"等车","scene":"等车，后来走回家。","threads":["T"],'
          '"shared_before":"小余说她已经出门。",'
          '"same_scene_refs":[{"threads":["U"],"evidence_id":"E8","entry_id":"b","date":"2025-06-01",'
          '"certificates_by_thread":{"U":{"version":9,"lifecycle_at_time":"seed"}}}],'
          '"certificates_by_thread":{"T":{"version":7,"lifecycle_at_time":"active"}}}]';
      final lean = NarrativeSampleService.compactProfileInput(prompt);
      expect(lean, startsWith('保留开头\n核对要求\n原文证据：'));
      expect(lean, isNot(contains('旧解释')));
      expect(lean, isNot(contains('version')));
      final row = (jsonDecode(lean.split('原文证据：').last) as List).single;
      expect(row['scene'], '等车，后来走回家。');
      expect(row['stages'], ['active']);
      expect(row['shared_before'], '小余说她已经出门。');
      expect(row['same_scene_refs'], [
        {'evidence_id':'E8','entry_id':'b','date':'2025-06-01','stages':['seed']},
      ]);
      expect(row['U'], ['原文限定']);
    });

    test('profile trial changes only pair hints and skips an empty comparison', () async {
      const material = '\n原文证据：[{"quote":"候选原文组合：保留原文"}]';
      const prompt = '目录\n候选原文组合：[["E1","E2"]]\n写作要求$material';
      final calls = <String>[];
      Future<String> write(String input) async {
        calls.add(input);
        return input;
      }
      final result = await NarrativeSampleService.compareProfilePairs(prompt, write);
      expect(calls, hasLength(2));
      expect(result['paired'], prompt);
      expect(result['free'], '目录\n写作要求$material');
      calls.clear();
      final empty = await NarrativeSampleService.compareProfilePairs(
          '目录\n候选原文组合：[]$material', write);
      expect(empty['skipped'], isNotNull);
      expect(calls, hasLength(1));
    });

    test('tone replay changes only voice and preserves source and selection', () async {
      final prompts = <String>[];
      final inputs = <String>[];
      Future<String> call(String prompt, String input) async {
        prompts.add(prompt);
        inputs.add(input);
        return jsonEncode({'reading': prompt.contains('作为读者') ? '乙' : '甲'});
      }
      final result = await NarrativeSampleService.compareDayTone(
          '前文。后来。', ['后来。'], call);
      expect(inputs, hasLength(2));
      expect(inputs.toSet(), hasLength(1));
      expect(jsonDecode(inputs.first), {'today': '前文。后来。', 'quotes': ['后来。']});
      expect(result['readings'], {'reply': '甲', 'reread': '乙'});
      expect(result['order'], unorderedEquals(['reply', 'reread']));
      expect(prompts.first.split('\n')..removeAt(1),
          prompts.last.split('\n')..removeAt(1));
      for (final invalid in [<String>[], [''], ['猜测']]) {
        await expectLater(NarrativeSampleService.compareDayTone(
            '前文。后来。', invalid, call), throwsFormatException);
      }
      expect(prompts, hasLength(2));
    });

    test('surroundings trial varies only whole paragraphs with verified quotes', () async {
      final entry = _entry(id:'groups', content:'# 标题\n先到。\n旁白。\n后来才知道。');
      final writers = <Map>[];
      final prompts = <String>{};
      final result = await NarrativeSampleService.compareDaySurroundings(
          entry, (system, data) async {
        final input = jsonDecode(data) as Map;
        if (!input.containsKey('quotes')) {
          expect(input, {'1':'先到。','2':'旁白。','3':'后来才知道。'});
          return '{"picks":[{"quote":"才知道","ids":[3,"1",3]}]}';
        }
        writers.add(input);
        prompts.add(system);
        return '{"reading":"回话"}';
      });
      expect(result['order'], unorderedEquals(['full','selected']));
      expect(prompts, hasLength(1));
      expect(writers, unorderedEquals([
        {'quotes':['才知道'],'today':['先到。','旁白。','后来才知道。']},
        {'quotes':['才知道'],'today':['先到。','后来才知道。']},
      ]));
      for (final ids in [[1],[3,4],[1,2,3]]) {
        var calls = 0;
        await expectLater(NarrativeSampleService.compareDaySurroundings(
            entry, (_,data) async {
          calls++;
          return jsonEncode({'picks':[{'quote':'才知道','ids':ids}]});
        }), throwsFormatException);
        expect(calls, 1);
      }
    });

    test('period replay refuses partial and out-of-period evidence before calling AI', () async {
      final client = _AgentClient([]);
      for (final source in ['我去了', '去年去了海边。']) {
        await expectLater(NarrativeSampleService.replayPeriod(client,
          NarrativeSampleKind.month, '2025-03', [
            _entry(id: 'a', date: DateTime(2025, 3, 8), content: '我去了河边。'),
            _entry(id: 'b', date: DateTime(2024, 3, 8), content: '去年去了海边。'),
          ], {'text': '你去了海边。', 'sources': [source]}), throwsFormatException);
      }
      expect(client.prompts, isEmpty);
    });

    test('hollow reread uses the same draft and only delivered passages', () async {
      final client = _AgentClient([{'answer':'你记下了一个停顿。'}]);
      const draft = '后来你总会停一下。';
      final pages = [{'ref':'B1','date':'2025-01-01','parts':['我停了一下。']}];
      final repeats = [{'ref':'R1','parts':['我抬头看。']}];
      expect(await NarrativeSampleService.rereadHollow(client,'聊聊',draft,null), contains('skipped'));
      expect(client.prompts, isEmpty);
      final trial = await NarrativeSampleService.rereadHollow(client,'聊聊',draft,
          {'sampled_diaries':pages,'undated_repeats':repeats,'instruction':'old'});
      expect(jsonDecode(client.prompts.single), {
        'question':'聊聊','draft':draft,'pages':pages,'repeats':repeats});
      expect(jsonDecode(trial['response'] as String)['answer'],'你记下了一个停顿。');
    });

    test('annual planning carries only source-local highlights to both writers', () {
      final plan = PeriodEditor.originalGroups([
        {'refs':['E1','E2'], 'text':'我原来怕搬家。'},
        {'ref':'D3', 'text':'搬走以后，最想念的是隔壁的琴声。'},
      ], [
        {'refs':['E2','D3','bad'], 'purpose':'我想搬回去', 'highlights':[
          {'ref':'E2','quote':'怕搬家'},
          {'ref':'D3','quote':'怕搬家'},
          {'ref':'D3','quote':'琴声','why':'我想搬回去'},
          {'ref':'D3','quote':'想搬回去'},
        ]},
        {'refs':['bad']},
      ]);
      expect(plan, {'arc':[{'refs':['E2','D3'],'highlights':[
        {'ref':'E2','quote':'怕搬家'}, {'ref':'D3','quote':'琴声'},
      ]}]});
    });

    test('one scene keeps highlights from several anchors and groups', () {
      const text = '他没来。后来他到了。';
      final plan = PeriodEditor.originalGroups([
        {'refs':['E1','E2'], 'text':text},
        {'ref':'D1', 'text':'他没来。后来她到了。'},
      ], [
        {'refs':['E1','E2'], 'highlights':[
          {'ref':'E2','quote':'后来他到了。'},
          {'ref':'E1','quote':'他没来。'},
          {'ref':'E2','quote':'她到了'},
        ]},
        {'refs':['E2','D1'], 'highlights':[
          {'ref':'E2','quote':'他没来。'},
          {'ref':'D1','quote':'她到了'},
        ]},
      ]);
      expect(PeriodEditor.sceneHighlights(plan['arc'] as List, {
        'E1':{'text':text}, 'E2':{'text':text},
        'D1':{'text':'他没来。后来她到了。'},
      }), {text:{'他没来。','后来他到了。'}, '他没来。后来她到了。':{'她到了'}});
    });

    test('annual reading varies availability without exposing planner claims or order', () {
      final input = <Map<String,Object>>[
          {'refs':['E1','E3'],'text':'她记了三条。','repeated_text':true,'shared_before':'妈妈来了。'},
          {'refs':['E2'],'text':'别的事。'},
          {'ref':'D7','text':'留下纸片。','why':'她担心忘记'},
      ];
      expect(PeriodEditor.selectionInput(input), [
        {'ref':'E1','text':'她记了三条。','repeated_text':true,'shared_before':'妈妈来了。'},
        {'ref':'E2','text':'别的事。'},
        {'ref':'D7','text':'留下纸片。'},
      ]);
      final rows = PeriodEditor.selectionInput(input);
      final pools = PeriodEditor.readingPools([...rows, {'ref':'D9','text':'她记了三条。'}], {'arc':[
        {'refs':['D7','D9','unknown'],'purpose':'guess'}
      ]});
      expect(pools['all'],rows);
      expect(pools['selected'],[rows.first,rows.last]);
      expect(PeriodEditor.readingPools(rows,null).keys,['all']);
      expect(PeriodEditor.nearbyPages([
        {'ref':'A','text':'阿青和阿明在场。'},
        {'ref':'B','text':'阿青写字，阿明读书。'},
        {'ref':'C','text':'阿云来了。','why':'阿明'},
      ],{'阿青','阿明','阿云','阿','未出现'}), [['A','B']]);
      final pair = [rows.first,rows.last];
      final check = {'index':0,'same_person':true,'quotes':['记了三条','留下纸片'],'difference':'记录'};
      List<List<String>> accepted(List<Map> checks) => PeriodEditor.supportedPeers([pair],{'pairs':checks});
      expect(accepted([check]),[['E1','D7']]);
      expect(accepted([check,check]),isEmpty);
      expect(accepted([{...check,'same_person':false}]),isEmpty);
      expect(accepted([{...check,'quotes':['留下纸片','记了三条']}]),isEmpty);
      expect(accepted([{...check,'difference':''}]),isEmpty);
      expect(PeriodEditor.readingPools(rows,{'arc':[{'refs':['E1','E2','D7']}]}).keys,['all']);
    });

    test('period revision trial varies reviewer explanation only', () async {
      final calls = <Map>[];
      final input = jsonEncode({
        'originals': [{'text': '只写过一次。', 'recorded': '2025-06-01'}],
        'draft': [{'index': 0, 'refs': [0], 'text': '从此如此。', 'scope': '只看这篇'}],
        'tasks': [{'index': 0, 'kind': 'fact', 'claim': '从此',
          'issue': '一次写成长期', 'suggestion': '去掉时间判断'}],
      });
      final result = await NarrativeSampleService.compareRevision(input, (raw) async {
        calls.add(jsonDecode(raw) as Map);
        return raw == input ? 'normal output' : 'trial output';
      });
      expect(result['full'], 'normal output');
      expect(result['located'], 'trial output');
      expect(calls, hasLength(2));
      final limited = calls[(result['order'] as List).indexOf('located')];
      expect(limited, {...jsonDecode(input) as Map,
        'tasks': [{'index': 0, 'kind': 'fact', 'claim': '从此'}]});
      expect(jsonEncode(calls), isNot(contains('output')));
      final failed = await NarrativeSampleService.compareRevision(input, (raw) async {
        if (raw != input) throw const FormatException('trial failed');
        return 'normal output';
      });
      expect(failed['full'], 'normal output');
      expect(failed['trial_error'], contains('trial failed'));
    });

    test('fixed annual writers see identical verified scenes without a draft', () async {
      final client = _AgentClient([{'paragraphs': []}, {'paragraphs': []}]);
      const first = '他对我说“你去”。', second = '他在家等。';
      final row = _entry(id:'a', date:DateTime(2025,3,3), content:'$first\n早上。\n$second');
      final other = _entry(id:'b', date:DateTime(2025,4,3), content:'$second\n$first');
      final extra = _entry(id:'c', date:DateTime(2025,5,3), content:'$first\n好久了。');
      final sample = await NarrativeSampleService.replayPeriod(client, NarrativeSampleKind.year,
          '2025', [row, other, extra], {'sources':[first, '好久了。', second], 'text':'旧稿不要传给作者'}, mode:'pages');
      expect(client.prompts, hasLength(2));
      final order = (sample['experiment'] as Map)['order'] as List;
      Map input(String arm) => jsonDecode(client.prompts[order.indexOf(arm)]) as Map;
      expect(client.systemPrompts.toSet(), {PeriodEditor.annualPages});
      expect(client.prompts, everyElement(isNot(contains('旧稿'))));
      final linked = input('pages');
      final standard = input('current');
      expect(linked['pages'], [standard['pages'][0], standard['pages'][2], standard['pages'][1]]);
      expect(client.prompts, everyElement(isNot(contains('早上'))));
      final pages = [for (final page in standard['pages'] as List) Map<String,Object>.from(page as Map)];
      expect(PeriodEditor.nearbyCopies([row, row], pages), pages);
      expect(PeriodEditor.nearbyCopies([row, other, extra,
        _entry(id:'d',content:'$second\n甲\n乙\n$first')], pages), pages);
      expect(PeriodEditor.nearbyCopies([row, other], [...pages, ...pages]), [...pages, ...pages]);
      expect(PeriodEditor.nearbyCopies([row, other, extra,
        _entry(id:'e',content:'$second\n$first')], pages), [pages[2],pages[0],pages[1]]);
    });

    test('one broken period completion does not discard the other arm', () async {
      final client = _AgentClient([const FormatException('invalid'), {'text':'ok'}]);
      final result = await NarrativeSampleService.freshPeriod(client,
          PeriodEditor(client, true, []), '2025', [{'text':'她说等一下。'}]);
      final order = result['order'] as List;
      expect((result[order.first] as Map)['error'], contains('invalid'));
      expect((result[order.last] as Map)['text'], 'ok');
      expect(client.prompts, hasLength(2));
    });

    test('comparison retries an unavailable decision with exactly the same two drafts', () async {
      final decision = {'choices':[{'index':0,'prefer':'after','grounded':true,
        'preserves_quality':true,'gain':'保留了打算','remaining_errors':[]}]};
      for (final failure in <Object>[const FormatException('private'), {'choices':[]},
        const AiClientException('private',kind:AiClientErrorKind.connection)]) {
        final client = _AgentClient([failure,decision]);
        final editor = PeriodEditor(client,true,[]);
        final keep = await editor.compare([{'text':'已经取了','refs':[0]}],
            [{'text':'打算取票'}], {0:'你打算取票'}, {});
        expect(keep,{0});
        expect(client.prompts,hasLength(2));
        expect(client.prompts.toSet(),hasLength(1));
        final attempts = editor.trace('')['comparison'] as List;
        expect(attempts.first['retry'],true);
        expect(attempts.last['accepted'],[0]);
        expect(jsonEncode(attempts),isNot(contains('private')));
      }
    });

    test('comparison respects a rejection, retry delay, terminal error and retry limit', () async {
      for (final responses in <List<Object>>[
        [{'choices':[{'index':0,'prefer':'before','gain':'改错了'}]}],
        [const AiClientException('private',retryable:false)],
        [const AiClientException('private',retryAfter:Duration(minutes:1))],
        [const FormatException(),const FormatException()],
      ]) {
        final count = responses.length;
        final client = _AgentClient(responses);
        final editor = PeriodEditor(client,true,[]);
        expect(await editor.compare([{'text':'已经取了','refs':[0]}],
            [{'text':'打算取票'}], {0:'你打算取票'}, {}), isEmpty);
        expect(client.prompts,hasLength(count));
        expect(editor.trace('')['comparison'],hasLength(count));
      }
    });

    test('each comparison quote must occur in this passage’s own sources', () async {
      final citations = [
        '我打算取票。\r\n\n  她改了去程。', '我打算取票。\n她退票了。',
        '我打算取票。\n他来接我。', '我打算取票。她改了去程。',
        '把“已取票”改回原文“我打算取票。”',
        '把“已取票”改回原文“我已经取票。”',
        '原文“我打算取票。”和“他来接我。”',
        '原文“我打算取票。”和“旧稿里没有的话”',
        '原文“我打算取票”',
        '原文“我打算取票。”和“她退票了。',
      ];
      final client = _AgentClient([{'choices':[
        for (final (i, citation) in citations.indexed) {
          'index':i, 'prefer':'after', 'grounded':true, 'preserves_quality':true,
          'gain':'分清两人的行动', 'remaining_errors':[], 'evidence':citation,
          'before_errors':['你已取票。'],
        }
      ]}]);
      final editor = PeriodEditor(client, false, []);
      expect(await editor.compare([
        for (final i in citations.asMap().keys) {'index':i,'text':'你已取票。','refs':[0,1]},
      ], [{'text':'我打算取票。'}, {'text':'她改了去程。'}, {'text':'他来接我。'}],
          {for (final i in citations.asMap().keys) i:'你打算取票，她改了去程。'}, {}), {0,4});
    });

    test('period comparison locates voice objections in edits and preserves factual reasons', () async {
      for (final annual in [false, true]) {
        final client = _AgentClient([{'choices':[
          for (var i = 0; i < 3; i++) {
            'index':i, 'prefer':'after', 'grounded':true, 'preserves_quality':true,
            'gain':'分清了人物',
            if(i == 0) 'before_errors':['误写为已经取票'],
            'remaining_errors':[if (i == 1) '我去取了票。', if (i != 0) '把打算写成结果'],
          }
        ]}]);
        final editor = PeriodEditor(client, annual, []);
        final keep = await editor.compare([
          for(var i=0;i<3;i++) {'index':i,'text':'旧稿','refs':[0]},
        ], [{'text':'我打算取票。'}], {0:'你打算取票。',1:'我去取了票。',2:'你去取了票。'}, {});
        expect(keep, {0});
        final reasons = editor.trace('')['comparison'].single['reasons'];
        expect(editor.trace('')['comparison'].single['before_errors'], {'0':['误写为已经取票']});
        expect(reasons['1'], contains('我去取了票。'));
        expect(reasons['1'], contains('把打算写成结果'));
        expect(reasons['2'], '把打算写成结果');
      }
    });

    test('review locates nested quotes without accepting a changed claim', () async {
      const sentence = '你把“周五能来”写进通知。';
      const lookup = PeriodEditor.locateReviewClaim;
      const draftText = '说要买票。过了一阵。已经取票了。';
      expect(lookup(draftText, '买票……已经取票', withinClaim: true),
          '买票。过了一阵。已经取票');
      for (final fragment in ['取票……买票', '买票……已经退票', '买票、取票', '票……取票', '……取票']) {
        expect(lookup(draftText, fragment, withinClaim: true), isNull);
      }
      expect(lookup(draftText,'说要买票。……已经取票了。',changed:'已经取票'), '已经取票了。');
      for(final clipped in ['已经取票了。……说要买票。','答应买票。……已经取票了。','说要买票。……取票了。']) {
        expect(lookup(draftText, clipped, changed:'已经取票'),isNull);
      }
      expect(lookup(draftText + draftText,'说要买票。……已经取票了。',changed:'已经取票'),isNull);
      expect(lookup('开头。$sentence', '“你把‘周五能来’写进通知。'), sentence);
      expect(lookup(sentence, '你把「周五能来」写进通知。'), sentence);
      expect(lookup(sentence, '“你把‘周五不能来’写进通知。”'), isNull);
      expect(lookup(sentence, '她把‘周五能来’写进通知。'), isNull);
      expect(lookup(sentence + sentence, '你把‘周五能来’写进通知。'), isNull);
      for (final single in [false,true]) {
        final client = _AgentClient([
          if (!single) {'issues':[{'index':0,'claim':'“你把‘周五能来’写进通知。','issue':'写通知的是别人'}]},
          {'issues':[
            {'index':0,'kind':'fact','claim':'你把‘周五能来’写进通知。','issue':'写通知的是别人'},
            {'index':0,'kind':'fact','claim':'写进通知','issue':'另一处错误'},
          ]},
          {'edits':[]},
        ]);
        final editor = PeriodEditor(client, false, []);
        await editor.review([{'index':0,'text':sentence,'refs':[0]}],
            [{'text':'他写了通知。'}], singleReview:single);
        expect(editor.issues.map((e)=>e['claim']), [sentence,'写进通知']);
        expect(jsonDecode(client.prompts.last)['tasks'][0]['claim'], sentence);
      }
    });

    test('both reviews forward a grounded full span for an abbreviated objection', () async {
      const sentence = '只有这一句。过了两分钟，没有等到回应就撤回了。';
      final report = {'issues': [
        {'index':0, 'kind':'fact', 'claim':sentence,
          'changed':'只有这一句……没有等到回应', 'issue':'消息条数与回应情况未写明'}
      ]};
      for (final single in [false, true]) {
        final client = _AgentClient([
          report,
          if (!single) {'issues':[]},
          {'edits':[]},
        ]);
        final editor = PeriodEditor(client, false, []);
        await editor.review([{'index':0,'text':sentence,'refs':[0]}],
            [{'text':'他发了一条消息，两分钟后撤回。'}], singleReview:single);
        expect(editor.issues.single['changed'], '只有这一句。过了两分钟，没有等到回应');
        expect(jsonDecode(client.prompts.last)['tasks'][0]['claim'], sentence);
      }
    });

    test('short annual review keeps scope and falls back only if necessary', () async {
      for (final fail in [false, true]) {
        final client = _AgentClient([
          if (fail) const AiClientException('offline') else {'issues':[]},
          if (fail) {'reviews':[{'index':0, 'issues':[]}]},
        ]);
        final editor = PeriodEditor(client, true, []);
        await editor.finish([
          {'index':0, 'text':'你写下「明天再说」。', 'literal_quotes':true,
            'refs':[0], 'scope':'只谈这句留言'},
        ], [{'text':'明天再说。'}], {}, singleReview:true);
        expect(client.prompts.length, fail ? 2 : 1);
        expect(jsonDecode(client.prompts.first)['draft'][0]['scope'], '只谈这句留言');
        if (fail) expect(client.systemPrompts.last, PeriodEditor.pairedFacts);
      }
    });

    test('revision sees only disputed scenes, keeping paragraph indices and shared refs', () async {
      final client = _AgentClient([
        {'issues': [
          {'index':1, 'kind':'fact', 'claim':'你买了票。', 'issue':'只问了票价'},
          {'index':3, 'kind':'fact', 'claim':'当天就出发了。', 'issue':'没说出发'},
        ]},
        {'edits':[{'index':3,'text':'你问了票价。'}]},
      ]);
      final draft = <Map<String,Object>>[
        {'index':0,'text':'修车。','refs':[1]},
        {'index':1,'text':'你买了票。','refs':[2,0],'scope':'只说火车'},
        {'index':2,'text':'回家。','refs':[1],'locked':true},
        {'index':3,'text':'当天就出发了。','refs':[2]},
      ];
      final edits = await PeriodEditor(client,true,[]).review(draft, [
        {'text':'去车站。'}, {'text':'骑车回家。'}, {'text':'问了票价。'},
      ], singleReview:true);
      expect(jsonDecode(client.prompts.first)['draft'],draft);
      final request = jsonDecode(client.prompts.last);
      expect(request['draft'], [
        {...draft[1],'refs':[0,1]}, {...draft[3],'refs':[0]},
      ]);
      expect(request['originals'], [{'text':'问了票价。'},{'text':'去车站。'}]);
      expect(draft[1]['refs'],[2,0]);
      expect(edits, {3:'你问了票价。'});
    });

    test('only literal excerpts go back to the author when reviewers miss a paraphrase', () async {
      const source = '她说有空就来。';
      const draft = '你记下「她说周五就来」，也记下「有空」。';
      for (final (literal, scoped) in [(true, false), (true, true), (false, false)]) {
        final client = _AgentClient([
          {'issues':[]},
          if (literal) {'edits':[]},
        ]);
        final editor = PeriodEditor(client, false, []);
        final result = await editor.finish([
          {'index':0,'text':draft,'refs':[0],if (literal) 'literal_quotes':true,
            if (scoped) 'scope':'只用这句话'}
        ], [{'text':source}], {}, singleReview:true);
        expect(result.edits, isEmpty);
        expect(editor.writing.single, draft);
        expect(editor.issues.map((e) => e['claim']), literal ? ['「她说周五就来」'] : []);
        expect(client.prompts.length, literal ? 2 : 1);
        if (literal) {
          expect(client.systemPrompts.last, scoped ? editor.revisionPrompt : PeriodEditor.pairedRevision);
          expect(jsonDecode(client.prompts.last)['tasks'][0]['claim'], '「她说周五就来」');
        }
      }
    });

    test('reported speech keeps the speaker and listener through review', () async {
      const source = '她后来告诉我，她对弟弟说“我来接你”。我当时在上课。';
      const draft = '你对她说“我来接你”。那时你在上课。';
      const revision = '她说要去接弟弟。那时你在上课。';
      final client = _AgentClient([
        {'issues': [{'index': 0, 'claim': '你对她说“我来接你”。',
          'changed': '你对她说', 'issue': '说话的是她，听话的是弟弟'}]},
        {'issues': []},
        {'edits': [{'index': 0, 'text': revision}]},
        {'choices': [{'index': 0, 'prefer': 'after', 'grounded': true,
          'preserves_quality': true, 'gain': '分清转述者和当事人'}]},
      ]);
      final editor = PeriodEditor(client, true, []);
      final result = await editor.finish([
        {'index': 0, 'text': draft, 'refs': [0]},
      ], [{'text': source}], <int>{});
      expect(result.keep, {0});
      expect(result.edits[0], revision);
      expect(editor.writing.single, draft);
      for (final prompt in [PeriodEditor.annualPages, ...client.systemPrompts]) {
        expect(prompt, contains('说话人和听话人'));
        expect(prompt, isNot(contains('日记里的我对应回顾里的你')));
      }
      for (final input in client.prompts) {
        expect(input, contains(source));
      }
    });

    test('quoting shared context does not undo a corrected speaker', () async {
      const shared = '你喜欢她记得这件事。';
      const before = '你以为她喜欢蓝色。$shared';
      const after = '她以为你喜欢蓝色。$shared';
      final editor = PeriodEditor(_AgentClient([{'choices':[
        {'index':0, 'prefer':'after', 'grounded':true, 'preserves_quality':true,
          'gain':'改正了谁以为谁喜欢蓝色', 'before_errors':[shared],
          'remaining_errors':[], 'evidence':'她以为我喜欢蓝色。'},
      ]}]), false, []);
      expect(await editor.compare([
        {'index':0,'text':before,'refs':[0]},
      ], [{'text':'她以为我喜欢蓝色。我喜欢她记得这件事。'}], {0:after}, {}), {0});
      expect(editor.trace('')['comparison'].single['unchanged_errors'], {'0':shared});
    });

    test('only an unchanged old error can coexist with a verified improvement', () async {
      const claim = '他把伞递给你。';
      const source = '我把伞递给他。';
      const old = '你猜他会迟到。';
      for (final mode in ['partial','full','new','scope','unlocated','same','missing']) {
        final client = _AgentClient([
          {'issues': [{'index': 0, 'claim': claim, 'issue': '方向相反'}]},
          {'issues': []},
          {'edits': [{'index': 0, 'text': mode == 'full' ? '你把伞递给他。' : '你把伞递给他。$old'}]},
          {'choices': [{'index': 0, 'prefer': 'after', 'grounded': true,
            'preserves_quality': true, 'gain': '更正递伞方向',
            'before_errors': [if (mode != 'same') mode == 'unlocated' ? '他已迟到。' : claim,
              if (mode != 'full') old],
            if (mode != 'missing') 'remaining_errors': [if (mode == 'new') '增加新事实'],
          }]},
        ]);
        final editor = PeriodEditor(client, true, []);
        final result = await editor.finish([
          {'index': 0, 'text': claim + old, 'refs': [0], if (mode == 'scope') 'scope': '只说递伞'},
        ], [{'text': source}], <int>{});
        expect(result.keep.contains(0), ['partial', 'full', 'same'].contains(mode), reason: mode);
        if (result.keep.contains(0)) editor.adopted(0);
        expect(editor.pending.contains(0), mode != 'full');
        if (mode == 'partial' || mode == 'same') {
          expect(result.edits[0], '你把伞递给他。$old');
          expect(editor.pendingReason, contains(old));
          expect(editor.pendingReason, isNot(contains('方向相反')));
          expect(editor.trace('')['comparison'].single['unchanged_errors'], {'0': old});
        }
      }
    });

    test('reader audit separates impressions from the original diary', () async {
      const page = '我选了绿色的纸。她折了只船。';
      const prose = '她给你折了只绿船。';
      const claims = ['船是绿色的','船是给作者的','她折了船'];
      final client = _AgentClient([
        {'impressions':claims},
        {'checks':[
          {'index':0,'status':'unknown'},
          {'index':0,'status':'supported'},
          {'index':2,'status':'supported'},
        ]},
      ]);
      final result = await NarrativeSampleService.replayPeriod(client,
          NarrativeSampleKind.month, '2025-03',
          [_entry(id:'a', date:DateTime(2025,3,3), content:page)],
          {'text':prose,'sources':[page],'comparison':'reader'}, mode:'audit');
      final trial = result['experiment'] as Map;
      expect(client.prompts, hasLength(2));
      expect(jsonDecode(client.prompts.first), {'draft':prose});
      expect(jsonDecode(client.prompts.last), {'originals':trial['originals'],'impressions':claims});
      expect(client.prompts.last, isNot(contains(prose)));
      expect(trial['unchecked'], [0,1]);
      expect(trial['checks'], hasLength(3));
    });

    test('order observations alone never trigger rewriting or reach the reader', () async {
      final client = _AgentClient([{
        'links': [{'index':0, 'words':'以前', 'added':'待核的推测'}],
        'issues':[],
      }]);
      final editor = PeriodEditor(client, false, []);
      const body = '你现在自己走了。以前是两个人。';
      final result = await editor.finish([
        {'index':0,'text':body,'refs':[0,1]},
      ], [
        {'text':'这次我自己走。','recorded':'2025-03-21'},
        {'text':'我们一起走。','recorded':'2025-03-10'},
      ], {}, singleReview:true);
      expect(client.systemPrompts, [PeriodEditor.reviewPrompt]);
      expect(result.edits, isEmpty);
      expect(editor.pending, isEmpty);
      expect(editor.trace(body)['final'], body);
      expect(jsonEncode(editor.trace(body)), isNot(contains('待核的推测')));
    });

    test('detail audit changes only the reader, never the passages', () async {
      final links = [{'words':'随后','source':'只知道两篇的记录日期'}];
      final client = _AgentClient([for (var i=0; i<2; i++) {'issues':[], 'links':links}]);
      final result = await NarrativeSampleService.replayPeriod(client,
          NarrativeSampleKind.month, '2025-03',
          [_entry(id:'a', date:DateTime(2025,3,3), content:'我选了绿色的纸。她折了只船。')],
          {'text':'她给你折了只绿船。','sources':['我选了绿色的纸。她折了只船。'],
            'comparison':'details'}, mode:'audit');
      final trial = result['experiment'] as Map;
      final order = trial['order'] as List;
      expect(order, unorderedEquals(['current','details']));
      expect(client.systemPrompts[order.indexOf('current')], PeriodEditor.reviewPrompt);
      expect(client.systemPrompts[order.indexOf('details')], NarrativeSampleService.detailReview);
      expect(trial['links'], links);
      expect(trial['details'], isEmpty);
      expect(client.prompts.join(), isNot(contains('只知道两篇的记录日期')));
      expect(client.prompts, hasLength(2));
      expect(client.prompts.toSet(), hasLength(1));
      expect(jsonDecode(client.prompts.first)['draft'].single['text'], '她给你折了只绿船。');
      expect(trial.containsKey('lines'), isFalse);
    });

    test('fixed audit compares identical prose without running a writer', () async {
      final client = _AgentClient([{'issues':[]}, {'issues':[]}]);
      final result = await NarrativeSampleService.replayPeriod(client,
          NarrativeSampleKind.month, '2025-03',
          [_entry(id:'a', date:DateTime(2025,3,3), content:'约好下周。')],
          {'text':'你说「下周！好啊。」后来呢？\n你们约好下周一。','sources':['约好下周。']}, mode:'audit');
      final trial = result['experiment'] as Map;
      expect(trial['order'], unorderedEquals(['current','lines_review']));
      expect(trial['current'], isEmpty);
      expect(trial['lines_review'], isEmpty);
      expect(client.systemPrompts.toSet(), {PeriodEditor.reviewPrompt});
      expect(client.prompts, hasLength(2));
      final order = trial['order'] as List;
      final control = jsonDecode(client.prompts[order.indexOf('current')]);
      final lines = jsonDecode(client.prompts[order.indexOf('lines_review')]);
      expect(lines['draft'][0]['text'], ['你说「下周！好啊。」后来呢？','\n你们约好下周一。']);
      lines['draft'][0]['text'] = (lines['draft'][0]['text'] as List).join();
      expect(lines, control);
    });

    test('page trial restores source order without reassigning references', () async {
      final client = _AgentClient([{'text':'甲'}, {'text':'乙'}]);
      final date = DateTime(2025,3,3);
      final entries = [
        _entry(id:'a', date:date, content:'第一句\n第二句\n重复'),
        _entry(id:'b', date:date, content:'同日另一篇\n重复'),
      ];
      final result = await NarrativeSampleService.replayPeriod(client,
          NarrativeSampleKind.month, '2025-03', entries,
          {'text':'旧稿', 'sources':['第二句','同日另一篇','重复','第一句']}, mode:'pages');
      final trial = result['experiment'] as Map;
      expect(client.systemPrompts.toSet(), hasLength(1));
      expect(client.prompts, hasLength(2));
      final groups = trial['pages_input']['groups'] as List;
      expect([for (final g in groups) [for (final s in g['originals']) s['ref']]],
          [['4','1'],['2'],['3']]);
      expect(client.prompts, unorderedEquals([jsonEncode(trial['input']), jsonEncode(trial['pages_input'])]));
      final unchanged = await NarrativeSampleService.replayPeriod(client,
          NarrativeSampleKind.month, '2025-03', entries,
          {'text':'旧稿','sources':['第一句','第二句']}, mode:'pages');
      expect((unchanged['experiment'] as Map)['skipped'], isNotEmpty);
      expect(client.prompts, hasLength(2));
    });

    test('fixed model comparison varies only the selected configuration', () async {
      final client = _BadSelectionClient();
      AiClientConfig config(String name) => AiClientConfig(
          platform:'test', baseUrl:'', apiKey:'hidden-key', model:name);
      final result = await NarrativeSampleService.freshPeriod(client,
          PeriodEditor(client, false, []), '2025-03', [{'text':'她说等一下。'}],
          models:(current:config('first'), alternate:config('second')));
      expect(client.requests.map((e)=>e.model), unorderedEquals(['first','second']));
      expect(client.requests.map((e)=>e.input).toSet(), hasLength(1));
      expect(client.requests.map((e)=>e.system).toSet(), hasLength(1));
      expect(jsonEncode(result), isNot(contains('hidden-key')));
      expect(result['models'], {'current':'first','alternate':'second'});
    });

    test('annual model comparison uses the annual writer on identical pages', () async {
      final client = _BadSelectionClient();
      AiClientConfig config(String name) => AiClientConfig(
          platform:'test', baseUrl:'', apiKey:'hidden-key', model:name);
      final result = await NarrativeSampleService.freshPeriod(client,
          PeriodEditor(client, true, []), '2025', [{'text':'她说等一下。'}],
          annualModelComparison:true,
          models:(current:config('first'), alternate:config('second')));
      expect(result['order'], unorderedEquals(['current','alternate']));
      expect(client.requests.map((e)=>e.system).toSet(), {PeriodEditor.annualPages});
      expect(client.requests.map((e)=>e.input).toSet(), hasLength(1));
      expect(jsonDecode(client.requests.first.input)['pages'], [
        {'text':'她说等一下。','ref':'D1'},
      ]);
    });

    test('annual focus compares both readings on the same original pages', () async {
      final client = _AgentClient([{'paragraphs': []}, {'paragraphs': []}]);
      final response = await NarrativeSampleService.replayPeriod(
          client, NarrativeSampleKind.year, '2025',
          [_entry(id:'a', date:DateTime(2025,3,3), content:'她说等一下。\n我记下了那句话。')],
          {'text':'旧稿猜她是妹妹。','sources':['她说等一下。','我记下了那句话。']},
          mode:'focus');
      final result = response['experiment'] as Map;
      expect(result['order'], unorderedEquals(['current', 'focus']));
      expect(result['focusPromptHash'], hasLength(64));
      expect(NarrativeSampleService.focusReading, endsWith(PeriodEditor.annualPages));
      expect(result['promptHash'], isNot(result['focusPromptHash']));
      expect(result['inputHash'], hasLength(64));
      expect(client.systemPrompts, unorderedEquals([
        PeriodEditor.annualPages, NarrativeSampleService.focusReading,
      ]));
      expect(client.prompts.toSet(), hasLength(1));
      expect(client.prompts.first, isNot(contains('妹妹')));
      final pages = jsonDecode(client.prompts.first)['pages'] as List;
      expect(pages.map((p) => p['ref']), ['D1','D2']);
      expect(pages.map((p) => p['text']), ['她说等一下。','我记下了那句话。']);
    });

    test('reversing fresh sources moves the date and repeat flag with the text', () async {
      const single = '我出门时，窗台上的花开了。';
      const repeated = '明天想去看看新开的花店。';
      final entries = [
        for (final day in [1, 2, 3])
          _entry(id: 'e$day', date: DateTime(2025, 3, day),
              content: day == 2 ? single : repeated),
      ];
      final hashes = <String>{};
      final prompts = <String>{};
      for (final sources in [[single, repeated], [repeated, single]]) {
        final client = _AgentClient([{'text':'甲'}, {'text':'乙'}]);
        final result = await NarrativeSampleService.replayPeriod(client,
            NarrativeSampleKind.year, '2025', entries,
            {'text':'旧稿','sources':sources}, mode:'fresh');
        final experiment = result['experiment'] as Map;
        hashes.add(experiment['inputHash'] as String);
        prompts.add(experiment['promptHash'] as String);
        for (final input in client.prompts) {
          expect(jsonDecode(input)['entries'], [
            for (final (i, source) in sources.indexed)
              if (source == single) {'ref':'${i+1}','text':single,'date':'2025-03-02','location':'(2, 1)'}
              else {'ref':'${i+1}','text':repeated,'repeated_text':true},
          ]);
        }
      }
      expect(hashes, hasLength(2));
      expect(prompts, hasLength(1));
    });

    test('short review calendar distances reset at ambiguous sources', () {
      final scenes = <Map<String,Object>>[
        {'text':'a','recorded':'2024-02-28'},
        {'text':'b','recorded':'2024-03-01'},
        {'text':'c','recorded':'2024-03-02'},
        {'text':'d','recorded':'2024-03-02'},
        {'text':'e','repeated_text':true},
        {'text':'f','recorded':'2024-05-02'},
        {'text':'g','recorded':'2024-05-01'},
      ];
      PeriodEditor.markRecordGaps(scenes);
      expect(scenes.map((s)=>PeriodEditor.shortSource(s)['days_since_previous_record']),
          [null,2,1,0,null,null,null]);
    });

    test('revision replay isolates literal and interpretive concerns on the same draft', () async {
      final client = _AgentClient([for (var i=0;i<3;i++) {'edits':[{'index':0,'text':'别稿$i'}]}]);
      final result = await NarrativeSampleService.replayPeriod(client,
          NarrativeSampleKind.year, '2025',
          [_entry(id:'a',date:DateTime(2025,2,3),content:'他说过几天再看。')],
          {'text':'你记下「明天再看」。他决定了。','sources':['他说过几天再看。'],
            'comparison':'revision','checks':[
              {'claim':'「明天再看」','issue':'直引有误'},
              {'claim':'他决定了。','changed':'决定','issue':'并未决定'}
            ]}, mode:'audit');
      final order = (result['experiment'] as Map)['order'] as List;
      expect(order, unorderedEquals(['full','literal','paired']));
      expect(client.prompts[order.indexOf('paired')], client.prompts[order.indexOf('full')]);
      expect(client.systemPrompts[order.indexOf('literal')], client.systemPrompts[order.indexOf('full')]);
      expect(client.systemPrompts[order.indexOf('full')], PeriodEditor(client,true,[]).revisionPrompt);
      expect(client.systemPrompts[order.indexOf('paired')], isNot(PeriodEditor(client,true,[]).revisionPrompt));
      expect(jsonDecode(client.prompts[order.indexOf('literal')])['tasks'], hasLength(1));
      expect(client.prompts.join(), isNot(contains('别稿')));
    });

    test('referent replay holds sources and the exact objections fixed', () async {
      final client = _AgentClient([{'edits':[]}, {'edits':[]}]);
      final result = await NarrativeSampleService.replayPeriod(client,
          NarrativeSampleKind.year,'2025',
          [_entry(id:'one', date:DateTime(2025,1,1),content:'说要来看演出。\n见到了老朋友。')],
          {'comparison':'referents','text':'她来看演出了。',
           'sources':['说要来看演出。','见到了老朋友。'],
           'checks':[{'claim':'她来看演出了。','issue':'对象未经确认'}]},mode:'audit');
      final order = (result['experiment'] as Map)['order'] as List;
      expect(order, unorderedEquals(['full','referents']));
      expect(client.prompts.toSet(),hasLength(1));
      expect(client.systemPrompts[order.indexOf('referents')],NarrativeSampleService.referentPrompt);
      expect((result['experiment'] as Map)['referentsPromptHash'],
          sha256.convert(utf8.encode(NarrativeSampleService.referentPrompt)).toString());
    });

    test('multi-scene trial only adds the dates of repeated source paragraphs', () async {
      const a = '门开了。', b = '等到了。', c = '上楼。';
      for (final kind in [NarrativeSampleKind.month, NarrativeSampleKind.year]) {
        final client = _AgentClient([{'text':'甲'}, {'text':'乙'}]);
        final result = await NarrativeSampleService.replayPeriod(client, kind,
            kind == NarrativeSampleKind.month ? '2025-03' : '2025',
            [
              _entry(id:'a',date:DateTime(2025,3,9),content:'$a\n$b'),
              _entry(id:'b',date:DateTime(2025,3,1),content:'$c\n$a\n$a'),
              _entry(id:'c',date:DateTime(2024,3,2),content:a),
            ], {'text':'旧稿','sources':[c,a,b],'comparison':'provenance'}, mode:'fresh');
        final trial = result['experiment'] as Map;
        final changed = Map.of(trial['provenance_input'] as Map);
        expect(changed.remove(changed.keys.singleWhere((k) => k.startsWith('重复原段'))),
            {'2':['2025-03-01','2025-03-09']});
        expect(changed,trial['input']);
        expect(client.systemPrompts.toSet(),hasLength(1));
      }
    });

    test('pair experiment changes only same-period page counts', () async {
      const a = '门开了。', b = '等到了。';
      for (final reverse in [false, true]) {
        final client = _AgentClient([{'text':'甲'}, {'text':'乙'}]);
        final result = await NarrativeSampleService.replayPeriod(client,
            NarrativeSampleKind.month, '2025-03',
            [
              _entry(id:'a',date:DateTime(2025,3,1),content:'$a\n$a'),
              _entry(id:'b',date:DateTime(2025,3,1),content:'$a\r\n $b '),
              _entry(id:'c',date:DateTime(2025,3,2),content:'别的事。$b'),
              _entry(id:'d',date:DateTime(2025,2,2),content:b),
            ], {'text':'旧稿不能泄露','sources':reverse?[b,a]:[a,b],
            'comparison':'provenance'}, mode:'fresh');
        final trial = result['experiment'] as Map;
        final order = trial['order'] as List;
        expect(client.systemPrompts.toSet(),hasLength(1));
        final changed = jsonDecode(client.prompts[order.indexOf('provenance')]) as Map;
        expect((changed.remove('原段出处（篇数不代表事情发生次数）') as Map).values,
            reverse ? [0,1,1] : [1,0,1]);
        expect(changed,jsonDecode(client.prompts[order.indexOf('current')]));
        expect(client.prompts.join(),isNot(contains('旧稿不能泄露')));
      }
    });

    test('independent discoveries retain missing and ambiguous source matches', () async {
      final reply = {'text':'原稿', 'caution':'没有说明约好见面', 'ends':[
        {'quote':'看看','about':'没有验证的解释'},
        {'quote':'周末'}, {'quote':'下周'}, {'quote':''}, null,
      ]};
      final client = _AgentClient([reply,reply]);
      final result = await NarrativeSampleService.freshPeriod(client,
          PeriodEditor(client,true,[]), '2025',
          [{'text':'今晚来看看。'},{'text':'周末看看。'}]);
      expect(result['end_matches'], [[0,1],[1],[],[],[]]);
      expect(result['close'],reply);
      expect(client.prompts.join(), isNot(contains('没有说明约好见面')));
      expect(client.prompts.toSet(),hasLength(1));
    });

    test('question trial changes only draft visibility, including on one failed arm', () async {
      const source = '到了车站，车还没来。';
      const draft = '你错过了车。';
      final client = _AgentClient([
        FormatException('private response'),
        {'text':'车还没来。'},
      ]);
      final result = await NarrativeSampleService.replayPeriod(client,
          NarrativeSampleKind.month, '2025-03',
          [_entry(id:'a', date:DateTime(2025,3,3), content:source)],
          {'comparison':'question', 'text':draft, 'sources':[source],
           'checks':[{'issue':'不能给读者看'}]}, mode:'audit');
      final experiment = result['experiment'] as Map;
      final order = experiment['order'] as List;
      expect(order, unorderedEquals(['with_draft','without_draft']));
      expect(experiment['${order.first}_error'], 'FormatException');
      expect(experiment[order.last], '车还没来。');
      expect(client.prompts, hasLength(2));
      expect(client.systemPrompts[0], client.systemPrompts[1]);
      expect(experiment['question'], isNot(contains('车站')));
      for (final (i, arm) in order.indexed) {
        expect(jsonDecode(client.prompts[i]), {
          'originals':experiment['originals'], 'question':experiment['question'],
          if (arm == 'with_draft') 'draft':draft,
        });
      }
    });

    test('fresh authors never see the previous draft or each other', () async {
      for (final kind in [NarrativeSampleKind.month, NarrativeSampleKind.year]) {
        final client = _AgentClient([{'text':'第一次输出'}, {'text':'第二次输出'}]);
        final result = await NarrativeSampleService.replayPeriod(client,
            kind, kind == NarrativeSampleKind.year ? '2025' : '2025-03',
            [_entry(id:'a', date:DateTime(2025,3,3), content:'她说等一下。')],
            {'text':'妹妹说等一下。','sources':['她说等一下。']}, mode:'fresh');
        final arms = ((result['experiment'] as Map)['order'] as List).cast<String>();
        expect(arms, unorderedEquals(['current','close']));
        expect(client.systemPrompts[arms.indexOf('current')], startsWith(
            kind == NarrativeSampleKind.year ? '拾年短年记' : '拾年月度回顾'));
        final close = client.systemPrompts[arms.indexOf('close')];
        final control = client.systemPrompts[arms.indexOf('current')];
        expect(close, isNot(contains(control)));
        expect(close, isNot(contains('"scenes"')));
        expect(close, isNot(contains('"link"')));
        expect(close, contains('"ends"'));
        expect(close, contains('"about"'));
        expect(close, contains('"caution"'));
        expect(control, isNot(contains('"caution"')));
        expect(close, contains(kind == NarrativeSampleKind.year ? '这一年' : '这个月'));
        expect(close, contains('"refs"'));
        expect(control, contains('"refs"'));
        final experiment = result['experiment'] as Map;
        expect(experiment['closePromptHash'], sha256.convert(utf8.encode(close)).toString());
        expect(experiment['inputHash'], sha256.convert(utf8.encode(client.prompts.first)).toString());
        expect(experiment['closePromptHash'], isNot(experiment['promptHash']));
        expect(client.systemPrompts.any((s) => s.contains('"event"')), isFalse);
        expect(client.prompts, hasLength(2));
        expect(client.prompts.toSet(), hasLength(1));
        expect(client.prompts.first, contains('她说等一下。'));
        expect(client.prompts.first, isNot(contains('妹妹')));
        expect(client.prompts.first, isNot(contains('第一次输出')));
        expect(client.systemPrompts.toSet(), hasLength(2));
      }
    });

    test('live period failure cannot pass as an AI draft; offline trials remain readable', () {
      for (final kind in [NarrativeSampleKind.month, NarrativeSampleKind.year]) {
        final receipt = <String, Object>{
          'data_kind':'live',
          kind.name: {
            'generator':'local-fallback-v2',
            'status':{'state':'failed', 'message':'需要登录'},
          },
        };
        expect(NarrativeSampleService.periodSampleFailure(receipt, kind), '需要登录');
        expect(NarrativeSampleService.periodSampleFailure(
          {...receipt, 'data_kind':'simulated_outage'}, kind), isNull);
        expect(NarrativeSampleService.periodSampleFailure(
          {'experiment':{}}, kind), isNull);
        expect(NarrativeSampleService.periodSampleFailure(
          {kind.name:{'status':{'state':'completed'}}}, kind), isNull);
      }
    });

    test('month highlighting trial keeps context, order, scope and repeated text intact', () {
      final first = {'ref':'1','text':'天晚了。她说不等了。','repeated_text':true};
      final data = {'groups':[
        {'originals':[first]}, {'originals':[{'ref':'2','text':'风停了。'}]},
      ],'earlier':[{'highlights':['不属于本月的材料']}]};
      final plain = jsonEncode(data);
      first['highlights'] = ['不等了'];
      expect(NarrativeSampleService.withoutHighlights(jsonEncode(data)), plain);
      expect(NarrativeSampleService.withoutHighlights(plain), plain);
    });

    test('batch audit keeps both checks on their own sources and context', () async {
      final response = {'issues':[], 'reviews':[
        {'index':0, 'issues':[]}, {'index':1, 'issues':[]},
      ]};
      final client = _AgentClient([response, response]);
      final entries = [
        _entry(id:'a', date:DateTime(2025,3,1), content:'她说等一下。\n风停了。'),
        _entry(id:'b', date:DateTime(2025,3,2), content:'他到门口了。\n换了灯。'),
      ];
      Future<Map<String,Object>> run(int count) => NarrativeSampleService.replayPeriod(
        client, NarrativeSampleKind.year, '2025', entries,
        {'text':'她让你等等。','second':'他到了门口。','first_count':count,
         'sources':['她说等一下。','他到门口了。']}, mode:'batch');
      await expectLater(run(2), throwsFormatException);
      expect(client.prompts, isEmpty);
      final sample = (await run(1))['experiment'] as Map;
      expect(sample['order'], unorderedEquals(['context','paired']));
      expect(sample['paired_checked'], 2);
      expect(sample['context_checked'], 2);
      expect(sample['paired'], isEmpty);
      expect(sample['context'], isEmpty);
      expect(client.prompts, hasLength(2));
      expect(client.systemPrompts.toSet(), hasLength(2));
      for (final prompt in client.prompts) {
        final batch = jsonDecode(prompt) as List;
        expect(batch[0]['sources'].single['text'], '她说等一下。');
        expect(batch[1]['sources'].single['text'], '他到门口了。');
        expect(batch[0]['sources'].single['context'], ['风停了。']);
        expect(batch[1]['sources'].single['context'], ['换了灯。']);
      }
    });

    test('incomplete paired audit keeps located findings separate from complete arms', () async {
      final response = {'issues':[], 'reviews':[
        {'index':0, 'issues':[{'claim':'你拿了伞。','changed':'你拿','issue':'人物不同'}]},
      ]};
      final result = await NarrativeSampleService.replayPeriod(
        _AgentClient([response,response]), NarrativeSampleKind.year, '2025',
        [_entry(id:'a', date:DateTime(2025,3,1), content:'她拿了伞。\n天亮了。')],
        {'text':'你拿了伞。','second':'天亮了。','first_count':1,
         'sources':['她拿了伞。','天亮了。']}, mode:'batch');
      final experiment = result['experiment'] as Map;
      expect(experiment['paired_checked'], 1);
      expect(experiment['paired'], isNull);
      expect(experiment['paired_partial'].single['index'], 0);
    });

    test('author failure stays distinct from an unchanged draft without exposing API details', () async {
      for (final reply in <Object>[const AiClientException('private'), {'edits':[]}]) {
        final editor = PeriodEditor(_AgentClient([
          {'issues':[{'index':0,'kind':'fact','claim':'你走了。','changed':'你','issue':'人物不同'}]},
          reply,
        ]),false,[]);
        await editor.finish([{'index':0,'text':'你走了。','refs':[0]}],
          [{'text':'他走了。'}],{},singleReview:true);
        final revision = editor.trace('你走了。')['revision'] as Map;
        expect(revision['requested'],[0]);
        expect(revision['returned'],isEmpty);
        expect(revision['failure'],reply is Exception ? 'ai_serverResponse' : null);
        expect(jsonEncode(revision),isNot(contains('private')));
      }
    });

    test('per-passage check tracks partial coverage and rejects wrong locations', () async {
      final client = _AgentClient([{'reviews':[
        {'index':1,'issues':[
          {'index':0,'claim':'你帮她取票。','changed':'你帮她','issue':'方向反了'},
          {'claim':'你替他付钱。','changed':'替','issue':'另一段的句子'},
        ]},
        {'index':1,'issues':[]}, {'index':5,'issues':[]},
      ]}]);
      final editor = PeriodEditor(client, true, []);
      final count = await editor.checkFacts([
        {'index':0,'text':'你替他付钱。','refs':[0]},
        {'index':1,'text':'你帮她取票。','refs':[1]},
      ], [{'text':'我替他付钱。'},{'text':'她帮我取票。'}], paired:true);
      expect(count,1);
      expect(editor.issues.single['index'],1);
      expect(editor.issues.single['claim'],'你帮她取票。');
    });

    test('a single paragraph can swap both actor and object', () async {
      final client = _AgentClient([{'reviews':[
        {'index':0,'issues':[
          {'original':'我差点发错。','claim':'他差点发错。','changed':'他','issue':'发件人是作者'},
          {'original':'他摆好凳子。','claim':'他摆好杯子。','changed':'杯子','issue':'摆的是凳子'},
        ]},
      ]}]);
      final editor = PeriodEditor(client, true, []);
      expect(await editor.checkFacts([
        {'index':0,'text':'他差点发错。他摆好杯子。','refs':[0,1]},
      ], [{'text':'我差点发错。'},{'text':'他摆好凳子。'}]), 1);
      expect(editor.issues.map((i) => i['changed']), ['他','杯子']);
    });

    test('legacy findings do not certify paired review coverage', () async {
      final client = _AgentClient([
        {'issues':[]},
        {'issues':[{'index':0,'claim':'你送她回去。','changed':'你送她','issue':'方向反了'}]},
      ]);
      final editor = PeriodEditor(client,true,[]);
      for (var i = 0; i < 2; i++) {
        expect(await editor.checkFacts([
          {'index':0,'text':'你送她回去。','refs':[0]},
        ], [{'text':'她送我回去。'}]),0);
      }
      expect(editor.issues.single['changed'],'你送她');
    });

    test('two observations about one passage count once but retain the later finding', () async {
      final client = _AgentClient([{'reviews':[
        {'index':0,'issues':[]},
        {'index':0,'issues':[{'claim':'你送她回去。','changed':'你送她','issue':'方向反了'}]},
      ]}]);
      final editor = PeriodEditor(client,true,[]);
      expect(await editor.checkFacts([
        {'index':0,'text':'你送她回去。','refs':[0]},
      ], [{'text':'她送我回去。'}]),1);
      expect(editor.issues.single['changed'],'你送她');
    });

    test('reader-first comparison receives the same pair without the diagnosis', () async {
      final calls = <Map>[];
      final client = _PeriodSummaryAiClientService()
        ..onComparison = (pair) => calls.add(pair);
      Future<Map<String, Object>> judge(String claim) =>
          NarrativeSampleService.replayPeriod(client, NarrativeSampleKind.year, '2025',
            [_entry(id: 'a', date: DateTime(2025,3,3), content: '她说等一下。')],
            {'text':'妹妹说等一下。', 'after':'她说等一下。', 'sources':['她说等一下。'],
             'checks':[{'claim':claim,'issue':'没有交代身份'}]}, mode:'judge');
      await expectLater(judge('姐姐'), throwsFormatException);
      expect(calls, isEmpty);
      final experiment = (await judge('妹妹'))['experiment'] as Map;
      expect(experiment['order'], unorderedEquals(['reader','informed']));
      expect(calls, hasLength(2));
      final informed = calls.singleWhere((p) => p.containsKey('checks'));
      final independent = calls.singleWhere((p) => !p.containsKey('checks'));
      expect(Map.of(informed)..remove('checks'), independent);
      expect(independent['before'], '妹妹说等一下。');
      expect(independent['after'], '她说等一下。');
      for (final arm in experiment['order']) {
        expect(experiment[arm]['accepted'], [0]);
      }
      expect(client.authorCalls, 0);
    });

    test('blind period reading is independent and forwards only grounded notes', () async {
      final data = await NarrativeSampleService.replayPeriod(
          _PeriodSummaryAiClientService(), NarrativeSampleKind.month, '2025-03',
          [_entry(id: 'a', date: DateTime(2025,3,3), content: '她说等一下。')],
          {'text':'妹妹说等一下。', 'sources':['她说等一下。']}, mode: 'blind');
      final result = data['experiment'] as Map;
      expect(result['order'], unorderedEquals(['direct','independent']));
      expect(result['reading'], [{'index':0, 'phrase':'她说', 'limit':'只写了她'}]);
      expect(result['direct'], '妹妹说等一下。');
      expect(result['independent'], '她说等一下。');
    });

    test('failed replay control never erases the independent run or pretends to be a draft', () async {
      final data = await NarrativeSampleService.replayPeriod(
          _PeriodSummaryAiClientService()..invalidControl = true,
          NarrativeSampleKind.year, '2025',
          [_entry(id: 'a', date: DateTime(2025,3,3), content: '她说等一下。')],
          {'text':'妹妹说等一下。', 'sources':['她说等一下。']});
      final result = data['experiment'] as Map;
      expect(result['full_selected'], '妹妹说等一下。');
      expect(result['direct_error'], contains('FormatException'));
      for (final key in ['direct', 'direct_selected', 'check', 'direct_comparison']) {
        expect(result.containsKey(key), isFalse);
      }
    });

    test('fixed period replay compares the same draft even when review misses the error', () async {
      final data = await NarrativeSampleService.replayPeriod(
          _PeriodSummaryAiClientService(), NarrativeSampleKind.month, '2025-03',
          [_entry(id: 'a', date: DateTime(2025,3,3), content: '她说等一下。')],
          {'text':'妹妹说等一下。', 'sources':['她说等一下。']});
      final result = data['experiment'] as Map;
      expect(result['order'], unorderedEquals(['full','direct']));
      expect(result['directPromptHash'], matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(result['full'], '妹妹说等一下。');
      expect(result['full_selected'], result['full']);
      expect(result['full_comparison'], isEmpty);
      expect(result['direct_selected'], '她说等一下。');
      expect((result['direct_comparison'] as List).single['accepted'], [0]);
      expect(result['direct'], '她说等一下。');
      expect(result['direct_keep'], '说等一下');
      expect(result['direct_retained'], isTrue);
    });

    test('day input trial isolates selection, writing and draft exposure', () async {
      final systems = <String>[];
      final inputs = <Map>[];
      Future<String> call(String system, String data) async {
        systems.add(system);
        final input = jsonDecode(data) as Map;
        inputs.add(input);
        if (inputs.length == 1) return jsonEncode({'quotes': ['后一句']});
        return jsonEncode({'reading': input.keys.last});
      }
      final result = await NarrativeSampleService.compareDayInputs(
          '前一句。后一句。', '初稿', call);
      expect(inputs, hasLength(4));
      expect(inputs.first, {'today':'前一句。后一句。'});
      expect(systems.skip(1).toSet(), hasLength(1));
      expect(inputs.skip(1), unorderedEquals([
        {'today':'前一句。后一句。'},
        {'today':'前一句。后一句。','quotes':['后一句']},
        {'today':'前一句。后一句。','draft':'初稿'},
      ]));
      expect(result['readings'], {'source':'today','quotes':'quotes','draft':'draft'});
      expect(result['order'], unorderedEquals(['source','quotes','draft']));
      inputs.clear();
      await expectLater(NarrativeSampleService.compareDayInputs(
          '另一篇', '初稿', call), throwsFormatException);
      expect(inputs, hasLength(1));
    });

    test('day input trial identifies a provider failure without more calls', () async {
      var calls = 0;
      await expectLater(NarrativeSampleService.compareDayInputs(
          '原文', '初稿', (system, input) async {
            if (++calls == 1) return '{"quotes":["原文"]}';
            throw const AiClientException('HTTP 500');
          }), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic',
              allOf(contains('写作组'), contains('1/4'), contains('HTTP 500')))));
      expect(calls, 2);
    });

    test('independent reading sees only the entry and keeps model prose intact', () async {
      const reply = {'reading': '一句。\n\n再一句。', 'focus_quotes': ['原话']};
      final inputs = <String>[];
      Future<String> call(String system, String input) async {
        expect(system, DiaryAnalysisService.independentReadingPrompt);
        inputs.add(input);
        return jsonEncode(reply);
      }
      final first = await NarrativeSampleService.independentReading(call, '原话');
      final next = await NarrativeSampleService.independentReading(call, '改后原话');
      expect(inputs.map(jsonDecode), [{'today': '原话'}, {'today': '改后原话'}]);
      expect(first['independent'], reply);
      expect(first['inputHash'], isNot(next['inputHash']));
      expect(first['promptHash'], hasLength(64));
      expect(first['promptHash'], next['promptHash']);
    });

    test('scene experiment uses one original without adding a rewrite', () async {
      final client = _AgentClient([{'facts':[], 'reading':'选中的那句话'}]);
      final result = await NarrativeSampleService.compareDayWriting(
          client, '本篇', sceneOnly:true);
      expect(jsonDecode(client.prompts.single), {'diary':'本篇'});
      expect((result['scene'] as Map)['reading'], '选中的那句话');
    });

    test('sample comparison blinds drafts and can abstain without rewriting', () async {
      for (final choice in [0, 1, 2]) {
        final client = _AgentClient([
          {'reading':'原稿甲'},
          {'quotes':['原话'], 'reading':'原稿乙'},
          {'choice':choice,'reading':'不采用的改写'},
        ]);
        final result = await NarrativeSampleService.compareDayWriting(client, '原话');
        expect(client.prompts, hasLength(3));
        expect(client.prompts.first, client.prompts[1]);
        final review = jsonDecode(client.prompts.last);
        expect(review.keys, unorderedEquals(['diary','drafts']));
        expect(review['drafts'], unorderedEquals(['原稿甲','原稿乙']));
        if (choice == 0) {
          expect(result['selected'], 'neither');
        } else {
          final drafts = result['drafts'] as Map;
          expect(drafts[result['selected']]['reading'], review['drafts'][choice - 1]);
        }
      }
    });

    test('scope experiment varies history and prose instructions independently', () async {
      SharedPreferences.setMockInitialValues({});
      const repeated = '门口放着一把深蓝色的旧雨伞，伞柄上系着一段灰色的绳子。';
      final old = _entry(id:'prior-day',date:DateTime(2025,1,1),content:repeated);
      final entry = _entry(id:'scope-day',date:DateTime(2025,1,2),content:repeated);
      for (final item in [old, entry]) {
        await const DiaryRepository().saveEntry(item);
        await const EntrySummaryRepository().saveSummary(
            const EntrySummaryService().buildSummary(item, []));
      }
      final client = _AgentClient([]);
      final trial = await DiaryAnalysisService(client:client).scopeTrialPrompts(entry);
      expect(client.prompts,isEmpty);
      expect(trial.quotes,greaterThan(0));
      expect(trial.arms,hasLength(4));
      for (final arm in trial.arms.entries) {
        final p = arm.value.user;
        expect(p,contains(repeated));
        expect(p.contains(old.id),arm.key.endsWith('_history'));
        expect(p.contains('不必找联系'),arm.key.startsWith('light_'));
        expect(p.split('只返回 JSON：').last,trial.arms.values.first.user.split('只返回 JSON：').last);
      }
    });

    test('rereading comparison changes only the cue, never the material', () async {
      final prompts = <String, String>{};
      final result = await NarrativeSampleService.compareRereading((system, input) async {
        prompts[system] = input;
        return '{"reading":"同一篇"}';
      }, '她等公交。我等她。');
      const original = DiaryAnalysisService.independentReadingPrompt;
      expect(prompts.keys, unorderedEquals([
        original, original.replaceFirst(DiaryAnalysisService.rereadingCue, ''),
      ]));
      expect(prompts.values.toSet(), {jsonEncode({'today':'她等公交。我等她。'})});
      expect((result['control'] as Map)['inputHash'], (result['plain'] as Map)['inputHash']);
      expect((result['control'] as Map)['promptHash'], isNot((result['plain'] as Map)['promptHash']));
      prompts.clear();
      final shorter = await NarrativeSampleService.compareRereading((system, input) async {
        prompts[system] = input;
        return '{"reading":"另一种写法"}';
      }, '她等公交。我等她。', concise:true);
      expect(prompts, hasLength(2));
      expect(prompts.keys.singleWhere((s) => s != original).length, lessThan(original.length));
      expect(shorter['control'], containsPair('promptHash', (result['control'] as Map)['promptHash']));
      expect(shorter['plain'], containsPair('inputHash', (result['plain'] as Map)['inputHash']));
      prompts.clear();
      final roles = await NarrativeSampleService.compareRereading((system, input) async {
        prompts[system] = input;
        return jsonEncode({
          if (system != original) 'sources': [{'quote':'我等她。','fact':'我等她'}],
          'reading':'回话',
        });
      }, '她等公交。我等她。', roles:true);
      final alternate = prompts.keys.singleWhere((s) => s != original);
      expect(alternate.indexOf('"sources"'), inInclusiveRange(0, alternate.indexOf('"reading"') - 1));
      expect(roles['plain'], containsPair('inputHash', (result['plain'] as Map)['inputHash']));
      expect((roles['control'] as Map)['independent'], isNot(contains('sources')));
      expect((roles['plain'] as Map)['independent'], containsPair('sources', hasLength(1)));
    });

    test('isolated fact review gives only the writer control of the reply', () async {
      final original = {
        'today': [{'entry_id':'a', 'text':'她说下次要来。'}],
        'draft_title':'下次', 'draft':'她已经来了。你记着那句下次。',
      };
      final input = jsonEncode(original);
      final issue = {'fragment':'已经来了', 'source':'下次要来', 'problem':'意向写成了结果'};
      var calls = 0;
      final result = await NarrativeSampleService.reviewDayFacts(input, (system, data) async {
        if (++calls == 1) {
          expect(data, input);
          return jsonEncode({'errors':[issue], 'reading':'校对稿不能发布'});
        }
        expect(jsonDecode(data), {...original, 'errors':[issue]});
        return jsonEncode({'title':'下次', 'reading':'你记着那句下次。'});
      });
      expect(calls, 2);
      expect(result['reading'], '你记着那句下次。');
      final kept = await NarrativeSampleService.reviewDayFacts(input, (_, data) async {
        calls++;
        return '{"errors":[]}';
      });
      expect(calls, 3);
      expect(kept['inputHash'], result['inputHash']);
      expect(kept['decision'], 'keep');
      expect(kept.containsKey('reading'), isFalse);
      await expectLater(NarrativeSampleService.reviewDayFacts(input, (_, data) async => '{}'),
          throwsFormatException);
    });

    test('quote trial preserves text outside disputed sentences exactly', () async {
      const body = '她走了。\n\n她问“回来吗？”，就站在门边。\n你记得那扇门。';
      final entry = _entry(id:'quote-local',content:'她在门边问“回来吃饭吗？”');
      final client = _AgentClient([])..repairReading='她问“回来吃饭吗？”，就站在门边。';
      final result = await NarrativeSampleService.compareDayEditors(client,entry,
          {'title':'问话','analysis':body},quotesOnly:true);
      expect(result['local'],body.replaceFirst('回来吗','回来吃饭吗'));
      expect(result['full'],client.repairReading);
      expect(result['unverified'],['回来吗？']);
      expect(DiaryAnalysisService.quoteWindow(body,['其他']),isNull);
      const two = '开头。你说「甲」。你走了。她说“乙”';
      expect(DiaryAnalysisService.quoteWindow(two,['甲','乙']),(3,two.length));
    });


    test('fixed draft comparison gives both editors identical input', () async {
      final entry = _entry(id:'same-input',content:'她说下次要来。');
      final client = _AgentClient([])..editorEnvelope={
        'type':'json_object','content':{'decision':'keep'},
      };
      final result = await NarrativeSampleService.compareDayEditors(client,entry,
          {'title':'一次约定','analysis':'她说下次要来。'});
      expect(client.editorInputs,hasLength(2));
      expect(client.editorSystems.toSet(), hasLength(2));
      for (final prompt in client.editorSystems) {
        expect(voice.diaryPerspective.allMatches(prompt), hasLength(1));
      }
      expect(client.editorSystems, contains(DiaryAnalysisService.dayEditorPrompt));
      expect(result['order'], unorderedEquals(['current', 'whole']));
      expect(client.editorSystems.where((s)=>s.contains('pairs')),hasLength(1));
      expect(client.editorInputs.toSet(),hasLength(1));
      expect(jsonDecode(client.editorInputs.first)['draft'],'她说下次要来。');
      expect(result['edits'], {
        'current':{'decision':'keep'},'whole':{'decision':'keep'},
      });
      await expectLater(NarrativeSampleService.compareDayEditors(client,entry,
          {'title':'标题','analysis':' '}),throwsFormatException);
      expect(client.editorCalls,2);
    });

    test('verb trial changes only the instruction before the final contract', () {
      const source = '作者写了只返回 JSON：这几个字。\n历史资料\n';
      const contract = '只返回 JSON：{"day_summary":{}}';
      final trial = NarrativeSampleService.dayVerbTrialPrompt(source + contract);
      expect(trial, startsWith(source));
      expect(trial, endsWith(contract));
      expect(trial.length, greaterThan((source + contract).length));
      expect(() => NarrativeSampleService.dayVerbTrialPrompt('无约定'), throwsStateError);
    });

    test('paired day trial shares live context and isolates archive work', () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(id:'split-day',content:'我把旧地图放回夹层。');
      await const DiaryRepository().saveEntry(entry);
      const summaries = EntrySummaryRepository();
      await summaries.saveSummary(const EntrySummaryService().buildSummary(entry, []));
      final client = _AgentClient([{'day_summary': {
        'title':'旧地图还在', 'analysis':'你把旧地图放回夹层。',
        'anchor':entry.content, 'hypothesis_key':'keep_map',
      }}]);
      final service = DiaryAnalysisService(client:client);
      final trial = await service.dayTrialPrompts(entry);
      for (final prompt in [trial.combined, trial.writing]) {
        expect(prompt, contains('每一处都要有本人这样想的依据'));
        expect(prompt, isNot(contains('回家才想到')));
        expect(prompt, isNot(contains('找我拿')));
      }
      expect(trial.letter.user, endsWith(entry.content));
      expect(trial.letter.system, isNot(contains(entry.content)));
      expect(trial.letter.system, contains('危机安全模式'));
      expect(trial.letter.system, contains('thread_increments'));
      final distinction = NarrativeSampleService.distinctionPrompt(trial.letterBase);
      expect(distinction, startsWith(trial.letterBase));
      expect(trial.letter.system, startsWith(trial.letterBase));
      expect(distinction, isNot(trial.letter.system));
      for (final prompt in [trial.combined, trial.letter.system, trial.letter.user]) {
        expect(prompt, isNot(contains('recent_evidence')));
        expect(prompt, isNot(contains('current_outcome')));
      }
      expect(trial.system, contains(DiaryAnalysisService.dayVoice));
      expect(trial.system, contains(DiaryAnalysisService.narratorCue));
      expect(trial.system, isNot(contains('对方讲自己的事')));
      // Editing should not start a second round of scene selection.
      expect(DiaryAnalysisService.dayEditorPrompt, isNot(contains(DiaryAnalysisService.dayVoice)));
      expect(DiaryAnalysisService.dayEditorPrompt, isNot(contains('"preserve"')));
      expect(DiaryAnalysisService.dayEditorPrompt, contains('不能推出另一方没做或少做'));
      expect(DiaryAnalysisService.independentReadingPrompt, contains(DiaryAnalysisService.dayVoice));
      expect(trial.system, contains('哪一个细节拿掉'));
      expect(trial.system, contains('再回看整篇'));
      expect(trial.system, isNot(contains('两处已经说清就停下')));
      expect(trial.combined, isNot(contains('没关系就略过')));
      expect(DiaryAnalysisService.dayEditorPrompt, contains('只拆开那层联系'));
      expect(DiaryAnalysisService.dayEditorPrompt, contains('一次对照不能写成持续转变'));
      expect(trial.system, contains('危机安全模式'));
      expect(client.prompts,isEmpty);
      expect(trial.writing.split('只返回 JSON：').first,
          trial.combined.split('只返回 JSON：').first);
      expect(trial.writing,contains(entry.content));
      expect(trial.writing,contains('"evidence"'));
      expect(trial.writing,isNot(contains('"thread_increments"')));
      expect(trial.combined,contains('"thread_increments"'));
      final outputSpec = trial.combined.split('只返回 JSON：').last;
      expect(outputSpec, isNot(contains('"context"')));
      expect(outputSpec, isNot(contains('"thread_id"')));
      expect(outputSpec, isNot(contains('往期日记 ID')));
      expect(trial.combined,contains('泛称、地点和转述中身份不明的人不建人物索引'));
      final linked = NarrativeSampleService.dayLinkTrialPrompt(trial.combined);
      expect(linked.split('只返回 JSON：').first, trial.combined.split('只返回 JSON：').first);
      final contract = linked.split('只返回 JSON：').last;
      expect(contract.indexOf('"connection"'), greaterThanOrEqualTo(0));
      expect(contract.indexOf('"connection"'), lessThan(contract.indexOf('"analysis"')));
      expect(trial.combined, isNot(contains('"bridge_quote"')));
      expect(() => NarrativeSampleService.dayLinkTrialPrompt('无约定'), throwsStateError);
      for (final prompt in [trial.combined, trial.writing]) {
        final contract = prompt.split('只返回 JSON：').last;
        expect(contract.indexOf('"analysis"'), inInclusiveRange(0, contract.indexOf('"evidence"') - 1));
      }
      await service.analyzeEntry(entry);
      expect(client.prompts.first,trial.combined);
      expect(client.systemPrompts.first,trial.system);
    });

    test('day editor can keep a strong draft and only revise when useful', () async {
      SharedPreferences.setMockInitialValues({});
      const anchor = '这回换她给我指路。';
      const draft = '以前她跟着你走。这次你在等她说往哪拐。';
      final entry = _entry(id:'keep-draft',content:'以前我带她走。\n$anchor');
      await const DiaryRepository().saveEntry(entry);
      const summaries = EntrySummaryRepository();
      await summaries.saveSummary(const EntrySummaryService().buildSummary(entry, []));
      final response = {'day_summary': {
        'title':'换她指路', 'analysis':draft, 'anchor':anchor,
        'hypothesis_key':'switching_roles',
      }};
      for (final decision in ['keep','revise']) {
        final client = _AgentClient([response])
          ..editorialDecision=decision
          ..reading='换她指路，你跟着走。'
          ..focusQuotes=[anchor];
        await DiaryAnalysisService(client:client).analyzeEntry(entry);
        final input = jsonDecode(client.reviewInput!);
        expect(input['draft'], draft);
        expect(input['today'],hasLength(2));
        expect(client.editorCalls, 1);
        final saved = (await summaries.getSummary(entry.id))!;
        expect(saved.dayNarrative, decision=='keep' ? draft : client.reading);
        expect(saved.dayAnchor, anchor);
        expect(saved.toJson().toString(), isNot(contains('"pairs"')));
      }
    });

    test('day preserves the selected reading without stitching or extra rewrites', () async {
      SharedPreferences.setMockInitialValues({});
      const anchor = '今天换她替我指路。';
      const core = '走的还是那条路，今天换你跟着她。';
      const full = '过去你在前面。$core';
      final entry = _entry(id:'reading-core',content:'以前我给她带路。\n$anchor');
      await const DiaryRepository().saveEntry(entry);
      const summaries = EntrySummaryRepository();
      await summaries.saveSummary(const EntrySummaryService().buildSummary(entry, []));
      for (final body in [full, '换她领路，你跟着她走。', '你说“认不得路”。']) {
        final client = _AgentClient([{'day_summary': {
          'title':'换她指路', 'analysis':core,'anchor':anchor,
          'hypothesis_key':'switching_roles',
        }}])..editorialDecision='revise'..core=core..reading=body
          ..focusQuotes=[anchor]..repairReading=full;
        await DiaryAnalysisService(client:client).analyzeEntry(entry);
        expect(jsonDecode(client.reviewInput!)['draft_title'], '换她指路');
        if (!body.contains('认不得路')) {
          expect(client.repairInput,isNull);
        } else {
          expect(jsonDecode(client.repairInput!)['unverified'],['认不得路']);
        }
        expect((await summaries.getSummary(entry.id))!.dayNarrative,
            client.repairInput == null ? body : full);
      }
    });

    test('nested revision reaches the stored proposal without changing its evidence', () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(id:'nested-revision',content:'我赶到码头时她正在等船。');
      await const DiaryRepository().saveEntry(entry);
      const summaries = EntrySummaryRepository();
      await summaries.saveSummary(const EntrySummaryService().buildSummary(entry, []));
      const reading = '你赶到时她在等船。';
      final client = _AgentClient([{'day_summary':{
        'title':'等你','analysis':'她一直在等你。','anchor':entry.content,
        'hypothesis_key':'waiting_at_pier',
      }}])..editorEnvelope={'type':'json_object','content':{
        'decision':'revise','limit':[['等你','等船']],
        'revise':{'title':'等船','reading':reading,'focus_quotes':[entry.content],
          'decision':'keep','increments':[{'name':'等错了人','quote':entry.content}]},
      }};
      await DiaryAnalysisService(client:client).analyzeEntry(entry);
      final saved = (await summaries.getSummary(entry.id))!;
      expect(saved.dayTitle,'等船');
      expect(saved.dayNarrative,reading);
      expect(saved.dayProposal!.claim,reading);
      expect(saved.dayProposal!.sources.map((e)=>e.quote),contains(entry.content));
      expect(client.repairInput,isNull);
    });

    test('editor honours explicit keep or top-level text over nested alternatives', () {
      const alternative = {'reading':'另一个版本','increments':[1]};
      for (final source in <Map<String,dynamic>>[
        {'decision':'keep','revise':alternative},
        {'decision':'revise','reading':'定稿','revise':alternative},
        {'decision':'revise','revise':{'reading':'  '}},
        {'revise':alternative},
      ]) {
        expect(DiaryAnalysisService.editorResponse(source),same(source));
      }
      final edit = DiaryAnalysisService.editorResponse({'decision':'revise','revise':alternative});
      expect(edit['reading'],'另一个版本');
      expect(edit.containsKey('increments'),isFalse);
    });

    test('typed editor envelope publishes the corrected reading and title', () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(id:'wrapped-review',content:'到站时她在等我。');
      await const DiaryRepository().saveEntry(entry);
      const summaries = EntrySummaryRepository();
      await summaries.saveSummary(const EntrySummaryService().buildSummary(entry, []));
      const observation = '读到最后，最让我停下来的还是那个“等”字。';
      const reading = '到站时，她在等你。$observation';
      final client = _AgentClient([{
        'type':'json_object', 'content':{'day_summary':{
          'title':'赶不上车', 'analysis':'你没赶上车，她折回来接你。$observation', 'anchor':entry.content,
          'hypothesis_key':'waiting_at_station',
        }},
      }])..editorEnvelope={
        'type':'json_object', 'title':'外层标题',
        'content':{
          'pairs': [['折回来接你', '她在等我'], ['没赶上车', '']],
          'limit': '无法确定错过车次或她折返过',
          'decision':'revise', 'title':'到站的时候',
          'focus_quotes':[entry.content], 'reading':reading},
      };
      await DiaryAnalysisService(client:client).analyzeEntry(entry);
      final saved = (await summaries.getSummary(entry.id))!;
      expect(saved.dayNarrative,reading);
      expect(saved.dayTitle,'到站的时候');
      expect(saved.toJson().toString(), isNot(contains('错过车次')));
      expect(saved.dayProposal!.sources, isNotEmpty);
      expect(saved.dayProposal!.sources.map((e) => e.quote),
          everyElement(isNot(contains('折回来'))));
      expect(saved.dayProposal!.claim,reading);
      expect(client.editorCalls,1);
      expect(client.repairInput,isNull);
    });

    test('prose pauses do not cause a rewrite or loosen evidence quotes', () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(id:'quote-pause',content:'回家才想到可以问一句。');
      await const DiaryRepository().saveEntry(entry);
      const summaries = EntrySummaryRepository();
      await summaries.saveSummary(const EntrySummaryService().buildSummary(entry, []));
      const reading = '你写“回家才想到，可以问一句”。';
      final client = _AgentClient([{'day_summary':{
        'title':'到家以后', 'analysis':'到家才想到。', 'anchor':entry.content,
        'hypothesis_key':'ask_later',
      }}])..reading=reading..focusQuotes=['回家才想到，可以问一句'];
      await DiaryAnalysisService(client:client).analyzeEntry(entry);
      expect(client.repairInput,isNull);
      final saved = (await summaries.getSummary(entry.id))!;
      expect(saved.dayNarrative,reading);
      expect(saved.dayAnchor,entry.content);
    });

    test('reviewed emphasis is local and cannot excuse a direct quote', () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(id:'quote-emphasis',content:'周末和他在公园坐了一下午。');
      await const DiaryRepository().saveEntry(entry);
      const summaries = EntrySummaryRepository();
      await summaries.saveSummary(const EntrySummaryService().buildSummary(entry, []));
      for (final body in ['这也算“出门”了。','他说「出门」。','这也算“出门”了。他说“出门”。']) {
        final client = _AgentClient([{'day_summary':{
          'title':'周末', 'analysis':body, 'anchor':entry.content, 'hypothesis_key':'time_out',
        }}])..editorEnvelope={'decision':'keep','emphasis':['出门']};
        await DiaryAnalysisService(client:client).analyzeEntry(entry);
        expect(client.repairInput == null, body == '这也算“出门”了。');
        final saved = (await summaries.getSummary(entry.id))!;
        expect(saved.dayNarrative,body);
        expect(saved.dayProposal!.sources.every((s)=>entry.content.contains(s.quote)),isTrue);
      }
    });

    test('revision cannot exempt its own disputed wording', () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(id:'quote-disputed',content:'周末和他在公园坐了一下午。');
      await const DiaryRepository().saveEntry(entry);
      const summaries = EntrySummaryRepository();
      await summaries.saveSummary(const EntrySummaryService().buildSummary(entry, []));
      const body = '你说“出门”了。';
      final client = _AgentClient([{'day_summary':{
        'title':'周末', 'analysis':body, 'anchor':entry.content, 'hypothesis_key':'time_out',
      }}])..editorEnvelope={'decision':'revise','reading':body,'emphasis':['出门']}
        ..repairReading='你们在公园坐了一下午。';
      await DiaryAnalysisService(client:client).analyzeEntry(entry);
      expect(jsonDecode(client.repairInput!)['unverified'], ['出门']);
      expect((await summaries.getSummary(entry.id))!.dayNarrative, client.repairReading);
    });

    test('day repair edits only the affected sentence and keeps its neighbours', () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(id:'local-day',content:'我问“回来吃饭吗？”她点了点头。');
      await const DiaryRepository().saveEntry(entry);
      const summaries = EntrySummaryRepository();
      await summaries.saveSummary(const EntrySummaryService().buildSummary(entry, []));
      const body = '你问得很短。\n\n你问“回来吗？”。她只点了点头。';
      final client = _AgentClient([{'day_summary':{
        'title':'吃饭', 'analysis':body, 'anchor':entry.content, 'hypothesis_key':'dinner',
      }}])..editorEnvelope={'decision':'keep'}..repairReading='你问“回来吃饭吗？”。';
      await DiaryAnalysisService(client:client).analyzeEntry(entry);
      expect(jsonDecode(client.repairInput!)['draft'], '你问“回来吗？”。');
      expect(jsonDecode(client.repairInput!)['before'], '你问得很短。\n\n');
      expect(jsonDecode(client.repairInput!)['after'], '她只点了点头。');
      expect((await summaries.getSummary(entry.id))!.dayNarrative,
          body.replaceFirst('回来吗','回来吃饭吗'));
    });

    test('failed repair does not roll back to another unsupported quote', () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(id:'quote-fallback',content:'她说迟早会到。');
      await const DiaryRepository().saveEntry(entry);
      const summaries = EntrySummaryRepository();
      await summaries.saveSummary(const EntrySummaryService().buildSummary(entry, []));
      const reading = '她说的是迟早，和“已经”还有距离。';
      final client = _AgentClient([{'day_summary':{
        'title':'迟早', 'analysis':'她说“已经到了”，你没再等。', 'anchor':entry.content,
        'hypothesis_key':'not_yet',
      }}])..reading=reading..repairReading='她说“马上就到”。';
      await DiaryAnalysisService(client:client).analyzeEntry(entry);
      expect(jsonDecode(client.repairInput!)['unverified'], ['已经']);
      expect((await summaries.getSummary(entry.id))!.dayNarrative,reading);
    });

    test('unverified quoted prose gets one repair against the original', () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(id:'quote-repair',content:'她写了一句，我把旧信找齐才改。');
      await const DiaryRepository().saveEntry(entry);
      const summaries = EntrySummaryRepository();
      await summaries.saveSummary(const EntrySummaryService().buildSummary(entry, []));
      const fixed = '她写了一句，你却要「把旧信找齐」才动手。';
      final client = _AgentClient([{'day_summary':{
        'title':'翻回旧信', 'analysis':'你在修改之前翻回旧信。', 'anchor':entry.content,
        'hypothesis_key':'check_letters',
      }}])..reading='你说“找不到信”，她读了一句。'..repairReading=fixed;
      await DiaryAnalysisService(client:client).analyzeEntry(entry);
      expect(jsonDecode(client.repairInput!)['unverified'], ['找不到信']);
      expect(jsonDecode(client.repairInput!)['original'], entry.content);
      expect((await summaries.getSummary(entry.id))!.dayNarrative, fixed);
    });

    test('day distinguishes indexed mentions from cited scenes and discards unverified context', () async {
      SharedPreferences.setMockInitialValues({});
      const main = '她自己记好了流程。';
      const detail = '我留下了旧车票。';
      const incidental = '小林把书还给我。';
      final entry = _entry(id:'focus',content:'$main\n$detail\n$incidental');
      await const DiaryRepository().saveEntry(entry);
      const summaries = EntrySummaryRepository();
      await summaries.saveSummary(const EntrySummaryService().buildSummary(entry, []));
      final client = _AgentClient([{
        'day_summary': {
          'title':'留下凭据', 'analysis':'你留下了旧车票。',
          'anchor':main, 'day_quote':'自己记好了流程',
          'hypothesis_key':'Keeping-Tickets',
          'anchor_thread':{'type':'relationship','name':'共同分工','increment_type':'new'}
        },
        'thread_increments':[
          for(final q in [detail, incidental])
            {'type':'event','name':q,'quote':q,'increment_type':'new',if (q == incidental) 'context':'上月又一次，01-27 也有'}
        ],
        'people':['小林']
      }])..reading='她自己记下流程，你留下旧车票。'..focusQuotes=[main,detail];
      await DiaryAnalysisService(client: client).analyzeEntry(entry);
      final saved = (await summaries.getSummary(entry.id))!;
      expect(saved.dayQuote,isEmpty);
      expect(saved.dayProposal!.hypothesisKey,'keeping_tickets');
      expect(saved.dayProposal!.threadIds,hasLength(2));
      expect(saved.dayProposal!.sources.any((s)=>s.context.contains('01-27')),isFalse);
      expect(saved.dayProposal!.sources.any((s)=>s.quote==incidental),isTrue);
      expect(await summaries.verifyDayNarrative(saved,entry),isTrue);
    });

    test('day analysis checks identities, relative dates and repeated scenes', () {
      final review = ClaimReview();
      const scene = '上个月的日期还没改。有人留了一格。';
      final day = _entry(id:'dec',date:DateTime(2025,12,16),content:scene);
      final old = _entry(id:'sep',date:DateTime(2025,9,29),content:scene);
      review.field('analysis','上个月',[review.add(day,scene),review.add(old,scene)]);
      Object answer(String text, {List contrasts=const []}) => {'checks':{'analysis':{
        'text':text,'refs':[0,1],'facts':[[0,text]],'contrasts':contrasts}}};
      expect(review.checked('analysis',answer('上个月')),isNotNull);
      expect(review.checked('analysis',answer('十月')),isNull);
      expect(review.checked('analysis',answer('家长')),isNull);
      Object reversed(String text) => {'checks':{'analysis':{
        'text':text,'refs':[0],'facts':[[text,0]],'contrasts':[]}}};
      expect(review.checked('analysis',reversed('上个月')),isNotNull);
      expect(review.checked('analysis',reversed('家长')),isNull);
      expect(review.checked('analysis',answer('上个月',contrasts:[[0,1]])),isNull);
      expect(review.checked('analysis',answer('上个月'),requiredScenes:{0,2}),isNull);
      expect(review.checked('analysis',answer('上个月'),requiredScenes:{0}),isNotNull);
      expect(review.checked('analysis',{'checks':{'analysis':{
        'text':'十月的日期还没改','refs':[0],'facts':[[0,'日期']],'contrasts':[]}}}),isNull);
      final same = _entry(id:'earlier',date:old.date,content:'两个人把饭吃完，各自提起原来的事，倒也没用上我预想的那句开场白。');
      expect(DiaryAnalysisService.parallelWording(_entry(id:'later',date:day.date,content:same.content),
          [same]).single['entry_id'],'earlier');
    });

    test('day analysis links a repeated event outside the recent diary window', () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      const summaries = EntrySummaryRepository();
      const message = '打烊后我在留言簿看到有人问可不可以捐小人书。';
      const event = NarrativeThreadType.event;
      const name = '留言簿里问捐小人书';
      final threadId = ThreadObservation.idFor(event,name);
      final old = _entry(id:'notice',date:DateTime(2025,11,2),content:message);
      await diaries.saveEntry(old);
      await const MemoryRepository().threads().replaceObservations(old,[
        ThreadObservation(threadId,event,name,ThreadEvidence.anchor(
            old,message,ThreadIncrement.newEvidence,'留言',old.date))
      ]);
      for (var i=1; i<8; i++) {
        await diaries.saveEntry(_entry(id:'day-$i',date:DateTime(2025,12,i)));
      }
      const unrelated = '借书章放在柜台，留言簿借去开会了。';
      await diaries.saveEntry(_entry(id:'different-event',date:DateTime(2025,12,9),
          content:unrelated));
      final today = _entry(id:'notice-again',date:DateTime(2025,12,16),
          content:'借书章还停在上个月。\n$message');
      await diaries.saveEntry(today);
      await summaries.saveSummary(const EntrySummaryService().buildSummary(today,[]));
      final draft = {
        'title':'还没填上的地方','analysis':'借书章还停在上个月，留言簿上有人问能不能捐小人书。',
        'tension':'日期可以改，留言却还在等回答。','hypothesis_key':'leave_space',
        'anchor':'借书章还停在上个月','anchor_thread':{
          'type':'event','name':'借书章','increment_type':'new','context':'日期还没改'},
      };
      final local = _AgentClient([{'day_summary':draft}]);
      final first = await DiaryAnalysisService(client:local).analyzeEntry(today);
      expect(local.prompts.single, contains(unrelated));
      expect(local.prompts.single, contains(message));
      final spec = local.prompts.first.split('只返回 JSON：').last;
      expect(spec, contains('"thread_id"'));
      expect(spec, contains('"comparison"'));
      expect(spec, isNot(contains('"context"')));
      final proposal = (await summaries.getSummary(today.id))!.dayProposal!;
      expect(proposal.threadIds, isNot(contains(threadId)));
      expect(proposal.sources.map((e) => e.entryId), everyElement(today.id));
      expect(first.relatedMemories, isEmpty);
      expect(jsonDecode(local.editorInputs.single), isNot(contains('history')));
      expect(jsonDecode(local.editorInputs.single), isNot(contains('comparison')));
      final archived = await const MemoryRepository().threads().archive(asOf:today.date);
      expect(archived.singleWhere((t) => t.id==threadId).lastSeen, today.date);

      final client = _AgentClient([{'day_summary':{
        ...draft,
        'analysis':'借书章还停在上个月。留言簿那句问话，十一月的日记里也这样写过。',
        'comparison':'wording',
        'evidence':[{'entry_id':old.id,'quote':message}],
      }}]);
      final insight = await DiaryAnalysisService(client:client).analyzeEntry(today);
      final saved = (await summaries.getSummary(today.id))!.dayProposal!;
      expect(saved.threadIds, contains(threadId));
      expect(saved.sources.where((e) => e.role==EvidenceRole.historicalComparison)
          .single.entryId,old.id);
      expect(client.prompts.single, contains(unrelated));
      expect(client.editorInputs.single, isNot(contains(unrelated)));
      expect(jsonDecode(client.editorInputs.single)['comparison'], 'wording');
      expect(insight.relatedMemories.single.entryId,old.id);
      final thread = (await const MemoryRepository().threads().archive(asOf:today.date))
          .singleWhere((t) => t.id==threadId);
      expect(thread.lastSeen,today.date);
    });

    test('day analysis reads the whole diary and verifies cited history', () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      final entry = _entry(
        id: 'day-one-pass',
        content: '我先核对了账单。\n\n我当时没说话，回家才想到可以问一句。',
      );
      final earlier = _entry(
        id: 'day-one-pass-earlier',
        date: entry.date.subtract(const Duration(days: 1)),
        content: '我当时没说话，回家才想到可以问一句。',
      );
      await diaries.saveEntry(entry);
      await diaries.saveEntry(earlier);
      const threadType = NarrativeThreadType.pattern;
      const threadName = '后来再问';
      await const MemoryRepository().threads().replaceObservations(earlier, [
        ThreadObservation(ThreadObservation.idFor(threadType, threadName),
            threadType, threadName,
            ThreadEvidence.anchor(earlier, earlier.content,
                ThreadIncrement.newEvidence, '记下先前没问的话', earlier.date)),
      ]);
      const summaries = EntrySummaryRepository();
      await summaries.saveSummary(const EntrySummaryService().buildSummary(entry, []));
      const anchor = '我当时没说话';
      const analysis = '账单可以当面核对，那句没问出口的话则被你留到了后来。两件事都还有一个能回头确认的地方。';
      final day = {
        'title': '给没核对完的事留余地',
        'analysis': analysis,
        'tension': '两件事都还有一个能回头确认的地方。',
        'anchor': anchor,
        'anchor_thread': {
          'type': 'pattern', 'name': '后来再问', 'increment_type': 'new', 'context': '还想问清',
        },
        'day_quote': '回家才想到可以问一句',
        'hypothesis_key': 'leave_room_to_check',
        'comparison': 'wording',
        'evidence': [
          {'entry_id': '@current', 'quote': '我先核对了账单'},
          {'entry_id': entry.id, 'quote': '我当时没说话，回家才想到可以问一句。'},
          {'entry_id': earlier.id, 'quote': '回家才想到可以问一句'},
        ],
      };
      final client = _AgentClient([
        {'day_summary': day},
        {'day_summary': {...day, 'comparison': 'behavior',
          'current_outcome': '回家才想到可以问一句'}},
        {'day_summary': {...day, 'evidence': (day['evidence'] as List).take(2).toList()}..remove('comparison')},
        {'day_summary': {...day, 'evidence': [{'entry_id': 'unknown', 'quote': '未写过的事'}]}},
        {'day_summary': {...day, 'anchor': '改过的主引文', 'evidence': [
          {'entry_id': entry.id, 'quote': '改过的辅助引文'},
          {'entry_id': entry.id, 'quote': '我先核对了账单'},
          {'entry_id': earlier.id, 'quote': '回家才想到可以问一句'},
        ]}},
        {'day_summary': {...day, 'anchor': '改过的主引文', 'evidence': [
          {'entry_id': entry.id, 'quote': '改过的辅助引文'},
          {'entry_id': earlier.id, 'quote': '回家才想到可以问一句'},
        ]}},
        {'day_summary': {...day}..remove('comparison')..['evidence'] = [
          {'entry_id': entry.id, 'quote': '我先核对了账单'}
        ]..['verdict_question'] = '最近这些事都让你想先留个余地吗？'},
        {'day_summary': {...day, 'anchor_thread': null,
          'verdict_question': '写下以后还能问的话，是想先缓一缓吗？'}},
        {'day_summary': {...day, 'anchor_thread': null,
          'comparison': {'wording': '未经引用的相似写法'}, 'current_outcome': '',
          'evidence': (day['evidence'] as List).take(2).toList()}},
        {'day_summary': {...day, 'evidence': [
          {'entry_id': earlier.id, 'quote': '他先问了一句。'},
        ]}},
        {'day_summary': {...day, 'anchor_thread': null,
          'analysis': '先核对账单，没问出口的话留待后来。',
          'tension': '没问出口的话留待后来。',
          'evidence': (day['evidence'] as List).take(2).toList()}
          ..remove('comparison')},
        {'day_summary': {...day, 'evidence': (day['evidence'] as List).take(2).toList()}},
        {'day_summary': {...day, 'evidence': (day['evidence'] as List).take(2).toList()}
          ..remove('comparison')},
      ]);
      final service = DiaryAnalysisService(client: client);
      final insight = await service.analyzeEntry(entry);
      expect(client.prompts, hasLength(1));
      expect(client.prompts.single, contains(entry.content));
      expect(client.prompts.single, contains(earlier.content));
      expect(client.prompts.single, contains('相关线索的已核验原文'));
      expect(client.prompts.single, contains('entry:@current'));
      expect(client.prompts.single, contains('current_outcome'));
      expect(client.prompts.single, isNot(contains('{{')));
      final saved = (await summaries.getSummary(entry.id))!;
      expect(saved.dayAnalysisText, analysis);
      expect(saved.dayProposal!.toJson(), isNot(contains('verdict_question')));
      expect(saved.dayProposal!.sources.map((source) => source.entryId).toSet(), {entry.id, earlier.id});
      expect(saved.dayQuote, '回家才想到可以问一句');
      expect(insight.relatedMemories.single.entryId, earlier.id);
      expect(insight.memorySummary, anchor);
      expect(saved.dayProposal!.sources, hasLength(3));
      expect(saved.dayProposal!.sources.any((source) =>
          source.role == EvidenceRole.dayObservation), isTrue);
      expect((saved.dayProposal!.toJson()['evidence'] as List)
          .whereType<Map>().any((row) => row['increment_type'] == 'none'), isFalse);
      expect(await summaries.verifyDayNarrative(saved, entry), isTrue);
      final retryLog = <String>[];
      final local = await service.analyzeEntry(entry, onProgress:retryLog.add);
      expect(retryLog.any((s) => s.contains('重复的原文')),isTrue);
      expect(local.relatedMemories,isEmpty);
      expect((await summaries.getSummary(entry.id))!.dayProposal!.sources
          .every((e) => e.entryId == entry.id),isTrue);
      await expectLater(service.analyzeEntry(entry), throwsA(isA<AiClientException>()
          .having((error) => error.message, 'message', contains('找不到对应的来源日记'))));
      await service.analyzeEntry(entry);
      final partial = (await summaries.getSummary(entry.id))!;
      expect(partial.dayAnalysisText, analysis);
      expect(partial.dayAnchor, '我先核对了账单');
      expect(partial.dayProposal!.sources, hasLength(3));
      expect(partial.dayProposal!.sources.any((e) => e.entryId == entry.id &&
          e.quote.contains('回家才想到')),isTrue);
      await expectLater(service.analyzeEntry(entry), throwsA(isA<AiClientException>()
          .having((error) => error.message, 'message', contains('都无法在日记中核对'))));
      await service.analyzeEntry(entry);
      expect((await summaries.getSummary(entry.id))?.dayAnalysisText, analysis);
      await service.analyzeEntry(entry);
      final dayOnly = (await summaries.getSummary(entry.id))!.dayProposal!;
      expect(dayOnly.threadIds, ['day:${entry.id}']);
      expect(dayOnly.question, isEmpty);
      expect(dayOnly.sources.any((source) => source.quote == earlier.content), isTrue);
      final sameDay = await service.analyzeEntry(entry);
      // Malformed comparison metadata and a shared sentence do not cite yesterday.
      expect(sameDay.relatedMemories, isEmpty);
      expect((await summaries.getSummary(entry.id))!.dayProposal!.sources
          .map((source) => source.entryId), everyElement(entry.id));
      final progress = <String>[];
      final repaired = await service.analyzeEntry(entry, onProgress: progress.add);
      final repairedSummary = (await summaries.getSummary(entry.id))!;
      expect(repaired.relatedMemories, isEmpty);
      expect(repairedSummary.dayAnalysisText, '先核对账单，没问出口的话留待后来。');
      expect(progress.any((message) => message.contains('日记中找不到这段原话')), isTrue);
      expect(client.prompts.last, contains('只根据上面的当篇正文分析'));
      expect(client.prompts.last, isNot(contains(earlier.id)));
      progress.clear();
      expect((await service.analyzeEntry(entry, onProgress: progress.add)).relatedMemories, isEmpty);
      expect(progress.any((message) => message.contains('缺少可核对的旧日记原文')), isTrue);
      await diaries.saveEntry(DiaryEntry.fromJson({
        ...earlier.toJson(),
        'content': '我当时直接问清楚了。',
        'updatedAt': earlier.updatedAt.add(const Duration(minutes: 1)).toIso8601String(),
      }));
      expect(await summaries.verifyDayNarrative(saved, entry), isFalse);
    });

    test('analysis does not create long term memory without memory update',
        () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(
        id: 'no-memory-update-entry',
        date: DateTime(2026, 7, 3),
        content: '今天只是简单记录一下，没有需要长期记住的内容。',
      );
      await const DiaryRepository().saveEntry(entry);

      await DiaryAnalysisService(client: _NoMemoryUpdateAiClientService())
          .analyzeEntry(entry);

      final insight = await const InsightRepository().getInsight(entry.id);
      final memories = await const MemoryRepository().listMemories();

      expect(insight?.reflection, '今天是普通记录。');
      expect(memories.map((memory) => memory.id), isNot(contains(entry.id)));
    });

    test('analysis tolerates malformed AI response field shapes', () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(
        id: 'malformed-ai-response-entry',
        date: DateTime(2026, 7, 3),
        content: '今天写一点散步后的恢复感。',
      );
      await const DiaryRepository().saveEntry(entry);

      final insight = await DiaryAnalysisService(
        client: const _MalformedAnalysisAiClientService(),
      ).analyzeEntry(entry);
      final saved = await const InsightRepository().getInsight(entry.id);

      expect(insight.entryId, entry.id);
      expect(saved, isNotNull);
      expect(insight.reflection, '42');
      expect(insight.emotion, 'true');
      expect(insight.keywords, isEmpty);
      expect(insight.relatedMemories.single.entryId, entry.id);
      expect(insight.facts, isEmpty);
      expect(insight.hypotheses.single.text, '散步可能帮助恢复。');
      expect(insight.memorySummary, '123');
      expect(insight.memoryTags, isEmpty);
      expect(insight.stoneTitle, '7');
      expect(insight.suggestions.single.text, '7：明天走 10 分钟');
    });

    test('developer mode ignores invalid boolean values', () async {
      SharedPreferences.setMockInitialValues({
        'settings.developerMode': 'true',
      });

      expect(
        await const DeveloperSettingsRepository().isDeveloperModeEnabled(),
        isFalse,
      );
    });

    test('ai client config ignores invalid preference types', () async {
      SharedPreferences.setMockInitialValues({
        'ai.useOfficial': 'false',
        'ai.platform': <String>['OpenAI'],
        'ai.baseUrl': <String>['https://example.com'],
        'ai.apiKey': <String>['key'],
        'ai.model': <String>['model'],
      });

      expect(
        () => const AiClientService().loadConfig(),
        throwsA(isA<AiClientException>()),
      );
    });
  });

  group('AiDataInventoryService', () {
    test('summarizes AI derived local data by category', () async {
      SharedPreferences.setMockInitialValues({
        'ai.entrySummaries.entry-1': jsonEncode({
          'entryId': 'entry-1',
          'date': '2026-07-03T00:00:00.000',
          'entryUpdatedAt': '2026-07-03T00:00:00.000',
          'generatedAt': '2026-07-03T00:00:00.000',
          'title': '散步',
          'brief': '散步。',
          'keyPoints': <String>[],
          'topics': <String>[],
          'people': <String>[],
          'places': <String>[],
          'emotion': '',
          'importance': 0.4,
          'importantQuotes': <String>[],
          'generator': 'test',
          'qualityScore': 0.32,
          'qualityWarnings': <String>['摘要过短', '缺少关键点'],
        }),
        'ai.entrySummaryRevisions.entry-1:r2': jsonEncode(
          EntrySummaryRevision(
            id: 'entry-1:r2',
            entryId: 'entry-1',
            revision: 2,
            createdAt: DateTime(2026, 7, 3, 1),
            previousTitle: '散步',
            updatedTitle: '散步恢复',
            previousBrief: '散步。',
            updatedBrief: '饭后散步帮助恢复状态。',
            previousQualityScore: 0.32,
            updatedQualityScore: 0.72,
          ).toJson(),
        ),
        'ai.entrySummaryRevisions.index.entry-1': <String>['entry-1:r2'],
        'ai.entrySegments.index.entry-1': <String>['entry-1#s1'],
        'ai.embeddings.summary:entry-1': jsonEncode(
          AiEmbedding(
            id: 'summary:entry-1',
            sourceType: AiEmbeddingSourceType.summary,
            sourceId: 'entry-1',
            entryId: 'entry-1',
            modelId: EmbeddingService.modelId,
            modelVersion: EmbeddingService.modelVersion,
            dimensions: EmbeddingService.dimensions,
            vector: List<double>.filled(EmbeddingService.dimensions, 0),
            generatedAt: DateTime(2026, 7, 3),
            textHash: 'current',
          ).toJson(),
        ),
        'ai.embeddings.segment:entry-1#s1': jsonEncode(
          AiEmbedding(
            id: 'segment:entry-1#s1',
            sourceType: AiEmbeddingSourceType.segment,
            sourceId: 'entry-1#s1',
            entryId: 'entry-1',
            modelId: 'legacy-hashing-embedding',
            modelVersion: 'v0',
            dimensions: 64,
            vector: List<double>.filled(64, 0),
            generatedAt: DateTime(2026, 7, 3),
            textHash: 'legacy',
          ).toJson(),
        ),
        'ai.embeddings.entryIndex.entry-1': <String>['summary:entry-1'],
        'ai.embeddings.typeIndex.summary': <String>['summary:entry-1'],
        'ai.embeddings.typeIndex.segment': <String>['segment:entry-1#s1'],
        'diary.insights.index': <String>['entry-1'],
        'diary.insights.latest': 'entry-1',
        'diary.insights.status.entry-1': jsonEncode(
          DiaryAnalysisStatus(
            entryId: 'entry-1',
            state: DiaryAnalysisState.completed,
            updatedAt: DateTime(2026, 7, 3),
            message: '已完成今日分析',
          ).toJson(),
        ),
        'diary.insights.entry-1': jsonEncode(
          DiaryInsight(
            entryId: 'entry-1',
            entryDate: DateTime(2026, 7, 3),
            generatedAt: DateTime(2026, 7, 3),
            reflection: '今天的饭后散步帮助你从压力里恢复。',
            relatedMemories: const [
              RelatedMemoryInsight(
                title: '饭后散步',
                reason: '相同恢复策略',
                entryId: 'memory-1',
              ),
            ],
            emotion: '平静',
            keywords: const ['散步', '恢复'],
            people: const ['小王'],
            stoneTitle: '饭后散步',
            stoneDescription: '继续用轻量散步恢复状态。',
            memorySummary: '饭后散步有助于恢复状态。',
            memoryTags: const ['恢复'],
            facts: const [
              InsightClaim(
                text: '今天记录了饭后散步。',
                confidence: 0.9,
                evidence: [
                  InsightEvidence(
                    type: 'current_entry',
                    id: 'entry-1',
                    quote: '饭后散步',
                  ),
                ],
              ),
            ],
            signals: const [
              InsightClaim(
                text: '散步与情绪恢复相关。',
                confidence: 0.7,
              ),
            ],
            hypotheses: const [
              InsightClaim(
                text: '短时间活动比强行休息更适合今天。',
                confidence: 0.62,
                evidence: [
                  InsightEvidence(
                    type: 'memory',
                    id: 'memory-1',
                    summary: '饭后散步有助于恢复状态。',
                  ),
                ],
              ),
            ],
            suggestions: const [
              InsightClaim(
                text: '保留 10 分钟低门槛散步。',
                confidence: 0.78,
                evidence: [
                  InsightEvidence(
                    type: 'current_entry',
                    id: 'entry-1',
                    relevance: '延续今日有效行动',
                  ),
                ],
              ),
            ],
            profileUpdateCandidates: const [
              ProfileUpdateCandidate(
                field: '恢复方式',
                value: '饭后散步',
                confidence: 0.72,
              ),
            ],
            relationshipUpdates: const [
              RelationshipUpdateCandidate(
                personName: '小王',
                summary: '一起散步带来支持感',
                confidence: 0.68,
              ),
            ],
            contradictions: const [
              InsightContradiction(
                oldMemoryId: 'memory:old',
                newEvidence: '今天散步后状态变好',
                interpretation: '过去认为散步无效的记忆需要核对',
                confidence: 0.61,
              ),
            ],
          ).toJson(),
        ),
        'memory.entries.memory-1': jsonEncode(
          MemoryEntry(
            id: 'memory-1',
            sourceEntryId: 'entry-1',
            date: DateTime(2026, 7, 3),
            createdAt: DateTime(2026, 7, 3),
            summary: '饭后散步有助于恢复状态。',
            keywords: const ['散步', '恢复'],
            emotion: '平静',
            people: const ['小王'],
            tags: const ['恢复'],
            evidenceEntryIds: const ['entry-1', 'entry-2'],
            importance: 0.8,
            confidence: 0.3,
            referenceCount: 0,
            decay: 0.6,
            archived: true,
          ).toJson(),
        ),
        'ai.profilePreferences.profileFact:1': jsonEncode(
          AiProfilePreference(
            targetType: AiProfilePreferenceTargetType.profileFact,
            targetId: '1',
            updatedAt: DateTime(2026, 7, 3),
            confirmed: true,
            correctedValue: '喜欢饭后散步',
          ).toJson(),
        ),
        'ai.relationshipMergeHistory.merge-1': jsonEncode(
          AiRelationshipMergeEvent(
            id: 'merge-1',
            sourcePersonName: '小王',
            targetPersonName: '王同学',
            action: AiRelationshipMergeEventAction.merge,
            createdAt: DateTime(2026, 7, 3),
          ).toJson(),
        ),
        'ai.analysis.jobs.paused': true,
        'ai.analysis.jobs.index': <String>['entry-1', 'missing-job'],
        'ai.analysis.jobs.entry-1': jsonEncode(
          AiAnalysisJob(
            id: 'entry-1',
            entryId: 'entry-1',
            pipelineVersion: 1,
            state: AiAnalysisJobState.failed,
            currentStage: AiAnalysisStage.generatingInsight,
            createdAt: DateTime(2026, 7, 3),
            updatedAt: DateTime(2026, 7, 3, 0, 2),
            completedStages: const [
              AiAnalysisStage.generatingSummary,
              AiAnalysisStage.segmenting,
            ],
            stageLogs: [
              AiAnalysisStageLog(
                stage: AiAnalysisStage.generatingSummary,
                startedAt: DateTime(2026, 7, 3),
                message: '摘要完成',
                outputSummary: 'summaryId=entry-1',
              ),
              AiAnalysisStageLog(
                stage: AiAnalysisStage.generatingInsight,
                startedAt: DateTime(2026, 7, 3, 0, 1),
                message: '洞察失败',
                error: 'AI unavailable',
                retryCount: 1,
              ),
            ],
            summaryId: 'entry-1',
            segmentIds: const ['entry-1#s1'],
            embeddingIds: const ['summary:entry-1'],
            retrievalTraceId: 'trace-1',
            retryCount: 1,
            lastError: 'AI unavailable',
            batchId: 'batch-import-1',
            batchLabel: '导入补建',
          ).toJson(),
        ),
        'ai.promptTraces.companion:last': jsonEncode(
          AiPromptTrace(
            id: 'companion:last',
            scenario: 'companion',
            createdAt: DateTime(2026, 7, 3),
            contextSummary: 'current_entry:entry-1; memory:memory-1',
            systemPromptPreview: '你是 拾年 的陪伴式分析助手。',
            userPromptPreview: '请分析 entry-1。',
            systemPromptLength: 120,
            userPromptLength: 80,
            rawResponsePreview: '{"summary":"ok"}',
            rawResponseLength: 32,
            systemPrompt: 'system prompt full',
            userPrompt: 'user prompt full',
            rawResponse: '{"summary":"ok"}',
          ).toJson(),
        ),
        'ai.retrievalTraces.search:last': jsonEncode(
          AiRetrievalTrace(
            entryId: 'search:last',
            generatedAt: DateTime(2026, 7, 3),
            scenario: 'search',
            contextSummary: 'query=散步',
            sourceCount: 2,
            items: const [
              AiRetrievalTraceItem(
                sourceType: 'memory',
                sourceId: 'memory-1',
                title: '饭后散步',
                summary: '饭后散步有助于恢复。',
                score: 8,
                reasons: ['关键词重合：散步'],
                matchedTokens: ['散步'],
                rerankSignals: {'keyword': 2, 'lifecycle': 1},
              ),
              AiRetrievalTraceItem(
                sourceType: 'entry_summary',
                sourceId: 'entry-1',
                title: '散步',
                summary: '散步恢复。',
                score: 5,
                reasons: ['主题重合'],
                matchedTokens: ['恢复'],
                rerankSignals: {'semantic': 0.42},
              ),
            ],
          ).toJson(),
        ),
        'ai.feedback.entry-1': jsonEncode(
          AiFeedback(
            entryId: 'entry-1',
            value: AiFeedbackValue.inaccurate,
            createdAt: DateTime(2026, 7, 3),
            note: '这条洞察不准确。',
            previousInsightSummary: '上一版把轻松误判成焦虑。',
            previousInsightSources: const [
              'current_entry:entry-1',
              'memory:memory-1',
            ],
          ).toJson(),
        ),
        'ai.periodSummaries.month:2026-07': jsonEncode(
          PeriodSummary(
            id: 'month:2026-07',
            type: PeriodSummaryType.month,
            startDate: DateTime(2026, 7),
            endDate: DateTime(2026, 7, 31, 23, 59, 59),
            generatedAt: DateTime(2026, 7, 4),
            entryCount: 2,
            brief: '7 月主要围绕恢复和散步。',
            themes: const ['恢复', '散步'],
            emotions: const ['平静'],
            representativeEntryIds: const ['entry-1', 'entry-2'],
            generator: 'local-aggregate-v1',
            relationshipHighlights: const ['小王｜一起散步'],
            stoneHighlights: const ['完成：饭后散步'],
            contextDebugSummary: 'period=2026-07 sources=4',
            contextSourceLines: const [
              'period_entry:entry-1 | 2026-07-03 | 散步',
              'memory:memory-1 | 饭后散步有助于恢复状态。',
            ],
          ).toJson(),
        ),
        'calendar.memories.anniversary': jsonEncode({
          'id': 'anniversary',
          'title': '农历家庭日',
          'month': 5,
          'day': 5,
          'createdAt': '2026-07-03T00:00:00.000',
          'updatedAt': '2026-07-03T00:00:00.000',
          'type': 'lunar',
          'note': '家里的重要日子',
          'enabled': false,
        }),
        'stone.tasks.stone:1': jsonEncode({
          'id': 'stone:1',
          'sourceEntryId': 'entry-1',
          'title': '晚饭后散步',
          'description': '走 10 分钟',
          'createdAt': '2026-07-03T00:00:00.000',
          'updatedAt': '2026-07-04T00:00:00.000',
          'status': 'completed',
          'tags': <String>['运动', '恢复'],
          'checkIns': [
            {
              'id': 'checkin:1',
              'createdAt': '2026-07-04T00:00:00.000',
              'note': '完成了',
              'sourceEntryId': 'entry-2',
            }
          ],
        }),
        'diary.entries.entry-1': '{}',
      });

      final inventory = await const AiDataInventoryService().buildInventory();
      final counts = {
        for (final section in inventory.sections) section.label: section.count,
      };

      expect(counts['日记摘要'], 4);
      final summarySection =
          inventory.sections.firstWhere((section) => section.label == '日记摘要');
      expect(summarySection.details, contains('summaryObjects=1'));
      expect(summarySection.details, contains('averageQuality=0.32'));
      expect(summarySection.details, contains('lowQuality=1'));
      expect(summarySection.details, contains('warningSummaries=1'));
      expect(summarySection.details, contains('correctedSummaries=0'));
      expect(summarySection.details, contains('revisionObjects=1'));
      expect(summarySection.details, contains('revisionIndexes=1'));
      expect(summarySection.details, contains('maxRevision=2'));
      expect(summarySection.details, contains('worst=entry-1:0.32'));
      expect(summarySection.details, contains('warnings=摘要过短:1,缺少关键点:1'));
      expect(
          summarySection.details, contains('revisionReasons=user-corrected:1'));
      expect(counts['向量索引'], 5);
      final embeddingSection =
          inventory.sections.firstWhere((section) => section.label == '向量索引');
      expect(embeddingSection.details, contains('objects=2'));
      expect(embeddingSection.details, contains('entryIndexes=1'));
      expect(embeddingSection.details, contains('typeIndexes=2'));
      expect(
        embeddingSection.details,
        contains(
            'models=legacy-hashing-embedding/v0:1,local-hashing-embedding/v1:1'),
      );
      expect(embeddingSection.details, contains('dimensions=128d:1,64d:1'));
      expect(
        embeddingSection.details,
        contains('sourceTypes=segment:1,summary:1'),
      );
      expect(embeddingSection.details, contains('staleModel=1'));
      expect(embeddingSection.details, contains('invalidDimensions=1'));
      expect(
        embeddingSection.details,
        contains('warning=存在非当前模型版本的向量对象'),
      );
      expect(
        embeddingSection.details,
        contains('warning=存在维度不匹配的向量对象'),
      );
      expect(counts['今日分析'], 4);
      final insightSection =
          inventory.sections.firstWhere((section) => section.label == '今日分析');
      expect(insightSection.details, contains('objects=1'));
      expect(insightSection.details, contains('indexed=1'));
      expect(insightSection.details, contains('statuses=1'));
      expect(insightSection.details, contains('latestSet=true'));
      expect(insightSection.details, contains('facts=1'));
      expect(insightSection.details, contains('signals=1'));
      expect(insightSection.details, contains('hypotheses=1'));
      expect(insightSection.details, contains('suggestions=1'));
      expect(insightSection.details, contains('evidenceItems=3'));
      expect(insightSection.details, contains('claimsWithoutEvidence=1'));
      expect(insightSection.details, contains('relatedMemories=1'));
      expect(insightSection.details, contains('profileCandidates=1'));
      expect(insightSection.details, contains('relationshipCandidates=1'));
      expect(insightSection.details, contains('contradictions=1'));
      expect(insightSection.details, contains('stoneSuggestions=1'));
      expect(insightSection.details, contains('memoryUpdates=1'));
      expect(insightSection.details, contains('statusStates=completed:1'));
      expect(insightSection.details, contains('topEmotions=平静:1'));
      expect(insightSection.details, contains('topKeywords=恢复:1,散步:1'));
      expect(insightSection.details, contains('topPeople=小王:1'));
      final memorySection =
          inventory.sections.firstWhere((section) => section.label == '长期记忆');
      expect(memorySection.details, contains('objects=1'));
      expect(memorySection.details, contains('indexed=0'));
      expect(memorySection.details, contains('archived=1'));
      expect(memorySection.details, contains('lowConfidence=1'));
      expect(memorySection.details, contains('highDecay=1'));
      expect(memorySection.details, contains('neverReferenced=1'));
      expect(memorySection.details, contains('evidenceSources=2'));
      expect(memorySection.details, contains('references=0'));
      expect(memorySection.details, contains('averageImportance=0.80'));
      expect(memorySection.details, contains('averageConfidence=0.30'));
      expect(memorySection.details, contains('topTags=恢复:1'));
      expect(memorySection.details, contains('topPeople=小王:1'));
      expect(counts['调试记录'], 3);
      final debugSection =
          inventory.sections.firstWhere((section) => section.label == '调试记录');
      expect(debugSection.details, contains('promptTraces=1'));
      expect(debugSection.details, contains('retrievalTraces=1'));
      expect(debugSection.details, contains('feedback=1'));
      expect(debugSection.details, contains('fullPromptStored=1'));
      expect(debugSection.details, contains('rawResponsesStored=1'));
      expect(debugSection.details, contains('averagePromptLength=200'));
      expect(debugSection.details, contains('retrievalItems=2'));
      expect(debugSection.details, contains('retrievalSourceCount=2'));
      expect(debugSection.details, contains('retrievalSignals=3'));
      expect(debugSection.details, contains('feedbackWithNote=1'));
      expect(debugSection.details, contains('feedbackWithPreviousInsight=1'));
      expect(debugSection.details, contains('feedbackPreviousSources=2'));
      expect(debugSection.details, contains('promptScenarios=companion:1'));
      expect(debugSection.details, contains('retrievalScenarios=search:1'));
      expect(
        debugSection.details,
        contains('sourceTypes=entry_summary:1,memory:1'),
      );
      expect(
        debugSection.details,
        contains('signalTypes=keyword:1,lifecycle:1,semantic:1'),
      );
      expect(debugSection.details, contains('feedbackValues=inaccurate:1'));
      expect(counts['后台队列'], 3);
      final queueSection =
          inventory.sections.firstWhere((section) => section.label == '后台队列');
      expect(queueSection.details, contains('objects=1'));
      expect(queueSection.details, contains('indexed=2'));
      expect(queueSection.details, contains('paused=true'));
      expect(queueSection.details, contains('pending=0'));
      expect(queueSection.details, contains('failed=1'));
      expect(queueSection.details, contains('retryableFailed=1'));
      expect(queueSection.details, contains('blockedFailed=0'));
      expect(queueSection.details, contains('retrying=1'));
      expect(queueSection.details, contains('batches=1'));
      expect(queueSection.details, contains('stageLogs=2'));
      expect(queueSection.details, contains('stageLogErrors=1'));
      expect(queueSection.details, contains('jobsWithError=1'));
      expect(queueSection.details, contains('artifactRefs=4'));
      expect(queueSection.details, contains('staleIndex=1'));
      expect(
        queueSection.details,
        contains('topStages=generatingInsight:1'),
      );
      expect(queueSection.details, contains('lastErrorTypes=AI unavailable:1'));
      expect(queueSection.details,
          contains('stageLogErrorTypes=AI unavailable:1'));
      final profilePreferenceSection =
          inventory.sections.firstWhere((section) => section.label == '画像偏好');
      expect(profilePreferenceSection.details, contains('objects=1'));
      expect(profilePreferenceSection.details, contains('indexed=0'));
      expect(profilePreferenceSection.details, contains('profileFacts=1'));
      expect(profilePreferenceSection.details, contains('relationships=0'));
      expect(profilePreferenceSection.details, contains('confirmed=1'));
      expect(profilePreferenceSection.details, contains('corrected=1'));
      expect(counts['关系合并历史'], 1);
      final mergeHistorySection =
          inventory.sections.firstWhere((section) => section.label == '关系合并历史');
      expect(mergeHistorySection.details, contains('objects=1'));
      expect(mergeHistorySection.details, contains('indexed=0'));
      expect(mergeHistorySection.details, contains('merges=1'));
      expect(mergeHistorySection.details, contains('undos=0'));
      expect(
        mergeHistorySection.details,
        contains('topPairs=小王->王同学:1'),
      );
      expect(counts['周期总结'], 1);
      final periodSection =
          inventory.sections.firstWhere((section) => section.label == '周期总结');
      expect(periodSection.details, contains('objects=1'));
      expect(periodSection.details, contains('months=1'));
      expect(periodSection.details, contains('years=0'));
      expect(periodSection.details, contains('entryCount=2'));
      expect(periodSection.details, contains('representativeRefs=2'));
      expect(periodSection.details, contains('contextLines=2'));
      expect(periodSection.details, contains('relationshipHighlights=1'));
      expect(periodSection.details, contains('stoneHighlights=1'));
      expect(
        periodSection.details,
        contains('generators=local-aggregate-v1:1'),
      );
      expect(periodSection.details, contains('topThemes=恢复:1,散步:1'));
      expect(periodSection.details, contains('topEmotions=平静:1'));
      final calendarSection =
          inventory.sections.firstWhere((section) => section.label == '纪念日');
      expect(calendarSection.details, contains('objects=1'));
      expect(calendarSection.details, contains('indexed=0'));
      expect(calendarSection.details, contains('solar=0'));
      expect(calendarSection.details, contains('lunar=1'));
      expect(calendarSection.details, contains('disabled=1'));
      expect(calendarSection.details, contains('topMonths=lunar-5:1'));
      final stoneSection =
          inventory.sections.firstWhere((section) => section.label == '成长线索');
      expect(stoneSection.details, contains('objects=1'));
      expect(stoneSection.details, contains('indexed=0'));
      expect(stoneSection.details, contains('active=0'));
      expect(stoneSection.details, contains('completed=1'));
      expect(stoneSection.details, contains('checkIns=1'));
      expect(stoneSection.details, contains('sourcedTasks=1'));
      expect(stoneSection.details, contains('sourcedCheckIns=1'));
      expect(stoneSection.details, contains('topTags=恢复:1,运动:1'));
      expect(inventory.totalCount, 25);
      expect(inventory.highSensitivitySectionCount, greaterThanOrEqualTo(6));
      expect(inventory.reviewSectionCount, greaterThanOrEqualTo(4));
      expect(summarySection.needsReview, isTrue);
      expect(summarySection.reviewDetailCount, greaterThanOrEqualTo(1));
      expect(summarySection.isHighSensitivity, isTrue);
      final reviewDebugText = inventory.toDebugText(
        scope: '需核对',
        selectedSections:
            inventory.sections.where((section) => section.needsReview),
      );
      expect(reviewDebugText, contains('scope=需核对'));
      expect(reviewDebugText, contains('### 日记摘要'));
      expect(reviewDebugText, contains('### 向量索引'));
      expect(reviewDebugText, isNot(contains('### 纪念日')));
      expect(inventory.toDebugText(), contains('拾年 AI Data Inventory'));
      expect(inventory.toDebugText(), contains('AI 衍生数据默认视为日记数据'));
      expect(inventory.toDebugText(), contains('sensitivity=critical'));
      expect(inventory.toDebugText(), contains('averageQuality=0.32'));
      expect(inventory.toDebugText(), contains('revisionObjects=1'));
      expect(inventory.toDebugText(),
          contains('revisionReasons=user-corrected:1'));
      expect(inventory.toDebugText(), contains('staleModel=1'));
      expect(inventory.toDebugText(), contains('invalidDimensions=1'));
      expect(inventory.toDebugText(), contains('warnings=摘要过短:1,缺少关键点:1'));
      expect(inventory.toDebugText(), contains('claimsWithoutEvidence=1'));
      expect(inventory.toDebugText(), contains('statusStates=completed:1'));
      expect(inventory.toDebugText(), contains('averageConfidence=0.30'));
      expect(inventory.toDebugText(), contains('topPeople=小王:1'));
      expect(inventory.toDebugText(), contains('feedbackValues=inaccurate:1'));
      expect(
          inventory.toDebugText(), contains('feedbackWithPreviousInsight=1'));
      expect(inventory.toDebugText(), contains('feedbackPreviousSources=2'));
      expect(inventory.toDebugText(), contains('retrievalSignals=3'));
      expect(inventory.toDebugText(), contains('retryableFailed=1'));
      expect(inventory.toDebugText(), contains('stageLogErrors=1'));
      expect(
          inventory.toDebugText(), contains('lastErrorTypes=AI unavailable:1'));
      expect(inventory.toDebugText(),
          contains('stageLogErrorTypes=AI unavailable:1'));
      expect(inventory.toDebugText(), contains('profileFacts=1'));
      expect(inventory.toDebugText(), contains('topPairs=小王->王同学:1'));
      expect(inventory.toDebugText(), contains('contextLines=2'));
      expect(inventory.toDebugText(), contains('topEmotions=平静:1'));
      expect(inventory.toDebugText(), contains('topMonths=lunar-5:1'));
      expect(inventory.toDebugText(), contains('topTags=恢复:1,运动:1'));
      expect(inventory.toDebugText(), contains('details=objects=1'));
      expect(inventory.toDebugText(), contains('backupPolicy=默认不建议云备份'));
      expect(inventory.toDebugText(), contains('exportPolicy=复制前必须确认'));
    });

    test('flags inaccurate feedback without prior insight context', () async {
      SharedPreferences.setMockInitialValues({
        'ai.feedback.entry-without-context': jsonEncode(
          AiFeedback(
            entryId: 'entry-without-context',
            value: AiFeedbackValue.inaccurate,
            createdAt: DateTime(2026, 7, 3),
            note: '没有保存上一版洞察。',
          ).toJson(),
        ),
      });

      final inventory = await const AiDataInventoryService().buildInventory();
      final debugSection =
          inventory.sections.firstWhere((section) => section.label == '调试记录');

      expect(debugSection.details, contains('feedback=1'));
      expect(debugSection.details, contains('feedbackWithNote=1'));
      expect(debugSection.details, contains('feedbackWithPreviousInsight=0'));
      expect(debugSection.details, contains('feedbackPreviousSources=0'));
      expect(
        debugSection.details,
        contains('inaccurateFeedbackWithoutContext=1'),
      );
      expect(debugSection.needsReview, isTrue);
      expect(
        inventory.toDebugText(),
        contains('inaccurateFeedbackWithoutContext=1'),
      );
    });
  });

  group('AiArtifactRebuildService', () {
    test('rebuilds summary package and multi-level embeddings', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const queueRepository = AiAnalysisQueueRepository();
      const service = AiArtifactRebuildService();
      final entry = _entry(
        id: 'rebuild-summary-entry',
        date: DateTime(2026, 7, 3),
        content: '上午处理工作压力。\n\n---\n\n晚上散步以后恢复了一点。',
      );
      await diaryRepository.saveEntry(entry);

      final result = await service.rebuildSummaryPackage(entry.id);
      final summary = await summaryRepository.getSummary(entry.id);
      final segments = await summaryRepository.listSegments(entry.id);
      final embeddings = await embeddingRepository.listForEntry(entry.id);
      final job = await queueRepository.getJob(entry.id);

      expect(result?.target, AiArtifactRebuildTarget.summaryPackage);
      expect(summary, isNotNull);
      expect(segments.length, greaterThan(1));
      expect(
          embeddings.map((embedding) => embedding.sourceType),
          containsAll([
            AiEmbeddingSourceType.entry,
            AiEmbeddingSourceType.summary,
            AiEmbeddingSourceType.segment,
          ]));
      expect(job?.state, AiAnalysisJobState.completed, reason: job?.lastError);
      expect(job?.stageLogs.last.message, '开发者重建摘要包和日记片段');
      expect(job?.stageLogs.last.outputSummary, contains('embeddings='));
    });

    test('rebuilds embeddings without replacing the summary package', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const queueRepository = AiAnalysisQueueRepository();
      const summaryService = EntrySummaryService();
      const embeddingService = EmbeddingService();
      const service = AiArtifactRebuildService();
      final entry = _entry(
        id: 'rebuild-embedding-entry',
        date: DateTime(2026, 7, 3),
        content: '今天散步以后，焦虑下降了一些。',
      );
      await diaryRepository.saveEntry(entry);
      final segments = summaryService.buildSegments(entry);
      final summary = summaryService.buildSummary(entry, segments);
      await summaryRepository.saveSegments(entry.id, segments);
      await summaryRepository.saveSummary(summary);
      await _saveTestEmbedding(
        repository: embeddingRepository,
        service: embeddingService,
        entryId: entry.id,
        sourceType: AiEmbeddingSourceType.entry,
        sourceId: entry.id,
        text: '旧向量内容',
        generatedAt: DateTime(2026, 7, 1),
      );

      final before = await embeddingRepository.getBySource(
        sourceType: AiEmbeddingSourceType.entry,
        sourceId: entry.id,
      );
      final result = await service.rebuildEmbeddings(entry.id);
      final after = await embeddingRepository.getBySource(
        sourceType: AiEmbeddingSourceType.entry,
        sourceId: entry.id,
      );
      final savedSummary = await summaryRepository.getSummary(entry.id);
      final job = await queueRepository.getJob(entry.id);

      expect(result?.target, AiArtifactRebuildTarget.embeddings);
      expect(savedSummary?.generatedAt, summary.generatedAt);
      expect(after?.textHash, isNot(before?.textHash));
      expect((await embeddingRepository.listForEntry(entry.id)).length,
          2 + segments.length);
      expect(job?.stageLogs.last.message, '开发者重建多级向量');
    });

    test('rebuilds outdated embeddings in bulk and skips missing entries',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const queueRepository = AiAnalysisQueueRepository();
      const service = AiArtifactRebuildService();
      final staleEntry = _entry(
        id: 'bulk-stale-embedding',
        date: DateTime(2026, 7, 3),
        content: '这篇日记有旧模型向量，需要批量重建。',
      );
      final currentEntry = _entry(
        id: 'bulk-current-embedding',
        date: DateTime(2026, 7, 4),
        content: '这篇日记已经是当前模型向量。',
      );
      await diaryRepository.saveEntry(staleEntry);
      await diaryRepository.saveEntry(currentEntry);
      await embeddingRepository.saveEmbedding(AiEmbedding(
        id: 'entry:${staleEntry.id}',
        sourceType: AiEmbeddingSourceType.entry,
        sourceId: staleEntry.id,
        entryId: staleEntry.id,
        modelId: 'legacy-hashing-embedding',
        modelVersion: 'v0',
        dimensions: 64,
        vector: List<double>.filled(64, 0),
        generatedAt: DateTime(2026, 7, 1),
        textHash: 'stale',
      ));
      await embeddingRepository.saveEmbedding(AiEmbedding(
        id: 'entry:missing-stale-embedding',
        sourceType: AiEmbeddingSourceType.entry,
        sourceId: 'missing-stale-embedding',
        entryId: 'missing-stale-embedding',
        modelId: 'legacy-hashing-embedding',
        modelVersion: 'v0',
        dimensions: 64,
        vector: List<double>.filled(64, 0),
        generatedAt: DateTime(2026, 7, 1),
        textHash: 'missing',
      ));
      await _saveTestEmbedding(
        repository: embeddingRepository,
        service: const EmbeddingService(),
        entryId: currentEntry.id,
        sourceType: AiEmbeddingSourceType.entry,
        sourceId: currentEntry.id,
        text: currentEntry.content,
        generatedAt: DateTime(2026, 7, 4),
      );

      final result = await service.rebuildOutdatedEmbeddings();
      final staleEmbeddings =
          await embeddingRepository.listForEntry(staleEntry.id);
      final currentEmbeddings =
          await embeddingRepository.listForEntry(currentEntry.id);
      final job = await queueRepository.getJob(staleEntry.id);

      expect(result.target, AiArtifactRebuildTarget.embeddings);
      expect(result.requestedEntryIds,
          ['bulk-stale-embedding', 'missing-stale-embedding']);
      expect(result.rebuiltEntryIds, [staleEntry.id]);
      expect(result.skippedEntryIds, ['missing-stale-embedding']);
      expect(result.embeddingIds.length, 3);
      expect(result.summary, 'entries=1/2 embeddings=3 skipped=1');
      expect(staleEmbeddings.map((embedding) => embedding.modelId).toSet(),
          {EmbeddingService.modelId});
      expect(staleEmbeddings.map((embedding) => embedding.dimensions).toSet(),
          {EmbeddingService.dimensions});
      expect(currentEmbeddings, hasLength(1));
      expect(currentEmbeddings.single.textHash,
          const EmbeddingService().embed(currentEntry.content).textHash);
      expect(job?.stageLogs.last.message, '开发者重建多级向量');
    });

    test('queues outdated embeddings as resumable rebuild jobs', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const queueRepository = AiAnalysisQueueRepository();
      const runner = AiAnalysisQueueRunner();
      final entry = _entry(
        id: 'queued-stale-embedding',
        date: DateTime(2026, 7, 5),
        content: '这篇日记需要通过任务队列重建历史相似度。',
      );
      await diaryRepository.saveEntry(entry);
      await embeddingRepository.saveEmbedding(AiEmbedding(
        id: 'entry:${entry.id}',
        sourceType: AiEmbeddingSourceType.entry,
        sourceId: entry.id,
        entryId: entry.id,
        modelId: 'legacy-hashing-embedding',
        modelVersion: 'v0',
        dimensions: 64,
        vector: List<double>.filled(64, 0),
        generatedAt: DateTime(2026, 7, 1),
        textHash: 'stale',
      ));

      final enqueued = await runner.enqueueOutdatedEmbeddingRebuild();
      var job = await queueRepository.getJob('embedding:${entry.id}');

      expect(enqueued, 1);
      expect(job?.type, AiAnalysisJobType.embeddingRebuild);
      expect(job?.batchLabel, contains('重建历史相似度'));

      await runner.processUntilIdle(maxJobs: 3);
      job = await queueRepository.getJob('embedding:${entry.id}');
      final embeddings = await embeddingRepository.listForEntry(entry.id);

      expect(job?.state, AiAnalysisJobState.completed, reason: job?.lastError);
      expect(job?.stageLogs.last.message, '历史相似度已更新');
      expect(embeddings.map((embedding) => embedding.modelId).toSet(),
          {EmbeddingService.modelId});
      expect(embeddings.map((embedding) => embedding.dimensions).toSet(),
          {EmbeddingService.dimensions});
    });

    test('queues all entries for manual embedding rebuild', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const queueRepository = AiAnalysisQueueRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const embeddingService = EmbeddingService();
      final staleEntry = _entry(
        id: 'manual-stale-embedding',
        date: DateTime(2026, 7, 3),
        content: '旧向量需要重建。',
      );
      final currentEntry = _entry(
        id: 'manual-current-embedding',
        date: DateTime(2026, 7, 4),
        content: '当前向量也允许手动全量重建。',
      );
      await diaryRepository.saveEntry(staleEntry);
      await diaryRepository.saveEntry(currentEntry);
      await embeddingRepository.saveEmbedding(AiEmbedding(
        id: 'entry:${staleEntry.id}',
        sourceType: AiEmbeddingSourceType.entry,
        sourceId: staleEntry.id,
        entryId: staleEntry.id,
        modelId: 'legacy-hashing-embedding',
        modelVersion: 'v0',
        dimensions: 64,
        vector: List<double>.filled(64, 0),
        generatedAt: DateTime(2026, 7, 1),
        textHash: 'stale',
      ));
      await _saveTestEmbedding(
        repository: embeddingRepository,
        service: embeddingService,
        entryId: currentEntry.id,
        sourceType: AiEmbeddingSourceType.entry,
        sourceId: currentEntry.id,
        text: currentEntry.content,
        generatedAt: DateTime(2026, 7, 1),
      );

      final count =
          await const AiAnalysisQueueRunner().enqueueAllEmbeddingRebuild();

      final jobs = await queueRepository.listJobs();
      expect(count, 2);
      expect(
        jobs
            .where((job) => job.type == AiAnalysisJobType.embeddingRebuild)
            .map((job) => job.entryId),
        containsAll([staleEntry.id, currentEntry.id]),
      );
    });

    test('rebuilds today insight and records the debug action', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const insightRepository = InsightRepository();
      const queueRepository = AiAnalysisQueueRepository();
      final entry = _entry(
        id: 'rebuild-insight-entry',
        date: DateTime(2026, 7, 3),
        content: '今天写了一条适合重新生成洞察的日记。',
      );
      await diaryRepository.saveEntry(entry);

      final result = await const AiArtifactRebuildService(
        analysisService: _FakeDiaryAnalysisService(),
      ).rebuildInsight(entry.id);
      final insight = await insightRepository.getInsight(entry.id);
      final job = await queueRepository.getJob(entry.id);

      expect(result?.target, AiArtifactRebuildTarget.insight);
      expect(insight?.reflection, '本地测试洞察');
      expect(job?.state, AiAnalysisJobState.completed, reason: job?.lastError);
      expect(job?.stageLogs.last.message, '开发者重建今日分析');
      expect(job?.stageLogs.last.outputSummary, contains('facts=1'));
    });
  });

  group('AiProfileDecisionService', () {
    test('summarizes profile fact decisions for developer review', () {
      final date = DateTime(2026, 7, 3);
      final facts = [
        ProfileFact(
          id: 'self_regulation:散步可能帮助恢复状态',
          field: 'self_regulation',
          value: '散步可能帮助恢复状态',
          status: ProfileFactStatus.emerging,
          confidence: 0.63,
          evidenceCount: 2,
          distinctDays: 2,
          firstSeenAt: date,
          lastSeenAt: date,
        ),
        ProfileFact(
          id: 'self_regulation:写计划能缓解焦虑',
          field: 'self_regulation',
          value: '写计划能缓解焦虑',
          status: ProfileFactStatus.weak,
          confidence: 0.52,
          evidenceCount: 1,
          distinctDays: 1,
          firstSeenAt: date,
          lastSeenAt: date,
        ),
        ProfileFact(
          id: 'pressure:工作压力',
          field: 'pressure',
          value: '工作压力近期较明显',
          status: ProfileFactStatus.stable,
          confidence: 0.72,
          evidenceCount: 3,
          distinctDays: 2,
          firstSeenAt: date,
          lastSeenAt: date,
        ),
      ];
      final preferences = [
        AiProfilePreference(
          targetType: AiProfilePreferenceTargetType.profileFact,
          targetId: facts.last.id,
          correctedValue: '工作压力近期较明显，但运动后会缓解',
          updatedAt: date,
        ),
        AiProfilePreference(
          targetType: AiProfilePreferenceTargetType.profileFact,
          targetId: 'hidden:old',
          hidden: true,
          updatedAt: date,
        ),
      ];

      final decisions =
          const AiProfileDecisionService().buildProfileFactDecisions(
        facts: facts,
        preferences: preferences,
        conflicts: [
          ProfileConflictNote(
            targetId: 'profile:self_regulation',
            entryId: 'conflict-entry',
            entryDate: DateTime(2026, 7, 3),
            newEvidence: '独处也能帮助恢复',
            interpretation: '恢复方式需要增加条件',
            confidence: 0.7,
          ),
        ],
      );

      expect(decisions.first.kind, AiProfileDecisionKind.conflict);
      expect(decisions.first.actionLabel, '需要核对冲突');
      expect(
          decisions
              .where((item) => item.kind == AiProfileDecisionKind.corrected),
          hasLength(1));
      expect(
        decisions.where((item) => item.kind == AiProfileDecisionKind.hidden),
        hasLength(1),
      );
      expect(
        decisions
            .where((item) => item.actionLabel == '需要核对冲突')
            .map((item) => item.targetId),
        containsAll([facts[0].id, facts[1].id]),
      );
    });

    test('summarizes relationship decisions for developer review', () {
      final date = DateTime(2026, 7, 3);
      final profiles = [
        RelationshipProfile(
          personName: '小李',
          names: const ['小李'],
          status: ProfileFactStatus.stable,
          confidence: 0.7,
          interactionCount: 3,
          distinctDays: 2,
          lastInteractionAt: date,
          relationship: '同事',
        ),
        RelationshipProfile(
          personName: '小王',
          names: const ['小王'],
          status: ProfileFactStatus.weak,
          confidence: 0.5,
          interactionCount: 1,
          distinctDays: 1,
          lastInteractionAt: date,
        ),
      ];
      final preferences = [
        AiProfilePreference(
          targetType: AiProfilePreferenceTargetType.relationship,
          targetId: '小王',
          confirmed: true,
          updatedAt: date,
        ),
        AiProfilePreference(
          targetType: AiProfilePreferenceTargetType.relationship,
          targetId: '李同学',
          mergedInto: '小李',
          updatedAt: date,
        ),
      ];

      final decisions =
          const AiProfileDecisionService().buildRelationshipDecisions(
        profiles: profiles,
        preferences: preferences,
      );

      expect(decisions.first.title, '小王');
      expect(decisions.first.actionLabel, '用户已确认');
      expect(
        decisions.map((item) => item.actionLabel),
        contains('可进入稳定关系档案'),
      );
      expect(
        decisions
            .where((item) => item.kind == AiProfileDecisionKind.merged)
            .single
            .debugLine,
        contains('mergedInto=小李'),
      );
      expect(
        decisions.map((item) => item.reason),
        contains('已合并到 小李'),
      );
    });
  });

  group('DiaryInsight', () {
    test('round trips structured claims with evidence', () {
      final date = DateTime(2026, 7, 3);
      final insight = DiaryInsight(
        entryId: 'entry',
        entryDate: date,
        generatedAt: date,
        reflection: '今天的记录有恢复感。',
        relatedMemories: const [],
        emotion: '放松',
        keywords: const ['运动'],
        people: const [],
        stoneTitle: '散步 10 分钟',
        stoneDescription: '晚饭后即可。',
        memorySummary: '运动后恢复状态。',
        memoryTags: const ['运动'],
        facts: const [
          InsightClaim(
            text: '今天记录了跑步。',
            evidence: [
              InsightEvidence(type: 'current_entry', id: 'entry#s1'),
            ],
          ),
        ],
        hypotheses: const [
          InsightClaim(text: '运动可能有助于恢复。', confidence: 0.62),
        ],
        profileUpdateCandidates: const [
          ProfileUpdateCandidate(
            field: 'self_regulation',
            value: '运动可能帮助恢复状态',
            confidence: 0.58,
            evidence: [
              InsightEvidence(type: 'current_entry', id: 'entry#s1'),
            ],
          ),
        ],
        relationshipUpdates: const [
          RelationshipUpdateCandidate(
            personName: '小林',
            summary: '一起讨论产品设计',
            relationship: '同事',
            confidence: 0.55,
          ),
        ],
        contradictions: const [
          InsightContradiction(
            oldMemoryId: 'memory-old',
            newEvidence: '今天运动后状态变好',
            interpretation: '旧记忆可能需要增加条件',
            confidence: 0.6,
          ),
        ],
      );

      final restored = DiaryInsight.fromJson(insight.toJson());

      expect(restored.facts.single.text, '今天记录了跑步。');
      expect(restored.facts.single.evidence.single.id, 'entry#s1');
      expect(restored.hypotheses.single.confidence, 0.62);
      expect(restored.profileUpdateCandidates.single.field, 'self_regulation');
      expect(restored.relationshipUpdates.single.personName, '小林');
      expect(restored.contradictions.single.oldMemoryId, 'memory-old');
    });

    test('reads snake case update candidates from AI json', () {
      final insight = DiaryInsight.fromJson({
        'entryId': 'entry',
        'profile_update_candidates': [
          {
            'field': 'stress_pattern',
            'value': '汇报可能带来压力',
            'confidence': 0.57,
          }
        ],
        'relationship_updates': [
          {
            'person': '妈妈',
            'summary': '因为安排产生争执',
            'pattern': '边界感相关互动候选',
          }
        ],
        'contradictions': [
          {
            'old_memory_id': 'memory_social',
            'new_evidence': '聚会后感觉放松',
            'interpretation': '旧社交压力记忆可能需要降权',
          }
        ],
      });

      expect(insight.profileUpdateCandidates.single.field, 'stress_pattern');
      expect(insight.relationshipUpdates.single.personName, '妈妈');
      expect(insight.contradictions.single.oldMemoryId, 'memory_social');
    });

    test('reads related memory source ids from AI json variants', () {
      final insight = DiaryInsight.fromJson({
        'entryId': 'entry',
        'relatedMemories': [
          {
            'title': '去年散步',
            'reason': '同样提到散步',
            'entry_id': 'entry-2025-walk',
          },
          {
            'title': '长期记忆',
            'reason': '稳定模式',
            'source_id': 'memory-walk',
          },
        ],
      });

      expect(insight.relatedMemories.map((item) => item.entryId), [
        'entry-2025-walk',
        'memory-walk',
      ]);
      expect(
        insight.relatedMemories.first.toJson()['entryId'],
        'entry-2025-walk',
      );
    });

    test('reads legacy insight json without structured claims', () {
      final insight = DiaryInsight.fromJson({
        'entryId': 'entry',
        'reflection': '旧洞察',
      });

      expect(insight.reflection, '旧洞察');
      expect(insight.facts, isEmpty);
      expect(insight.signals, isEmpty);
      expect(insight.hypotheses, isEmpty);
      expect(insight.suggestions, isEmpty);
      expect(insight.profileUpdateCandidates, isEmpty);
      expect(insight.relationshipUpdates, isEmpty);
      expect(insight.contradictions, isEmpty);
    });

    test('reads malformed insight fields with safe defaults', () {
      final insight = DiaryInsight.fromJson({
        'entryId': 42,
        'entryDate': <String>['bad'],
        'generatedAt': <String>['bad'],
        'reflection': 123,
        'emotion': true,
        'keywords': ['散步', 7, null],
        'people': 'bad',
        'stoneTitle': 88,
        'stoneDescription': null,
        'memorySummary': ['bad'],
        'memoryTags': ['恢复', 3],
        'relatedMemories': [
          {
            'title': 2025,
            'reason': null,
            'source_id': 'memory-walk',
          },
          'bad',
        ],
        'facts': [
          {
            'text': 12,
            'confidence': '0.7',
            'evidence': [
              {
                'type': 'memory',
                'id': 99,
                'quote': ['bad'],
                'summary': '历史摘要',
              },
              'bad',
            ],
          },
        ],
        'profile_update_candidates': [
          {
            'field': 7,
            'value': true,
            'action': null,
            'confidence': '0.61',
            'evidence': [
              {'type': 'current_entry', 'id': 'entry#s1'}
            ],
          },
        ],
        'relationship_updates': [
          {
            'person': 100,
            'summary': false,
            'relationship': ['bad'],
            'emotion': '平静',
          },
        ],
        'contradictions': [
          {
            'old_memory_id': 55,
            'new_evidence': true,
            'interpretation': 9,
          },
        ],
      });

      expect(insight.entryId, '42');
      expect(insight.reflection, '123');
      expect(insight.emotion, 'true');
      expect(insight.keywords, ['散步', '7']);
      expect(insight.people, isEmpty);
      expect(insight.stoneTitle, '88');
      expect(insight.memorySummary, '[bad]');
      expect(insight.memoryTags, ['恢复', '3']);
      expect(insight.relatedMemories.single.title, '2025');
      expect(insight.relatedMemories.single.entryId, 'memory-walk');
      expect(insight.facts.single.text, '12');
      expect(insight.facts.single.confidence, 0.7);
      expect(insight.facts.single.evidence.single.id, '99');
      expect(insight.facts.single.evidence.single.quote, isNull);
      expect(insight.profileUpdateCandidates.single.field, '7');
      expect(insight.profileUpdateCandidates.single.value, 'true');
      expect(insight.profileUpdateCandidates.single.action, 'candidate');
      expect(insight.relationshipUpdates.single.personName, '100');
      expect(insight.relationshipUpdates.single.summary, 'false');
      expect(insight.relationshipUpdates.single.relationship, isNull);
      expect(insight.contradictions.single.oldMemoryId, '55');
      expect(insight.contradictions.single.newEvidence, 'true');
      expect(insight.contradictions.single.interpretation, '9');
    });
  });

  group('InsightRepository', () {
    test('lists saved insights and removes deleted entries from index',
        () async {
      SharedPreferences.setMockInitialValues({});
      const repository = InsightRepository();
      final date = DateTime(2026, 7, 3);
      final first = _insight(
        entryId: 'first',
        date: date,
        personName: '小林',
      );
      final second = _insight(
        entryId: 'second',
        date: date.add(const Duration(days: 1)),
        personName: '妈妈',
      );

      await repository.saveInsight(first);
      await repository.saveInsight(second);
      await repository.deleteForEntry('first');

      final insights = await repository.listInsights();

      expect(insights.map((item) => item.entryId), ['second']);
      expect(insights.single.relationshipUpdates.single.personName, '妈妈');
    });

    test('ignores invalid insight and status storage values', () async {
      final date = DateTime(2026, 7, 3);
      final valid = _insight(entryId: 'valid', date: date);
      SharedPreferences.setMockInitialValues({
        'diary.insights.index': <Object?>[
          'valid',
          'broken',
          12,
          'array',
          'list',
        ],
        'diary.insights.latest': 'broken',
        'diary.insights.valid': jsonEncode(valid.toJson()),
        'diary.insights.broken': '{broken',
        'diary.insights.array': '[]',
        'diary.insights.list': <String>['bad'],
        'diary.insights.status.valid': jsonEncode(DiaryAnalysisStatus(
          entryId: 'valid',
          state: DiaryAnalysisState.completed,
          updatedAt: date,
        ).toJson()),
        'diary.insights.status.broken': '{broken',
        'diary.insights.status.array': '[]',
        'diary.insights.status.list': <String>['bad'],
      });
      const repository = InsightRepository();

      expect(await repository.getLatestInsight(), isNull);
      expect(await repository.getInsight('broken'), isNull);
      expect(await repository.getInsight('array'), isNull);
      expect(await repository.getInsight('list'), isNull);
      expect(await repository.getStatus('valid'), isNotNull);
      expect(await repository.getStatus('broken'), isNull);
      expect(await repository.getStatus('array'), isNull);
      expect(await repository.getStatus('list'), isNull);
      final insights = await repository.listInsights();
      final prefs = await SharedPreferences.getInstance();

      expect(insights.map((item) => item.entryId), ['valid']);
      expect(prefs.getStringList('diary.insights.index'), ['valid']);
      expect(prefs.get('diary.insights.latest'), isNull);
      expect(prefs.get('diary.insights.broken'), isNull);
      expect(prefs.get('diary.insights.array'), isNull);
      expect(prefs.get('diary.insights.list'), ['bad']);
      expect(prefs.get('diary.insights.status.broken'), isNull);
      expect(prefs.get('diary.insights.status.array'), isNull);
      expect(prefs.get('diary.insights.status.list'), ['bad']);
    });

    test('save recovers when insight index has a wrong type', () async {
      SharedPreferences.setMockInitialValues({
        'diary.insights.index': 'legacy-bad-index',
      });
      const repository = InsightRepository();
      final date = DateTime(2026, 7, 3);

      await repository.saveInsight(_insight(entryId: 'saved', date: date));
      final prefs = await SharedPreferences.getInstance();

      expect(prefs.getStringList('diary.insights.index'), ['saved']);
      expect((await repository.listInsights()).single.entryId, 'saved');
    });
  });

  group('AiAnalysisQueueRepository', () {
    test('a rebuilt queue displays and claims the oldest pending diary first',
        () async {
      SharedPreferences.setMockInitialValues({});
      const queue = AiAnalysisQueueRepository();
      const runner = AiAnalysisQueueRunner();
      final newest = _entry(id: 'newest', date: DateTime(2026, 7, 21));
      final oldest = _entry(id: 'oldest', date: DateTime(2026, 7, 1));
      await const DiaryRepository().saveImportedEntries([newest, oldest]);
      await runner.rebuildQueue();

      expect((await queue.snapshotForDisplay()).jobs.first.id, oldest.id);
      expect(
          (await queue.snapshot(liveDisplay: true)).jobs.first.id, oldest.id);

      await queue.setPaused(false);
      expect((await queue.nextRunnableJob())?.id, oldest.id);
      expect((await queue.snapshotForDisplay()).currentJob?.id, oldest.id);
    });

    test('an index-only queue displays and claims the oldest diary first',
        () async {
      SharedPreferences.setMockInitialValues({});
      const queue = AiAnalysisQueueRepository();
      final newest = _entry(id: 'index-newest', date: DateTime(2026, 7, 21));
      final oldest = _entry(id: 'index-oldest', date: DateTime(2026, 7, 1));
      await const DiaryRepository().saveImportedEntries([newest, oldest]);
      await queue.enqueueEmbeddingRebuildEntry(newest);
      final oldestJob = await queue.enqueueEmbeddingRebuildEntry(oldest);

      expect((await queue.snapshotForDisplay()).currentJob?.id, oldestJob.id);
      expect((await queue.nextRunnableJob())?.id, oldestJob.id);
    });

    test('backups requeue missing daily work even when a vector survives',
        () async {
      SharedPreferences.setMockInitialValues({});
      const queue = AiAnalysisQueueRepository();
      await queue.setPaused(true);
      final partial = _entry(id: 'restored-partial');
      final fresh = _entry(id: 'restored-new');
      final local = _entry(id: 'unchanged-local');
      await const DiaryRepository()
          .saveImportedEntries([partial, fresh, local]);
      await queue.enqueueEntry(local, batchId: 'local-batch');
      final oldDaily = await queue.enqueueEntry(partial, batchId: 'old-batch');
      await queue.enqueueEmbeddingRebuildEntry(partial);
      await _saveTestEmbedding(
        repository: const AiEmbeddingRepository(),
        service: const EmbeddingService(),
        entryId: partial.id,
        sourceType: AiEmbeddingSourceType.entry,
        sourceId: partial.id,
        text: partial.content,
        generatedAt: partial.updatedAt,
      );

      await const AiAnalysisQueueRunner()
          .reconcileRestoredEntries([partial, fresh]);

      final partialJob = await queue.getJob(partial.id);
      expect(partialJob?.type, AiAnalysisJobType.diary);
      expect(partialJob?.batchId, startsWith('restore:'));
      expect(partialJob!.idempotencyGeneration,
          greaterThan(oldDaily.idempotencyGeneration));
      expect((await queue.getJob(fresh.id))?.batchId, partialJob?.batchId);
      expect(await queue.getJob('embedding:${partial.id}'), isNull);
      expect((await queue.getJob(local.id))?.batchId, 'local-batch');
      expect((await queue.listJobs()).map((job) => job.id),
          unorderedEquals([partial.id, fresh.id, local.id]));
      expect(await queue.isPaused(), isTrue);
    });

    test('rebuild replaces old progress with work for current diaries',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      const queue = AiAnalysisQueueRepository();
      const summaries = EntrySummaryRepository();
      final entry = _entry(id: 'needs-daily');
      final indexed = _entry(id: 'needs-vectors');
      final removed = _entry(id: 'orphan', date: DateTime(2025, 1));
      await diaries.saveImportedEntries([entry, indexed]);
      await queue.enqueueEntry(removed);
      await queue.enqueueMonthSummary(removed.date);
      final old = await queue.enqueueEntry(entry);
      await queue.saveJob(
          old.copyWith(state: AiAnalysisJobState.failed, retryCount: 4));
      await summaries.saveSummary(
          _summaryForTest(entry: indexed, brief: '已有摘要', importance: 0.5));
      await summaries.saveSegments(
          indexed.id, const EntrySummaryService().buildSegments(indexed));
      await const InsightRepository()
          .saveInsight(_insight(entryId: indexed.id, date: indexed.date));

      final count = await const AiAnalysisQueueRunner().rebuildQueue();
      final jobs = await queue.listJobs();

      expect(count, 4);
      expect(
          jobs.map((job) => job.id),
          unorderedEquals([
            entry.id,
            'embedding:${indexed.id}',
            PeriodSummaryRepository.monthId(entry.date),
            PeriodSummaryRepository.yearId(entry.date.year),
          ]));
      expect(jobs.map((job) => job.batchId).toSet(), hasLength(1));
      expect(jobs.every((job) => job.canRun && job.retryCount == 0), isTrue);
      expect(await queue.isPaused(), isTrue);
      expect(await summaries.getSummary(indexed.id), isNotNull);
      expect(await const InsightRepository().getInsight(indexed.id), isNotNull);
    });

    test(
        'clearing daily analysis and vectors queues every eligible diary in one paused batch',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      const queue = AiAnalysisQueueRepository();
      final now = DateTime(2025, 7, 1);
      final entries = [
        for (var i = 0; i < 361; i++)
          _entry(
              id: 'reset-full-$i',
              date: now.add(Duration(days: i ~/ 13)),
              content: '日记正文 $i'),
      ];
      final blank = _entry(id: 'reset-blank', date: now, content: '   ');
      await diaries.saveImportedEntries([...entries, blank]);
      await queue.enqueueEntries(entries.take(193), batchId: 'old-partial');
      final first = (await queue.getJob(entries.first.id))!;
      await queue.saveJob(first.copyWith(
          state: AiAnalysisJobState.completed,
          currentStage: AiAnalysisStage.completed));
      await const InsightRepository()
          .saveInsight(_insight(entryId: first.id, date: now));
      const embeddingRepository = AiEmbeddingRepository();
      await _saveTestEmbedding(
          repository: embeddingRepository,
          service: const EmbeddingService(),
          entryId: first.id,
          sourceType: AiEmbeddingSourceType.entry,
          sourceId: first.id,
          text: entries.first.content,
          generatedAt: now);

      final queued =
          await clearLocalData({LocalDataKind.daily, LocalDataKind.embeddings});
      final jobs = await queue.listJobs();
      expect(queued, 361);
      expect(jobs.map((job) => job.entryId).toSet(),
          entries.map((entry) => entry.id).toSet());
      expect(jobs.map((job) => job.batchId).toSet().single,
          startsWith(AiAnalysisJob.dailyRebuildBatchPrefix));
      expect(
          jobs.every((job) =>
              job.state == AiAnalysisJobState.pending && job.retryCount == 0),
          isTrue);
      expect((await queue.getJob(first.id))!.idempotencyGeneration,
          greaterThan(first.idempotencyGeneration));
      expect(await queue.isPaused(), isTrue);
      expect(await const InsightRepository().getInsight(first.id), isNull);
      expect(await embeddingRepository.listByType(AiEmbeddingSourceType.entry),
          isEmpty);
      expect(await diaries.listEntryDates(), hasLength(362));
    });

    test('continue fills a legacy partial period queue before releasing pause',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      const queue = AiAnalysisQueueRepository();
      final month = DateTime(2025, 7);
      final entries = List.generate(
          361,
          (i) => _entry(
              id: 'legacy-reset-$i',
              date: month.add(Duration(days: i ~/ 13)),
              content: '旧版日记 $i'));
      await diaries.saveImportedEntries(entries);
      await queue.enqueueEntries(entries.take(193), batchId: 'legacy');
      final period = PeriodSummaryRepository.yearId(month.year);
      await queue.saveJob(AiAnalysisJob(
          id: period,
          entryId: period,
          targetId: period,
          type: AiAnalysisJobType.yearSummary,
          pipelineVersion: 1,
          state: AiAnalysisJobState.pending,
          currentStage: AiAnalysisStage.queued,
          createdAt: month,
          updatedAt: month));
      await queue.setPaused(true);

      await const AiAnalysisQueueRunner().prepareToContinue();

      final snapshot = await queue.snapshot();
      final diaryJobs =
          snapshot.jobs.where((job) => job.type == AiAnalysisJobType.diary);
      expect(diaryJobs, hasLength(361));
      expect(diaryJobs.where((job) => job.batchId == 'legacy'), hasLength(193));
      expect(
          snapshot.jobs
              .where((job) => job.type == AiAnalysisJobType.monthSummary),
          hasLength(1));
      expect(snapshot.runningJobs, isEmpty);
      expect(snapshot.isPaused, isFalse);
    });

    test('display snapshots never fail a running task based on its age',
        () async {
      SharedPreferences.setMockInitialValues({});
      const repository = AiAnalysisQueueRepository();
      final old = DateTime.now().subtract(const Duration(minutes: 11));
      final job = AiAnalysisJob(
          id: 'display-running',
          entryId: 'display-running',
          pipelineVersion: 1,
          state: AiAnalysisJobState.running,
          currentStage: AiAnalysisStage.embedding,
          createdAt: old,
          updatedAt: old);
      await repository.saveJob(job);
      expect((await repository.snapshot()).currentJob?.id, job.id);
      expect((await repository.snapshotForDisplay()).currentJob?.id, job.id);
      expect(
          (await repository.getJob(job.id))?.state, AiAnalysisJobState.running);
    });

    test('queue listeners are notified only for state and stage changes',
        () async {
      SharedPreferences.setMockInitialValues({});
      const repository = AiAnalysisQueueRepository();
      final now = DateTime(2026, 12, 7);
      final initialVersion = AiAnalysisQueueBus.version.value;
      final initialProgress = AiAnalysisQueueBus.progressVersion.value;
      final job = AiAnalysisJob(
          id: 'notify-job',
          entryId: 'notify-job',
          pipelineVersion: 1,
          state: AiAnalysisJobState.pending,
          currentStage: AiAnalysisStage.queued,
          createdAt: now,
          updatedAt: now);
      await repository.saveJob(job);
      expect(AiAnalysisQueueBus.version.value, initialVersion + 1);
      final versionAfterEnqueue = AiAnalysisQueueBus.version.value;
      final progressAfterEnqueue = AiAnalysisQueueBus.progressVersion.value;
      await repository.saveJob(job
          .copyWith(updatedAt: now.add(const Duration(seconds: 1)), stageLogs: [
        AiAnalysisStageLog(
            stage: AiAnalysisStage.queued,
            startedAt: now,
            message: 'queued metadata updated')
      ]));
      expect(AiAnalysisQueueBus.version.value, versionAfterEnqueue);
      expect(AiAnalysisQueueBus.progressVersion.value, progressAfterEnqueue);
      await repository.saveJob(job.copyWith(
          state: AiAnalysisJobState.running,
          currentStage: AiAnalysisStage.preparing,
          updatedAt: now));
      expect(AiAnalysisQueueBus.version.value, versionAfterEnqueue + 1);
      expect(
          AiAnalysisQueueBus.progressVersion.value, progressAfterEnqueue + 1);
      final versionAfterStart = AiAnalysisQueueBus.version.value;
      await repository.saveJob(job.copyWith(
          state: AiAnalysisJobState.running,
          currentStage: AiAnalysisStage.embedding,
          updatedAt: now));
      expect(AiAnalysisQueueBus.version.value, versionAfterStart);
      expect(
          AiAnalysisQueueBus.progressVersion.value, progressAfterEnqueue + 2);
    });

    test('job round trips stage logs and reads legacy jobs', () {
      final date = DateTime(2026, 7, 3);
      final job = AiAnalysisJob(
        id: 'job',
        entryId: 'entry',
        pipelineVersion: 1,
        state: AiAnalysisJobState.running,
        currentStage: AiAnalysisStage.embedding,
        createdAt: date,
        updatedAt: date,
        stageLogs: [
          AiAnalysisStageLog(
            stage: AiAnalysisStage.embedding,
            startedAt: date,
            message: '生成多级向量',
            inputSummary: 'entryId=entry',
            outputSummary: 'completed=segmenting',
            retryCount: 1,
          ),
        ],
        summaryId: 'entry',
        segmentIds: const ['entry#s1', 'entry#s2'],
        embeddingIds: const [
          'entry:entry',
          'summary:entry',
          'segment:entry#s1',
          'segment:entry#s2',
        ],
        insightId: 'entry',
        retrievalTraceId: 'entry',
        batchId: 'batch:1',
        batchLabel: '导入 2026',
      );
      final restored = AiAnalysisJob.fromJson(job.toJson());
      final legacy = AiAnalysisJob.fromJson({
        'id': 'legacy',
        'entryId': 'entry',
        'pipelineVersion': 1,
        'state': 'pending',
        'currentStage': 'queued',
        'createdAt': date.toIso8601String(),
        'updatedAt': date.toIso8601String(),
      });
      final malformed = AiAnalysisJob.fromJson({
        'id': 42,
        'entryId': 43,
        'pipelineVersion': '7',
        'state': <String>['pending'],
        'currentStage': 12,
        'createdAt': <String>['bad'],
        'updatedAt': null,
        'completedStages': 'queued',
        'stageLogs': [
          'bad',
          {12: 'ignored'},
          {
            'stage': 'embedding',
            'startedAt': date.toIso8601String(),
            'message': 99,
            'retryCount': '3',
          },
        ],
        'summaryId': 44,
        'segmentIds': ['42#s1', 12, null],
        'embeddingIds': ['entry:42', 13],
        'insightId': ['bad'],
        'retrievalTraceId': '42',
        'retryCount': '2',
        'lastError': <String>['bad'],
      });

      expect(restored.stageLogs.single.stage, AiAnalysisStage.embedding);
      expect(restored.stageLogs.single.outputSummary, 'completed=segmenting');
      expect(restored.summaryId, 'entry');
      expect(restored.segmentIds, ['entry#s1', 'entry#s2']);
      expect(restored.embeddingIds, [
        'entry:entry',
        'summary:entry',
        'segment:entry#s1',
        'segment:entry#s2',
      ]);
      expect(restored.insightId, 'entry');
      expect(restored.retrievalTraceId, 'entry');
      expect(restored.batchId, 'batch:1');
      expect(restored.batchLabel, '导入 2026');
      expect(legacy.stageLogs, isEmpty);
      expect(legacy.summaryId, isNull);
      expect(legacy.segmentIds, isEmpty);
      expect(legacy.embeddingIds, isEmpty);
      expect(legacy.batchId, isNull);
      expect(malformed.id, '42');
      expect(malformed.entryId, '43');
      expect(malformed.pipelineVersion, 7);
      expect(malformed.state, AiAnalysisJobState.pending);
      expect(malformed.currentStage, AiAnalysisStage.queued);
      expect(malformed.completedStages, isEmpty);
      expect(malformed.stageLogs, hasLength(2));
      expect(malformed.stageLogs.first.stage, AiAnalysisStage.queued);
      expect(malformed.stageLogs.last.stage, AiAnalysisStage.embedding);
      expect(malformed.stageLogs.last.message, '99');
      expect(malformed.stageLogs.last.retryCount, 3);
      expect(malformed.summaryId, isNull);
      expect(malformed.segmentIds, ['42#s1']);
      expect(malformed.embeddingIds, ['entry:42']);
      expect(malformed.insightId, isNull);
      expect(malformed.retrievalTraceId, '42');
      expect(malformed.retryCount, 2);
      expect(malformed.lastError, isNull);
    });

    test('snapshot exposes queue progress counts', () {
      final date = DateTime(2026, 7, 3);
      final running = AiAnalysisJob(
        id: 'running',
        entryId: 'running',
        pipelineVersion: 1,
        state: AiAnalysisJobState.running,
        currentStage: AiAnalysisStage.embedding,
        createdAt: date,
        updatedAt: date,
        batchId: 'batch:1',
        batchLabel: '批量补建',
      );
      final pending = AiAnalysisJob(
        id: 'pending',
        entryId: 'pending',
        pipelineVersion: 1,
        state: AiAnalysisJobState.pending,
        currentStage: AiAnalysisStage.queued,
        createdAt: date,
        updatedAt: date,
        batchId: 'batch:1',
        batchLabel: '批量补建',
      );
      final incomplete = AiAnalysisJob(
        id: 'incomplete',
        entryId: 'incomplete',
        pipelineVersion: 1,
        state: AiAnalysisJobState.incomplete,
        currentStage: AiAnalysisStage.generatingInsight,
        createdAt: date,
        updatedAt: date,
      );
      final completed = AiAnalysisJob(
        id: 'completed',
        entryId: 'completed',
        pipelineVersion: 1,
        state: AiAnalysisJobState.completed,
        currentStage: AiAnalysisStage.completed,
        createdAt: date,
        updatedAt: date,
      );
      final snapshot = AiAnalysisQueueSnapshot(
        jobs: [running, pending, incomplete, completed],
        currentJob: running,
      );

      expect(snapshot.runnableCount, 2);
      expect(snapshot.waitingCount, 2);
      expect(snapshot.incompleteCount, 1);
      expect(snapshot.completedCount, 1);
      expect(snapshot.totalTrackedCount, 4);
      expect(snapshot.activeOrdinal, 1);
      expect(snapshot.remainingStageCount, 21);
      expect(snapshot.estimatedRemainingLabel, '约 4 分钟');
      expect(snapshot.estimateSampleCount, 0);
      expect(snapshot.averageStageDurationLabel, '约 8 秒');
      expect(snapshot.batches, hasLength(1));
      expect(snapshot.batches.single.label, '批量补建');
      expect(snapshot.batches.single.progressLabel, '0/2');
      expect(snapshot.batches.single.runnableCount, 1);
      expect(snapshot.batchForJob('running')?.ordinalOf('running'), 1);
      expect(snapshot.batchForJob('pending')?.ordinalOf('pending'), 2);
      expect(snapshot.batchForJob('missing'), isNull);
    });

    test('orders diary jobs before month and year summaries', () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const repository = AiAnalysisQueueRepository();
      final date = DateTime(2026, 7, 3);

      await repository.saveJob(AiAnalysisJob(
        id: 'year:2026',
        entryId: 'year:2026',
        type: AiAnalysisJobType.yearSummary,
        targetId: 'year:2026',
        pipelineVersion: 1,
        state: AiAnalysisJobState.pending,
        currentStage: AiAnalysisStage.queued,
        createdAt: date,
        updatedAt: date,
      ));
      await repository.saveJob(AiAnalysisJob(
        id: 'month:2026-07',
        entryId: 'month:2026-07',
        type: AiAnalysisJobType.monthSummary,
        targetId: 'month:2026-07',
        pipelineVersion: 1,
        state: AiAnalysisJobState.pending,
        currentStage: AiAnalysisStage.queued,
        createdAt: date.add(const Duration(seconds: 1)),
        updatedAt: date,
      ));
      await repository.saveJob(AiAnalysisJob(
        id: 'entry-late',
        entryId: 'entry-late',
        pipelineVersion: 1,
        state: AiAnalysisJobState.pending,
        currentStage: AiAnalysisStage.queued,
        createdAt: date.add(const Duration(seconds: 2)),
        updatedAt: date,
      ));

      final jobs = await repository.listJobs();
      final next = await repository.nextRunnableJob();

      expect(jobs.map((job) => job.id), [
        'entry-late',
        'month:2026-07',
        'year:2026',
      ]);
      expect(next?.id, 'entry-late');
    });

    test('snapshot estimates remaining time from completed stage logs', () {
      final date = DateTime(2026, 7, 3);
      final pending = AiAnalysisJob(
        id: 'pending',
        entryId: 'pending',
        pipelineVersion: 1,
        state: AiAnalysisJobState.pending,
        currentStage: AiAnalysisStage.queued,
        createdAt: date,
        updatedAt: date,
      );
      final completed = AiAnalysisJob(
        id: 'completed',
        entryId: 'completed',
        pipelineVersion: 1,
        state: AiAnalysisJobState.completed,
        currentStage: AiAnalysisStage.completed,
        createdAt: date,
        updatedAt: date.add(const Duration(seconds: 6)),
        stageLogs: [
          AiAnalysisStageLog(
            stage: AiAnalysisStage.preparing,
            startedAt: date,
            message: '准备',
          ),
          AiAnalysisStageLog(
            stage: AiAnalysisStage.generatingSummary,
            startedAt: date.add(const Duration(seconds: 2)),
            message: '摘要',
          ),
          AiAnalysisStageLog(
            stage: AiAnalysisStage.embedding,
            startedAt: date.add(const Duration(seconds: 4)),
            message: '向量',
          ),
        ],
      );
      final snapshot = AiAnalysisQueueSnapshot(jobs: [pending, completed]);

      expect(snapshot.remainingStageCount, 7);
      expect(snapshot.estimateSampleCount, 3);
      expect(snapshot.averageStageDurationLabel, '约 2 秒');
      expect(snapshot.estimatedRemainingLabel, '约 1 分钟');
      expect(snapshot.stageCalibrations, hasLength(3));
      expect(
        snapshot.stageCalibrations.map((item) => item.stage),
        containsAll([
          AiAnalysisStage.preparing,
          AiAnalysisStage.generatingSummary,
          AiAnalysisStage.embedding,
        ]),
      );
      expect(
        snapshot.stageCalibrations.map((item) => item.durationLabel),
        everyElement('约 2 秒'),
      );
      expect(
        snapshot.stageCalibrationSummary,
        contains('embedding=约 2 秒(1)'),
      );
    });

    test('snapshot estimates mixed job types with their own stages', () {
      final date = DateTime(2026, 7, 3);
      final diary = AiAnalysisJob(
        id: 'diary',
        entryId: 'diary',
        pipelineVersion: 1,
        state: AiAnalysisJobState.pending,
        currentStage: AiAnalysisStage.queued,
        createdAt: date,
        updatedAt: date,
      );
      final embedding = AiAnalysisJob(
        id: 'embedding:diary',
        entryId: 'diary',
        type: AiAnalysisJobType.embeddingRebuild,
        pipelineVersion: 1,
        state: AiAnalysisJobState.pending,
        currentStage: AiAnalysisStage.queued,
        createdAt: date,
        updatedAt: date,
      );
      final month = AiAnalysisJob(
        id: 'month:2026-07',
        entryId: 'month:2026-07',
        type: AiAnalysisJobType.monthSummary,
        targetId: 'month:2026-07',
        pipelineVersion: 1,
        state: AiAnalysisJobState.pending,
        currentStage: AiAnalysisStage.queued,
        createdAt: date,
        updatedAt: date,
      );
      final year = AiAnalysisJob(
        id: 'year:2026',
        entryId: 'year:2026',
        type: AiAnalysisJobType.yearSummary,
        targetId: 'year:2026',
        pipelineVersion: 1,
        state: AiAnalysisJobState.incomplete,
        currentStage: AiAnalysisStage.generatingSummary,
        completedStages: const [AiAnalysisStage.preparing],
        createdAt: date,
        updatedAt: date,
      );
      final completedMonth = AiAnalysisJob(
        id: 'month:2026-06',
        entryId: 'month:2026-06',
        type: AiAnalysisJobType.monthSummary,
        targetId: 'month:2026-06',
        pipelineVersion: 1,
        state: AiAnalysisJobState.completed,
        currentStage: AiAnalysisStage.completed,
        createdAt: date,
        updatedAt: date.add(const Duration(seconds: 20)),
      );
      final snapshot = AiAnalysisQueueSnapshot(
        jobs: [diary, embedding, month, year, completedMonth],
      );

      expect(snapshot.remainingStageCount, 17);
      expect(snapshot.averageStageDurationLabel, '约 5 秒');
      expect(snapshot.estimatedRemainingLabel, '约 3 分钟');
    });

    test('paused queue keeps jobs visible but does not return runnable work',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const repository = AiAnalysisQueueRepository();
      final entry = _entry(
        id: 'paused-queue-entry',
        content: '暂停时仍然保留在队列里。',
      );

      await repository.enqueueEntry(entry);
      await repository.setPaused(true);

      final snapshot = await repository.snapshot();
      final runnable = await repository.nextRunnableJob();

      expect(snapshot.isPaused, isTrue);
      expect(snapshot.hasVisibleWork, isTrue);
      expect(snapshot.currentJob, isNull);
      expect(snapshot.runnableCount, 1);
      expect(runnable, isNull);

      await repository.setPaused(false);
      expect((await repository.nextRunnableJob())?.id, entry.id);
    });

    test('reenqueue resets failed job with current entry version', () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const repository = AiAnalysisQueueRepository();
      final date = DateTime(2026, 7, 3);
      final entry = _entry(
        id: 'entry',
        date: date,
        content: '今天需要重新分析。',
      );
      await repository.saveJob(AiAnalysisJob(
        id: entry.id,
        entryId: entry.id,
        pipelineVersion: 1,
        state: AiAnalysisJobState.failed,
        currentStage: AiAnalysisStage.generatingInsight,
        createdAt: date,
        updatedAt: date,
        retryCount: 5,
        lastError: 'failed',
      ));

      final job = await repository.enqueueEntry(entry);

      expect(job.state, AiAnalysisJobState.pending);
      expect(job.currentStage, AiAnalysisStage.queued);
      expect(job.retryCount, 0);
      expect(job.lastError, isNull);
      expect(job.pipelineVersion, entry.updatedAt.microsecondsSinceEpoch);
      expect((await repository.listJobs()).single.id, entry.id);
    });

    test('manual retry resets failed jobs even after retry limit', () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const repository = AiAnalysisQueueRepository();
      final date = DateTime(2026, 7, 3);
      await repository.saveJob(AiAnalysisJob(
        id: 'retry-limit-job',
        entryId: 'retry-limit-job',
        pipelineVersion: 1,
        state: AiAnalysisJobState.failed,
        currentStage: AiAnalysisStage.generatingInsight,
        createdAt: date,
        updatedAt: date,
        retryCount: 3,
        lastError: 'AI 请求失败',
      ));

      final count = await repository.retryFailedJobs();
      final job = await repository.getJob('retry-limit-job');

      expect(count, 1);
      expect(job?.state, AiAnalysisJobState.incomplete);
      expect(job?.retryCount, 0);
      expect(job?.lastError, isNull);
      expect(job?.canRun, isTrue);
      expect(job?.stageLogs.last.message, '用户手动重试');
    });

    test('failed jobs require an explicit manual retry before running', () {
      final date = DateTime(2026, 7, 3);
      final job = AiAnalysisJob(
        id: 'explicit-retry-job',
        entryId: 'explicit-retry-job',
        pipelineVersion: 1,
        state: AiAnalysisJobState.failed,
        currentStage: AiAnalysisStage.generatingInsight,
        createdAt: date,
        updatedAt: date,
        retryCount: 1,
      );

      expect(job.canRun, isFalse);
      expect(job.canRetry, isTrue);
    });

    test('ignores invalid stored jobs and repairs the queue index', () async {
      final date = DateTime(2026, 7, 3);
      final valid = AiAnalysisJob(
        id: 'valid',
        entryId: 'valid',
        pipelineVersion: 1,
        state: AiAnalysisJobState.pending,
        currentStage: AiAnalysisStage.queued,
        createdAt: date,
        updatedAt: date,
      );
      SharedPreferences.setMockInitialValues({
        'ai.analysis.jobs.index': <Object?>[
          'valid',
          'broken',
          12,
          'array',
          'list',
        ],
        'ai.analysis.jobs.valid': jsonEncode(valid.toJson()),
        'ai.analysis.jobs.broken': '{broken',
        'ai.analysis.jobs.array': '[]',
        'ai.analysis.jobs.list': <String>['bad'],
      });
      const repository = AiAnalysisQueueRepository();

      final jobs = await repository.listJobs();
      final prefs = await SharedPreferences.getInstance();

      expect(jobs.map((job) => job.id), ['valid']);
      expect(await repository.getJob('broken'), isNull);
      expect(prefs.getStringList('ai.analysis.jobs.index'), ['valid']);
      expect(prefs.get('ai.analysis.jobs.broken'), isNull);
      expect(prefs.get('ai.analysis.jobs.array'), isNull);
      expect(prefs.get('ai.analysis.jobs.list'), ['bad']);
    });

    test('save operations recover when the queue index has a wrong type',
        () async {
      SharedPreferences.setMockInitialValues({
        'ai.analysis.jobs.index': 'legacy-bad-index',
      });
      const repository = AiAnalysisQueueRepository();
      final date = DateTime(2026, 7, 3);
      final entry = _entry(
        id: 'queued-entry',
        date: date,
        content: '保存后需要进入 AI 队列。',
      );

      await repository.enqueueEntry(entry);
      final prefs = await SharedPreferences.getInstance();

      expect(prefs.getStringList('ai.analysis.jobs.index'), ['queued-entry']);
      expect((await repository.listJobs()).single.id, 'queued-entry');
      await repository.deleteJob('queued-entry');
      expect(prefs.getStringList('ai.analysis.jobs.index'), isEmpty);
    });

    test('schedules stale running jobs for recovery with a stage log',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const repository = AiAnalysisQueueRepository();
      final old = DateTime.now().subtract(const Duration(minutes: 21));
      final job = AiAnalysisJob(
        id: 'stale-running',
        entryId: 'stale-running',
        pipelineVersion: 1,
        state: AiAnalysisJobState.running,
        currentStage: AiAnalysisStage.embedding,
        createdAt: old,
        updatedAt: old,
        retryCount: 1,
        stageLogs: [
          AiAnalysisStageLog(
            stage: AiAnalysisStage.embedding,
            startedAt: old,
            message: '生成多级向量',
            retryCount: 1,
          ),
        ],
      );
      await repository.saveJob(job);

      final reserved = AiAnalysisJob(
        id: 'active-worker',
        entryId: 'active-worker',
        pipelineVersion: 1,
        state: AiAnalysisJobState.running,
        currentStage: AiAnalysisStage.embedding,
        createdAt: old,
        updatedAt: old,
      );
      await repository.saveJob(reserved);
      expect(await repository.nextWakeAt(reservedEntryIds: {reserved.entryId}),
          old.add(const Duration(minutes: 20)));
      final runnable =
          await repository.nextRunnableJob(reservedIds: {reserved.id});
      final repaired = await repository.getJob(job.id);

      expect(runnable, isNull);
      expect((await repository.getJob(reserved.id))?.state,
          AiAnalysisJobState.running);
      expect(repaired?.state, AiAnalysisJobState.incomplete);
      expect(repaired?.currentStage, AiAnalysisStage.embedding);
      expect(repaired?.retryCount, 1);
      expect(repaired!.nextRetryAt,
          repaired.updatedAt.add(const Duration(seconds: 5)));
      expect(repaired.stageLogs.last.message, '检测到上次任务中断，自动恢复');
      expect(repaired.stageLogs.last.stage, AiAnalysisStage.embedding);
      expect(repaired.stageLogs.last.error, contains('超过 20 分钟未更新'));
    });

    test('runner updates diary status when restoring stale queue jobs',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const queueRepository = AiAnalysisQueueRepository();
      const insightRepository = InsightRepository();
      final old = DateTime.now().subtract(const Duration(minutes: 6));
      final job = AiAnalysisJob(
        id: 'interrupted-status',
        entryId: 'interrupted-status',
        pipelineVersion: 1,
        state: AiAnalysisJobState.running,
        currentStage: AiAnalysisStage.generatingInsight,
        createdAt: old,
        updatedAt: old,
      );
      await queueRepository.saveJob(job);
      await insightRepository.saveStatus(DiaryAnalysisStatus(
        entryId: job.entryId,
        state: DiaryAnalysisState.analyzing,
        updatedAt: old,
        message: '生成今日分析',
      ));
      expect(await queueRepository.nextWakeAt(),
          old.add(const Duration(minutes: 5)));

      await const AiAnalysisQueueRunner().processUntilIdle(maxJobs: 0);

      final repairedJob = await queueRepository.getJob(job.id);
      final status = await insightRepository.getStatus(job.entryId);

      expect(repairedJob?.state, AiAnalysisJobState.incomplete);
      expect(status?.state, DiaryAnalysisState.incomplete);
      expect(status?.message, '上次任务中断，已安排自动恢复');
    });

    test('runner discards queued jobs for missing diary entries', () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const queueRepository = AiAnalysisQueueRepository();
      const insightRepository = InsightRepository();
      final date = DateTime(2026, 7, 3);
      await queueRepository.saveJob(AiAnalysisJob(
        id: 'missing-entry-job',
        entryId: 'missing-entry-job',
        pipelineVersion: 1,
        state: AiAnalysisJobState.pending,
        currentStage: AiAnalysisStage.queued,
        createdAt: date,
        updatedAt: date,
        batchId: 'backfill:test',
        batchLabel: '补建缺失资料',
      ));

      await const AiAnalysisQueueRunner().processUntilIdle(maxJobs: 1);

      final job = await queueRepository.getJob('missing-entry-job');
      final status = await insightRepository.getStatus('missing-entry-job');
      final snapshot = await queueRepository.snapshot();

      expect(job, isNull);
      expect(status?.state, DiaryAnalysisState.completed);
      expect(status?.message, contains('已从整理队列移除'));
      expect(snapshot.failedCount, 0);
      expect(snapshot.runnableCount, 0);
      expect(snapshot.hasVisibleWork, isFalse);
    });

    test('runner builds queued month summary jobs', () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      const queueRepository = AiAnalysisQueueRepository();
      const periodRepository = PeriodSummaryRepository();
      final client = _PeriodSummaryAiClientService();
      final entry = _entry(
        id: 'queued-month-entry',
        date: DateTime(2026, 7, 6),
        content: '这个月开始规律散步，也更能觉察焦虑。',
      );
      await diaryRepository.saveEntry(entry);
      await summaryRepository.saveSummary(_summaryForTest(
        entry: entry,
        brief: '这个月开始规律散步，也更能觉察焦虑。',
        importance: 0.6,
      ));
      await _seedPeriodThreads([..._earlierPeriodEntries(), entry]);
      await queueRepository.enqueueMonthSummary(DateTime(2026, 7));

      await AiAnalysisQueueRunner(
        periodSummaryService: PeriodSummaryService(client: client),
      ).processUntilIdle(maxJobs: 1);

      final job = await queueRepository.getJob(
        PeriodSummaryRepository.monthId(DateTime(2026, 7)),
      );
      final summary = await periodRepository.getSummary(
        PeriodSummaryRepository.monthId(DateTime(2026, 7)),
      );
      final status = await periodRepository.getStatus(
        PeriodSummaryRepository.monthId(DateTime(2026, 7)),
      );

      expect(job?.type, AiAnalysisJobType.monthSummary);
      expect(job?.state, AiAnalysisJobState.completed, reason: job?.lastError);
      expect(job?.completedStages, contains(AiAnalysisStage.preparing));
      expect(job?.completedStages, contains(AiAnalysisStage.segmenting));
      expect(job?.completedStages, contains(AiAnalysisStage.embedding));
      expect(job?.completedStages, contains(AiAnalysisStage.generatingSummary));
      expect(job?.stageLogs.map((log) => log.message), contains('补齐当期摘要和片段'));
      expect(job?.stageLogs.map((log) => log.message), contains('补齐当期多级向量'));
      expect(summary?.generator, 'ai-thread-v2');
      expect(status?.state, PeriodSummaryState.completed);
    });

    test('month preparation validates ready vectors without another AI call',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaries = DiaryRepository();
      const queue = AiAnalysisQueueRepository();
      final entry = _entry(id: 'month-local-vector-validation');
      await diaries.saveEntry(entry);
      final vectors = _CountingEmbeddingService();
      final runner = AiAnalysisQueueRunner(
        embeddingService: vectors,
        periodSummaryService: PeriodSummaryService(
          client: _PeriodSummaryAiClientService(),
        ),
      );
      await queue.enqueueEmbeddingRebuildEntry(entry);
      await runner.processNext();
      expect(vectors.calls, greaterThanOrEqualTo(3));
      vectors.calls = 0;

      final period = await queue.enqueueMonthSummary(entry.date);
      await runner.processNext();
      expect(
          (await queue.getJob(period.id))?.state, AiAnalysisJobState.completed);
      expect(vectors.calls, 0);
    });

    test(
        'runner rebuilds a month if a source diary is trashed while generating',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaries = DiaryRepository();
      const queue = AiAnalysisQueueRepository();
      const periods = PeriodSummaryRepository();
      final requested = Completer<void>();
      final release = Completer<void>();
      final client = _PeriodSummaryAiClientService(beforeReply: () async {
        if (!requested.isCompleted) {
          requested.complete();
          await release.future;
        }
      });
      final kept = _entry(id: 'period-kept');
      final removed = _entry(id: 'period-removed', date: DateTime(2026, 7, 4));
      for (final entry in [kept, removed]) {
        await diaries.saveEntry(entry);
        await const EntrySummaryRepository().saveSummary(
            _summaryForTest(entry: entry, brief: entry.id, importance: 0.5));
      }
      await _seedPeriodThreads([..._earlierPeriodEntries(), kept, removed]);
      final month = await queue.enqueueMonthSummary(kept.date);
      final processing = AiAnalysisQueueRunner(
        periodSummaryService: PeriodSummaryService(client: client),
      ).processUntilIdle(maxJobs: 1);
      try {
        await requested.future.timeout(const Duration(seconds: 5));
        await diaries.moveToTrash(removed.id);
        expect(await periods.getSummary(month.id), isNull);
      } finally {
        release.complete();
        await processing;
      }
      expect(client.requestCount, 2);
      expect((await periods.getSummary(month.id))?.coveredEntryIds, [kept.id]);
      expect(
          (await queue.getJob(month.id))?.state, AiAnalysisJobState.completed);
      expect(await queue.isPaused(), isFalse);
    });

    test(
        'runner retries a period when a cited earlier diary changes mid-request',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaries = DiaryRepository();
      const queue = AiAnalysisQueueRepository();
      const periods = PeriodSummaryRepository();
      final firstRequest = Completer<void>();
      final release = Completer<void>();
      final client = _PeriodSummaryAiClientService(beforeReply: () async {
        if (firstRequest.isCompleted) return;
        firstRequest.complete();
        await release.future;
      });
      final current = _entry(id: 'current-period-unchanged');
      final previous = _earlierPeriodEntries();
      await _seedPeriodThreads([...previous, current]);
      await const EntrySummaryRepository().saveSummary(
          _summaryForTest(entry: current, brief: '继续记录散步。', importance: 0.5));
      final earlier = previous.first;
      final updated = DiaryEntry.fromJson({
        ...earlier.toJson(),
        'content': '开始试着在晚饭后到公园散步。',
        'updatedAt':
            earlier.updatedAt.add(const Duration(minutes: 1)).toIso8601String(),
      });
      final job = await queue.enqueueMonthSummary(current.date);
      final processing = AiAnalysisQueueRunner(
        periodSummaryService: PeriodSummaryService(client: client),
      ).processUntilIdle(maxJobs: 1);
      try {
        await firstRequest.future.timeout(const Duration(seconds: 5));
        await diaries.saveEntry(updated);
        await _seedPeriodThreads([updated]);
        expect(await periods.getSummary(job.id), isNull);
      } finally {
        release.complete();
        await processing;
      }
      expect(client.requestCount, 2);
      final published = (await periods.getSummary(job.id))!;
      expect(published.passageSourceVersions[earlier.id], updated.updatedAt);
      expect(published.brief, contains('开始试着在晚饭后到公园散步。'));
      expect((await queue.getJob(job.id))?.state, AiAnalysisJobState.completed);
    });

    test('runner completes missing month summaries before year summary',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      const queueRepository = AiAnalysisQueueRepository();
      const periodRepository = PeriodSummaryRepository();
      final client = _PeriodSummaryAiClientService();
      final july = _entry(
        id: 'queued-year-july',
        date: DateTime(2026, 7, 6),
        content: '七月开始规律散步。',
      );
      final august = _entry(
        id: 'queued-year-august',
        date: DateTime(2026, 8, 6),
        content: '八月继续调整节奏。',
      );
      await diaryRepository.saveEntry(july);
      await diaryRepository.saveEntry(august);
      await summaryRepository.saveSummary(_summaryForTest(
        entry: july,
        brief: '七月开始规律散步。',
        importance: 0.55,
      ));
      await summaryRepository.saveSummary(_summaryForTest(
        entry: august,
        brief: '八月继续调整节奏。',
        importance: 0.55,
      ));
      await _seedPeriodThreads([..._earlierPeriodEntries(), july, august]);
      await queueRepository.enqueueYearSummary(2026);

      await AiAnalysisQueueRunner(
        periodSummaryService: PeriodSummaryService(client: client),
      ).processUntilIdle();

      final julySummary = await periodRepository.getSummary(
        PeriodSummaryRepository.monthId(DateTime(2026, 7)),
      );
      final augustSummary = await periodRepository.getSummary(
        PeriodSummaryRepository.monthId(DateTime(2026, 8)),
      );
      final yearSummary = await periodRepository.getSummary(
        PeriodSummaryRepository.yearId(2026),
      );
      final yearJob =
          await queueRepository.getJob(PeriodSummaryRepository.yearId(2026));

      expect(julySummary?.generator, 'ai-thread-v2');
      expect(augustSummary?.generator, 'ai-thread-v2');
      expect(yearSummary?.generator, 'ai-thread-v2');
      expect(yearJob?.state, AiAnalysisJobState.completed);
      expect(client.lastUserPrompt, contains('monthly_threads'));

      final runner = AiAnalysisQueueRunner(
        periodSummaryService: PeriodSummaryService(client: client),
      );
      final callsBefore = client.requestCount;
      await queueRepository.enqueueYearSummary(2026);
      final nowPending = await queueRepository.snapshot();
      expect(nowPending.jobs.where((job) => job.canRun).map((job) => job.type),
          [AiAnalysisJobType.yearSummary]);
      await runner.processUntilIdle();
      expect(client.requestCount - callsBefore, 1);
      expect((await periodRepository.getSummary(julySummary!.id))?.generatedAt,
          julySummary.generatedAt);
      expect(
          (await periodRepository.getSummary(augustSummary!.id))?.generatedAt,
          augustSummary.generatedAt);

      await periodRepository.markEntriesChangedForPeriod(
        id: augustSummary.id,
        entryIds: [august.id],
        currentEntryCount: 1,
      );
      await queueRepository.enqueueYearSummary(2026);
      final staleMonth = await queueRepository.snapshot();
      expect(staleMonth.jobs.where((job) => job.canRun).map((job) => job.id),
          unorderedEquals([augustSummary.id, yearSummary!.id]));
      await runner.processUntilIdle();
      expect(client.requestCount - callsBefore, 3);
      expect((await periodRepository.getSummary(julySummary.id))?.generatedAt,
          julySummary.generatedAt);
    });

    test('year queue reuses a quick review only within the same batch',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const queue = AiAnalysisQueueRepository();
      const periods = PeriodSummaryRepository();
      const diaries = DiaryRepository();
      final entry = _entry(
        id: 'year-quick-review-july',
        date: DateTime(2026, 7, 6),
        content: '七月开始规律散步。',
      );
      await _seedPeriodThreads([..._earlierPeriodEntries(), entry]);
      await diaries.saveEntry(entry);
      await const EntrySummaryRepository().saveSummary(_summaryForTest(
        entry: entry,
        brief: entry.content,
        importance: 0.6,
      ));
      var failFirst = true;
      final client = _PeriodSummaryAiClientService(beforeReply: () async {
        if (!failFirst) return;
        failFirst = false;
        throw const AiClientException('测试中的模型暂不可用');
      });
      final runner = AiAnalysisQueueRunner(
        periodSummaryService: PeriodSummaryService(client: client),
      );
      final monthId = PeriodSummaryRepository.monthId(entry.date);
      await queue.enqueueYearSummary(2026, pipelineVersion: 1);
      await runner.processUntilIdle();
      expect(client.requestCount, 2);
      expect(
          (await periods.getSummary(monthId))?.generator, 'local-fallback-v2');
      expect(
          (await periods.getSummary('year:2026'))?.generator, 'ai-thread-v2');

      await queue.enqueueYearSummary(2026, pipelineVersion: 2);
      await runner.processUntilIdle();
      expect(client.requestCount, 4);
      expect((await periods.getSummary(monthId))?.generator, 'ai-thread-v2');
    });

    test(
        'runner rebuilds a month when an older line is corrected during generation',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaries = DiaryRepository();
      const queue = AiAnalysisQueueRepository();
      const periods = PeriodSummaryRepository();
      final archive = const MemoryRepository().threads();
      final current = _entry(
          id: 'period-correction-current',
          date: DateTime(2026, 7, 6),
          content: '七月继续在晚饭后出去走一走。');
      final history = _earlierPeriodEntries();
      await _seedPeriodThreads([...history, current]);
      await const EntrySummaryRepository().saveSummary(_summaryForTest(
          entry: current, brief: current.content, importance: 0.6));
      final thread = (await archive.archive(asOf: current.date)).single;
      final prior = thread.chain.first.evidence;
      final correction = _entry(
          id: 'period-correction-prior',
          date: DateTime(2025, 6, 12),
          content: '原来我记错了，那次试着散步是早饭之后。');
      var inserted = false;
      final client = _PeriodSummaryAiClientService(beforeReply: () async {
        if (inserted) return;
        inserted = true;
        await diaries.saveEntry(correction);
        await archive.replaceObservations(correction, [
          ThreadObservation(
              thread.id,
              thread.type,
              thread.name,
              ThreadEvidence.anchor(correction, correction.content,
                  ThreadIncrement.stateChange, '纠正散步时段', correction.date),
              supersedesEvidenceId: prior.id),
        ]);
      });
      final month = await queue.enqueueMonthSummary(current.date);
      await AiAnalysisQueueRunner(
              periodSummaryService: PeriodSummaryService(client: client))
          .processUntilIdle();

      expect(client.requestCount, 2);
      final summary = (await periods.getSummary(month.id))!;
      expect(summary.generator, 'ai-thread-v2');
      expect(summary.passageSourceVersions.keys, contains(correction.id));
      expect(
          summary.passageSourceVersions.keys, isNot(contains(prior.entryId)));
      expect(
          (await queue.getJob(month.id))?.state, AiAnalysisJobState.completed);
    });

    test('ignored failed diaries unblock month and year without entering their inputs', () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaries = DiaryRepository();
      const queue = AiAnalysisQueueRepository();
      const periods = PeriodSummaryRepository();
      final included = _entry(id: 'included-july', date: DateTime(2026, 7, 6), content: '晚饭以后继续散步。');
      final failed = _entry(id: 'ignored-july', date: DateTime(2026, 7, 8), content: '987654321');
      final ignoredMonth = _entry(id: 'ignored-august', date: DateTime(2026, 8, 8), content: '123456789');
      await _seedPeriodThreads([..._earlierPeriodEntries(), included, failed, ignoredMonth]);
      await const EntrySummaryRepository().saveSummary(_summaryForTest(
        entry: included, brief: included.content, importance: 0.6,
      ));
      for (final entry in [failed, ignoredMonth]) {
        final job = await queue.enqueueEntry(entry);
        await queue.saveJob(job.copyWith(state: AiAnalysisJobState.failed, lastError: '无法分析数字'));
      }
      final year = await queue.enqueueYearSummary(2026);
      final july = PeriodSummaryRepository.monthId(included.date);
      final august = PeriodSummaryRepository.monthId(ignoredMonth.date);
      expect((await queue.snapshot()).dependencyReasons[july], contains('整理失败'));

      for (final entry in [failed, ignoredMonth]) {
        expect((await queue.ignoreFailedDiary(entry.id))?.state, AiAnalysisJobState.ignored);
        expect((await queue.enqueueEntry(entry)).state, AiAnalysisJobState.ignored);
      }
      final snapshot = await queue.snapshot();
      expect(snapshot.ignoredCount, 2);
      expect(snapshot.failedCount, 0);
      expect(snapshot.dependencyReasons[july], isNull);
      expect(snapshot.dependencyReasons[year.id], isNot(contains('8月')));
      final client = _PeriodSummaryAiClientService();
      await AiAnalysisQueueRunner(periodSummaryService: PeriodSummaryService(client: client)).processUntilIdle();
      expect((await queue.getJob(year.id))?.state, AiAnalysisJobState.completed);
      expect(await periods.getSummary(august), isNull);
      for (final id in [july, year.id]) {
        final summary = (await periods.getSummary(id))!;
        expect(summary.coveredEntryIds, [included.id]);
        expect(summary.contextSourceLines.join(), isNot(contains(failed.id)));
      }
      expect(client.lastUserPrompt, isNot(contains(failed.content)));
      expect(await diaries.getEntryById(failed.id), isNotNull);

      await const AiAnalysisQueueRunner().rebuildQueue();
      expect((await queue.getJob(failed.id))?.state, AiAnalysisJobState.ignored);
      expect((await queue.retryJob(failed.id))?.canRun, isTrue);
      expect((await periods.getStatus(july))?.needsUpdate, isTrue);
      final edited = DiaryEntry.fromJson({
        ...ignoredMonth.toJson(),
        'content': '这次补写了日记正文。',
        'updatedAt': ignoredMonth.updatedAt.add(const Duration(seconds: 1)).toIso8601String(),
      });
      await diaries.saveEntry(edited);
      expect((await queue.enqueueEntry(edited)).state, AiAnalysisJobState.pending);
    });

    test('enqueue year summary seeds month dependencies and waiting reasons',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      const queueRepository = AiAnalysisQueueRepository();
      final july = _entry(
        id: 'seed-year-july',
        date: DateTime(2026, 7, 6),
        content: '七月开始规律散步。',
      );
      final august = _entry(
        id: 'seed-year-august',
        date: DateTime(2026, 8, 6),
        content: '八月继续调整节奏。',
      );
      await diaryRepository.saveEntry(july);
      await diaryRepository.saveEntry(august);
      await summaryRepository.saveSummary(_summaryForTest(
        entry: july,
        brief: '七月开始规律散步。',
        importance: 0.55,
      ));
      await summaryRepository.saveSummary(_summaryForTest(
        entry: august,
        brief: '八月继续调整节奏。',
        importance: 0.55,
      ));

      await queueRepository.enqueueYearSummary(2026);
      final snapshot = await queueRepository.snapshot();

      expect(
        snapshot.jobs.map((job) => job.type),
        containsAll(
            [AiAnalysisJobType.monthSummary, AiAnalysisJobType.yearSummary]),
      );
      expect(snapshot.dependencyReasons[PeriodSummaryRepository.yearId(2026)],
          isNotNull);
      expect(snapshot.dependencyReasons[PeriodSummaryRepository.yearId(2026)],
          contains('月度总结'));
    });

    test('period dependency repair enqueues missing diary jobs', () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaryRepository = DiaryRepository();
      const queueRepository = AiAnalysisQueueRepository();
      final first = _entry(
        id: 'repair-period-dependency-1',
        date: DateTime(2026, 8, 3),
        content: '八月第一篇还没有单日摘要。',
      );
      final second = _entry(
        id: 'repair-period-dependency-2',
        date: DateTime(2026, 8, 4),
        content: '八月第二篇也还没有单日摘要。',
      );
      await diaryRepository.saveEntry(first);
      await diaryRepository.saveEntry(second);
      await queueRepository.saveJob(AiAnalysisJob(
        id: PeriodSummaryRepository.monthId(DateTime(2026, 8)),
        entryId: PeriodSummaryRepository.monthId(DateTime(2026, 8)),
        type: AiAnalysisJobType.monthSummary,
        targetId: PeriodSummaryRepository.monthId(DateTime(2026, 8)),
        pipelineVersion: 1,
        state: AiAnalysisJobState.pending,
        currentStage: AiAnalysisStage.queued,
        createdAt: DateTime(2026, 8, 5),
        updatedAt: DateTime(2026, 8, 5),
      ));

      final before = await queueRepository.snapshot();
      final repaired = await queueRepository.enqueueMissingPeriodDependencies();
      final after = await queueRepository.snapshot();
      final next = await queueRepository.nextRunnableJob();

      expect(
        before.dependencyReasons[
            PeriodSummaryRepository.monthId(DateTime(2026, 8))],
        contains('等待 2 篇日记整理完成'),
      );
      expect(repaired, 2);
      expect(after.jobs.map((job) => job.id), contains(first.id));
      expect(after.jobs.map((job) => job.id), contains(second.id));
      expect(next?.id, first.id);
    });

    test('period dependency repair preserves matching queued diary jobs',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaryRepository = DiaryRepository();
      const queueRepository = AiAnalysisQueueRepository();
      final entry = _entry(
        id: 'repair-existing-diary-job',
        date: DateTime(2026, 8, 3),
        content: '已有同版本的待整理日记不应被依赖补齐重置。',
      );
      await diaryRepository.saveEntry(entry);
      final existing = AiAnalysisJob(
        id: entry.id,
        entryId: entry.id,
        pipelineVersion: entry.updatedAt.microsecondsSinceEpoch,
        state: AiAnalysisJobState.pending,
        currentStage: AiAnalysisStage.queued,
        createdAt: DateTime(2026, 8, 4),
        updatedAt: DateTime(2026, 8, 4),
        batchId: 'original-batch',
        batchLabel: '原始批次',
      );
      await queueRepository.saveJob(existing);
      await queueRepository.saveJob(AiAnalysisJob(
        id: PeriodSummaryRepository.monthId(DateTime(2026, 8)),
        entryId: PeriodSummaryRepository.monthId(DateTime(2026, 8)),
        type: AiAnalysisJobType.monthSummary,
        targetId: PeriodSummaryRepository.monthId(DateTime(2026, 8)),
        pipelineVersion: 1,
        state: AiAnalysisJobState.pending,
        currentStage: AiAnalysisStage.queued,
        createdAt: DateTime(2026, 8, 5),
        updatedAt: DateTime(2026, 8, 5),
      ));

      final repaired = await queueRepository.enqueueMissingPeriodDependencies();
      final after = await queueRepository.getJob(entry.id);

      expect(repaired, 0);
      expect(after?.state, AiAnalysisJobState.pending);
      expect(after?.batchId, 'original-batch');
      expect(after?.updatedAt, existing.updatedAt);
    });

    test(
        'period dependency repair resets completed diary jobs with missing artifacts',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaryRepository = DiaryRepository();
      const queueRepository = AiAnalysisQueueRepository();
      final entry = _entry(
        id: 'repair-completed-missing-artifacts',
        date: DateTime(2026, 8, 3),
        content: '完成状态但摘要丢失的日记需要重新整理。',
      );
      await diaryRepository.saveEntry(entry);
      await queueRepository.saveJob(AiAnalysisJob(
        id: entry.id,
        entryId: entry.id,
        pipelineVersion: entry.updatedAt.microsecondsSinceEpoch,
        state: AiAnalysisJobState.completed,
        currentStage: AiAnalysisStage.completed,
        createdAt: DateTime(2026, 8, 4),
        updatedAt: DateTime(2026, 8, 4),
      ));
      await queueRepository.saveJob(AiAnalysisJob(
        id: PeriodSummaryRepository.monthId(DateTime(2026, 8)),
        entryId: PeriodSummaryRepository.monthId(DateTime(2026, 8)),
        type: AiAnalysisJobType.monthSummary,
        targetId: PeriodSummaryRepository.monthId(DateTime(2026, 8)),
        pipelineVersion: 1,
        state: AiAnalysisJobState.pending,
        currentStage: AiAnalysisStage.queued,
        createdAt: DateTime(2026, 8, 5),
        updatedAt: DateTime(2026, 8, 5),
      ));

      final repaired = await queueRepository.enqueueMissingPeriodDependencies();
      final after = await queueRepository.getJob(entry.id);

      expect(repaired, 1);
      expect(after?.state, AiAnalysisJobState.pending);
      expect(after?.currentStage, AiAnalysisStage.queued);
    });

    test('period dependency reason exposes failed diary error', () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaryRepository = DiaryRepository();
      const queueRepository = AiAnalysisQueueRepository();
      final entry = _entry(
        id: 'failed-period-dependency-entry',
        date: DateTime(2026, 8, 3),
        content: '这篇日记的 AI 请求超时。',
      );
      await diaryRepository.saveEntry(entry);
      await queueRepository.saveJob(AiAnalysisJob(
        id: entry.id,
        entryId: entry.id,
        pipelineVersion: entry.updatedAt.microsecondsSinceEpoch,
        state: AiAnalysisJobState.failed,
        currentStage: AiAnalysisStage.generatingInsight,
        createdAt: entry.createdAt,
        updatedAt: entry.updatedAt,
        lastError: 'AI 请求超时（75 秒）',
      ));
      await queueRepository.saveJob(AiAnalysisJob(
        id: PeriodSummaryRepository.monthId(DateTime(2026, 8)),
        entryId: PeriodSummaryRepository.monthId(DateTime(2026, 8)),
        type: AiAnalysisJobType.monthSummary,
        targetId: PeriodSummaryRepository.monthId(DateTime(2026, 8)),
        pipelineVersion: 1,
        state: AiAnalysisJobState.pending,
        currentStage: AiAnalysisStage.queued,
        createdAt: entry.createdAt,
        updatedAt: entry.updatedAt,
      ));

      final snapshot = await queueRepository.snapshot();

      expect(
        snapshot.dependencyReasons[
            PeriodSummaryRepository.monthId(DateTime(2026, 8))],
        contains('AI 请求超时（75 秒）'),
      );
    });

    test('completed period jobs do not keep queue dependency blocked',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaryRepository = DiaryRepository();
      const queueRepository = AiAnalysisQueueRepository();
      final entry = _entry(
        id: 'completed-period-stale-entry',
        date: DateTime(2026, 7, 8),
        content: '七月后来新增的日记不应该让已完成月总结卡住队列。',
      );
      await diaryRepository.saveEntry(entry);
      await queueRepository.saveJob(AiAnalysisJob(
        id: PeriodSummaryRepository.monthId(DateTime(2026, 7)),
        entryId: PeriodSummaryRepository.monthId(DateTime(2026, 7)),
        type: AiAnalysisJobType.monthSummary,
        targetId: PeriodSummaryRepository.monthId(DateTime(2026, 7)),
        pipelineVersion: 1,
        state: AiAnalysisJobState.completed,
        currentStage: AiAnalysisStage.completed,
        createdAt: DateTime(2026, 7, 9),
        updatedAt: DateTime(2026, 7, 9),
      ));

      final snapshot = await queueRepository.snapshot();

      expect(snapshot.runnableCount, 0);
      expect(snapshot.dependencyReasons, isEmpty);
      expect(snapshot.hasVisibleWork, isFalse);
    });

    test('runner builds queued user profile jobs', () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const queueRepository = AiAnalysisQueueRepository();
      await queueRepository.enqueueUserProfile();

      await AiAnalysisQueueRunner(
        userProfileService: const _FakeAiUserProfileService(),
      ).processUntilIdle(maxJobs: 1);

      final job = await queueRepository.getJob('user-profile');

      expect(job?.type, AiAnalysisJobType.userProfile);
      expect(job?.state, AiAnalysisJobState.completed, reason: job?.lastError);
      expect(job?.completedStages, contains(AiAnalysisStage.preparing));
      expect(job?.completedStages, contains(AiAnalysisStage.generatingSummary));
      expect(job?.stageLogs.map((log) => log.message), contains('生成用户画像'));
      expect(job?.stageLogs.map((log) => log.message), contains('用户画像已更新'));
    });

    test('runner resumes incomplete jobs without rewriting existing embeddings',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const queueRepository = AiAnalysisQueueRepository();
      const summaryService = EntrySummaryService();
      const embeddingService = EmbeddingService();
      final entry = _entry(
        id: 'resume-entry',
        date: DateTime(2026, 7, 3),
        content: '今天先写工作压力。\n\n---\n\n晚上散步恢复了一点。',
      );
      await diaryRepository.saveEntry(entry);
      final segments = summaryService.buildSegments(entry);
      final summary = summaryService.buildSummary(entry, segments);
      await summaryRepository.saveSegments(entry.id, segments);
      await summaryRepository.saveSummary(summary);
      final oldGeneratedAt = DateTime(2026, 7, 1);
      await _saveTestEmbedding(
        repository: embeddingRepository,
        service: embeddingService,
        entryId: entry.id,
        sourceType: AiEmbeddingSourceType.entry,
        sourceId: entry.id,
        text: _entryEmbeddingTextForTest(entry, summary),
        generatedAt: oldGeneratedAt,
      );
      await _saveTestEmbedding(
        repository: embeddingRepository,
        service: embeddingService,
        entryId: entry.id,
        sourceType: AiEmbeddingSourceType.summary,
        sourceId: entry.id,
        text: _summaryEmbeddingTextForTest(summary),
        generatedAt: oldGeneratedAt,
      );
      for (final segment in segments) {
        await _saveTestEmbedding(
          repository: embeddingRepository,
          service: embeddingService,
          entryId: entry.id,
          sourceType: AiEmbeddingSourceType.segment,
          sourceId: segment.id,
          text: _segmentEmbeddingTextForTest(segment),
          generatedAt: oldGeneratedAt,
        );
      }
      await queueRepository.saveJob(AiAnalysisJob(
        id: entry.id,
        entryId: entry.id,
        pipelineVersion: entry.updatedAt.microsecondsSinceEpoch,
        state: AiAnalysisJobState.incomplete,
        currentStage: AiAnalysisStage.embedding,
        createdAt: oldGeneratedAt,
        updatedAt: oldGeneratedAt,
        completedStages: const [
          AiAnalysisStage.preparing,
          AiAnalysisStage.segmenting,
          AiAnalysisStage.generatingSummary,
        ],
      ));

      await AiAnalysisQueueRunner(
        analysisService: _FakeDiaryAnalysisService(),
      ).processNext();

      final job = await queueRepository.getJob(entry.id);
      final entryEmbedding = await embeddingRepository.getBySource(
        sourceType: AiEmbeddingSourceType.entry,
        sourceId: entry.id,
      );

      expect(job?.state, AiAnalysisJobState.completed, reason: job?.lastError);
      expect(job?.completedStages, contains(AiAnalysisStage.embedding));
      expect(job?.completedStages, contains(AiAnalysisStage.generatingInsight));
      expect(job?.completedStages, contains(AiAnalysisStage.updatingMemory));
      expect(job?.stageLogs.map((log) => log.stage),
          contains(AiAnalysisStage.embedding));
      expect(job?.stageLogs.map((log) => log.stage),
          contains(AiAnalysisStage.updatingMemory));
      expect(job?.stageLogs.map((log) => log.message), contains('更新长期记忆和候选资料'));
      expect(job?.stageLogs.map((log) => log.message), contains('整理完成'));
      expect(job?.stageLogs.map((log) => log.outputSummary).join('\n'),
          contains('segments=2'));
      expect(job?.stageLogs.map((log) => log.outputSummary).join('\n'),
          contains('embeddings=4'));
      expect(job?.stageLogs.map((log) => log.outputSummary).join('\n'),
          contains('facts=1'));
      expect(job?.stageLogs.map((log) => log.outputSummary).join('\n'),
          contains('profileCandidates=1'));
      expect(job?.stageLogs.map((log) => log.outputSummary).join('\n'),
          contains('memoryUpdate=0'));
      expect(job?.stageLogs.map((log) => log.inputSummary).join('\n'),
          contains('summary='));
      expect(job?.summaryId, entry.id);
      expect(job?.segmentIds, segments.map((segment) => segment.id).toList());
      expect(job?.embeddingIds, [
        'entry:${entry.id}',
        'summary:${entry.id}',
        for (final segment in segments) 'segment:${segment.id}',
      ]);
      expect(job?.insightId, entry.id);
      expect(job?.retrievalTraceId, entry.id);
      expect(entryEmbedding?.generatedAt, oldGeneratedAt);
    });

    test('runner completes new diary pipeline with real analysis artifacts',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaryRepository = DiaryRepository();
      const queueRunner = AiAnalysisQueueRunner();
      const queueRepository = AiAnalysisQueueRepository();
      const summaryRepository = EntrySummaryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const insightRepository = InsightRepository();
      const retrievalRepository = AiRetrievalTraceRepository();
      const promptRepository = AiPromptTraceRepository();
      const memoryRepository = MemoryRepository();
      final entry = _entry(
        id: 'mvp-pipeline-entry',
        date: DateTime(2026, 7, 3),
        content: '今天上午做产品设计。\n\n---\n\n晚上散步以后状态轻松了一些。',
      );
      await diaryRepository.saveEntry(entry);
      await queueRunner.enqueue(entry, start: false);

      await AiAnalysisQueueRunner(
        analysisService: DiaryAnalysisService(
          client: _PipelineAiClientService(entry.id),
        ),
      ).processNext();

      final job = await queueRepository.getJob(entry.id);
      final status = await insightRepository.getStatus(entry.id);
      final summary = await summaryRepository.getSummary(entry.id);
      final segments = await summaryRepository.listSegments(entry.id);
      final embeddings = await embeddingRepository.listForEntry(entry.id);
      final insight = await insightRepository.getInsight(entry.id);
      final trace = await retrievalRepository.getTrace(entry.id);
      final promptTrace = await promptRepository.getTrace(entry.id);
      final memories = await memoryRepository.listMemories();
      final memory = memories.where((item) => item.id == entry.id).single;

      expect(job?.state, AiAnalysisJobState.completed, reason: job?.lastError);
      expect(job?.currentStage, AiAnalysisStage.completed);
      expect(
          job?.completedStages,
          containsAll(AiAnalysisStage.values
              .where((stage) => stage != AiAnalysisStage.queued)
              .where((stage) => stage != AiAnalysisStage.completed)));
      expect(job?.summaryId, entry.id);
      expect(job?.segmentIds, segments.map((segment) => segment.id).toList());
      expect(job?.embeddingIds, [
        'entry:${entry.id}',
        'summary:${entry.id}',
        for (final segment in segments) 'segment:${segment.id}',
      ]);
      expect(job?.insightId, entry.id);
      expect(job?.retrievalTraceId, entry.id);
      expect(status?.state, DiaryAnalysisState.completed);
      expect(status?.message, '整理完成');
      expect(summary?.brief, contains('产品设计'));
      expect(segments, hasLength(2));
      expect(embeddings, hasLength(5));
      expect(
        embeddings.map((embedding) => embedding.sourceType),
        containsAll([
          AiEmbeddingSourceType.entry,
          AiEmbeddingSourceType.summary,
          AiEmbeddingSourceType.segment,
          AiEmbeddingSourceType.memory,
        ]),
      );
      expect(trace?.scenario, AiContextScenario.todayInsight.name);
      expect(trace?.contextSummary, contains('sources='));
      expect(promptTrace?.userPrompt, contains('今天日记'));
      expect(promptTrace?.rawResponse, contains('散步后状态更轻松'));
      expect(insight?.reflection, '散步后状态更轻松。');
      expect(insight?.emotion, '轻松');
      expect(insight?.keywords, contains('散步'));
      expect(insight?.facts.single.evidence.single.id, entry.id);
      expect(insight?.suggestions.single.text, contains('散步 10 分钟'));
      expect(insight?.stoneTitle, '散步 10 分钟');
      expect(insight?.memorySummary, '散步后状态更轻松。');
      expect(memory.sourceEntryId, entry.id);
      expect(memory.summary, '散步后状态更轻松。');
    });

    test(
        'runner keeps local artifacts recoverable when insight generation fails',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const queueRepository = AiAnalysisQueueRepository();
      const insightRepository = InsightRepository();
      final entry = _entry(
        id: 'recoverable-stage-error',
        date: DateTime(2026, 7, 3),
        content: '今天先记录工作压力。\n\n---\n\n晚上散步后恢复了一点。',
      );
      await diaryRepository.saveEntry(entry);
      await queueRepository.enqueueEntry(entry);

      await expectLater(
          AiAnalysisQueueRunner(
            analysisService: const _ThrowingDiaryAnalysisService(),
          ).processNext(),
          throwsA(isA<StateError>()));

      final job = await queueRepository.getJob(entry.id);
      final status = await insightRepository.getStatus(entry.id);
      final summary = await summaryRepository.getSummary(entry.id);
      final segments = await summaryRepository.listSegments(entry.id);
      final embeddings = await embeddingRepository.listForEntry(entry.id);

      expect(job?.state, AiAnalysisJobState.failed);
      expect(job?.currentStage, AiAnalysisStage.generatingInsight);
      expect(job?.retryCount, 1);
      expect(job?.lastError, contains('simulated insight failure'));
      expect(job?.completedStages, contains(AiAnalysisStage.embedding));
      expect(job?.summaryId, entry.id);
      expect(job?.segmentIds, segments.map((segment) => segment.id).toList());
      expect(job?.embeddingIds, [
        'entry:${entry.id}',
        'summary:${entry.id}',
        for (final segment in segments) 'segment:${segment.id}',
      ]);
      expect(job?.stageLogs.last.message, '阶段失败');
      expect(job?.stageLogs.last.outputSummary, contains('summaryId='));
      expect(status?.state, DiaryAnalysisState.failed);
      expect(status?.message, contains('simulated insight failure'));
      expect(summary?.brief, contains('工作压力'));
      expect(segments, hasLength(2));
      expect(embeddings, hasLength(4));
    });

    test('runner fails loudly but keeps summaries when embeddings fail',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const queueRepository = AiAnalysisQueueRepository();
      const insightRepository = InsightRepository();
      final entry = _entry(
        id: 'embedding-fallback-entry',
        date: DateTime(2026, 7, 3),
        content: '今天工作压力很大。\n\n---\n\n晚上散步后恢复了一些。',
      );
      await diaryRepository.saveEntry(entry);
      await queueRepository.enqueueEntry(entry);

      await expectLater(
          AiAnalysisQueueRunner(
            analysisService: const _FakeDiaryAnalysisService(),
            embeddingService: const _ThrowingEmbeddingService(),
          ).processNext(),
          throwsA(isA<StateError>()));

      final job = await queueRepository.getJob(entry.id);
      final status = await insightRepository.getStatus(entry.id);
      final summary = await summaryRepository.getSummary(entry.id);
      final segments = await summaryRepository.listSegments(entry.id);
      final embeddings = await embeddingRepository.listForEntry(entry.id);

      expect(job?.state, AiAnalysisJobState.failed);
      expect(job?.completedStages, isNot(contains(AiAnalysisStage.embedding)));
      expect(job?.embeddingIds, isEmpty);
      expect(job?.lastError, contains('向量生成失败'));
      expect(
          job?.stageLogs.map((log) => log.message), contains('向量生成失败，保留结构化摘要'));
      expect(job?.stageLogs.map((log) => log.outputSummary).join('\n'),
          contains('embeddingSkipped=true'));
      expect(status?.state, DiaryAnalysisState.failed);
      expect(summary?.brief, contains('工作压力'));
      expect(segments, hasLength(2));
      expect(embeddings, isEmpty);
    });

    test('runner uses body preview fallback when summary generation fails',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const queueRepository = AiAnalysisQueueRepository();
      final entry = _entry(
        id: 'summary-fallback-entry',
        date: DateTime(2026, 7, 3),
        content: '今天记录了一次重要对话，后来又去散步恢复状态。',
      );
      await diaryRepository.saveEntry(entry);
      await queueRepository.enqueueEntry(entry);

      await AiAnalysisQueueRunner(
        analysisService: const _FakeDiaryAnalysisService(),
        summaryService: const _ThrowingSummaryService(),
      ).processNext();

      final job = await queueRepository.getJob(entry.id);
      final summary = await summaryRepository.getSummary(entry.id);
      final segments = await summaryRepository.listSegments(entry.id);
      final embeddings = await embeddingRepository.listForEntry(entry.id);

      expect(job?.state, AiAnalysisJobState.completed, reason: job?.lastError);
      expect(job?.stageLogs.map((log) => log.message),
          contains('日记片段拆分失败，使用全文片段'));
      expect(
          job?.stageLogs.map((log) => log.message), contains('摘要生成失败，使用正文预览'));
      expect(summary?.generator, 'fallback-local-v1');
      expect(summary?.brief, contains('重要对话'));
      expect(segments.single.boundary, DiarySegmentBoundary.wholeEntry);
      expect(embeddings, hasLength(3));
      expect(job?.embeddingIds, [
        'entry:${entry.id}',
        'summary:${entry.id}',
        'segment:${entry.id}#s1',
      ]);
    });

    test('runner rebuilds stale summary and segments after entry edits',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      const queueRepository = AiAnalysisQueueRepository();
      const summaryService = EntrySummaryService();
      final oldEntry = _entry(
        id: 'edited-entry',
        date: DateTime(2026, 7, 3, 20),
        content: '旧内容：今天只写了工作压力。',
      );
      final newEntry = _entry(
        id: oldEntry.id,
        date: DateTime(2026, 7, 3, 21),
        content: '新内容：晚上散步以后状态恢复。',
      );
      await diaryRepository.saveEntry(oldEntry);
      final oldSegments = summaryService.buildSegments(oldEntry);
      final oldSummary = summaryService.buildSummary(oldEntry, oldSegments);
      await summaryRepository.saveSegments(oldEntry.id, oldSegments);
      await summaryRepository.saveSummary(oldSummary);
      await diaryRepository.saveEntry(newEntry);
      await queueRepository.enqueueEntry(newEntry);

      await AiAnalysisQueueRunner(
        analysisService: _FakeDiaryAnalysisService(),
      ).processNext();

      final rebuiltSummary = await summaryRepository.getSummary(newEntry.id);
      final rebuiltSegments = await summaryRepository.listSegments(newEntry.id);
      final job = await queueRepository.getJob(newEntry.id);

      expect(rebuiltSummary?.entryUpdatedAt, newEntry.updatedAt);
      expect(rebuiltSummary?.brief, contains('晚上散步'));
      expect(rebuiltSegments.single.text, contains('晚上散步'));
      expect(job?.stageLogs.map((log) => log.message),
          containsAll(['日记已更新，重建日记片段', '日记已更新，重建摘要包']));
      expect(job?.stageLogs.map((log) => log.outputSummary).join('\n'),
          contains('importance='));
    });

    test('runner rebuilds embeddings when stored hashes are stale', () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const queueRepository = AiAnalysisQueueRepository();
      const summaryService = EntrySummaryService();
      const embeddingService = EmbeddingService();
      final entry = _entry(
        id: 'stale-embedding-entry',
        date: DateTime(2026, 7, 3),
        content: '晚上散步以后状态恢复。',
      );
      await diaryRepository.saveEntry(entry);
      final segments = summaryService.buildSegments(entry);
      final summary = summaryService.buildSummary(entry, segments);
      await summaryRepository.saveSegments(entry.id, segments);
      await summaryRepository.saveSummary(summary);
      final oldGeneratedAt = DateTime(2026, 7, 1);
      await _saveTestEmbedding(
        repository: embeddingRepository,
        service: embeddingService,
        entryId: entry.id,
        sourceType: AiEmbeddingSourceType.entry,
        sourceId: entry.id,
        text: '旧 entry embedding',
        generatedAt: oldGeneratedAt,
      );
      await _saveTestEmbedding(
        repository: embeddingRepository,
        service: embeddingService,
        entryId: entry.id,
        sourceType: AiEmbeddingSourceType.summary,
        sourceId: entry.id,
        text: '旧 summary embedding',
        generatedAt: oldGeneratedAt,
      );
      final oldSummaryEmbedding = await embeddingRepository.getBySource(
        sourceType: AiEmbeddingSourceType.summary,
        sourceId: entry.id,
      );
      for (final segment in segments) {
        await _saveTestEmbedding(
          repository: embeddingRepository,
          service: embeddingService,
          entryId: entry.id,
          sourceType: AiEmbeddingSourceType.segment,
          sourceId: segment.id,
          text: '旧 segment embedding',
          generatedAt: oldGeneratedAt,
        );
      }
      await queueRepository.enqueueEntry(entry);

      await AiAnalysisQueueRunner(
        analysisService: _FakeDiaryAnalysisService(),
      ).processNext();

      final summaryEmbedding = await embeddingRepository.getBySource(
        sourceType: AiEmbeddingSourceType.summary,
        sourceId: entry.id,
      );
      final job = await queueRepository.getJob(entry.id);

      expect(summaryEmbedding?.textHash, isNot(oldSummaryEmbedding?.textHash));
      expect(summaryEmbedding?.generatedAt, isNot(oldGeneratedAt));
      expect(job?.stageLogs.map((log) => log.message), contains('生成多级向量'));
      expect(job?.stageLogs.map((log) => log.outputSummary).join('\n'),
          contains('model=local-hashing-embedding/v1/128d'));
    });

    test('backfill enqueues entries with missing AI artifacts only', () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const queueRepository = AiAnalysisQueueRepository();
      const insightRepository = InsightRepository();
      const summaryService = EntrySummaryService();
      const embeddingService = EmbeddingService();
      final date = DateTime(2026, 7, 3);
      final missing = _entry(
        id: 'missing-ai',
        date: date,
        content: '这篇旧日记还没有 AI 资料。',
      );
      final complete = _entry(
        id: 'complete-ai',
        date: date,
        content: '这篇日记已经整理完成。',
      );
      final queued = _entry(
        id: 'already-queued',
        date: date,
        content: '这篇日记已经在队列里。',
      );
      for (final entry in [missing, complete, queued]) {
        await diaryRepository.saveEntry(entry);
      }
      final segments = summaryService.buildSegments(complete);
      final summary = summaryService.buildSummary(complete, segments);
      await summaryRepository.saveSegments(complete.id, segments);
      await summaryRepository.saveSummary(summary);
      await _saveTestEmbedding(
        repository: embeddingRepository,
        service: embeddingService,
        entryId: complete.id,
        sourceType: AiEmbeddingSourceType.entry,
        sourceId: complete.id,
        text: _entryEmbeddingTextForTest(complete, summary),
        generatedAt: date,
      );
      await _saveTestEmbedding(
        repository: embeddingRepository,
        service: embeddingService,
        entryId: complete.id,
        sourceType: AiEmbeddingSourceType.summary,
        sourceId: complete.id,
        text: _summaryEmbeddingTextForTest(summary),
        generatedAt: date,
      );
      for (final segment in segments) {
        await _saveTestEmbedding(
          repository: embeddingRepository,
          service: embeddingService,
          entryId: complete.id,
          sourceType: AiEmbeddingSourceType.segment,
          sourceId: segment.id,
          text: _segmentEmbeddingTextForTest(segment),
          generatedAt: date,
        );
      }
      await insightRepository.saveInsight(_insight(
        entryId: complete.id,
        date: complete.date,
      ));
      await queueRepository.saveJob(AiAnalysisJob(
        id: complete.id,
        entryId: complete.id,
        pipelineVersion: complete.updatedAt.microsecondsSinceEpoch,
        state: AiAnalysisJobState.completed,
        currentStage: AiAnalysisStage.completed,
        createdAt: date,
        updatedAt: date,
      ));
      await queueRepository.enqueueEntry(queued);

      final count = await const AiAnalysisQueueRunner().enqueueBackfill();
      final jobs = await queueRepository.listJobs();

      expect(count, 1);
      final backfillJob = jobs.where((job) => job.id == 'missing-ai').single;
      expect(backfillJob.state, AiAnalysisJobState.pending);
      expect(backfillJob.batchId, startsWith('backfill:'));
      expect(backfillJob.batchLabel, startsWith('补建缺失资料 '));
      expect(jobs.where((job) => job.id == 'already-queued'), hasLength(1));
      expect(jobs.where((job) => job.id == 'complete-ai').single.state,
          AiAnalysisJobState.completed);
    });

    test('developer rebuild clears generated artifacts before enqueue',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const insightRepository = InsightRepository();
      const promptRepository = AiPromptTraceRepository();
      const retrievalRepository = AiRetrievalTraceRepository();
      const queueRunner = AiAnalysisQueueRunner();
      final date = DateTime(2026, 7, 3);
      final entry = _entry(
        id: 'rebuild-entry',
        date: date,
        content: '今天散步以后状态恢复。',
      );
      await diaryRepository.saveEntry(entry);
      final segments = const EntrySummaryService().buildSegments(entry);
      final summary = const EntrySummaryService().buildSummary(entry, segments);
      await summaryRepository.saveSummary(summary);
      await summaryRepository.saveSegments(entry.id, segments);
      await _saveTestEmbedding(
        repository: embeddingRepository,
        service: const EmbeddingService(),
        entryId: entry.id,
        sourceType: AiEmbeddingSourceType.summary,
        sourceId: entry.id,
        text: summary.brief,
        generatedAt: date,
      );
      await insightRepository.saveInsight(_insight(
        entryId: entry.id,
        date: date,
      ));
      await promptRepository.saveTrace(AiPromptTrace(
        id: entry.id,
        scenario: 'todayInsight',
        createdAt: date,
        contextSummary: 'sources=1',
        systemPromptPreview: 'system',
        userPromptPreview: 'user',
        systemPromptLength: 6,
        userPromptLength: 4,
      ));
      await retrievalRepository.saveTrace(AiRetrievalTrace(
        entryId: entry.id,
        generatedAt: date,
        items: const [],
      ));

      await insightRepository.deleteForEntry(entry.id);
      await embeddingRepository.deleteForEntry(entry.id);
      await summaryRepository.deleteForEntry(entry.id);
      await promptRepository.deleteTrace(entry.id);
      await retrievalRepository.deleteForEntry(entry.id);
      await queueRunner.enqueue(entry, start: false);

      expect(await insightRepository.getInsight(entry.id), isNull);
      expect(await summaryRepository.getSummary(entry.id), isNull);
      expect(await embeddingRepository.listForEntry(entry.id), isEmpty);
      expect(await promptRepository.getTrace(entry.id), isNull);
      expect(await retrievalRepository.getTrace(entry.id), isNull);
      expect((await const AiAnalysisQueueRepository().getJob(entry.id))?.state,
          AiAnalysisJobState.pending);
    });

    test('manual analysis rerun replaces stale insight output', () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaryRepository = DiaryRepository();
      const insightRepository = InsightRepository();
      const queueRepository = AiAnalysisQueueRepository();
      final date = DateTime(2026, 7, 3);
      final entry = _entry(
        id: 'manual-rerun-entry',
        date: date,
        content: '今天重新分析这篇日记。',
      );
      await diaryRepository.saveEntry(entry);
      await insightRepository.saveInsight(DiaryInsight(
        entryId: entry.id,
        entryDate: date,
        generatedAt: date,
        reflection: '旧洞察',
        relatedMemories: const [],
        emotion: '',
        keywords: const [],
        people: const [],
        stoneTitle: '',
        stoneDescription: '',
        memorySummary: '',
        memoryTags: const [],
      ));
      await queueRepository.enqueueEntry(entry);

      await AiAnalysisQueueRunner(
        analysisService: const _FakeDiaryAnalysisService(),
      ).processNext();

      final insight = await insightRepository.getInsight(entry.id);
      final job = await queueRepository.getJob(entry.id);

      expect(insight?.reflection, '本地测试洞察');
      expect(job?.state, AiAnalysisJobState.completed, reason: job?.lastError);
    });

    test('runner refreshes an outdated job before processing it', () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaryRepository = DiaryRepository();
      const queueRepository = AiAnalysisQueueRepository();
      final date = DateTime(2026, 7, 3);
      final oldEntry = _entry(
        id: 'outdated-queued-entry',
        date: date,
        content: '旧版本日记。',
      );
      await diaryRepository.saveEntry(oldEntry);
      await queueRepository.enqueueEntry(oldEntry);
      final updatedEntry = DiaryEntry(
        id: oldEntry.id,
        date: oldEntry.date,
        createdAt: oldEntry.createdAt,
        content: '更新后的日记内容。',
        location: oldEntry.location,
        weather: oldEntry.weather,
        temperature: oldEntry.temperature,
        updatedAt: date.add(const Duration(minutes: 1)),
      );
      await diaryRepository.saveEntry(updatedEntry);

      await AiAnalysisQueueRunner(
        analysisService: const _FakeDiaryAnalysisService(),
      ).processNext();

      final job = await queueRepository.getJob(updatedEntry.id);
      expect(
          job?.pipelineVersion, updatedEntry.updatedAt.microsecondsSinceEpoch);
      expect(job?.state, AiAnalysisJobState.completed, reason: job?.lastError);
    });

    test('pauses the queue when custom AI is unavailable', () async {
      SharedPreferences.setMockInitialValues({'ai.useOfficial': false});
      const diaryRepository = DiaryRepository();
      const queueRunner = AiAnalysisQueueRunner();
      const queueRepository = AiAnalysisQueueRepository();
      const summaryRepository = EntrySummaryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const insightRepository = InsightRepository();
      final entry = _entry(
        id: 'no-ai-entry',
        date: DateTime(2026, 7, 3),
        content: '今天写了一篇没有配置 AI 时的日记。',
      );
      await diaryRepository.saveEntry(entry);
      await queueRunner.enqueue(entry, start: false);

      await queueRunner.processUntilIdle(maxJobs: 3);

      final job = await queueRepository.getJob(entry.id);
      final status = await insightRepository.getStatus(entry.id);
      final summary = await summaryRepository.getSummary(entry.id);
      final embeddings = await embeddingRepository.listForEntry(entry.id);

      expect(job?.state, AiAnalysisJobState.failed);
      expect(job?.currentStage, AiAnalysisStage.queued);
      expect(job?.retryCount, 1);
      expect(job?.lastError, contains('AI 配置错误：'));
      expect(status?.state, DiaryAnalysisState.failed);
      expect(status?.message, contains('AI 配置错误：'));
      expect(await queueRepository.isPaused(), isTrue);
      expect(summary, isNull);
      expect(embeddings, isEmpty);
    });

    test('a diary response format failure leaves the next diary runnable',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaries = DiaryRepository();
      const queue = AiAnalysisQueueRepository();
      final first = _entry(
        id: 'malformed-response-first',
        date: DateTime(2026, 7, 3),
        content: '第一篇模拟日记。',
      );
      final second = _entry(
        id: 'malformed-response-second',
        date: DateTime(2026, 7, 4),
        content: '第二篇模拟日记。',
      );
      final runner = AiAnalysisQueueRunner(
        analysisService: DiaryAnalysisService(
            client: _AgentClient([
          {
            'day_summary': {
              'title': '把经过留在纸上',
              'analysis': '你在纸上留了一段能确认的经过。',
              'tension':'经过有了依据，其他细节还空着。',
              'anchor': '散步经过东门',
              'hypothesis_key': 'check_what_happened',
              'verdict_question': '你是想给当时的经过留个依据吗？',
            },
          },
          {'reflection': '这是第二篇的分析。'},
        ])),
      );
      for (final entry in [first, second]) {
        await diaries.saveEntry(entry);
        await runner.enqueue(entry, start: false);
      }

      await runner.processUntilIdle(maxJobs: 2);

      final failed = await queue.getJob(first.id);
      final completed = await queue.getJob(second.id);
      expect(failed?.state, AiAnalysisJobState.failed);
      expect(failed?.lastError, contains('都无法在日记中核对'));
      final status = await const InsightRepository().getStatus(first.id);
      expect(status?.state, DiaryAnalysisState.failed);
      expect(status?.message, failed?.lastError);
      expect(failed?.nextRetryAt, isNull);
      expect(completed?.state, AiAnalysisJobState.completed);
      expect(await queue.isPaused(), isFalse);
    });

    test('fails and pauses when a queue task does not return', () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaryRepository = DiaryRepository();
      const queueRepository = AiAnalysisQueueRepository();
      final entry = _entry(
        id: 'hanging-insight-entry',
        date: DateTime(2026, 7, 3),
        content: '测试不会返回的分析阶段。',
      );
      await diaryRepository.saveEntry(entry);
      await queueRepository.enqueueEntry(entry);

      await expectLater(
        AiAnalysisQueueRunner(
          analysisService: const _HangingDiaryAnalysisService(),
          insightStageTimeout: const Duration(seconds: 1),
          jobExecutionTimeout: const Duration(milliseconds: 10),
        ).processUntilIdle(),
        throwsA(isA<StateError>()),
      );

      final job = await queueRepository.getJob(entry.id);
      expect(job?.state, AiAnalysisJobState.failed);
      expect(job?.lastError, contains('队列任务超时'));
      expect(await queueRepository.isPaused(), isTrue);
    });

    test('parallel queue waits for scoped diary and month dependencies',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const queue = AiAnalysisQueueRepository();
      const diaries = DiaryRepository();
      const summaries = EntrySummaryRepository();
      const periods = PeriodSummaryRepository();
      await queue.setConcurrencyLimit(6);
      final entries = [
        _entry(
            id: 'concurrent-july-1', date: DateTime(2026, 7, 1), content: '散步'),
        _entry(
            id: 'concurrent-july-2', date: DateTime(2026, 7, 2), content: '阅读'),
        _entry(
            id: 'concurrent-august',
            date: DateTime(2026, 8, 1),
            content: '看电影'),
      ];
      for (final entry in entries.reversed) {
        await diaries.saveEntry(entry);
        await queue.enqueueEntry(entry);
        await summaries.saveSummary(_summaryForTest(
            entry: entry, brief: entry.content, importance: 0.6));
      }
      final july = await queue.enqueueMonthSummary(DateTime(2026, 7));
      final august = await queue.enqueueMonthSummary(DateTime(2026, 8));
      final year = await queue.enqueueYearSummary(2026);
      final analysis = _ConcurrentDiaryAnalysisService(1);
      final drain = AiAnalysisQueueRunner(
        analysisService: analysis,
        periodSummaryService:
            PeriodSummaryService(client: _PeriodSummaryAiClientService()),
      ).processUntilIdle();
      try {
        await analysis.allStarted.future.timeout(const Duration(seconds: 5));
        var snapshot = await queue.snapshot();
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (
            snapshot.jobs.where((job) => job.isWaitingForDiaryContext).length <
                    2 &&
                DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          snapshot = await queue.snapshot();
        }
        expect(snapshot.runningJobs.map((job) => job.id).toSet(),
            {entries.first.id});
        expect(
            snapshot.jobs.where((job) => job.isWaitingForDiaryContext).length,
            2);
        expect(analysis.started, 1);
        expect(snapshot.dependencyReasons[july.id], contains('等待 2 篇日记'));
        expect(snapshot.dependencyReasons[august.id], contains('等待 1 篇日记'));
        expect(snapshot.dependencyReasons[year.id], contains('等待 2 个月度总结'));
      } finally {
        analysis.release.complete();
        await drain;
      }
      expect(analysis.entryIds, entries.map((entry) => entry.id));
      for (final job in [july, august, year]) {
        expect(
            (await queue.getJob(job.id))?.state, AiAnalysisJobState.completed);
        expect(await periods.getSummary(job.id), isNotNull);
      }
    });

    test(
        'raising the limit prepares more diaries without skipping context order',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const queue = AiAnalysisQueueRepository();
      await queue.setConcurrencyLimit(2);
      for (var i = 0; i < 3; i++) {
        final entry = _entry(
          id: 'concurrency-limit-$i',
          date: DateTime(2026, 9, i + 1),
          content: '并发整理测试',
        );
        await const DiaryRepository().saveEntry(entry);
        await queue.enqueueEntry(entry);
      }
      final analysis = _ConcurrentDiaryAnalysisService(1);
      final drain =
          AiAnalysisQueueRunner(analysisService: analysis).processUntilIdle();
      try {
        await analysis.allStarted.future.timeout(const Duration(seconds: 5));
        await queue.setConcurrencyLimit(3);
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while ((await queue.listJobs())
                    .where((job) => job.isWaitingForDiaryContext)
                    .length <
                2 &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(
            (await queue.listJobs())
                .where((job) => job.isWaitingForDiaryContext),
            hasLength(2));
        expect(analysis.started, 1);
      } finally {
        analysis.release.complete();
        await drain;
      }
      expect(analysis.started, 3);
    });

    test(
        'manual retry runs a deferred diary immediately with its current budget',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const queue = AiAnalysisQueueRepository();
      final entry = _entry(id: 'manual-accelerated-retry');
      await const DiaryRepository().saveEntry(entry);
      final job = await queue.enqueueEmbeddingRebuildEntry(entry);
      await queue.saveJob(job.copyWith(
        state: AiAnalysisJobState.incomplete,
        retryCount: 3,
        idempotencyGeneration: 12,
        nextRetryAt: DateTime.now().add(const Duration(hours: 1)),
      ));
      const runner = AiAnalysisQueueRunner();
      await runner.processUntilIdle();
      expect((await queue.getJob(job.id))?.nextRetryAt, isNotNull);
      expect(await queue.retryFailedJobs(), 1);
      final ready = await queue.getJob(job.id);
      expect(ready?.nextRetryAt, isNull);
      expect(ready?.retryCount, 3);
      expect(ready?.idempotencyGeneration, 12);
      await runner.processUntilIdle().timeout(const Duration(seconds: 5));
      expect((await queue.getJob(job.id))?.state, AiAnalysisJobState.completed);
    });

    test('single-step processing wakes up and retries a deferred diary',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaryRepository = DiaryRepository();
      const queueRepository = AiAnalysisQueueRepository();
      final entry = _entry(
        id: 'scheduled-ai-retry',
        date: DateTime(2026, 7, 3),
        content: '稍后重试一次。',
      );
      await diaryRepository.saveEntry(entry);
      await queueRepository.enqueueEntry(entry);
      final analysis = _FailOnceDiaryAnalysisService();
      final runner = AiAnalysisQueueRunner(analysisService: analysis);
      addTearDown(() async {
        await queueRepository.setPaused(true);
        await runner.processNext();
      });

      await runner.processNext();
      final deferred = await queueRepository.getJob(entry.id);
      expect(deferred?.state, AiAnalysisJobState.incomplete);
      expect(deferred?.nextRetryAt, isNotNull);
      expect(deferred?.retryCount, 1);

      await analysis.retried.future.timeout(const Duration(seconds: 5));
      await AiAnalysisQueueRunner.waitUntilIdle();
      final completed = await queueRepository.getJob(entry.id);
      expect(completed?.state, AiAnalysisJobState.completed);
      expect(completed?.nextRetryAt, isNull);
      expect(analysis.generations, [0, 0]);
    });

    test(
        'embedding HTTP 429 waits then resumes without rebuilding saved vectors',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const queue = AiAnalysisQueueRepository();
      final entry = _entry(id: 'embedding-429');
      await const DiaryRepository().saveEntry(entry);
      final job = await queue.enqueueEmbeddingRebuildEntry(entry);
      final embedding = _RateLimitedEmbeddingService();
      final runner = AiAnalysisQueueRunner(embeddingService: embedding);
      addTearDown(() => queue.setPaused(true));

      await runner.processNext();
      final waiting = await queue.getJob(job.id);
      expect(waiting?.retryCount, 1);
      expect(waiting?.lastError, contains('429'));
      expect(waiting?.nextRetryAt, isNotNull);
      expect(waiting?.state, AiAnalysisJobState.incomplete);
      expect(await queue.isPaused(), isFalse);
      final partial =
          (await const AiEmbeddingRepository().listForEntry(entry.id)).single;

      await embedding.retried.future.timeout(const Duration(seconds: 5));
      await AiAnalysisQueueRunner.waitUntilIdle();
      expect((await queue.getJob(job.id))?.state, AiAnalysisJobState.completed);
      final saved = await const AiEmbeddingRepository().listForEntry(entry.id);
      expect(saved.firstWhere((item) => item.id == partial.id).generatedAt,
          partial.generatedAt);
      expect(embedding.calls, hasLength(saved.length + 1));
    });

    test('provider balance failure pauses one worker and preserves other work',
        () async {
      for (final concurrency in [2, 1]) {
        SharedPreferences.setMockInitialValues(_localAiConfig);
        const queue = AiAnalysisQueueRepository();
        await queue.setConcurrencyLimit(concurrency);
        final entries = [
          _entry(id: 'balance-failed', date: DateTime(2026, 7, 1)),
          _entry(id: 'balance-other', date: DateTime(2026, 8, 1)),
        ];
        await const DiaryRepository().saveImportedEntries(entries);
        for (final entry in entries) {
          await queue.enqueueEntry(entry);
        }
        final analysis = _BalanceOnceDiaryAnalysis();
        final runner = AiAnalysisQueueRunner(analysisService: analysis);
        await runner.processUntilIdle();

        final failed = (await queue.getJob(entries.first.id))!;
        expect(failed.state, AiAnalysisJobState.failed);
        expect(failed.retryCount, 0);
        expect(failed.nextRetryAt, isNull);
        expect(failed.lastError, contains('余额不足'));
        expect(await queue.isPaused(), concurrency == 1);
        expect(
            (await queue.getJob(entries.last.id))?.state ==
                AiAnalysisJobState.completed,
            concurrency == 2);
        expect(
            analysis.calls.where((id) => id == entries.first.id), hasLength(1));
        if (concurrency == 2) {
          expect(analysis.pausedCounts, [0, 1]);
        } else {
          expect(failed.summaryId, entries.first.id);
          expect(await queue.retryFailedJobs(), 1);
          await runner.prepareToContinue();
          await runner.processUntilIdle();
          expect((await queue.getJob(entries.first.id))?.state,
              AiAnalysisJobState.completed);
          expect((await queue.getJob(entries.last.id))?.state,
              AiAnalysisJobState.completed);
        }
      }
    });

    test('runner backs off, then retries hourly and preserves local artifacts',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaryRepository = DiaryRepository();
      const queueRepository = AiAnalysisQueueRepository();
      const insightRepository = InsightRepository();
      final entry = _entry(
        id: 'retryable-ai-error',
        date: DateTime(2026, 7, 3),
        content: '今天写了一篇会遇到模型请求错误的日记。',
      );
      await diaryRepository.saveEntry(entry);
      await queueRepository.enqueueEntry(entry);
      final runner = AiAnalysisQueueRunner(
        analysisService: const _RetryableAiErrorAnalysisService(),
      );

      addTearDown(() async {
        await queueRepository.setPaused(true);
        await runner.processNext();
      });
      const expected = [1, 5, 30, 180, 900, 3600, 3600];
      for (var index = 0; index < expected.length; index++) {
        await runner.processUntilIdle();
        final attempt = (await queueRepository.getJob(entry.id))!;
        expect(attempt.state, AiAnalysisJobState.incomplete);
        expect(attempt.retryCount, index + 1);
        expect(attempt.nextRetryAt!.difference(attempt.updatedAt),
            Duration(seconds: expected[index]));
        if (index < expected.length - 1) {
          // Run the next scheduled attempt without waiting through the interval.
          await queueRepository.saveJob(attempt.copyWith(
            nextRetryAt: DateTime.now().subtract(const Duration(seconds: 1)),
          ));
        }
      }
      final job = await queueRepository.getJob(entry.id);
      final status = await insightRepository.getStatus(entry.id);

      expect(job?.nextRetryAt, isNotNull);
      expect(await queueRepository.isPaused(), isFalse);
      expect(job?.currentStage, AiAnalysisStage.generatingInsight);
      expect(job?.lastError, contains('AI 请求失败'));
      expect(job?.summaryId, entry.id);
      expect(job?.segmentIds, isNotEmpty);
      expect(job?.stageLogs.last.message, contains('自动重试'));
      expect(status?.state, DiaryAnalysisState.incomplete);
      expect(status?.message, contains('自动重试'));
    });
  });

  group('StoneTaskRepository', () {
    test('saves tasks and toggles completion', () async {
      SharedPreferences.setMockInitialValues({});
      const repository = StoneTaskRepository();
      final date = DateTime(2026, 7, 3);
      await repository.saveTask(StoneTask(
        id: 'stone:entry',
        sourceEntryId: 'entry',
        title: '散步 10 分钟',
        description: '晚饭后即可。',
        createdAt: date,
        updatedAt: date,
      ));

      await repository.addCheckIn('stone:entry', note: '晚饭后散步了 8 分钟');
      await repository.setCompleted('stone:entry', true);
      final completed = await repository.getTask('stone:entry');
      await repository.setCompleted('stone:entry', false);
      final active = await repository.getTask('stone:entry');

      expect(completed?.status, StoneTaskStatus.completed);
      expect(completed?.completedAt, isNotNull);
      expect(completed?.checkIns.single.note, '晚饭后散步了 8 分钟');
      expect(active?.status, StoneTaskStatus.active);
      expect(active?.completedAt, isNull);
      expect(active?.copyWith(dueDate: date).dueDate, date);
      expect(
          active?.copyWith(dueDate: date).copyWith(clearDueDate: true).dueDate,
          isNull);
      expect((await repository.listTasks()).single.title, '散步 10 分钟');
    });

    test('ignores invalid task storage values and repairs index', () async {
      final date = DateTime(2026, 7, 3);
      final valid = StoneTask(
        id: 'stone:valid',
        sourceEntryId: 'entry',
        title: '散步 10 分钟',
        description: '晚饭后即可。',
        createdAt: date,
        updatedAt: date,
      );
      SharedPreferences.setMockInitialValues({
        'stone.tasks.index': <Object?>[
          'stone:valid',
          'broken',
          12,
          'array',
          'list',
        ],
        'stone.tasks.stone:valid': jsonEncode(valid.toJson()),
        'stone.tasks.broken': '{broken',
        'stone.tasks.array': '[]',
        'stone.tasks.list': <String>['bad'],
      });
      const repository = StoneTaskRepository();

      final tasks = await repository.listTasks();
      final prefs = await SharedPreferences.getInstance();

      expect(tasks.map((item) => item.id), ['stone:valid']);
      expect(await repository.getTask('broken'), isNull);
      expect(await repository.getTask('array'), isNull);
      expect(await repository.getTask('list'), isNull);
      expect(prefs.getStringList('stone.tasks.index'), ['stone:valid']);
      expect(prefs.get('stone.tasks.broken'), isNull);
      expect(prefs.get('stone.tasks.array'), isNull);
      expect(prefs.get('stone.tasks.list'), ['bad']);
    });

    test('save recovers when task index has a wrong type', () async {
      SharedPreferences.setMockInitialValues({
        'stone.tasks.index': 'legacy-bad-index',
      });
      const repository = StoneTaskRepository();
      final date = DateTime(2026, 7, 3);

      await repository.saveTask(StoneTask(
        id: 'stone:saved',
        sourceEntryId: 'entry',
        title: '散步 10 分钟',
        description: '晚饭后即可。',
        createdAt: date,
        updatedAt: date,
      ));
      final prefs = await SharedPreferences.getInstance();

      expect(prefs.getStringList('stone.tasks.index'), ['stone:saved']);
      expect((await repository.listTasks()).single.id, 'stone:saved');
    });

    test('removes deleted diary source ids without deleting tasks', () async {
      SharedPreferences.setMockInitialValues({});
      const repository = StoneTaskRepository();
      final date = DateTime(2026, 7, 3);
      await repository.saveTask(StoneTask(
        id: 'stone:source-cleanup',
        sourceEntryId: 'deleted-entry',
        title: '晚饭后散步',
        description: '走一小圈。',
        createdAt: date,
        updatedAt: date,
        checkIns: [
          StoneTaskCheckIn(
            id: 'checkin:deleted',
            createdAt: date,
            note: '从被删日记来的进展',
            sourceEntryId: 'deleted-entry',
          ),
          StoneTaskCheckIn(
            id: 'checkin:kept',
            createdAt: date,
            note: '另一天的进展',
            sourceEntryId: 'kept-entry',
          ),
        ],
      ));

      await repository.deleteForSourceEntry('deleted-entry');
      final task = await repository.getTask('stone:source-cleanup');

      expect(task, isNotNull);
      expect(task?.sourceEntryId, isEmpty);
      expect(task?.checkIns.map((item) => item.id), [
        'checkin:deleted',
        'checkin:kept',
      ]);
      expect(task?.checkIns.first.sourceEntryId, isNull);
      expect(task?.checkIns.last.sourceEntryId, 'kept-entry');
    });
  });

  group('CalendarMemoryRepository', () {
    test('saves custom solar anniversaries', () async {
      SharedPreferences.setMockInitialValues({});
      const repository = CalendarMemoryRepository();
      final date = DateTime(2026, 7, 3);

      await repository.saveMemory(CalendarMemory(
        id: 'anniversary',
        title: '外婆生日',
        month: 7,
        day: 3,
        createdAt: date,
        updatedAt: date,
        note: '重要家庭纪念日',
      ));

      final memories = await repository.listMemories();

      expect(memories.single.title, '外婆生日');
      expect(memories.single.month, 7);
      expect(memories.single.day, 3);
      expect(memories.single.enabled, isTrue);
    });

    test('ignores invalid calendar memories and repairs index', () async {
      final date = DateTime(2026, 7, 3);
      final valid = CalendarMemory(
        id: 'anniversary',
        title: '外婆生日',
        month: 7,
        day: 3,
        createdAt: date,
        updatedAt: date,
      );
      SharedPreferences.setMockInitialValues({
        'calendar.memories.index': <Object?>[
          'anniversary',
          'broken',
          null,
          'array',
          'list',
        ],
        'calendar.memories.anniversary': jsonEncode(valid.toJson()),
        'calendar.memories.broken': '{broken',
        'calendar.memories.array': '[]',
        'calendar.memories.list': <String>['bad'],
      });
      const repository = CalendarMemoryRepository();

      final memories = await repository.listMemories();
      final prefs = await SharedPreferences.getInstance();

      expect(memories.map((item) => item.id), ['anniversary']);
      expect(prefs.getStringList('calendar.memories.index'), ['anniversary']);
      expect(prefs.get('calendar.memories.broken'), isNull);
      expect(prefs.get('calendar.memories.array'), isNull);
      expect(prefs.get('calendar.memories.list'), ['bad']);
    });

    test('keeps malformed calendar memory fields with safe defaults', () async {
      SharedPreferences.setMockInitialValues({
        'calendar.memories.index': <String>['legacy'],
        'calendar.memories.legacy': jsonEncode({
          'id': 42,
          'title': 99,
          'month': '13',
          'day': '32',
          'createdAt': <String>['bad'],
          'updatedAt': null,
          'type': <String>['bad'],
          'note': 88,
          'enabled': 'yes',
        }),
      });
      const repository = CalendarMemoryRepository();

      final memory = (await repository.listMemories()).single;

      expect(memory.id, '42');
      expect(memory.title, '99');
      expect(memory.month, 12);
      expect(memory.day, 31);
      expect(memory.type, CalendarMemoryType.solar);
      expect(memory.note, '88');
      expect(memory.enabled, isTrue);
    });

    test('save recovers when calendar memory index has a wrong type', () async {
      SharedPreferences.setMockInitialValues({
        'calendar.memories.index': 'legacy-bad-index',
      });
      const repository = CalendarMemoryRepository();
      final date = DateTime(2026, 7, 3);

      await repository.saveMemory(CalendarMemory(
        id: 'saved-anniversary',
        title: '旅行纪念日',
        month: 7,
        day: 3,
        createdAt: date,
        updatedAt: date,
      ));
      final prefs = await SharedPreferences.getInstance();

      expect(prefs.getStringList('calendar.memories.index'),
          ['saved-anniversary']);
      expect((await repository.listMemories()).single.id, 'saved-anniversary');
    });
  });

  group('ProfileProjectionService', () {
    test('promotes repeated profile candidates into stable facts', () {
      final insights = [
        _insight(
          entryId: 'first',
          date: DateTime(2026, 7, 1),
          profileCandidate: const ProfileUpdateCandidate(
            field: 'self_regulation',
            value: '散步可能帮助恢复状态',
            confidence: 0.6,
          ),
        ),
        _insight(
          entryId: 'second',
          date: DateTime(2026, 7, 2),
          profileCandidate: const ProfileUpdateCandidate(
            field: 'self_regulation',
            value: '散步可能帮助恢复状态',
            confidence: 0.62,
          ),
        ),
        _insight(
          entryId: 'third',
          date: DateTime(2026, 7, 2),
          profileCandidate: const ProfileUpdateCandidate(
            field: 'self_regulation',
            value: '散步可能帮助恢复状态',
            confidence: 0.59,
          ),
        ),
      ];

      final facts =
          const ProfileProjectionService().buildProfileFacts(insights);

      expect(facts.single.status, ProfileFactStatus.stable);
      expect(facts.single.evidenceCount, 3);
      expect(facts.single.distinctDays, 2);
      expect(facts.single.confidence, closeTo(0.603, 0.001));
    });

    test('builds relationship profiles from interaction candidates', () {
      final insights = [
        _insight(
          entryId: 'first',
          date: DateTime(2026, 7, 1),
          personName: '妈妈',
          relationshipUpdate: const RelationshipUpdateCandidate(
            personName: '妈妈',
            relationship: 'family',
            summary: '讨论假期安排时有些委屈',
            emotion: '委屈',
            pattern: '边界感相关互动候选',
            confidence: 0.6,
          ),
        ),
        _insight(
          entryId: 'second',
          date: DateTime(2026, 7, 3),
          personName: '妈妈',
          relationshipUpdate: const RelationshipUpdateCandidate(
            personName: '妈妈',
            relationship: 'family',
            summary: '晚饭后沟通更平和',
            emotion: '平和',
            pattern: '晚间沟通更顺畅',
            confidence: 0.62,
          ),
        ),
      ];

      final profiles =
          const ProfileProjectionService().buildRelationshipProfiles(insights);

      expect(profiles.single.personName, '妈妈');
      expect(profiles.single.relationship, 'family');
      expect(profiles.single.status, ProfileFactStatus.emerging);
      expect(profiles.single.recentInteractions.first.entryId, 'second');
      expect(profiles.single.patterns, contains('边界感相关互动候选'));
    });

    test('builds conflict notes from insight contradictions', () {
      final insights = [
        _insight(
          entryId: 'older-change',
          date: DateTime(2026, 7, 1),
          contradictions: const [
            InsightContradiction(
              oldMemoryId: 'memory:stress',
              newEvidence: '今天面对汇报时没有明显紧张。',
              interpretation: '旧压力画像可能需要增加场景条件。',
              confidence: 0.58,
              evidence: [
                InsightEvidence(type: 'current_entry', id: 'older-change'),
              ],
            ),
          ],
        ),
        _insight(
          entryId: 'strong-change',
          date: DateTime(2026, 7, 3),
          contradictions: const [
            InsightContradiction(
              oldMemoryId: 'profile:self_regulation',
              newEvidence: '这次独处比运动更能恢复状态。',
              interpretation: '调节方式画像需要保留情境差异。',
              confidence: 0.72,
            ),
          ],
        ),
      ];

      final conflicts =
          const ProfileProjectionService().buildConflictNotes(insights);

      expect(conflicts, hasLength(2));
      expect(conflicts.first.targetId, 'profile:self_regulation');
      expect(conflicts.first.entryId, 'strong-change');
      expect(conflicts.first.confidence, 0.72);
      expect(conflicts.last.evidence.single.id, 'older-change');
    });

    test('applies user confirmation and hidden preferences', () async {
      SharedPreferences.setMockInitialValues({});
      const projectionService = ProfileProjectionService();
      const preferenceRepository = AiProfilePreferenceRepository();
      final date = DateTime(2026, 7, 3);
      final insights = [
        _insight(
          entryId: 'weak-profile',
          date: date,
          profileCandidate: const ProfileUpdateCandidate(
            field: 'stress_pattern',
            value: '汇报前可能更容易紧张',
            confidence: 0.52,
          ),
        ),
        _insight(
          entryId: 'hidden-profile',
          date: date.add(const Duration(days: 1)),
          profileCandidate: const ProfileUpdateCandidate(
            field: 'preference',
            value: '可能喜欢夜间写作',
            confidence: 0.62,
          ),
        ),
        _insight(
          entryId: 'relationship-hidden',
          date: date,
          relationshipUpdate: const RelationshipUpdateCandidate(
            personName: '小林',
            relationship: '同事',
            summary: '讨论产品方案',
            confidence: 0.66,
          ),
        ),
      ];
      final facts = projectionService.buildProfileFacts(insights);
      final weakFact =
          facts.firstWhere((fact) => fact.field == 'stress_pattern');
      final hiddenFact = facts.firstWhere((fact) => fact.field == 'preference');

      await preferenceRepository.setConfirmed(
        targetType: AiProfilePreferenceTargetType.profileFact,
        targetId: weakFact.id,
        confirmed: true,
      );
      await preferenceRepository.setHidden(
        targetType: AiProfilePreferenceTargetType.profileFact,
        targetId: hiddenFact.id,
        hidden: true,
      );
      await preferenceRepository.setHidden(
        targetType: AiProfilePreferenceTargetType.relationship,
        targetId: '小林',
        hidden: true,
      );

      final visibleFacts =
          await preferenceRepository.applyToProfileFacts(facts);
      final visibleRelationships =
          await preferenceRepository.applyToRelationshipProfiles(
        projectionService.buildRelationshipProfiles(insights),
      );

      expect(
          visibleFacts.map((fact) => fact.field), contains('stress_pattern'));
      expect(visibleFacts.map((fact) => fact.field),
          isNot(contains('preference')));
      expect(
        visibleFacts
            .firstWhere((fact) => fact.field == 'stress_pattern')
            .status,
        ProfileFactStatus.stable,
      );
      expect(
        visibleFacts
            .firstWhere((fact) => fact.field == 'stress_pattern')
            .userConfirmed,
        isTrue,
      );
      expect(visibleRelationships, isEmpty);
    });

    test('ignores invalid profile preferences and repairs index', () async {
      final date = DateTime(2026, 7, 3);
      const repository = AiProfilePreferenceRepository();
      final valid = AiProfilePreference(
        targetType: AiProfilePreferenceTargetType.profileFact,
        targetId: 'stress_pattern',
        confirmed: true,
        updatedAt: date,
      );
      SharedPreferences.setMockInitialValues({
        'ai.profilePreferences.index': <Object?>[
          valid.id,
          'broken',
          12,
          'array',
          'list',
        ],
        'ai.profilePreferences.${valid.id}': jsonEncode(valid.toJson()),
        'ai.profilePreferences.broken': '{broken',
        'ai.profilePreferences.array': '[]',
        'ai.profilePreferences.list': <String>['bad'],
      });

      final preferences = await repository.listPreferences();
      final prefs = await SharedPreferences.getInstance();

      expect(preferences.map((item) => item.id), [valid.id]);
      expect(
        await repository.getPreference(
          targetType: AiProfilePreferenceTargetType.profileFact,
          targetId: 'broken',
        ),
        isNull,
      );
      expect(prefs.getStringList('ai.profilePreferences.index'), [valid.id]);
      expect(prefs.get('ai.profilePreferences.broken'), isNull);
      expect(prefs.get('ai.profilePreferences.array'), isNull);
      expect(prefs.get('ai.profilePreferences.list'), ['bad']);
    });

    test('keeps malformed profile preferences with safe defaults', () async {
      SharedPreferences.setMockInitialValues({
        'ai.profilePreferences.index': <String>['profileFact:42'],
        'ai.profilePreferences.profileFact:42': jsonEncode({
          'targetType': ['relationship'],
          'targetId': 42,
          'updatedAt': <String>['bad'],
          'confirmed': 'true',
          'hidden': 'false',
          'correctedValue': 99,
        }),
      });
      const repository = AiProfilePreferenceRepository();

      final preferences = await repository.listPreferences();
      final preference = preferences.single;
      final prefs = await SharedPreferences.getInstance();

      expect(preference.targetType, AiProfilePreferenceTargetType.profileFact);
      expect(preference.targetId, '42');
      expect(preference.confirmed, isTrue);
      expect(preference.hidden, isFalse);
      expect(preference.correctedValue, '99');
      expect(
          prefs.getString('ai.profilePreferences.profileFact:42'), isNotNull);
    });

    test('applies user corrected profile fact value', () async {
      SharedPreferences.setMockInitialValues({});
      const projectionService = ProfileProjectionService();
      const preferenceRepository = AiProfilePreferenceRepository();
      final insight = _insight(
        entryId: 'profile-correction',
        date: DateTime(2026, 7, 3),
        profileCandidate: const ProfileUpdateCandidate(
          field: 'self_regulation',
          value: '运动一定能解决压力',
          confidence: 0.5,
        ),
      );
      final fact = projectionService.buildProfileFacts([insight]).single;

      await preferenceRepository.setCorrectedValue(
        targetType: AiProfilePreferenceTargetType.profileFact,
        targetId: fact.id,
        correctedValue: '运动有时能帮助我从压力中恢复',
      );

      final visible = await preferenceRepository.applyToProfileFacts([fact]);

      expect(visible.single.value, '运动有时能帮助我从压力中恢复');
      expect(visible.single.status, ProfileFactStatus.stable);
      expect(visible.single.userConfirmed, isTrue);
    });

    test('deletes individual profile preferences and repairs index', () async {
      SharedPreferences.setMockInitialValues({});
      const preferenceRepository = AiProfilePreferenceRepository();
      await preferenceRepository.setCorrectedValue(
        targetType: AiProfilePreferenceTargetType.profileFact,
        targetId: 'self_regulation:walk',
        correctedValue: '散步有助于恢复',
      );

      await preferenceRepository.deletePreference(
        targetType: AiProfilePreferenceTargetType.profileFact,
        targetId: 'self_regulation:walk',
      );

      final prefs = await SharedPreferences.getInstance();
      expect(
        await preferenceRepository.getPreference(
          targetType: AiProfilePreferenceTargetType.profileFact,
          targetId: 'self_regulation:walk',
        ),
        isNull,
      );
      expect(prefs.getStringList('ai.profilePreferences.index'), isEmpty);
    });

    test('applies user corrected relationship type', () async {
      SharedPreferences.setMockInitialValues({});
      const projectionService = ProfileProjectionService();
      const preferenceRepository = AiProfilePreferenceRepository();
      final insight = _insight(
        entryId: 'relationship-correction',
        date: DateTime(2026, 7, 3),
        relationshipUpdate: const RelationshipUpdateCandidate(
          personName: '阿姨',
          relationship: '未知',
          summary: '聊了身体情况',
          confidence: 0.5,
        ),
      );
      final profile =
          projectionService.buildRelationshipProfiles([insight]).single;

      await preferenceRepository.setCorrectedValue(
        targetType: AiProfilePreferenceTargetType.relationship,
        targetId: profile.personName,
        correctedValue: '家人',
      );

      final visible =
          await preferenceRepository.applyToRelationshipProfiles([profile]);

      expect(visible.single.relationship, '家人');
      expect(visible.single.status, ProfileFactStatus.stable);
      expect(visible.single.userConfirmed, isTrue);
    });

    test('merges relationship profiles by user preference', () async {
      SharedPreferences.setMockInitialValues({});
      const projectionService = ProfileProjectionService();
      const preferenceRepository = AiProfilePreferenceRepository();
      final first = _insight(
        entryId: 'relationship-merge-first',
        date: DateTime(2026, 7, 3),
        relationshipUpdate: const RelationshipUpdateCandidate(
          personName: '小李',
          relationship: '同事',
          summary: '一起讨论项目推进',
          emotion: '平和',
          confidence: 0.62,
        ),
      );
      final second = _insight(
        entryId: 'relationship-merge-second',
        date: DateTime(2026, 7, 4),
        relationshipUpdate: const RelationshipUpdateCandidate(
          personName: '李同学',
          relationship: '同事',
          summary: '继续沟通方案',
          emotion: '专注',
          confidence: 0.58,
        ),
      );
      final profiles =
          projectionService.buildRelationshipProfiles([first, second]);

      await preferenceRepository.setMergedRelationship(
        sourcePersonName: '李同学',
        targetPersonName: '小李',
      );
      final visible =
          await preferenceRepository.applyToRelationshipProfiles(profiles);
      final history = await preferenceRepository.listRelationshipMergeHistory();

      expect(visible, hasLength(1));
      expect(visible.single.personName, '小李');
      expect(visible.single.names, containsAll(['小李', '李同学']));
      expect(visible.single.interactionCount, 2);
      expect(visible.single.emotions, containsAll(['平和', '专注']));
      expect(history, hasLength(1));
      expect(history.single.sourcePersonName, '李同学');
      expect(history.single.targetPersonName, '小李');
      expect(history.single.action, AiRelationshipMergeEventAction.merge);
    });

    test('records relationship merge undo history', () async {
      SharedPreferences.setMockInitialValues({});
      const preferenceRepository = AiProfilePreferenceRepository();

      await preferenceRepository.setMergedRelationship(
        sourcePersonName: '李同学',
        targetPersonName: '小李',
      );
      await preferenceRepository.recordRelationshipMergeUndo(
        sourcePersonName: '李同学',
        targetPersonName: '小李',
      );

      final history = await preferenceRepository.listRelationshipMergeHistory();

      expect(history, hasLength(2));
      expect(history.first.action, AiRelationshipMergeEventAction.undo);
      expect(history.last.action, AiRelationshipMergeEventAction.merge);
    });
  });

  group('CompanionAnswerService', () {
    test('retrieval evaluation reports recall and precision', () async {
      final service = AiRetrievalEvaluationService(
        searchService: _FakeAiSearchService({
          '新加坡': const [
            AiSearchMatch(
              sourceType: 'entry_summary',
              sourceId: 'singapore-2025',
              entryId: 'singapore-2025',
              title: '新加坡旅行',
              summary: '第一次明确记录新加坡旅行。',
              score: 9,
              reasons: ['地点匹配：新加坡'],
              matchedTokens: ['新加坡'],
            ),
            AiSearchMatch(
              sourceType: 'entry_summary',
              sourceId: 'singapore-extra',
              entryId: 'singapore-extra',
              title: '新加坡复盘',
              summary: '旅行后的复盘。',
              score: 7,
              reasons: ['地点匹配：新加坡'],
              matchedTokens: ['新加坡'],
            ),
          ],
          '杭州梅花': const [
            AiSearchMatch(
              sourceType: 'entry_summary',
              sourceId: 'hangzhou-wrong',
              entryId: 'hangzhou-wrong',
              title: '杭州散步',
              summary: '没有提到梅花。',
              score: 4,
              reasons: ['地点匹配：杭州'],
              matchedTokens: ['杭州'],
            ),
          ],
        }),
      );

      final report = await service.evaluate(const [
        AiRetrievalEvaluationCase(
          id: 'singapore-first',
          question: '我什么时候去的新加坡',
          expectedSourceIds: ['singapore-2025'],
          minimumRecall: 1,
        ),
        AiRetrievalEvaluationCase(
          id: 'hangzhou-plum',
          question: '去年杭州梅花什么时候开',
          expectedSourceIds: ['hangzhou-plum-2025'],
          minimumRecall: 1,
        ),
      ]);

      expect(report.totalCount, 2);
      expect(report.passedCount, 1);
      expect(report.failedCount, 1);
      expect(report.averageRecall, 0.5);
      expect(report.results.first.precision, 0.5);
      expect(report.summary, contains('failed=1'));
      expect(report.toDebugText(), contains('singapore-first'));
      expect(report.toDebugText(), contains('hangzhou-plum'));
    });

    test('retrieval evaluation loads default asset format', () async {
      final service = AiRetrievalEvaluationService(
        assetBundle: _MapAssetBundle({
          AiRetrievalEvaluationService.defaultAssetPath: jsonEncode({
            'cases': [
              {
                'id': 'first-met',
                'question': '第一次见面是什么时候',
                'expectedSourceIds': ['entry-1', 'entry-2'],
                'minimumRecall': 0.5,
              },
            ],
          }),
        }),
      );

      final cases = await service.loadCases();

      expect(cases, hasLength(1));
      expect(cases.single.id, 'first-met');
      expect(cases.single.expectedSourceIds, ['entry-1', 'entry-2']);
      expect(cases.single.minimumRecall, 0.5);
    });

    test('companion answer fails loudly when AI is not configured', () async {
      SharedPreferences.setMockInitialValues({'ai.useOfficial': false});
      const insightRepository = InsightRepository();
      final date = DateTime(2026, 7, 3);
      await insightRepository.saveInsight(_insight(
        entryId: 'relationship-question',
        date: date,
        relationshipUpdate: const RelationshipUpdateCandidate(
          personName: '妈妈',
          relationship: 'family',
          summary: '晚饭后沟通更平和',
          emotion: '平和',
          pattern: '晚间沟通更顺畅',
          confidence: 0.64,
        ),
      ));

      await expectLater(
        () => const CompanionAnswerService().answerWithResearch('我和妈妈最近怎么样'),
        throwsA(isA<AiClientException>()),
      );

      final session =
          await const AiResearchSessionRepository().getLastSession();
      expect(session?.state, AiResearchSessionState.failed);
      expect(session?.error, contains('AI 配置错误：'));
    });

    test('filters companion answer sources to retrieved context ids', () async {
      SharedPreferences.setMockInitialValues({'ai.useOfficial': false});
      final date = DateTime(2026, 7, 3);
      final client = _CompanionAiClientService(jsonEncode({
        'answer': '运动记录里反复出现恢复感。',
        'follow_up': '最近哪次运动最接近这种感觉？',
        'sources': [
          {
            'source_id': 'memory:walk-memory',
            'title': '运动',
            'reason': '同样提到运动后的恢复',
            'score': 8,
          },
          {
            'source_id': 'walk-entry',
            'title': '晚间运动',
            'reason': '裸 ID 也指向检索到的日记摘要',
            'score': 6,
          },
          {
            'source_id': 'entry_summary:hallucinated',
            'title': '不存在的日记',
            'reason': '模型编造的来源',
            'score': 9,
          },
        ],
      }));
      final context = AiContextPackage(
        scenario: AiContextScenario.question,
        query: '我最近运动后怎么样',
        relatedMemories: [
          MemoryRetrievalResult(
            memory: MemoryEntry(
              id: 'walk-memory',
              sourceEntryId: 'walk-entry',
              date: date,
              createdAt: date,
              summary: '运动后状态更轻松。',
              keywords: const ['运动'],
              emotion: '轻松',
              people: const [],
              tags: const ['运动'],
            ),
            score: 8,
            reasons: const ['主题匹配：运动'],
            matchedTokens: const ['运动'],
            rerankSignals: const {'topic': 2, 'keyword': 2},
          ),
        ],
        searchMatches: const [
          AiSearchMatch(
            sourceType: 'entry_summary',
            sourceId: 'walk-entry',
            entryId: 'walk-entry',
            title: '晚间运动',
            summary: '跑步后轻松了一些。',
            score: 6,
            reasons: ['关键词重合：运动'],
            matchedTokens: ['运动'],
            rerankSignals: {'keyword': 2},
          ),
        ],
      );

      final answer = await CompanionAnswerService(
        client: client,
        contextBuilder: _FakeQuestionContextBuilder(context),
      ).answerWithResearch('我最近运动后怎么样');
      final trace =
          await const AiPromptTraceRepository().getTrace('companion:last');

      expect(client.lastUserPrompt, contains('source_id=memory:walk-memory'));
      expect(client.lastUserPrompt,
          contains('source_id=entry_summary:walk-entry'));
      expect(client.lastUserPrompt, contains('signals:topic:2.00'));
      expect(client.lastUserPrompt, contains('signals:keyword:2.00'));
      expect(client.lastUserPrompt, contains('相关搜索命中'));
      expect(client.lastUserPrompt, isNot(contains('相关日记和片段：')));
      expect(answer.sources, hasLength(2));
      expect(answer.sources.map((source) => source.sourceType),
          ['memory', 'entry_summary']);
      expect(answer.sources.map((source) => source.sourceId),
          ['walk-memory', 'walk-entry']);
      expect(answer.sources.map((source) => source.title), ['运动', '晚间运动']);
      expect(trace?.contextSummary, contains('sourceFiltered=1'));
      expect(trace?.rawResponse, contains('hallucinated'));
      expect(trace?.rawResponsePreview, contains('hallucinated'));
      expect(trace?.systemPrompt, contains('用户关怀'));
      expect(trace?.systemPrompt, contains('危机安全'));
    });

    test('companion answer records multi step research evidence', () async {
      SharedPreferences.setMockInitialValues({'ai.useOfficial': false});
      final client = _CompanionAiClientService(jsonEncode({
        'answer': '## 结论\n可以先围绕周岚的反馈复盘。',
        'follow_up': '你想先看升职建议还是沟通方式？',
        'sources': [
          {
            'source_id': 'entry_summary:leader-entry',
            'title': '和周岚聊升职',
            'reason': '扩展检索找到的领导反馈',
            'score': 9,
          },
        ],
      }));
      const context = AiContextPackage(
        scenario: AiContextScenario.question,
        query: '我的领导给过什么升职建议',
        searchMatches: [
          AiSearchMatch(
            sourceType: 'entry_summary',
            sourceId: 'seed-entry',
            entryId: 'seed-entry',
            title: '直属领导周岚',
            summary: '直属领导周岚提醒我要先讲判断。',
            score: 7,
            reasons: ['关键词重合：领导'],
            matchedTokens: ['领导'],
          ),
        ],
      );
      final searchService = _FakeAiSearchService({
        '周岚': const [
          AiSearchMatch(
            sourceType: 'entry_summary',
            sourceId: 'leader-entry',
            entryId: 'leader-entry',
            title: '和周岚聊升职',
            summary: '周岚建议每周主动同步项目判断。',
            score: 9,
            reasons: ['人物线索：周岚'],
            matchedTokens: ['周岚'],
          ),
        ],
      });
      final progress = <CompanionResearchStep>[];

      final answer = await CompanionAnswerService(
        client: client,
        contextBuilder: _FakeQuestionContextBuilder(context),
        searchService: searchService,
      ).answerWithResearch(
        '我的领导给过什么升职建议',
        onProgress: progress.add,
      );

      expect(progress.map((step) => step.title), contains('理解问题'));
      expect(progress.map((step) => step.title), contains('检索基础资料'));
      expect(progress.map((step) => step.title), contains('规划研究路径'));
      expect(progress.map((step) => step.title), contains('研究第 1 轮'));
      expect(searchService.queries, contains('周岚'));
      expect(client.lastUserPrompt, contains('研究步骤与扩展证据'));
      expect(client.lastUserPrompt, contains('entry_summary:leader-entry'));
      expect(answer.researchSteps, isNotEmpty);
      expect(answer.sources.single.sourceId, 'leader-entry');
      expect(answer.answer, contains('## 结论'));
    });

    test('companion answer compresses large research result sets', () async {
      SharedPreferences.setMockInitialValues({'ai.useOfficial': false});
      final client = _CompanionAiClientService(jsonEncode({
        'answer': '## 汇总\n周岚相关资料较多，先按升职反馈归纳。',
        'follow_up': '',
        'sources': [
          {
            'source_id': 'entry_summary:leader-entry-0',
            'title': '周岚升职建议 0',
            'reason': '批次代表证据',
            'score': 12,
          },
        ],
      }));
      const context = AiContextPackage(
        scenario: AiContextScenario.question,
        query: '领导给过我哪些升职建议',
        searchMatches: [
          AiSearchMatch(
            sourceType: 'entry_summary',
            sourceId: 'seed-entry',
            entryId: 'seed-entry',
            title: '直属领导周岚',
            summary: '直属领导周岚反复提到升职需要业务判断。',
            score: 7,
            reasons: ['关键词重合：领导'],
            matchedTokens: ['领导'],
          ),
        ],
      );
      final manyMatches = List<AiSearchMatch>.generate(
        20,
        (index) => AiSearchMatch(
          sourceType: 'entry_summary',
          sourceId: 'leader-entry-$index',
          entryId: 'leader-entry-$index',
          title: '周岚升职建议 $index',
          summary: index.isEven ? '周岚建议先讲判断，再讲进度。' : '周岚建议把项目风险提前同步。',
          score: 12 - (index % 5),
          reasons: const ['人物线索：周岚', '主题匹配：升职'],
          matchedTokens: const ['周岚', '升职'],
        ),
      );
      final searchService = _FakeAiSearchService({'周岚': manyMatches});

      final answer = await CompanionAnswerService(
        client: client,
        contextBuilder: _FakeQuestionContextBuilder(context),
        searchService: searchService,
      ).answerWithResearch('领导给过我哪些升职建议');

      final compactStep = answer.researchSteps
          .firstWhere((step) => step.title.startsWith('整理'));
      expect(compactStep.batchSummaries, isNotEmpty);
      expect(compactStep.detail, contains('已压缩成'));
      expect(compactStep.evidence.length, lessThan(manyMatches.length));
      expect(client.lastUserPrompt, contains('批次摘要'));
      expect(client.lastUserPrompt, contains('entry_summary:leader-entry-0'));
      expect(answer.sources.single.sourceId, 'leader-entry-0');
    });

    test('companion answer persists research session progress', () async {
      SharedPreferences.setMockInitialValues({'ai.useOfficial': false});
      final client = _CompanionAiClientService(jsonEncode({
        'answer': '## 时间线\n第一次明确记录新加坡是在 2025 年。',
        'follow_up': '',
        'sources': [
          {
            'source_id': 'entry_summary:singapore-entry-0',
            'title': '新加坡计划 0',
            'reason': '扩展检索代表证据',
            'score': 10,
          },
        ],
      }));
      const context = AiContextPackage(
        scenario: AiContextScenario.question,
        query: '我什么时候去的新加坡',
        searchMatches: [
          AiSearchMatch(
            sourceType: 'entry_summary',
            sourceId: 'seed-singapore',
            entryId: 'seed-singapore',
            title: '新加坡计划',
            summary: '计划去新加坡，提到樟宜和 Bugis。',
            score: 8,
            reasons: ['关键词重合：新加坡'],
            matchedTokens: ['新加坡'],
          ),
        ],
      );
      final searchService = _FakeAiSearchService({
        '新加坡': List<AiSearchMatch>.generate(
          16,
          (index) => AiSearchMatch(
            sourceType: 'entry_summary',
            sourceId: 'singapore-entry-$index',
            entryId: 'singapore-entry-$index',
            title: '新加坡计划 $index',
            summary: '第 $index 条新加坡旅行记录，包含樟宜、Bugis 和行程复盘。',
            score: 10 - (index % 4),
            reasons: const ['地点匹配：新加坡'],
            matchedTokens: const ['新加坡'],
          ),
        ),
      });

      await CompanionAnswerService(
        client: client,
        contextBuilder: _FakeQuestionContextBuilder(context),
        searchService: searchService,
      ).answerWithResearch('我什么时候去的新加坡');

      final session =
          await const AiResearchSessionRepository().getLastSession();
      expect(session, isNotNull);
      expect(session?.state, AiResearchSessionState.completed);
      expect(session?.question, '我什么时候去的新加坡');
      expect(session?.steps.map((step) => step.title), contains('规划研究路径'));
      expect(session?.steps.map((step) => step.title), contains('研究第 1 轮'));
      expect(session?.compressedCandidateCount, greaterThan(0));
      expect(session?.answerPreview, contains('第一次明确记录新加坡'));
    });

    test('companion answer plans dynamic rounds for multiple questions',
        () async {
      SharedPreferences.setMockInitialValues({'ai.useOfficial': false});
      final client = _CompanionAiClientService(jsonEncode({
        'answer': '## 综合回答\n分别整理了新加坡、领导和小红三条线索。',
        'follow_up': '',
        'sources': [
          {
            'source_id': 'entry_summary:zhou-follow-up',
            'title': '周岚反馈',
            'reason': '第二轮追踪到的领导姓名',
            'score': 11,
          },
          {
            'source_id': 'entry_summary:xiaohong-follow-up',
            'title': '小红互动',
            'reason': '第二轮追踪到的小红线索',
            'score': 10,
          },
        ],
      }));
      const context = AiContextPackage(
        scenario: AiContextScenario.question,
        query: '我什么时候去的新加坡？领导给过什么建议？我和小红怎么样？',
        searchMatches: [
          AiSearchMatch(
            sourceType: 'entry_summary',
            sourceId: 'seed-leader',
            entryId: 'seed-leader',
            title: '直属领导周岚',
            summary: '直属领导周岚提醒我先讲判断。',
            score: 8,
            reasons: ['关键词重合：领导'],
            matchedTokens: ['领导'],
          ),
          AiSearchMatch(
            sourceType: 'entry_summary',
            sourceId: 'seed-xiaohong',
            entryId: 'seed-xiaohong',
            title: '和小红散步',
            summary: '和小红第一次认真聊关系。',
            score: 8,
            reasons: ['人物匹配：小红'],
            matchedTokens: ['小红'],
          ),
        ],
      );
      final searchService = _FakeAiSearchService({
        '周岚': const [
          AiSearchMatch(
            sourceType: 'entry_summary',
            sourceId: 'zhou-follow-up',
            entryId: 'zhou-follow-up',
            title: '周岚反馈',
            summary: '周岚建议每周同步判断和风险。',
            score: 11,
            reasons: ['人物线索：周岚'],
            matchedTokens: ['周岚'],
          ),
        ],
        '小红': const [
          AiSearchMatch(
            sourceType: 'entry_summary',
            sourceId: 'xiaohong-follow-up',
            entryId: 'xiaohong-follow-up',
            title: '小红互动',
            summary: '小红说希望我更直接表达。',
            score: 10,
            reasons: ['人物线索：小红'],
            matchedTokens: ['小红'],
          ),
        ],
      });

      final answer = await CompanionAnswerService(
        client: client,
        contextBuilder: _FakeQuestionContextBuilder(context),
        searchService: searchService,
      ).answerWithResearch('我什么时候去的新加坡？领导给过什么建议？我和小红怎么样？');

      final session =
          await const AiResearchSessionRepository().getLastSession();
      final titles = session?.steps.map((step) => step.title).toList() ?? [];
      expect(titles, contains('规划研究路径'));
      expect(titles, contains('研究第 1 轮'));
      expect(titles, contains('评估证据覆盖'));
      expect(searchService.queries, contains('周岚'));
      expect(searchService.queries, contains('小红'));
      expect(searchService.queries, isNot(contains('小红怎')));
      expect(searchService.queries, isNot(contains('我什')));
      expect(client.lastUserPrompt, contains('拆成 3 个子问题'));
      expect(client.lastUserPrompt, contains('已覆盖'));
      expect(answer.sources.map((source) => source.sourceId),
          containsAll(['zhou-follow-up', 'xiaohong-follow-up']));
    });

    test(
        'question prompt uses AI user profile memory and relationship preferences',
        () async {
      SharedPreferences.setMockInitialValues({'ai.useOfficial': false});
      const insightRepository = InsightRepository();
      const preferenceRepository = AiProfilePreferenceRepository();
      final date = DateTime(2026, 7, 3);
      final visibleInsight = _insight(
        entryId: 'companion-visible-profile',
        date: date,
        profileCandidate: const ProfileUpdateCandidate(
          field: 'self_regulation',
          value: '散步后压力下降',
          confidence: 0.7,
        ),
        relationshipUpdate: const RelationshipUpdateCandidate(
          personName: '妈妈',
          relationship: 'family',
          summary: '晚饭后沟通更平和',
          emotion: '平和',
          confidence: 0.66,
        ),
      );
      final hiddenInsight = _insight(
        entryId: 'companion-hidden-profile',
        date: date.add(const Duration(days: 1)),
        profileCandidate: const ProfileUpdateCandidate(
          field: 'private_pattern',
          value: '隐藏的压力模式',
          confidence: 0.75,
        ),
        relationshipUpdate: const RelationshipUpdateCandidate(
          personName: '小王',
          relationship: 'coworker',
          summary: '隐藏的协作摩擦',
          emotion: '紧张',
          confidence: 0.72,
        ),
      );
      await insightRepository.saveInsight(visibleInsight);
      await insightRepository.saveInsight(hiddenInsight);
      await const MemoryRepository().saveMemory(MemoryEntry(
        id: 'ai-user-profile',
        sourceEntryId: 'companion-visible-profile',
        date: date,
        createdAt: date,
        summary: '用户画像：晚饭后散步更容易帮助用户卸下压力；和妈妈沟通时适合给出温和具体的建议。',
        keywords: ['散步', '压力', '妈妈'],
        emotion: '需要具体建议',
        people: ['妈妈'],
        tags: const ['用户画像', 'AI综合画像'],
        evidenceEntryIds: ['companion-visible-profile'],
        importance: 0.9,
        confidence: 0.74,
      ));
      await preferenceRepository.setHidden(
        targetType: AiProfilePreferenceTargetType.relationship,
        targetId: '小王',
        hidden: true,
      );
      await preferenceRepository.setCorrectedValue(
        targetType: AiProfilePreferenceTargetType.relationship,
        targetId: '妈妈',
        correctedValue: '家人',
      );

      final client = _CompanionAiClientService(jsonEncode({
        'answer': '散步和晚饭后沟通都是可见线索。',
        'follow_up': '',
        'sources': [],
      }));

      await CompanionAnswerService(client: client)
          .answerWithResearch('散步 压力 妈妈 协作摩擦');
      final prompt = client.lastUserPrompt ?? '';

      expect(prompt, contains('晚饭后散步更容易帮助用户卸下压力'));
      expect(prompt, contains('source_id=memory:ai-user-profile'));
      expect(prompt, contains('source_id=relationship:r1'));
      expect(prompt, contains('妈妈｜家人'));
      expect(prompt, isNot(contains('散步后压力下降')));
      expect(prompt, isNot(contains('隐藏的压力模式')));
      expect(prompt, isNot(contains('private_pattern')));
      expect(prompt, isNot(contains('小王')));
      expect(prompt, isNot(contains('隐藏的协作摩擦')));
    });
  });

  group('Companion agent', () {
    test('brings only explicitly attached diary references into a draft turn',
        () async {
      SharedPreferences.setMockInitialValues({});
      final one = _entry(id: 'pin-one', content: '去年我经常接临时晚班。');
      final two = _entry(id: 'pin-two', content: '这次我问了值班怎么安排。');
      for (final diary in [one, two]) {
        await const DiaryRepository().saveEntry(diary);
      }
      final client = _AgentClient([
        {
          'action': 'answer',
          'answer': '这次你先问了安排。',
          'citations': ['P1', 'P2', 'P3']
        },
      ]);
      final answer =
          await CompanionAnswerService(client: client).answerInConversation(
        '我想把这两篇放在一起读。',
        startingDiaryIds: [one.id, two.id, one.id],
      );
      final prompt = jsonDecode(client.prompts.single) as Map<String, dynamic>;
      final items =
          (prompt['results'] as List).single['attached_diaries'] as List;
      expect(items.map((item) => item['excerpt']), [one.content, two.content]);
      expect(answer.sources.map((source) => source.sourceId), [one.id, two.id]);
    });

    test('timeline counts a multi-year corpus while keeping evidence bounded',
        () async {
      SharedPreferences.setMockInitialValues({});
      const repo = DiaryRepository();
      final start = DateTime(2017, 1, 1);
      final entries = List.generate(
          2400,
          (i) => _entry(
                id: 'timeline-volume-$i',
                date: DateTime(start.year, start.month, start.day + i),
                content: i % 4 == 0 ? '今天下班后又回了几封邮件。' : '日常记录。',
              ));
      await repo.saveImportedEntries(entries);
      final stopwatch = Stopwatch()..start();
      final result = await const AiDiaryTimelineService().query(terms: ['下班']);
      stopwatch.stop();
      debugPrint(
          'Timeline scan for ${entries.length} diaries: ${stopwatch.elapsedMilliseconds} ms');
      expect(result.granularity, 'quarter');
      expect(
          result.periods.fold<int>(0, (sum, period) => sum + period.diaryCount),
          2400);
      expect(
          result.periods
              .fold<int>(0, (sum, period) => sum + period.matchingCount),
          600);
      expect(result.firstMatch, DiaryEntry.dateKey(entries.first.date));
      expect(result.lastMatch, DiaryEntry.dateKey(entries[2396].date));
      expect(result.evidence.length, lessThanOrEqualTo(10));
      expect(result.evidence.first.entryId, entries.first.id);
      expect(result.evidence.last.entryId, entries[2396].id);
    });

    test(
        'joins period evidence, corrections and checked citations in a new conversation',
        () async {
      SharedPreferences.setMockInitialValues({});
      const repo = DiaryRepository();
      const feedback = AiFeedbackRepository();
      for (final (id, month, text) in [
        ('work-baseline', 1, '我18:30下班，路上顺便买了菜。'),
        ('work-transition', 3, '我20:30才下班，刚接到发布任务。'),
        ('work-now', 5, '我21:00才下班，连续几周在赶发布。'),
        ('work-plan', 5, '明天计划22:00下班。'),
        ('work-gap', 4, '种的花开了。'),
      ]) {
        await repo.saveEntry(_entry(
            id: id,
            date: DateTime(2025, month, id == 'work-plan' ? 4 : 3),
            content: text));
      }
      await feedback.saveFeedback(AiFeedback(
        entryId: 'work-transition',
        value: AiFeedbackValue.inaccurate,
        createdAt: DateTime(2025, 5, 4),
        note: '发布临时救火，三月那次只持续了一天。',
      ));
      await feedback.saveFeedback(AiFeedback(
        entryId: 'work-transition',
        value: AiFeedbackValue.helpful,
        createdAt: DateTime(2025, 5, 5),
      ));
      final client = _AgentClient([
        {
          'action': 'timeline',
          'terms': ['下班', '加班'],
          'measure': 'work_end'
        },
        {
          'action': 'answer',
          'answer': '没有依据的回答。',
          'citations': ['T99']
        },
        {'action': 'read', 'ref': 'T2'},
        {
          'action': 'answer',
          'answer': '假引文。',
          'citations': ['T2'],
          'claims': [
            {
              'text': '假引文。',
              'refs': ['T2'],
              'quote': '计划辞职。',
              'quote_ref': 'T2'
            },
          ],
        },
        {
          'action': 'answer',
          'answer': '三月有一次临时救火，五月记录了持续晚下班。',
          'citations': ['T2', 'T3'],
          'claims': [
            {
              'text': '三月有一次临时救火',
              'refs': ['T2'],
              'quote': '发布临时救火，三月那次只持续了一天。',
              'quote_ref': 'T2'
            },
            {
              'text': '五月记录了持续晚下班。',
              'refs': ['T3']
            },
          ],
        },
      ]);
      final answer = await CompanionAnswerService(client: client)
          .answer('我是什么时候开始持续晚下班的？');
      final prompt = jsonDecode(client.prompts[1]) as Map<String, dynamic>;
      final timeline =
          (prompt['results'] as List).first as Map<String, dynamic>;
      expect(timeline['first_recorded_match'], '2025-01-03');
      final periods = timeline['periods'] as List<dynamic>;
      expect(periods.map((item) => item['period']),
          ['2025-01', '2025-03', '2025-04', '2025-05']);
      expect(periods[2]['matching_count'], 0);
      expect(periods[1]['gap_before'], isTrue);
      expect(periods[2]['gap_before'], isNull);
      final phases = timeline['matching_phases'] as List<dynamic>;
      expect(phases.map((item) => item['from_period']),
          ['2025-01', '2025-03', '2025-05']);
      expect(periods.last['clock_samples'], 1);
      expect(periods.last['median_recorded_work_end'], '21:00');
      expect(client.prompts[2], contains('当前仍有效'));
      expect(client.prompts[3], contains('发布临时救火，三月那次只持续了一天。'));
      expect(client.prompts[4], contains('逐字引用'));
      expect(answer.sources.map((source) => source.sourceId),
          ['work-transition', 'work-now']);
    });

    test(
        'timeline follows confirmed aliases and invalidates edited source versions',
        () async {
      SharedPreferences.setMockInitialValues({});
      const repo = DiaryRepository();
      const timeline = AiDiaryTimelineService();
      await const AiProfilePreferenceRepository().setMergedRelationship(
          sourcePersonName: '小林', targetPersonName: '林晓');
      final first = _entry(
          id: 'alias-first',
          date: DateTime(2025, 1, 1),
          content: '我和小林聊天时什么都愿意说。');
      for (final record in [
        first,
        _entry(
            id: 'alias-mid',
            date: DateTime(2025, 4, 1),
            content: '和林晓聊天时，我把打好的字删了。'),
        _entry(
            id: 'other-mid',
            date: DateTime(2025, 4, 2),
            content: '和林医生聊天是预约的事。'),
      ]) {
        await repo.saveEntry(record);
      }
      final original = await timeline.query(terms: ['聊天'], personNames: ['林晓']);
      expect(original.evidence.map((item) => item.entryId),
          ['alias-first', 'alias-mid']);
      final oldSource = original.evidence.first;
      await repo.saveEntry(DiaryEntry(
          id: first.id,
          date: first.date,
          createdAt: first.createdAt,
          updatedAt: first.updatedAt.add(const Duration(minutes: 1)),
          content: '这天只记录了天气。',
          location: '',
          weather: '',
          temperature: null));
      expect(await timeline.isCurrent(oldSource), isFalse);
      final updated = await timeline.query(terms: ['聊天'], personNames: ['林晓']);
      expect(updated.firstMatch, '2025-04-01');
      expect(updated.evidence.single.entryId, 'alias-mid');
    });

    test('treehole retries incomplete JSON once with a larger turn budget',
        () async {
      SharedPreferences.setMockInitialValues({});
      final client = _AgentClient(
        [
          {'action': 'clarify', 'answer': '你想从哪一段经历说起？'}
        ],
        firstError: const AiClientException('AI 未返回完整的 JSON 对象',
            kind: AiClientErrorKind.responseFormat),
      );
      await CompanionAnswerService(client: client).answer('我想聊聊最近的感受。');
      expect(client.tokenBudgets, [4096, 8192]);
      expect(client.jsonModes, [true, false]);
      expect(client.prompts[0], client.prompts[1]);
    });

    test('event date lookup requires the event terms and the person', () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        _entry(
            id: 'mentioned-object',
            date: DateTime(2025, 1, 12),
            content: '周师傅今天带来了一个新对讲机。'),
        _entry(
            id: 'wrong-person',
            date: DateTime(2025, 1, 23),
            content: '钱师傅的对讲机坏了。'),
        _entry(
            id: 'actual-event',
            date: DateTime(2025, 3, 30),
            content: '周师傅说，他的对讲机昨天坏了。'),
      ]);
      const text = '周师傅的对讲机是在 2025 年 3 月 29 日坏的。';
      final client = _AgentClient([
        {
          'action': 'locate_event',
          'terms': ['对讲机', '坏了'],
          'person_names': ['周师傅'],
        },
        {
          'action': 'answer',
          'answer': text,
          'claims': [
            {
              'text': text,
              'refs': ['T1'],
              'quote': '他的对讲机昨天坏了',
              'quote_ref': 'T1',
            },
          ],
        },
      ]);
      final answer = await CompanionAnswerService(client: client)
          .answer('周师傅的对讲机坏了是什么时候的事儿？');

      expect(client.prompts.length, 2);
      expect(client.prompts.last, contains('2025-03-30'));
      expect(client.prompts.last, contains('他的对讲机昨天坏了'));
      expect(client.prompts.last, isNot(contains('2025-01-12')));
      expect(client.prompts.last, isNot(contains('2025-01-23')));
      expect(answer.answer, text);
      expect(answer.sources.single.sourceId, 'actual-event');
      expect(answer.sources.single.diaryDate, '2025-03-30');
      expect(answer.sources.single.originalExcerpt, contains('昨天坏了'));
    });

    test('malfunction date lookup keeps exact source when the model is offline',
        () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        _entry(
            id: 'other-card',
            date: DateTime(2025, 1, 12),
            content: '钱师傅刷门禁卡时发现卡坏了。'),
        _entry(
            id: 'other-object',
            date: DateTime(2025, 1, 23),
            content: '陈师傅来过，说他的手电筒坏了。'),
        _entry(
            id: 'supplied-example',
            date: DateTime(2025, 12, 10),
            content:
                '物业陈师傅找我拿门禁卡。第一次上门他说是卡坏了，拿他自己的卡刷也没响。他愣了一会儿，叫我去站在走廊另一头听继电器。'),
      ]);
      for (final client in [
        _AgentClient([
          const AiClientException('模型暂无响应',
              retryable: false, kind: AiClientErrorKind.connection),
        ]),
        _AgentClient([
          {
            'action': 'locate_event',
            'terms': ['门禁卡', '坏掉'],
            'person_names': ['陈师傅']
          },
          {'action': 'answer', 'answer': '找不到相关记录。'},
          const AiClientException('没有返回有效 JSON',
              retryable: false, kind: AiClientErrorKind.responseFormat),
        ]),
      ]) {
        final answer = await CompanionAnswerService(client: client)
            .answer('陈师傅门禁卡坏掉是什么时候的事儿？');
        expect(answer.usedFallback, isTrue);
        expect(answer.sources.single.sourceId, 'supplied-example');
        expect(answer.sources.single.originalExcerpt, contains('拿他自己的卡刷也没响'));
        expect(answer.answer, contains('记录日期为 2025-12-10'));
        expect(answer.answer, contains('还不足以确定事件发生日'));
        expect(answer.answer, isNot(contains('门禁卡是在')));
      }
    });

    test('local factual fallback links travel and literal diary records',
        () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        _entry(
            id: 'travel-plan',
            date: DateTime(2025, 1, 12),
            content: '我想去新加坡，先看看机票。'),
        _entry(
            id: 'travel-arrival',
            date: DateTime(2025, 3, 30),
            content: '昨天抵达新加坡，出机场已经很晚了。'),
        _entry(
            id: 'travel-other',
            date: DateTime(2025, 2, 6),
            content: '昨天抵达马来西亚。'),
        _entry(
            id: 'travel-recollection',
            date: DateTime(2025, 6, 3),
            content: '她说昨天抵达新加坡，可我记不清那次是不是她自己去的。'),
        _entry(
            id: 'photo-scene',
            date: DateTime(2025, 4, 4),
            content: '整理照片时看到那张模糊的站台。'),
        _entry(
            id: 'photo-scene-second-year',
            date: DateTime(2026, 4, 6),
            content: '翻开相册，模糊的站台旁写着 2025年。'),
      ]);
      Future<CompanionAnswer> ask(String question) => CompanionAnswerService(
            client: _AgentClient([
              const AiClientException('模型暂无响应',
                  retryable: false, kind: AiClientErrorKind.connection)
            ]),
          ).answer(question);
      final trip = await ask('第一次去新加坡是什么时候？');
      expect(trip.usedFallback, isTrue);
      expect(trip.sources.map((source) => source.sourceId),
          ['travel-arrival', 'travel-recollection']);
      expect(trip.sources.first.originalExcerpt, contains('昨天抵达'));
      expect(trip.answer, contains('记录日期为 2025-03-30、2025-06-03'));
      expect(trip.answer, contains('提到的事件日期为 2025-03-29'));
      expect(trip.answer, contains('「昨天抵达新加坡」'));
      expect(trip.answer, isNot(contains('2025-06-02')));
      expect(trip.answer, isNot(contains('首次抵达日期')));
      final phrase = await ask('哪篇日记里写过「模糊的站台」？');
      expect(phrase.sources.map((item) => item.sourceId),
          ['photo-scene', 'photo-scene-second-year']);
      expect(phrase.answer, contains('写到了「模糊的站台」'));
      expect(phrase.answer, contains('2025-04-04'));
      final scoped = await ask('2026年4月，哪篇日记里写过「模糊的站台」？');
      expect(scoped.sources.single.sourceId, 'photo-scene-second-year');
      expect(scoped.answer, isNot(contains('2025-04-04')));
      final dateInQuote = await ask('哪篇日记写过「2025年」？');
      expect(dateInQuote.sources.single.sourceId, 'photo-scene-second-year');
      final noMatch = await ask('2024年，哪篇日记里写过「模糊的站台」？');
      expect(noMatch.sources, isEmpty);
      expect(noMatch.answer, contains('2024-01-01 至 2024-12-31'));
      expect(NarrativeCompanionService.classify('哪篇日记写过「我是不是太懦弱」？'),
          NarrativeQuestionKind.factual);
      expect(NarrativeCompanionService.classify('2025年，哪篇日记写过「我是不是太懦弱」？'),
          NarrativeQuestionKind.factual);
    });

    test('spaced Chinese periods keep exact boundaries and quoted years are ignored', () {
      final now = DateTime(2026, 12, 23);
      final range = NarrativeCompanionService.timeRange(
          '看看 2025 年 2 月 3 日 至 4 月 9 号写的「2024 年」', now)!;
      expect(range.start, DateTime(2025, 2, 3));
      expect(range.end, DateTime(2025, 4, 9));
      expect(NarrativeCompanionService.timeRange('“2025 年”', now), isNull);
    });

    test('bounded browsing preserves sparse months and distant ends', () {
      final dates = {
        for (var i = 0; i < 80; i++) 'busy$i': '2025-02-02',
        'early': '2025-01-01', 'late': '2025-12-31',
      };
      final sample = CompanionAnswerService.sampleDiaryDates(dates);
      expect(sample, hasLength(12));
      expect(sample.first, 'early');
      expect(sample.last, 'late');
      expect(sample.toSet(), hasLength(12));
      expect(CompanionAnswerService.sampleDiaryDates({}), isEmpty);
      final years = CompanionAnswerService.sampleDiaryDates({
        for (var i = 2000; i <= 2025; i++) 'y$i': '$i-01-01',
      });
      expect(years.first, 'y2000');
      expect(years.last, 'y2025');
    });

    test('browse citations use only the actual original passages', () {
      const parts = {
        'B1':['她把那页纸折起来。', '下班以后沿着河走。'],
        'B2':['他把那页纸折起来。', '我在车站等了五分钟。'],
      };
      expect(CompanionAnswerService.browseRefs([
        {'ref':'B2','quote':'她把那页纸折起来。'},
        {'ref':'B1','quote':'下班以后沿着河走。'},
        {'quote':'我在车站等了五分钟。'},
        'P1',
      ], parts).toList(), ['B1','B2','P1']);
      expect(CompanionAnswerService.browseRefs([
        {'ref':'B9','quote':'把那页纸折起来。'},
        {'ref':'B1','quote':'折起来。下班以后'},
        {'ref':'B2','quote':'我没有在车站等了五分钟。'},
        {'ref':'B2','quote':'沿着河'},
        {'ref':'B1','quote':''},
      ], parts), isEmpty);
    });

    test('looking back can use diaries without a saved annual review', () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        _entry(id:'first',date:DateTime(2025,1,3),content:'她点头了。\n小路上有风。'),
        _entry(id:'later',date:DateTime(2025,9,9),content:'她点头了。\n她没有点头。'),
        _entry(id:'ignored',date:DateTime(2025,9,10),content:'跳过此篇。'),
      ]);
      final client = _AgentClient([
        {'action':'browse'},
        {'action':'answer','citations':[
          {'ref':'B1','quote':'她没有点头。'},
        ],'answer':'后来也有不同。'},
      ]);
      final service = CompanionAnswerService(client:client, browseExclusions:{'ignored'});
      final doc = await service.answer('2025 年的回顾里怎么写的？');
      expect(doc.answer, contains('没有可引用'));
      expect(client.prompts, isEmpty);
      final reply = await service.answer('请回顾 2025 年，给我写封信。');
      final rows = jsonDecode(client.prompts.last)['results'].single['sampled_diaries'] as List;
      expect(rows,hasLength(2));
      expect(rows.first['parts'], ['小路上有风。']);
      expect(rows.last['parts'], ['她没有点头。']);
      final result = jsonDecode(client.prompts.last)['results'].single;
      expect(result['available_entries'], 2);
      expect(reply.answer,'后来也有不同。');
      expect(result['undated_repeats'], [{'ref':'R1', 'parts':['她点头了。']}]);
      expect(client.prompts.last,isNot(contains('跳过此篇')));
      expect(reply.sources.single.sourceId,'later');
      expect(reply.sources.single.originalExcerpt,'她点头了。\n她没有点头。');
    });

    test('repeated passages keep only their shared page context', () async {
      SharedPreferences.setMockInitialValues({});
      const first = '阿青把书递给我。';
      const last = '她把折过的那一页抚平了。';
      const other = '下雨了。';
      const once = '远处又响了一声。';
      await const DiaryRepository().saveImportedEntries([
        _entry(id:'a',date:DateTime(2025,1,1),content:'$first\n$other\n$last\n$once\n$once'),
        _entry(id:'b',date:DateTime(2025,2,1),content:'$first\n$last'),
        _entry(id:'c',date:DateTime(2025,3,1),content:other),
      ]);
      final client = _AgentClient([
        {'action':'browse'},
        {'action':'answer','answer':'她把折页抚平了。','citations':[{'ref':'R2','quote':last}]},
      ]);
      final answer = await CompanionAnswerService(client:client).answer('回顾 2025 年，给我写一封信吧。');
      final result = jsonDecode(client.prompts.last)['results'].single;
      expect(result['sampled_diaries'].single['parts'], [once]);
      expect(result['undated_repeats'], [
        {'ref':'R1','parts':[other]},
        {'ref':'R2','parts':[first,last],'gap_before':[2]},
      ]);
      expect(answer.sources.single.sourceId,'a');
      expect(answer.sources.single.originalExcerpt,contains('$first\n$other\n$last'));
      expect(CompanionAnswerService.browseRefs([
        {'ref':'R2','quote':'书递给我。她把折过的那一页'}
      ], {'R2':[first,last]}),isEmpty);
    });

    test('empty thread archive still allows scoped originals for a new question', () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        for (final year in [2024, 2025])
          _entry(id:'m$year',date:DateTime(year,1,1),content:'收到阿青的信。\n这回是她先写的。'),
      ]);
      final client = _AgentClient([
        {'action':'browse'},
        {'action':'answer','answer':'这回阿青先写了信。','citations':['B1']},
      ]);
      final service = CompanionAnswerService(client:client);
      final answer = await service.answer('2025 年我和阿青的关系怎么样？');
      expect(answer.sources.single.sourceId,'m2025');
      expect(answer.usedFallback,isFalse);
      expect(jsonDecode(client.prompts.last)['results'].single['available_entries'],1);
      final follow = await service.answerInConversation('2025 年呢？',
          priorThreadIds:['missing']);
      expect(follow.usedFallback,isTrue);
      expect(follow.sources,isEmpty);
      expect(client.prompts,hasLength(2));
    });

    test('reading a repeated group restores one actual page without dating the event', () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        _entry(id:'a',date:DateTime(2025,1,1),content:'她接过了信。\n送信的是阿青。\n她把信收好了。'),
        _entry(id:'b',date:DateTime(2025,2,1),content:'她接过了信。\n雨停了。\n她把信收好了。'),
      ]);
      final client = _AgentClient([
        {'action':'browse'},
        {'action':'read','ref':'R1'},
        {'action':'read','ref':'B1'},
        {'action':'answer','answer':'送信的是阿青。','citations':[
          {'ref':'R1','quote':'送信的是阿青。'},
          {'ref':'R1','quote':'她接过了信。'},
        ]},
      ]);
      final answer = await CompanionAnswerService(client:client)
          .answer('回顾 2025 年，给我写一封信吧。');
      final results = jsonDecode(client.prompts.last)['results'] as List;
      expect(results[1]['ref'],'R1');
      expect(results[1]['text'],'她接过了信。\n送信的是阿青。\n她把信收好了。');
      expect(results[1].containsKey('date'),isFalse);
      expect(results.last['error'],contains('已读取'));
      expect(answer.sources.single.sourceId,'a');
      expect(answer.usedFallback,isFalse);
    });

    test('changed browse source cannot be quoted through its repeated alias', () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      await diaries.saveImportedEntries([
        for (final month in [1,2])
          _entry(id:'m$month',date:DateTime(2025,month,1),content:'她接过了信。'),
      ]);
      var turn = 0;
      final client = _AgentClient([
        {'action':'browse'},
        {'action':'read','ref':'R1'},
        {'action':'answer','answer':'她接过了信。','citations':['R1']},
      ], beforeReply:() async {
        if (++turn == 3) {
          await diaries.saveEntry(_entry(id:'m1',date:DateTime(2025,1,1),content:'她没有接信。'));
        }
      });
      final answer = await CompanionAnswerService(client:client)
          .answer('回顾 2025 年，给我写一封信吧。');
      expect(answer.sources,isEmpty);
      expect(answer.answer,contains('日记有变'));
      expect(answer.usedFallback,isTrue);
    });

    test('identical pages supply one undated observation with a readable source', () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        for (final month in [2, 8]) _entry(id:'m$month', date:DateTime(2025,month,3), content:'我停下来听了听。'),
      ]);
      final client = _AgentClient([
        {'action':'browse'},
        {'action':'answer','answer':'你停下来听了听。','citations':[{'ref':'R1','quote':'我停下来听了听。'}]},
      ]);
      final answer = await CompanionAnswerService(client:client).answer('回顾 2025 年，给我写一封信吧。');
      final result = jsonDecode(client.prompts.last)['results'].single;
      expect(result['sampled_diaries'], isEmpty);
      expect(result['undated_repeats'], [{'ref':'R1','parts':['我停下来听了听。']}]);
      expect(answer.sources.single.originalExcerpt, '我停下来听了听。');
    });

    test('browse extends the month-balanced sample within two bounded reads', () {
      final days = {for(var i=0;i<360;i++) 'e$i':DiaryEntry.dateKey(DateTime(2025,1,i+1))};
      final ids = CompanionAnswerService.browseCandidates(days);
      expect(ids.toSet(),hasLength(24));
      expect(ids.take(12),CompanionAnswerService.sampleDiaryDates(days));
      expect(ids.skip(12).map((id)=>days[id]!.substring(0,7)).toSet(),hasLength(12));
    });

    test('open reflection browses dated originals without guessing search terms', () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        _entry(id: 'before', date: DateTime(2024, 12, 31), content: '范围外旧日记'),
        _entry(id: 'early', date: DateTime(2025, 1, 1), content: '蓝色的旧车票。'),
        _entry(id: 'late', date: DateTime(2025, 12, 31), content: '车票还在。'),
        _entry(id: 'after', date: DateTime(2026, 1, 1), content: '范围外新日记'),
      ]);
      final client = _AgentClient([
        {'action': 'browse'},
        {'action': 'answer', 'answer': '你留着车票。', 'citations': ['B1','B2']},
      ]);
      final answer = await CompanionAnswerService(client: client)
          .answer('回头看 2025 年的日记，有什么让你重新认识我的细节？');
      final input = jsonDecode(client.prompts.last);
      expect(input['time_range'], ['2025-01-01', '2025-12-31']);
      expect(input['results'].single['available_entries'], 2);
      expect((input['results'].single['sampled_diaries'] as List)
          .map((row) => row['date']), ['2025-01-01', '2025-12-31']);
      expect(client.prompts.last, isNot(contains('范围外')));
      expect(answer.sources.map((s) => s.diaryDate),
          unorderedEquals(['2025-01-01', '2025-12-31']));
      expect(answer.usedFallback, isFalse);
    });

    test('named days inherit the year without turning intervals into a shortlist', () {
      final now = DateTime(2026, 12, 28);
      final pair = NarrativeCompanionService.dateScope(
          '去年2月28日的车票与3月4日的饭盒，还有6号的信，原话“和4月7日”', now);
      expect(pair.days, [DateTime(2025,2,28), DateTime(2025,3,4), DateTime(2025,3,6)]);
      expect(pair.range!.end, DateTime(2025,3,6));
      for (final q in ['2025年3月8日至3月24日', '2025年3月8日到24日',
          '2025-03-08 到 2025-03-24']) {
        final scope = NarrativeCompanionService.dateScope(q, now);
        expect(scope.days, isEmpty);
        expect(scope.range, (start:DateTime(2025,3,8),end:DateTime(2025,3,24)));
      }
    });

    test('attached diary reads advance through the ending without repeating the start', () async {
      SharedPreferences.setMockInitialValues({});
      const ending = '后来她赶上了最后一班车。';
      final original = '开头记着。' + '🌙' * 3100 + ending;
      await const DiaryRepository().saveImportedEntries([
        _entry(id:'long',date:DateTime(2025,2,3),content:original),
      ]);
      final client = _AgentClient([
        {'action':'read','ref':'P1'},
        {'action':'read','ref':'P1'},
        {'action':'answer','answer':ending,'citations':[{'ref':'P1','quote':ending}]},
      ]);
      final answer = await CompanionAnswerService(client:client)
          .answer('2025年2月3日的日记最后写了什么？');
      final pages = client.prompts.map((p) =>
          jsonDecode(p)['results'].first['attached_diaries'].single).toList();
      expect(pages.map((p) => p['truncated']), [true, true, false]);
      expect(pages[0]['excerpt'].runes.length, 1200);
      expect(pages[1]['excerpt'].runes.length, 3000);
      expect(pages.last['excerpt'], original);
      expect('开头记着。'.allMatches(client.prompts.last), hasLength(1));
      expect(answer.sources.single.originalExcerpt, original);
    });

    test('two named diary days attach both originals and skip intervening and ignored pages', () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        for (final day in [3, 4, 7])
          _entry(id:'day-$day', date:DateTime(2025,2,day), content:'车票是第$day张。'),
        _entry(id:'ignored', date:DateTime(2025,2,7), content:'忽略正文'),
      ]);
      final client = _AgentClient([
        {'action':'answer','answer':'第3张和第7张。','citations':['P1','P2']},
      ]);
      final answer = await CompanionAnswerService(client:client, browseExclusions:{'ignored'})
          .answer('2025年2月3日的车票和2月7日的车票分别是第几张？');
      final input = jsonDecode(client.prompts.single);
      expect(input['only_dates'], ['2025-02-03','2025-02-07']);
      expect(input['results'].single['attached_diaries'], hasLength(2));
      expect(client.prompts.single, isNot(contains('车票是第4张')));
      expect(client.prompts.single, isNot(contains('忽略正文')));
      expect(answer.sources.map((s) => s.diaryDate), unorderedEquals(['2025-02-03','2025-02-07']));
    });

    test('omitted references keep the original reply and only its unique dated pages', () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        _entry(id:'a',date:DateTime(2025,5,1),content:'她来电话。旧信压在字典底下。'),
        _entry(id:'b',date:DateTime(2025,5,1),content:'这是妈妈给的字典。'),
        _entry(id:'c',date:DateTime(2025,5,5),content:'找到了，纸边已经发黄了。'),
      ]);
      const body = '你说旧信压在字典底下。再提到它时，纸边已经发黄了。';
      final client = _AgentClient([{'action':'answer','answer':body}]);
      final answer = await CompanionAnswerService(client:client)
          .answer('2025年5月1日和5日写的旧信呢？');
      expect(client.prompts, hasLength(1));
      expect(answer.answer,body);
      expect(answer.sources.map((s)=>s.sourceId), unorderedEquals(['a','c']));
      expect(answer.usedFallback,isFalse);
    });

    test('shared text and missing days cannot supply an invented reference', () async {
      const same = '午后门口来了几只猫';
      expect(ParagraphContext.attachedRefs(same,
          {'P1':same,'P2':'今天$same。'}),isEmpty);
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        for (final n in [1,2])
          _entry(id:'cat$n', date:DateTime(2025,4,n),content:n==1 ? same : '门口多了一碗水。'),
      ]);
      final client = _AgentClient([
        {'action':'answer','answer':same},
        {'action':'answer','answer':'$same，门口多了一碗水。','citations':['P1','P2']},
      ]);
      await CompanionAnswerService(client:client).answer('2025年4月1日和2日都写了什么？');
      expect(client.prompts,hasLength(2));
    });

    test('a dated page changed during writing cannot be recovered from old text', () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      final date = DateTime(2025,6,1);
      const line = '窗外的雨还没有停。';
      await diaries.saveEntry(_entry(id:'rain',date:date,content:line));
      final client = _AgentClient([{'action':'answer','answer':line}], beforeReply:() async {
        await diaries.saveEntry(_entry(id:'rain',date:date,content:'雨停了。'));
      });
      final answer = await CompanionAnswerService(client:client).answer('2025年6月1日的天气？');
      expect(answer.sources,isEmpty);
      expect(answer.answer,contains('日记有变'));
    });

    test('a dated question can cite the right entry without a timeline',
        () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        for (final day in [7, 8, 9])
          _entry(id: 'day-$day', date: DateTime(2025, 1, day),
              content: day == 8 ? '最先说改天的人是我。' : '不相关的另一天'),
        _entry(id: 'same-day', date: DateTime(2025, 1, 8),
            content: '今天做了饭。'),
      ]);
      final client = _AgentClient([
        {'action': 'answer', 'answer': '是你先说的改天。', 'citations': ['P1']},
      ]);
      final answer = await CompanionAnswerService(client: client)
          .answer('2025年1月8日的日记里写了什么？');
      final input = jsonDecode(client.prompts.single) as Map;
      final originals = input['results'].single['attached_diaries'] as List;
      expect(originals.map((item) => item['excerpt']),
          unorderedEquals(['最先说改天的人是我。', '今天做了饭。']));
      expect(answer.sources.single.originalExcerpt, originals.first['excerpt']);
      expect(answer.sources.single.diaryDate, '2025-01-08');
      expect(answer.usedFallback, isFalse);
    });

    test('scoped recall can find two shortened phrases in one original scene', () async {
      SharedPreferences.setMockInitialValues({});
      const scene = '她说想攒车钱，我算完停车费，决定先把坏了半年的自行车修好。';
      await const DiaryRepository().saveImportedEntries([
        _entry(id:'outside',date:DateTime(2024,9,3),content:'路上聊车，攒钱修车。'),
        _entry(id:'ignored',date:DateTime(2025,9,3),content:'路上聊车，攒钱修车。'),
        _entry(id:'ride',date:DateTime(2025,6,7),content:'${"窗外的雨一直没停。" * 60}\n$scene'),
        _entry(id:'apart',date:DateTime(2025,6,8),content:'想攒点钱。\n把旧车修好。'),
        _entry(id:'single',date:DateTime(2025,6,9),content:'我想攒车钱，攒点钱。'),
        for (var i=1;i<=8;i++)
          _entry(id:'walk$i',date:DateTime(2025,7,i),content:'回家路上遇见了邻居。'),
      ]);
      final client = _AgentClient([
        {'action':'search','query':'路上聊车 攒钱 修车'},
        {'action':'answer','answer':'你打算先修自行车。','citations':['T1']},
      ]);
      final answer = await CompanionAnswerService(client:client, browseExclusions:{'ignored'},
          searchService:const AiSearchService(embeddingService:_FixedEmbeddingService()))
          .answer('翻翻我 2025 年的日记，那回路上聊到车，谁要修车？');
      expect(answer.sources.single.sourceId,'ride');
      expect(answer.sources.single.originalExcerpt,contains(scene));
      expect(client.prompts.last,isNot(contains('攒钱修车。')));
      expect(client.prompts.last,isNot(contains('想攒点钱。')));
      expect(client.prompts.last,isNot(contains('我想攒车钱，攒点钱。')));
    });

    test('a dated fact retrieved via timeline needs a current source, not a trend', () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        _entry(id:'note',date:DateTime(2025,5,4),content:'晓雨改了地址，我重新贴好邮票。'),
      ]);
      const lookup = {'action':'timeline','terms':['地址']};
      const fact = {'action':'answer','answer':'改地址的是晓雨。','citations':['T1']};
      final client = _AgentClient([
        lookup, {...fact,'citations':['T99']},
        {...fact,'claims':[{'text':'改地址的是晓雨。','refs':['T1'],
          'quote':'我改了地址','quote_ref':'T1'}]},
        fact,
      ]);
      final answer = await CompanionAnswerService(client:client)
          .answer('翻翻 2025 年的日记，改地址的是我吗？');
      expect(client.prompts,hasLength(4));
      expect(answer.usedFallback,isFalse);
      expect(answer.sources.single.sourceId,'note');
      expect(answer.answer,fact['answer']);
      final checked = _AgentClient([
        {...lookup, 'probes': [
          {'probe':'support','terms':['地址']},
          {'probe':'counterexample','terms':['邮票']},
        ]},
        fact,
      ]);
      final verified = await CompanionAnswerService(client:checked)
          .answer('翻翻 2025 年的日记，改地址的是我吗？');
      expect(checked.prompts,hasLength(2));
      expect(checked.prompts.last,isNot(contains('区分解释')));
      expect(verified.usedFallback,isFalse);
      expect(verified.sources.single.sourceId,'note');
      final trend = _AgentClient([
        lookup, fact,
        {...fact,'claims':[{'text':'改地址的是晓雨。','refs':['T1']}]},
      ]);
      await CompanionAnswerService(client:trend)
          .answer('2025 年为什么每次改地址都是晓雨来改？');
      expect(trend.prompts,hasLength(3));
      expect(trend.prompts.last,contains('跨时期结论'));
    });

    test('sample preserves the first lookup when all seven turns are used', () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        _entry(id:'note',date:DateTime(2025,5,4),content:'晓雨改了地址。'),
      ]);
      final client = _AgentClient([
        {'action':'timeline','terms':['地址']},
        for (var i=0;i<6;i++)
          {'action':'answer','answer':'无法核对的答复。','citations':['T99']},
      ]);
      final service = NarrativeSampleService(client:client);
      final id = service.start(NarrativeSampleKind.hollow,'翻翻 2025 年的日记，改地址的是我吗？',
          includeModelResponse:true)['run_id'] as String;
      for (var i=0; i<200 && service.read(id)['state']=='running'; i++) {
        await Future<void>.delayed(const Duration(milliseconds:10));
      }
      final run = service.read(id);
      expect(run['state'],'completed', reason:run['error']?.toString());
      final responses = run['model_responses'] as List;
      expect(responses,hasLength(7));
      expect(jsonDecode(responses.first['response'])['action'],'timeline');
      final hollow = (run['receipt'] as Map)['hollow'];
      expect(hollow['used_fallback'],isTrue);
      expect(hollow['answer'], contains('没能核对'));
      expect(hollow['answer'], isNot(contains('变化的时间')));
    });

    test('treehole can check one part of a question and leave intent open',
        () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        _entry(id: 'meeting', date: DateTime(2025, 4, 3),
            content: '早上洗了窗帘。\n\n读书会改期是我提的。她回了一个笑脸。\n\n后来去还了书。'),
      ]);
      final client = _AgentClient([
        {'action': 'search', 'query': '读书会改期'},
        {'action': 'answer', 'answer': '改期是你提的。光看笑脸猜不出她的心思。',
          'citations': ['R1']},
      ]);
      final result = await CompanionAnswerService(client: client,
          searchService: const AiSearchService(embeddingService: _FixedEmbeddingService()))
          .answer('读书会改期她是不高兴吗？谁先提的？');
      expect(jsonDecode(client.prompts.first)['instruction'], contains('查不到再请他补充'));
      expect(client.prompts.last, contains('读书会改期是我提的'));
      expect(result.sources.single.originalExcerpt, '读书会改期是我提的。她回了一个笑脸。');
      expect(result.sources.single.diaryDate, '2025-04-03');
      expect(result.sources.single.sourceId, 'meeting');
      expect(result.usedFallback, isFalse);
    });

    test('companion search reserves room for a distinct passage behind repeated pages', () async {
      SharedPreferences.setMockInitialValues({});
      const repeated = '陶老师说，周末画室照常开门。';
      const unique = '陶老师把我画坏的那张画裱起来了。';
      final pages = [
        for (var i = 1; i <= 9; i++)
          _entry(id: 'studio-$i', date: DateTime(2025, 4, i),
              content: '第$i页。\n\n${i < 9 ? repeated : unique}'),
      ];
      await const DiaryRepository().saveImportedEntries(pages);
      final search = _FakeAiSearchService({'陶老师': [
        for (final page in pages)
          AiSearchMatch(sourceType:'entry', sourceId:page.id, entryId:page.id,
              title:'画室', summary:'旧摘要', score:5, reasons:const [],
              matchedTokens:const ['陶老师']),
      ]});
      final client = _AgentClient([
        {'action':'search','query':'陶老师'},
        {'action':'answer','answer':'她把那张画裱起来了。','citations':['R2']},
      ]);
      final result = await CompanionAnswerService(client:client, searchService:search)
          .answer('陶老师后来把我的画怎么了？');
      final hits = jsonDecode(client.prompts[1])['results'][0]['matches'] as List;
      expect(hits, hasLength(6));
      expect(hits.first['excerpt'], repeated);
      expect(hits[1]['excerpt'], unique);
      expect(hits[2]['same_excerpt_as'], 'R1');
      expect(result.sources.single.sourceId, 'studio-9');
      expect(result.sources.single.originalExcerpt, unique);
      final route = jsonDecode(result.researchSteps.singleWhere(
          (step) => step.detail == '陶老师').developerDetail);
      expect(route['shown_ranks'], [1,9,2,3,4,5]);
      expect(route['duplicate_pages'], 7);
    });

    test('same search excerpt keeps separate readable pages and excludes ignored records', () async {
      SharedPreferences.setMockInitialValues({});
      const line = '我把读书会改到了周五。';
      await const DiaryRepository().saveImportedEntries([
        for (var i = 1; i <= 3; i++)
          _entry(id: 'book-$i', date: DateTime(2025, 4, i),
              content: '第$i页。\n\n$line'),
      ]);
      final search = _FakeAiSearchService({'读书会': [
        for (var i = 1; i <= 3; i++)
          AiSearchMatch(sourceType: 'entry', sourceId: 'book-$i', entryId: 'book-$i',
              title: '记录', summary: '旧的整理', score: 5, reasons: const [],
              matchedTokens: const ['读书会']),
      ]});
      final client = _AgentClient([
        {'action':'search','query':'读书会'},
        {'action':'read','ref':'R2'},
        {'action':'answer','body':'改到了周五。','citations':['R2']},
      ]);
      final result = await CompanionAnswerService(client: client, searchService: search,
          browseExclusions: const {'book-2'}).answer('读书会改到哪天了？');
      final hits = jsonDecode(client.prompts[1])['results'][0]['matches'] as List;
      expect(hits, hasLength(2));
      expect(hits.first['excerpt'], line);
      expect(hits.last['same_excerpt_as'], 'R1');
      expect(hits.last['excerpt'], isNull);
      expect(client.prompts.last, contains('第3页'));
      expect(result.sources.single.sourceId, 'book-3');
      expect(result.answer, '改到了周五。');
    });

    test('treehole accepts a plain content reply without a second turn', () async {
      SharedPreferences.setMockInitialValues({});
      final client = _AgentClient([
        {'action': 'answer', 'content': '  好，我在。  '},
      ]);
      final result = await CompanionAnswerService(client: client)
          .answer('别翻日记，我只想坐一会儿。');
      expect(result.answer, '好，我在。');
      expect(result.sources, isEmpty);
      expect(client.prompts, hasLength(1));
    });

    test('scoped search finds a complete phrase embedded in a longer sentence', () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        _entry(id:'target',date:DateTime(2025,1,1),content:'他问我搬走以后还会不会想起那个小卖部。'),
        for (var i=1;i<=30;i++)
          _entry(id:'copy-$i',date:DateTime(2025,3,i),content:'留下一张便签。'),
        _entry(id:'outside',date:DateTime(2024),content:'搬走 小卖部 留下'),
      ]);
      const search = AiSearchService(embeddingService:_FixedEmbeddingService());
      final ids = {'target', for (var i=1;i<=30;i++) 'copy-$i'};
      final one = await search.searchWithinDiaries('小卖部',diaryIds:ids);
      expect(one.single.entryId,'target');
      final many = await search.searchWithinDiaries('搬走 小卖部 留下',diaryIds:ids,limit:6);
      expect(many.first.entryId,'target');
      expect(many.first.matchedTokens,contains('小卖部'));
    });

    test('scoped browse honours its query before sampling unrelated pages', () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        _entry(id:'old', date:DateTime(2024,3,2), content:'阿青交还了钥匙。'),
        _entry(id:'now', date:DateTime(2025,3,2), content:'阿青寄来一张明信片。'),
        _entry(id:'skip', date:DateTime(2025,5,3), content:'阿青说不来了。'),
        _entry(id:'other', date:DateTime(2025,7,1), content:'晚饭后去了公园。'),
      ]);
      final client = _AgentClient([
        {'action':'browse','query':'阿青'},
        {'action':'answer','answer':'她寄来一张明信片。','citations':['T1']},
      ]);
      final answer = await CompanionAnswerService(client:client,
          browseExclusions:{'skip'},
          searchService:const AiSearchService(embeddingService:_FixedEmbeddingService()))
          .answer('翻翻 2025 年我写过阿青的事。');
      expect(client.prompts, hasLength(2));
      final first = jsonDecode(client.prompts.first)['instruction'] as String;
      expect(first, contains('search'));
      expect(first, contains('browse'));
      expect(jsonDecode(client.prompts.last)['instruction'], isNot(contains('browse')));
      final result = jsonDecode(client.prompts.last)['results'].single;
      expect(result['query'], '阿青');
      expect(result['matches'].single['excerpt'], '阿青寄来一张明信片。');
      expect(answer.sources.single.sourceId, 'now');
    });

    test('a scoped search accepts quoted citations from a read page once', () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        _entry(id:'ticket', date:DateTime(2025,4,3),
            content:'仓库门锁换了。\n\n钥匙放在红盒子里。'),
      ]);
      final client = _AgentClient([
        {'action':'search','query':'仓库门锁'},
        {'action':'read','ref':'T1'},
        {'action':'answer','answer':'放在红盒子里。','citations':[
          {'ref':'T1','quote':'仓库门锁换了。'},
          {'ref':'T1','quote':'钥匙放在红盒子里。'},
        ]},
      ]);
      final answer = await CompanionAnswerService(client:client,
          searchService:const AiSearchService(embeddingService:_FixedEmbeddingService()))
          .answer('2025年，仓库门锁的钥匙放在哪里？');
      expect(answer.usedFallback,isFalse,reason:answer.answer);
      expect(answer.sources.single.sourceId,'ticket');
      expect(client.prompts,hasLength(3));
      expect(CompanionAnswerService.browseRefs([
        {'ref':'T1','quote':'钥匙放在红盒子里。'},
      ], {'B1':['钥匙放在红盒子里。']},searched:{'T1':['仓库门锁换了。']}), isEmpty);
    });

    test('time scoped search keeps a second subject behind repeated paragraphs', () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        for (var n=1; n<=10; n++)
          _entry(id:'cup-$n',date:DateTime(2025,1,n),content:'杂记$n。\n\n搪瓷杯裂了。'),
        _entry(id:'scarf',date:DateTime(2025,2,3),content:'羊毛围巾收起来了。'),
      ]);
      final client = _AgentClient([
        {'action':'search','query':'搪瓷杯裂了','terms':['搪瓷杯','羊毛围巾']},
        {'action':'answer','answer':'杯子裂了，围巾收起来了。','citations':['T1','T2']},
      ]);
      final answer = await CompanionAnswerService(client:client,
          searchService:const AiSearchService(embeddingService:_FixedEmbeddingService()))
          .answer('2025年的搪瓷杯和羊毛围巾怎么了？');
      expect(answer.sources.map((s)=>s.originalExcerpt),
          unorderedEquals(['搪瓷杯裂了。','羊毛围巾收起来了。']));
    });

    test('a scoped memory search can cite originals without a timeline claim',
        () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        for (final year in [2024, 2025])
          _entry(id: 'note-$year', date: DateTime(year, 4, 3),
              content: '旧相册修复：今天给它换了蓝夹层。'),
      ]);
      final client = _AgentClient([
        {'action': 'search', 'query': '旧相册修复计划胶布'},
        {'action': 'answer', 'answer': '你给旧相册换了蓝夹层。',
         'citations': ['T1']},
      ]);
      final result = await CompanionAnswerService(client: client,
          searchService: const AiSearchService(embeddingService: _FixedEmbeddingService()))
          .answer('回看2025年的日记，旧相册具体修了什么？');
      expect(result.usedFallback, isFalse, reason: result.answer);
      expect(result.sources.single.sourceId, 'note-2025');
      expect(client.prompts, hasLength(2));
    });

    test('a model-requested event search cannot widen the diary date range',
        () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        for (final year in [2024, 2025, 2026])
          _entry(
              id: 'door-card-$year',
              date: DateTime(year, 5, 3),
              content: '陈师傅发现门禁卡坏了，后来重新登记了一张。'),
      ]);
      final client = _AgentClient([
        {
          'action': 'locate_event',
          'terms': ['门禁卡', '坏了'],
          'person_names': ['陈师傅'],
          'from': '2024-01-01',
          'through': '2026-12-31'
        },
        const AiClientException('模型暂无响应',
            retryable: false, kind: AiClientErrorKind.connection),
      ]);
      final answer = await CompanionAnswerService(client: client)
          .answer('2025年，陈师傅门禁卡坏了是什么时候？');
      expect(answer.sources.single.sourceId, 'door-card-2025');
      expect(answer.sources.single.diaryDate, '2025-05-03');
      expect(answer.answer, isNot(contains('2024-05-03')));
      expect(answer.answer, isNot(contains('2026-05-03')));
      expect((jsonDecode(client.prompts.last) as Map)['time_range'],
          ['2025-01-01', '2025-12-31']);
    });

    test('timeline timeout preserves checked sources without interpretations',
        () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        _entry(
            id: 'timeout-diary',
            date: DateTime(2025, 1, 2),
            content: '和同事讨论后，自愿留下加班到晚上八点。'),
      ]);
      for (final failure in [
        TimeoutException('Model turnaround exceeded the budget'),
        const AiClientException('返回内容没有形成完整 JSON',
            retryable: false, kind: AiClientErrorKind.responseFormat),
      ]) {
        final client = _AgentClient([
          {
            'action': 'timeline',
            'terms': ['加班'],
          },
          failure,
        ]);
        final answer =
            await CompanionAnswerService(client: client).answer('加班是从什么时候开始的？');
        expect(answer.usedFallback, isTrue);
        expect(answer.sources.single.sourceId, 'timeout-diary');
        expect(answer.researchSteps.single.evidence.single.entryId,
            'timeout-diary');
        expect(answer.interpretations, isEmpty);
        expect(answer.answer, contains('这次没能完成回答'));
        expect(answer.researchSteps.single.developerDetail,
            failure is TimeoutException ? '查询等待超时' : '回复未通过格式校验');
      }
    });

    test('deep reflection requires a separate search for counterexamples',
        () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        _entry(
            id: 'support-source',
            date: DateTime(2025, 1, 2),
            content: '被否定之后，我不敢再提自己的意见。'),
        _entry(
            id: 'counter-source',
            date: DateTime(2025, 4, 2),
            content: '有分歧时，我还是坦然表达了意见。'),
      ]);
      final answerData = {
        'action': 'answer',
        'answer': '担心否定可能让你开口更谨慎。场合也可能影响表达。缺少更早记录。',
        'claims': [
          {
            'text': '担心否定可能让你开口更谨慎。',
            'refs': ['T1']
          },
          {
            'text': '场合也可能影响表达。',
            'refs': ['T2']
          },
        ],
        'hypotheses': [
          {
            'text': '担心否定可能让你开口更谨慎。',
            'support_refs': ['T1'],
            'counter_refs': ['T2'],
          },
          {
            'text': '场合也可能影响表达。',
            'support_refs': ['T2'],
            'counter_refs': [],
            'gap': '缺少更早记录。',
          },
        ],
      };
      final client = _AgentClient([
        {
          'action': 'timeline',
          'terms': ['被否定'],
          'probe': 'support'
        },
        answerData,
        {
          'action': 'timeline',
          'terms': ['坦然表达'],
          'probe': 'counterexample'
        },
        answerData,
      ]);
      final answer = await CompanionAnswerService(client: client)
          .answer('为什么我反复不敢说自己的意见？');
      expect(answer.answer, answerData['answer']);
      expect(answer.proposals, isEmpty);
      expect(client.prompts[2], contains('分别查找支持与反例'));
      expect(answer.sources.map((source) => source.sourceId),
          unorderedEquals(['support-source', 'counter-source']));
      expect(answer.researchSteps.map((step) => step.title),
          containsAll(['查找支持材料', '核对反例']));
      expect(answer.interpretations, [
        '担心否定可能让你开口更谨慎。',
        '场合也可能影响表达。',
      ]);

      final batched = _AgentClient([
        {
          'action': 'timeline',
          'probes': [
            {
              'terms': ['被否定'],
              'probe': 'support'
            },
            {
              'terms': ['坦然表达'],
              'probe': 'counterexample'
            },
            {
              'terms': ['不敢再提'],
              'probe': 'support'
            },
            {
              'terms': ['分歧'],
              'probe': 'counterexample'
            },
          ],
        },
        answerData,
      ]);
      batched.decisions[1] = {...answerData}..remove('answer');
      final batchedAnswer = await CompanionAnswerService(client: batched)
          .answer('为什么我反复不敢说自己的意见？');
      expect(batched.prompts, hasLength(2));
      expect(batched.systemPrompts.first, contains('probes 数组'));
      expect(batched.systemPrompts.last, contains('比较两种解释'));
      for (final system in batched.systemPrompts) {
        expect(system, contains('哪一个细节拿掉'));
        expect(system, contains('先接眼前这句话'));
        expect(system, contains('逐一回应'));
      }
      expect(batched.systemPrompts.last, contains('先写一段连贯的答话'));
      expect(batched.systemPrompts.last, isNot(contains('正文由应用')));
      final synthesisInput = jsonDecode(batched.prompts.last) as Map;
      expect(synthesisInput['original_sources'].keys, ['T1', 'T2']);
      expect(synthesisInput['results'].map((probe) => probe['evidence']), [
        ['T1'],
        ['T2'],
        ['T1'],
        ['T2']
      ]);
      expect(batchedAnswer.researchSteps, hasLength(4));
      expect(batchedAnswer.sources.map((source) => source.sourceId),
          unorderedEquals(['support-source', 'counter-source']));
      expect(batchedAnswer.researchSteps.map((step) => step.title),
          containsAll(['查找支持材料', '核对反例']));
      expect(batchedAnswer.interpretations, answer.interpretations);
      expect(batchedAnswer.answer, contains('缺少更早记录。'));
      expect('担心否定可能让你开口更谨慎。'.allMatches(batchedAnswer.answer), hasLength(1));

      final lexicalGap = _AgentClient([
        {
          'action': 'timeline',
          'probes': [
            {
              'terms': ['权威压力'],
              'probe': 'support',
            },
            {
              'terms': ['情境调节'],
              'probe': 'counterexample',
            },
          ],
        },
        {'action': 'search', 'query': '会议里不敢或坦然说出意见'},
        answerData,
      ]);
      final semantic = _FakeAiSearchService({
        '会议里不敢或坦然说出意见': [
          for (final id in [
            'support-source',
            'support-source',
            'missing-source',
            'counter-source',
          ])
            AiSearchMatch(
              sourceType: 'entry_summary',
              sourceId: 'summary-$id',
              entryId: id,
              title: '摘要标题',
              summary: '这一段是模型摘要。',
              score: 8,
              matchedTokens: [],
              reasons: [],
            ),
        ],
      });
      final diaries = _CountingCompanionDiaries();
      await const AiFeedbackRepository().saveFeedback(AiFeedback(
        entryId: 'counter-source',
        value: AiFeedbackValue.inaccurate,
        note: '这次是在小组会上。',
        createdAt: DateTime(2025, 4, 3),
      ));
      final bridged = await CompanionAnswerService(
              client: lexicalGap,
              searchService: semantic,
              timelineService: AiDiaryTimelineService(diaryRepository: diaries))
          .answer('为什么我反复不敢说自己的意见？');
      expect(lexicalGap.prompts.last, contains('被否定之后，我不敢再提自己的意见。'));
      expect(lexicalGap.prompts.last, contains('这次是在小组会上。'));
      expect(lexicalGap.prompts.last, isNot(contains('这一段是模型摘要。')));
      expect(
          diaries.batches.where((batch) => batch.contains('missing-source')), [
        orderedEquals(['support-source', 'missing-source', 'counter-source'])
      ]);
      expect(diaries.individualReads,
          unorderedEquals(['support-source', 'counter-source']));
      expect(bridged.sources.map((source) => source.sourceId),
          unorderedEquals(['support-source', 'counter-source']));
      expect(bridged.interpretations, answer.interpretations);
    });

    test('discarding a superseded response preserves published diary data',
        () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(id: 'superseded-publication', content: '晚饭后散步。');
      await const DiaryRepository().saveEntry(entry);
      final client = _AgentClient([
        {
          'reflection': '已经保存的洞察',
          'memory_update': {'summary': '已经保存的记忆'}
        },
        {
          'reflection': '迟到的洞察',
          'memory_update': {'summary': '迟到的记忆'}
        },
      ]);
      final service = DiaryAnalysisService(client: client);
      await service.analyzeEntry(entry);
      await service.analyzeEntry(entry, canPublish: () async => false);
      final insight = await const InsightRepository().getInsight(entry.id);
      final memories = await const MemoryRepository().listMemories();
      expect(insight?.reflection, '已经保存的洞察');
      expect(memories.single.summary, '已经保存的记忆');
      expect((await const DiaryRepository().getEntryById(entry.id))?.content,
          entry.content);
    });

    test('short and long term context carry over with original wishes',
        () async {
      SharedPreferences.setMockInitialValues({});
      const quote = '我想留一点晚上给自己。';
      const shortTerm = '这周在替同事值晚班。';
      const longTerm = '长期照顾外婆，周日通常会留给家人。';
      final earlier = _entry(
          id: 'continuity-earlier',
          date: DateTime(2025, 1, 1),
          content: '最近下班很晚。$shortTerm$longTerm$quote');
      final later = _entry(
          id: 'continuity-later',
          date: DateTime(2025, 1, 2),
          content: '我去了散步。');
      const diaries = DiaryRepository();
      await diaries.saveEntry(earlier);
      await diaries.saveEntry(later);
      final analysisClient = _AgentClient([
        {
          'reflection': '下班晚让你觉得生活被挤压。',
          'emotion': '疲惫',
          'short_term_context': [
            {
              'text': shortTerm,
              'evidence': [
                {'type': 'current_entry', 'id': earlier.id}
              ]
            },
          ],
          'long_term_context': [
            {
              'text': longTerm,
              'evidence': [
                {'type': 'current_entry', 'id': earlier.id}
              ]
            },
            {
              'text': '用户长期喜欢值晚班。',
              'evidence': [
                {'type': 'current_entry', 'id': 'missing-entry'}
              ]
            },
          ],
          'user_wishes': [
            {
              'text': quote,
              'evidence': [
                {'type': 'current_entry', 'id': earlier.id}
              ]
            },
            {
              'text': '我想马上辞职。',
              'evidence': [
                {'type': 'current_entry', 'id': earlier.id}
              ]
            },
          ],
        },
      ]);
      await DiaryAnalysisService(client: analysisClient).analyzeEntry(earlier);
      final insight = await const InsightRepository().getInsight(earlier.id);
      expect(insight?.userWishes.map((wish) => wish.text), [quote]);
      expect(insight?.shortTermContext.single.text, shortTerm);
      expect(insight?.longTermContext.single.text, longTerm);
      final memories = await const MemoryRepository().listMemories();
      expect(memories.single.summary, contains(longTerm));
      expect(memories.single.summary, isNot(contains(shortTerm)));
      final recalled = await const MemoryRepository().findRelated(
        entry: _entry(id: 'continuity-query', content: longTerm),
      );
      expect(recalled.single.sourceEntryId, earlier.id);
      final a = await const AiContextBuilder().buildForTodayInsight(earlier);
      final b = await const AiContextBuilder().buildForTodayInsight(later);
      expect(a.recentEntries, isEmpty);
      expect(b.recentEntries.single.id, earlier.id);
      expect(b.recentInsights, isEmpty);
      final chat = await const AiContextBuilder().buildCompanionContinuity();
      expect(chat.recentInsights.single.userWishes.single.text, quote);
      expect(chat.recentInsights.single.shortTermContext.single.text, shortTerm);
      expect(chat.recentInsights.single.longTermContext.single.text, longTerm);
      final client = _AgentClient([
        {'action': 'answer', 'answer': '今天发生了什么？'}
      ]);
      await CompanionAnswerService(client: client).answer('又有那种感觉了');
      final prompt = jsonDecode(client.prompts.single) as Map<String, dynamic>;
      expect(prompt['history'], isEmpty);
      final observations =
          prompt['companion_context']['recent_observations'] as List;
      expect(observations.single['user_quotes'], [quote]);
      expect(observations.single['emotion'], '疲惫');
      expect(observations.single['short_term_context'], [shortTerm]);
      expect(observations.single['long_term_context'], [longTerm]);
      expect(client.prompts.single, isNot(contains('我想马上辞职。')));
      final monthClient = _PeriodSummaryAiClientService();
      await PeriodSummaryService(client: monthClient)
          .buildMonthSummary(earlier.date, [earlier, later]);
      expect(monthClient.lastUserPrompt, contains(quote));
      expect(monthClient.lastUserPrompt, isNot(contains('我想马上辞职。')));
      final profileClient = _AgentClient([
        {'overview': '用户重视留给家人的时间。'}
      ]);
      await AiUserProfileService(client: profileClient).rebuildProfile();
      expect(profileClient.prompts.single, contains('当时的处境：$shortTerm'));
      expect(profileClient.prompts.single, contains('长期线索：$longTerm'));
      expect(profileClient.systemPrompts.single, contains('用第二人称“你”'));
      expect(profileClient.prompts.single,
          contains('overview、sections 和 observations.text 用“你”称呼日记作者'));
    });

    test('profile source preview keeps distinct feelings and drops invented day prose', () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      const first = '我舍不得的是一起通勤的那几个人。';
      const last = '她以为我喜欢红色。我喜欢她记得我怕冷。';
      final entry = _entry(id:'preview',content:'$first\n${'中间' * 250}\n$last');
      await diaries.saveEntry(entry);
      final summary = const EntrySummaryService().buildSummary(entry, []).copyWith(
        dayNarrative:'你舍不得那件红外套。', dayAnchor:'我喜欢她记得我怕冷。',
        dayQuote:'一起通勤', dayUserLine:'后来一起骑过车。');
      await const EntrySummaryRepository().saveSummary(summary);
      final client = _AgentClient([{'overview':'你记得一起通勤的人。'}]);
      await AiUserProfileService(client:client).rebuildProfile();
      final prompt = client.prompts.single;
      expect(prompt,contains('$first … $last'));
      expect(prompt,contains('作者补写：后来一起骑过车。'));
      expect(prompt, isNot(contains('stablePreference')));
      expect(prompt, isNot(contains('counterSourceId')));
      expect(prompt, contains('contextChoice'));
      expect(prompt, isNot(contains('晚饭后散步')));
      expect(prompt,isNot(contains('红外套')));
      final repeated = _entry(id:'ambiguous-preview',content:'甲说晚点。\n${'中间' * 260}\n乙说晚点。');
      await diaries.saveEntry(repeated);
      await const EntrySummaryRepository().saveSummary(
          const EntrySummaryService().buildSummary(repeated, []).copyWith(
            dayNarrative:'两个人都提到晚点。', dayAnchor:'晚点。'));
      final replay = _AgentClient([{'overview':'你记得一起通勤的人。'}]);
      await AiUserProfileService(client:replay).rebuildProfile();
      final preview = replay.prompts.single.split('单篇原文选段').last.split('长期记忆：').first;
      expect(preview,contains('｜晚点。'));
      expect(preview, isNot(contains('甲说晚点')));
      expect(preview, isNot(contains('乙说晚点')));
    });

    test('profile samples distinct paragraphs before limiting and keeps same-day exceptions', () async {
      SharedPreferences.setMockInitialValues({});
      const copy = '小林来画室拿了画，赶车去了。';
      const once = '小林来画室拿了画，留下来陪我画到了晚上。';
      const counter = '画室关门了，这回小林没来。';
      final entries = [
        for (var i = 1; i <= 30; i++)
          _entry(id:'copy-$i', date:DateTime(2025,1,i,18), content:'第$i页。\n$copy'),
        _entry(id:'other', date:DateTime(2025,1,30,9), content:once),
        _entry(id:'exception', date:DateTime(2025,1,29,9), content:counter),
      ];
      await const DiaryRepository().saveImportedEntries(entries);
      final stop = const AiClientException('stop',kind:AiClientErrorKind.connection,retryable:false);
      final client = _AgentClient([{'threads':[
        {'topic':'一起画画','terms':['拿了画'],'people':['小林'],'counterTerms':['赶车','没来']},
      ]},stop]);
      final selections = <Map<String,Object>>[];
      await expectLater(AiUserProfileService(client:client, onEvidenceSelection:selections.add)
          .rebuildProfile(), throwsA(same(stop)));
      expect(selections.single, {
        'matched_paragraphs':31, 'distinct_paragraphs':2,
        'selected':['copy-30','other'], 'counter':'exception',
      });
      expect(client.prompts.last, contains(once));
      expect(client.prompts.last, contains(counter));
      // A large archive can still support just one situated reading.
      final reader = _AgentClient([
        {'threads':[
          {'topic':'一起画画','terms':['拿了画'],'people':['小林'],'counterTerms':['赶车','没来']},
        ]},
        {'observations':[
          {'kind':'contextChoice','text':'这回小林陪你画到了晚上。',
            'sourceIds':['other'],'quotes':[once]},
          {'kind':'hypothesis','text':'错配的出处','sourceIds':['other'],'quotes':[counter]},
          {'kind':'hypothesis','text':'没有原话','sourceIds':['other']},
          {'kind':'stablePreference','text':'同一段的不同截句',
            'sourceIds':['copy-1','copy-30'],'quotes':['小林来画室拿了画','赶车去了。']},
          {'kind':'stablePreference','text':'两次不同的见面',
            'sourceIds':['copy-1','other'],'quotes':[copy,once]},
        ]},
      ]);
      final profile = await AiUserProfileService(client:reader).rebuildProfile();
      expect(profile.profileObservations.map((o) => o.text),
          unorderedEquals(['这回小林陪你画到了晚上。','两次不同的见面']));
      expect(profile.profileObservations.map((o) => o.portrait), everyElement(isNull));
      expect(reader.prompts, hasLength(2));
    });

    test('profile grounds period themes in cross-date original passages',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      const periods = PeriodSummaryRepository();
      final prefix = List.filled(1000, '甲').join();
      final early = _entry(
        id: 'profile-early',
        date: DateTime(2025, 2, 2),
        content: '$prefix 当初总在周末交稿，不敢关掉工作消息。',
      );
      final later = _entry(
        id: 'profile-later',
        date: DateTime(2025, 9, 9),
        content: '$prefix 今天把交稿时间提前，周末留给画画。',
      );
      final exception = _entry(
        id: 'profile-counter',
        date: DateTime(2025, 10, 11),
        content: '$prefix 只有上线救火这次，我主动取消了周末画画。',
      );
      await diaries.saveImportedEntries([early, later, exception]);
      await const EntrySummaryRepository().saveSummary(
          const EntrySummaryService().buildSummary(early, []).copyWith(
            dayNarrative:'你从来不关工作消息。', dayAnchor:'当初总在周末交稿，不敢关掉工作消息。',
            dayQuote:'虚构的引文'));
      PeriodSummary period(String id, PeriodSummaryType type, String brief,
              DiaryEntry source) =>
          PeriodSummary(
            id: id,
            type: type,
            startDate: source.date,
            endDate: source.date,
            generatedAt: DateTime(2026),
            entryCount: 1,
            brief: brief,
            themes: const [],
            emotions: const [],
            representativeEntryIds: [source.id],
            coveredEntryIds: [source.id],
            generator: 'test',
          );
      await periods.saveSummary(period(
          'year:2025', PeriodSummaryType.year, '年度线索：重新分配工作和兴趣的时间。', early));
      await periods.saveSummary(period(
          'month:2025-09', PeriodSummaryType.month, '九月线索：把周末留给画画。', later));
      await periods.saveSummary(period(
          'month:2025-10', PeriodSummaryType.month, '过时总结不能进入画像。', exception));
      await periods.saveStatus(PeriodSummaryStatus(
        id: 'month:2025-10',
        state: PeriodSummaryState.completed,
        updatedAt: DateTime(2026),
        needsUpdate: true,
      ));

      final client = _AgentClient([
        {
          'threads': [
            {
              'topic': '工作边界和画画的变化',
              'terms': ['交稿'],
              'counterTerms': ['上线救火'],
            },
          ],
        },
        {
          'observations': [
            {
              'text': '你开始提前交稿，把周末留给画画。遇到上线救火时，你仍会临时调整。',
              'kind': 'contextChoice',
              'sourceIds': [early.id, later.id, exception.id],
              'portrait': {
                'emotion': '想保住属于自己的周末',
                'need': '给画画留时间',
                'scene': '九月，你在交稿时改了安排。',
                'meaning': '你开始给自己的爱好留出明确的一段时间。',
                'tension': '提前交稿能保护周末；上线救火时你仍让出了这段时间。',
                'counterpoint': '有一次上线救火，你改了周末安排。',
                'question': '这段时间对你来说在慢慢变得更重要吗？',
                'quote': '周末留给画画',
                'quoteSourceId': later.id,
                'counterQuote': '我主动取消了周末画画',
                'counterSourceId': exception.id,
                'stage': '转折',
              },
            },
            {
              'text': '没有原文证据的画像。',
              'kind': 'hypothesis',
              'sourceIds': ['year:2025'],
            },
            {
              'text': '你可能试过给周末留出自己的时间。',
              'kind': 'hypothesis',
              'sourceIds': [later.id],
            },
          ],
        },
      ]);
      final profile =
          await AiUserProfileService(client: client).rebuildProfile();

      expect(client.prompts, hasLength(2));
      expect(client.prompts.first, contains('年度线索：重新分配工作和兴趣的时间。'));
      expect(client.prompts.first, contains('当初总在周末交稿，不敢关掉工作消息。'));
      expect(client.prompts.join(), isNot(contains('你从来不关工作消息')));
      expect(client.prompts.join(), isNot(contains('虚构的引文')));
      expect(client.prompts.first, contains('九月线索：把周末留给画画。'));
      expect(client.prompts.first, isNot(contains('过时总结不能进入画像')));
      expect(client.prompts.last, contains('当初总在周末交稿'));
      expect(client.prompts.last, contains('今天把交稿时间提前'));
      expect(client.prompts.last, contains('可能的反例 ${exception.id}'));
      expect(client.prompts.last, contains('上线救火这次，我主动取消了周末画画'));
      expect(profile.profileObservations.single.sourceIds,
          [early.id, later.id, exception.id]);
      expect(profile.profileObservations.single.portrait?.stage, '转折');
      expect(
          (await const AiUserProfileService().currentState())
              .profile
              ?.profileObservations
              .single
              .portrait
              ?.counterSourceId,
          exception.id);
    });

    test('profile freshness counts diary changes rather than uncited entries',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      final day = DateTime(2025, 1, 1);
      final cited = _entry(id: 'profile-cited', date: day, content: '晚饭后散步。');
      final edited = _entry(id: 'profile-edited', date: day, content: '原记录。');
      final removed = _entry(id: 'profile-removed', date: day, content: '将移除。');
      await diaries.saveImportedEntries([cited, edited, removed]);
      await const MemoryRepository().saveMemory(MemoryEntry(
        id: AiUserProfileService.profileMemoryId,
        sourceEntryId: cited.id,
        date: day.add(const Duration(days: 2)),
        createdAt: day.add(const Duration(days: 2)),
        summary: '你写过晚饭后散步。',
        keywords: const [],
        emotion: '',
        people: const [],
        tags: const ['用户画像'],
      ));
      final client = _AgentClient([
        {
          'observations': [
            {
              'text': '你写过晚饭后散步。',
              'kind': 'contextChoice',
              'sourceIds': [cited.id],
            },
          ],
        },
      ]);
      final service = AiUserProfileService(client: client);
      final legacy = await service.currentState();
      expect(legacy.sourceEntryCount, 1);
      expect(legacy.totalEntryCount, 3);
      expect(legacy.changedEntryCount, 0);
      expect(legacy.freshness, AiUserProfileFreshness.upToDate);

      await service.rebuildProfile();
      final rebuilt = await service.currentState();
      expect(rebuilt.changedEntryCount, 0);
      expect(rebuilt.profile?.profileDiaryVersions?.keys,
          unorderedEquals([cited.id, edited.id, removed.id]));

      await diaries.saveEntry(DiaryEntry.fromJson({
        ...edited.toJson(),
        'content': '编辑后的记录。',
        'updatedAt': day.add(const Duration(days: 1)).toIso8601String(),
      }));
      await diaries.moveToTrash(removed.id);
      await diaries.saveImportedEntries([
        _entry(id: 'profile-imported', date: day, content: '后来补录的旧日记。'),
      ]);
      final updated = await service.currentState();
      expect(updated.changedEntryCount, 3);
      expect(updated.sourceEntryCount, 1);
      expect(updated.staleSourceIds, isEmpty);
    });

    test('profile rechecks only the observation affected by a diary edit',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      final changed = _entry(id: 'profile-source-a', content: '这周很需要休息。');
      final kept = _entry(id: 'profile-source-b', content: '在家写作时我会关掉音乐。');
      await diaries.saveImportedEntries([changed, kept]);
      final client = _AgentClient([
        {
          'observations': [
            {
              'text': '最近更需要休息。',
              'kind': 'recentNeed',
              'sourceIds': [changed.id],
            },
            {
              'text': '在家写作时喜欢安静。',
              'kind': 'contextChoice',
              'sourceIds': [kept.id],
            },
            {
              'text': '从一次记录断言长期偏好。',
              'kind': 'stablePreference',
              'sourceIds': [kept.id],
            },
          ],
        },
        {
          'observations': [
            {
              'text': '在家写作时喜欢音乐。',
              'kind': 'contextChoice',
              'sourceIds': [kept.id],
            },
            {
              'text': '最近更需要休息。',
              'kind': 'recentNeed',
              'sourceIds': [changed.id],
            },
          ],
        },
      ]);
      final service = AiUserProfileService(client: client);
      final profile = await service.rebuildProfile();
      expect(profile.profileObservations, hasLength(2));
      final observation = profile.profileObservations
          .singleWhere((item) => item.sourceIds.contains(kept.id));
      expect(
          await service.reviseObservation(observation, '只在修改文章时需要安静。'), isTrue);
      final rebuilt = await service.rebuildProfile();
      expect(
          rebuilt.profileObservations
              .where((item) => item.userRevised)
              .single
              .text,
          '只在修改文章时需要安静。');

      await diaries.saveEntry(DiaryEntry.fromJson({
        ...changed.toJson(),
        'content': '这周已经休息得很好。',
        'updatedAt':
            changed.updatedAt.add(const Duration(minutes: 1)).toIso8601String(),
      }));
      final state = await service.currentState();
      expect(state.staleSourceIds, {changed.id});
      expect(state.profile?.profileObservations, hasLength(2));
      final usable = await service.currentProfile();
      expect(usable?.summary, '只在修改文章时需要安静。');
      expect(usable?.allSourceEntryIds, [kept.id]);

      await diaries.saveImportedEntries([
        for (var day = 1; day <= 12; day++)
          _entry(
            id: 'later-profile-$day',
            date: kept.date.add(Duration(days: day)),
            content: '后来的一天。',
          ),
      ]);
      final historical = await service.currentState();
      final retained = historical.profile!.profileObservations
          .singleWhere((item) => item.sourceIds.contains(kept.id));
      expect(historical.needsRecentEvidence(retained), isTrue);
      expect(retained.userRevised, isTrue);
      final context = await service.currentProfile();
      expect(context?.summary, '过去的观察（缺少近期印证）：只在修改文章时需要安静。');
      expect(context?.allSourceEntryIds, [kept.id]);
    });

    test(
        'profile checks saved quotes and drops a revised affirmation from recall',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      final source = _entry(id: 'profile-anchor-source', content: '改稿时我关了音乐。');
      final affirmation =
          _entry(id: 'profile-affirmation', content: '我能把自己的话写下来。');
      await diaries.saveImportedEntries([source, affirmation]);
      ThreadEvidence anchor(DiaryEntry entry, String quote) =>
          ThreadEvidence.anchor(
              entry, quote, ThreadIncrement.none, '', entry.date);
      ProfileObservation observation(String name, String quote) =>
          ProfileObservation(
              text: name,
              kind: ProfileObservationKind.contextChoice,
              sourceIds: [source.id],
              from: source.date,
              through: source.date,
              proposal: NarrativeProposal.create(
                  scope: 'profile',
                  hypothesis: name,
                  claim: name,
                  question: '这符合你当时的处境吗？',
                  threadIds: {'revision'},
                  sources: [anchor(source, quote)]));
      final usable = observation('改稿时留一点安静', '改稿时我关了音乐');
      final unsupported = observation('改稿时打开音乐', '改稿时我开了音乐');
      await const MemoryRepository().saveMemory(
          MemoryEntry(
            id: AiUserProfileService.profileMemoryId,
            sourceEntryId: source.id,
            evidenceEntryIds: [source.id, affirmation.id],
            date: source.date,
            createdAt: source.date,
            summary: '侧面像',
            keywords: const [],
            emotion: '',
            people: const [],
            tags: const [],
            profileObservations: [usable, unsupported],
            profileAffirmation: anchor(affirmation, '我能把自己的话写下来'),
          ),
          refreshEmbedding: false);

      const service = AiUserProfileService();
      final before = await service.currentState();
      expect(before.needsReview(usable), isFalse);
      expect(before.needsReview(unsupported), isTrue);
      expect(before.affirmationNeedsReview, isFalse);
      final recalled = (await service.currentProfile())!;
      expect(recalled.profileObservations.single.text, usable.text);
      expect(recalled.profileAffirmation?.entryId, affirmation.id);
      expect(recalled.allSourceEntryIds, [source.id, affirmation.id]);

      await diaries.saveEntry(DiaryEntry.fromJson({
        ...affirmation.toJson(),
        'content': '我还在想该怎么写。',
        'updatedAt': affirmation.updatedAt
            .add(const Duration(minutes: 1))
            .toIso8601String(),
      }));
      final edited = await service.currentState();
      expect(edited.profile?.profileAffirmation?.entryId, affirmation.id);
      expect(edited.affirmationNeedsReview, isTrue);
      final after = (await service.currentProfile())!;
      expect(after.profileAffirmation, isNull);
      expect(after.allSourceEntryIds, [source.id]);
    });

    test(
        'profile evidence covers older thread kinds and respects hidden relationships',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      final archive = const MemoryRepository().threads();
      final threads = {
        for (var index = 0; index < 10; index++)
          '近来的事项$index': NarrativeThreadType.event,
        '关系·林岚': NarrativeThreadType.relationship,
        '关系·隐藏的人': NarrativeThreadType.relationship,
        '先把日期核对清楚': NarrativeThreadType.pattern,
        '写得很短的时期': NarrativeThreadType.state,
      };
      for (final recent in [true, false]) {
        final group = threads.entries.where(
            (item) => (item.value == NarrativeThreadType.event) == recent);
        for (var day = 1; day <= 2; day++) {
          final diary = _entry(
              id: 'profile-$recent-$day',
              date: DateTime(recent ? 2025 : 2023, 7, day),
              content: '这次问了赴约的日期，先把前后的安排写出来。');
          await diaries.saveEntry(diary);
          await archive.replaceObservations(diary, [
            for (final item in group)
              ThreadObservation(
                  ThreadObservation.idFor(item.value, item.key),
                  item.value,
                  item.key,
                  ThreadEvidence.anchor(diary, diary.content,
                      ThreadIncrement.newEvidence, item.key, diary.date)),
          ]);
        }
      }
      final oneOff = _entry(id: 'new-place', date: DateTime(2025, 8, 1),
          content: '今天收到了异地调动通知。');
      await diaries.saveEntry(oneOff);
      final move = ThreadObservation.idFor(NarrativeThreadType.event, '异地调动');
      await archive.replaceObservations(oneOff, [
        ThreadObservation(move, NarrativeThreadType.event, '异地调动',
            ThreadEvidence.anchor(oneOff, oneOff.content,
                ThreadIncrement.newEvidence, '调动通知', oneOff.date)),
      ]);
      await const AiProfilePreferenceRepository().setHidden(
          targetType: AiProfilePreferenceTargetType.relationship,
          targetId: '隐藏的人',
          hidden: true);
      final stop = const AiClientException('停止离线测试',
          kind: AiClientErrorKind.connection, retryable: false);
      final client = _AgentClient([stop]);
      await expectLater(AiUserProfileService(client: client).rebuildProfile(),
          throwsA(same(stop)));
      final catalog =
          (jsonDecode(client.prompts.single.split('原文证据：').last.trim()) as List)
              .cast<Map>();
      final directory = client.prompts.single.split('原文证据：').first;
      expect(directory.indexOf('编号只填在出处字段'),
          inInclusiveRange(0, directory.indexOf('每项用 ') - 1));
      expect(directory, isNot(contains('引用实际 E 编号')));
      final example = directory.split('每项用 ').last.split('，不填 portrait').first;
      final fields = (jsonDecode(example) as Map).keys.toList();
      expect(fields.indexOf('evidence_ids'), inInclusiveRange(0, fields.indexOf('text') - 1));
      expect(directory, isNot(contains('候选原文组合：')));
      expect(directory, contains('最多 5 条'));
      expect(directory, isNot(contains('recent_evidence')));
      expect(directory, isNot(contains('latest_quote')));
      expect(directory, isNot(contains('"quote":')));
      final ids = catalog
          .expand((row) => [row, ...(row['same_scene_refs'] as List? ?? []).cast<Map>()])
          .expand((record) => (record['threads'] as List).cast<String>())
          .toSet();
      expect(ids, hasLength(8));
      expect(ids, contains(move));
      for (final type in [
        NarrativeThreadType.relationship,
        NarrativeThreadType.pattern,
        NarrativeThreadType.state
      ]) {
        expect(
            ids,
            contains(ThreadObservation.idFor(type,
                threads.keys.firstWhere((name) => threads[name] == type))));
      }
      expect(
          ids,
          isNot(contains(ThreadObservation.idFor(
              NarrativeThreadType.relationship, '关系·隐藏的人'))));
      // The same paragraph was indexed by different threads years apart.
      // Choosing the second certificate must not inherit the first one's date.
      final primary = catalog.singleWhere((row) => row.containsKey('same_scene_refs'));
      final alias = (primary['same_scene_refs'] as List).single as Map;
      expect(alias['date'], isNot(primary['date']));
      final profile = await AiUserProfileService(client: _AgentClient([{
        'observations': [{
          'form':'narrative','kind':'contextChoice','text':'那回你先问了日期。',
          'hypothesis_key':'check_the_date','evidence_ids':[alias['evidence_id']],
        }],
      }])).rebuildProfile();
      final proposal = profile.profileObservations.single.proposal!;
      expect(proposal.sources.single.entryId, alias['entry_id']);
      expect(DiaryEntry.dateKey(proposal.sources.single.date), alias['date']);
      expect(proposal.threadIds, unorderedEquals(alias['threads'] as List));
      final both = await AiUserProfileService(client: _AgentClient([{
        'observations': [{
          'form':'narrative','kind':'contextChoice','text':'那回你先问了日期。',
          'hypothesis_key':'check_the_date',
          'evidence_ids':[alias['evidence_id'],primary['evidence_id']],
        }],
      }])).rebuildProfile();
      final reading = both.profileObservations.single;
      expect(reading.sourceIds, [primary['entry_id']]);
      expect(reading.from, reading.through);
      expect(reading.proposal!.sources.single.entryId, primary['entry_id']);
      expect(reading.proposal!.threadIds, unorderedEquals(primary['threads'] as List));
    });

    test('profile recovers only a unique verbatim span from the cited catalogue', () async {
      SharedPreferences.setMockInitialValues({});
      final a = _entry(id: 'letter', date: DateTime(2025, 1, 1), content: '她一直留着那封信。');
      final b = _entry(id: 'shelf', date: DateTime(2025, 5, 1), content: '书架装好后，站在窗台旁我才找到信封。');
      await _seedPeriodThreads([a, b]);
      const body = '她一直留着那封信。书架装好后，站在窗台旁你才找到信封。';
      final client = _AgentClient([{
        'observations': [{
          'form':'narrative', 'kind':'contextChoice', 'text':body,
          'hypothesis_key':'letter', 'evidence_ids':[
            ThreadEvidence.anchor(a, a.content, ThreadIncrement.newEvidence, '散步恢复', a.date).id,
          ],
        }],
      }]);
      final result = await AiUserProfileService(client:client).rebuildProfile();
      final reading = result.profileObservations.single;
      expect(reading.text, body);
      expect(reading.sourceIds, unorderedEquals([a.id, b.id]));
      expect(client.prompts, hasLength(1));
      final anchors = {'A':b.content};
      expect(ParagraphContext.attachedRefs(body, {...anchors,'B':b.content}, anchors:anchors),isEmpty);
      expect(ParagraphContext.attachedRefs('书架装好后，你想起窗台。',anchors, anchors:anchors),isEmpty);
      expect(ParagraphContext.attachedRefs(body,anchors, anchors:{'A':'我才找到信封。'}),isEmpty);
    });

    test('one repeated scene gets only the narrative profile contract', () async {
      SharedPreferences.setMockInitialValues({});
      await _seedPeriodThreads([
        for (final month in [1, 4])
          _entry(id: 'same-$month', date: DateTime(2025, month, 1),
              content: '晚饭后我出门散步。'),
      ]);
      final client = _AgentClient([{
        'observations': [{
          'form': 'narrative', 'kind': 'contextChoice',
          'text': '那天晚饭后你出了门。', 'hypothesis_key': 'after_dinner',
          'evidence_ids': ['E1'],
        }],
      }]);
      final profile = await AiUserProfileService(client: client).rebuildProfile();
      expect(profile.profileObservations.single.proposal!.sources, hasLength(1));
      expect(client.systemPrompts.single, contains('JSON Schema'));
      expect(client.systemPrompts.single, isNot(contains('counterSourceId')));
      expect(client.prompts.single, isNot(contains('counterSourceId')));
    });

    test('profile indexes the same raw diary sources as its verified proposal',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      final early = _entry(
          id: 'portrait-early',
          date: DateTime(2025, 7, 1),
          content: '晚饭后我出门散步。想留一点独处时间。\n早上把钥匙还给了同事。');
      final later = _entry(
          id: 'portrait-later',
          date: DateTime(2025, 7, 17),
          content: '那天我也想出门。后来更想和家人一起坐着，就留在家里。');
      final unrelated = _entry(
          id: 'portrait-unrelated',
          date: DateTime(2025, 7, 18),
          content: '换了客厅里的灯泡。');
      const name = '晚饭之后的时间';
      await _seedPeriodThreads([early, later], name: name, firstSentenceOnly: true);
      await diaries.saveEntry(unrelated);
      final thread = ThreadObservation.idFor(NarrativeThreadType.event, name);
      final evidence = [
        for (final entry in [early, later])
          ThreadEvidence.anchor(entry, '${entry.content.split('。').first}。',
                  ThreadIncrement.newEvidence, name, entry.date)
              .id
      ];
      Map<String, Object> observation(String key, List<String> sourceIds) => {
            'text': key,
            'kind': 'contextChoice',
            'sourceIds': sourceIds,
            'hypothesis_key': key,
            'thread_ids': [thread],
            'evidence_ids': evidence,
            'possible_cost': '独处时间和陪伴的时间有时会冲突。',
            'portrait': {
              'scene': '晚饭后你出了门。',
              'emotion': '想缓口气',
              'need': '留一点独处时间',
              'possibleProtection': '出去走走可能让你守住一点自己的时间。',
              'counterCondition': '家人需要陪伴时，你可能更愿意留下。',
              'meaning': '出去走走可能给了你一段独处时间。',
              'tension': '这段时间也可以分给家人。',
              'counterpoint': '想陪家人时，你选择留在家。',
              'quote': '想留一点独处时间',
              'quoteSourceId': early.id,
              'counterQuote': '更想和家人一起坐着',
              'counterSourceId': later.id,
            },
          };
      final withoutCondition = observation('没有写明反例条件', [early.id, later.id]);
      (withoutCondition['portrait'] as Map).remove('counterCondition');
      final otherParagraph = observation('同篇但不在所选场景里', [early.id, later.id]);
      (otherParagraph['portrait'] as Map)['quote'] = '把钥匙还给了同事';
      final shortReferences = observation('你在「给自己留口气」和陪伴家人之间做取舍', [early.id, later.id])
        ..remove('sourceIds')
        ..remove('hypothesis_key')
        ..remove('thread_ids')
        ..remove('evidence_ids')
        ..remove('possible_cost')
        ..['source_option'] = 'S1';
      (shortReferences['portrait'] as Map)
        ..remove('quote')
        ..remove('counterQuote')
        ..['quoteSourceId'] = 'E1'
        ..['counterSourceId'] = 'E2'
        ..['possibleCost'] = '独处时间和陪伴的时间有时会冲突。';
      final conflictingCost = observation('代价字段冲突', [early.id, later.id]);
      (conflictingCost['portrait'] as Map)['possibleCost'] = '不同的代价';
      final invalidCost = observation('代价字段类型无效', [early.id, later.id])
        ..remove('possible_cost');
      invalidCost['portrait'] = <String, Object>{
        ...(invalidCost['portrait'] as Map<String, Object>),
        'possibleCost': 123,
      };
      final client = _AgentClient([
        {
          'observations': [withoutCondition]
        },
        {
          'observations': [
            shortReferences,
            otherParagraph,
            conflictingCost,
            invalidCost,
            observation('夹带了一篇未用作证据的日记', [early.id, later.id, unrelated.id]),
            withoutCondition,
          ]
        }
      ]);
      final profile =
          await AiUserProfileService(client: client).rebuildProfile();
      expect(client.systemPrompts, hasLength(2));
      expect(client.systemPrompts.first, contains('JSON Schema'));
      expect(client.systemPrompts.first, contains('counterSourceId'));
      expect(client.systemPrompts.last,
          contains(r'$.portrait.counterCondition 缺失'));
      expect(client.prompts.toSet(), hasLength(1));
      final saved = profile.profileObservations.single;
      expect(saved.text, '你在「给自己留口气」和陪伴家人之间做取舍');
      expect(saved.sourceIds.toSet(), {early.id, later.id});
      expect(saved.portrait!.toJson(), isNot(contains('question')));
      expect(saved.proposal!.hypothesisKey, contains(early.id));
      expect(saved.proposal!.sources.map((source) => source.entryId).toSet(),
          saved.sourceIds.toSet());
      final persisted = (await const AiUserProfileService().currentState())
          .profile!
          .profileObservations
          .single
          .portrait!;
      expect(persisted.need, '留一点独处时间');
      expect(persisted.possibleProtection, contains('守住一点自己的时间'));
      expect(persisted.possibleCost, contains('冲突'));
      expect(persisted.counterCondition, contains('家人需要陪伴时'));
      expect(persisted.quote, early.content.split('\n').first);
      expect(persisted.counterQuote, later.content);
      expect(saved.proposal!.sources.map((s) => s.id),orderedEquals(evidence));
      expect(saved.proposal!.sources.last.quote, '那天我也想出门。');

      final pairOnly = {...shortReferences}..remove('source_option');
      final inferred = await AiUserProfileService(client: _AgentClient([
        {'observations': [pairOnly]},
      ])).rebuildProfile();
      final linked = inferred.profileObservations.single.proposal!;
      expect(linked.threadIds, [thread]);
      expect(linked.sources.map((source) => source.entryId), containsAll([early.id, later.id]));

      final short = await AiUserProfileService(client: _AgentClient([{
        'observations': [
          for (final ref in [...List.filled(10, 'unknown'), evidence.first])
            {'form':'narrative', 'kind':'contextChoice', 'text':'那次散步也许是给自己留一点独处时间。',
             'hypothesis_key':'space_to_walk', 'evidence_ids':[ref]},
        ],
      }])).rebuildProfile();
      final reading = short.profileObservations.single;
      expect(reading.portrait, isNull);
      expect(reading.proposal!.sources.single.entryId, early.id);
      expect(reading.proposal!.claim, reading.text);
      expect(reading.proposal!.question, isEmpty);

      final capped = await AiUserProfileService(
          client: _AgentClient([
        {
          'observations': [
            for (var index = 1; index <= 6; index++)
              observation('候选读法 $index', [early.id, later.id])
          ]
        }
      ])).rebuildProfile();
      expect(capped.profileObservations, hasLength(5));
      expect(capped.profileObservations.last.text, '候选读法 5');

      const otherName = '晚饭后陪家人';
      final family = _entry(
          id: 'portrait-family',
          date: DateTime(2025, 7, 20),
          content: '家人想一起说说话，我留下来给大家倒了茶。');
      await _seedPeriodThreads([unrelated, family], name: otherName);
      final cross = observation('在家人想一起说话时，你也愿意留下', [early.id, family.id])
        ..remove('thread_ids')
        ..remove('evidence_ids');
      (cross['portrait'] as Map)
        ..['quoteSourceId'] = evidence.first
        ..['counterSourceId'] = ThreadEvidence.anchor(family, family.content,
                ThreadIncrement.newEvidence, otherName, family.date)
            .id
        ..['counterQuote'] = '我留下来给大家倒了茶';
      final reassembled = await AiUserProfileService(client: _AgentClient([
        {'observations': [cross]},
      ])).rebuildProfile();
      expect(reassembled.profileObservations.single.proposal!.threadIds, {
        thread,
        ThreadObservation.idFor(NarrativeThreadType.event, otherName),
      }.toList()..sort());
    });

    test(
        'profile preserves the previous result when cited text changes in flight',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      final entry = _entry(id: 'profile-in-flight', content: '在家改稿时我会关掉音乐。');
      await diaries.saveEntry(entry);
      final result = {
        'observations': [
          {
            'text': '在家改稿时你喜欢留一点安静。',
            'kind': 'contextChoice',
            'sourceIds': [entry.id],
          },
        ],
      };
      final previous =
          await AiUserProfileService(client: _AgentClient([result]))
              .rebuildProfile();
      final changing = AiUserProfileService(
          client: _AgentClient([result],
              beforeReply: () => diaries.saveEntry(DiaryEntry.fromJson({
                    ...entry.toJson(),
                    'content': '在家改稿时我会放一点音乐。',
                    'updatedAt': entry.updatedAt
                        .add(const Duration(minutes: 1))
                        .toIso8601String(),
                  }))));
      await expectLater(
          changing.rebuildProfile(),
          throwsA(isA<AiClientException>()
              .having((error) => error.retryable, 'retryable', isTrue)
              .having((error) => error.message, 'message',
                  contains('引用的原文或线索已有变化'))));
      final stored = (await changing.currentState()).profile!;
      expect(stored.updatedAt, previous.updatedAt);
      expect(await changing.currentProfile(), isNull);
    });

    test('searches and reads only the selected record and filters citations',
        () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(id: 'agent-entry', content: '原文只按需要读取。');
      await const DiaryRepository().saveEntry(entry);
      final search = _FakeAiSearchService({
        '原文': const [
          AiSearchMatch(
            sourceType: 'entry_summary',
            sourceId: 'agent-entry',
            entryId: 'agent-entry',
            title: '原文记录',
            summary: '摘要',
            score: 8,
            reasons: [],
            matchedTokens: [],
          )
        ]
      });
      final client = _AgentClient([
        {'action': 'search', 'query': '原文'},
        {'action': 'read', 'ref': 'R1'},
        {
          'action': 'answer',
          'answer': '根据原文回答。',
          'citations': ['R1', 'R99']
        },
      ]);
      final answer =
          await CompanionAnswerService(client: client, searchService: search)
              .answer('查原文');
      expect(search.queries, ['原文']);
      expect(client.prompts.last, contains(entry.content));
      expect(answer.sources.single.sourceId, entry.id);
      expect(
          answer.researchSteps.map((step) => step.title), ['查找相关记录', '核对日记原文']);
      expect(
          (await const AiResearchSessionRepository().getLastSession())?.state,
          AiResearchSessionState.completed);
    });
    test('stores the reason when the agent exhausts its tool budget', () async {
      SharedPreferences.setMockInitialValues({});
      final client =
          _AgentClient(List.generate(7, (_) => {'action': 'unsupported'}));
      await expectLater(CompanionAnswerService(client: client).answer('测试'),
          throwsA(isA<AiClientException>()));
      final session =
          await const AiResearchSessionRepository().getLastSession();
      expect(session?.state, AiResearchSessionState.failed);
      expect(session?.error, contains('达到上限'));
      expect(client.prompts, hasLength(7));
    });
  });

  group('EntrySummaryService', () {
    test('splits diary content by markdown headings and dividers', () {
      final entry = _entry(
        content: [
          '# 今日记录',
          '上午和 @小林 讨论产品设计。',
          '',
          '---',
          '晚上健身，状态不错。',
          '',
          '## 饮食',
          '吃了清淡的晚饭。',
        ].join('\n'),
      );

      final segments = const EntrySummaryService().buildSegments(entry);

      expect(segments, hasLength(3));
      expect(segments[0].boundary, DiarySegmentBoundary.markdownHeading);
      expect(segments[1].boundary, DiarySegmentBoundary.divider);
      expect(segments[2].boundary, DiarySegmentBoundary.markdownHeading);
      expect(segments[0].people, contains('小林'));
    });

    test('splits single paragraph by time markers', () {
      final entry = _entry(
        content: '早上开会有点累，中午吃了火锅有点撑，晚上去健身后状态恢复，睡前简单整理了明天计划。',
      );

      final segments = const EntrySummaryService().buildSegments(entry);

      expect(segments, hasLength(4));
      expect(segments.map((segment) => segment.boundary).toSet(),
          {DiarySegmentBoundary.timeMarker});
      expect(segments[0].text, startsWith('早上'));
      expect(segments[1].text, startsWith('中午'));
      expect(segments[2].text, startsWith('晚上'));
      expect(segments[3].text, startsWith('睡前'));
    });

    test('splits implicit multi-event paragraphs by semantic shifts', () {
      final entry = _entry(
        id: 'semantic-split',
        content:
            '今天工作上一直在改需求，会议结束后还是有点焦虑。午饭吃了火锅，味道不错但有点撑。健身时练了腿，最后拉伸以后身体轻松了一些。回家后简单整理了明天计划。',
      );

      final segments = const EntrySummaryService().buildSegments(entry);

      expect(segments, hasLength(4));
      expect(segments.map((segment) => segment.boundary).toSet(),
          {DiarySegmentBoundary.semanticShift});
      expect(segments[0].text, contains('工作'));
      expect(segments[1].text, contains('火锅'));
      expect(segments[2].text, contains('健身'));
      expect(segments[3].text, contains('计划'));
    });

    test('builds summary from segment key points', () {
      final entry = _entry(
        content: '# 晚间恢复\n\n今天跑步，也整理了产品计划，感觉轻松了一些。',
        location: '上海',
      );
      final segments = const EntrySummaryService().buildSegments(entry);

      final summary = const EntrySummaryService().buildSummary(entry, segments);

      expect(summary.entryId, entry.id);
      expect(summary.date, entry.date);
      expect(summary.title, startsWith('晚间恢复'));
      expect(summary.brief, contains('今天跑步'));
      expect(summary.keyPoints, isNotEmpty);
      expect(summary.places, contains('上海'));
      expect(summary.emotion, contains('放松'));
      expect(summary.importance, greaterThan(0.4));
      expect(summary.generator, 'local-index-v2');
      expect(summary.topics, ['晚间恢复']);
      expect(summary.qualityScore, greaterThan(0.5));
      expect(summary.revision, 1);
      expect(summary.correctedAt, isNull);
    });

    test('reads legacy summary json with safe defaults', () {
      final updatedAt = DateTime(2026, 7, 3);

      final summary = EntrySummary.fromJson({
        'entryId': 'legacy-summary',
        'entryUpdatedAt': updatedAt.toIso8601String(),
        'generatedAt': updatedAt.toIso8601String(),
        'brief': '旧摘要',
      });

      expect(summary.date, updatedAt);
      expect(summary.title, isEmpty);
      expect(summary.emotion, isEmpty);
      expect(summary.importance, 0.5);
      expect(summary.qualityScore, 0);
      expect(summary.qualityWarnings, isEmpty);
      expect(summary.revision, 1);
      expect(summary.correctedAt, isNull);
    });

    test('reads malformed summary metadata with safe defaults', () {
      final updatedAt = DateTime(2026, 7, 3);

      final summary = EntrySummary.fromJson({
        'entryId': <String>['bad'],
        'entryUpdatedAt': updatedAt.toIso8601String(),
        'generatedAt': <String>['bad'],
        'brief': <String>['bad'],
        'keyPoints': 'bad',
        'importance': <String>['bad'],
        'generator': <String>['bad'],
        'qualityScore': <String>['bad'],
        'qualityWarnings': 'bad',
        'revision': <String>['bad'],
        'correctedAt': <String>['bad'],
      });

      expect(summary.entryId, isEmpty);
      expect(summary.generatedAt, isNot(updatedAt));
      expect(summary.brief, isEmpty);
      expect(summary.keyPoints, isEmpty);
      expect(summary.importance, 0.5);
      expect(summary.generator, 'unknown');
      expect(summary.qualityScore, 0);
      expect(summary.qualityWarnings, isEmpty);
      expect(summary.revision, 1);
      expect(summary.correctedAt, isNull);
    });

    test('corrects summary brief and refreshes summary embedding', () async {
      SharedPreferences.setMockInitialValues({});
      const summaryRepository = EntrySummaryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const embeddingService = EmbeddingService();
      final entry = _entry(
        id: 'summary-correction',
        date: DateTime(2026, 7, 3),
        content: '今天散步以后焦虑下降。',
      );
      final segments = const EntrySummaryService().buildSegments(entry);
      final summary = const EntrySummaryService().buildSummary(entry, segments);
      await summaryRepository.saveSummary(summary);
      await _saveTestEmbedding(
        repository: embeddingRepository,
        service: embeddingService,
        entryId: entry.id,
        sourceType: AiEmbeddingSourceType.summary,
        sourceId: entry.id,
        text: summary.brief,
        generatedAt: DateTime(2026, 7, 3),
      );
      final before = await embeddingRepository.getBySource(
        sourceType: AiEmbeddingSourceType.summary,
        sourceId: entry.id,
      );

      final updated = await summaryRepository.correctBrief(
        entryId: entry.id,
        brief: '晚上散步后，焦虑感有所下降。',
      );
      final after = await embeddingRepository.getBySource(
        sourceType: AiEmbeddingSourceType.summary,
        sourceId: entry.id,
      );

      expect(updated?.brief, '晚上散步后，焦虑感有所下降。');
      expect(updated?.generator, 'user-corrected');
      expect(updated?.qualityScore, greaterThan(0.5));
      expect(updated?.revision, summary.revision + 1);
      expect(updated?.correctedAt, isNotNull);
      expect(after?.textHash, isNot(before?.textHash));
      expect((await summaryRepository.getSummary(entry.id))?.brief,
          '晚上散步后，焦虑感有所下降。');
    });

    test('corrects summary package details and refreshes embedding', () async {
      SharedPreferences.setMockInitialValues({});
      const summaryRepository = EntrySummaryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      final entry = _entry(
        id: 'summary-package-correction',
        date: DateTime(2026, 7, 3),
        content: '今天散步以后焦虑下降，也记录了一句关键原文。',
      );
      final summary = _summaryForTest(
        entry: entry,
        brief: '旧摘要',
        importance: 0.7,
      );
      await summaryRepository.saveSummary(summary);
      await summaryRepository.correctSummaryPackage(
        entryId: entry.id,
        brief: '散步后焦虑下降。',
        title: '散步恢复',
        emotion: '放松',
        importance: 0.88,
        keyPoints: const ['完成散步', '焦虑下降'],
        importantQuotes: const ['走完以后轻松一点'],
      );
      final firstEmbedding = await embeddingRepository.getBySource(
        sourceType: AiEmbeddingSourceType.summary,
        sourceId: entry.id,
      );

      await summaryRepository.correctSummaryPackage(
        entryId: entry.id,
        brief: '散步后焦虑下降，并保留关键原文。',
        title: '散步恢复',
        emotion: '放松',
        importance: 0.9,
        keyPoints: const ['完成散步', '焦虑下降', '保留原文'],
        importantQuotes: const ['走完以后轻松一点'],
      );
      final updated = await summaryRepository.getSummary(entry.id);
      final revisions = await summaryRepository.listSummaryRevisions(entry.id);
      final secondEmbedding = await embeddingRepository.getBySource(
        sourceType: AiEmbeddingSourceType.summary,
        sourceId: entry.id,
      );

      expect(updated?.brief, '散步后焦虑下降，并保留关键原文。');
      expect(updated?.title, '散步恢复');
      expect(updated?.emotion, '放松');
      expect(updated?.importance, 0.9);
      expect(updated?.keyPoints, ['完成散步', '焦虑下降', '保留原文']);
      expect(updated?.importantQuotes, ['走完以后轻松一点']);
      expect(updated?.generator, 'user-corrected');
      expect(updated?.qualityScore, greaterThan(0.6));
      expect(updated?.revision, summary.revision + 2);
      expect(updated?.correctedAt, isNotNull);
      expect(revisions, hasLength(2));
      expect(revisions.first.revision, summary.revision + 2);
      expect(revisions.first.previousBrief, '散步后焦虑下降。');
      expect(revisions.first.updatedBrief, '散步后焦虑下降，并保留关键原文。');
      expect(secondEmbedding?.textHash, isNot(firstEmbedding?.textHash));
    });

    test('replacing segments removes stale segment embeddings', () async {
      SharedPreferences.setMockInitialValues({});
      const summaryRepository = EntrySummaryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const embeddingService = EmbeddingService();
      final entry = _entry(
        id: 'segment-replace-cleanup',
        date: DateTime(2026, 7, 3),
        content: '上午开会。\n\n---\n\n晚上散步。',
      );
      final oldSegments = const EntrySummaryService().buildSegments(entry);
      await summaryRepository.saveSegments(entry.id, oldSegments);
      await _saveTestEmbedding(
        repository: embeddingRepository,
        service: embeddingService,
        entryId: entry.id,
        sourceType: AiEmbeddingSourceType.segment,
        sourceId: oldSegments.first.id,
        text: _segmentEmbeddingTextForTest(oldSegments.first),
        generatedAt: DateTime(2026, 7, 3),
      );
      final replacement = [
        DiarySegment(
          id: '${entry.id}#manual',
          entryId: entry.id,
          index: 0,
          text: '晚上散步后状态恢复。',
          summary: '散步恢复状态。',
          topics: const ['运动'],
          people: const [],
          boundary: DiarySegmentBoundary.paragraphGap,
          createdAt: DateTime(2026, 7, 4),
        ),
      ];

      await summaryRepository.saveSegments(entry.id, replacement);

      expect(
        await embeddingRepository.getBySource(
          sourceType: AiEmbeddingSourceType.segment,
          sourceId: oldSegments.first.id,
        ),
        isNull,
      );
      expect(
        (await embeddingRepository.listForEntry(entry.id))
            .where((item) => item.sourceType == AiEmbeddingSourceType.segment),
        isEmpty,
      );
      expect(
        (await summaryRepository.listSegments(entry.id)).map((item) => item.id),
        ['${entry.id}#manual'],
      );
    });

    test('deleting entry summary removes revision history', () async {
      SharedPreferences.setMockInitialValues({});
      const summaryRepository = EntrySummaryRepository();
      final entry = _entry(
        id: 'summary-revision-delete',
        date: DateTime(2026, 7, 3),
        content: '今天散步以后焦虑下降。',
      );
      final summary = _summaryForTest(
        entry: entry,
        brief: '旧摘要',
        importance: 0.5,
      );
      await summaryRepository.saveSummary(summary);
      await summaryRepository.correctBrief(
        entryId: entry.id,
        brief: '晚上散步后焦虑下降。',
      );

      expect(
          await summaryRepository.listSummaryRevisions(entry.id), hasLength(1));

      await summaryRepository.deleteForEntry(entry.id);

      expect(await summaryRepository.listSummaryRevisions(entry.id), isEmpty);
    });

    test('deleting entry summary removes summary and segment embeddings',
        () async {
      SharedPreferences.setMockInitialValues({});
      const summaryRepository = EntrySummaryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const embeddingService = EmbeddingService();
      final entry = _entry(
        id: 'summary-delete-embeddings',
        date: DateTime(2026, 7, 3),
        content: '上午开会。\n\n---\n\n晚上散步。',
      );
      final segments = const EntrySummaryService().buildSegments(entry);
      final summary = const EntrySummaryService().buildSummary(entry, segments);
      await summaryRepository.saveSummary(summary);
      await summaryRepository.saveSegments(entry.id, segments);
      await _saveTestEmbedding(
        repository: embeddingRepository,
        service: embeddingService,
        entryId: entry.id,
        sourceType: AiEmbeddingSourceType.summary,
        sourceId: entry.id,
        text: _summaryEmbeddingTextForTest(summary),
        generatedAt: DateTime(2026, 7, 3),
      );
      await _saveTestEmbedding(
        repository: embeddingRepository,
        service: embeddingService,
        entryId: entry.id,
        sourceType: AiEmbeddingSourceType.segment,
        sourceId: segments.first.id,
        text: _segmentEmbeddingTextForTest(segments.first),
        generatedAt: DateTime(2026, 7, 3),
      );

      await summaryRepository.deleteForEntry(entry.id);

      expect(await summaryRepository.getSummary(entry.id), isNull);
      expect(await summaryRepository.listSegments(entry.id), isEmpty);
      expect(
        await embeddingRepository.getBySource(
          sourceType: AiEmbeddingSourceType.summary,
          sourceId: entry.id,
        ),
        isNull,
      );
      expect(
        await embeddingRepository.getBySource(
          sourceType: AiEmbeddingSourceType.segment,
          sourceId: segments.first.id,
        ),
        isNull,
      );
      expect(
        (await embeddingRepository.listForEntry(entry.id)).where((item) =>
            item.sourceType == AiEmbeddingSourceType.summary ||
            item.sourceType == AiEmbeddingSourceType.segment),
        isEmpty,
      );
    });

    test('repositories ignore invalid summaries, segments, and embeddings',
        () async {
      final entry = _entry(
        id: 'entry',
        content: '早上开会很累。\n\n---\n\n晚上散步以后放松。',
      );
      final summary = _summaryForTest(
        entry: entry,
        brief: '今天有工作疲惫和散步恢复。',
        importance: 0.72,
      );
      final segment = DiarySegment(
        id: '${entry.id}#s1',
        entryId: entry.id,
        index: 0,
        text: '晚上散步以后放松。',
        summary: '散步后状态放松。',
        topics: const ['散步'],
        people: const [],
        boundary: DiarySegmentBoundary.divider,
        createdAt: entry.updatedAt,
      );
      final embedding = AiEmbedding(
        id: 'summary:${entry.id}',
        sourceType: AiEmbeddingSourceType.summary,
        sourceId: entry.id,
        entryId: entry.id,
        modelId: 'test',
        modelVersion: '1',
        dimensions: 2,
        vector: const [0.1, 0.2],
        generatedAt: entry.updatedAt,
        textHash: 'hash',
      );
      SharedPreferences.setMockInitialValues({
        'ai.entrySummaries.${entry.id}': jsonEncode(summary.toJson()),
        'ai.entrySummaries.broken': '{broken',
        'ai.entrySegments.index.${entry.id}': <Object?>[
          segment.id,
          'broken-segment',
          12,
          'array-segment',
          'list-segment',
        ],
        'ai.entrySegments.${segment.id}': jsonEncode(segment.toJson()),
        'ai.entrySegments.broken-segment': '{broken',
        'ai.entrySegments.array-segment': '[]',
        'ai.entrySegments.list-segment': <String>['bad'],
        'ai.embeddings.entryIndex.${entry.id}': <Object?>[
          embedding.id,
          'broken',
          null,
          'array',
          'list',
        ],
        'ai.embeddings.typeIndex.summary': <Object?>[embedding.id, 'broken'],
        'ai.embeddings.${embedding.id}': jsonEncode(embedding.toJson()),
        'ai.embeddings.broken': '{broken',
        'ai.embeddings.array': '[]',
        'ai.embeddings.list': <String>['bad'],
      });
      const summaryRepository = EntrySummaryRepository();
      const embeddingRepository = AiEmbeddingRepository();

      expect(await summaryRepository.getSummary(entry.id), isNotNull);
      expect(await summaryRepository.getSummary('broken'), isNull);
      expect((await summaryRepository.listSegments(entry.id)).single.id,
          segment.id);
      expect((await embeddingRepository.listForEntry(entry.id)).single.id,
          embedding.id);
      expect(
          (await embeddingRepository.listByType(
            AiEmbeddingSourceType.summary,
          ))
              .single
              .id,
          embedding.id);
      expect(
        await embeddingRepository.getBySource(
          sourceType: AiEmbeddingSourceType.summary,
          sourceId: 'broken',
        ),
        isNull,
      );

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.get('ai.entrySummaries.broken'), isNull);
      expect(prefs.getStringList('ai.entrySegments.index.${entry.id}'),
          [segment.id]);
      expect(prefs.get('ai.entrySegments.broken-segment'), isNull);
      expect(prefs.get('ai.entrySegments.array-segment'), isNull);
      expect(prefs.get('ai.entrySegments.list-segment'), ['bad']);
      expect(prefs.getStringList('ai.embeddings.entryIndex.${entry.id}'),
          [embedding.id]);
      expect(prefs.getStringList('ai.embeddings.typeIndex.summary'),
          [embedding.id]);
      expect(prefs.get('ai.embeddings.broken'), isNull);
      expect(prefs.get('ai.embeddings.array'), isNull);
      expect(prefs.get('ai.embeddings.list'), ['bad']);
    });

    test('scans embeddings by type in pages and repairs invalid references',
        () async {
      SharedPreferences.setMockInitialValues({
        'ai.embeddings.typeIndex.summary': <String>['missing'],
      });
      const repository = AiEmbeddingRepository();
      final generatedAt = DateTime(2026, 7, 3);
      for (var index = 0; index < 5; index++) {
        await repository.saveEmbedding(AiEmbedding(
          id: 'summary:paged-$index',
          sourceType: AiEmbeddingSourceType.summary,
          sourceId: 'paged-$index',
          entryId: 'paged-$index',
          modelId: 'test',
          modelVersion: '1',
          dimensions: 2,
          vector: [index.toDouble(), 1],
          generatedAt: generatedAt,
          textHash: 'hash-$index',
        ));
      }

      final pages = await repository
          .scanByType(AiEmbeddingSourceType.summary, pageSize: 2)
          .toList();
      final prefs = await SharedPreferences.getInstance();

      expect(pages.map((page) => page.length), [1, 2, 2]);
      expect(
        pages.expand((page) => page).map((embedding) => embedding.id),
        [
          'summary:paged-0',
          'summary:paged-1',
          'summary:paged-2',
          'summary:paged-3',
          'summary:paged-4',
        ],
      );
      expect(
        prefs.getStringList('ai.embeddings.typeIndex.summary'),
        [
          'summary:paged-0',
          'summary:paged-1',
          'summary:paged-2',
          'summary:paged-3',
          'summary:paged-4',
        ],
      );
    });

    test('repairs embedding entry and type indexes from stored objects',
        () async {
      final entry = _entry(
        id: 'embedding-repair-entry',
        date: DateTime(2026, 7, 3),
        content: '这篇日记有孤立向量。',
      );
      final embedding = AiEmbedding(
        id: 'summary:${entry.id}',
        sourceType: AiEmbeddingSourceType.summary,
        sourceId: entry.id,
        entryId: entry.id,
        modelId: 'test',
        modelVersion: '1',
        dimensions: 2,
        vector: const [0.1, 0.2],
        generatedAt: entry.updatedAt,
        textHash: 'hash',
      );
      SharedPreferences.setMockInitialValues({
        'ai.embeddings.${embedding.id}': jsonEncode(embedding.toJson()),
        'ai.embeddings.entryIndex.${entry.id}': <String>['missing'],
        'ai.embeddings.entryIndex.empty-entry': <String>['missing'],
        'ai.embeddings.typeIndex.summary': <String>['missing'],
        'ai.embeddings.broken': '{broken',
      });
      const repository = AiEmbeddingRepository();

      final result = await repository.repairIndexes();
      final prefs = await SharedPreferences.getInstance();

      expect(result.objectCount, 2);
      expect(result.validObjectCount, 1);
      expect(result.invalidObjectCount, 1);
      expect(result.entryIndexCount, 1);
      expect(result.typeIndexCount, 1);
      expect(result.missingEntryReferences, 1);
      expect(result.missingTypeReferences, 1);
      expect(result.removedIndexReferences, 3);
      expect(prefs.getStringList('ai.embeddings.entryIndex.${entry.id}'),
          [embedding.id]);
      expect(prefs.getStringList('ai.embeddings.typeIndex.summary'),
          [embedding.id]);
      expect(
          prefs.containsKey('ai.embeddings.entryIndex.empty-entry'), isFalse);
      expect(prefs.containsKey('ai.embeddings.broken'), isFalse);
    });

    test('delete for entry removes orphaned embeddings without entry index',
        () async {
      final entry = _entry(
        id: 'embedding-delete-orphan-entry',
        date: DateTime(2026, 7, 3),
        content: '这篇日记删除时索引已经丢失。',
      );
      final embedding = AiEmbedding(
        id: 'summary:${entry.id}',
        sourceType: AiEmbeddingSourceType.summary,
        sourceId: entry.id,
        entryId: entry.id,
        modelId: 'test',
        modelVersion: '1',
        dimensions: 2,
        vector: const [0.1, 0.2],
        generatedAt: entry.updatedAt,
        textHash: 'hash',
      );
      SharedPreferences.setMockInitialValues({
        'ai.embeddings.${embedding.id}': jsonEncode(embedding.toJson()),
        'ai.embeddings.typeIndex.summary': <String>[embedding.id],
      });

      await const AiEmbeddingRepository().deleteForEntry(entry.id);
      final prefs = await SharedPreferences.getInstance();

      expect(prefs.containsKey('ai.embeddings.${embedding.id}'), isFalse);
      expect(prefs.getStringList('ai.embeddings.typeIndex.summary'), isEmpty);
      expect(
          await const AiEmbeddingRepository().listForEntry(entry.id), isEmpty);
    });
  });

  group('EmbeddingService', () {
    test('custom embedding HTTP 429 preserves the remote model and Retry-After',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var requests = 0;
      server.listen((request) async {
        requests++;
        if (requests == 1) {
          request.response.statusCode = 429;
          request.response.headers.set('Retry-After', '3');
        } else if (requests == 2) {
          request.response.write('{"data":[{"embedding":[1,2,3]}]}');
        } else {
          request.response.statusCode = 429;
          request.response.write('{"error":{"code":"insufficient_quota"}}');
        }
        await request.response.close();
      });
      SharedPreferences.setMockInitialValues({
        'ai.useOfficial': false,
        'ai.embeddingUseChatConfig': false,
        'ai.embeddingPlatform': 'OpenAI',
        'ai.embeddingBaseUrl': 'http://127.0.0.1:${server.port}/v1',
        'ai.embeddingApiKey': 'test-key',
        'ai.embeddingModel': 'configured-test-model',
      });
      const service = EmbeddingService();
      await expectLater(
        service.embedForAi('等待后再次请求'),
        throwsA(isA<AiClientException>()
            .having((error) => error.retryable, 'retryable', true)
            .having((error) => error.retryAfter, 'retryAfter',
                const Duration(seconds: 3))),
      );
      expect((await service.embedForAi('等待后再次请求')).modelId,
          'configured-test-model');
      await expectLater(
        service.embedForAi('服务没有余额'),
        throwsA(isA<AiClientException>()
            .having((error) => error.retryable, 'retryable', false)
            .having((error) => error.message, 'message', contains('余额不足'))),
      );
      expect(requests, 3);
    });

    test('creates stable normalized embeddings', () {
      const service = EmbeddingService();

      final first = service.embed('今天跑步 状态很好');
      final second = service.embed('今天跑步 状态很好');

      expect(first.dimensions, EmbeddingService.dimensions);
      expect(first.textHash, second.textHash);
      expect(first.vector, second.vector);
      expect(service.cosineSimilarity(first.vector, second.vector),
          closeTo(1, 0.0001));
    });

    test('keeps unrelated empty vectors at zero similarity', () {
      const service = EmbeddingService();

      final empty = service.embed('');
      final diary = service.embed('今天完成了日记分析设计');

      expect(service.cosineSimilarity(empty.vector, diary.vector), 0);
    });

    test('falls back to local embeddings when custom AI is unavailable',
        () async {
      SharedPreferences.setMockInitialValues({});
      const service = EmbeddingService();

      final result = await service.embedForAi('今天跑步 状态很好');

      expect(result.modelId, EmbeddingService.modelId);
      expect(result.modelVersion, EmbeddingService.modelVersion);
      expect(result.dimensions, EmbeddingService.dimensions);
    });

    test('falls back to local embeddings when independent provider unsupported',
        () async {
      SharedPreferences.setMockInitialValues({
        'ai.useOfficial': false,
        'ai.embeddingUseChatConfig': false,
        'ai.embeddingPlatform': 'Claude',
        'ai.embeddingBaseUrl': 'https://api.anthropic.com/v1',
        'ai.embeddingApiKey': 'test-key',
        'ai.embeddingModel': 'text-embedding-3-small',
      });
      const service = EmbeddingService();

      final result = await service.embedForAi('今天跑步 状态很好');

      expect(result.modelId, EmbeddingService.modelId);
      expect(result.modelVersion, EmbeddingService.modelVersion);
    });

    test('records remote embedding failure when remote embeddings return 404',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      });
      SharedPreferences.setMockInitialValues({
        'ai.useOfficial': false,
        'ai.embeddingUseChatConfig': false,
        'ai.embeddingPlatform': 'OpenAI',
        'ai.embeddingBaseUrl': 'http://127.0.0.1:${server.port}/v1',
        'ai.embeddingApiKey': 'test-key',
        'ai.embeddingModel': 'text-embedding-3-small',
      });
      const service = EmbeddingService();

      try {
        await expectLater(
          service.embedForAi('今天跑步 状态很好'),
          throwsA(isA<AiClientException>()),
        );
        final prefs = await SharedPreferences.getInstance();
        final signature = await service.currentTargetSignature();

        expect(prefs.getBool('ai.embeddingRemoteAvailable'), isFalse);
        expect(signature.modelId, EmbeddingService.modelId);
      } finally {
        await server.close(force: true);
      }
    });

    test('uses local embeddings for deepseek configuration', () async {
      SharedPreferences.setMockInitialValues({
        'ai.useOfficial': false,
        'ai.embeddingUseChatConfig': true,
        'ai.platform': 'DeepSeek',
        'ai.baseUrl': 'https://api.deepseek.com/v1',
        'ai.apiKey': 'test-key',
        'ai.embeddingModel': 'text-embedding-3-small',
      });
      const service = EmbeddingService();

      final signature = await service.currentTargetSignature();
      final prefs = await SharedPreferences.getInstance();

      expect(signature.modelId, EmbeddingService.modelId);
      expect(signature.modelVersion, EmbeddingService.modelVersion);
      expect(prefs.getBool('ai.embeddingRemoteAvailable'), isFalse);
    });

    test('reads malformed embedding json with safe defaults', () async {
      SharedPreferences.setMockInitialValues({
        'ai.embeddings.typeIndex.memory': <String>['memory:bad-vector'],
        'ai.embeddings.entryIndex.entry-1': <String>['memory:bad-vector'],
        'ai.embeddings.memory:bad-vector': jsonEncode({
          'id': 'memory:bad-vector',
          'sourceType': 'memory',
          'sourceId': 'bad-vector',
          'entryId': 'entry-1',
          'modelId': null,
          'modelVersion': 3,
          'dimensions': '4',
          'vector': [0.1, '0.2', 'bad', null, 3],
          'generatedAt': <String>['bad'],
          'textHash': 99,
        }),
      });

      final embedding = await const AiEmbeddingRepository().getBySource(
        sourceType: AiEmbeddingSourceType.memory,
        sourceId: 'bad-vector',
      );
      final byType = await const AiEmbeddingRepository().listByType(
        AiEmbeddingSourceType.memory,
      );

      expect(embedding?.id, 'memory:bad-vector');
      expect(embedding?.sourceType, AiEmbeddingSourceType.memory);
      expect(embedding?.sourceId, 'bad-vector');
      expect(embedding?.entryId, 'entry-1');
      expect(embedding?.modelId, 'unknown');
      expect(embedding?.modelVersion, '3');
      expect(embedding?.dimensions, 4);
      expect(embedding?.vector, [0.1, 0.2, 3.0]);
      expect(embedding?.textHash, '99');
      expect(byType.single.id, 'memory:bad-vector');
    });
  });

  group('AiSearchService', () {
    test('scoped phrase expansion respects sentence boundaries and exact hits', () async {
      SharedPreferences.setMockInitialValues({});
      const contents = {
        'near':'她借了书，我把信寄出去了。',
        'separate':'她借了书。信寄出去了。',
        'once':'她借了书，还借了书。',
        'exact':'借书，寄信。',
        'mixed':'我去借书，回家把信寄出去。',
      };
      await const DiaryRepository().saveImportedEntries([
        for (final item in contents.entries)
          _entry(id:item.key,date:DateTime(2025,3,2),content:item.value),
      ]);
      const search = AiSearchService(embeddingService:_FixedEmbeddingService());
      final matches = await search.searchWithinDiaries('借书 寄信',
          diaryIds:contents.keys.toSet()..remove('mixed'));
      expect(matches.map((m) => m.entryId), ['exact','near']);
      expect(matches.last.matchedTokens, ['借了书，我把信寄']);
      final mixed = await search.searchWithinDiaries('借书 寄信', diaryIds:{'mixed'});
      expect(mixed.single.matchedTokens.first, '借书，回家把信寄');
      expect((await search.search('借书 寄信')).map((m)=>m.entryId), unorderedEquals(['exact','mixed']));
    });
    test(
        'scoped companion search ranks eligible diaries before cutting the result list',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      final selected = _entry(
          id: 'repair-in-scope',
          date: DateTime(2025, 4, 3),
          content: '旧相册修复：今天给它换了蓝夹层。');
      await diaries.saveImportedEntries([
        selected,
        for (var index = 0; index < 36; index++)
          _entry(
              id: 'repair-outside-$index',
              date: DateTime(2026, 4, 1 + index),
              content: '旧相册修复计划：先准备胶布，再处理破损的旧相册。'),
      ]);
      const search =
          AiSearchService(embeddingService: _FixedEmbeddingService());
      const query = '旧相册修复计划胶布';
      expect(
          (await search.search(query, limit: 30)).map((item) => item.entryId),
          isNot(contains(selected.id)));
      final client = _AgentClient([
        {'action': 'search', 'query': query},
        {
          'action': 'answer',
          'answer': '这篇日记记了给旧相册换蓝夹层。',
          'claims': [
            {
              'text': '这篇日记记了给旧相册换蓝夹层。',
              'refs': ['T1']
            }
          ]
        },
      ]);
      final answer =
          await CompanionAnswerService(client: client, searchService: search)
              .answer('2025年4月，旧相册具体修了什么？');
      expect(answer.sources.single.sourceId, selected.id);
      expect(answer.sources.single.originalExcerpt, contains('蓝夹层'));
      expect(answer.sources.single.diaryDate, '2025-04-03');
      expect(client.prompts.last, isNot(contains('先准备胶布，再处理')));
    });

    test('unavailable diary evidence leaves the current insight context usable',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      final prior = _entry(
          id: 'offline-prior', date: DateTime(2025, 1, 1), content: '早上散步。');
      final current = _entry(
          id: 'offline-current',
          date: DateTime(2025, 1, 2),
          content: '今天也去了散步。');
      await diaries.saveEntry(prior);
      await diaries.saveEntry(current);
      final context = await const AiContextBuilder(
              searchService: _UnavailableDiaryEvidenceSearch())
          .buildForTodayInsight(current);
      expect(context.currentEntry?.id, current.id);
      expect(context.recentEntries.single.id, prior.id);
      expect(context.searchMatches, isEmpty);
      expect(context.budgetNotes, contains('diaryEvidence=unavailable'));
    });

    test('diary insight recalls old indexed evidence in chronological order',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      const summaries = EntrySummaryRepository();
      const embeddings = AiEmbeddingRepository();
      final earlier = _entry(
          id: 'history-old',
          date: DateTime(2024, 1),
          content: '以前常接临时晚班，后来我很需要可预期的休息。');
      final sameDay = _entry(
          id: 'history-morning',
          date: DateTime(2025, 8, 1, 8),
          content: '晨间记录，临时晚班使我调整了晚饭。');
      final current = _entry(
          id: 'history-current',
          date: DateTime(2025, 8, 1, 12),
          content: '今天临时晚班又来了，我在想休息时间。');
      final future = _entry(
          id: 'history-night',
          date: DateTime(2025, 8, 1, 22),
          content: '夜间记录，我最终答应了临时晚班。');
      for (final entry in [earlier, sameDay, current, future]) {
        await diaries.saveEntry(entry);
      }
      for (var i = 1; i <= 25; i++) {
        await diaries.saveEntry(_entry(
            id: 'history-filler-$i',
            date: DateTime(2025, 7, i),
            content: '记录植物的叶片和花纹。'));
      }
      final segment = const EntrySummaryService().buildSegments(earlier).first;
      await summaries.saveSegments(earlier.id, [segment]);
      for (final (type, id, entry) in [
        (AiEmbeddingSourceType.segment, segment.id, earlier),
        (AiEmbeddingSourceType.entry, earlier.id, earlier),
        (AiEmbeddingSourceType.entry, current.id, current),
        (AiEmbeddingSourceType.entry, future.id, future),
      ]) {
        await embeddings.saveEmbedding(AiEmbedding(
          id: '${type.name}:$id',
          sourceType: type,
          sourceId: id,
          entryId: entry.id,
          modelId: 'history-test',
          modelVersion: '1',
          dimensions: 2,
          vector: type == AiEmbeddingSourceType.entry && entry.id == earlier.id
              ? const [0.8, 0.6]
              : const [1, 0],
          generatedAt: entry.date,
          textHash: id,
        ));
      }

      final package =
          await const AiContextBuilder().buildForTodayInsight(current);
      expect(package.recentEntries.map((entry) => entry.id),
          isNot(contains(earlier.id)));
      expect(package.relatedMemories, isEmpty);
      expect(package.searchMatches.map((match) => match.entryId),
          [earlier.id, sameDay.id]);
      expect(package.searchMatches.first.reasons.first, contains('向量相似度'));
      expect(package.searchMatches.last.date, sameDay.date);

      final selected = package.searchMatches.first;
      expect(selected.sourceType, 'segment');
      final client = _AgentClient([
        {
          'reflection': '你以前也面对过临时晚班。',
          'related_memories': [
            {
              'title': '以前的晚班',
              'reason': '核对当时的处境',
              'entry_id': '${selected.sourceType}:${selected.sourceId}'
            },
            {'title': '还没有发生的记录', 'entry_id': future.id},
          ],
        },
      ]);
      final insight =
          await DiaryAnalysisService(client: client).analyzeEntry(current);
      // Re-open the matching original before offering an unarchived lead.
      expect(client.prompts.single, contains('可能有关的原段'));
      expect(client.prompts.single, contains('current_outcome'));
      expect(client.prompts.single, contains(earlier.content));
      expect(client.prompts.single, isNot(contains(future.content)));
      expect(client.prompts.single, contains(sameDay.content));
      expect(insight.relatedMemories.first.entryId, earlier.id);
      expect(insight.relatedMemories.last.entryId, isNull);
    });

    test('returns vector matches with similarity reasons', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const embeddingService = EmbeddingService();
      final entry = _entry(
        id: 'vector-entry',
        date: DateTime(2026, 7, 3),
        content: '晚上散步以后，焦虑明显下降，身体也放松了一些。',
      );
      await diaryRepository.saveEntry(entry);
      final segments = const EntrySummaryService().buildSegments(entry);
      final summary = const EntrySummaryService().buildSummary(entry, segments);
      await summaryRepository.saveSegments(entry.id, segments);
      await summaryRepository.saveSummary(summary);
      await _saveTestEmbedding(
        repository: embeddingRepository,
        service: embeddingService,
        entryId: entry.id,
        sourceType: AiEmbeddingSourceType.summary,
        sourceId: entry.id,
        text: [
          summary.brief,
          ...summary.keyPoints,
          ...summary.topics,
        ].join('\n'),
        generatedAt: DateTime(2026, 7, 3),
      );

      final matches = await const AiSearchService().search('散步后焦虑下降');

      expect(
          matches.map((match) => match.sourceType), contains('entry_summary'));
      expect(matches.first.reasons.join(' '), contains('向量相似度'));
      expect(matches.first.rerankSignals['semantic'], isNotNull);
      expect(matches.first.rerankSignals.keys, contains('keyword'));
    });

    test('reports search diagnostics for paged retrieval', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const embeddingService = EmbeddingService();
      final entry = _entry(
        id: 'diagnostic-search-entry',
        date: DateTime(2026, 7, 3),
        content: '晚上散步以后，焦虑明显下降，身体也放松了一些。',
      );
      await diaryRepository.saveEntry(entry);
      final summary = _summaryForTest(
        entry: entry,
        brief: '晚上散步以后焦虑明显下降',
        importance: 0.65,
        topics: const ['散步'],
      );
      await summaryRepository.saveSummary(summary);
      await _saveTestEmbedding(
        repository: embeddingRepository,
        service: embeddingService,
        entryId: entry.id,
        sourceType: AiEmbeddingSourceType.summary,
        sourceId: entry.id,
        text: summary.brief,
        generatedAt: DateTime(2026, 7, 3),
      );

      final response =
          await const AiSearchService().searchWithDiagnostics('散步后焦虑下降');

      expect(response.matches, isNotEmpty);
      expect(response.diagnostics.vectorPages, greaterThanOrEqualTo(1));
      expect(response.diagnostics.vectorEmbeddingsScanned,
          greaterThanOrEqualTo(1));
      expect(response.diagnostics.keywordPages, greaterThanOrEqualTo(1));
      expect(response.diagnostics.keywordEntriesScanned, 1);
      expect(response.diagnostics.debugSummary, contains('searchDiagnostics='));
    });

    test('fails loudly when embeddings are unavailable', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      final entry = _entry(
        id: 'search-keyword-fallback',
        date: DateTime(2026, 7, 3),
        content: '晚上散步以后，焦虑明显下降。',
      );
      await diaryRepository.saveEntry(entry);
      await summaryRepository.saveSummary(_summaryForTest(
        entry: entry,
        brief: '晚上散步以后焦虑明显下降',
        importance: 0.5,
        topics: const ['散步'],
      ));

      expect(
        () => const AiSearchService(
          embeddingService: _ThrowingEmbeddingService(),
        ).search('散步 焦虑'),
        throwsA(isA<StateError>()),
      );
    });

    test('uses summary importance as a rerank signal', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      final date = DateTime(2026, 7, 3);
      final low = _entry(
        id: 'low-importance-summary',
        date: date,
        content: '散步 焦虑',
      );
      final high = _entry(
        id: 'high-importance-summary',
        date: date.add(const Duration(days: 1)),
        content: '散步 焦虑',
      );
      await diaryRepository.saveEntry(low);
      await diaryRepository.saveEntry(high);
      await summaryRepository.saveSummary(_summaryForTest(
        entry: low,
        brief: '散步 焦虑',
        importance: 0.3,
      ));
      await summaryRepository.saveSummary(_summaryForTest(
        entry: high,
        brief: '散步 焦虑',
        importance: 0.82,
      ));

      final matches = await const AiSearchService().search('散步 焦虑');

      expect(matches.first.entryId, high.id);
      expect(matches.first.reasons.join(' '), contains('摘要重要度'));
    });

    test('uses structured people topic and emotion signals for rerank',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      final date = DateTime(2026, 7, 3);
      final plain = _entry(
        id: 'plain-search-summary',
        date: date,
        content: '散步以后焦虑下降。',
      );
      final structured = _entry(
        id: 'structured-search-summary',
        date: date,
        content: '和妈妈散步以后焦虑下降。',
      );
      await diaryRepository.saveEntry(plain);
      await diaryRepository.saveEntry(structured);
      await summaryRepository.saveSummary(_summaryForTest(
        entry: plain,
        brief: '散步以后焦虑下降',
        importance: 0.5,
      ));
      await summaryRepository.saveSummary(_summaryForTest(
        entry: structured,
        brief: '散步以后焦虑下降',
        importance: 0.5,
        topics: const ['散步'],
        people: const ['妈妈'],
        emotion: '焦虑',
      ));

      final matches = await const AiSearchService().search('妈妈 散步 焦虑');

      expect(matches.first.entryId, structured.id);
      expect(matches.first.reasons.join(' '), contains('人物匹配'));
      expect(matches.first.reasons.join(' '), contains('主题匹配'));
      expect(matches.first.reasons.join(' '), contains('情绪匹配'));
      expect(matches.first.rerankSignals['people'], 3);
      expect(matches.first.rerankSignals['topic'], 2);
      expect(matches.first.rerankSignals['emotion'], 1);
    });

    test('returns long term memory matches from vectors and keywords',
        () async {
      SharedPreferences.setMockInitialValues({});
      const memoryRepository = MemoryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const embeddingService = EmbeddingService();
      final date = DateTime(2026, 7, 3);
      final memory = MemoryEntry(
        id: 'memory:walk-recovery',
        sourceEntryId: 'memory-source-entry',
        date: date,
        createdAt: date,
        summary: '压力大时散步能帮助用户恢复状态，焦虑会下降。',
        keywords: const ['散步', '焦虑', '恢复'],
        emotion: '放松',
        people: const [],
        tags: const ['自我调节'],
        importance: 0.82,
        confidence: 0.76,
      );
      await memoryRepository.saveMemory(memory);
      await _saveTestEmbedding(
        repository: embeddingRepository,
        service: embeddingService,
        entryId: memory.sourceEntryId,
        sourceType: AiEmbeddingSourceType.memory,
        sourceId: memory.id,
        text: memory.summary,
        generatedAt: date,
      );

      final matches = await const AiSearchService().search('散步后焦虑下降');
      final memoryMatch =
          matches.firstWhere((match) => match.sourceType == 'memory');

      expect(memoryMatch.sourceId, memory.id);
      expect(memoryMatch.entryId, memory.sourceEntryId);
      expect(memoryMatch.reasons.join(' '), contains('向量相似度'));
      expect(memoryMatch.reasons.join(' '), contains('记忆重要度'));
      expect(memoryMatch.reasons.join(' '), contains('记忆置信度'));
      expect(memoryMatch.rerankSignals['confidence'], 0.76);
    });

    test('requires lexical or structured overlap for local vector matches',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const embeddingService = _FixedEmbeddingService();
      final entry = _entry(
        id: 'no-overlap-vector-entry',
        date: DateTime(2026, 7, 3),
        content: '我在图书馆安静地看书。',
      );
      await diaryRepository.saveEntry(entry);
      final summary = _summaryForTest(
        entry: entry,
        brief: '图书馆看书',
        importance: 0.5,
      );
      await summaryRepository.saveSummary(summary);
      await _saveTestEmbedding(
        repository: embeddingRepository,
        service: embeddingService,
        entryId: entry.id,
        sourceType: AiEmbeddingSourceType.summary,
        sourceId: entry.id,
        text: summary.brief,
        generatedAt: DateTime(2026, 7, 3),
      );

      final matches = await AiSearchService(
        embeddingService: embeddingService,
      ).search('星空');

      expect(matches, isEmpty);
    });

    test('still returns local vector matches when text overlaps', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const embeddingService = _FixedEmbeddingService();
      final entry = _entry(
        id: 'overlap-vector-entry',
        date: DateTime(2026, 7, 3),
        content: '晚上散步以后，焦虑明显下降。',
      );
      await diaryRepository.saveEntry(entry);
      final summary = _summaryForTest(
        entry: entry,
        brief: '晚上散步以后焦虑明显下降',
        importance: 0.65,
        topics: const ['散步'],
      );
      await summaryRepository.saveSummary(summary);
      await _saveTestEmbedding(
        repository: embeddingRepository,
        service: embeddingService,
        entryId: entry.id,
        sourceType: AiEmbeddingSourceType.summary,
        sourceId: entry.id,
        text: summary.brief,
        generatedAt: DateTime(2026, 7, 3),
      );

      final matches = await AiSearchService(
        embeddingService: embeddingService,
      ).search('散步 焦虑');

      expect(matches, isNotEmpty);
      expect(matches.first.reasons.join(' '), contains('向量相似度'));
    });

    test('uses memory lifecycle signals when ranking search matches', () async {
      SharedPreferences.setMockInitialValues({});
      const memoryRepository = MemoryRepository();
      final date = DateTime(2026, 7, 3);
      await memoryRepository.saveMemory(MemoryEntry(
        id: 'memory:lifecycle-low',
        sourceEntryId: 'low-memory-source',
        date: date,
        createdAt: date,
        summary: '散步后焦虑下降。',
        keywords: const ['散步', '焦虑'],
        emotion: '放松',
        people: const [],
        tags: const ['自我调节'],
        importance: 0.6,
        confidence: 0.56,
        decay: 0.8,
      ));
      await memoryRepository.saveMemory(MemoryEntry(
        id: 'memory:lifecycle-high',
        sourceEntryId: 'high-memory-source',
        date: date,
        createdAt: date,
        summary: '散步后焦虑下降。',
        keywords: const ['散步', '焦虑'],
        emotion: '放松',
        people: const [],
        tags: const ['自我调节'],
        importance: 0.6,
        confidence: 0.86,
        referenceCount: 3,
      ));

      final matches = await const AiSearchService().search('散步 焦虑');
      final memoryMatches =
          matches.where((match) => match.sourceType == 'memory').toList();

      expect(memoryMatches.first.sourceId, 'memory:lifecycle-high');
      expect(memoryMatches.first.reasons.join(' '), isNot(contains('历史引用')));
      expect(memoryMatches.first.rerankSignals['confidence'], 0.86);
      expect(memoryMatches.first.rerankSignals, isNot(contains('reference')));
      expect(
        memoryMatches
            .firstWhere((match) => match.sourceId == 'memory:lifecycle-low')
            .rerankSignals['decay'],
        -2,
      );
    });

    test('returns relationship matches with traceable signals', () async {
      SharedPreferences.setMockInitialValues({});
      const insightRepository = InsightRepository();
      await insightRepository.saveInsight(_insight(
        entryId: 'profile-search-source',
        date: DateTime(2026, 7, 1),
        profileCandidate: const ProfileUpdateCandidate(
          field: 'self_regulation',
          value: '散步可能帮助恢复状态',
          confidence: 0.64,
          evidence: [
            InsightEvidence(
              type: 'current_entry',
              id: 'profile-search-source#s1',
              summary: '散步帮助恢复',
            ),
          ],
        ),
      ));
      await insightRepository.saveInsight(_insight(
        entryId: 'relationship-search-source',
        date: DateTime(2026, 7, 2),
        relationshipUpdate: const RelationshipUpdateCandidate(
          personName: '妈妈',
          relationship: 'family',
          summary: '晚饭后沟通更平和',
          emotion: '平和',
          pattern: '晚间沟通更顺畅',
          confidence: 0.66,
          evidence: [
            InsightEvidence(
              type: 'current_entry',
              id: 'relationship-search-source#s1',
              summary: '晚间沟通',
            ),
          ],
        ),
      ));

      final matches = await const AiSearchService().search('妈妈 散步 恢复');
      final relationship =
          matches.firstWhere((match) => match.sourceType == 'relationship');
      final relationshipEmbedding =
          await const AiEmbeddingRepository().getBySource(
        sourceType: AiEmbeddingSourceType.relationship,
        sourceId: relationship.sourceId,
      );

      expect(
          matches.map((match) => match.sourceType), isNot(contains('profile')));
      expect(
        await const AiEmbeddingRepository().getBySource(
          sourceType: AiEmbeddingSourceType.profile,
          sourceId: 'self_regulation:散步可能帮助恢复状态',
        ),
        isNull,
      );
      expect(relationship.sourceId, '妈妈');
      expect(relationship.entryId, 'relationship-search-source');
      expect(relationship.reasons.join(' '), contains('关系匹配'));
      expect(relationship.rerankSignals['confidence'], 0.66);
      expect(relationship.rerankSignals['evidence'], 1);
      expect(relationshipEmbedding?.sourceType,
          AiEmbeddingSourceType.relationship);
      expect(relationshipEmbedding?.entryId, 'relationship-search-source');
    });

    test('respects relationship preferences in search', () async {
      SharedPreferences.setMockInitialValues({});
      const insightRepository = InsightRepository();
      const embeddingRepository = AiEmbeddingRepository();
      await insightRepository.saveInsight(_insight(
        entryId: 'relationship-preference-hidden',
        date: DateTime(2026, 7, 3),
        relationshipUpdate: const RelationshipUpdateCandidate(
          personName: '小林',
          relationship: '同事',
          summary: '讨论产品方案',
          confidence: 0.66,
        ),
      ));
      await const AiSearchService().search('夜间 小林');
      expect(
        await embeddingRepository.getBySource(
          sourceType: AiEmbeddingSourceType.relationship,
          sourceId: '小林',
        ),
        isNotNull,
      );
      await const AiProfilePreferenceRepository().setHidden(
        targetType: AiProfilePreferenceTargetType.relationship,
        targetId: '小林',
        hidden: true,
      );

      final matches = await const AiSearchService().search('散步 夜间 小林');

      expect(matches.map((match) => match.sourceId), isNot(contains('小林')));
      expect(
        await embeddingRepository.getBySource(
          sourceType: AiEmbeddingSourceType.relationship,
          sourceId: '小林',
        ),
        isNull,
      );
    });

    test('returns stone task matches from vectors and keywords', () async {
      SharedPreferences.setMockInitialValues({});
      const stoneRepository = StoneTaskRepository();
      const embeddingRepository = AiEmbeddingRepository();
      final date = DateTime(2026, 7, 3);
      await stoneRepository.saveTask(StoneTask(
        id: 'stone:walk-search',
        sourceEntryId: 'stone-source-entry',
        title: '晚饭后散步 10 分钟',
        description: '走一小圈即可，重点是恢复状态。',
        createdAt: date,
        updatedAt: date,
        tags: const ['散步', '恢复'],
        checkIns: [
          StoneTaskCheckIn(
            id: 'checkin:walk-search',
            createdAt: date,
            note: '完成了 8 分钟，感觉轻松一点。',
            sourceEntryId: 'stone-checkin-entry',
          ),
        ],
      ));

      final matches = await const AiSearchService().search('饭后散步 恢复');
      final stone = matches.firstWhere((match) => match.sourceType == 'stone');
      final embedding = await embeddingRepository.getBySource(
        sourceType: AiEmbeddingSourceType.stone,
        sourceId: stone.sourceId,
      );

      expect(stone.sourceId, 'stone:walk-search');
      expect(stone.entryId, 'stone-source-entry');
      expect(stone.summary, contains('最近进展'));
      expect(stone.reasons.join(' '), contains('关键词重合'));
      expect(embedding?.sourceType, AiEmbeddingSourceType.stone);
      expect(embedding?.entryId, 'stone-source-entry');

      await stoneRepository.deleteTask('stone:walk-search');
      await const AiSearchService().search('饭后散步 恢复');

      expect(
        await embeddingRepository.getBySource(
          sourceType: AiEmbeddingSourceType.stone,
          sourceId: 'stone:walk-search',
        ),
        isNull,
      );
    });

    test(
        'returns archived long term memories in explicit search with penalties',
        () async {
      SharedPreferences.setMockInitialValues({});
      final date = DateTime(2026, 7, 3);
      await const MemoryRepository().saveMemory(MemoryEntry(
        id: 'memory:archived-search',
        sourceEntryId: 'archived-source-entry',
        date: date,
        createdAt: date,
        summary: '散步后焦虑下降。',
        keywords: const ['散步', '焦虑'],
        emotion: '放松',
        people: const [],
        tags: const ['自我调节'],
        archived: true,
      ));

      final matches = await const AiSearchService().search('散步 焦虑');
      final archived = matches
          .firstWhere((match) => match.sourceId == 'memory:archived-search');

      expect(archived.sourceType, 'memory');
      expect(archived.reasons.join(' '), contains('已归档记忆'));
      expect(archived.rerankSignals['archived'], -1);
    });
  });

  group('PeriodSummaryService', () {
    test('manual refresh clears only the requested reading before processing', () async {
      SharedPreferences.setMockInitialValues({'ai.analysis.jobs.paused': true});
      const periods = PeriodSummaryRepository();
      const summaries = EntrySummaryRepository();
      const queue = AiAnalysisQueueRepository();
      final date = DateTime(2025,12,16);
      final diary = _entry(id:'regenerate', date:date, content:'原文');
      await summaries.saveSummary(_summaryForTest(entry:diary,brief:'索引',importance:0.6)
          .copyWith(dayNarrative:'旧日分析',dayTitle:'旧标题',dayUserLine:'自己的记录'));
      for(final type in [PeriodSummaryType.month,PeriodSummaryType.year]) {
        await periods.saveSummary(_periodSummaryForTest(
          id:type==PeriodSummaryType.month?'month:2025-12':'year:2025',
          type:type,start:date,brief:'上一次生成'));
      }
      await queue.enqueueEntry(diary,refresh:true);
      final day = await summaries.getSummary(diary.id);
      expect(day!.dayNarrative,isEmpty);
      expect(day.dayUserLine,'自己的记录');
      expect(day.brief,'索引');
      await queue.enqueueYearSummary(2025,includeMonthSummaries:false);
      expect(await periods.getSummary('year:2025'),isNull);
      expect(await periods.getSummary('month:2025-12'),isNotNull);
      await queue.enqueueMonthSummary(date);
      expect(await periods.getSummary('month:2025-12'),isNull);
    });

    test('year summary skips months that no longer have active diaries',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      const periods = PeriodSummaryRepository();
      final removed = _entry(id: 'last-june-entry', date: DateTime(2026, 6, 3));
      final kept = _entry(id: 'kept-july-entry');
      await diaries.saveImportedEntries([removed, kept]);
      await periods.saveSummary(_periodSummaryForTest(
        id: PeriodSummaryRepository.monthId(removed.date),
        type: PeriodSummaryType.month,
        start: DateTime(2026, 6),
        brief: 'removed month evidence',
      ));
      await diaries.moveToTrash(removed.id);
      final client = _PeriodSummaryAiClientService();

      await PeriodSummaryService(client: client)
          .buildYearSummary(2026, await diaries.listEntriesForYear(2026));

      expect(client.requestCount, 1);
      expect(client.lastUserPrompt, isNot(contains('removed month evidence')));
      expect(client.lastUserPrompt, isNot(contains('去年七月开始尝试散步恢复')));
    });

    test('period summary keeps context debug summary and legacy defaults',
        () async {
      final date = DateTime(2026, 7, 3);
      final summary = PeriodSummary(
        id: 'month:2026-07',
        type: PeriodSummaryType.month,
        startDate: DateTime(2026, 7),
        endDate: DateTime(2026, 7, 31, 23, 59, 59),
        generatedAt: date,
        entryCount: 1,
        brief: '七月摘要',
        themes: const ['散步'],
        emotions: const ['放松'],
        representativeEntryIds: const ['entry'],
        generator: 'test',
        contextDebugSummary: 'periodSummary sources=3',
        contextSourceLines: const ['entry_summary:e1 | 2026-07-03 | 散步'],
      );
      final restored = PeriodSummary.fromJson(summary.toJson());
      final legacy = PeriodSummary.fromJson({
        'id': 'legacy',
        'type': 'month',
        'startDate': date.toIso8601String(),
        'endDate': date.toIso8601String(),
        'generatedAt': date.toIso8601String(),
        'entryCount': <String>['bad'],
        'contextSourceLines': 'bad',
      });
      final malformed = PeriodSummary.fromJson({
        'id': 12,
        'type': <String>['month'],
        'startDate': <String>['bad'],
        'endDate': null,
        'generatedAt': 3,
        'themes': 'bad',
        'contextDebugSummary': <String>['bad'],
      });

      expect(restored.contextDebugSummary, 'periodSummary sources=3');
      expect(restored.contextSourceLines.single, contains('entry_summary:e1'));
      expect(legacy.contextDebugSummary, '');
      expect(legacy.contextSourceLines, isEmpty);
      expect(malformed.id, '');
      expect(malformed.contextDebugSummary, '');
    });

    test('period summary repository ignores invalid stored values', () async {
      SharedPreferences.setMockInitialValues({
        'ai.periodSummaries.list': <String>['not-json'],
        'ai.periodSummaries.broken': '{broken',
        'ai.periodSummaries.array': '[]',
      });
      const repository = PeriodSummaryRepository();

      expect(await repository.getSummary('list'), isNull);
      expect(await repository.getSummary('broken'), isNull);
      expect(await repository.getSummary('array'), isNull);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.get('ai.periodSummaries.list'), ['not-json']);
      expect(prefs.get('ai.periodSummaries.broken'), isNull);
      expect(prefs.get('ai.periodSummaries.array'), isNull);
    });

    test('period summary repository lists recent summaries first', () async {
      SharedPreferences.setMockInitialValues({});
      const repository = PeriodSummaryRepository();
      final oldDate = DateTime(2026, 7, 1);
      final newDate = DateTime(2026, 7, 3);
      await repository.saveSummary(PeriodSummary(
        id: 'month:2026-06',
        type: PeriodSummaryType.month,
        startDate: DateTime(2026, 6),
        endDate: DateTime(2026, 6, 30, 23, 59, 59),
        generatedAt: oldDate,
        entryCount: 1,
        brief: '六月摘要',
        themes: const [],
        emotions: const [],
        representativeEntryIds: const [],
        generator: 'test',
      ));
      await repository.saveSummary(PeriodSummary(
        id: 'month:2026-07',
        type: PeriodSummaryType.month,
        startDate: DateTime(2026, 7),
        endDate: DateTime(2026, 7, 31, 23, 59, 59),
        generatedAt: newDate,
        entryCount: 2,
        brief: '七月摘要',
        themes: const ['散步'],
        emotions: const [],
        representativeEntryIds: const [],
        generator: 'test',
      ));

      final summaries = await repository.listSummaries();

      expect(summaries.map((summary) => summary.id),
          ['month:2026-07', 'month:2026-06']);
    });

    test('period summary repository marks summaries stale for changed entries',
        () async {
      SharedPreferences.setMockInitialValues({});
      const repository = PeriodSummaryRepository();
      final date = DateTime(2026, 7, 3);
      await repository.saveSummary(PeriodSummary(
        id: 'month:2026-07',
        type: PeriodSummaryType.month,
        startDate: DateTime(2026, 7),
        endDate: DateTime(2026, 7, 31, 23, 59, 59),
        generatedAt: date,
        entryCount: 1,
        brief: '七月摘要',
        themes: const ['散步'],
        emotions: const [],
        representativeEntryIds: const ['deleted-entry'],
        generator: 'test',
        coveredEntryIds: const ['deleted-entry'],
      ));
      await repository.saveSummary(PeriodSummary(
        id: 'year:2026',
        type: PeriodSummaryType.year,
        startDate: DateTime(2026),
        endDate: DateTime(2026, 12, 31, 23, 59, 59),
        generatedAt: date,
        entryCount: 1,
        brief: '全年摘要',
        themes: const [],
        emotions: const [],
        representativeEntryIds: const [],
        generator: 'test',
        coveredEntryIds: const ['deleted-entry'],
        contextSourceLines: const [
          'period_entry:deleted-entry | 2026-07-03 | 散步',
        ],
      ));
      await repository.saveSummary(PeriodSummary(
        id: 'month:2026-08',
        type: PeriodSummaryType.month,
        startDate: DateTime(2026, 8),
        endDate: DateTime(2026, 8, 31, 23, 59, 59),
        generatedAt: date,
        entryCount: 1,
        brief: '八月摘要',
        themes: const [],
        emotions: const [],
        representativeEntryIds: const ['kept-entry'],
        generator: 'test',
      ));

      await repository.deleteForEntry('deleted-entry');

      expect(await repository.getSummary('month:2026-07'), isNotNull);
      expect(await repository.getSummary('year:2026'), isNotNull);
      expect(await repository.getSummary('month:2026-08'), isNotNull);
      expect(
          (await repository.getStatus('month:2026-07'))?.needsUpdate, isTrue);
      expect((await repository.getStatus('year:2026'))?.needsUpdate, isTrue);
      expect((await repository.getStatus('month:2026-08'))?.needsUpdate,
          isNot(isTrue));
    });

    test('diary additions mark existing period summaries stale', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const periodRepository = PeriodSummaryRepository();
      final date = DateTime(2026, 7, 3);
      await periodRepository.saveSummary(PeriodSummary(
        id: PeriodSummaryRepository.monthId(DateTime(2026, 7)),
        type: PeriodSummaryType.month,
        startDate: DateTime(2026, 7),
        endDate: DateTime(2026, 7, 31, 23, 59, 59),
        generatedAt: date,
        entryCount: 4,
        brief: '七月摘要',
        themes: const [],
        emotions: const [],
        representativeEntryIds: const ['old-entry-1'],
        generator: 'ai-month-summary-v1',
        coveredEntryIds: const [
          'old-entry-1',
          'old-entry-2',
          'old-entry-3',
          'old-entry-4',
        ],
      ));
      await periodRepository.saveSummary(PeriodSummary(
        id: PeriodSummaryRepository.yearId(2026),
        type: PeriodSummaryType.year,
        startDate: DateTime(2026),
        endDate: DateTime(2026, 12, 31, 23, 59, 59),
        generatedAt: date,
        entryCount: 4,
        brief: '年度摘要',
        themes: const [],
        emotions: const [],
        representativeEntryIds: const ['old-entry-1'],
        generator: 'ai-year-summary-v1',
        coveredEntryIds: const [
          'old-entry-1',
          'old-entry-2',
          'old-entry-3',
          'old-entry-4',
        ],
      ));

      await diaryRepository.saveEntry(_entry(
        id: 'new-period-entry',
        date: DateTime(2026, 7, 20),
        content: '新增日记。',
      ));

      final monthStatus = await periodRepository.getStatus(
        PeriodSummaryRepository.monthId(DateTime(2026, 7)),
      );
      final yearStatus = await periodRepository.getStatus(
        PeriodSummaryRepository.yearId(2026),
      );

      expect(monthStatus?.needsUpdate, isTrue);
      expect(monthStatus?.changedEntryIds, ['new-period-entry']);
      expect(monthStatus?.baseEntryCount, 4);
      expect(monthStatus?.currentEntryCount, 1);
      expect(monthStatus?.shouldAutoUpdate(), isFalse);
      expect(yearStatus?.needsUpdate, isTrue);
    });

    test('diary content edits invalidate the relevant saved period summary',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const periodRepository = PeriodSummaryRepository();
      final original = _entry(
        id: 'edited-period-entry',
        date: DateTime(2026, 7, 20),
        content: '原始内容。',
      );
      await diaryRepository.saveEntry(original);
      await periodRepository.saveSummary(PeriodSummary(
        id: PeriodSummaryRepository.monthId(DateTime(2026, 7)),
        type: PeriodSummaryType.month,
        startDate: DateTime(2026, 7),
        endDate: DateTime(2026, 7, 31, 23, 59, 59),
        generatedAt: DateTime(2026, 7, 31),
        entryCount: 1,
        brief: '七月摘要',
        themes: const [],
        emotions: const [],
        representativeEntryIds: const ['edited-period-entry'],
        generator: 'ai-month-summary-v1',
        coveredEntryIds: const ['edited-period-entry'],
      ));

      await diaryRepository.saveEntry(DiaryEntry(
        id: original.id,
        date: original.date,
        createdAt: original.createdAt,
        content: '小修改。',
        location: original.location,
        weather: original.weather,
        temperature: original.temperature,
        updatedAt: original.updatedAt.add(const Duration(minutes: 1)),
      ));

      final status = await periodRepository.getStatus(
        PeriodSummaryRepository.monthId(DateTime(2026, 7)),
      );
      expect(status?.needsUpdate, isTrue);
      expect(status?.changedEntryIds, ['edited-period-entry']);
    });

    test('builds month summary for scoped entries only', () async {
      SharedPreferences.setMockInitialValues({});
      final entries = [
        _entry(
          id: 'june-entry',
          date: DateTime(2026, 6, 10),
          content: '六月记录',
        ),
        _entry(
          id: 'july-entry',
          date: DateTime(2026, 7, 1),
          content: '七月记录',
        ),
      ];

      final summary = await const PeriodSummaryService()
          .buildMonthSummary(DateTime(2026, 7), entries);

      expect(summary.type, PeriodSummaryType.month);
      expect(summary.entryCount, 1);
      expect(summary.brief, contains('2026年7月 共记录 1 篇日记'));
      expect(summary.representativeEntryIds, contains('july-entry'));
      expect(summary.representativeEntryIds, isNot(contains('june-entry')));
      expect(summary.contextDebugSummary, contains('periodSummary'));
      expect(summary.contextDebugSummary, contains('sources='));
    });

    test('builds AI month summary with status and prompt trace', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const periodRepository = PeriodSummaryRepository();
      final client = _PeriodSummaryAiClientService(useMonthQuoteSlots: true);
      final entry = _entry(
        id: 'ai-month-entry',
        date: DateTime(2026, 7, 6),
        content: '这个月开始规律散步，也更能觉察焦虑。',
      );
      await diaryRepository.saveEntry(entry);

      await _seedPeriodThreads([..._earlierPeriodEntries(), entry]);
      final summary = await PeriodSummaryService(client: client)
          .buildMonthSummary(DateTime(2026, 7), [entry]);
      final status =
          await periodRepository.getStatus(PeriodSummaryRepository.monthId(
        DateTime(2026, 7),
      ));
      final trace = await const AiPromptTraceRepository()
          .getTrace(PeriodSummaryRepository.monthId(DateTime(2026, 7)));

      expect(summary.generator, 'ai-thread-v2');
      expect(summary.monthlyContext?.proposal, isNotNull);
      expect(summary.monthlyContext!.text, isNot(contains('{{')));
      expect(summary.passages, hasLength(2));
      expect(status?.state, PeriodSummaryState.completed);
      expect(trace?.scenario, 'periodSummary');
      expect(client.lastUserPrompt, contains('source_catalog'));
      expect(client.lastUserPrompt, contains('ai-month-entry'));
      expect(client.lastUserPrompt, isNot(contains('稳定画像')));
    });

    test('month renders explicit historical source slots in story body', () async {
      SharedPreferences.setMockInitialValues({});
      final entries = List.generate(3, (index) => _entry(
        id: 'month-slot-$index',
        date: DateTime(2026, 7, index + 1),
        content: '散步时停在第$index个路口，等灯时把呼吸放慢。',
      ));
      final prior = _earlierPeriodEntries();
      await _seedPeriodThreads([...prior, ...entries]);
      final additional = _entry(
        id: 'month-direct-quote',
        date: DateTime(2026, 7, 12),
        content: '我翻了旧聊天，才发现最先说改天的人是我。',
      );
      const counterQuote = '在楼梯上我已经想好第一句话，真见到人时却先问吃没吃饭。';
      const counterOutcome = '吃完饭也没用上我预想的那句开场白。';
      final counter = _entry(
        id: 'month-counter-outcome',
        date: DateTime(2026, 7, 8),
        content: '$counterQuote$counterOutcome',
      );
      const diaries = DiaryRepository();
      await diaries.saveEntry(additional);
      await diaries.saveEntry(counter);
      final earlierDirect = _entry(
        id: 'month-earlier-direct-quote',
        date: DateTime(2026, 6, 18),
        content: '回家才想到其实可以就近问一句。把那句话写下来，明天见了人就当面问。',
      );
      await diaries.saveEntry(earlierDirect);
      const priorOverread = '核对付款时间说明你把开口往后推';
      final priorSource = ThreadEvidence.anchor(earlierDirect,
          earlierDirect.content, ThreadIncrement.newEvidence, '上月原文', earlierDirect.date);
      final priorProposal = NarrativeProposal.create(
        scope: 'month:2026-06',
        hypothesis: 'defer_question_until_checked',
        claim: priorOverread,
        question: '你真的在等把所有事查清楚才愿意问吗？',
        threadIds: {ThreadObservation.idFor(NarrativeThreadType.event, '散步恢复')},
        sources: [priorSource],
      );
      await const PeriodSummaryRepository().saveSummary(PeriodSummary(
        id: 'month:2026-06',
        type: PeriodSummaryType.month,
        startDate: DateTime(2026, 6),
        endDate: DateTime(2026, 6, 30, 23, 59),
        generatedAt: DateTime(2026, 7),
        entryCount: 1,
        brief: priorOverread,
        themes: const [],
        emotions: const [],
        representativeEntryIds: [earlierDirect.id],
        generator: 'ai-thread-v2',
        passages: [
          PeriodPassage(text: priorOverread, entryIds: [earlierDirect.id],
              proposal: priorProposal, direction: 'continuing'),
        ],
      ));
      final repeatedQuote = _entry(
        id: 'month-repeated-dated-quote',
        date: DateTime(2026, 7, 15),
        content: '翻出那段记录，才发现最先说改天的人是我。',
      );
      await diaries.saveEntry(repeatedQuote);
      await const MemoryRepository().threads().replaceObservations(counter, [
        ThreadObservation(
          ThreadObservation.idFor(NarrativeThreadType.event, '散步恢复'),
          NarrativeThreadType.event,
          '散步恢复',
          ThreadEvidence.anchor(counter, counterQuote,
              ThreadIncrement.counterExample, '当场换了第一句话', counter.date),
        ),
      ]);
      var replied = false;
      final client = _PeriodSummaryAiClientService(
        useMonthQuoteSlots: true,
        extraMonthText: '七月十二日和七月十五日都写「才发现最先说改天的人是我」。'
            '2026-06-18你写「回家才想到其实可以就近问一句……明天见了人就当面问」。',
        monthReview: (index) => index == 1
            ? {
                'action': 'replace_question',
                'reason': '旧问句没有指向写下改天的具体情境',
                'question': '七月十二日发现先说改天的是自己，这次“留个余地”改变了你后来想问的话吗？',
              }
            : {'action': 'accept'},
        beforeReply: () async {
          if (replied) return;
          replied = true;
          throw const AiClientException('测试中的网关返回不完整 JSON',
              gatewayDetails: 'reason=INVALID_JSON；requestId=month-test');
        },
      );
      final monthEntries = [...entries, additional, counter, repeatedQuote];
      final summary = await PeriodSummaryService(client: client)
          .buildMonthSummary(DateTime(2026, 7), monthEntries);
      expect(summary.generator, 'ai-thread-v2');
      expect(client.requestCount, 2);
      expect(summary.passages, hasLength(2));
      for (final passage in summary.passages) {
        expect(passage.text, isNot(contains('{{')));
        final historical = passage.proposal!.sources.firstWhere((item) => item.date.month != 7);
        expect(passage.text, contains(historical.quote));
        final cited = passage.proposal!.sources.singleWhere(
            (source) => source.entryId == additional.id);
        expect(cited.matches(additional), isTrue);
        expect(cited.role, EvidenceRole.dayObservation);
        expect(passage.proposal!.sources.any((source) => source.matches(repeatedQuote)), isTrue);
        final omitted = passage.proposal!.sources.singleWhere(
            (source) => source.entryId == earlierDirect.id);
        expect(omitted.matches(earlierDirect), isTrue);
        expect(omitted.quote, contains('把那句话写下来'));
      }
      final observing =
          summary.passages.singleWhere((item) => item.direction == 'observing');
      expect(observing.proposal!.question, isEmpty);
      expect(client.authorCalls, 0);
      expect(summary.outlook, isEmpty);
      final saved = summary.toJson();
      final row = (saved['passages'] as List).first as Map;
      const original = '你写下「还要多久？」。那一刻还悬着。';
      row['text'] = '${original}你的想法是“再等一会儿”，还是就此停下？';
      saved['brief'] = row['text'];
      final legacy = PeriodSummary.fromJson(saved);
      expect(legacy.brief, original);
      expect(legacy.passages.first.proposal!.claim, original);
      expect(summary.passages.every((p) => p.proposal?.toJson().containsKey('verdict_question') != true), isTrue);
      expect(observing.text, isNot(startsWith('7 月 12 日，你写下')));
      expect(observing.text, isNot(contains('可能给以后回看留一个具体落点')));
      expect(observing.text, isNot(contains('代价可能是当时的感受被搁在后面')));
      final active =
          summary.passages.singleWhere((item) => item.direction == 'continuing');
      expect(active.text, isNot(contains('还有一处对照')));
      expect(active.proposal!.sources.map((s) => s.quote),contains('$counterQuote$counterOutcome'));
      expect(active.proposal!.sources.singleWhere(
          (item) => item.entryId == counter.id).matches(counter), isTrue);
      expect(client.lastUserPrompt, contains('previous_month_threads'));
      final prompt = jsonDecode(client.lastUserPrompt!) as Map;
      expect((prompt['previous_quote_catalog'] as Map).values,
          contains('2026-06-18「${earlierDirect.content}」'));
      expect(client.lastUserPrompt, isNot(contains(priorOverread)));
      expect(summary.previousContext.join(), isNot(contains(priorOverread)));
      expect(summary.previousContext, isNotEmpty);
      final edited = _PeriodSummaryAiClientService(
        useMonthQuoteSlots: true,
        extraMonthText: client.extraMonthText,
        monthReview: (i) => i == 1 ? {
          'action': 'replace_passage', 'reason':'将解释收窄到已写下的选择',
          'claim':'你记下改天这件事，也许是想留个余地。原来的想法还悬着。',
          'question':'你当时想给什么留一点余地？',
        } : {'action':'accept'},
      );
      final repairedMonth = await PeriodSummaryService(client: edited)
          .buildMonthSummary(DateTime(2026, 7), monthEntries);
      expect(edited.requestCount, 1);
      expect(repairedMonth.passages.last.text, contains('原来的想法还悬着'));
      expect(repairedMonth.passages.last.proposal!.claim, repairedMonth.passages.last.text);
      expect(repairedMonth.passages.first.text, summary.passages.first.text);
      await const PeriodSummaryRepository().saveSummary(summary);
      final wrong = _PeriodSummaryAiClientService(
        useMonthQuoteSlots: true,
        extraMonthText: '2026-07-08，你写下「才发现最先说改天的人是我」。',
      );
      final preserved = await PeriodSummaryService(client: wrong)
          .buildMonthSummary(DateTime(2026, 7), monthEntries);
      expect(preserved.generatedAt, summary.generatedAt);
      expect(wrong.requestCount, 2);
      expect((await const PeriodSummaryRepository().getStatus(summary.id))?.message,
          contains('日期与直引未能对应'));
      final withoutQuestion = _PeriodSummaryAiClientService(
        useMonthQuoteSlots: true,
        omitMonthlyVerdictQuestion: true,
      );
      final retained = await PeriodSummaryService(client: withoutQuestion)
          .buildMonthSummary(DateTime(2026, 7), monthEntries);
      expect(retained.generator, startsWith('ai-'));
      expect(retained.passages, isNotEmpty);
      expect(retained.passages.first.proposal!.question, isEmpty);
      expect(withoutQuestion.requestCount, 1);
      await const PeriodSummaryRepository().saveSummary(summary);
      final semanticFailure = _PeriodSummaryAiClientService(
        useMonthQuoteSlots: true,
        monthReview: (_) => {
          'action': 'reject',
          'reason': '支付核对和当场换开场白是两件事',
        },
      );
      final unchanged = await PeriodSummaryService(client: semanticFailure)
          .buildMonthSummary(DateTime(2026, 7), monthEntries);
      expect(unchanged.brief,unchanged.editorialTrace!['writing']);
      expect(semanticFailure.authorCalls,1);
      expect(semanticFailure.requestCount,1);
      expect(unchanged.contextDebugSummary,contains('支付核对和当场换开场白是两件事'));
      expect(unchanged.editorialTrace!['unresolved_indices'],isNotEmpty);
      final mixedRewrite = _PeriodSummaryAiClientService(
        useMonthQuoteSlots: true,
        monthReview: (index) => index == 0
            ? {
                'action': 'replace_question',
                'reason': '问句误把核对账目当成了开口前的准备',
                'question': '想到要查支付记录和想到该怎么开口，是同一种犹豫吗？',
              }
            : {'action': 'accept'},
      );
      final preservedAfterRewrite = await PeriodSummaryService(client: mixedRewrite)
          .buildMonthSummary(DateTime(2026, 7), monthEntries);
      expect(preservedAfterRewrite.passages.first.proposal!.question, isEmpty);
      expect(mixedRewrite.authorCalls, 0);
      await const PeriodSummaryRepository().saveSummary(summary);
      await const MemoryRepository().saveUserCorrection(
        target: 'period:${summary.id}',
        label: '月总结首段',
        text: '首段只写这一场对话。',
        sourceIds: monthEntries.map((entry) => entry.id),
      );
      final focused = await PeriodSummaryService(
              client: _PeriodSummaryAiClientService(useMonthQuoteSlots: true))
          .buildMonthSummary(DateTime(2026, 7), monthEntries);
      expect(focused.contextDebugSummary, contains('只重写首段'));
      expect(focused.passages.first.text, isNot(summary.passages.first.text));
      expect(focused.passages.last.toJson(), summary.passages.last.toJson());

      const exactCorrection = '第一条请只用 7 月 1 日这一篇，不要引入付款场景。';
      await const MemoryRepository().saveUserCorrection(
        target: 'period:${summary.id}',
        label: '月总结首段',
        text: exactCorrection,
        sourceIds: monthEntries.map((entry) => entry.id),
      );
      final violation = _PeriodSummaryAiClientService(
        extraMonthText: '7 月 12 日也有一处对照。',
      );
      final held = await PeriodSummaryService(client: violation)
          .buildMonthSummary(DateTime(2026, 7), monthEntries);
      expect(held.generatedAt, focused.generatedAt);
      expect((await const PeriodSummaryRepository().getStatus(summary.id))?.message,
          contains('违反用户修正'));
      expect(violation.requestCount, 2);

      const repeatedReading = '在路口停下来可能也是在给呼吸留一点时间。';
      final correctedClient = _PeriodSummaryAiClientService(extraMonthText: repeatedReading);
      final corrected = await PeriodSummaryService(client: correctedClient)
          .buildMonthSummary(DateTime(2026, 7), monthEntries);
      expect(corrected.passages.first.entryIds, [entries.first.id]);
      expect(corrected.passages.first.direction, 'observing');
      expect(repeatedReading.allMatches(corrected.passages.first.text), hasLength(1));
      expect(corrected.passages.last.toJson(), focused.passages.last.toJson());
      expect(corrected.evidenceBoundary, contains('未写到的时段'));
      expect(correctedClient.lastMonthReview, contains(exactCorrection));

      final scopeViolation = _PeriodSummaryAiClientService(
        extraMonthText: '后来才想到查支付记录。',
        monthReview: (_) => {
          'action': 'reject',
          'reason': '首段仍写到了用户要求排除的付款场景。',
        },
      );
      final heldAfterReview = await PeriodSummaryService(client: scopeViolation)
          .buildMonthSummary(DateTime(2026, 7), monthEntries);
      expect(heldAfterReview.generatedAt, corrected.generatedAt);
      expect((await const PeriodSummaryRepository().getStatus(summary.id))?.message,
          contains('要求排除的付款场景'));
    });

    test('annual writing preserves a short reading of 122 repeated entries and a longer one of three', () async {
      for (final n in [122, 3]) {
        SharedPreferences.setMockInitialValues({});
        final entries = [for (var i=0;i<n;i++)
          _entry(id:'density-$i',date:DateTime(2026,1,1+i*2),content:n==122
            ? '上班，午睡，等晚上。' : ['今天从医院回家。','决定不再续租。','第一次自己搬家。'][i])];
        await const DiaryRepository().saveImportedEntries(entries);
        final client = _PeriodSummaryAiClientService();
        final generated = await PeriodSummaryService(client:client).buildYearSummary(2026,entries);
        final saved = (await const PeriodSummaryRepository().getSummary('year:2026'))!;
        final input = (jsonDecode(client.lastUserPrompt!)['entries'] as List);
        expect(input.length,n==122 ? 1 : 3);
        if (n == 122) {
          expect(input.single['repeated_text'], true);
          for (final key in ['date','last_date','repetitions']) {
            expect(input.single.containsKey(key), isFalse);
          }
          expect(saved.passageSourceVersions, hasLength(n));
        } else {
          expect(input.map((e) => e['date']), entries.map((e) => e.dayKey));
        }
        expect(saved.coveredEntryIds.length,n);
        expect(saved.brief,generated.brief);
        expect(saved.brief.split('\n\n').length,n==122 ? 1 : 2);
        expect(saved.outlook,isEmpty);
        expect(client.lastSystemPrompt, isNot(contains('固定三段')));
      }
    });

    test('monthly and yearly relationship slots count distinct outcomes before sampling', () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      const repeated = '小林来还画笔。说有事，放下就走了。';
      const different = '小林来还画笔。留下来陪我画到天黑。';
      final entries = [
        for (var day = 1; day <= 9; day++)
          _entry(id:'brush-$day', date:DateTime(2025,3,day),
              content:'# 小林\n\n${day == 4 ? different : repeated}'),
      ];
      await diaries.saveImportedEntries(entries);
      for (final entry in entries) {
        await const InsightRepository().saveInsight(DiaryInsight(
          entryId:entry.id, entryDate:entry.date, generatedAt:entry.updatedAt,
          reflection:'', relatedMemories:const [], emotion:'', keywords:const [],
          people:const ['小林'], stoneTitle:'', stoneDescription:'',
          memorySummary:'', memoryTags:const [],
        ));
      }
      final service = NarrativePeriodService(diaries, _AgentClient([]));
      for (final year in [false,true]) {
        final hits = await service.relationshipEvidence(entries,
            year ? DateTime(2025) : DateTime(2025,3),
            year ? DateTime(2025,12,31) : DateTime(2025,3,31),
            const NarrativeRelationshipNames(), yearly:year);
        expect(hits.map((h) => h.evidence.quote), unorderedEquals([repeated,different]));
        expect(hits.singleWhere((h) => h.evidence.quote == different).evidence.entryId, 'brush-4');
      }
    });

    test('planning trace separates a skipped call, bad output and missing sources', () async {
      final client = _AgentClient([
        FormatException('private response'),
        {},
        {'arc': []},
        {'arc': [{'refs': ['unknown']}]},
        {'arc': [{'refs': ['A']}]},
      ]);
      final editor = PeriodEditor(client, false, []);
      await editor.plan([], '', mode: PeriodPlan.groups);
      expect(editor.trace('')['planning_status'], 'no_material');
      for (final expected in [
        'invalid_response', 'invalid_outline', 'empty_selection',
        'unmatched_sources', null,
      ]) {
        await editor.plan([
          {'ref': 'A', 'text': '雨停了。'},
          {'ref': 'B', 'text': '出门买菜。'},
        ], '', mode: PeriodPlan.groups);
        expect(editor.trace('')['planning_status'], expected);
        expect(jsonEncode(editor.trace('')), isNot(contains('private response')));
      }
      expect(editor.notes.last, '整篇构思选出 1 组场景');
    });

    test('period selection keeps unmarked scenes alongside one marked phrase', () async {
      for (final yearly in [false, true]) {
        final client = _AgentClient([{'arc':[
          {'refs':['E1']},
          {'refs':['D1'],'highlights':[{'ref':'D1','quote':'这回'}]},
        ]}]);
        final editor = PeriodEditor(client, yearly, []);
        await editor.plan([
          {'refs':['E1'],'text':'她让我先走。','repeated_text':true},
          {'ref':'D1','text':'这回她自己订了票。'},
        ], '', mode:PeriodPlan.groups);
        final arc = editor.outline!['arc'] as List;
        expect(arc.first, {'refs':['E1']});
        expect(arc.last['highlights'].single['quote'], '这回');
        expect(client.systemPrompts.single, isNot(contains(PeriodEditor.rules)));
        expect(client.systemPrompts.single, contains('repeated_text'));
        expect(client.systemPrompts.single, contains('大部分材料可以不选'));
        expect(client.systemPrompts.single, contains('不要为每件事配对'));
      }
    });

    test('monthly selection trial changes only the reading invitation', () {
      final baseline = voice.monthlyWritingPrompt(1200, '只谈这次见面');
      expect(baseline, contains('groups 只是备选原文'));
      expect(baseline, contains('每换一件事都要带上它的出处'));
      final trial = voice.monthlyWritingPrompt(1200, '只谈这次见面', personal: true);
      expect(baseline, isNot(trial));
      String contract(String prompt) =>
          prompt.substring(prompt.indexOf(voice.periodAttribution));
      expect(contract(trial), contract(baseline));
      expect(voice.diaryPerspective.allMatches(baseline), hasLength(1));
      expect(voice.periodContextRule.allMatches(baseline), hasLength(1));
      expect(trial, endsWith('只谈这次见面'));
    });

    test('period writers distinguish a comparison from an actual sequel', () {
      expect(PeriodEditor.independentReading, contains(voice.diaryPerspective));
      expect(PeriodEditor.independentReading, isNot(contains('你是日记本人')));
      for (final prompt in [
        for (final yearly in [false, true])
          PeriodEditor(_AgentClient([]), yearly, []).shortPrompt(),
        for (final personal in [false, true])
          voice.monthlyWritingPrompt(1200, '', personal: personal),
        PeriodEditor.annualPages,
        PeriodEditor.rules,
        PeriodEditor.independentReading,
        PeriodEditor(_AgentClient([]), false, []).revisionPrompt,
      ]) {
        expect(voice.periodConnection.allMatches(prompt), hasLength(1));
        expect(prompt, contains(voice.diaryPerspective));
      }
    });

    test('annual selection order does not imply a year-end scene', () {
      expect(PeriodEditor.annualPages, contains('按选材顺序'));
      expect(PeriodEditor.annualPages, isNot(contains('最后一页往回看')));
    });

    test('short review keeps unique dates around a shared paragraph', () {
      const line = '回家时天已经黑了。';
      final pages = [
        for (final day in [1,2])
          _entry(id:'page-$day', date:DateTime(2025,5,day), content:'$day 号。\n$line'),
      ];
      final editor = PeriodEditor(_AgentClient([]), true, pages);
      final page = pages.first;
      final scene = editor.scene(page.content, page.dayKey);
      expect(PeriodEditor.shortSource(scene), {
        'text':page.content, 'date':page.dayKey, 'repeated_parts':[line],
      });
      final copies = editor.scene(page.content, page.dayKey, repeatedPage:true);
      expect(PeriodEditor.shortSource(copies), {'text':page.content,'repeated_text':true});
    });

    test('annual side notes only add unused grounded subjects', () {
      final date = DateTime(2025,3);
      final entry = _entry(id:'ride', date:date, content:'这次先调好了后视镜。');
      final source = ThreadEvidence.anchor(entry,entry.content,ThreadIncrement.newEvidence,'',date);
      NarrativeThread thread(String name, NarrativeThreadType type) =>
        NarrativeThread(id:name, type:type, name:name, stage:ThreadStage.active,
            stateSince:date, chain:const [], silentMonths:0, crossThreads:const {}, verdicts:const []);
      final ride = thread('学车',NarrativeThreadType.event);
      final pool = [for (var i=0;i<12;i++) thread('关系$i',NarrativeThreadType.relationship),
        thread('核对',NarrativeThreadType.pattern),ride];
      expect(PeriodWritingPlan.diverse(pool, (_) => 1).map((t)=>t.name),
          containsAll(['学车','核对','关系0']));
      final notes = AnnualSideNotes({'R1':(thread:ride,source:source)});
      final rows = {'refs':['R1'],'text':'练车时，你记下「先调好了后视镜」。'};
      expect(notes.read({'refs':['R1'],'text':'你写的是「已经拿到驾照」。'}, [], 'year:2025'),isNull);
      final extra = notes.read(rows, [], 'year:2025')!;
      expect(extra.text, rows['text']);
      expect(extra.proposal!.sources.single.matches(entry),isTrue);
      expect(notes.read(rows,[extra],'year:2025'),isNull);
    });

    test('summary chat resolves December across New Year and asks before choosing ambiguous years', () async {
      SharedPreferences.setMockInitialValues({});
      for (final year in [2024,2025]) {
        await const PeriodSummaryRepository().saveSummary(_periodSummaryForTest(
          id:'month:$year-12',type:PeriodSummaryType.month,start:DateTime(year,12),brief:'回顾稿 $year'));
      }
      final now=DateTime(2026,1,3);
      final client=_AgentClient([{'answer':'第一条'},{'answer':'第二条'}]);
      final chat=CompanionSummaryReader(client,const DiaryRepository());
      final a=await chat.reply('上个月总结怎么说？',[],now);
      expect(a!.answer,contains('2025年12月回顾'));
      expect(client.prompts.single,isNot(contains('回顾稿 2024')));
      final b=await chat.reply('12月总结怎么说？',[],now);
      expect(b!.answer,contains('哪一年'));
      expect(client.prompts,hasLength(1));
      final c=await chat.reply('2024年',[(role:'assistant',text:b.answer)],now);
      expect(c!.answer,contains('2024年12月回顾'));
      expect(await chat.reply('我今天有点累',[(role:'assistant',text:c.answer)],now),isNull);
      expect(client.prompts,hasLength(2));
    });

    test('companion reads current summary and accepts disagreement without writing feedback', () async {
      SharedPreferences.setMockInitialValues({});
      const repo = PeriodSummaryRepository();
      const id = 'month:2025-12';
      Future<void> save(String body) => repo.saveSummary(_periodSummaryForTest(
          id:id,type:PeriodSummaryType.month,start:DateTime(2025,12),brief:body));
      await save('也许是在等一句答复。');
      final prefs=await SharedPreferences.getInstance();
      Map<String,Object?> data()=>{for(final key in prefs.getKeys()) key:prefs.get(key)};
      final before=data();
      final client=_AgentClient([{'answer':'也许是在等答复。'},{'answer':'我听到了。'}]);
      final chat=CompanionAnswerService(client:client);
      final first=await chat.answer('2025年12月总结怎么说？');
      expect(first.answer,contains('出处 · 2025年12月回顾'));
      final next=await chat.answerInConversation('不对，我不是这个意思',history:[(role:'assistant',text:first.answer)]);
      expect(next.answer,contains('我听到了'));
      expect(next.proposals,isEmpty);
      expect(data(),before);
      final racing=_AgentClient([{'answer':'过期回答'}],beforeReply:()=>save('改写后的正文'));
      final discarded=await CompanionAnswerService(client:racing).answer('2025年12月总结怎么说？');
      expect(discarded.answer,contains('刚刚更新'));
      expect(discarded.answer,isNot(contains('过期回答')));
      final updated=_AgentClient([{'answer':'新回答'}]);
      await CompanionAnswerService(client:updated).answer('2025年12月总结怎么说？');
      expect(updated.prompts.single,contains('改写后的正文'));
    });

    test('annual editing sorts original scenes without changing citation ids', () {
      final review = ClaimReview();
      final later = _entry(id:'late',date:DateTime(2025,12,16),content:'她拿铅笔改了日期。');
      final early = _entry(id:'early',date:DateTime(2025,1,18),content:later.content);
      review.add(later,later.content);
      review.add(early,early.content);
      final scenes = review.chronologicalScenes();
      expect(scenes.map((s)=>s['ref']),[1,0]);
      expect(scenes.last['same_scene_as'],1);
      expect(review.chronologicalScenes({0}).single.containsKey('same_scene_as'),isFalse);
      expect(review.citation(0).entryId,'late');
      review.field('body','她拿铅笔改了日期。',[0,1]);
      final checked=review.checked('body',{'checks':{'body':{
        'text':later.content,'refs':[0],'facts':[[1,'铅笔']]
      }}});
      expect(checked?.refs,{0});
      expect(review.checked('body',{'checks':{'body':{
        'text':later.content,'refs':[0],'facts':[[42,'铅笔']]
      }}}),isNull);
    });

    test('PeriodSummaryService directions follow evidence rather than the draft', () {
      ThreadEvidence at(int month, int day, String quote,
          [ThreadIncrement increment = ThreadIncrement.newEvidence]) {
        final date = DateTime(2025,month,day);
        final entry = _entry(id:'$month-$day', date:date, content:quote);
        return ThreadEvidence.anchor(entry,quote,increment,'',date);
      }
      final start = DateTime(2025,12);
      final repeated = [at(9,23,'陈师傅来拿门禁卡。'),at(12,10,'陈师傅来拿门禁卡。'),at(12,21,'陈师傅来拿门禁卡。')];
      expect(NarrativePeriodService.evidenceDirection('observing', repeated,start,false),'continuing');
      expect(NarrativePeriodService.evidenceDirection('continuing', [repeated.last],start,false),'observing');
      final timeline = [at(1,1,'先想到了再问。'),at(5,1,'当天就问了。',ThreadIncrement.stateChange),
        at(9,1,'见面时直接问了。',ThreadIncrement.stateChange)];
      final back = [timeline.first, timeline[1], at(11,1,'又等到回家才想到。',ThreadIncrement.stateChange)];
      expect(NarrativePeriodService.evidenceDirection('returned',back,DateTime(2025),true,
          trajectories:[back]),'returned');
      expect(NarrativePeriodService.evidenceDirection('returned',[back.first,back.last],DateTime(2025),true,
          trajectories:[back]),'continuing');
      for (final omitted in timeline) {
        expect(NarrativePeriodService.evidenceDirection('transformed',
            timeline.where((s) => s.id != omitted.id).toList(), DateTime(2025), true,
            trajectories:[timeline]), 'continuing');
      }
      expect(NarrativePeriodService.evidenceDirection('returned',repeated,DateTime(2025),true,
          trajectories:[repeated]),'continuing');
      for (final draft in ['continuing','transformed']) {
        expect(NarrativePeriodService.evidenceDirection(draft,timeline,DateTime(2025),true,
            trajectories:[timeline]),'transformed');
        expect(NarrativePeriodService.evidenceDirection(draft,timeline,DateTime(2025),true,
            trajectories:[timeline],repeatedScenes:{timeline.last.id}),'continuing');
        expect(NarrativePeriodService.evidenceDirection(draft,repeated,DateTime(2025),true,
            trajectories:[repeated]),'continuing');
      }
    });

    test('year evidence attaches another sentence even when the date already has sources', () {
      final entry = _entry(id:'milk', date:DateTime(2025,1,11),
          content:'小红没来。小明发了消息。后来小红提着三杯豆浆到了。');
      final source = ThreadEvidence.anchor(entry,'小红没来。',ThreadIncrement.newEvidence,'',entry.date);
      final result = NarrativePeriodService.completeAnnualCitations(
          '1月11日小红没来；后来小红提着三杯豆浆到了。',[source],{entry.id:entry},DateTime(2025,12,31));
      expect(result.last.quote,contains('三杯豆浆'));
      expect(result.last.matches(entry),isTrue);
    });

    test('period references skip stale, failed and in-progress summaries', () async {
      SharedPreferences.setMockInitialValues({});
      const repository = PeriodSummaryRepository();
      const id = 'month:2025-01';
      await repository.saveSummary(_periodSummaryForTest(
          id: id, type: PeriodSummaryType.month, start: DateTime(2025),
          brief: '旧稿'));
      expect((await repository.getReferenceSummary(id))?.brief, '旧稿');
      for (final state in PeriodSummaryState.values) {
        await repository.saveStatus(PeriodSummaryStatus(
            id: id, state: state, updatedAt: DateTime(2025, 2),
            needsUpdate: state == PeriodSummaryState.completed));
        expect(await repository.getReferenceSummary(id), isNull);
      }
      expect((await repository.getSummary(id))?.brief, '旧稿');
    });

    test('year summary prompt includes existing month summaries', () async {
      SharedPreferences.setMockInitialValues({});
      const periodRepository = PeriodSummaryRepository();
      final client = _PeriodSummaryAiClientService(annualAuxiliaryObservation: true);
      final entry = _entry(
        id: 'year-entry',
        date: DateTime(2026, 7, 6),
        content: '年度里的关键变化。',
      );
      await _seedPeriodThreads([..._earlierPeriodEntries(), entry]);
      const monthCorrection = '七月散步节奏不属于年度补充。';
      await const MemoryRepository().saveUserCorrection(
        target: 'period:month:2026-07',
        label: '月总结',
        text: monthCorrection,
        sourceIds: [entry.id],
      );
      await periodRepository.saveSummary(PeriodSummary(
        id: PeriodSummaryRepository.monthId(DateTime(2026, 7)),
        type: PeriodSummaryType.month,
        startDate: DateTime(2026, 7),
        endDate: DateTime(2026, 7, 31, 23, 59, 59),
        generatedAt: DateTime(2026, 8, 1),
        entryCount: 3,
        brief: '七月开始把散步作为恢复节奏。',
        themes: const ['散步', '恢复'],
        emotions: const ['平稳'],
        representativeEntryIds: const ['year-entry'],
        generator: 'ai-month-summary-v1',
        growthHighlights: const ['能主动安排恢复时间'],
        notableChanges: const ['从临时调整变成固定节奏'],
      ));

      final summary = await PeriodSummaryService(client: client)
          .buildYearSummary(2026, [entry]);

      expect(summary.generator, 'ai-thread-v2');
      expect(client.lastUserPrompt, contains('monthly_threads'));
      expect(client.lastUserPrompt, contains('2026-07-01'));
      expect(client.lastUserPrompt, isNot(contains('七月开始把散步作为恢复节奏')));
      expect(summary.annualMainProposalId, isNotNull);
      expect(summary.passages.last.direction, 'observing');
      expect(summary.contextSourceLines.join('\n'), isNot(contains('user-correction:period:month:')));
      expect(client.lastUserPrompt, isNot(contains(monthCorrection)));
    });

    test('annual editor uses source scenes and updates the stored claim without another generation', () async {
      SharedPreferences.setMockInitialValues({});
      final entries = [
        _entry(id:'early',date:DateTime(2026,1,3),content:'沿河走到了桥头。\n沿河一直走到了桥的另一边。'),
        _entry(id:'middle',date:DateTime(2026,5,6),content:'今天走过了桥。'),
        _entry(id:'late',date:DateTime(2026,9,9),content:'沿河一直走到了桥的另一边。'),
      ];
      await _seedPeriodThreads([..._earlierPeriodEntries(), ...entries]);
      final client = _PeriodSummaryAiClientService(annualAuxiliaryObservation:true,
          yearEdits:[{'index':0,'text':'你走过的路有了变化。','direction':'transformed','refs':[0,1]}]);
      final summary = await PeriodSummaryService(client:client).buildYearSummary(2026,entries);
      expect(client.lastYearEdit,isNotNull,reason:summary.contextDebugSummary);
      final edit = jsonDecode(client.lastYearEdit!) as Map;
      final sources = edit['originals'] as List;
      expect(sources.expand((s)=>s['repeated_parts'] as List? ?? []),contains('沿河一直走到了桥的另一边。'));
      for(final p in edit['draft']){
        final refs = p['refs'] as List;
        expect(refs.toSet(),hasLength(refs.length));
      }
      expect(client.requestCount,1);
      expect(summary.passages.first.text,'你走过的路有了变化。');
      expect(summary.passages.first.proposal!.claim,summary.passages.first.text);
      expect(summary.brief,contains(summary.passages.first.text));
      expect(summary.passages.last.direction,'observing');
    });

    for (final prior in [false, true]) {
      test('month reads originals without current threads (prior: $prior)', () async {
        SharedPreferences.setMockInitialValues({});
        if (prior) await _seedPeriodThreads(_earlierPeriodEntries());
        final entries = [
          for (final i in [1, 2, 3])
            _entry(id: 'plain-$i', date: DateTime(2026, 11, i), content: '第$i天在车站看见了猫。'),
        ];
        for (final entry in entries) {
          await const DiaryRepository().saveEntry(entry);
        }
        final client = _PeriodSummaryAiClientService();
        final summary = await PeriodSummaryService(client: client)
            .buildMonthSummary(entries.first.date, entries);
        expect(summary.generator, 'ai-month-short-v1', reason: summary.contextDebugSummary);
        expect(jsonDecode(client.lastUserPrompt!)['month'], 11);
        expect(summary.brief, contains(entries.first.content));
        expect(summary.passages.single.entryIds, entries.map((e) => e.id));
        expect(summary.evidenceBoundary, contains('2026年11月'));
      });
    }

    test('short year keeps past threads out of current stories and representatives', () async {
      SharedPreferences.setMockInitialValues({});
      await _seedPeriodThreads(_earlierPeriodEntries(), name: '散步恢复');
      await _seedPeriodThreads([
        _entry(id: 'old-music-first', date: DateTime(2025, 4, 3), content: '开始试着吹口琴。'),
        _entry(id: 'old-music-later', date: DateTime(2025, 6, 1), content: '在客厅吹完了一首歌。'),
      ], name: '练习口琴');
      final current = _entry(id: 'quiet-year-original', date: DateTime(2026, 12, 2), content: '今天只记了一个数。');
      await const DiaryRepository().saveEntry(current);
      final client = _PeriodSummaryAiClientService(useAnnualSourceOptions: true);
      final summary = await PeriodSummaryService(client: client).buildYearSummary(2026, [current]);
      expect(summary.generator, 'ai-year-short-v1');
      expect(summary.passages.single.entryIds, [current.id]);
      expect(summary.passages.single.text, contains(current.content));
      expect(summary.representativeEntryIds, [current.id]);
      expect(summary.passages.single.direction, 'observing');
      expect(summary.toJson().containsKey('quietThreads'), isFalse);
      expect(PeriodSummary.fromJson(summary.toJson()).quietThreads, summary.quietThreads);
    });

    test('year summary fallback shows recorded months and dated diaries', () async {
      SharedPreferences.setMockInitialValues({});
      final entries = [
        _entry(id: 'annual-quiet-first', date: DateTime(2026, 2, 8), content: '# 晚上散步\n\n今年第一次出门散步。'),
        _entry(id: 'annual-quiet-last', date: DateTime(2026, 10, 9), content: '# 晚上散步\n\n今天走到了车站。'),
      ];
      for (final entry in entries) {
        await const DiaryRepository().saveEntry(entry);
      }
      final summary = await const PeriodSummaryService().buildYearSummary(2026, entries);
      expect(summary.generator, startsWith('local-fallback'));
      expect(summary.brief, contains('有记录的月份为 2、10 月'));
      expect(summary.brief, contains('「晚上散步」（2 篇）'));
      expect(summary.brief, contains('2026-02-08'));
      expect(summary.brief, contains('2026-10-09'));
      expect(summary.representativeEntryIds, entries.map((entry) => entry.id));
      expect(summary.evidenceBoundary, contains('未写到的时段'));
      expect(summary.passages, isEmpty);
    });

    for (final small in [true,false]) {
    test('annual writer cites unthreaded originals (small=$small)', () async {
      SharedPreferences.setMockInitialValues({});
      final entries = [
        ..._earlierPeriodEntries(),
        if (!small) _entry(id:'other-day',date:DateTime(2025,9,6),
            content:'下雨了。\n去超市买了菜。'),
        _entry(id:'not-in-archive',date:DateTime(2025,10,10),
            content:'我很想搬走。搬走以后，最想念的是隔壁的琴声。'),
      ];
      await _seedPeriodThreads(entries.take(2));
      await const DiaryRepository().saveImportedEntries(entries.skip(2).toList());
      final client = _PeriodSummaryAiClientService()..originalYear = true;
      final result = await PeriodSummaryService(client:client).buildYearSummary(2025,entries);
      expect(result.generator, 'ai-thread-v2', reason:result.contextDebugSummary);
      expect(result.passages, hasLength(1), reason:result.contextDebugSummary);
      expect(result.passages.single.entryIds, ['not-in-archive']);
      expect(result.passages.single.directSources.single.quote,entries.last.content);
      expect(result.passageSourceVersions.keys, ['not-in-archive']);
      expect(result.passages.single.proposal,isNull);
    });
    }

    test('year summary supplies dated trajectories and relationship scenes across quarters', () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      const observations = MemoryRepository();
      const type = NarrativeThreadType.pattern;
      const label = '核对之后再回应';
      final entries = [
        _entry(id: 'annual-q1', date: DateTime(2026, 1, 7), content: '林岚帮我在车站核对了车票。'),
        _entry(id: 'annual-q2', date: DateTime(2026, 4, 8), content: '这次我先当面问了，再去看账单。'),
        _entry(id: 'annual-gap', date: DateTime(2026, 6, 1), content: '在窗前种了一盆薄荷。\n我把改期的事先写下来，晚上再发。'),
        _entry(id: 'annual-q3', date: DateTime(2026, 8, 6), content: '我把改期的事先写下来，晚上再发。'),
        _entry(id: 'annual-q4', date: DateTime(2026, 12, 12), content: '林岚提议各自买票，见面再对时间。'),
      ];
      for (final entry in entries) {
        await diaries.saveEntry(entry);
        if (entry.id != 'annual-gap') {
          await observations.threads().replaceObservations(entry, [
            ThreadObservation(ThreadObservation.idFor(type, label), type, label,
              ThreadEvidence.anchor(entry, entry.content,
                entry.id == 'annual-q2' ? ThreadIncrement.stateChange : ThreadIncrement.newEvidence,
                '', entry.date)),
          ]);
        }
        if (entry.content.contains('林岚')) {
          await const InsightRepository().saveInsight(DiaryInsight(
              entryId: entry.id, entryDate: entry.date, generatedAt: entry.updatedAt,
              reflection: '', relatedMemories: [], emotion: '', keywords: [], people: ['林岚'],
              stoneTitle: '', stoneDescription: '', memorySummary: '', memoryTags: []));
        }
      }
      final client = _PeriodSummaryAiClientService(annualResponse: '{"narrative":"把车站对票和各自买票的两个场景放在一起看。"}');
      final summary = await PeriodSummaryService(client: client).buildYearSummary(2026, entries);
      final prompt = jsonDecode(client.lastUserPrompt!) as Map;
      final annual = prompt['annual_observations'] as Map;
      final threads = annual['thread_trajectories'] as List;
      final trajectory = threads.singleWhere((row) => row['name'] == label) as Map;
      final anchors = (trajectory['dated_originals'] as List).cast<Map>();
      final catalog = {for (final source in prompt['source_catalog'] as List) source['evidence_id']: source};
      for (final source in catalog.values) {
        expect(source['quote'], isNotEmpty);
        for (final cert in (source['certificates_by_thread'] as Map).values) {
          expect(cert.keys, unorderedEquals(['lifecycle_at_time', 'increment']));
        }
      }
      expect(anchors.map((row) => row['date']), ['2026-01-07', '2026-04-08', '2026-08-06', '2026-12-12']);
      expect(anchors[1]['increment'], 'stateChange');
      expect(anchors[2]['identical_scene_earlier'], '2026-06-01');
      expect(anchors.last.containsKey('identical_scene_earlier'), isFalse);
      expect(trajectory['recorded_months_without_thread_evidence'], ['2026-06']);
      expect(trajectory['months_with_repeated_scenes_only'], ['2026-08']);
      expect(trajectory['entries_with_distinct_scenes_by_month'],
          {'2026-01': 1, '2026-04': 1, '2026-12': 1});
      expect(annual['recorded_entries_by_month']['2026-06'], 1);
      expect(anchors.every((row) => catalog.containsKey(row['ref'])), true);
      final diarySources = summary.contextSourceLines.where((line) => line.startsWith('period_entry:')).join('\n');
      expect(diarySources, contains('2026-08-06'));
      expect(diarySources, contains('2026-12-12'));
      final relationship = threads.singleWhere((row) => row['type'] == 'relationship') as Map;
      expect((relationship['dated_originals'] as List).map((row) => row['date']), ['2026-01-07', '2026-12-12']);
      expect(summary.generator, 'ai-year-prose-v1');
    });

    test('eight paragraphs survive a review that supplies no actionable issues', () async {
      SharedPreferences.setMockInitialValues({});
      final entries = [for (var i=1;i<=8;i++)
        _entry(id:'monthly-$i',date:DateTime(2025,i,11),content:'今天走到了第$i号路口。')];
      await _seedPeriodThreads(entries);
      final client = _PeriodSummaryAiClientService(
        annualResponse:jsonEncode({'narrative':entries.map((e) =>
            '${e.date.month}月11日「${e.content}」').join('\n\n')}));
      client.unavailableReview = true;
      final result = await PeriodSummaryService(client:client).buildYearSummary(2025,entries);
      expect(result.editorialTrace!['writing'],result.brief);
      expect(client.authorCalls,0);
      expect(result.passages, hasLength(8));
    });

    test('failed review preserves the full quote including its outcome', () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(id:'arrival',date:DateTime(2025,1,11),
          content:'小红没来。后来小红提着三杯豆浆到了。');
      await _seedPeriodThreads([entry]);
      final client = _PeriodSummaryAiClientService(
          annualResponse:jsonEncode({'narrative':'1月11日「小红没来。后来小红提着三杯豆浆到了。」'}));
      client.unavailableReview = true;
      final result = await PeriodSummaryService(client:client).buildYearSummary(2025,[entry]);
      expect(result.passages.single.text,'1月11日「小红没来。后来小红提着三杯豆浆到了。」');
      expect(result.brief,isNot(contains('{{')));
    });

    test('year editor corrects only grounded dated paragraphs and preserves other prose', () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(id: 'actor', date: DateTime(2025,4,17),
          content: '小红发现日期不对。小明提议重打，她拿铅笔改了日期。');
      final next = _entry(id: 'other', date: DateTime(2025,9,29),
          content: '饭吃完了，没用上那句开场白。');
      await _seedPeriodThreads([entry,next]);
      const second = '九月二十九日，没用上那句开场白。';
      const corrected = '四月十七日，小明提议重打，小红拿铅笔改了日期。';
      final client = _PeriodSummaryAiClientService(annualResponse: jsonEncode({
        'narrative':'四月十七日，小明拿铅笔改了日期。\n\n$second',
      }), yearEdits: [
        {'index':0,'text':corrected,'refs':[0]},
        {'index':1,'text':'六月五日，凭空新增。','refs':[1]},
      ]);
      final result = await PeriodSummaryService(client:client).buildYearSummary(2025,[entry,next]);
      expect(client.lastYearEdit, contains('小红发现日期不对'));
      final trace = result.editorialTrace!;
      expect(trace['writing'], contains('小明拿铅笔'));
      expect(trace['unresolved_indices'],isEmpty);
      expect(client.authorCalls,1);
      expect(trace['issues'].single['kind'],'fact');
      expect(trace['final'],result.brief);
      expect(PeriodSummary.fromJson(result.toJson()).editorialTrace,trace);
      expect(trace['outline'], {'arc': []});
      expect(result.passages.map((p) => p.text), [corrected,second]);
      expect(result.brief, contains(corrected));
      expect(result.passages.last.entryIds, contains('other'));
      expect(client.requestCount, 1);
    });

    test('year summary keeps natural prose without a fixed schema', () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(id: 'year-prose-entry', date: DateTime(2026, 7, 6), content: '后来又去散步。');
      await _seedPeriodThreads([..._earlierPeriodEntries(), entry]);
      const prose = '去年的记录写到晚饭后散步。\n\n今年七月，你又写到出门走了一段。';
      final client = _PeriodSummaryAiClientService(annualResponse: jsonEncode({'narrative': prose}));
      final summary = await PeriodSummaryService(client: client).buildYearSummary(2026, [entry]);
      expect(summary.generator, 'ai-year-prose-v1');
      expect(summary.passages.map((part) => part.text), prose.split('\n\n'));
      expect(summary.narrativeProposals, isEmpty);
      expect(summary.evidenceBoundary, isNot(contains('初稿')));
      expect(client.requestCount, 1);
      expect((await const PeriodSummaryRepository().getStatus(summary.id))?.state, PeriodSummaryState.completed);
    });

    test('year summary separates a quote from an incorrect same-day claim', () async {
      SharedPreferences.setMockInitialValues({});
      const opening = '在楼梯上我已经想好第一句话，真见到人时却先问吃没吃饭';
      final receipt = _entry(id: 'dated-receipt', date: DateTime(2025,12,13), content: '林岚找我拿驾校收据。');
      final later = _entry(id: 'dated-opening', date: DateTime(2025,12,21), content: '$opening。');
      await _seedPeriodThreads([receipt, later]);
      const separate = '有些事情到年尾仍然留在记录里。';
      final client = _PeriodSummaryAiClientService(annualResponse: jsonEncode({'narrative':
          '十二月十三日，林岚拿了驾校收据，同日你“$opening”。这两件事又一次同日出现。十二月二十一日，另一个细节留了下来。\n\n$separate'}));
      final result = await PeriodSummaryService(client: client).buildYearSummary(2025, [receipt,later]);
      expect(result.passages.first.text, contains('二十一日你写下「在楼梯上我已经想好第一句话」'));
      expect(result.passages.first.text, contains('十二月十三日，林岚拿了驾校收据'));
      expect(result.passages.first.text, isNot(contains('同日')));
      expect(result.passages.first.text, contains('另一个细节留了下来'));
      expect(result.passages.last.text, separate);
      expect(client.requestCount, 1);
    });

    test('focus trial isolates one paragraph even within a shared group', () async {
      final browse = {
        'sampled_diaries':[{'ref':'B1','date':'2025-02-01','parts':['我买了邮票。']}],
        'undated_repeats':[{'ref':'R1','parts':['那天还下了雨。','她把门留着等我。']}],
      };
      const question = '哪件事让你印象深？';
      final client = _AgentClient([
        {'id':'R1.2','context_id':'R1.1','comment':'不能透露的选材意见'}, Exception('单组故障'),
        for (var i=0; i<3; i++) {'answer':'她在等你。'},
      ]);
      final t = await NarrativeSampleService.compareHollowFocus(client,question,browse,
        excerpts: const {'R1':'开头。\n那天还下了雨。\n\n门口有水。\n她把门留着等我。\n结尾。'});
      expect(t['original_text'], '那天还下了雨。\n门口有水。\n她把门留着等我。');
      final order = t['order'] as List;
      expect(order,unorderedEquals(['full','selected','scene','original']));
      expect(t['context_id'], 'R1.1');
      expect((t[order.first] as Map)['error'], contains('单组故障'));
      expect(t[order.last], contains('她在等你'));
      expect(client.systemPrompts.skip(1).toSet(), hasLength(1));
      for (final arm in order) {
        final prompt = jsonDecode(client.prompts[1+order.indexOf(arm)]);
        expect(prompt, {'question':question,'focus':{'text':arm=='original' ? t['original_text'] : '她把门留着等我。',
          if (arm=='scene') 'context':{'text':'那天还下了雨。'}},
          if (arm=='full') 'background':{
            'B1.1':{'date':'2025-02-01','text':'我买了邮票。'},
            'R1.1':{'text':'那天还下了雨。'},
          }});
      }
      final none = _AgentClient([{'id':null}]);
      expect(await NarrativeSampleService.compareHollowFocus(none,question,browse),contains('skipped'));
      expect(none.prompts,hasLength(1));
      final single = _AgentClient([
        {'id':'R1.1','context_id':'R10.1'}, {'answer':'甲'}, {'answer':'乙'},
      ]);
      final distinct = await NarrativeSampleService.compareHollowFocus(single, question, {
        'undated_repeats':[
          {'ref':'R1','parts':['她留了门。']},
          {'ref':'R10','parts':['另一人走开了。']},
        ],
      });
      expect(distinct['order'], unorderedEquals(['full','selected']));
      expect(distinct, isNot(contains('context_id')));
      expect(single.prompts, hasLength(3));
      final gap = _AgentClient([
        {'id':'B1.1','context_id':'B1.2'}, {'answer':'甲'}, {'answer':'乙'},
      ]);
      final split = await NarrativeSampleService.compareHollowFocus(gap, question, {
        'sampled_diaries':[
          {'ref':'B1','parts':['她留了门。','另一人走开了。'],'gap_before':[2]},
        ],
      });
      expect(split['order'], unorderedEquals(['full','selected']));
    });

    test('focus trial restores intervening lines from the actual cited page', () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        _entry(id:'a',date:DateTime(2025,1,1),content:'阿青拿来了信。\n雨停了。\n她划掉了地址。'),
        _entry(id:'b',date:DateTime(2025,2,1),content:'阿青拿来了信。\n门开了。\n她划掉了地址。'),
      ]);
      final client = _AgentClient([
        {'action':'browse'},
        {'action':'answer','answer':'她划掉了地址。','citations':[{'ref':'R1','quote':'她划掉了地址。'}]},
        {'id':'R1.1','context_id':'R1.2'},
        for (var i=0; i<4; i++) {'answer':'实验答复。'},
      ]);
      final service = NarrativeSampleService(client:client);
      final id = service.start(NarrativeSampleKind.hollow,'focus:回顾 2025 年，谁划掉了地址？',
          includeModelResponse:true)['run_id'] as String;
      for (var i=0; i<200 && service.read(id)['state']=='running'; i++) {
        await Future<void>.delayed(const Duration(milliseconds:10));
      }
      final run = service.read(id);
      expect(run['state'],'completed', reason:run['error']?.toString());
      final receipt = run['receipt'] as Map;
      expect(receipt['hollow']['answer'],'她划掉了地址。');
      final trial = receipt['focus_trial'] as Map;
      expect(trial['original_text'], '阿青拿来了信。\n雨停了。\n她划掉了地址。');
      final index = (trial['order'] as List).indexOf('original');
      expect(index, greaterThanOrEqualTo(0));
      expect(jsonDecode(client.prompts[3+index])['focus']['text'],trial['original_text']);
    });

    test('browse order trial replays only the presentation order', () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        _entry(id:'a',date:DateTime(2025,1,1),content:'我推开门。\n桌上有一封信。'),
        _entry(id:'b',date:DateTime(2025,2,1),content:'我推开门。\n我把花放好。'),
      ]);
      final client = _AgentClient([
        {'action':'browse'},
        {'action':'answer','answer':'你看见了信。','citations':['B1']},
        Exception('单组失败'), {'action':'answer','answer':'乙'}, {'action':'answer','answer':'丙'},
      ]);
      final service = NarrativeSampleService(client:client);
      final id = service.start(NarrativeSampleKind.hollow,'order:回顾 2025 年，给我写一封信吧。',
          includeModelResponse:true)['run_id'] as String;
      for (var i=0; i<200 && service.read(id)['state']=='running'; i++) {
        await Future<void>.delayed(const Duration(milliseconds:10));
      }
      final run = service.read(id);
      expect(run['state'],'completed', reason:run['error']?.toString());
      final receipt = run['receipt'] as Map;
      expect(receipt['hollow']['answer'],'你看见了信。');
      final trial = receipt['order_trial'] as Map;
      final order = trial['order'] as List;
      expect(order,unorderedEquals(['same','reverse','repeats_first']));
      expect(trial[order.first]['error'],contains('单组失败'));
      expect(client.prompts,hasLength(5));
      expect(client.systemPrompts.skip(1).toSet(),hasLength(1));
      final original = client.prompts[1];
      expect(client.prompts[2+order.indexOf('same')],original);
      for (final arm in ['reverse','repeats_first']) {
        final replay = jsonDecode(client.prompts[2+order.indexOf(arm)]);
        final row = replay['results'].single;
        if (arm=='reverse') {
          row['sampled_diaries'] = (row['sampled_diaries'] as List).reversed.toList();
        } else {
          expect(row.keys.toList(),['available_entries','undated_repeats','sampled_diaries','instruction']);
        }
        expect(replay,jsonDecode(original));
      }
    });

    for (final mode in ['dates', 'citations']) {
    test('browse replay keeps sources and isolates the $mode change', () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveImportedEntries([
        _entry(id:'a',date:DateTime(2025,1,1),content:'我推开门。\n桌上有一封信。'),
        _entry(id:'b',date:DateTime(2025,2,1),content:'我推开门。\n我把花放好。'),
      ]);
      final client = _AgentClient([
        {'action':'browse'},
        {'action':'answer','answer':'你推开门。','citations':['R1']},
        for (var i=0; i<2; i++) {'action':'answer','answer':'重放'},
      ]);
      final service = NarrativeSampleService(client:client);
      final id = service.start(NarrativeSampleKind.hollow,'$mode:回顾 2025 年，给我写一封信吧。',
          includeModelResponse:true)['run_id'] as String;
      for (var i=0; i<200 && service.read(id)['state']=='running'; i++) {
        await Future<void>.delayed(const Duration(milliseconds:10));
      }
      final receipt = service.read(id)['receipt'] as Map;
      expect(receipt['browse_source_dates']['R1'],receipt['hollow']['sources'].single['date']);
      expect(receipt['browse_source_dates']['B2'],'2025-02-01');
      final dates = mode == 'dates';
      final variant = dates ? 'undated' : 'cite_first';
      final order = receipt[dates ? 'date_trial' : 'citation_trial']['order'] as List;
      expect(order,unorderedEquals(['same',variant]));
      expect(client.prompts[2+order.indexOf('same')],client.prompts[1]);
      final replay = jsonDecode(client.prompts[2+order.indexOf(variant)]);
      final row = replay['results'].single;
      if (dates) {
        expect(row['instruction'],isNot(contains('有日期的页')));
        expect(row['sampled_diaries'].last.containsKey('date'),isFalse);
      } else {
        expect(row['instruction'],contains('{"action":"answer","citations":'));
        final original = jsonDecode(client.prompts[1]);
        row['instruction'] = original['results'].single['instruction'];
        expect(row['instruction'],contains('{"action":"answer","answer":"正文"'));
        expect(replay,original);
      }
      expect(row['undated_repeats'].single['parts'],['我推开门。']);
      expect(receipt['hollow']['answer'],'你推开门。');
    });
    }

    test('hollow comparison cannot replace or fail the original answer', () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveEntry(_entry(
          id:'reread',date:DateTime(2025,1,3),content:'我把窗户打开了。'));
      for (final fail in [false, true]) {
        final client = _AgentClient([
          {'action':'browse'},
          {'action':'answer','answer':'你打开了窗户。','citations':['B1']},
          if (fail) Exception('复读超时') else {'answer':'另一版。'},
        ]);
        final service = NarrativeSampleService(client:client);
        const question = '回顾 2025 年，给我写一封信吧。';
        final id = service.start(NarrativeSampleKind.hollow,'reread:$question',
            includeModelResponse:true)['run_id'] as String;
        for (var i=0; i<200 && service.read(id)['state']=='running'; i++) {
          await Future<void>.delayed(const Duration(milliseconds:10));
        }
        final run = service.read(id);
        expect(run['state'],'completed', reason:run['error']?.toString());
        final receipt = run['receipt'] as Map;
        expect(receipt['hollow']['question'], question);
        expect(receipt['hollow']['answer'],'你打开了窗户。');
        expect(receipt['reread_trial'][fail ? 'error' : 'response'],
            contains(fail ? '复读超时' : '另一版。'));
        expect(client.prompts,hasLength(3));
      }
    });

    test('configured sample records the failed selection only when requested', () async {
      SharedPreferences.setMockInitialValues({});
      await const DiaryRepository().saveEntry(_entry(
        id:'sample-selection', date:DateTime(2025, 1, 3),
        content:'门口有人按铃。\n\n我关了火。'));
      final client = _BadSelectionClient();
      final service = NarrativeSampleService(client: client);
      for (final capture in [false, true]) {
        final id = service.start(NarrativeSampleKind.day, 'surroundings:2025-01-03',
            includeModelResponse:capture)['run_id'] as String;
        for (var i=0; i<200 && service.read(id)['state']=='running'; i++) {
          await Future<void>.delayed(const Duration(milliseconds:10));
        }
        final run = service.read(id);
        expect(run['state'], 'failed');
        expect(run['error'], contains('选句或段号'));
        expect(run.containsKey('model_responses'), capture);
        if (capture) {
          expect((run['model_responses'] as List).single,
              containsPair('response', _BadSelectionClient.raw));
        }
      }
      expect(client.calls, 2);
    });

    test('ordinary month and year samples skip ignored diary jobs', () async {
      SharedPreferences.setMockInitialValues({});
      const queue = AiAnalysisQueueRepository();
      final ignored = _entry(id: 'ignored', date: DateTime(2025), content: '123456');
      await const DiaryRepository().saveEntry(ignored);
      final job = await queue.enqueueEntry(ignored);
      await queue.saveJob(job.copyWith(state: AiAnalysisJobState.failed));
      await queue.ignoreFailedDiary(ignored.id);
      final service = NarrativeSampleService(client: _PeriodSummaryAiClientService());
      for (final kind in [NarrativeSampleKind.month, NarrativeSampleKind.year]) {
        final id = service.start(kind,
            kind == NarrativeSampleKind.month ? '2025-01' : '2025')['run_id'] as String;
        for (var i = 0; i < 200 && service.read(id)['state'] == 'running'; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(service.read(id)['error'], contains('没有可供抽样的周期'));
      }
      expect(await queue.ignoredDiaryIds(), contains(ignored.id));
    });

    test('monthly experiment changes only one input per comparison and stays isolated', () async {
      SharedPreferences.setMockInitialValues({});
      final entries = [
        for (var i = 1; i <= 6; i++)
          _entry(id: 'probe-$i', date: DateTime(2025, 1, i),
              content: i == 6 ? '签下了第一场演出的合同。' : '排练到了第 $i 天。'),
      ];
      await _seedPeriodThreads(entries.take(5));
      await const DiaryRepository().saveEntry(entries.last);
      final client = _MonthExperimentClient()..focused = true;
      final service = NarrativeSampleService(client: client);
      final id = service.start(NarrativeSampleKind.month, 'trial:2025-01')['run_id'] as String;
      expect(service.read(id)['stage'], 'scope');
      for (var i = 0; i < 200 && service.read(id)['state'] == 'running'; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final run = service.read(id);
      expect(run['state'], 'completed', reason: run['error']?.toString());
      expect(run.containsKey('stage'), isFalse);
      final experiment = (run['receipt'] as Map)['experiment'] as Map;
      expect(experiment['ids'], hasLength(6));
      expect(client.inputs, hasLength(4));
      expect(client.inputs[0].system, client.inputs[1].system);
      expect(client.inputs[0].data, client.inputs[3].data);
      expect(client.inputs[1].data, client.inputs[2].data);
      expect(client.inputs[2].system, client.inputs[3].system);
      expect(client.inputs[1].data, contains('第 2 天'));
      expect(client.inputs[0].data, isNot(contains('第 2 天')));
      client.inputs.clear();
      final shapeId = service.start(NarrativeSampleKind.month, 'shape:2025-01')['run_id'] as String;
      for (var i = 0; i < 200 && service.read(shapeId)['state'] == 'running'; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(service.read(shapeId)['state'], 'completed');
      expect(client.inputs, hasLength(3));
      expect(client.inputs[1].data, client.inputs[2].data);
      expect(client.inputs[1].system.split('{').first, client.inputs[2].system.split('{').first);
      expect(client.inputs[1].system, contains('"body"'));
      expect(client.inputs[2].system, contains('"paragraphs"'));
      client.inputs.clear();
      final replyId = service.start(NarrativeSampleKind.month, 'reply:2025-01')['run_id'] as String;
      for (var i = 0; i < 200 && service.read(replyId)['state'] == 'running'; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final replyRun = service.read(replyId);
      expect(replyRun['state'], 'completed', reason: replyRun['error']?.toString());
      final pair = (replyRun['receipt'] as Map)['experiment'] as Map;
      expect(pair['order'], unorderedEquals(['discovery', 'listening', 'grounded']));
      expect(pair.containsKey('attachment'), isFalse);
      expect(client.inputs, hasLength(4));
      expect(client.inputs[3].data, client.inputs[1].data);
      expect(client.inputs[1].data, client.inputs[2].data);
      expect(jsonDecode(client.inputs[1].data)['originals'], pair['originals']);
      expect(client.inputs[1].system.split('对方知道经过').last,
          client.inputs[2].system.split('对方知道经过').last);
      for (final (i, arm) in (pair['order'] as List).indexed) {
        expect(client.inputs[i + 1].system.contains('不必找出什么深意'), arm == 'listening');
        expect(client.inputs[i + 1].system.contains('别人说了什么'), arm == 'grounded');
        expect(pair[arm]['body'], '实验稿');
      }
      client.inputs.clear();
      final detailId = service.start(NarrativeSampleKind.month, 'detail:2025-01')['run_id'] as String;
      for (var i = 0; i < 200 && service.read(detailId)['state'] == 'running'; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final detail = (service.read(detailId)['receipt'] as Map)['experiment'] as Map;
      expect(detail['order'], unorderedEquals(['current', 'detail']));
      expect(client.inputs, hasLength(3));
      expect(jsonDecode(client.inputs.first.data), detail['selection']);
      for (final (i, arm) in (detail['order'] as List).indexed) {
        final request = client.inputs[i + 1];
        expect(request.data, client.inputs.first.data);
        expect(request.system.startsWith(client.inputs.first.system), isTrue);
        expect(request.system.contains('少了它'), arm == 'detail');
        expect(detail[arm]['body'], '实验稿');
      }
      client.inputs.clear();
      for (final broken in [false, true]) {
        client.brokenLinks = broken;
        final attachId = service.start(NarrativeSampleKind.month, 'attach:2025-01')['run_id'] as String;
        for (var i = 0; i < 200 && service.read(attachId)['state'] == 'running'; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        final run = service.read(attachId);
        expect(run['state'], 'completed', reason: run['error']?.toString());
        final trial = (run['receipt'] as Map)['experiment'] as Map;
        expect(client.inputs, hasLength(4));
        expect(client.inputs[1].data, client.inputs[2].data);
        expect(client.inputs[1].system.split('{').first, client.inputs[2].system.split('{').first);
        expect(trial['detached']['body'], '实验稿');
        expect(trial['elapsed_ms'].keys, containsAll(['detached','together','attachment']));
        if (broken) {
          expect(trial['attachment']['error'], isNotEmpty);
        } else {
          expect(trial['attachment']['links'], hasLength(1));
          expect(trial['attachment']['links'].single['quote'], '签下了第一场演出的合同。');
          expect(trial['attachment']['invalid_links'], 3);
          expect(trial['attachment']['unsupported'], ['实验稿']);
        }
        client.inputs.clear();
      }
      final focusId = service.start(NarrativeSampleKind.month, 'focus:2025-01')['run_id'] as String;
      for (var i = 0; i < 200 && service.read(focusId)['state'] == 'running'; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final focusRun = service.read(focusId);
      expect(focusRun['state'], 'completed', reason: focusRun['error']?.toString());
      final probe = (focusRun['receipt'] as Map)['experiment'] as Map;
      expect(probe['anchor_verified'], isTrue);
      expect(client.inputs, hasLength(2));
      expect(client.inputs.first.data, client.inputs.last.data);
      for (final split in [false, true]) {
        client.inputs.clear();
        client.splitGroups = split;
        final runId = service.start(NarrativeSampleKind.month, 'grouping:2025-01')['run_id'] as String;
        for (var i = 0; i < 200 && service.read(runId)['state'] == 'running'; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        final run = service.read(runId);
        expect(run['state'], 'completed', reason: run['error']?.toString());
        final trial = (run['receipt'] as Map)['experiment'] as Map;
        if (!split) {
          expect(trial['skipped'], isNotEmpty);
          expect(client.inputs, hasLength(1));
          continue;
        }
        expect(client.inputs, hasLength(3));
        expect(client.inputs.map((i) => i.system).toSet(), hasLength(1));
        final order = trial['order'] as List;
        expect(order, unorderedEquals(['current', 'flat']));
        final control = client.inputs[1 + order.indexOf('current')].data;
        expect(control, client.inputs.first.data);
        final flat = jsonDecode(client.inputs[1 + order.indexOf('flat')].data);
        final expected = jsonDecode(control);
        expect(expected['groups'], hasLength(2));
        expected['groups'] = [{'originals': [
          for (final g in expected['groups']) ...g['originals'] as List,
        ]}];
        expect(flat, expected);
      }
      client.inputs.clear();
      final marksId = service.start(NarrativeSampleKind.month, 'marks:2025-01')['run_id'] as String;
      for (var i = 0; i < 200 && service.read(marksId)['state'] == 'running'; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final marks = (service.read(marksId)['receipt'] as Map)['experiment'] as Map;
      final order = marks['order'] as List;
      expect(order, unorderedEquals(['current','plain']));
      expect(client.inputs, hasLength(3));
      expect(client.inputs.map((i) => i.system).toSet(), hasLength(1));
      expect(client.inputs[1 + order.indexOf('current')].data, client.inputs.first.data);
      expect(client.inputs.first.data, contains('highlights'));
      expect(client.inputs[1 + order.indexOf('plain')].data,
          NarrativeSampleService.withoutHighlights(client.inputs.first.data));
      client.inputs.clear();
      final readingId = service.start(NarrativeSampleKind.month, 'reading:2025-01')['run_id'] as String;
      for (var i = 0; i < 200 && service.read(readingId)['state'] == 'running'; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final readingRun = service.read(readingId);
      expect(readingRun['state'], 'completed', reason: readingRun['error']?.toString());
      final reading = (readingRun['receipt'] as Map)['experiment'] as Map;
      expect(reading['order'], unorderedEquals(['personal', 'current']));
      expect(reading['initial_paragraphs'], isNotEmpty);
      expect(client.inputs, hasLength(3));
      expect(client.inputs.map((i) => i.data).toSet(), hasLength(1));
      expect(client.inputs.map((i) => i.system).toSet(), hasLength(2));
      expect(client.inputs.map((i) => i.system.split('只返回 JSON。').last).toSet(), hasLength(1));
      expect(await const PeriodSummaryRepository().getStatus('month:2025-01'), isNull);
    });

    for (final (splitRefs, noPlan) in [(false, false), (true, false), (false, true)]) {
      test('monthly writer keeps complete letter with splitRefs=$splitRefs noPlan=$noPlan', () async {
        SharedPreferences.setMockInitialValues({});
        final entries = [
          for (var i = 1; i <= 6; i++)
            _entry(id: 'focus-$i', date: DateTime(2025, 1, i),
                content: i == 6 ? '签下了第一场演出的合同。'
                    : i == 1 ? '排练到了第 1 天。领队把独奏留给了我。' : '排练到了第 $i 天。'),
        ];
        await _seedPeriodThreads(entries.take(5), firstSentenceOnly: true);
        await const DiaryRepository().saveEntry(entries.last);
        final client = _PeriodSummaryAiClientService()
          ..focused = true
          ..noPlan = noPlan
          ..splitRefs = splitRefs;
        final summary = await PeriodSummaryService(client: client)
            .buildMonthSummary(DateTime(2025, 1), entries);
        expect(client.focusWrites, 1, reason: summary.contextDebugSummary);
        expect(client.steps, ['拾年整篇构思', '拾年月度回顾', '拾年整篇终审']);
        expect(summary.editorialTrace!['planning_status'],
            noPlan ? 'invalid_outline' : null);
        expect(summary.passages, hasLength(1));
        final sources = summary.passages.single.sources;
        expect(sources.map((s) => s.entryId).toSet(),
            unorderedEquals(['focus-1', 'focus-6']));
        expect(sources.map((s) => s.quote), containsAll([
          '排练到了第 1 天。', '排练到了第 1 天。领队把独奏留给了我。',
        ]));
        expect(summary.brief, '排练的那些日子，终于有了一场要去的演出。');
      });
    }

    test('dated opening correction leaves other month paragraphs free to cite direct scenes', () async {
      SharedPreferences.setMockInitialValues({});
      final entries = [
        for (var i = 1; i <= 6; i++)
          _entry(id: 'opening-$i', date: DateTime(2025, 1, i),
              content: i == 6 ? '签下了第一场演出的合同。' : '排练到了第 $i 天。'),
      ];
      await _seedPeriodThreads(entries.take(5));
      await const DiaryRepository().saveEntry(entries.last);
      await const MemoryRepository().saveUserCorrection(
          target: 'period:month:2025-01', label: '月总结首段',
          text: '第一条只用 1 月 3 日这一篇。', sourceIds: [entries[2].id]);
      final client = _PeriodSummaryAiClientService()..focused = true;
      final result = await PeriodSummaryService(client: client)
          .buildMonthSummary(DateTime(2025, 1), entries);
      expect(client.focusWrites, 1);
      expect(result.passages, hasLength(2), reason: result.contextDebugSummary);
      expect(result.passages.first.entryIds, ['opening-3']);
      expect(result.passages.last.sources.map((s) => s.entryId).toSet(),
          {'opening-1', 'opening-6'});
    });

    test('annual draft rereads selected originals without promoting unchecked refs', () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(id: 'draft-review', date: DateTime(2026, 7, 6),
          content: '后来又去散步。');
      await _seedPeriodThreads([..._earlierPeriodEntries(), entry]);
      final client = _PeriodSummaryAiClientService(annualResponse: jsonEncode({
        'stories': [
          {'text': ''},
          {'text': '你又去走了走。', 'source_option': 'UNKNOWN', 'evidence_ids': ['E1', 'bad']},
          {'text': '还有一件事。', 'source_option': 'UNKNOWN'},
        ],
      }));
      final result = await PeriodSummaryService(client: client)
          .buildYearSummary(2026, [entry]);
      final review = jsonDecode(client.lastYearEdit!) as Map;
      expect(review['draft'][0]['refs'], isNotEmpty);
      final ref = review['draft'][0]['refs'].first;
      expect(review['originals'][ref]['source_days'], isNotEmpty);
      expect(review['draft'][1]['refs'], isEmpty);
      expect(result.narrativeProposals, isEmpty);
      expect(result.passages.first.entryIds, isEmpty);
    });

    test('year summary keeps prose when supplied citation metadata fails', () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(id: 'year-draft-entry', date: DateTime(2026, 7, 6), content: '后来又去散步。');
      await _seedPeriodThreads([..._earlierPeriodEntries(), entry]);
      final client = _PeriodSummaryAiClientService(annualResponse: jsonEncode({
        'stories': [
          {'text': '七月的日记里，散步这件事又出现了。', 'source_option': 'UNKNOWN'},
        ],
      }));
      final summary = await PeriodSummaryService(client: client).buildYearSummary(2026, [entry]);
      expect(summary.generator, 'ai-year-draft-v1');
      expect(summary.passages.single.text, '七月的日记里，散步这件事又出现了。');
      expect(summary.narrativeProposals, isEmpty);
      expect(summary.evidenceBoundary, contains('待核对'));
      expect(summary.contextDebugSummary, contains('source_option 无效'));
      expect(client.requestCount, 1);
      expect((await const PeriodSummaryRepository().getStatus(summary.id))?.state, PeriodSummaryState.completed);
    });

    test(
        'period summary uses dated context and checks silence in actual diaries',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaries = DiaryRepository();
      const repository = PeriodSummaryRepository();
      final first = _entry(
          id: 'quiet-first', date: DateTime(2025, 11, 8), content: '今天练口琴。');
      final last = _entry(
          id: 'quiet-last', date: DateTime(2025, 11, 22), content: '下班又练了口琴。');
      final current = _entry(
          id: 'quiet-current', date: DateTime(2025, 12, 3), content: '7201');
      await diaries.saveImportedEntries([first, last, current]);
      await _seedPeriodThreads([first, last], name: '口琴');
      await repository.saveSummary(PeriodSummary(
        id: 'month:2025-11',
        type: PeriodSummaryType.month,
        startDate: DateTime(2025, 11),
        endDate: DateTime(2025, 11, 30),
        generatedAt: DateTime(2025, 12),
        entryCount: 2,
        brief: '十一月两次写到口琴。',
        themes: const ['口琴'],
        emotions: const [],
        representativeEntryIds: [first.id],
        generator: 'test',
      ));
      final client = _PeriodSummaryAiClientService();
      final summary = await PeriodSummaryService(client: client)
          .buildMonthSummary(current.date, [current]);

      expect(summary.generator, 'ai-thread-v2');
      expect(summary.monthlyContext?.entryIds,
          containsAll([first.id, last.id, current.id]));
      expect(summary.quietThreads, isEmpty);
      expect(summary.passages.where((passage) => passage.direction == 'dormant')
          .expand((passage) => passage.entryIds), contains(last.id));
      expect(client.lastUserPrompt, contains('silences'));
      expect((await repository.getSummary(summary.id))?.quietThreads,
          summary.quietThreads);
    });

    test('period summaries include historical period references', () async {
      SharedPreferences.setMockInitialValues({});
      const periodRepository = PeriodSummaryRepository();
      final client = _PeriodSummaryAiClientService();
      await periodRepository.saveSummary(_periodSummaryForTest(
        id: PeriodSummaryRepository.monthId(DateTime(2026, 6)),
        type: PeriodSummaryType.month,
        start: DateTime(2026, 6),
        brief: '六月还在被动承受压力。',
        notableChanges: const ['压力处理还比较被动'],
      ));
      await periodRepository.saveSummary(_periodSummaryForTest(
        id: PeriodSummaryRepository.monthId(DateTime(2025, 7)),
        type: PeriodSummaryType.month,
        start: DateTime(2025, 7),
        brief: '去年七月开始尝试散步恢复。',
        growthHighlights: const ['第一次把散步作为恢复方式'],
      ));
      await periodRepository.saveSummary(_periodSummaryForTest(
        id: PeriodSummaryRepository.yearId(2025),
        type: PeriodSummaryType.year,
        start: DateTime(2025),
        brief: '2025 年主要在学习建立恢复节奏。',
        growthHighlights: const ['开始主动寻找恢复方法'],
      ));
      final entry = _entry(
        id: 'historical-period-entry',
        date: DateTime(2026, 7, 6),
        content: '今年七月继续散步，也更能提前识别压力。',
      );
      await const DiaryRepository().saveEntry(entry);

      await PeriodSummaryService(client: client)
          .buildMonthSummary(DateTime(2026, 7), [entry]);

      await PeriodSummaryService(client: client)
          .buildYearSummary(2026, [entry]);

      expect(client.requestCount, 2);
      expect(client.lastUserPrompt, isNot(contains('removed month evidence')));
      expect(client.lastUserPrompt, isNot(contains('去年七月开始尝试散步恢复')));
    });

    test('period summary stores context source lines for developer tracing',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      const memoryRepository = MemoryRepository();
      final entry = _entry(
        id: 'period-source-entry',
        date: DateTime(2026, 7, 3),
        content: '晚上散步以后焦虑下降。',
      );
      await diaryRepository.saveEntry(entry);
      await summaryRepository.saveSummary(_summaryForTest(
        entry: entry,
        brief: '晚上散步以后焦虑下降',
        importance: 0.82,
        topics: const ['散步', '情绪调节'],
      ));
      await memoryRepository.saveMemory(MemoryEntry(
        id: 'memory:period-source',
        sourceEntryId: 'old-period-source',
        date: DateTime(2026, 7, 1),
        createdAt: DateTime(2026, 7, 1),
        summary: '散步后焦虑下降，状态恢复。',
        keywords: const ['散步', '焦虑', '恢复'],
        emotion: '放松',
        people: const [],
        tags: const ['情绪调节'],
        importance: 0.82,
        confidence: 0.76,
      ));

      final summary = await const PeriodSummaryService()
          .buildMonthSummary(DateTime(2026, 7), [entry]);

      expect(summary.contextSourceLines.join('\n'), contains('period_entry'));
      expect(summary.contextSourceLines.join('\n'), contains('entry_summary'));
      expect(summary.contextSourceLines.join('\n'), contains(entry.id));
      expect(summary.contextSourceLines.join('\n'), contains('2026-07-03'));
      expect(
          summary.contextSourceLines.join('\n'), contains('brief=晚上散步以后焦虑下降'));
      expect(
          summary.contextSourceLines.join('\n'), contains('importance=0.82'));
      expect(summary.contextSourceLines.join('\n'),
          contains('memory:period-source'));
      expect(summary.contextSourceLines.join('\n'), contains('signals='));
    });

    test('period summary traces raw entries even before summaries exist',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      final entry = _entry(
        id: 'period-raw-entry',
        date: DateTime(2026, 7, 4),
        content: '今天只保存了原始日记，还没有摘要。',
      );
      await diaryRepository.saveEntry(entry);

      final summary = await const PeriodSummaryService()
          .buildMonthSummary(DateTime(2026, 7), [entry]);
      final sourceText = summary.contextSourceLines.join('\n');

      expect(sourceText, contains('period_entry:period-raw-entry'));
      expect(sourceText, isNot(contains('entry_summary:period-raw-entry')));
    });

    test('offline period summaries avoid rule-derived themes from raw entries',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      final entry = _entry(
        id: 'period-local-theme',
        date: DateTime(2026, 7, 5),
        content: '晚上散步以后焦虑下降，整个人轻松了一些。',
      );
      await diaryRepository.saveEntry(entry);

      final summary = await const PeriodSummaryService()
          .buildMonthSummary(DateTime(2026, 7), [entry]);

      expect(summary.themes, isEmpty);
      expect(summary.emotions, isEmpty);
      expect(summary.brief, '2026年7月 共记录 1 篇日记。\n值得回看的记录有2026-07-05。');
    });

    test('an AI outage after evidence preparation saves only the quick review',
        () async {
      SharedPreferences.setMockInitialValues({});
      final entry = _entry(
          id: 'prepared-period-outage',
          date: DateTime(2026, 7, 6),
          content: '我今天下班后沿河走了一段。');
      await _seedPeriodThreads([..._earlierPeriodEntries(), entry]);
      final client = _PeriodSummaryAiClientService(beforeReply: () async {
        throw const AiClientException('测试中的模型暂不可用');
      });
      final summary = await PeriodSummaryService(client: client)
          .buildMonthSummary(entry.date, [entry]);
      final status =
          await const PeriodSummaryRepository().getStatus(summary.id);
      expect(client.requestCount, 1);
      expect(summary.generator, 'local-fallback-v2');
      expect(summary.brief, '2026年7月 共记录 1 篇日记。\n值得回看的记录有2026-07-06。');
      expect(summary.representativeEntryIds, [entry.id]);
      expect(summary.passages, isEmpty);
      expect(summary.emotions, isEmpty);
      expect(summary.outlook, isEmpty);
      expect(status?.state, PeriodSummaryState.failed);
    });

    test('offline summaries leave relationship and growth interpretation out',
        () async {
      SharedPreferences.setMockInitialValues({});
      const insightRepository = InsightRepository();
      const preferenceRepository = AiProfilePreferenceRepository();
      const stoneRepository = StoneTaskRepository();
      final date = DateTime(2026, 7, 3);
      final entry = _entry(
        id: 'period-entry',
        date: date,
        content: '今天和妈妈沟通，也完成了晚饭后散步。',
      );
      await insightRepository.saveInsight(_insight(
        entryId: entry.id,
        date: date,
        relationshipUpdate: const RelationshipUpdateCandidate(
          personName: '妈妈',
          relationship: 'family',
          summary: '晚饭后沟通更平和',
          emotion: '平和',
          pattern: '晚间沟通更顺畅',
          confidence: 0.62,
        ),
      ));
      await insightRepository.saveInsight(_insight(
        entryId: 'period-hidden-relationship',
        date: date.add(const Duration(days: 1)),
        relationshipUpdate: const RelationshipUpdateCandidate(
          personName: '小王',
          relationship: '同事',
          summary: '隐藏的协作摩擦',
          emotion: '紧张',
          pattern: '隐藏的互动模式',
          confidence: 0.7,
        ),
      ));
      await preferenceRepository.setHidden(
        targetType: AiProfilePreferenceTargetType.relationship,
        targetId: '小王',
        hidden: true,
      );
      await stoneRepository.saveTask(StoneTask(
        id: 'stone:period',
        sourceEntryId: entry.id,
        title: '晚饭后散步 10 分钟',
        description: '走一小圈即可。',
        createdAt: date,
        updatedAt: date,
        completedAt: date.add(const Duration(hours: 2)),
        status: StoneTaskStatus.completed,
        checkIns: [
          StoneTaskCheckIn(
            id: 'checkin:period',
            createdAt: date.add(const Duration(hours: 1)),
            note: '晚饭后散步完成了一小圈',
          ),
        ],
      ));

      final summary = await const PeriodSummaryService()
          .buildMonthSummary(DateTime(2026, 7), [entry]);

      expect(summary.relationshipHighlights, isEmpty);
      expect(summary.stoneHighlights, isEmpty);
    });
  });

  group('AiContextBuilder calendar matches', () {
    test('period context keeps higher-importance summaries within budget',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      final entries = <DiaryEntry>[];
      for (var index = 0; index < 50; index++) {
        final entry = _entry(
          id: 'period-budget-$index',
          date: DateTime(2026, 7, 1 + (index % 28)),
          content: '周期摘要预算 $index',
        );
        entries.add(entry);
        await diaryRepository.saveEntry(entry);
        await summaryRepository.saveSummary(_summaryForTest(
          entry: entry,
          brief: '周期摘要预算 $index',
          importance: index == 49 ? 0.95 : 0.3,
        ));
      }

      final package = await const AiContextBuilder().buildForPeriodSummary(
        start: DateTime(2026, 7, 1),
        end: DateTime(2026, 7, 31, 23, 59, 59),
      );
      final latestTrace =
          await const AiRetrievalTraceRepository().getTrace('period:last');

      expect(package.periodEntries, hasLength(50));
      expect(package.periodSummaries, hasLength(48));
      expect(package.periodSummaries.first.entryId, 'period-budget-49');
      expect(package.debugSummary, contains('entrySummaries=48'));
      expect(
        package.debugSummary,
        contains('budget=periodEntries:50/50,entrySummaries:48/50'),
      );
      expect(latestTrace?.scenario, AiContextScenario.periodSummary.name);
      expect(latestTrace?.contextSummary, package.debugSummary);
    });

    test('loads historical solar today and nearby entries', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      final current = _entry(
        id: 'current',
        date: DateTime(2026, 7, 3),
        content: '今天重新开始跑步。',
      );
      final sameDay = _entry(
        id: 'same-day',
        date: DateTime(2025, 7, 3),
        content: '去年今天也去跑步。',
      );
      final nearby = _entry(
        id: 'nearby',
        date: DateTime(2024, 7, 2),
        content: '前年差一天记录运动。',
      );
      final far = _entry(
        id: 'far',
        date: DateTime(2023, 7, 8),
        content: '距离太远。',
      );
      final future = _entry(
        id: 'future',
        date: DateTime(2027, 7, 3),
        content: '未来日记。',
      );
      for (final entry in [current, sameDay, nearby, far, future]) {
        await diaryRepository.saveEntry(entry);
      }

      final package =
          await const AiContextBuilder().buildForTodayInsight(current);

      expect(package.calendarMatches.map((match) => match.entry.id),
          ['same-day', 'nearby']);
      expect(package.calendarMatches.first.reason, contains('年前的今天'));
      expect(
        package.retrievalTrace?.items
            .where((item) => item.sourceType == 'calendar')
            .map((item) => item.sourceId),
        ['same-day', 'nearby'],
      );
      final traceItem = package.retrievalTrace?.items
          .firstWhere((item) => item.sourceId == 'same-day');
      expect(traceItem?.rerankSignals['calendarScore'], 8);
      expect(traceItem?.rerankSignals['yearDistance'], 1);
      expect(traceItem?.rerankSignals['dayOffset'], 0);
      expect(traceItem?.rerankSignals['usedSummary'], 0);
      expect(traceItem?.rerankSignals['calendarType.solar'], 1);
    });

    test('uses entry summaries for calendar context when available', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      final current = _entry(
        id: 'calendar-summary-current',
        date: DateTime(2026, 7, 3),
        content: '今天重新考虑运动习惯。',
      );
      final past = _entry(
        id: 'calendar-summary-past',
        date: DateTime(2025, 7, 3),
        content: '这是一段很长的历史原文，不应该直接进入多年今日上下文。',
      );
      await diaryRepository.saveEntry(current);
      await diaryRepository.saveEntry(past);
      await summaryRepository.saveSummary(_summaryForTest(
        entry: past,
        brief: '去年同日记录了运动恢复状态。',
        importance: 0.8,
        topics: const ['运动', '恢复'],
      ));

      final package =
          await const AiContextBuilder().buildForTodayInsight(current);
      final match = package.calendarMatches.single;
      final traceItem = package.retrievalTrace!.items
          .singleWhere((item) => item.sourceId == past.id);

      expect(match.summary?.brief, '去年同日记录了运动恢复状态。');
      expect(match.contextSummary, contains('去年同日记录了运动恢复状态。'));
      expect(match.contextSummary, isNot(contains('很长的历史原文')));
      expect(traceItem.summary, contains('去年同日记录了运动恢复状态。'));
      expect(traceItem.summary, isNot(contains('很长的历史原文')));
      expect(traceItem.reasons, contains('使用历史摘要包'));
    });

    test('labels fixed solar festival matches', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      final current = _entry(
        id: 'national-current',
        date: DateTime(2026, 10, 1),
        content: '今年国庆在家休息。',
      );
      final festivalPast = _entry(
        id: 'national-past',
        date: DateTime(2025, 10, 1),
        content: '去年国庆和家人吃饭。',
      );
      final nearbyPast = _entry(
        id: 'national-nearby',
        date: DateTime(2024, 10, 2),
        content: '前年差一天还在旅途中。',
      );
      for (final entry in [current, festivalPast, nearbyPast]) {
        await diaryRepository.saveEntry(entry);
      }

      final package =
          await const AiContextBuilder().buildForTodayInsight(current);
      final festival = package.calendarMatches.first;

      expect(festival.entry.id, 'national-past');
      expect(festival.label, '国庆节');
      expect(festival.reason, contains('国庆节'));
      expect(
        package.retrievalTrace?.items
            .firstWhere((item) => item.sourceId == 'national-past')
            .matchedTokens,
        contains('国庆节'),
      );
    });

    test('labels fixed lunar festival matches', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      final current = _entry(
        id: 'dragon-boat-current',
        date: DateTime(2026, 6, 19),
        content: '今年端午在家吃粽子。',
      );
      final festivalPast = _entry(
        id: 'dragon-boat-past',
        date: DateTime(2025, 5, 31),
        content: '去年端午也写到家庭聚餐。',
      );
      final ordinary = _entry(
        id: 'dragon-boat-ordinary',
        date: DateTime(2025, 6, 19),
        content: '去年同公历日期是普通记录。',
      );
      for (final entry in [current, festivalPast, ordinary]) {
        await diaryRepository.saveEntry(entry);
      }

      final package =
          await const AiContextBuilder().buildForTodayInsight(current);
      final festival = package.calendarMatches.first;
      final traceItem = package.retrievalTrace?.items
          .firstWhere((item) => item.sourceId == festivalPast.id);

      expect(festival.entry.id, 'dragon-boat-past');
      expect(festival.label, '端午节');
      expect(festival.calendarType, 'lunar_festival');
      expect(festival.reason, contains('端午节'));
      expect(traceItem?.reasons, contains('农历节日：端午节'));
      expect(traceItem?.matchedTokens, contains('端午节'));
      expect(traceItem?.rerankSignals['calendarType.lunarFestival'], 1);
      expect(traceItem?.rerankSignals['calendarScore'], 10);
      expect(traceItem?.rerankSignals['yearDistance'], 1);
    });

    test('uses custom calendar memories for today matches', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const calendarRepository = CalendarMemoryRepository();
      final date = DateTime(2026, 7, 3);
      await calendarRepository.saveMemory(CalendarMemory(
        id: 'grandma-birthday',
        title: '外婆生日',
        month: 7,
        day: 3,
        createdAt: date,
        updatedAt: date,
      ));
      final current = _entry(
        id: 'anniversary-current',
        date: date,
        content: '今天想起外婆。',
      );
      final past = _entry(
        id: 'anniversary-past',
        date: DateTime(2025, 7, 3),
        content: '去年这天也写到了外婆。',
      );
      for (final entry in [current, past]) {
        await diaryRepository.saveEntry(entry);
      }

      final package =
          await const AiContextBuilder().buildForTodayInsight(current);
      final match = package.calendarMatches.single;

      expect(match.label, '外婆生日');
      expect(match.reason, contains('外婆生日'));
      expect(match.score, 11);
      expect(
        package.retrievalTrace?.items
            .singleWhere((item) => item.sourceType == 'calendar')
            .matchedTokens,
        contains('外婆生日'),
      );
    });

    test('uses custom lunar calendar memories for today matches', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const calendarRepository = CalendarMemoryRepository();
      final date = DateTime(2026, 6, 19);
      await calendarRepository.saveMemory(CalendarMemory(
        id: 'lunar-family-day',
        title: '农历家庭日',
        month: 5,
        day: 5,
        createdAt: date,
        updatedAt: date,
        type: CalendarMemoryType.lunar,
      ));
      final current = _entry(
        id: 'lunar-anniversary-current',
        date: date,
        content: '今天又想起家里的农历纪念日。',
      );
      final past = _entry(
        id: 'lunar-anniversary-past',
        date: DateTime(2025, 5, 31),
        content: '去年农历五月初五也写了家里的事。',
      );
      for (final entry in [current, past]) {
        await diaryRepository.saveEntry(entry);
      }

      final package =
          await const AiContextBuilder().buildForTodayInsight(current);
      final match = package.calendarMatches.first;

      expect(match.entry.id, past.id);
      expect(match.label, '农历家庭日');
      expect(match.calendarType, 'lunar');
      expect(match.score, 11);
      expect(match.reason, contains('农历家庭日'));
      expect(
          package.retrievalTrace?.items.first.reasons, contains('农历纪念日：农历家庭日'));
    });

    test('matches custom solar anniversaries within a nearby window', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const calendarRepository = CalendarMemoryRepository();
      final now = DateTime(2026, 7, 5);
      await calendarRepository.saveMemory(CalendarMemory(
        id: 'anniversary-trip',
        title: '第一次旅行纪念日',
        month: 7,
        day: 3,
        createdAt: now,
        updatedAt: now,
      ));
      final current = _entry(
        id: 'anniversary-window-current',
        date: now,
        content: '这几天又想起第一次旅行。',
      );
      final nearPast = _entry(
        id: 'anniversary-window-past',
        date: DateTime(2025, 7, 2),
        content: '去年旅行纪念日前一天也写了这件事。',
      );
      final ordinaryToday = _entry(
        id: 'ordinary-today-past',
        date: DateTime(2025, 7, 5),
        content: '去年今天只是普通记录。',
      );
      final outsideWindow = _entry(
        id: 'anniversary-outside-window',
        date: DateTime(2024, 7, 8),
        content: '这条离纪念日太远。',
      );
      for (final entry in [
        current,
        nearPast,
        ordinaryToday,
        outsideWindow,
      ]) {
        await diaryRepository.saveEntry(entry);
      }

      final package =
          await const AiContextBuilder().buildForTodayInsight(current);
      final ids = package.calendarMatches.map((match) => match.entry.id);
      final anniversary = package.calendarMatches
          .firstWhere((match) => match.entry.id == 'anniversary-window-past');

      expect(ids, contains('anniversary-window-past'));
      expect(ids, contains('ordinary-today-past'));
      expect(ids, isNot(contains('anniversary-outside-window')));
      expect(anniversary.label, '第一次旅行纪念日');
      expect(anniversary.score, 11);
      expect(anniversary.dayOffset, -1);
      expect(anniversary.reason, contains('第一次旅行纪念日附近'));
      expect(
        package.retrievalTrace?.items
            .firstWhere((item) => item.sourceId == 'anniversary-window-past')
            .matchedTokens,
        contains('第一次旅行纪念日'),
      );
    });

    test('does not treat disabled or lunar memories as solar matches',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const calendarRepository = CalendarMemoryRepository();
      final now = DateTime(2026, 7, 3);
      await calendarRepository.saveMemory(CalendarMemory(
        id: 'disabled-memory',
        title: '禁用纪念日',
        month: 7,
        day: 3,
        createdAt: now,
        updatedAt: now,
        enabled: false,
      ));
      await calendarRepository.saveMemory(CalendarMemory(
        id: 'lunar-memory',
        title: '农历生日',
        month: 7,
        day: 3,
        createdAt: now,
        updatedAt: now,
        type: CalendarMemoryType.lunar,
      ));
      final current = _entry(
        id: 'calendar-filter-current',
        date: now,
        content: '今天想起一些日期。',
      );
      final past = _entry(
        id: 'calendar-filter-past',
        date: DateTime(2025, 7, 3),
        content: '去年今天也想起一些日期。',
      );
      for (final entry in [current, past]) {
        await diaryRepository.saveEntry(entry);
      }

      final package =
          await const AiContextBuilder().buildForTodayInsight(current);
      final match = package.calendarMatches.single;

      expect(match.label, isNull);
      expect(match.calendarType, 'solar');
      expect(match.reason, contains('年前的今天'));
      expect(match.reason, isNot(contains('农历生日')));
      expect(match.reason, isNot(contains('禁用纪念日')));
    });

    test('daily keeps original entries, questions can use relationship profiles', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const insightRepository = InsightRepository();
      const stoneRepository = StoneTaskRepository();
      final current = _entry(
        id: 'current-context',
        date: DateTime(2026, 7, 3),
        content: '今天和妈妈聊完以后去散步，感觉恢复了一些。',
      );
      await diaryRepository.saveEntry(current);
      await diaryRepository.saveEntry(_entry(
          id: 'profile-1', date: DateTime(2026, 7, 1), content: '散步后感觉轻松。'));
      await diaryRepository.saveEntry(_entry(
          id: 'relationship-1',
          date: DateTime(2026, 7, 2),
          content: '晚饭后和妈妈聊了会儿。'));
      for (final item in [
        _insight(
          entryId: 'profile-1',
          date: DateTime(2026, 7, 1),
          profileCandidate: const ProfileUpdateCandidate(
            field: 'self_regulation',
            value: '散步可能帮助恢复状态',
            confidence: 0.64,
          ),
        ),
        _insight(
          entryId: 'profile-2',
          date: DateTime(2026, 7, 2),
          profileCandidate: const ProfileUpdateCandidate(
            field: 'self_regulation',
            value: '散步可能帮助恢复状态',
            confidence: 0.65,
          ),
        ),
        _insight(
          entryId: 'profile-3',
          date: DateTime(2026, 7, 3),
          profileCandidate: const ProfileUpdateCandidate(
            field: 'self_regulation',
            value: '散步可能帮助恢复状态',
            confidence: 0.63,
          ),
        ),
        _insight(
          entryId: 'relationship-1',
          date: DateTime(2026, 7, 2),
          relationshipUpdate: const RelationshipUpdateCandidate(
            personName: '妈妈',
            relationship: 'family',
            summary: '晚饭后沟通更平和',
            emotion: '平和',
            pattern: '晚间沟通更顺畅',
            confidence: 0.62,
          ),
        ),
      ]) {
        await insightRepository.saveInsight(item);
      }
      await stoneRepository.saveTask(StoneTask(
        id: 'stone:walk',
        sourceEntryId: 'profile-1',
        title: '晚饭后散步 10 分钟',
        description: '走一小圈即可。',
        createdAt: DateTime(2026, 7, 1),
        updatedAt: DateTime(2026, 7, 1),
        tags: const ['散步'],
      ));
      await const MemoryRepository().saveMemory(MemoryEntry(
        id: 'ai-user-profile',
        sourceEntryId: 'profile-1',
        date: DateTime(2026, 7, 3),
        createdAt: DateTime(2026, 7, 3),
        summary: '用户画像：散步和晚间节奏对恢复状态有帮助，和妈妈的沟通需要温和处理。',
        keywords: ['散步', '恢复', '妈妈'],
        emotion: '需要具体建议',
        people: ['妈妈'],
        tags: const ['用户画像', 'AI综合画像'],
        evidenceEntryIds: ['profile-1', 'relationship-1'],
        importance: 0.9,
        confidence: 0.74,
      ));

      final package =
          await const AiContextBuilder().buildForTodayInsight(current);

      expect(package.profileFacts, isEmpty);
      expect(package.relatedMemories.map((item) => item.memory.id),
          isNot(contains('ai-user-profile')));
      expect(package.relationshipProfiles, isEmpty);
      expect(package.recentEntries.map((item) => item.content),
          contains('晚饭后和妈妈聊了会儿。'));
      expect(package.stoneTasks.map((item) => item.title),
          contains('晚饭后散步 10 分钟'));
      expect(package.debugSummary, contains('memories:0/8'));
      expect(package.retrievalTrace?.items.map((item) => item.sourceType),
          contains('stone'));
      expect(package.retrievalTrace?.items.map((item) => item.sourceId),
          isNot(contains('ai-user-profile')));
      final question =
          await const AiContextBuilder().buildForQuestion('我和妈妈相处如何？');
      expect(question.relationshipProfiles.map((item) => item.personName),
          contains('妈妈'));
      expect(
        question.retrievalTrace?.items
            .firstWhere((item) => item.sourceType == 'relationship')
            .rerankSignals['evidence'],
        1,
      );
    });

    test('search returns entry summaries and diary segments', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      const traceRepository = AiRetrievalTraceRepository();
      final entry = _entry(
        id: 'entry-search',
        date: DateTime(2026, 7, 3),
        content: '晚上跑步以后状态恢复。',
      );
      await diaryRepository.saveEntry(entry);
      final segments = const EntrySummaryService().buildSegments(entry);
      final summary = const EntrySummaryService().buildSummary(entry, segments);
      await summaryRepository.saveSegments(entry.id, segments);
      await summaryRepository.saveSummary(summary);

      final package = await const AiContextBuilder().buildForSearch('跑步 恢复');

      expect(package.searchMatches.map((match) => match.sourceType),
          containsAll(['entry_summary', 'segment']));
      expect(package.debugSummary, contains('search='));
      expect(package.debugSummary, contains('budget=searchMatches:'));
      expect(
        package.retrievalTrace?.items
            .map((item) => item.sourceType)
            .where((type) => type == 'entry_summary' || type == 'segment'),
        isNotEmpty,
      );
      final savedTrace = await traceRepository.getTrace('search:last');
      expect(savedTrace?.scenario, AiContextScenario.search.name);
      expect(savedTrace?.contextSummary, startsWith(package.debugSummary));
      expect(savedTrace?.contextSummary, contains('searchDiagnostics='));
      expect(savedTrace?.items.map((item) => item.sourceType),
          containsAll(['entry_summary', 'segment']));
    });

    test('question context preserves diary and segment matches', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      const traceRepository = AiRetrievalTraceRepository();
      final entry = _entry(
        id: 'entry-question',
        date: DateTime(2026, 7, 3),
        content: '晚上散步以后焦虑下降。',
      );
      await diaryRepository.saveEntry(entry);
      final segments = const EntrySummaryService().buildSegments(entry);
      final summary = const EntrySummaryService().buildSummary(entry, segments);
      await summaryRepository.saveSegments(entry.id, segments);
      await summaryRepository.saveSummary(summary);

      final package = await const AiContextBuilder().buildForQuestion('散步 焦虑');

      expect(package.scenario, AiContextScenario.question);
      expect(package.searchMatches, isNotEmpty);
      expect(package.searchMatches.map((match) => match.sourceType),
          contains('segment'));
      expect(package.retrievalTrace?.scenario, AiContextScenario.question.name);
      final savedTrace = await traceRepository.getTrace('question:last');
      expect(savedTrace?.scenario, AiContextScenario.question.name);
      expect(savedTrace?.contextSummary, startsWith(package.debugSummary));
      expect(savedTrace?.contextSummary, contains('searchDiagnostics='));
      expect(savedTrace?.items.map((item) => item.sourceType),
          contains('segment'));
    });

    test('question context deduplicates memory search matches', () async {
      SharedPreferences.setMockInitialValues({});
      const memoryRepository = MemoryRepository();
      const traceRepository = AiRetrievalTraceRepository();
      final date = DateTime(2026, 7, 3);
      final memory = MemoryEntry(
        id: 'memory:question-dedupe',
        sourceEntryId: 'memory-question-source',
        date: date,
        createdAt: date,
        summary: '散步后焦虑下降，状态更容易恢复。',
        keywords: const ['散步', '焦虑', '恢复'],
        emotion: '放松',
        people: const [],
        tags: const ['自我调节'],
        importance: 0.8,
        confidence: 0.76,
      );
      await memoryRepository.saveMemory(memory);

      final package = await const AiContextBuilder().buildForQuestion('散步 焦虑');
      final savedTrace = await traceRepository.getTrace('question:last');

      expect(package.searchMatches.map((match) => match.sourceType),
          contains('memory'));
      expect(package.searchMatches.map((match) => match.sourceId),
          contains(memory.id));
      expect(
        package.searchMatches
            .firstWhere((match) => match.sourceId == memory.id)
            .rerankSignals,
        isNotEmpty,
      );
      expect(package.relatedMemories.map((result) => result.memory.id),
          isNot(contains(memory.id)));
      expect(
        savedTrace?.items.where((item) => item.sourceId == memory.id).length,
        1,
      );
      expect(
        savedTrace?.items
            .firstWhere((item) => item.sourceId == memory.id)
            .rerankSignals,
        isNotEmpty,
      );
    });

    test('today context persists related memory rerank signals in trace',
        () async {
      SharedPreferences.setMockInitialValues({});
      const memoryRepository = MemoryRepository();
      const traceRepository = AiRetrievalTraceRepository();
      final date = DateTime(2026, 7, 3);
      final entry = _entry(
        id: 'today-memory-rerank-entry',
        date: date,
        content: '今天散步以后焦虑下降，身体放松。',
      );
      await memoryRepository.saveMemory(MemoryEntry(
        id: 'memory:today-rerank',
        sourceEntryId: 'old-walk-entry',
        date: date.subtract(const Duration(days: 2)),
        createdAt: date.subtract(const Duration(days: 2)),
        summary: '散步能帮助用户降低焦虑并恢复状态。',
        keywords: const ['散步', '焦虑', '恢复'],
        emotion: '放松',
        people: const [],
        tags: const ['情绪调节'],
        importance: 0.82,
        confidence: 0.76,
      ));

      final package =
          await const AiContextBuilder().buildForTodayInsight(entry);
      final trace = await traceRepository.getTrace(entry.id);

      expect(package.relatedMemories.single.rerankSignals, isNotEmpty);
      expect(trace?.items.single.rerankSignals, isNotEmpty);
      expect(trace?.items.single.rerankSignals.keys, contains('keyword'));
    });

    test('today context keeps related memory budget within design limit',
        () async {
      SharedPreferences.setMockInitialValues({});
      const memoryRepository = MemoryRepository();
      const traceRepository = AiRetrievalTraceRepository();
      final date = DateTime(2026, 7, 3);
      final entry = _entry(
        id: 'today-memory-budget-entry',
        date: date,
        content: '今天散步以后焦虑下降，状态恢复。',
      );
      for (var index = 0; index < 10; index++) {
        await memoryRepository.saveMemory(MemoryEntry(
          id: 'memory:today-budget-$index',
          sourceEntryId: 'budget-memory-source-$index',
          date: date.subtract(Duration(days: index + 1)),
          createdAt: date.subtract(Duration(days: index + 1)),
          summary: '散步帮助焦虑下降并恢复状态，第 $index 条。',
          keywords: const ['散步', '焦虑', '恢复'],
          emotion: '放松',
          people: const [],
          tags: const ['情绪调节'],
          importance: 0.8,
          confidence: 0.74,
        ));
      }

      final package =
          await const AiContextBuilder().buildForTodayInsight(entry);
      final trace = await traceRepository.getTrace(entry.id);

      expect(package.relatedMemories, hasLength(8));
      expect(
        trace?.items.where((item) => item.sourceType == 'memory'),
        hasLength(8),
      );
      expect(package.debugSummary, contains('memories=8'));
      expect(package.debugSummary, contains('budget=memories:8/8'));
    });

    test('today context does not include old profile fact candidates',
        () async {
      SharedPreferences.setMockInitialValues({});
      const insightRepository = InsightRepository();
      final date = DateTime(2026, 7, 3);
      final entry = _entry(
        id: 'today-profile-budget-entry',
        date: date,
        content: '今天散步后状态恢复。',
      );
      for (var index = 0; index < 7; index++) {
        await insightRepository.saveInsight(_insight(
          entryId: 'profile-budget-$index',
          date: date.subtract(Duration(days: index)),
          profileCandidate: ProfileUpdateCandidate(
            field: 'profile_budget_$index',
            value: '画像预算测试 $index',
            confidence: 0.66,
          ),
        ));
      }

      final package =
          await const AiContextBuilder().buildForTodayInsight(entry);

      expect(package.profileFacts, isEmpty);
      expect(package.debugSummary, isNot(contains('profile=')));
      expect(package.debugSummary, contains('profile:0/0'));
    });

    test('today retrieves earlier entries without rebuilding old readings',
        () async {
      SharedPreferences.setMockInitialValues({});
      final earlier = _entry(id: 'prior', date: DateTime(2026, 7, 2));
      await const DiaryRepository().saveEntry(earlier);
      final package = await AiContextBuilder(
        insightRepository: _NoPriorInsights(),
        feedbackRepository: _NoPriorCorrections(),
      ).buildForTodayInsight(_entry(id: 'current', date: DateTime(2026, 7, 3)));

      expect(package.recentEntries.single.id, earlier.id);
      expect(package.userCorrections, isEmpty);
      expect(package.relationshipProfiles, isEmpty);
      expect(package.debugSummary, contains('relationships:0/0'));
      expect(package.retrievalTrace?.sourceCount, package.sourceCount);
      expect(
        package.retrievalTrace?.items
            .where((item) => item.sourceType == 'relationship'),
        isEmpty,
      );
    });

    test('today context keeps active stone task budget within design limit',
        () async {
      SharedPreferences.setMockInitialValues({});
      const stoneRepository = StoneTaskRepository();
      final date = DateTime(2026, 7, 3);
      final entry = _entry(
        id: 'today-stone-budget-entry',
        date: date,
        content: '今天想看一下最近的成长线索。',
      );
      for (var index = 0; index < 7; index++) {
        await stoneRepository.saveTask(StoneTask(
          id: 'stone:budget-$index',
          sourceEntryId: 'stone-source-$index',
          title: '成长线索 $index',
          description: '一个可执行的小行动。',
          createdAt: date.subtract(Duration(days: index)),
          updatedAt: date.subtract(Duration(days: index)),
          status: StoneTaskStatus.active,
        ));
      }

      final package =
          await const AiContextBuilder().buildForTodayInsight(entry);

      expect(package.stoneTasks, hasLength(5));
      expect(package.debugSummary, contains('stone=5'));
      expect(package.retrievalTrace?.sourceCount, package.sourceCount);
      expect(
        package.retrievalTrace?.items
            .where((item) => item.sourceType == 'stone'),
        hasLength(5),
      );
    });
  });

  group('DiaryRepository', () {
    test('scans active entries in pages', () async {
      SharedPreferences.setMockInitialValues({});
      const repository = DiaryRepository();
      for (var index = 0; index < 5; index++) {
        await repository.saveEntry(_entry(
          id: 'scan-entry-$index',
          date: DateTime(2026, 7, index + 1),
          content: '分页扫描日记 $index',
        ));
      }

      final pages = await repository.scanEntries(pageSize: 2).toList();

      expect(
        pages.map((page) => page.length),
        everyElement(lessThanOrEqualTo(2)),
      );
      expect(pages.expand((page) => page), hasLength(5));
      expect(
        pages.expand((page) => page).map((entry) => entry.id).toSet(),
        {
          'scan-entry-0',
          'scan-entry-1',
          'scan-entry-2',
          'scan-entry-3',
          'scan-entry-4',
        },
      );
    });
  });

  group('DiaryRepository trash', () {
    test('removing the only diary cancels its diary, index and period jobs',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      const queue = AiAnalysisQueueRepository();
      final entry = _entry(id: 'only-diary-in-period');
      await diaries.saveEntry(entry);
      final month = await queue.enqueueMonthSummary(entry.date);
      final year = await queue.enqueueYearSummary(entry.date.year);
      final index = await queue.enqueueEmbeddingRebuildEntry(entry);
      expect(await queue.getJob(entry.id), isNotNull);

      await diaries.moveToTrash(entry.id);

      for (final id in [entry.id, index.id, month.id, year.id]) {
        expect(await queue.getJob(id), isNull);
      }
      expect(await queue.listJobs(), isEmpty);
      expect(await diaries.listTrashEntries(), hasLength(1));
    });

    test('ignores trash index key when scanning trash items', () async {
      SharedPreferences.setMockInitialValues({
        'diary.trash.index': <String>['index'],
      });

      final items = await const DiaryRepository().listTrashEntries();

      expect(items, isEmpty);
    });

    test('ignores trash items stored with a non-string value', () async {
      SharedPreferences.setMockInitialValues({
        'diary.trash.index': <String>['entry-1'],
        'diary.trash.entry-1': <String>['corrupted'],
      });

      final items = await const DiaryRepository().listTrashEntries();
      final prefs = await SharedPreferences.getInstance();

      expect(items, isEmpty);
      expect(prefs.containsKey('diary.trash.entry-1'), isFalse);
      expect(prefs.containsKey('diary.trash.index'), isFalse);
    });

    test('purges expired trash with legacy string list item values', () async {
      SharedPreferences.setMockInitialValues({
        'diary.trash.index': <String>['entry-1'],
        'diary.trash.entry-1': <String>['corrupted'],
      });

      await const DiaryRepository().purgeExpiredTrash();
      final prefs = await SharedPreferences.getInstance();

      expect(prefs.containsKey('diary.trash.entry-1'), isFalse);
      expect(prefs.containsKey('diary.trash.index'), isFalse);
    });

    test('ignores corrupted trash json without failing the list', () async {
      SharedPreferences.setMockInitialValues({
        'diary.trash.index': <String>['entry-1'],
        'diary.trash.entry-1': '{broken',
      });

      final items = await const DiaryRepository().listTrashEntries();

      expect(items, isEmpty);
    });

    test('falls back when trash metadata has invalid field types', () async {
      final entry = _entry(
        id: 'entry-1',
        date: DateTime.now(),
        content: '回收站元数据类型异常也不能阻断启动。',
      );
      SharedPreferences.setMockInitialValues({
        'diary.trash.index': <String>['entry-1'],
        'diary.trash.entry-1': jsonEncode({
          'entry': entry.toJson(),
          'deletedAt': <String>['corrupted'],
        }),
      });

      final items = await const DiaryRepository().listTrashEntries();

      expect(items, hasLength(1));
      expect(items.single.entry.id, entry.id);
      expect(items.single.deletedAt, entry.updatedAt);
    });

    test('repairs trash index values when non-string ids are present',
        () async {
      SharedPreferences.setMockInitialValues({
        'diary.trash.index': <Object?>['entry-1', 12, null],
      });

      final items = await const DiaryRepository().listTrashEntries();
      final prefs = await SharedPreferences.getInstance();

      expect(items, isEmpty);
      expect(prefs.containsKey('diary.trash.index'), isFalse);
    });

    test('restore from trash requeues AI artifact rebuild', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const queueRepository = AiAnalysisQueueRepository();
      const insightRepository = InsightRepository();
      final entry = _entry(
        id: 'trash-restore-ai',
        date: DateTime(2026, 7, 3),
        content: '恢复后需要重新整理 AI 资料。',
      );
      await diaryRepository.saveEntry(entry);
      await queueRepository.enqueueEntry(entry);
      await queueRepository.enqueueEmbeddingRebuildEntry(entry);
      await diaryRepository.moveToTrash(entry.id);

      expect(await queueRepository.getJob(entry.id), isNull);
      expect(await queueRepository.getJob('embedding:${entry.id}'), isNull);
      expect(await diaryRepository.getEntryById(entry.id), isNull);

      await diaryRepository.restoreFromTrash(entry.id);
      final restored = await diaryRepository.getEntryById(entry.id);
      final job = await queueRepository.getJob(entry.id);
      final status = await insightRepository.getStatus(entry.id);

      expect(restored?.content, entry.content);
      expect(job?.state, AiAnalysisJobState.pending);
      expect(job?.pipelineVersion, entry.updatedAt.microsecondsSinceEpoch);
      expect(status?.state, DiaryAnalysisState.queued);
      expect(status?.message, contains('回收站恢复'));
    });

    test('trash keeps AI artifacts until permanent delete', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const summaryRepository = EntrySummaryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      const insightRepository = InsightRepository();
      const embeddingService = EmbeddingService();
      final entry = _entry(
        id: 'trash-ai-artifacts',
        date: DateTime(2026, 7, 3),
        content: '这篇日记已经生成摘要、向量和洞察。',
      );
      final summary = _summaryForTest(
        entry: entry,
        brief: '已经生成 AI 资料',
        importance: 0.7,
      );
      final segments = const EntrySummaryService().buildSegments(entry);
      await diaryRepository.saveEntry(entry);
      await summaryRepository.saveSummary(summary);
      await summaryRepository.saveSegments(entry.id, segments);
      await _saveTestEmbedding(
        repository: embeddingRepository,
        service: embeddingService,
        entryId: entry.id,
        sourceType: AiEmbeddingSourceType.entry,
        sourceId: entry.id,
        text: _entryEmbeddingTextForTest(entry, summary),
        generatedAt: entry.updatedAt,
      );
      await _saveTestEmbedding(
        repository: embeddingRepository,
        service: embeddingService,
        entryId: entry.id,
        sourceType: AiEmbeddingSourceType.summary,
        sourceId: entry.id,
        text: _summaryEmbeddingTextForTest(summary),
        generatedAt: entry.updatedAt,
      );
      await insightRepository.saveInsight(_insight(
        entryId: entry.id,
        date: entry.date,
      ));

      await diaryRepository.moveToTrash(entry.id);

      expect(await summaryRepository.getSummary(entry.id), isNotNull);
      expect(await embeddingRepository.listForEntry(entry.id), isNotEmpty);
      expect(await insightRepository.getInsight(entry.id), isNotNull);

      await diaryRepository.permanentlyDeleteFromTrash(entry.id);

      expect(await summaryRepository.getSummary(entry.id), isNull);
      expect(await embeddingRepository.listForEntry(entry.id), isEmpty);
      expect(await insightRepository.getInsight(entry.id), isNull);
    });

    test('trash keeps stone source references until permanent delete',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const stoneRepository = StoneTaskRepository();
      final entry = _entry(
        id: 'trash-stone-source',
        date: DateTime(2026, 7, 3),
        content: '这篇日记生成了一个成长线索。',
      );
      await diaryRepository.saveEntry(entry);
      await stoneRepository.saveTask(StoneTask(
        id: 'stone:trash-source',
        sourceEntryId: entry.id,
        title: '散步',
        description: '晚饭后散步。',
        createdAt: entry.createdAt,
        updatedAt: entry.updatedAt,
        checkIns: [
          StoneTaskCheckIn(
            id: 'checkin:trash-source',
            createdAt: entry.createdAt,
            note: '完成了一次',
            sourceEntryId: entry.id,
          ),
        ],
      ));

      await diaryRepository.moveToTrash(entry.id);
      final task = await stoneRepository.getTask('stone:trash-source');

      expect(task, isNotNull);
      expect(task?.sourceEntryId, entry.id);
      expect(task?.checkIns.single.sourceEntryId, entry.id);

      await diaryRepository.permanentlyDeleteFromTrash(entry.id);
      final permanentlyDeletedTask =
          await stoneRepository.getTask('stone:trash-source');

      expect(permanentlyDeletedTask, isNotNull);
      expect(permanentlyDeletedTask?.sourceEntryId, isEmpty);
      expect(permanentlyDeletedTask?.checkIns.single.sourceEntryId, isNull);
    });

    test('move to trash marks period summaries referencing the entry stale',
        () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const periodRepository = PeriodSummaryRepository();
      final date = DateTime(2026, 7, 3);
      final entry = _entry(
        id: 'trash-period-source',
        date: date,
        content: '这篇日记参与了月度和年度总结。',
      );
      await diaryRepository.saveEntry(entry);
      await periodRepository.saveSummary(PeriodSummary(
        id: 'month:2026-07',
        type: PeriodSummaryType.month,
        startDate: DateTime(2026, 7),
        endDate: DateTime(2026, 7, 31, 23, 59, 59),
        generatedAt: date,
        entryCount: 1,
        brief: '七月摘要',
        themes: const [],
        emotions: const [],
        representativeEntryIds: [entry.id],
        generator: 'test',
        coveredEntryIds: [entry.id],
      ));
      await periodRepository.saveSummary(PeriodSummary(
        id: 'year:2026',
        type: PeriodSummaryType.year,
        startDate: DateTime(2026),
        endDate: DateTime(2026, 12, 31, 23, 59, 59),
        generatedAt: date,
        entryCount: 1,
        brief: '全年摘要',
        themes: const [],
        emotions: const [],
        representativeEntryIds: const [],
        generator: 'test',
        coveredEntryIds: [entry.id],
        contextSourceLines: [
          'period_entry:${entry.id} | 2026-07-03 | 这篇日记参与总结',
        ],
      ));

      await diaryRepository.moveToTrash(entry.id);

      expect(await periodRepository.getSummary('month:2026-07'), isNotNull);
      expect(await periodRepository.getSummary('year:2026'), isNotNull);
      expect((await periodRepository.getStatus('month:2026-07'))?.needsUpdate,
          isTrue);
      expect(
          (await periodRepository.getStatus('year:2026'))?.needsUpdate, isTrue);
    });

    test('trash keeps debug traces until permanent delete', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const memoryRepository = MemoryRepository();
      const promptRepository = AiPromptTraceRepository();
      const retrievalRepository = AiRetrievalTraceRepository();
      final date = DateTime(2026, 7, 3);
      final entry = _entry(
        id: 'trash-debug-source',
        date: date,
        content: '这篇日记曾经进入搜索和问答调试记录。',
      );
      await diaryRepository.saveEntry(entry);
      await memoryRepository.saveMemory(MemoryEntry(
        id: 'memory:trash-debug-source',
        sourceEntryId: entry.id,
        date: date,
        createdAt: date,
        summary: '这篇日记沉淀成一条长期记忆。',
        keywords: const ['调试'],
        emotion: '',
        people: const [],
        tags: const ['调试'],
      ));
      await promptRepository.saveTrace(AiPromptTrace(
        id: 'companion:last',
        scenario: 'question',
        createdAt: date,
        contextSummary: 'sources=1',
        systemPromptPreview: 'system',
        userPromptPreview: 'entry_summary:${entry.id}',
        systemPromptLength: 6,
        userPromptLength: 24,
        userPrompt:
            'source_id=entry_summary:${entry.id}\nsource_id=memory:trash-debug-source',
      ));
      await retrievalRepository.saveTrace(AiRetrievalTrace(
        entryId: 'search:last',
        generatedAt: date,
        scenario: 'search',
        items: [
          AiRetrievalTraceItem(
            sourceType: 'entry_summary',
            sourceId: entry.id,
            title: '搜索命中',
            summary: '引用了待删除日记',
            score: 8,
            reasons: const ['关键词重合'],
            matchedTokens: const ['搜索'],
          ),
        ],
      ));
      await retrievalRepository.saveTrace(AiRetrievalTrace(
        entryId: 'question:last',
        generatedAt: date,
        scenario: 'question',
        items: const [
          AiRetrievalTraceItem(
            sourceType: 'memory',
            sourceId: 'memory:trash-debug-source',
            title: '长期记忆命中',
            summary: '这条 trace 只记录 memory id，没有直接记录 entry id',
            score: 8,
            reasons: ['语义相似'],
            matchedTokens: ['调试'],
          ),
        ],
      ));

      await diaryRepository.moveToTrash(entry.id);

      expect(await promptRepository.getTrace('companion:last'), isNotNull);
      expect(await retrievalRepository.getTrace('search:last'), isNotNull);
      expect(await retrievalRepository.getTrace('question:last'), isNotNull);

      await diaryRepository.permanentlyDeleteFromTrash(entry.id);

      expect(await promptRepository.getTrace('companion:last'), isNull);
      expect(await retrievalRepository.getTrace('search:last'), isNull);
      expect(await retrievalRepository.getTrace('question:last'), isNull);
    });

    test('trash keeps profile preferences until permanent delete', () async {
      SharedPreferences.setMockInitialValues({});
      const diaryRepository = DiaryRepository();
      const insightRepository = InsightRepository();
      const preferenceRepository = AiProfilePreferenceRepository();
      const projectionService = ProfileProjectionService();
      final date = DateTime(2026, 7, 3);
      final deletedEntry = _entry(
        id: 'trash-profile-only',
        date: date,
        content: '这篇日记只支撑一条临时画像和一段关系。',
      );
      final sharedEntry = _entry(
        id: 'trash-profile-shared',
        date: date.add(const Duration(days: 1)),
        content: '这篇日记仍然支撑散步恢复状态的画像。',
      );
      await diaryRepository.saveEntry(deletedEntry);
      await diaryRepository.saveEntry(sharedEntry);
      await insightRepository.saveInsight(_insight(
        entryId: deletedEntry.id,
        date: deletedEntry.date,
        profileCandidate: const ProfileUpdateCandidate(
          field: 'preference',
          value: '可能喜欢夜间写作',
          confidence: 0.62,
        ),
        relationshipUpdate: const RelationshipUpdateCandidate(
          personName: '小林',
          relationship: '同事',
          summary: '讨论产品方案',
          confidence: 0.66,
        ),
      ));
      await insightRepository.saveInsight(_insight(
        entryId: sharedEntry.id,
        date: sharedEntry.date,
        profileCandidate: const ProfileUpdateCandidate(
          field: 'self_regulation',
          value: '散步可能帮助恢复状态',
          confidence: 0.64,
        ),
      ));
      final projection = projectionService.build(
        await insightRepository.listInsights(),
      );
      final unsupportedFact = projection.profileFacts
          .firstWhere((fact) => fact.field == 'preference');
      final supportedFact = projection.profileFacts
          .firstWhere((fact) => fact.field == 'self_regulation');
      await preferenceRepository.setHidden(
        targetType: AiProfilePreferenceTargetType.profileFact,
        targetId: unsupportedFact.id,
        hidden: true,
      );
      await preferenceRepository.setConfirmed(
        targetType: AiProfilePreferenceTargetType.profileFact,
        targetId: supportedFact.id,
        confirmed: true,
      );
      await preferenceRepository.setHidden(
        targetType: AiProfilePreferenceTargetType.relationship,
        targetId: '小林',
        hidden: true,
      );

      await diaryRepository.moveToTrash(deletedEntry.id);

      expect(
        await preferenceRepository.getPreference(
          targetType: AiProfilePreferenceTargetType.profileFact,
          targetId: unsupportedFact.id,
        ),
        isNotNull,
      );
      expect(
        await preferenceRepository.getPreference(
          targetType: AiProfilePreferenceTargetType.relationship,
          targetId: '小林',
        ),
        isNotNull,
      );

      await diaryRepository.permanentlyDeleteFromTrash(deletedEntry.id);

      expect(
        await preferenceRepository.getPreference(
          targetType: AiProfilePreferenceTargetType.profileFact,
          targetId: unsupportedFact.id,
        ),
        isNull,
      );
      expect(
        await preferenceRepository.getPreference(
          targetType: AiProfilePreferenceTargetType.relationship,
          targetId: '小林',
        ),
        isNull,
      );
      expect(
        await preferenceRepository.getPreference(
          targetType: AiProfilePreferenceTargetType.profileFact,
          targetId: supportedFact.id,
        ),
        isNotNull,
      );
    });
  });

  group('MemoryRepository lifecycle', () {
    test('merge recalls both sources and undo or an edit restores individuals',
        () async {
      SharedPreferences.setMockInitialValues(_localAiConfig);
      const diaries = DiaryRepository();
      const repository = MemoryRepository();
      final a = _entry(id: 'merge-diary-a', content: '在家散步后，我更放松。');
      final b = _entry(id: 'merge-diary-b', content: '下班散步，我能停下来。');
      await diaries.saveImportedEntries([a, b]);
      MemoryEntry memory(DiaryEntry entry) => MemoryEntry(
            id: 'memory-${entry.id}',
            sourceEntryId: entry.id,
            date: entry.date,
            createdAt: entry.updatedAt,
            summary: entry.content,
            keywords: const ['散步'],
            emotion: '',
            people: const [],
            tags: const [],
          );
      final first = memory(a);
      final second = memory(b);
      await repository.saveMemory(first);
      await repository.saveMemory(second);

      expect(await repository.mergeMemories(first, second), isTrue);
      expect(await repository.mergeMemories(second, first), isFalse);
      await repository.markImportant(second.id, important: true);
      final projected = (await repository.listUsableMemories()).single;
      expect(projected.allSourceEntryIds, unorderedEquals([a.id, b.id]));
      expect(projected.summary, contains(b.content));
      expect(projected.userImportant, isTrue);
      final recalled = await repository.findRelated(
          entry: _entry(id: 'merge-query', content: '下班散步'));
      expect(recalled.single.summary, contains(a.content));
      final originals = await repository.listMemories();
      expect(originals.map((item) => item.summary),
          unorderedEquals([a.content, b.content]));

      await repository.undoMemoryMerge(first.id);
      expect(await repository.listUsableMemories(), hasLength(2));
      expect(await repository.mergeMemories(first, second), isTrue);
      await diaries.saveEntry(DiaryEntry.fromJson({
        ...a.toJson(),
        'content': '原文已补充。',
        'updatedAt':
            a.updatedAt.add(const Duration(minutes: 1)).toIso8601String(),
      }));
      expect(await repository.listUsableMemories(), hasLength(2));
    });

    test('only memory supported by the edited source needs review', () async {
      SharedPreferences.setMockInitialValues({});
      const diaries = DiaryRepository();
      const repository = MemoryRepository();
      final original = _entry(id: 'review-source', content: '第一次记录');
      final unchanged = _entry(id: 'unchanged-source', content: '另一条记录');
      await diaries.saveImportedEntries([original, unchanged]);
      for (final entry in [original, unchanged]) {
        await repository.saveMemory(MemoryEntry(
          id: entry.id,
          sourceEntryId: entry.id,
          date: entry.date,
          createdAt: entry.updatedAt,
          summary: entry.content,
          keywords: const [],
          emotion: '',
          people: const [],
          tags: const [],
          sourceVersions: {entry.id: entry.updatedAt},
        ));
      }
      await diaries.saveEntry(DiaryEntry.fromJson({
        ...original.toJson(),
        'content': '修正后的记录',
        'updatedAt': original.updatedAt
            .add(const Duration(minutes: 1))
            .toIso8601String(),
      }));

      final statuses =
          await repository.sourceStatuses(await repository.listMemories());
      expect(statuses[original.id], MemorySourceStatus.needsReview);
      expect(statuses[unchanged.id], MemorySourceStatus.current);
      expect((await repository.listUsableMemories()).map((item) => item.id),
          [unchanged.id]);
      await diaries.moveToTrash(unchanged.id);
      expect(await repository.listUsableMemories(), isEmpty);
      await diaries.restoreFromTrash(unchanged.id);
      expect((await repository.listUsableMemories()).single.id, unchanged.id);
    });

    test('ignores invalid memory storage values and repairs index', () async {
      final date = DateTime(2026, 7, 3);
      final valid = MemoryEntry(
        id: 'valid-memory',
        sourceEntryId: 'entry',
        date: date,
        createdAt: date,
        summary: '散步后状态恢复。',
        keywords: const ['散步'],
        emotion: '放松',
        people: const [],
        tags: const ['运动'],
      );
      SharedPreferences.setMockInitialValues({
        'memory.entries.index': <Object?>[
          'valid-memory',
          'broken',
          12,
          'array',
          'list',
        ],
        'memory.entries.valid-memory': jsonEncode(valid.toJson()),
        'memory.entries.broken': '{broken',
        'memory.entries.array': '[]',
        'memory.entries.list': <String>['bad'],
      });
      const repository = MemoryRepository();

      final memories = await repository.listMemories();
      final prefs = await SharedPreferences.getInstance();

      expect(memories.map((item) => item.id), ['valid-memory']);
      expect(await repository.countMemories(), 1);
      expect(prefs.getStringList('memory.entries.index'), ['valid-memory']);
      expect(prefs.get('memory.entries.broken'), isNull);
      expect(prefs.get('memory.entries.array'), isNull);
      expect(prefs.get('memory.entries.list'), ['bad']);
    });

    test('save recovers when memory index has a wrong type', () async {
      SharedPreferences.setMockInitialValues({
        'memory.entries.index': 'legacy-bad-index',
      });
      const repository = MemoryRepository();
      final date = DateTime(2026, 7, 3);

      await repository.saveMemory(MemoryEntry(
        id: 'saved-memory',
        sourceEntryId: 'entry',
        date: date,
        createdAt: date,
        summary: '散步以后状态恢复。',
        keywords: const ['散步'],
        emotion: '放松',
        people: const [],
        tags: const ['运动'],
      ));
      final prefs = await SharedPreferences.getInstance();

      expect(prefs.getStringList('memory.entries.index'), ['saved-memory']);
      expect((await repository.listMemories()).single.id, 'saved-memory');
    });

    test('saves memory embeddings and keeps them stable on reference updates',
        () async {
      SharedPreferences.setMockInitialValues({});
      const repository = MemoryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      final oldDate = DateTime(2026, 6, 1);
      await repository.saveMemory(MemoryEntry(
        id: 'memory-with-embedding',
        sourceEntryId: 'old-entry',
        date: oldDate,
        createdAt: oldDate,
        summary: '散步以后焦虑下降，状态恢复。',
        keywords: const ['散步', '焦虑'],
        emotion: '放松',
        people: const [],
        tags: const ['运动'],
      ));
      final before = await embeddingRepository.getBySource(
        sourceType: AiEmbeddingSourceType.memory,
        sourceId: 'memory-with-embedding',
      );

      await repository.findRelatedWithReasons(
        entry: _entry(
          id: 'today-memory-query',
          date: DateTime(2026, 7, 3),
          content: '今天散步以后焦虑小了很多。',
        ),
      );
      final after = await embeddingRepository.getBySource(
        sourceType: AiEmbeddingSourceType.memory,
        sourceId: 'memory-with-embedding',
      );

      expect(before, isNotNull);
      expect(before?.sourceType, AiEmbeddingSourceType.memory);
      expect(after?.textHash, before?.textHash);
      expect(after?.generatedAt, before?.generatedAt);
    });

    test('retrieval results expose memory rerank signals', () async {
      SharedPreferences.setMockInitialValues({});
      const repository = MemoryRepository();
      final memoryDate = DateTime(2026, 7, 1);
      await repository.saveMemory(MemoryEntry(
        id: 'memory-rerank-signals',
        sourceEntryId: 'memory-source',
        date: memoryDate,
        createdAt: memoryDate,
        summary: '和妈妈散步以后焦虑下降，状态恢复。',
        keywords: const ['散步', '焦虑', '恢复'],
        emotion: '放松',
        people: const ['妈妈'],
        tags: const ['情绪调节'],
        importance: 0.82,
        confidence: 0.76,
        referenceCount: 2,
      ));

      final results = await repository.findRelatedWithReasons(
        entry: _entry(
          id: 'memory-rerank-entry',
          date: DateTime(2026, 7, 3),
          content: '今天和妈妈散步后，焦虑下降了。',
        ),
      );
      final result = results.single;

      expect(result.rerankSignals['keyword'], greaterThan(0));
      expect(result.rerankSignals['time'], 2);
      expect(result.rerankSignals['people'], 2);
      expect(result.rerankSignals['semantic'], isNotNull);
      expect(result.rerankSignals['lifecycle'], greaterThan(0));
      expect(result.rerankSignals, isNot(contains('reference')));
    });

    test('memory retrieval falls back when embeddings are unavailable',
        () async {
      SharedPreferences.setMockInitialValues({});
      const repository = MemoryRepository(
        embeddingService: _ThrowingEmbeddingService(),
      );
      final memoryDate = DateTime(2026, 7, 1);
      await repository.saveMemory(MemoryEntry(
        id: 'memory-keyword-fallback',
        sourceEntryId: 'memory-keyword-source',
        date: memoryDate,
        createdAt: memoryDate,
        summary: '散步以后焦虑下降，状态恢复。',
        keywords: const ['散步', '焦虑', '恢复'],
        emotion: '放松',
        people: const [],
        tags: const ['情绪调节'],
        importance: 0.82,
        confidence: 0.76,
      ));

      final results = await repository.findRelatedWithReasons(
        entry: _entry(
          id: 'memory-keyword-query',
          date: DateTime(2026, 7, 3),
          content: '今天散步后焦虑下降了。',
        ),
      );
      final result = results.single;

      expect(result.memory.id, 'memory-keyword-fallback');
      expect(result.reasons.join(' '), contains('关键词重合'));
      expect(result.reasons.join(' '), isNot(contains('语义相似')));
      expect(result.rerankSignals.keys, contains('keyword'));
      expect(result.rerankSignals.keys, isNot(contains('semantic')));
    });

    test('feedback adjusts memory lifecycle', () async {
      SharedPreferences.setMockInitialValues({});
      const repository = MemoryRepository();
      final date = DateTime(2026, 7, 3);
      await repository.saveMemory(MemoryEntry(
        id: 'feedback-memory',
        sourceEntryId: 'entry-feedback',
        date: date,
        createdAt: date,
        summary: '这条洞察可能不准确。',
        keywords: const ['洞察'],
        emotion: '',
        people: const [],
        tags: const [],
        importance: 0.4,
        confidence: 0.3,
      ));

      await repository.applyFeedback(
        sourceEntryId: 'entry-feedback',
        value: AiFeedbackValue.inaccurate,
      );
      final lowered = (await repository.listMemories()).single;
      await repository.applyFeedback(
        sourceEntryId: 'entry-feedback',
        value: AiFeedbackValue.helpful,
      );
      final restored = (await repository.listMemories()).single;

      expect(lowered.confidence, lessThan(0.3));
      expect(lowered.importance, lessThan(0.4));
      expect(lowered.archived, isTrue);
      expect(restored.confidence, greaterThan(lowered.confidence));
      expect(restored.archived, isFalse);
    });

    test('contradictions retain versioned evidence without rewriting a memory',
        () async {
      SharedPreferences.setMockInitialValues({});
      const repository = MemoryRepository();
      final date = DateTime(2026, 7, 3);
      await repository.saveMemory(MemoryEntry(
        id: 'contradicted-memory',
        sourceEntryId: 'old-entry',
        date: date,
        createdAt: date,
        summary: '用户一直不喜欢社交。',
        keywords: const ['社交'],
        emotion: '压力',
        people: const [],
        tags: const ['关系'],
        importance: 0.7,
        confidence: 0.7,
      ));

      await repository.applyContradictions(
        source: _entry(id: 'conflicting-diary'),
        contradictions: const [
          InsightContradiction(
            oldMemoryId: 'memory:contradicted-memory',
            newEvidence: '今天和朋友聚会后感觉放松。',
            interpretation: '旧记忆需要增加条件。',
            confidence: 0.8,
          ),
        ],
      );
      final memory = (await repository.listMemories()).single;

      expect(memory.id, 'contradicted-memory');
      expect(memory.confidence, 0.7);
      expect(memory.importance, 0.7);
      expect(memory.conflictSources.keys, ['conflicting-diary']);
      expect(memory.conflictSources.values.single.memoryVersion, date);
      expect(memory.archived, isFalse);
    });

    test('generated memory updates content without resetting lifecycle',
        () async {
      SharedPreferences.setMockInitialValues({});
      const repository = MemoryRepository();
      final originalDate = DateTime(2026, 7, 1);
      await repository.saveMemory(MemoryEntry(
        id: 'generated-lifecycle-memory',
        sourceEntryId: 'old-entry',
        date: originalDate,
        createdAt: originalDate,
        summary: '旧摘要。',
        keywords: const ['旧'],
        emotion: '平静',
        people: const [],
        tags: const ['旧标签'],
        importance: 0.31,
        confidence: 0.27,
        referenceCount: 4,
        decay: 0.42,
        archived: true,
      ));

      await repository.saveGeneratedMemory(MemoryEntry(
        id: 'generated-lifecycle-memory',
        sourceEntryId: 'new-entry',
        date: DateTime(2026, 7, 3),
        createdAt: DateTime(2026, 7, 3),
        summary: '新的 AI 摘要。',
        keywords: const ['新'],
        emotion: '轻松',
        people: const ['妈妈'],
        tags: const ['新标签'],
        evidenceEntryIds: const ['new-entry'],
        importance: 0.64,
        confidence: 0.58,
      ));
      final memory = (await repository.listMemories()).single;

      expect(memory.summary, '新的 AI 摘要。');
      expect(memory.keywords, ['新']);
      expect(memory.emotion, '轻松');
      expect(memory.people, ['妈妈']);
      expect(memory.tags, ['新标签']);
      expect(memory.createdAt, originalDate);
      expect(memory.importance, 0.31);
      expect(memory.confidence, 0.27);
      expect(memory.referenceCount, 4);
      expect(memory.decay, 0.42);
      expect(memory.archived, isTrue);
      expect(memory.allSourceEntryIds, containsAll(['old-entry', 'new-entry']));
    });

    test('corrects memory summary and refreshes embedding', () async {
      SharedPreferences.setMockInitialValues({});
      const repository = MemoryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      final date = DateTime(2026, 7, 3);
      await repository.saveMemory(MemoryEntry(
        id: 'correct-memory',
        sourceEntryId: 'entry',
        date: date,
        createdAt: date,
        summary: '散步一定能解决所有压力。',
        keywords: const ['散步'],
        emotion: '',
        people: const [],
        tags: const ['运动'],
        confidence: 0.4,
        archived: true,
      ));
      final before = await embeddingRepository.getBySource(
        sourceType: AiEmbeddingSourceType.memory,
        sourceId: 'correct-memory',
      );

      await repository.correctSummary(
        id: 'correct-memory',
        summary: '散步有时能帮助缓解压力。',
      );
      final memory = (await repository.listMemories()).single;
      final after = await embeddingRepository.getBySource(
        sourceType: AiEmbeddingSourceType.memory,
        sourceId: 'correct-memory',
      );

      expect(memory.summary, '散步有时能帮助缓解压力。');
      expect(memory.confidence, greaterThan(0.4));
      expect(memory.archived, isFalse);
      expect(after?.textHash, isNot(before?.textHash));
    });

    test('skips archived memories and increments references', () async {
      SharedPreferences.setMockInitialValues({});
      const repository = MemoryRepository();
      final oldDate = DateTime(2026, 6, 1);
      await repository.saveMemory(MemoryEntry(
        id: 'active-memory',
        sourceEntryId: 'old-entry',
        date: oldDate,
        createdAt: oldDate,
        summary: '跑步以后压力下降，状态恢复。',
        keywords: const ['跑步', '压力'],
        emotion: '放松',
        people: const [],
        tags: const ['运动'],
        importance: 0.9,
        confidence: 0.8,
      ));
      await repository.saveMemory(MemoryEntry(
        id: 'archived-memory',
        sourceEntryId: 'older-entry',
        date: oldDate,
        createdAt: oldDate,
        summary: '跑步以后压力下降。',
        keywords: const ['跑步'],
        emotion: '放松',
        people: const [],
        tags: const ['运动'],
        archived: true,
      ));

      final results = await repository.findRelatedWithReasons(
        entry: _entry(
          id: 'today-entry',
          date: DateTime(2026, 7, 3),
          content: '今天跑步以后压力小了很多。',
        ),
      );
      final memories = await repository.listMemories();
      final active =
          memories.firstWhere((memory) => memory.id == 'active-memory');

      expect(results.map((result) => result.memory.id), ['active-memory']);
      expect(active.referenceCount, 1);
      expect(active.lastReferencedAt.isAfter(oldDate), isTrue);
    });

    test('removes deleted entry evidence without deleting shared memories',
        () async {
      SharedPreferences.setMockInitialValues({});
      const repository = MemoryRepository();
      const embeddingRepository = AiEmbeddingRepository();
      final date = DateTime(2026, 7, 3);
      await repository.saveMemory(MemoryEntry(
        id: 'shared-memory',
        sourceEntryId: 'first-entry',
        date: date,
        createdAt: date,
        summary: '多次记录显示散步帮助恢复状态。',
        keywords: const ['散步', '恢复'],
        emotion: '放松',
        people: const [],
        tags: const ['运动'],
        evidenceEntryIds: const ['first-entry', 'second-entry'],
        confidence: 0.72,
      ));
      await repository.saveMemory(MemoryEntry(
        id: 'single-memory',
        sourceEntryId: 'first-entry',
        date: date,
        createdAt: date,
        summary: '只来自一篇日记的记忆。',
        keywords: const ['单次'],
        emotion: '',
        people: const [],
        tags: const [],
        evidenceEntryIds: const ['first-entry'],
      ));

      await repository.deleteForSourceEntry('first-entry');
      final memories = await repository.listMemories();
      final shared =
          memories.firstWhere((memory) => memory.id == 'shared-memory');
      final embedding = await embeddingRepository.getBySource(
        sourceType: AiEmbeddingSourceType.memory,
        sourceId: 'shared-memory',
      );

      expect(memories.map((memory) => memory.id), ['shared-memory']);
      expect(shared.sourceEntryId, 'second-entry');
      expect(shared.evidenceEntryIds, ['second-entry']);
      expect(shared.confidence, lessThan(0.72));
      expect(embedding?.entryId, 'second-entry');
      expect(await embeddingRepository.listForEntry('first-entry'), isEmpty);
      expect(
        (await embeddingRepository.listForEntry('second-entry'))
            .map((item) => item.id),
        ['memory:shared-memory'],
      );
    });

    test('reads lifecycle defaults from legacy memory json', () {
      final date = DateTime(2026, 7, 3);
      final memory = MemoryEntry.fromJson({
        'id': 'legacy',
        'sourceEntryId': 'entry',
        'date': date.toIso8601String(),
        'createdAt': date.toIso8601String(),
        'summary': '旧记忆',
      });

      expect(memory.importance, 0.56);
      expect(memory.confidence, 0.58);
      expect(memory.referenceCount, 0);
      expect(memory.archived, isFalse);
      expect(memory.evidenceEntryIds, ['entry']);
    });

    test('reads malformed memory fields with safe defaults', () {
      final memory = MemoryEntry.fromJson({
        'id': 42,
        'sourceEntryId': 43,
        'date': <String>['bad'],
        'createdAt': <String>['bad'],
        'updatedAt': null,
        'lastReferencedAt': null,
        'summary': 99,
        'keywords': ['散步', 7, null],
        'emotion': true,
        'people': 'bad',
        'tags': ['恢复', 3],
        'evidenceEntryIds': 'bad',
        'importance': '0.71',
        'confidence': '0.62',
        'referenceCount': '4',
        'decay': '0.2',
        'archived': 'true',
      });

      expect(memory.id, '42');
      expect(memory.sourceEntryId, '43');
      expect(memory.summary, '99');
      expect(memory.keywords, ['散步', '7']);
      expect(memory.emotion, 'true');
      expect(memory.people, isEmpty);
      expect(memory.tags, ['恢复', '3']);
      expect(memory.evidenceEntryIds, ['43']);
      expect(memory.importance, 0.71);
      expect(memory.confidence, 0.62);
      expect(memory.referenceCount, 4);
      expect(memory.decay, 0.2);
      expect(memory.archived, isTrue);
    });
  });
}

DiaryEntry _entry({
  String id = 'entry-1',
  DateTime? date,
  String content = '今天写日记。',
  String location = '未选择地点',
}) {
  final valueDate = date ?? DateTime(2026, 7, 3, 20);
  return DiaryEntry(
    id: id,
    date: valueDate,
    createdAt: valueDate,
    content: content,
    location: location,
    weather: '晴',
    temperature: '26',
    updatedAt: valueDate,
  );
}

EntrySummary _summaryForTest({
  required DiaryEntry entry,
  required String brief,
  required double importance,
  List<String> topics = const [],
  List<String> people = const [],
  String emotion = '',
}) {
  return EntrySummary(
    entryId: entry.id,
    date: entry.date,
    entryUpdatedAt: entry.updatedAt,
    generatedAt: entry.updatedAt,
    title: entry.title ?? brief,
    brief: brief,
    keyPoints: [brief],
    topics: topics,
    people: people,
    places: const [],
    emotion: emotion,
    importance: importance,
    importantQuotes: const [],
    generator: 'test',
  );
}

PeriodSummary _periodSummaryForTest({
  required String id,
  required PeriodSummaryType type,
  required DateTime start,
  required String brief,
  List<String> growthHighlights = const [],
  List<String> notableChanges = const [],
}) {
  final end = type == PeriodSummaryType.month
      ? DateTime(start.year, start.month + 1, 0, 23, 59, 59)
      : DateTime(start.year, 12, 31, 23, 59, 59);
  return PeriodSummary(
    id: id,
    type: type,
    startDate: start,
    endDate: end,
    generatedAt: end,
    entryCount: 3,
    brief: brief,
    themes: const ['恢复'],
    emotions: const ['平稳'],
    representativeEntryIds: const [],
    generator: type == PeriodSummaryType.month
        ? 'ai-month-summary-v1'
        : 'ai-year-summary-v1',
    growthHighlights: growthHighlights,
    notableChanges: notableChanges,
  );
}

String _entryEmbeddingTextForTest(DiaryEntry entry, EntrySummary summary) {
  return '${summary.brief}\n${entry.bodyPreview}';
}

String _summaryEmbeddingTextForTest(EntrySummary summary) {
  return [
    summary.title,
    summary.brief,
    ...summary.keyPoints,
    ...summary.topics,
    ...summary.people,
    ...summary.places,
    summary.emotion,
    ...summary.importantQuotes,
  ].join('\n');
}

String _segmentEmbeddingTextForTest(DiarySegment segment) {
  return '${segment.summary}\n${segment.text}';
}

Future<void> _saveTestEmbedding({
  required AiEmbeddingRepository repository,
  required EmbeddingService service,
  required String entryId,
  required AiEmbeddingSourceType sourceType,
  required String sourceId,
  required String text,
  required DateTime generatedAt,
}) async {
  final result = service.embed(text);
  await repository.saveEmbedding(AiEmbedding(
    id: '${sourceType.name}:$sourceId',
    sourceType: sourceType,
    sourceId: sourceId,
    entryId: entryId,
    modelId: result.modelId,
    modelVersion: result.modelVersion,
    dimensions: result.dimensions,
    vector: result.vector,
    generatedAt: generatedAt,
    textHash: result.textHash,
  ));
}

DiaryInsight _insight({
  required String entryId,
  required DateTime date,
  String personName = '',
  ProfileUpdateCandidate? profileCandidate,
  RelationshipUpdateCandidate? relationshipUpdate,
  List<InsightContradiction> contradictions = const [],
}) {
  final relationshipUpdates = <RelationshipUpdateCandidate>[];
  if (relationshipUpdate != null) {
    relationshipUpdates.add(relationshipUpdate);
  } else if (personName.isNotEmpty) {
    relationshipUpdates.add(RelationshipUpdateCandidate(
      personName: personName,
      summary: '一次互动',
      confidence: 0.55,
    ));
  }
  return DiaryInsight(
    entryId: entryId,
    entryDate: date,
    generatedAt: date,
    reflection: '洞察',
    relatedMemories: const [],
    emotion: '平静',
    keywords: const [],
    people: personName.isEmpty ? const [] : [personName],
    stoneTitle: '',
    stoneDescription: '',
    memorySummary: '',
    memoryTags: const [],
    profileUpdateCandidates:
        profileCandidate == null ? const [] : [profileCandidate],
    relationshipUpdates: relationshipUpdates,
    contradictions: contradictions,
  );
}

class _FakeDiaryAnalysisService extends DiaryAnalysisService {
  const _FakeDiaryAnalysisService();

  @override
  Future<DiaryInsight> analyzeEntry(DiaryEntry entry,
      {int? retryGeneration,
      bool Function()? isCancelled,
      void Function(String)? onProgress,
      Future<bool> Function()? canPublish}) async {
    final insight = DiaryInsight(
      entryId: entry.id,
      entryDate: entry.date,
      generatedAt: DateTime(2026, 7, 3),
      reflection: '本地测试洞察',
      relatedMemories: const [],
      emotion: '平静',
      keywords: const [],
      people: const [],
      stoneTitle: '',
      stoneDescription: '',
      memorySummary: '',
      memoryTags: const [],
      facts: const [
        InsightClaim(text: '今天记录了一个测试事实。'),
      ],
      signals: const [
        InsightClaim(text: '测试信号。'),
      ],
      hypotheses: const [
        InsightClaim(text: '测试推测。', confidence: 0.6),
      ],
      suggestions: const [
        InsightClaim(text: '测试建议。'),
      ],
      profileUpdateCandidates: const [
        ProfileUpdateCandidate(
          field: 'test_field',
          value: '测试画像候选',
          confidence: 0.5,
        ),
      ],
    );
    await const InsightRepository().saveInsight(insight);
    return insight;
  }
}

class _BalanceOnceDiaryAnalysis extends _FakeDiaryAnalysisService {
  final calls = <String>[];
  final pausedCounts = <int>[];

  @override
  Future<DiaryInsight> analyzeEntry(DiaryEntry entry,
      {int? retryGeneration,
      bool Function()? isCancelled,
      void Function(String)? onProgress,
      Future<bool> Function()? canPublish}) async {
    calls.add(entry.id);
    pausedCounts.add(AiAnalysisQueueRunner.pausedWorkers);
    if (calls.length == 1) {
      throw const AiClientException('中转服务余额不足', retryable: false);
    }
    return super.analyzeEntry(entry,
        retryGeneration: retryGeneration,
        isCancelled: isCancelled,
        canPublish: canPublish);
  }
}

class _ThrowingDiaryAnalysisService extends DiaryAnalysisService {
  const _ThrowingDiaryAnalysisService();

  @override
  Future<DiaryInsight> analyzeEntry(DiaryEntry entry,
      {int? retryGeneration,
      bool Function()? isCancelled,
      void Function(String)? onProgress,
      Future<bool> Function()? canPublish}) async {
    throw StateError('simulated insight failure');
  }
}

class _HangingDiaryAnalysisService extends DiaryAnalysisService {
  const _HangingDiaryAnalysisService();

  @override
  Future<DiaryInsight> analyzeEntry(DiaryEntry entry,
          {int? retryGeneration,
          bool Function()? isCancelled,
          void Function(String)? onProgress,
          Future<bool> Function()? canPublish}) =>
      Completer<DiaryInsight>().future;
}

class _ConcurrentDiaryAnalysisService extends _FakeDiaryAnalysisService {
  _ConcurrentDiaryAnalysisService(this.expected);

  final int expected;
  final allStarted = Completer<void>();
  final release = Completer<void>();
  var started = 0;
  final entryIds = <String>[];

  @override
  Future<DiaryInsight> analyzeEntry(DiaryEntry entry,
      {int? retryGeneration,
      bool Function()? isCancelled,
      void Function(String)? onProgress,
      Future<bool> Function()? canPublish}) async {
    entryIds.add(entry.id);
    if (++started == expected) allStarted.complete();
    await release.future;
    return super.analyzeEntry(entry);
  }
}

class _FailOnceDiaryAnalysisService extends _FakeDiaryAnalysisService {
  final generations = <int?>[];
  final retried = Completer<void>();

  @override
  Future<DiaryInsight> analyzeEntry(DiaryEntry entry,
      {int? retryGeneration,
      bool Function()? isCancelled,
      void Function(String)? onProgress,
      Future<bool> Function()? canPublish}) async {
    generations.add(retryGeneration);
    if (generations.length == 1) {
      throw const AiClientException('AI 请求失败：429',
          retryAfter: Duration(milliseconds: 350));
    }
    final result = await super.analyzeEntry(entry);
    retried.complete();
    return result;
  }
}

class _RetryableAiErrorAnalysisService extends DiaryAnalysisService {
  const _RetryableAiErrorAnalysisService();

  @override
  Future<DiaryInsight> analyzeEntry(DiaryEntry entry,
      {int? retryGeneration,
      bool Function()? isCancelled,
      void Function(String)? onProgress,
      Future<bool> Function()? canPublish}) async {
    throw const AiClientException('AI 请求失败：500', retryAfter: Duration.zero);
  }
}

class _ThrowingEmbeddingService extends EmbeddingService {
  const _ThrowingEmbeddingService();

  @override
  AiEmbeddingResult embed(String text) {
    throw StateError('simulated embedding failure');
  }
}

class _RateLimitedEmbeddingService extends EmbeddingService {
  final calls = <String>[];
  final retried = Completer<void>();

  @override
  Future<AiEmbeddingResult> embedForAi(String text) async {
    calls.add(text);
    if (calls.length == 2) {
      throw const AiClientException('向量请求失败：HTTP 429',
          retryAfter: Duration(milliseconds: 150));
    }
    if (calls.length == 3) retried.complete();
    return embed(text);
  }
}

class _CountingEmbeddingService extends EmbeddingService {
  int calls = 0;

  @override
  Future<AiEmbeddingResult> embedForAi(String text) async {
    calls++;
    return embed(text);
  }
}

class _FixedEmbeddingService extends EmbeddingService {
  const _FixedEmbeddingService();

  static const List<double> _vector = [0.45, -0.21, 0.63, 0.17];

  @override
  AiEmbeddingResult embed(String text) {
    final normalized = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return AiEmbeddingResult(
      modelId: EmbeddingService.modelId,
      modelVersion: EmbeddingService.modelVersion,
      dimensions: _vector.length,
      vector: List<double>.from(_vector),
      textHash: 'fixed:${normalized.length}',
    );
  }
}

class _ThrowingSummaryService extends EntrySummaryService {
  const _ThrowingSummaryService();

  @override
  List<DiarySegment> buildSegments(DiaryEntry entry) {
    throw StateError('simulated segment failure');
  }

  @override
  EntrySummary buildSummary(DiaryEntry entry, List<DiarySegment> segments) {
    throw StateError('simulated summary failure');
  }
}

class _CapturingAiClientService extends AiClientService {
  String? lastSystemPrompt;
  String? lastUserPrompt;

  @override
  Future<String> completeJson({
    required String systemPrompt,
    required String userPrompt,
    required int maxTokens,
    String? idempotencyKey,
    bool retryTransientFailures = true,
    bool requireJsonResponse = true,
  }) async {
    lastSystemPrompt = systemPrompt;
    lastUserPrompt = userPrompt;
    return jsonEncode({
      'reflection': '散步后状态更轻松。',
      'related_memories': [
        {
          'title': '散步记忆',
          'reason': '同样提到散步后放松',
          'entry_id': 'memory:memory-walk-source',
        },
        {
          'title': '最近散步',
          'reason': '最近日记摘要也提到恢复',
          'entry_id': 'entry_summary:recent-source-entry',
        },
        {
          'title': '不存在的历史',
          'reason': '模型误填来源',
          'entry_id': 'hallucinated-entry',
        }
      ],
      'facts': [
        {
          'text': '今天记录了散步后状态变轻松。',
          'evidence': [
            {'type': 'current_entry', 'id': 'feedback-prompt-entry'},
            {
              'type': 'entry_summary',
              'id': 'entry_summary:recent-source-entry'
            },
            {'type': 'entry_summary', 'id': 'hallucinated-entry'}
          ],
        }
      ],
      'signals': [],
      'hypotheses': [
        {
          'text': '散步可能帮助恢复状态。',
          'confidence': 0.62,
          'evidence': [
            {'type': 'memory', 'id': 'memory-walk-source'},
            {'type': 'memory', 'id': 'hallucinated-memory'}
          ],
        }
      ],
      'suggestions': [
        {
          'text': '明天晚饭后散步 10 分钟。',
          'evidence': [
            {'type': 'stone', 'id': 'stone-walk-source'},
            {'type': 'stone', 'id': 'hallucinated-stone'}
          ],
        }
      ],
      'emotion': '轻松',
      'keywords': ['散步'],
      'people': [],
      'stone_suggestion': {
        'title': '散步 10 分钟',
        'description': '晚饭后出门走一小圈。',
      },
      'memory_update': {
        'summary': '散步后状态更轻松。',
        'tags': ['散步'],
      },
      'profile_update_candidates': [],
      'relationship_updates': [],
      'contradictions': [
        {
          'old_memory_id': 'memory-walk-source',
          'new_evidence': '今天写到散步后状态轻松。',
          'interpretation': '旧记忆需要避免把轻松误判为焦虑。',
          'confidence': 0.7,
          'evidence': [
            {'type': 'current_entry', 'id': 'feedback-prompt-entry'}
          ],
        }
      ],
    });
  }
}

class _BadSelectionClient extends AiClientService {
  final requests = <({String model, String input, String system})>[];
  static const raw = '{"picks":[{"quote":"我关了火。","ids":["1"]}]}';
  int calls = 0;
  @override
  Future<AiClientConfig> loadConfig() async => const AiClientConfig(
      platform:'test', baseUrl:'https://example.invalid', apiKey:'test', model:'test');
  @override
  Future<String> completeJsonWithConfig({
    required AiClientConfig config, required String systemPrompt,
    required String userPrompt, required int maxTokens,
    String? idempotencyKey, bool retryTransientFailures=true,
    bool requireJsonResponse=true,
  }) async {
    calls++;
    requests.add((model:config.model, input:userPrompt, system:systemPrompt));
    return raw;
  }
}

class _MonthExperimentClient extends _PeriodSummaryAiClientService {
  bool brokenLinks = false;
  bool splitGroups = false;
  final inputs = <({String system, String data})>[];

  @override
  Future<AiClientConfig> loadConfig() async => const AiClientConfig(
      platform: 'test', baseUrl: '', apiKey: '', model: 'fixture');

  @override
  Future<String> completeJson({required String systemPrompt,
      required String userPrompt, required int maxTokens, String? idempotencyKey,
      bool retryTransientFailures = true, bool requireJsonResponse = true}) {
    if (splitGroups && systemPrompt.startsWith('拾年整篇构思')) {
      final rows = jsonDecode(userPrompt)['material'] as List;
      return Future.value(jsonEncode({'arc': [
        for (final row in rows.take(2)) {
          'refs': row['refs'] ?? [row['ref']],
          'highlights':[{'ref':row['refs']?.first ?? row['ref'],
            'quote':(row['text'] as String).substring(0,2)}],
        },
      ]}));
    }
    if (systemPrompt.startsWith('拾年独立挂载')) {
      inputs.add((system: systemPrompt, data: userPrompt));
      if (brokenLinks) return Future.value('{}');
      final data = jsonDecode(userPrompt);
      expect(data['body'], '实验稿');
      final ref = data['originals'].last['ref'];
      return Future.value(jsonEncode({
        'body': '试图覆盖初稿',
        'links': [
          {'claim':'实验稿','ref':ref,'quote':'模型伪造的引用不会采用'},
          {'claim':'实验稿','ref':'bad','quote':'第一场演出'},
          {'claim':'','ref':ref},
          {'claim':'不存在','ref':ref,'quote':'第一场演出'},
        ],
        'unsupported':['实验稿','不存在'],
      }));
    }
    if (systemPrompt.startsWith('这是熟悉的人') || systemPrompt.startsWith('拾年月度回顾') || systemPrompt.startsWith('读完这个月') || systemPrompt.startsWith('读完这一个月')) {
      inputs.add((system: systemPrompt, data: userPrompt));
      if (systemPrompt.startsWith('读完这一个月')) {
        final selected = jsonDecode(userPrompt)['groups'].single['originals'] as List;
        return Future.value(jsonEncode({'ref':selected.last['ref'],'quote':'第一场演出','body':'回应稿'}));
      }
      if (inputs.length > 1) return Future.value('{"body":"实验稿"}');
      if (splitGroups) {
        final groups = jsonDecode(userPrompt)['groups'] as List;
        return Future.value(jsonEncode({'paragraphs': [
          {'text': '排练的那些日子。', 'refs': [for (final g in groups) g['originals'].first['ref']]},
        ]}));
      }
    }
    return super.completeJson(systemPrompt: systemPrompt, userPrompt: userPrompt,
        maxTokens: maxTokens);
  }
}

class _PeriodSummaryAiClientService extends AiClientService {
  void Function(Map)? onComparison;
  bool originalYear = false;
  _PeriodSummaryAiClientService({this.beforeReply, this.useAnnualSourceOptions = false, this.annualAuxiliaryObservation = false, this.annualResponse, this.useMonthQuoteSlots = false, this.extraMonthText = '', this.omitMonthlyVerdictQuestion = false, this.monthReview, this.yearEdits = const []});
  final List<Map<String,Object>> yearEdits;
  bool focused = false;
  bool splitRefs = false;
  bool noPlan = false;
  int focusWrites = 0;
  final steps = <String>[];
  String? lastYearEdit;
  int authorCalls=0;
  bool unavailableReview = false;
  bool invalidControl = false;

  final Future<void> Function()? beforeReply;
  final bool useAnnualSourceOptions;
  final bool useMonthQuoteSlots;
  final bool annualAuxiliaryObservation;
  final String? annualResponse;
  final String extraMonthText;
  final bool omitMonthlyVerdictQuestion;
  final Map<String, Object> Function(int)? monthReview;
  int requestCount = 0;
  String? lastSystemPrompt;
  String? lastUserPrompt;
  String? lastMonthReview;

  @override
  Future<String> completeJson({
    required String systemPrompt,
    required String userPrompt,
    required int maxTokens,
    String? idempotencyKey,
    bool retryTransientFailures = true,
    bool requireJsonResponse = true,
  }) async {
    if (originalYear && systemPrompt.startsWith('拾年分批选材')) {
      return jsonEncode({'picks':[
        for (final row in jsonDecode(userPrompt) as List)
          if (row['text'].contains('琴声')) {'id':row['id'],'why':'初筛的猜测'},
      ]});
    }
    if (originalYear && systemPrompt.startsWith('拾年整篇构思')) {
      expect(userPrompt, isNot(contains('初筛的猜测')));
      final rows = jsonDecode(userPrompt)['material'] as List;
      final ref = rows.singleWhere((row) => row['text'].contains('琴声'))['ref'];
      return jsonEncode({'arc':[{'refs':[ref],'purpose':'猜测想搬回去'}]});
    }
    if (originalYear && systemPrompt == PeriodEditor.annualPages) {
      final page = (jsonDecode(userPrompt)['pages'] as List).single;
      expect(userPrompt, isNot(contains('猜测')));
      expect(page['text'], '我很想搬走。搬走以后，最想念的是隔壁的琴声。');
      return jsonEncode({'paragraphs':[
        {'refs':[page['ref']], 'text':'想搬走的你，后来也会想起隔壁的琴声。'},
      ]});
    }
    if (focused) steps.add(systemPrompt.split('。').first);
    if (focused && systemPrompt.startsWith('拾年整篇构思')) {
      if (noPlan) return '{}';
      final rows = jsonDecode(userPrompt)['material'] as List;
      final scene = rows.firstWhere((row) => row['text'].contains('第 1 天'));
      final contract = rows.firstWhere((row) => row['text'].contains('合同'))['ref'];
      expect(systemPrompt, isNot(contains('"focus":')));
      expect(systemPrompt, isNot(contains('"purpose":')));
      return jsonEncode({'arc': [
        {'refs': [scene['refs'].first, contract],
          'highlights': [
            {'ref': contract, 'quote': '第一场演出'},
            {'ref': contract, 'quote': '构思中的误读'},
            {'ref': scene['refs'].first, 'quote': '第一场演出'},
          ]},
        {'refs': [contract], 'highlights': [
          {'ref': contract, 'quote': '签下了'},
          {'ref': contract, 'quote': '第一场演出'},
        ]},
      ]});
    }
    if (focused && systemPrompt.startsWith('拾年月度回顾')) {
      focusWrites++;
      expect(systemPrompt, isNot(contains('最想对本人说')));
      expect(systemPrompt, contains('不模拟聊天或写信'));
      expect(jsonDecode(userPrompt), isNot(contains('focus')));
      final input = jsonDecode(userPrompt);
      if (input['opening_refs'] case final List allowed) {
        expect(input['opening_scope'], contains('1 月 3 日'));
        final scenes = (input['groups'] as List).expand((g) => g['originals'] as List);
        expect(scenes.singleWhere((s) => s['ref'] == allowed.single)['text'], contains('第 3 天'));
        return jsonEncode({'paragraphs': [
          {'refs': allowed, 'text': '你记下了排练的第三天。'},
          {'refs': [for (final s in scenes) if (!allowed.contains(s['ref'])) s['ref']],
            'text': '第一天排练之后，你签下了第一场演出的合同。'},
        ]});
      }
      final rows = input['groups'].single['originals'] as List;
      if (noPlan) {
        expect(rows, hasLength(6));
        final first = rows.firstWhere((r) => r['text'].contains('第 1 天'));
        final contract = rows.firstWhere((r) => r['text'].contains('合同'));
        return jsonEncode({'paragraphs': [
          {'text': '排练的那些日子，终于有了一场要去的演出。', 'refs': [first['ref'], contract['ref']]},
        ]});
      }
      expect(rows, hasLength(2));
      expect(rows.first.containsKey('highlights'), isFalse);
      expect(rows.last['highlights'], ['签下了','第一场演出']);
      expect(rows.map((r) => r['ref']), ['1', '2']);
      expect(userPrompt, isNot(contains('构思中的误读')));
      expect(userPrompt, isNot(contains('第 2 天')));
      expect(userPrompt, contains('第一场演出的合同'));
      expect(systemPrompt, contains('"paragraphs"'));
      expect(systemPrompt, isNot(contains('到了再回')));
      expect(systemPrompt.indexOf('"quote"'), inInclusiveRange(0, systemPrompt.indexOf('"paragraphs"') - 1));
      if (!splitRefs) {
        return jsonEncode({'quote': '第一场演出', 'paragraphs': [
          {'text': '排练的那些日子，终于有了一场要去的演出。',
           'refs': [1, rows.last['ref']], 'key': 'rehearsal'},
        ]});
      }
      return jsonEncode({
        'body': '排练的那些日子，终于有了一场要去的演出。',
        'sources': [
          {'refs': [rows.first['ref'], if (!splitRefs) rows.last['ref']], 'key': 'rehearsal'},
          if (splitRefs) {'refs': [rows.last['ref']], 'key': 'contract'},
      ]});
    }
    if (focused && systemPrompt.startsWith('拾年重要经历复查')) {
      fail('The monthly writer already saw the one-off original.');
    }
    if (systemPrompt == NarrativeSampleService.sourceReading) {
      final data = jsonDecode(userPrompt) as Map;
      expect(data.keys, ['originals']);
      expect(userPrompt, isNot(contains('妹妹')));
      return jsonEncode({'scenes': [
        {'index':0,'phrase':'她说','limit':'只写了她'},
        {'index':0,'phrase':'妹妹说','limit':'错误'},
        {'index':1,'phrase':'她说','limit':'错位'},
      ]});
    }
    if (systemPrompt == NarrativeSampleService.blindProof) {
      final data = jsonDecode(userPrompt) as Map;
      expect(data['draft'], '妹妹说等一下。');
      if (data.containsKey('reading')) {
        expect(data['reading'], hasLength(1));
        return jsonEncode({'text': data['originals'].single['text']});
      }
      return jsonEncode({'text': data['draft']});
    }
    if (systemPrompt == NarrativeSampleService.directProof) {
      if (invalidControl) return '{';
      final data = jsonDecode(userPrompt) as Map;
      expect(data.keys, unorderedEquals(['originals', 'draft']));
      expect(data['draft'], '妹妹说等一下。');
      return jsonEncode({'keep':'说等一下','text': data['originals'].single['text']});
    }
    if (systemPrompt.startsWith('拾年事实对照')) return '{"issues":[]}';
    if (systemPrompt.startsWith('拾年分批选材')) return '{"picks":[]}';
    if (systemPrompt.startsWith('拾年整篇构思')) return '{"focus":"构思","arc":[]}';
    if(systemPrompt.startsWith('拾年整篇终审')){
      lastMonthReview=lastYearEdit=userPrompt;
      if(unavailableReview) return '{}';
      final draft=jsonDecode(userPrompt)['draft'] as List;
      return jsonEncode({'issues':[
        for(final (i,_) in draft.indexed)
          if(monthReview?.call(i) case final row? )
            if({'reject','replace_passage'}.contains(row['action']))
              {'index':i,'kind':'fact','claim':draft[i]['text'],'issue':row['reason']},
        if(yearEdits.isNotEmpty) {'index':0,'kind':'fact','claim':draft[0]['text'],'issue':'核实动作归属'},
        if(userPrompt.contains('同日出现')) {'index':0,'kind':'fact','claim':draft[0]['text'],'issue':'日期错误'}
      ]});
    }
    if(PeriodEditor.isRevisionPrompt(systemPrompt)){
      authorCalls++;
      return jsonEncode({'edits':[
        ...yearEdits,
        if(userPrompt.contains('同日出现')) {'index':0,'text':'十二月十三日，林岚拿了驾校收据。二十一日你写下「在楼梯上我已经想好第一句话」，另一个细节留了下来。'},
        for(final task in jsonDecode(userPrompt)['tasks'])
          if(monthReview?.call(task['index'])?['claim'] case final String claim)
            {'index':task['index'],'text':claim}
      ]});
    }
    if(systemPrompt.startsWith('拾年成稿对读')) {
      onComparison?.call((jsonDecode(userPrompt)['pairs'] as List).single);
      return jsonEncode({'choices':[for(final p in jsonDecode(userPrompt)['pairs'])
        if(p['after']!=null) {'index':p['index'],'prefer':'after','preserves_quality':true,'grounded':true,'gain':'核实原文'}]});
    }
    if (systemPrompt.startsWith('拾年短年记') || systemPrompt.startsWith('拾年短月记')) {
      requestCount++;
      lastUserPrompt = userPrompt;
      final rows = (jsonDecode(userPrompt)['entries'] as List).cast<Map>();
      lastSystemPrompt = systemPrompt;
      return jsonEncode({'text': systemPrompt.startsWith('拾年短年记') && rows.length == 3
          ? '从医院回家的那天，你还在原来的地方。\n\n后来你写下「第一次自己搬家。」'
          : '你写下「${rows.first['text']}」'});
    }
    if (systemPrompt.startsWith('拾年日记精读')) return '{}';
    if (systemPrompt.startsWith('拾年年度证据复核')) {
      return '{"confirmed":true}';
    }
    requestCount++;
    await beforeReply?.call();
    lastSystemPrompt = systemPrompt;
    lastUserPrompt = userPrompt;
    if (systemPrompt.contains('年度候选叙事') && annualResponse != null) {
      expect(systemPrompt, contains('不要求每段另下判断'));
      expect(systemPrompt, isNot(contains('写一封')));
      return annualResponse!;
    }
    final prompt = jsonDecode(userPrompt) as Map;
    if (useAnnualSourceOptions) {
      final seen = <String>{};
      final options = (prompt['story_source_options'] as Map).entries
          .where((option) => (option.key as String).startsWith('K'))
          .where((option) => seen.add((option.value['thread_ids'] as List).single as String))
          .take(2).toList();
      return jsonEncode({
        'stories': [
          for (final option in options)
            {'source_option': option.key, 'hypothesis_key': option.key,
             'text': '这一年留下的是{{本年原文}}，从旧记录回看的题目暂时安静下来。',
             'tension': '记录变短，能留下的线索也少了。',
             'evidence_level': 'inferred',
             'verdict_question': '这贴近你那段时间写日记的方式吗？'},
        ],
        // A missing main pointer can be recovered from a verified K option.
        if ((prompt['previous_thread_texts'] as Map).isNotEmpty)
          'previous_year_threads': [],
        'closing_question': '你还想从哪段记录往回看？',
      });
    }
    final evidence = (prompt['source_catalog'] as List).cast<Map>();
    if (prompt.containsKey('correction_allowed_dates')) {
      final source = evidence.first;
      return jsonEncode({
        'stories': [{
          'hypothesis_key': 'notice_the_pause',
          'text': '你写到「${source['quote']}」。$extraMonthText',
          'thread_ids': [source['threads'].first],
          'evidence_ids': [source['evidence_id']],
          'direction': 'continuing',
          'evidence_level': 'inferred',
          'tension': '给自己片刻停顿，原来的节奏也慢了下来。',
          'interpretation': {
            'hypothesis': '在路口停下来可能也是在给呼吸留一点时间。',
            'protection': '这让你可以先缓一口气。',
            'cost': '原来打算赶路的节奏也会慢下来。',
            'alternative': '也可能只是那次刚好等红灯。',
          },
          'verdict_question': '在路口等灯的那一会儿，你记得自己为什么放慢呼吸吗？',
        }],
        'previous_lines': [],
      });
    }
    final start = (prompt['period'] as List).first as String;
    final current = evidence
        .where((item) => (item['date'] as String).compareTo(start) >= 0)
        .toList();
    final earlier = evidence
        .where((item) => (item['date'] as String).compareTo(start) < 0)
        .toList();
    final yearly = systemPrompt.contains('年度候选叙事');
    final anchors =
        yearly ? evidence.take(2).toList() : earlier.take(2).toList();
    final periodItem = current.firstOrNull;
    final originals = (prompt['sparse_period_originals'] as List?)?.cast<Map>();
    final evidenceForMain = yearly
        ? [evidence.last, current.first]
        : [if (periodItem != null) periodItem, anchors.first];
    Map<String, Object?> story(String key, List<Map> refs, {Map? history}) => {
          'hypothesis_key': yearly ? key : key == '接续前期线索'
              ? 'leave_room_to_check_later' : 'preserve_a_way_back_to_the_scene',
          'text':
              useMonthQuoteSlots && history != null && originals == null
                  ? '从「{{前期原文1}}」回看这段记录，也许能看到走路时留意的变化。$extraMonthText'
                  : '把「${refs.map((item) => item['quote']).join('」和「')}」放在一起看，也许能看到记录中的变化。',
          'tension': '留下可核对的线索可能帮助回看，也会保留一些暂时未写清的问题。',
          'evidence_level': 'inferred',
          'direction': periodItem == null ? 'dormant' :
              key == '接续前期线索' && (extraMonthText.isNotEmpty || yearly && annualAuxiliaryObservation)
                  ? 'observing' : 'continuing',
          'evidence_ids':
              refs.map((item) => item['evidence_id']).toSet().toList(),
          'thread_ids': refs
              .expand((item) => (item['threads'] as List).cast<String>())
              .toSet()
              .toList(),
          if (yearly || !omitMonthlyVerdictQuestion)
            'verdict_question': yearly ? '这和你那段时间记下来的感受贴近吗？'
                : '你那时是想留一个可核对的痕迹，还是只是随手记下路上的细节？',
          if (!yearly && periodItem != null)
            'interpretation': {
              'hypothesis': '你可能在给稍后回想的人留一处能对上的细节。',
              'protection': '它可能给以后回看留一个具体落点。',
              'cost': '代价可能是当时的感受被搁在后面。',
              'alternative': '也可能只是当时碰巧留意到了这些场景。',
            },
          if (history != null && useMonthQuoteSlots && originals == null)
            'historical_refs': [history['evidence_id']],
          if (history != null && (!useMonthQuoteSlots || originals != null))
            'historical_quotes': [
              {
                'evidence_id': history['evidence_id'],
                'quote': history['quote']
              },
            ],
        };
    return jsonEncode({
      'stories': [
        story('回看先前记录', evidenceForMain,
            history: yearly ? null : anchors.first),
        if (!systemPrompt.contains('本次只生成月总结首段')) story(
            '接续前期线索',
            yearly
                ? [current.first]
                : [if (periodItem != null) periodItem, anchors.last],
            history: yearly ? null : anchors.last),
      ],
      'closing_question': '你想从哪一条线索接着回看？',
      if (yearly) ...{'main_melody': '回看先前记录', 'previous_year_threads': []} else
        'previous_lines': [],
      // A regular month must not fail over a sparse-only comparison.
      if (!yearly && originals == null)
        'month_context': {'earlier_quotes': []},
      if (originals != null && originals.isNotEmpty)
        'month_context': useMonthQuoteSlots && (prompt['month_context_source_options'] as Map?)?.isNotEmpty == true
            ? {
                'source_option': (prompt['month_context_source_options'] as Map).keys.first,
                'text': '本月只留下「{{本月原文}}」，可以和前期的「{{前期原文1}}」及「{{前期原文2}}」并读，只比较记下的长度和细节。',
                'current_entry_id': originals.first['entry_id'],
                'current_quote': originals.first['quote'],
                'verdict_question': '这几段记录放在一起，你还会补充什么？',
              }
            : {
          'text':
              '本月写下「${originals.first['quote']}」，前期写下「${anchors.map((item) => item['quote']).join('」和「')}」。',
          'current_entry_id': originals.first['entry_id'],
          'current_quote': originals.first['quote'],
          'thread_ids': anchors
              .expand((item) => (item['threads'] as List).cast<String>())
              .toSet()
              .toList(),
          'earlier_quotes': [
            for (final item in anchors)
              {'evidence_id': item['evidence_id'], 'quote': item['quote']}
          ],
          'verdict_question': '这几段记录放在一起，你还会补充什么？',
        },
    });
  }
}

class _PipelineAiClientService extends AiClientService {
  const _PipelineAiClientService(this.entryId);

  final String entryId;

  @override
  Future<String> completeJson({
    required String systemPrompt,
    required String userPrompt,
    required int maxTokens,
    String? idempotencyKey,
    bool retryTransientFailures = true,
    bool requireJsonResponse = true,
  }) async {
    return jsonEncode({
      'reflection': '散步后状态更轻松。',
      'related_memories': [],
      'facts': [
        {
          'text': '今天记录了产品设计和散步。',
          'evidence': [
            {'type': 'current_entry', 'id': entryId}
          ],
        }
      ],
      'signals': [
        {
          'text': '散步后状态更轻松。',
          'evidence': [
            {'type': 'current_entry', 'id': entryId}
          ],
        }
      ],
      'hypotheses': [
        {
          'text': '散步可能帮助从工作状态中恢复。',
          'confidence': 0.62,
          'evidence': [
            {'type': 'current_entry', 'id': entryId}
          ],
        }
      ],
      'suggestions': [
        {
          'text': '明天晚饭后散步 10 分钟。',
          'evidence': [
            {'type': 'current_entry', 'id': entryId}
          ],
        }
      ],
      'emotion': '轻松',
      'keywords': ['产品设计', '散步'],
      'people': [],
      'stone_suggestion': {
        'title': '散步 10 分钟',
        'description': '晚饭后出门走一小圈。',
      },
      'memory_update': {
        'summary': '散步后状态更轻松。',
        'tags': ['散步', '恢复'],
      },
      'profile_update_candidates': [
        {
          'field': 'self_regulation',
          'value': '散步可能帮助用户从工作状态恢复',
          'confidence': 0.58,
          'evidence': [
            {'type': 'current_entry', 'id': entryId}
          ],
        }
      ],
      'relationship_updates': [],
      'contradictions': [],
    });
  }
}

class _NoMemoryUpdateAiClientService extends AiClientService {
  @override
  Future<String> completeJson({
    required String systemPrompt,
    required String userPrompt,
    required int maxTokens,
    String? idempotencyKey,
    bool retryTransientFailures = true,
    bool requireJsonResponse = true,
  }) async {
    return jsonEncode({
      'reflection': '今天是普通记录。',
      'related_memories': [],
      'facts': [],
      'signals': [],
      'hypotheses': [],
      'suggestions': [],
      'emotion': '平静',
      'keywords': ['记录'],
      'people': [],
      'stone_suggestion': {},
      'memory_update': {'summary': '', 'tags': []},
      'profile_update_candidates': [],
      'relationship_updates': [],
      'contradictions': [],
    });
  }
}

class _MalformedAnalysisAiClientService extends AiClientService {
  const _MalformedAnalysisAiClientService();

  @override
  Future<String> completeJson({
    required String systemPrompt,
    required String userPrompt,
    required int maxTokens,
    String? idempotencyKey,
    bool retryTransientFailures = true,
    bool requireJsonResponse = true,
  }) async {
    return jsonEncode({
      'reflection': 42,
      'related_memories': [
        'ignored',
        {
          'title': 7,
          'reason': true,
          'entry_id': 'malformed-ai-response-entry',
        },
      ],
      'facts': 'bad',
      'signals': {'bad': true},
      'hypotheses': [
        {
          'text': '散步可能帮助恢复。',
          'confidence': '0.61',
          'evidence': 'bad',
        },
      ],
      'suggestions': 'bad',
      'emotion': true,
      'keywords': '散步',
      'people': {'bad': true},
      'stone_suggestion': {
        'title': 7,
        'description': '明天走 10 分钟',
      },
      'memory_update': {
        'summary': 123,
        'tags': '散步',
      },
      'profile_update_candidates': {'bad': true},
      'relationship_updates': 'bad',
      'contradictions': [
        'ignored',
        {
          'old_memory_id': 'memory:missing',
          'new_evidence': '今天更放松',
        },
      ],
    });
  }
}

class _CompanionAiClientService extends AiClientService {
  _CompanionAiClientService(this.response);

  final String response;
  String? lastUserPrompt;
  final List<String> userPrompts = [];

  @override
  Future<String> completeJson({
    required String systemPrompt,
    required String userPrompt,
    required int maxTokens,
    String? idempotencyKey,
    bool retryTransientFailures = true,
    bool requireJsonResponse = true,
  }) async {
    userPrompts.add(userPrompt);
    if (systemPrompt.contains('研究规划器')) {
      return jsonEncode(_researchPlanFor(userPrompt));
    }
    if (systemPrompt.contains('研究控制器')) {
      return jsonEncode({
        'should_continue': false,
        'reason': '测试证据已经足够。',
        'queries': [],
      });
    }
    if (systemPrompt.contains('回答校验器')) {
      final parsed = jsonDecode(response) as Map<String, dynamic>;
      return jsonEncode({
        'status': 'ok',
        'issues': [],
        'answer': parsed['answer'],
        'follow_up': parsed['follow_up'],
        'sources': parsed['sources'],
      });
    }
    lastUserPrompt = userPrompt;
    return response;
  }

  Map<String, dynamic> _researchPlanFor(String prompt) {
    final items = <Map<String, dynamic>>[];
    void add(String question, List<String> queries) {
      items.add({
        'question': question,
        'reason': '测试计划',
        'queries': queries,
      });
    }

    if (prompt.contains('新加坡')) {
      add('确认新加坡相关时间线', ['新加坡']);
    }
    if (prompt.contains('领导') || prompt.contains('周岚')) {
      add('梳理领导反馈和建议', ['周岚']);
    }
    if (prompt.contains('小红')) {
      add('梳理和小红的互动变化', ['小红']);
    }
    if (prompt.contains('运动')) {
      add('梳理运动后的状态变化', ['运动']);
    }
    if (items.isEmpty) {
      add('回答用户问题', ['相关记录']);
    }
    return {
      'subquestions': items.take(6).toList(),
      'stop_condition': '每个子问题至少有代表证据，或明确证据不足。',
      'confidence': 0.72,
    };
  }
}

class _FakeQuestionContextBuilder extends AiContextBuilder {
  const _FakeQuestionContextBuilder(this.package);

  final AiContextPackage package;

  @override
  Future<AiContextPackage> buildForQuestion(String question) async => package;
}

class _FakeAiUserProfileService extends AiUserProfileService {
  const _FakeAiUserProfileService();

  @override
  Future<MemoryEntry> rebuildProfile({NarrativeProposal? review}) async {
    final now = DateTime(2026, 7, 20);
    return MemoryEntry(
      id: AiUserProfileService.profileMemoryId,
      sourceEntryId: 'profile-source',
      date: now,
      createdAt: now,
      summary: '用户画像：测试画像。',
      keywords: const ['用户画像'],
      emotion: '平稳',
      people: const [],
      tags: const ['用户画像', 'AI综合画像'],
      evidenceEntryIds: const ['profile-source'],
      importance: 0.9,
      confidence: 0.8,
    );
  }
}

class _UnavailableDiaryEvidenceSearch extends AiSearchService {
  const _UnavailableDiaryEvidenceSearch();

  @override
  Future<List<AiSearchMatch>> searchDiaryEvidence({
    required DiaryEntry entry,
    required Set<String> eligibleEntryIds,
    int limit = 4,
  }) async {
    throw StateError('index unavailable');
  }
}

class _CountingCompanionDiaries extends DiaryRepository {
  final batches = <List<String>>[];
  final individualReads = <String>[];

  @override
  Future<List<DiaryEntry>> getEntriesByIds(Iterable<String> ids) {
    final batch = ids.toList();
    batches.add(batch);
    return super.getEntriesByIds(batch);
  }

  @override
  Future<DiaryEntry?> getEntryById(String id) {
    individualReads.add(id);
    return super.getEntryById(id);
  }
}

class _FakeAiSearchService extends AiSearchService {
  _FakeAiSearchService(this.responses);

  final Map<String, List<AiSearchMatch>> responses;
  final List<String> queries = [];

  @override
  Future<List<AiSearchMatch>> search(String query, {int limit = 12}) async {
    return (await searchWithDiagnostics(query, limit: limit)).matches;
  }

  @override
  Future<AiSearchResponse> searchWithDiagnostics(
    String query, {
    int limit = 12,
  }) async {
    queries.add(query);
    final matches = responses.entries
        .where((entry) => query.contains(entry.key))
        .expand((entry) => entry.value)
        .take(limit)
        .toList(growable: false);
    return AiSearchResponse(
      matches: matches,
      diagnostics: AiSearchDiagnostics(
        keywordPages: matches.isEmpty ? 0 : 1,
        keywordEntriesScanned: matches.length,
        keywordCandidatesKept: matches.length,
        finalMatches: matches.length,
        returnedMatches: matches.length,
      ),
    );
  }
}

class _MapAssetBundle extends CachingAssetBundle {
  _MapAssetBundle(this.assets);

  final Map<String, String> assets;

  @override
  Future<ByteData> load(String key) async {
    final value = assets[key];
    if (value == null) {
      throw StateError('Unable to load asset: "$key".');
    }
    final bytes = Uint8List.fromList(utf8.encode(value));
    return ByteData.view(bytes.buffer);
  }
}

class _AgentClient extends AiClientService {
  _AgentClient(this.decisions, {this.firstError, this.beforeReply});
  String? reading;
  final editorInputs = <String>[];
  final editorSystems = <String>[];
  Map<String, dynamic>? editorEnvelope;
  String? editorialDecision;
  int editorCalls = 0;
  List<String>? focusQuotes;
  String? core;
  String? repairReading;
  String? repairInput;
  AiClientException? readingError;
  String? reviewInput;
  final List<Object> decisions;
  final AiClientException? firstError;
  final Future<void> Function()? beforeReply;
  final prompts = <String>[];
  final systemPrompts = <String>[];
  final tokenBudgets = <int>[];
  final jsonModes = <bool>[];
  @override
  Future<String> completeJson(
      {required String systemPrompt,
      required String userPrompt,
      required int maxTokens,
      String? idempotencyKey,
      bool retryTransientFailures = true,
      bool requireJsonResponse = true}) async {
    if (systemPrompt.startsWith('拾年日记精读')) {
      if (systemPrompt.startsWith('拾年日记精读订正')) {
        repairInput = userPrompt;
        return jsonEncode({'reading':repairReading});
      }
      editorCalls++;
      editorInputs.add(userPrompt);
      editorSystems.add(systemPrompt);
      reviewInput = userPrompt;
      if (readingError case final failure?) throw failure;
      if (editorEnvelope != null) return jsonEncode(editorEnvelope);
      return jsonEncode({
        if (core != null) 'preserve': core,
        if (editorialDecision == 'keep') 'pairs': [['换她指路', '今天换她替我指路。']],
        if (editorialDecision != 'keep') 'reading': reading,
        if (editorialDecision != null) 'decision': editorialDecision,
        if (editorialDecision != 'keep' && focusQuotes != null) 'focus_quotes': focusQuotes,
      });
    }
    if (systemPrompt.startsWith(ClaimReview.prompt)) return checkedDraft(userPrompt);
    prompts.add(userPrompt);
    systemPrompts.add(systemPrompt);
    tokenBudgets.add(maxTokens);
    jsonModes.add(requireJsonResponse);
    if (prompts.length == 1 && firstError != null) throw firstError!;
    final decision = decisions[prompts.length - (firstError == null ? 1 : 2)];
    if (decision is Exception) throw decision;
    await beforeReply?.call();
    return jsonEncode(decision);
  }
}

Future<void> _seedPeriodThreads(Iterable<DiaryEntry> entries,
    {String name = '散步恢复', bool firstSentenceOnly = false}) async {
  const diaries = DiaryRepository();
  final threads = const MemoryRepository().threads();
  const type = NarrativeThreadType.event;
  for (final source in entries) {
    final current = await diaries.getEntryById(source.id);
    if (current == null) await diaries.saveEntry(source);
    await threads.replaceObservations(source, [
      ThreadObservation(
          ThreadObservation.idFor(type, name),
          type,
          name,
          ThreadEvidence.anchor(source,
              firstSentenceOnly ? '${source.content.split('。').first}。' : source.content,
              ThreadIncrement.newEvidence, name, source.date)),
    ]);
  }
}

List<DiaryEntry> _earlierPeriodEntries() => [
      _entry(
          id: 'thread-earlier-1',
          date: DateTime(2025, 5, 8),
          content: '开始试着在晚饭以后散步。'),
      _entry(
          id: 'thread-earlier-2',
          date: DateTime(2025, 6, 8),
          content: '降温的时候也出去走了一小段。'),
    ];
