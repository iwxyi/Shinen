import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/data/models/app_auth_session.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/repositories/app_auth_repository.dart';
import 'package:trace_stone/data/repositories/insight_repository.dart';
import 'package:trace_stone/data/services/official_ai_service.dart';
import 'package:trace_stone/data/services/ai_client_service.dart';
import 'package:trace_stone/data/services/app_backend_client.dart';
import 'package:trace_stone/data/services/diary_analysis_service.dart';
import 'package:trace_stone/data/services/embedding_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late HttpServer server;
  final requests = <Map<String, dynamic>>[];
  Object vector = [3, 4];
  var defaultPlatform = 1;
  var embeddingDefaultAvailable = true;
  var chatContent = '{"reflection":"ok"}';
  final chatFailureStatuses = <int>[];
  Map<String, Object>? chatFailureBody;
  setUp(() async {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    requests.clear();
    chatFailureStatuses.clear();
    chatFailureBody = null;
    vector = [3, 4];
    defaultPlatform = 1;
    embeddingDefaultAvailable = true;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        'app.backend.baseUrl', 'http://127.0.0.1:${server.port}');
    await const AppAuthRepository().saveSession(const AppAuthSession(
        token: 'test', userId: 42, mobile: '', appId: '1003'));
    server.listen((request) async {
      final text = await utf8.decoder.bind(request).join();
      requests.add({
        'method': request.method,
        'path': request.uri.path,
        'appId': request.uri.queryParameters['appId'],
        'type': request.uri.queryParameters['type'],
        'platform': request.uri.queryParameters['platformId'],
        'body': text.isEmpty ? null : jsonDecode(text),
        'key': request.headers.value('Idempotency-Key')
      });
      Object data;
      if (request.uri.path.endsWith('/models')) {
        final embedding = request.uri.queryParameters['type'] == 'embedding';
        data = {
          'data': [
            {
              'id': embedding ? 'vector-test' : 'chat-test',
              'type': embedding ? 'embedding' : 'chat',
              'platformId': embedding
                  ? int.parse(request.uri.queryParameters['platformId'] ?? '1')
                  : 2,
              'provider': embedding ? 'acedata' : 'moacode'
            }
          ]
        };
      } else if (request.uri.path.endsWith('/model-preference')) {
        data = {
          'defaultModels': {
            'chat': {'model': 'chat-test', 'platformId': 2},
            if (embeddingDefaultAvailable)
              'embedding': {
                'model': 'vector-test',
                'platformId': defaultPlatform
              }
          }
        };
      } else if (request.uri.path == '/api/ai/chat/requests/accepted-test') {
        data = {
          'requestId': 'accepted-test',
          'status': 'SUCCEEDED',
          'result': {'content': chatContent, 'requestId': 'accepted-test'},
        };
      } else if (request.uri.path.endsWith('/chat')) {
        if (chatFailureStatuses.isNotEmpty) {
          request.response.statusCode = chatFailureStatuses.removeAt(0);
          request.response.headers.set('Retry-After', '0');
          request.response.write(chatFailureBody == null
              ? 'temporary upstream error'
              : jsonEncode(chatFailureBody));
          await request.response.close();
          return;
        }
        data = {
          'content': chatContent,
          'requestId': 'backend-123',
          'providerRequestId': 'upstream-456',
          'model': 'chat-test',
          'platformId': 2,
          'usage': {'completion_tokens': 60},
        };
      } else {
        data = {
          'model': 'vector-test',
          'platformId': 1,
          'data': [
            {'index': 0, 'embedding': vector}
          ]
        };
      }
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode({'code': 0, 'data': data}));
      await request.response.close();
    });
  });
  tearDown(() async {
    await server.close(force: true);
  });

  test(
      'official JSON error preserves upstream content, routing and request IDs',
      () async {
    chatContent = '物业陈师傅来拿门禁卡；你发现平时出门听到的是隔壁门响。';
    const system = '输出必须是 JSON';
    const user = '请分析日记，返回 {"reflection":""}';
    await expectLater(
        const AiClientService().completeJsonWithConfig(
            config: AiClientConfig.official(
                const OfficialAiModel('chat-test', 2, 'moacode')),
            systemPrompt: system,
            userPrompt: user,
            maxTokens: 8192),
        throwsA(isA<AiClientException>()
            .having((e) => e.kind, 'kind', AiClientErrorKind.responseFormat)
            .having((e) => e.retryable, 'retryable', false)
            .having(
                (e) => e.message,
                'diagnostics',
                allOf([
                  contains(chatContent),
                  contains('backend-123'),
                  contains('upstream-456'),
                  contains('model=chat-test'),
                  contains('max_completion_tokens=8192'),
                  contains('response_format=json_object'),
                  contains('requestMode'),
                  contains('clientRequestId'),
                  contains('messageSha256'),
                  contains('contentSha256'),
                  contains('missingServerDiagnostics'),
                  contains('elapsedMs')
                ]))));
    final body = requests.single['body'] as Map;
    expect(body['messages'], [
      {'role': 'system', 'content': system},
      {'role': 'user', 'content': '$user\n\n请仅返回一个有效的 JSON 对象。'},
    ]);
    expect(body['max_completion_tokens'], 8192);
    expect(body['response_format'], {'type': 'json_object'});
    expect(body['stream'], false);
    expect(body.containsKey('message'), false);
    expect(requests.single['key'], isNotEmpty);
  });

  test(
      'official valid JSON content is decoded rather than a different response field',
      () async {
    chatContent = '{"reflection":"正常洞察"}';
    final result = await const AiClientService().completeJsonWithConfig(
        config: AiClientConfig.official(
            const OfficialAiModel('chat-test', 2, 'moacode')),
        systemPrompt: '输出 JSON',
        userPrompt: '日记',
        maxTokens: 8192);
    expect(jsonDecode(result)['reflection'], '正常洞察');
  });

  test('official 1452 exposes the gateway reason and request ID', () async {
    chatFailureStatuses.add(200);
    chatFailureBody = {
      'code': 1452,
      'message': 'AI 未返回完整的 JSON 对象',
      'data': {
        'reason': 'OUTPUT_TRUNCATED',
        'requestId': 'gateway-request-123',
      },
    };

    await expectLater(
      const AiClientService().completeJsonWithConfig(
        config: AiClientConfig.official(
            const OfficialAiModel('deepseek-flash', 3, 'deepseek')),
        systemPrompt: '输出 JSON',
        userPrompt: '测试资料',
        maxTokens: 8192,
      ),
      throwsA(isA<AiClientException>()
          .having(
              (error) => error.kind, 'kind', AiClientErrorKind.responseFormat)
          .having(
              (error) => error.message,
              'message',
              allOf([
                contains('code=1452'),
                contains('reason=OUTPUT_TRUNCATED'),
                contains('requestId=gateway-request-123'),
              ]))),
    );
    expect(requests, hasLength(1));
  });

  for (final validFallback in [true, false]) {
    test(
        'diary analysis handles gateway 1452 with validFallback=$validFallback',
        () async {
      chatFailureStatuses.add(200);
      chatFailureBody = {
        'code': 1452,
        'message': 'AI 未返回完整的 JSON 对象',
        'data': {
          'reason': 'OUTPUT_TRUNCATED',
          'requestId': 'first-attempt-123'
        },
      };
      chatContent = validFallback ? '{"reflection":"精简分析"}' : '{"reflection":';
      final date = DateTime(2026, 12, 11);
      final entry = DiaryEntry(
        id: 'incomplete-json-$validFallback',
        date: date,
        createdAt: date,
        updatedAt: date,
        title: '测试日记',
        content: '今天散步十分钟。',
        location: '',
        weather: '',
        temperature: '',
      );
      final result =
          const DiaryAnalysisService().analyzeEntry(entry, retryGeneration: 1);

      if (validFallback) {
        expect((await result).reflection, '精简分析');
      } else {
        await expectLater(
            result,
            throwsA(isA<AiClientException>()
                .having((error) => error.retryable, 'retryable', false)
                .having((error) => error.kind, 'kind',
                    AiClientErrorKind.responseFormat)
                .having(
                    (error) => error.message,
                    'message',
                    allOf([
                      contains('精简重试后仍未收到完整 JSON'),
                      contains('首轮网关诊断'),
                      contains('reason=OUTPUT_TRUNCATED'),
                      contains('requestId=first-attempt-123'),
                    ]))));
        expect(await const InsightRepository().getInsight(entry.id), isNull);
      }

      final chats = requests.where((r) => r['path'] == '/api/ai/chat').toList();
      expect(chats, hasLength(2));
      final first = chats.first['body'] as Map;
      final second = chats.last['body'] as Map;
      expect(first['response_format'], {'type': 'json_object'});
      expect(second, isNot(contains('response_format')));
      expect(second['model'], first['model']);
      expect(second['platformId'], first['platformId']);
      expect(second['max_completion_tokens'], first['max_completion_tokens']);
      expect(chats.last['key'], isNot(chats.first['key']));
      final firstMessages = first['messages'] as List;
      final secondMessages = second['messages'] as List;
      expect(secondMessages.first, firstMessages.first);
      expect(secondMessages.last['content'], contains('今天散步十分钟。'));
      expect(secondMessages.last['content'], contains('只返回完整 JSON'));
      expect(secondMessages.last['content'], contains('仍须读完整篇'));
    });
  }

  test('official chat retries transient failures with the same key', () async {
    chatFailureStatuses.addAll([429, 503]);
    chatContent = '{"reflection":"recovered"}';

    final result = await const AiClientService().completeJsonWithConfig(
      config: AiClientConfig.official(
          const OfficialAiModel('chat-test', 2, 'moacode')),
      systemPrompt: '输出 JSON',
      userPrompt: '日记',
      maxTokens: 8192,
      idempotencyKey: 'stable-request-key',
    );

    expect(jsonDecode(result)['reflection'], 'recovered');
    final key = requests.first['key'] as String;
    expect(key, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(requests.map((request) => request['key']), List.filled(3, key));
    expect(requests.map((request) => request['body']),
        everyElement(requests.first['body']));
  });

  test('official queued chat exposes transient failure without an inline retry',
      () async {
    chatFailureStatuses.add(429);
    await expectLater(
      const AiClientService().completeJsonWithConfig(
        config: AiClientConfig.official(
            const OfficialAiModel('chat-test', 2, 'moacode')),
        systemPrompt: '输出 JSON',
        userPrompt: '日记',
        maxTokens: 8192,
        retryTransientFailures: false,
      ),
      throwsA(isA<AiClientException>()
          .having((error) => error.retryable, 'retryable', true)
          .having((error) => error.retryAfter, 'retryAfter', Duration.zero)),
    );
    expect(requests, hasLength(1));
  });

  test('official chat polls an accepted request without posting it again',
      () async {
    chatFailureStatuses.add(200);
    chatFailureBody = {
      'code': 1409,
      'message': '请求已受理，请查询 /api/ai/chat/requests/accepted-test',
    };
    chatContent = '{"reflection":"completed by the accepted request"}';

    final result = await const AiClientService().completeJsonWithConfig(
      config: AiClientConfig.official(
          const OfficialAiModel('chat-test', 2, 'moacode')),
      systemPrompt: '输出 JSON',
      userPrompt: '日记',
      maxTokens: 8192,
    );

    expect(
        jsonDecode(result)['reflection'], 'completed by the accepted request');
    expect(requests.map((request) => request['method']), ['POST', 'GET']);
    expect(requests.last['path'], '/api/ai/chat/requests/accepted-test');
    expect(requests.last['appId'], '1003');
  });

  for (final (status, code, message, retryable) in [
    (200, 500, 'provider temporarily unavailable', true),
    (200, 1001, 'MoaCode 调用失败', true),
    (200, 1001, '上游服务暂时异常', true),
    (200, 1001, '余额不足', false),
    (200, 400, '模型配置无效', false),
    (400, 400, 'MoaCode 调用失败', true),
    (400, 400, 'AceData 调用失败', true),
    (200, 403, 'MoaCode 调用失败', false),
    (400, 400, '模型配置无效', false),
  ]) {
    test('official chat classifies HTTP $status / $code / $message', () async {
      chatFailureStatuses.add(status);
      chatFailureBody = {'code': code, 'message': message};
      final warnings = <OfficialAiBalanceWarning>[];
      final subscription =
          AppBackendClient.balanceWarnings.listen(warnings.add);
      addTearDown(subscription.cancel);

      await expectLater(
        const AiClientService().completeJsonWithConfig(
          config: AiClientConfig.official(
              const OfficialAiModel('chat-test', 2, 'moacode')),
          systemPrompt: '输出 JSON',
          userPrompt: '日记',
          maxTokens: 8192,
          retryTransientFailures: false,
        ),
        throwsA(isA<AiClientException>()
            .having((error) => error.retryable, 'retryable', retryable)
            .having((error) => error.message, 'message',
                contains('$message（HTTP $status，code=$code）'))),
      );
      expect(requests, hasLength(1));
      await Future<void>.delayed(Duration.zero);
      if (message == '余额不足') {
        expect(AppBackendClient.isBalanceExhausted(status, message), isTrue);
        expect(warnings.map((warning) => warning.session.userId), [42]);
      } else {
        expect(warnings, isEmpty);
      }
    });
  }

  test('official chat retries an invalid gateway body delivered as HTTP 200',
      () async {
    chatFailureStatuses.add(200);
    chatContent = '{"reflection":"recovered"}';
    final result = await const AiClientService().completeJsonWithConfig(
      config: AiClientConfig.official(
          const OfficialAiModel('chat-test', 2, 'moacode')),
      systemPrompt: '输出 JSON',
      userPrompt: '日记',
      maxTokens: 8192,
    );
    expect(jsonDecode(result)['reflection'], 'recovered');
    expect(requests, hasLength(2));
    expect(requests.last['key'], requests.first['key']);
  });

  test('official catalogs and typed defaults stay separate', () async {
    const service = OfficialAiService();
    final chat = await service.loadModels();
    final embedding = await service.loadModels(type: 'embedding');
    expect(chat.single.id, 'chat-test');
    expect(embedding.single.id, 'vector-test');
    expect((await service.resolveSelection(chat)).model?.platformId, 2);
    expect(
        (await service.resolveSelection(embedding, type: 'embedding'))
            .model
            ?.platformId,
        1);
    await service.saveModel(chat.single);
    await service.saveModel(embedding.single, type: 'embedding');
    expect((await service.resolveSelection(chat)).followsDefault, false);
    expect(
        (await service.resolveSelection(embedding, type: 'embedding'))
            .followsDefault,
        false);
    expect(requests.where((r) => r['path'].endsWith('/models')).length, 2);
  });

  test('refresh replaces cached absence', () async {
    const service = OfficialAiService();
    final models = await service.loadModels(type: 'embedding');
    embeddingDefaultAvailable = false;
    expect((await service.resolveSelection(models, type: 'embedding')).model,
        isNull);
    embeddingDefaultAvailable = true;
    expect(
        (await service.resolveSelection(models,
                type: 'embedding', refresh: true))
            .model
            ?.id,
        'vector-test');
  });

  test('typed default on another platform is authoritative', () async {
    const service = OfficialAiService();
    defaultPlatform = 7;
    final models = await service.loadModels(type: 'embedding');
    expect(models.single.platformId, 1);
    final selection = await service.resolveSelection(models, type: 'embedding');
    expect(selection.model?.platformId, 7);
    expect(selection.followsDefault, true);
    expect(selection.model?.id, 'vector-test');
  });

  test('both typed defaults resolve with an empty catalog', () async {
    const service = OfficialAiService();
    for (final type in ['chat', 'embedding']) {
      final model = await service.resolveModel([], type: type);
      expect(model?.id, type == 'chat' ? 'chat-test' : 'vector-test');
      expect(model?.platformId, type == 'chat' ? 2 : 1);
    }
  });

  test('account loads both preferences once without model catalogs', () async {
    const service = OfficialAiService();
    final selections = await service.loadAccountSelections(refresh: true);
    expect(selections['chat']?.model?.id, 'chat-test');
    expect(selections['embedding']?.model?.id, 'vector-test');
    expect(requests.map((r) => r['path']), ['/api/ai/model-preference']);
    await service.loadModels(type: 'embedding');
    expect(requests.last['type'], 'embedding');
    expect(requests.where((r) => r['path'].endsWith('/models')).length, 1);
  });

  test('concurrent forced preference refreshes share a request', () async {
    const service = OfficialAiService();
    await Future.wait([
      service.loadAccountSelections(refresh: true),
      service.loadAccountSelections(refresh: true)
    ]);
    expect(
        requests.where((r) => r['path'].endsWith('/model-preference')).length,
        1);
  });

  test('official embeddings use backend and preserve model provenance',
      () async {
    const service = EmbeddingService();
    final signature = await service.currentTargetSignature();
    final result = await service.embedForAi('test text');
    expect(result.modelId, signature.modelId);
    expect(result.modelVersion, 'official:1:acedata');
    expect(result.vector, [.6, .8]);
    expect(result.dimensions, 2);
    final request = requests.last;
    expect(request['body']['encoding_format'], 'float');
    expect(request['body']['platformId'], 1);
    expect(request['key'], isNotEmpty);
  });

  test('official malformed vectors fail without local fallback', () async {
    vector = [3, 'invalid', 4];
    await expectLater(
        const EmbeddingService().embedForAi('test'), throwsException);
  });
}
