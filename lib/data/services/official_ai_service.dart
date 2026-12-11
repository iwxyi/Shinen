import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:trace_stone/data/repositories/sync_preferences.dart';
import 'package:uuid/uuid.dart';

import '../models/app_auth_session.dart';
import '../repositories/app_auth_repository.dart';
import 'app_auth_service.dart';
import 'app_backend_client.dart';

typedef OfficialAiSelection = ({
  OfficialAiModel? model,
  bool followsDefault,
  bool selectionUnavailable
});

class OfficialAiService {
  const OfficialAiService();

  static const _modelKey = 'ai.officialModel';
  static const _backend = AppBackendClient();

  static const _cacheDuration = Duration(minutes: 2);
  static final _cache =
      <String, ({DateTime expires, Future<Map<String, dynamic>> data})>{};

  static final _pending = <String, Future<Map<String, dynamic>>>{};

  Future<AppAuthSession> _authenticatedSession() async {
    final session = await const AppAuthService().restoreSession();
    if (session == null || !session.isValid) {
      throw const AppBackendException('请先登录以使用官方 AI');
    }
    return session;
  }

  Future<Map<String, dynamic>> _getCatalogData(
    String path, {
    Map<String, Object?> query = const {},
    bool refresh = false,
  }) async {
    final session = await _authenticatedSession();
    final baseUrl = await const AppAuthRepository().loadBaseUrl();
    final key =
        '$baseUrl:${session.appId}:${session.userId}:$path:${query.entries.map((e) => '${e.key}=${e.value}').join('&')}';
    final inFlight = _pending[key];
    if (inFlight != null) return inFlight;
    final now = DateTime.now();
    _cache.removeWhere((_, entry) => !entry.expires.isAfter(now));
    final cached = _cache[key];
    if (!refresh && cached != null) return cached.data;
    final request = _backend.get(
      path,
      query: {'appId': session.appId, ...query},
      authenticated: true,
    );
    _pending[key] = request;
    _cache[key] = (expires: now.add(_cacheDuration), data: request);
    try {
      return await request;
    } on Object {
      if (identical(_cache[key]?.data, request)) _cache.remove(key);
      rethrow;
    } finally {
      if (identical(_pending[key], request)) _pending.remove(key);
    }
  }

  Future<List<OfficialAiModel>> loadModels(
      {bool refresh = false, String type = 'chat', int? platformId}) async {
    final result = await _getCatalogData(
      '/api/ai/models',
      query: {'type': type, if (platformId != null) 'platformId': platformId},
      refresh: refresh,
    );
    final rows = result['data'] ?? result['models'];
    if (rows is! List) throw const FormatException('官方 AI 模型列表格式异常');
    final models = <String, OfficialAiModel>{};
    for (final row in rows) {
      if (row is Map && row['type'] != null && row['type'] != type) continue;
      final id = row is String
          ? row
          : row is Map
              ? row['id'] ?? row['model']
              : null;
      if (id is! String || id.trim().isEmpty) continue;
      final platform = row is Map ? row['platformId'] : null;
      final provider =
          row is Map ? row['providerCode'] ?? row['provider'] : null;
      final owner = row is Map ? row['owned_by'] : null;
      final model = OfficialAiModel(id, platform is int ? platform : null,
          provider is String ? provider : null,
          owner: owner is String ? owner : null);
      models[model.key] = model;
    }
    return models.values.toList();
  }

