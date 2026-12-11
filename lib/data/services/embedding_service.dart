import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'local_embedding_service.dart';
import 'ai_cpu_background.dart';

import 'package:http/http.dart' as http;
import 'package:trace_stone/data/repositories/sync_preferences.dart';

import '../models/ai_embedding.dart';
import 'ai_backend_preference.dart';
import 'official_ai_service.dart';
import '../repositories/app_auth_repository.dart';
import 'ai_client_service.dart';
import 'app_backend_client.dart';

class EmbeddingService {
  const EmbeddingService();

  static const modelId = 'local-hashing-embedding';
  static const modelVersion = 'v1';
  static const dimensions = 128;
  static const _platformKey = 'ai.platform';
  static const _baseUrlKey = 'ai.baseUrl';
  static const _apiKeyKey = 'ai.apiKey';
  static const _embeddingUseChatConfigKey = 'ai.embeddingUseChatConfig';
  static const _embeddingPlatformKey = 'ai.embeddingPlatform';
  static const _embeddingBaseUrlKey = 'ai.embeddingBaseUrl';
  static const _embeddingApiKeyKey = 'ai.embeddingApiKey';
  static const _embeddingModelKey = 'ai.embeddingModel';
  static const _embeddingRemoteAvailableKey = 'ai.embeddingRemoteAvailable';
  static const _defaultEmbeddingModel = 'text-embedding-3-small';

  Future<EmbeddingModelSignature> currentTargetSignature() async {
    final prefs = await SharedPreferences.getInstance();
    final official = await _officialModel(prefs);
    if (official != null) {
      return EmbeddingModelSignature(
          modelId: official.id, modelVersion: _officialVersion(official));
    }
    final config = await _loadRemoteConfig(prefs);
    if (config == null) return localSignature;
    return EmbeddingModelSignature(
        modelId: config.model, modelVersion: 'remote');
  }

  String _officialVersion(OfficialAiModel model) =>
      'official:${model.platformId}:${model.providerCode}';

  Future<OfficialAiModel?> _officialModel(SharedPreferences prefs) async {
    if (AiBackendPreference.read(prefs) != AiBackendPreference.official) {
      return null;
    }
    if (await const AppAuthRepository().loadSession(allowExpired: true) ==
        null) {
      return null;
    }
    const service = OfficialAiService();
    final models = await service.loadModels(type: 'embedding');
    final selected = await service.resolveModel(models, type: 'embedding');
    if (selected == null) {
      throw const AiClientException('请在账号页面选择可用的向量模型', retryable: false);
    }
    return selected;
  }

  Future<({String baseUrl, String apiKey, String model})?> _loadRemoteConfig(
    SharedPreferences prefs,
  ) async {
    if (AiBackendPreference.read(prefs) == AiBackendPreference.official) {
      return null;
    }
    final remoteAvailable = _safeGetBool(prefs, _embeddingRemoteAvailableKey);
    if (remoteAvailable == false) return null;
    final useChatConfig =
        _safeGetBool(prefs, _embeddingUseChatConfigKey) ?? true;
    final platform = useChatConfig
        ? _safeGetString(prefs, _platformKey) ?? 'OpenAI'
        : _safeGetString(prefs, _embeddingPlatformKey) ?? 'OpenAI';
    final baseUrlValue = useChatConfig
        ? _safeGetString(prefs, _baseUrlKey)
        : _safeGetString(prefs, _embeddingBaseUrlKey) ??
            _safeGetString(prefs, _baseUrlKey);
    final apiKeyValue = useChatConfig
        ? _safeGetString(prefs, _apiKeyKey)
        : _safeGetString(prefs, _embeddingApiKeyKey) ??
            _safeGetString(prefs, _apiKeyKey);
    final baseUrl = (baseUrlValue ?? '').trim();
    final apiKey = (apiKeyValue ?? '').trim();
    final model =
        (_safeGetString(prefs, _embeddingModelKey) ?? _defaultEmbeddingModel)
            .trim();
    if (_platformDoesNotSupportEmbeddings(platform, baseUrl)) {
      await prefs.setBool(_embeddingRemoteAvailableKey, false);
      return null;
    }
    if (baseUrl.isEmpty || apiKey.isEmpty || model.isEmpty) {
      return null;
    }
    return (baseUrl: baseUrl, apiKey: apiKey, model: model);
  }

