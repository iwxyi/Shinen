import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/data/models/app_auth_session.dart';
import 'package:trace_stone/data/repositories/app_auth_repository.dart';
import 'package:trace_stone/data/services/official_ai_service.dart';
import 'package:trace_stone/data/services/embedding_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late HttpServer server;
  final requests = <Map<String, dynamic>>[];
  Object vector = [3, 4];
  var defaultPlatform = 1;
  var embeddingDefaultAvailable = true;
  setUp(() async {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    requests.clear();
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
        'path': request.uri.path,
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