  Future<
          ({
            OfficialAiModel? model,
            bool followsDefault,
            bool selectionUnavailable
          })>
      resolveSelection(List<OfficialAiModel> models,
          {bool refresh = false,
          String type = 'chat',
          Map<String, dynamic>? preference,
          bool validateSaved = true}) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(
        type == 'embedding' ? 'ai.officialEmbeddingModel' : _modelKey);
    for (final model in models) {
      if (model.key == saved ||
          '${model.platformId}:null:${model.id}' == saved) {
        return (
          model: model,
          followsDefault: false,
          selectionUnavailable: false
        );
      }
    }
    if (!validateSaved && saved != null) {
      final parts = saved.split(':');
      if (parts.length >= 3 && parts.skip(2).join(':').isNotEmpty) {
        return (
          model: OfficialAiModel(parts.skip(2).join(':'),
              int.tryParse(parts[0]), parts[1] == 'null' ? null : parts[1]),
          followsDefault: false,
          selectionUnavailable: false
        );
      }
    }
    // Defaults are authoritative even when the catalog is empty. In particular,
    // an empty catalog must not skip reading the embedding default altogether.
    final resolvedPreference = preference ??
        await _getCatalogData('/api/ai/model-preference', refresh: refresh);
    final defaults = resolvedPreference['defaultModels'];
    final entry = defaults is Map ? defaults[type] : null;
    OfficialAiModel? defaultModel;
    if (entry is Map) {
      final rawId = entry['model'];
      final id = rawId is String ? rawId.trim() : '';
      final rawPlatform = entry['platformId'];
      final platform = rawPlatform is int ? rawPlatform : null;
      if (id.isNotEmpty) {
        for (final model in models) {
          if (model.id == id &&
              (platform == null || model.platformId == platform)) {
            defaultModel = model;
            break;
          }
        }
        // Catalogs enrich labels/provider metadata; they do not decide whether
        // the administrator's configured default exists.
        defaultModel ??= OfficialAiModel(id, platform, null);
      }
    }
    return (
      model: defaultModel,
      followsDefault: true,
      selectionUnavailable: saved != null
    );
  }

  Future<Map<String, OfficialAiSelection>> loadAccountSelections(
      {bool refresh = false}) async {
    final preference =
        await _getCatalogData('/api/ai/model-preference', refresh: refresh);
    return {
      for (final type in ['chat', 'embedding'])
        type: await resolveSelection([],
            type: type, preference: preference, validateSaved: false),
    };
  }

  Future<OfficialAiModel?> resolveModel(List<OfficialAiModel> models,
          {String type = 'chat', bool refresh = false}) async =>
      (await resolveSelection(models, type: type, refresh: refresh)).model;

  Future<void> saveModel(OfficialAiModel? model, {String type = 'chat'}) async {
    final key = type == 'embedding' ? 'ai.officialEmbeddingModel' : _modelKey;
    final prefs = await SharedPreferences.getInstance();
    final saved = model == null
        ? await prefs.remove(key)
        : await prefs.setString(key, model.key);
    if (!saved) throw StateError('无法保存模型偏好');
  }

  Future<List<double>> embeddings(OfficialAiModel model, String text) async {
    final response = await _backend.post(
      '/api/ai/embeddings',
      authenticated: true,
      extraHeaders: {'Idempotency-Key': const Uuid().v4()},
      timeout: const Duration(seconds: 75),
      body: {
        'appId': (await _authenticatedSession()).appId,
        'model': model.id,
        if (model.platformId != null) 'platformId': model.platformId,
        'input': text,
        'encoding_format': 'float',
      },
    );
    final rows = response['data'];
    final first = rows is List && rows.length == 1 ? rows.first : null;
    final raw = first is Map ? first['embedding'] : null;
    if (raw is! List ||
        raw.isEmpty ||
        raw.any((v) => v is! num || !v.toDouble().isFinite)) {
      throw const FormatException('官方向量结果格式异常');
    }
    final vector = raw.map((v) => (v as num).toDouble()).toList();
    if (vector.every((v) => v == 0)) {
      throw const FormatException('官方向量结果为空向量');
    }
    if (response['model'] != null && response['model'] != model.id ||
        response['platformId'] != null &&
            response['platformId'] != model.platformId) {
      throw const FormatException('官方向量响应模型与所选模型不一致');
    }
    return vector;
  }

  Future<String> chat(OfficialAiModel model, String message) async =>
      (await chatResult(model, message)).content;

  Future<OfficialAiChatResult> chatResult(
      OfficialAiModel model, String message) async {
    return _chatRequest(
        model,
        {
          'message': message,
          'stream': false,
        },
        diagnosticInput: message,
        requestMode: 'message');
  }

  Future<OfficialAiChatResult> chatJson(
    OfficialAiModel model, {
    required String systemPrompt,
    required String userPrompt,
    required int maxCompletionTokens,
    String? idempotencyKey,
    bool retryTransientFailures = true,
    bool requireJsonResponse = true,
  }) async {
    final messages = [
      {'role': 'system', 'content': systemPrompt},
      {'role': 'user', 'content': userPrompt},
    ];
    final diagnosticInput = jsonEncode(messages);
    return _chatRequest(
        model,
        {
          'messages': messages,
          'stream': false,
          'max_completion_tokens': maxCompletionTokens,
          if (requireJsonResponse) 'response_format': {'type': 'json_object'},
        },
        diagnosticInput: diagnosticInput,
        requestMode: requireJsonResponse ? 'json' : 'messages',
        idempotencyKey: idempotencyKey,
        retryTransientFailures: retryTransientFailures);
  }

  Future<OfficialAiChatResult> _chatRequest(
    OfficialAiModel model,
    Map<String, Object?> requestFields, {
    required String diagnosticInput,
    required String requestMode,
    String? idempotencyKey,
    bool retryTransientFailures = true,
  }) async {
    final startedAt = DateTime.now().toUtc();
    final elapsed = Stopwatch()..start();
    final session = await _authenticatedSession();
    final baseUrl = await const AppAuthRepository().loadBaseUrl();
    final endpoint = Uri.parse('$baseUrl/api/ai/chat')
        .replace(userInfo: '', query: '', fragment: '')
        .toString();
    final body = {
      'appId': session.appId,
      'model': model.id,
      if (model.platformId != null) 'platformId': model.platformId,
      if (model.providerCode != null) 'providerCode': model.providerCode,
      ...requestFields,
    };
    // A resumed diary may use fresh context even for the same entry revision.
    final clientRequestId = idempotencyKey == null
        ? const Uuid().v4()
        : sha256
            .convert(utf8.encode(jsonEncode([idempotencyKey, body])))
            .toString();
    Map<String, dynamic> response;
    try {
      response = await _backend.postWithRetry(
        '/api/ai/chat',
        authenticated: true,
        idempotencyKey: clientRequestId,
        maxRetries: retryTransientFailures ? 5 : 0,
        body: body,
      );
    } on AppBackendException catch (error) {
      final requestId = error.acceptedChatRequestId;
      if (requestId == null ||
          !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(requestId)) {
        rethrow;
      }
      response = await _pollChatResult(requestId, session.appId);
    }
    final content = response['content'];
    if (content is! String || content.trim().isEmpty) {
      throw const FormatException('官方 AI 返回内容为空');
    }
    elapsed.stop();
    return OfficialAiChatResult(content, {
      'clientRequestId': clientRequestId,
      'endpoint': endpoint,
      'method': 'POST',
      'appId': session.appId,
      'startedAt': startedAt.toIso8601String(),
      'receivedAt': DateTime.now().toUtc().toIso8601String(),
      'elapsedMs': elapsed.elapsedMilliseconds,
      'requestMode': requestMode,
      'requestFields': requestFields.keys.toList()..sort(),
      'messageChars': diagnosticInput.length,
      'messageUtf8Bytes': utf8.encode(diagnosticInput).length,
      'messageSha256': sha256.convert(utf8.encode(diagnosticInput)).toString(),
      'contentChars': content.length,
      'contentUtf8Bytes': utf8.encode(content).length,
      'contentSha256': sha256.convert(utf8.encode(content)).toString(),
      'responseKeys': response.keys.toList()..sort(),
      'missingServerDiagnostics': [
        for (final key in [
          'status',
          'incomplete_details',
          'finish_reason',
          'output',
          'max_output_tokens',
          'text'
        ])
          if (!response.containsKey(key)) key,
      ],
      for (final key in [
        'requestId',
        'providerRequestId',
        'model',
        'platformId',
        'providerCode',
        'finish_reason',
        'finishReason',
        'stop_reason',
        'status',
        'incomplete_details',
        'incompleteDetails',
        'max_output_tokens',
        'max_tokens',
        'max_completion_tokens',
        'output',
        'text',
        'refusal',
        'error'
      ])
        if (response[key] != null) key: response[key],
      if (response['usage'] is Map) 'usage': response['usage'],
    });
  }

  Future<Map<String, dynamic>> _pollChatResult(
      String requestId, String appId) async {
    final waiting = Stopwatch()..start();
    var lastState = '状态暂不可用';
    String? lastFailure;
    while (waiting.elapsed < const Duration(seconds: 85)) {
      Map<String, dynamic> data;
      try {
        data = await _backend.get('/api/ai/chat/requests/$requestId',
            query: {'appId': appId}, authenticated: true);
      } on AppBackendException catch (error) {
        if (!error.retryable) {
          throw AppBackendException(
              '查询已受理的 AI 请求失败：$error；requestId=$requestId');
        }
        await Future<void>.delayed(const Duration(seconds: 3));
        continue;
      }
      final status = data['status']?.toString().toUpperCase();
      lastState = status ?? '状态暂不可用';
      lastFailure = data['errorMessage']?.toString() ?? lastFailure;
      if (data['result'] case final Map<String, dynamic> result) {
        if (result['content'] case final String content
            when content.trim().isNotEmpty) {
          return result;
        }
      }
      if (status != 'IN_PROGRESS' && status != 'UNKNOWN') {
        final errorCode = data['errorCode'];
        final errorMessage = data['errorMessage'] ?? status ?? '状态不可读';
        throw AppBackendException(
          '已受理的 AI 请求未返回结果：$errorMessage；requestId=$requestId'
          '${errorCode == null ? '' : '；code=$errorCode'}',
          incompleteJson: '$errorCode' == '1452',
        );
      }
      await Future<void>.delayed(const Duration(seconds: 3));
    }
    throw AppBackendException(
      'AI 请求暂未返回结果（$lastState）；requestId=$requestId'
      '${lastFailure == null ? '' : '；$lastFailure'}',
    );
  }
}

class OfficialAiChatResult {
  const OfficialAiChatResult(this.content, this.metadata);
  final String content;
  final Map<String, dynamic> metadata;
}

class OfficialAiModel {
  const OfficialAiModel(this.id, this.platformId, this.providerCode,
      {this.owner});

  final String id;
  final int? platformId;
  final String? providerCode;
  final String? owner;

  String get group {
    final name = owner?.trim();
    if (name == null ||
        name.isEmpty ||
        name.toLowerCase() == providerCode?.toLowerCase() ||
        name.toLowerCase() == 'acedata') {
      return '其他';
    }
    return name;
  }

  String get key => '$platformId:$providerCode:$id';
  String get label => id;
}
