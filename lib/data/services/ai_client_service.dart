import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:trace_stone/data/repositories/sync_preferences.dart';

import 'ai_backend_preference.dart';
import 'app_backend_client.dart';
import 'official_ai_service.dart';

class AiClientService {
  const AiClientService({http.Client? httpClient}) : _httpClient = httpClient;

  final http.Client? _httpClient;

  static DateTime? _requestStartedAt;
  static DateTime? _responseReceivedAt;
  static String? _requestEndpoint;
  static String? _requestOutcome;

  static String get debugRequestState {
    final startedAt = _requestStartedAt;
    if (startedAt == null) return 'idle';
    final responseAt = _responseReceivedAt;
    final elapsed = (responseAt ?? DateTime.now()).difference(startedAt);
    return 'startedAt=${startedAt.toIso8601String()} '
        'elapsed=${elapsed.inSeconds}s '
        'endpoint=${_requestEndpoint ?? 'unknown'} '
        'response=${responseAt == null ? 'waiting' : responseAt.toIso8601String()} '
        'outcome=${_requestOutcome ?? 'waiting'}';
  }

  static const _platformKey = 'ai.platform';
  static const _baseUrlKey = 'ai.baseUrl';
  static const _apiKeyKey = 'ai.apiKey';
  static const _modelKey = 'ai.model';
  static const _requestTimeout = Duration(seconds: 75);

  Future<AiClientConfig> loadConfig() async {
    final prefs = await SharedPreferences.getInstance();
    final useOfficial =
        AiBackendPreference.read(prefs) == AiBackendPreference.official;
    final platform = _safeGetString(prefs, _platformKey) ?? 'OpenAI';
    final baseUrl = (_safeGetString(prefs, _baseUrlKey) ?? '').trim();
    final apiKey = (_safeGetString(prefs, _apiKeyKey) ?? '').trim();
    final model = (_safeGetString(prefs, _modelKey) ?? '').trim();

    if (useOfficial) {
      const service = OfficialAiService();
      try {
        final selected = await service.resolveModel(await service.loadModels());
        if (selected != null) {
          return AiClientConfig.official(selected);
        }
      } on AppBackendException catch (error) {
        throw AiClientException(
          '无法读取官方 AI 模型：${error.message}',
          retryable: error.retryable,
          retryAfter: error.retryAfter,
          kind: error.retryable
              ? AiClientErrorKind.connection
              : AiClientErrorKind.configuration,
        );
      } on Exception catch (error) {
        throw AiClientException('无法读取官方 AI 模型：$error', retryable: false);
      }
      throw const AiClientException(
        '没有可用的官方默认模型，请在账号页选择模型',
        retryable: false,
        kind: AiClientErrorKind.configuration,
      );
    }
    if (baseUrl.isEmpty || apiKey.isEmpty || model.isEmpty) {
      throw const AiClientException(
        'AI 配置错误：请先完成自定义 AI 配置',
        retryable: false,
        kind: AiClientErrorKind.configuration,
      );
    }

    return AiClientConfig(
      platform: platform,
      baseUrl: baseUrl.replaceAll(RegExp(r'/+$'), ''),
      apiKey: apiKey,
      model: model,
    );
  }

  Future<String> completeJson({
    required String systemPrompt,
    required String userPrompt,
    required int maxTokens,
    String? idempotencyKey,
    bool retryTransientFailures = true,
    bool requireJsonResponse = true,
  }) async {
    final config = await loadConfig();
    return completeJsonWithConfig(
      config: config,
      systemPrompt: systemPrompt,
      userPrompt: userPrompt,
      maxTokens: maxTokens,
      idempotencyKey: idempotencyKey,
      retryTransientFailures: retryTransientFailures,
      requireJsonResponse: requireJsonResponse,
    );
  }

  Future<String> completeJsonWithConfig({
    required AiClientConfig config,
    required String systemPrompt,
    required String userPrompt,
    required int maxTokens,
    String? idempotencyKey,
    bool retryTransientFailures = true,
    bool requireJsonResponse = true,
  }) async {
    final officialModel = config.officialModel;
    if (officialModel != null) {
      return _completeOfficialJson(
          officialModel,
          systemPrompt,
          userPrompt,
          maxTokens,
          idempotencyKey,
          retryTransientFailures,
          requireJsonResponse);
    }
    return _completeCustomJson(
      config: config,
      systemPrompt: systemPrompt,
      userPrompt: userPrompt,
      maxTokens: maxTokens,
    );
  }