  static const localSignature = EmbeddingModelSignature(
    modelId: modelId,
    modelVersion: modelVersion,
    dimensions: dimensions,
  );

  Future<AiEmbeddingResult> embedForAi(String text) async {
    final prefs = await SharedPreferences.getInstance();
    final OfficialAiModel? official;
    try {
      official = await _officialModel(prefs);
    } on AppBackendException catch (error) {
      throw AiClientException('无法读取官方向量模型：${error.message}',
          retryable: error.retryable, retryAfter: error.retryAfter);
    }
    if (official != null) {
      final normalized = text.replaceAll(RegExp(r'\s+'), ' ').trim();
      try {
        final vector =
            await const OfficialAiService().embeddings(official, normalized);
        _normalize(vector);
        return AiEmbeddingResult(
            modelId: official.id,
            modelVersion: _officialVersion(official),
            dimensions: vector.length,
            vector: vector,
            textHash: _hash(normalized).toRadixString(16));
      } on AppBackendException catch (error) {
        throw AiClientException('官方向量生成失败：${error.message}',
            retryable: error.retryable, retryAfter: error.retryAfter);
      } on FormatException catch (error) {
        throw AiClientException('官方向量生成失败：$error');
      }
    }
    final config = await _loadRemoteConfig(prefs);
    if (config == null) {
      if (!kIsWeb) return embed(text);
      final result =
          await runAiCpuTask({'operation': 'localEmbedding', 'text': text});
      final data = result as Map<String, dynamic>;
      return AiEmbeddingResult(
          modelId: data['modelId'] as String,
          modelVersion: data['modelVersion'] as String,
          dimensions: data['dimensions'] as int,
          vector: (data['vector'] as List)
              .map((v) => (v as num).toDouble())
              .toList(),
          textHash: data['textHash'] as String);
    }
    try {
      final result = await _embedRemote(text, config);
      await prefs.setBool(_embeddingRemoteAvailableKey, true);
      return result;
    } on AiClientException catch (error) {
      throw AiClientException(
        '向量生成失败：${error.message}',
        retryable: error.retryable,
        kind: error.kind,
        retryAfter: error.retryAfter,
      );
    } on Object catch (error) {
      throw AiClientException('向量生成失败：$error');
    }
  }

  AiEmbeddingResult embed(String text) =>
      const LocalEmbeddingService().embed(text);

  String textHashFor(String text) =>
      _hash(text.replaceAll(RegExp(r'\s+'), ' ').trim()).toRadixString(16);

