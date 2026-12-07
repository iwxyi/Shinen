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

  Future<String> chat(OfficialAiModel model, String message) async {
    final response = await _backend.post(
      '/api/ai/chat',
      authenticated: true,
      extraHeaders: {'Idempotency-Key': const Uuid().v4()},
      timeout: const Duration(seconds: 75),
      body: {
        'appId': (await _authenticatedSession()).appId,
        'model': model.id,
        if (model.platformId != null) 'platformId': model.platformId,
        if (model.providerCode != null) 'providerCode': model.providerCode,
        'message': message,
        'stream': false,
      },
    );
    final content = response['content'];
    if (content is! String || content.trim().isEmpty) {
      throw const FormatException('官方 AI 返回内容为空');
    }
    return content;
  }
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