  Future<String> _completeOfficialJson(
    OfficialAiModel model,
    String systemPrompt,
    String userPrompt,
    int maxTokens,
    String? idempotencyKey,
    bool retryTransientFailures,
    bool requireJsonResponse,
  ) async {
    final request = '官方 AI；model=${model.id}；platformId=${model.platformId}；'
        'systemChars=${systemPrompt.length}；userChars=${userPrompt.length}；'
        'max_completion_tokens=$maxTokens；response_format=${requireJsonResponse ? 'json_object' : 'default'}；'
        'messages=system,user';
    _requestStartedAt = DateTime.now();
    _responseReceivedAt = null;
    _requestEndpoint = '/api/ai/chat';
    _requestOutcome = 'requesting';
    try {
      final result = await const OfficialAiService().chatJson(
        model,
        systemPrompt: systemPrompt,
        userPrompt: '$userPrompt\n\n请仅返回一个有效的 JSON 对象。',
        maxCompletionTokens: maxTokens,
        idempotencyKey: idempotencyKey,
        retryTransientFailures: retryTransientFailures,
        requireJsonResponse: requireJsonResponse,
      );
      _responseReceivedAt = DateTime.now();
      _requestOutcome = 'response received';
      return _extractJson(result.content,
          completionDiagnostic:
              '$request；响应元数据=${jsonEncode(result.metadata)}');
    } on AiClientException catch (error) {
      _requestOutcome = 'responseFormat';
      throw AiClientException('官方 AI 请求失败：${error.message}',
          retryable: error.retryable,
          kind: error.kind,
          retryAfter: error.retryAfter);
    } on AppBackendException catch (error) {
      _requestOutcome = 'failed';
      throw AiClientException('官方 AI 请求失败：${error.message}；$request',
          retryable: error.retryable,
          kind: error.incompleteJson
              ? AiClientErrorKind.responseFormat
              : AiClientErrorKind.connection,
          retryAfter: error.retryAfter,
          gatewayDetails: error.gatewayDetails);
    } on Exception catch (error) {
      _requestOutcome = 'failed';
      throw AiClientException('官方 AI 请求失败：$error；$request', retryable: false);
    }
  }

  Future<String> _completeCustomJson({
    required AiClientConfig config,
    required String systemPrompt,
    required String userPrompt,
    required int maxTokens,
  }) async {
    final isAnthropic =
        config.platform == 'Claude' || config.baseUrl.contains('anthropic');
    final uri = Uri.parse(isAnthropic
        ? '${config.baseUrl}/messages'
        : '${config.baseUrl}/chat/completions');
    final headers = isAnthropic
        ? {
            'x-api-key': config.apiKey,
            'anthropic-version': '2023-06-01',
            'content-type': 'application/json',
          }
        : {
            'Authorization': 'Bearer ${config.apiKey}',
            'Content-Type': 'application/json',
          };

    final body = isAnthropic
        ? jsonEncode({
            'model': config.model,
            'max_tokens': maxTokens,
            'system': systemPrompt,
            'messages': [
              {'role': 'user', 'content': userPrompt}
            ]
          })
        : jsonEncode({
            'model': config.model,
            'temperature': 0,
            'max_tokens': maxTokens,
            'response_format': {'type': 'json_object'},
            'messages': [
              {'role': 'system', 'content': systemPrompt},
              {'role': 'user', 'content': userPrompt}
            ]
          });

    late final http.Response response;
    _requestStartedAt = DateTime.now();
    _responseReceivedAt = null;
    _requestEndpoint = uri.replace(query: null, fragment: null).toString();
    _requestOutcome = 'requesting';
    final ownedClient = _httpClient == null ? http.Client() : null;
    final client = _httpClient ?? ownedClient!;
    try {
      response = await client
          .post(uri, headers: headers, body: body)
          .timeout(_requestTimeout);
    } on TimeoutException {
      _requestOutcome = 'timeout';
      throw AiClientException(
        '无法连接 AI 接口：请求超时（75 秒），未收到 HTTP 响应；'
        'endpoint=${_requestEndpoint ?? 'unknown'}；请检查网络、代理或服务状态',
        retryable: true,
        kind: AiClientErrorKind.connection,
      );
    } on Object catch (error) {
      _requestOutcome = 'transportError: $error';
      throw AiClientException(
        '无法连接 AI 接口：未收到 HTTP 响应，因此没有 HTTP 状态码；'
        'runtime=${kIsWeb ? 'web' : 'native'}；'
        'endpoint=${_requestEndpoint ?? 'unknown'}；'
        '传输层原始错误=$error；'
        '请检查网络、DNS、TLS、代理或浏览器跨域策略。',
        retryable: true,
        kind: AiClientErrorKind.connection,
      );
    } finally {
      ownedClient?.close();
    }
    _responseReceivedAt = DateTime.now();
    _requestOutcome = 'http ${response.statusCode}';
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw AiClientException(
        'AI 服务端返回错误（HTTP ${response.statusCode}）：${_responseErrorDetail(response.body)}',
        retryable: AppBackendClient.isTransientStatus(response.statusCode) &&
            !AppBackendClient.isBalanceExhausted(
                response.statusCode, response.body),
        retryAfter:
            AppBackendClient.parseRetryAfter(response.headers['retry-after']),
        kind: AiClientErrorKind.serverResponse,
      );
    }