  Future<AiEmbeddingResult> _embedRemote(
    String text,
    ({String baseUrl, String apiKey, String model}) config,
  ) async {
    final (:baseUrl, :apiKey, :model) = config;
    final normalized = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final uri =
        Uri.parse('${baseUrl.replaceAll(RegExp(r'/+$'), '')}/embeddings');
    final response = await http
        .post(
          uri,
          headers: {
            'Authorization': 'Bearer $apiKey',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'model': model,
            'input': normalized,
          }),
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      if (AppBackendClient.isBalanceExhausted(
          response.statusCode, response.body)) {
        throw AiClientException(
          '向量服务余额不足或可用额度已用尽（HTTP ${response.statusCode}）',
          retryable: false,
        );
      }
      if (response.statusCode == 404 || response.statusCode == 405) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_embeddingRemoteAvailableKey, false);
      }
      throw AiClientException(
        '向量请求失败：HTTP ${response.statusCode}',
        retryable: AppBackendClient.isTransientStatus(response.statusCode),
        retryAfter:
            AppBackendClient.parseRetryAfter(response.headers['retry-after']),
      );
    }
    final data = jsonDecode(response.body);
    if (data is! Map<String, dynamic>) {
      throw const AiClientException('向量响应格式异常');
    }
    final providerError = data['error'];
    if (providerError != null &&
        AppBackendClient.isBalanceExhausted(
            response.statusCode, '$providerError')) {
      throw const AiClientException('向量服务余额不足或可用额度已用尽', retryable: false);
    }
    final items = data['data'];
    if (items is! List || items.isEmpty) {
      throw const AiClientException('向量响应为空');
    }
    final first = items.first;
    if (first is! Map<String, dynamic>) {
      throw const AiClientException('向量响应格式异常');
    }
    final rawVector = first['embedding'];
    if (rawVector is! List || rawVector.isEmpty) {
      throw const AiClientException('向量结果为空');
    }
    final vector = rawVector
        .map((value) => value is num ? value.toDouble() : null)
        .whereType<double>()
        .toList();
    if (vector.isEmpty) {
      throw const AiClientException('向量结果为空');
    }
    _normalize(vector);
    return AiEmbeddingResult(
      modelId: model,
      modelVersion: 'remote',
      dimensions: vector.length,
      vector: vector,
      textHash: _hash(normalized).toRadixString(16),
    );
  }

  bool? _safeGetBool(SharedPreferences prefs, String key) {
    try {
      final value = prefs.get(key);
      return value is bool ? value : null;
    } on Object {
      return null;
    }
  }

  bool _platformDoesNotSupportEmbeddings(String platform, String baseUrl) {
    final normalizedPlatform = platform.toLowerCase();
    final normalizedUrl = baseUrl.toLowerCase();
    return normalizedPlatform == 'claude' ||
        normalizedPlatform == 'deepseek' ||
        normalizedUrl.contains('anthropic') ||
        normalizedUrl.contains('deepseek');
  }

  String? _safeGetString(SharedPreferences prefs, String key) {
    try {
      final value = prefs.get(key);
      return value is String ? value : null;
    } on Object {
      return null;
    }
  }

  double cosineSimilarity(List<double> a, List<double> b) {
    final length = min(a.length, b.length);
    if (length == 0) return 0;
    var dot = 0.0;
    var aNorm = 0.0;
    var bNorm = 0.0;
    for (var index = 0; index < length; index++) {
      dot += a[index] * b[index];
      aNorm += a[index] * a[index];
      bNorm += b[index] * b[index];
    }
    if (aNorm == 0 || bNorm == 0) return 0;
    return dot / (sqrt(aNorm) * sqrt(bNorm));
  }

  void _normalize(List<double> vector) {
    var norm = 0.0;
    for (final value in vector) {
      norm += value * value;
    }
    if (norm == 0) return;
    final divisor = sqrt(norm);
    for (var index = 0; index < vector.length; index++) {
      vector[index] = vector[index] / divisor;
    }
  }

  int _hash(String text) {
    var hash = 0x811c9dc5;
    for (final codeUnit in text.codeUnits) {
      hash ^= codeUnit;
      hash = (hash * 0x01000193) & 0x7fffffff;
    }
    return hash;
  }
}

class EmbeddingModelSignature {
  const EmbeddingModelSignature({
    required this.modelId,
    required this.modelVersion,
    this.dimensions,
  });

  final String modelId;
  final String modelVersion;
  final int? dimensions;

  bool matches(AiEmbedding embedding) {
    return embedding.modelId == modelId &&
        embedding.modelVersion == modelVersion &&
        (dimensions == null || embedding.dimensions == dimensions);
  }

  String get label => dimensions == null
      ? '$modelId/$modelVersion'
      : '$modelId/$modelVersion/${dimensions}d';
}