    late final Map<String, dynamic> data;
    try {
      data = jsonDecode(response.body) as Map<String, dynamic>;
    } on Object catch (error) {
      throw AiClientException(
        'AI 响应格式错误（HTTP ${response.statusCode}）：返回内容不是有效 JSON：$error；'
        '请求=${_requestSummary(config, systemPrompt, userPrompt, maxTokens)}；原始响应：'
        '${_responseErrorDetail(response.body)}',
        kind: AiClientErrorKind.responseFormat,
      );
    }
    final providerError = data['error'];
    if (providerError != null &&
        AppBackendClient.isBalanceExhausted(
            response.statusCode, '$providerError')) {
      throw const AiClientException('AI 服务余额不足或可用额度已用尽', retryable: false);
    }
    try {
      final content = isAnthropic
          ? _extractAnthropicContent(data)
          : _extractOpenAiContent(data);
      return _extractJson(
        content,
        completionDiagnostic: _completionDiagnostic(data, isAnthropic),
      );
    } on AiClientException catch (error) {
      throw AiClientException(
        '${error.message}（HTTP ${response.statusCode}）；'
        '请求=${_requestSummary(config, systemPrompt, userPrompt, maxTokens)}；'
        '原始响应：${_responseErrorDetail(response.body)}',
        retryable: error.retryable,
        kind: error.kind,
      );
    } on Object catch (error, stackTrace) {
      throw AiClientException(
        'AI 响应格式错误（HTTP ${response.statusCode}）：解析响应结构失败：$error；'
        '请求=${_requestSummary(config, systemPrompt, userPrompt, maxTokens)}；'
        '原始响应：${_responseErrorDetail(response.body)}；堆栈：$stackTrace',
        kind: AiClientErrorKind.responseFormat,
      );
    }
  }

  String? _safeGetString(SharedPreferences prefs, String key) {
    try {
      final value = prefs.get(key);
      return value is String ? value : null;
    } on Object {
      return null;
    }
  }

  String _responseErrorDetail(String body) {
    final trimmed = body.trim();
    if (trimmed.isEmpty) return '服务端没有提供响应正文';
    return trimmed.length > 1000
        ? '${trimmed.substring(0, 1000)}...（响应已截断）'
        : trimmed;
  }

  String _requestSummary(
    AiClientConfig config,
    String systemPrompt,
    String userPrompt,
    int maxTokens,
  ) {
    return 'platform=${config.platform},model=${config.model},'
        'systemChars=${systemPrompt.length},userChars=${userPrompt.length},'
        'maxTokens=$maxTokens';
  }

  String _completionDiagnostic(
    Map<String, dynamic> data,
    bool isAnthropic,
  ) {
    if (isAnthropic) {
      return 'stop_reason=${data['stop_reason']?.toString() ?? '未知'}';
    }
    final choices = data['choices'];
    if (choices is! List<dynamic> || choices.isEmpty) return 'finish_reason=未知';
    final first = choices.first;
    if (first is! Map<String, dynamic>) return 'finish_reason=未知';
    return 'finish_reason=${first['finish_reason']?.toString() ?? '未知'}';
  }

  String _extractOpenAiContent(Map<String, dynamic> data) {
    final choices = data['choices'];
    if (choices == null) {
      throw const AiClientException('AI 响应格式错误：响应缺少 choices 字段');
    }
    if (choices is! List<dynamic>) {
      throw const AiClientException('AI 响应格式错误：choices 字段不是数组');
    }
    if (choices.isEmpty) {
      throw const AiClientException('AI 响应格式错误：AI 未返回结果');
    }
    final first = choices.first;
    if (first is! Map<String, dynamic>) {
      throw const AiClientException('AI 响应格式错误：choices[0] 不是对象');
    }
    final message = first['message'];
    if (message is! Map<String, dynamic>) {
      throw const AiClientException(
        'AI 响应格式错误：choices[0].message 缺失或不是对象',
      );
    }
    final content = message['content']?.toString().trim();
    if (content == null || content.isEmpty) {
      final finishReason = first['finish_reason']?.toString() ?? '未知';
      final reasoningContent = message['reasoning_content']?.toString().trim();
      throw AiClientException(
        'AI 响应格式错误：choices[0].message.content 为空；'
        'finish_reason=$finishReason；'
        'reasoning_content=${reasoningContent?.isNotEmpty == true ? '存在' : '不存在'}',
      );
    }
    return content;
  }

  String _extractAnthropicContent(Map<String, dynamic> data) {
    final content = data['content'];
    if (content == null) {
      throw const AiClientException('AI 响应格式错误：响应缺少 content 字段');
    }
    if (content is! List<dynamic>) {
      throw const AiClientException('AI 响应格式错误：content 字段不是数组');
    }
    if (content.isEmpty) {
      throw const AiClientException('AI 响应格式错误：AI 未返回结果');
    }
    final first = content.first;
    if (first is! Map<String, dynamic>) {
      throw const AiClientException('AI 响应格式错误：content[0] 不是对象');
    }
    final text = first['text']?.toString().trim();
    if (text == null || text.isEmpty) {
      throw const AiClientException('AI 响应格式错误：content[0].text 为空');
    }
    return text;
  }

  String _extractJson(
    String content, {
    required String completionDiagnostic,
  }) {
    final match = RegExp(r'\{[\s\S]*\}').firstMatch(content);
    if (match == null) {
      throw AiClientException(
        'AI 响应未完成或格式错误：返回内容没有形成完整 JSON；'
        '$completionDiagnostic；模型内容：${_responseErrorDetail(content)}',
        retryable: false,
        kind: AiClientErrorKind.responseFormat,
      );
    }
    final jsonText = match.group(0)!;
    try {
      final decoded = jsonDecode(jsonText);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('JSON 顶层不是对象');
      }
    } on Object catch (error) {
      throw AiClientException(
        'AI 响应未完成或格式错误：模型返回的 JSON 无法解析：$error；'
        '$completionDiagnostic；'
        '模型内容：${_responseErrorDetail(content)}',
        retryable: false,
        kind: AiClientErrorKind.responseFormat,
      );
    }
    return jsonText;
  }
}

class AiClientConfig {
  const AiClientConfig({
    required this.platform,
    required this.baseUrl,
    required this.apiKey,
    required this.model,
  }) : officialModel = null;

  AiClientConfig.official(OfficialAiModel selected)
      : platform = '官方 AI',
        baseUrl = '',
        apiKey = '',
        model = selected.id,
        officialModel = selected;

  final String platform;
  final String baseUrl;
  final String apiKey;
  final String model;
  final OfficialAiModel? officialModel;
}

enum AiClientErrorKind {
  configuration,
  connection,
  serverResponse,
  responseFormat,
}

class AiClientException implements Exception {
  const AiClientException(
    this.message, {
    this.retryable = true,
    this.kind = AiClientErrorKind.serverResponse,
    this.retryAfter,
    this.gatewayDetails,
  });

  final String message;
  final bool retryable;
  final AiClientErrorKind kind;
  final Duration? retryAfter;
  final String? gatewayDetails;

  @override
  String toString() => message;
}
