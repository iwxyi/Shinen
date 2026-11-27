import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../models/app_auth_session.dart';
import '../repositories/app_auth_repository.dart';
import 'app_auth_service.dart';
import 'app_backend_client.dart';

class OfficialAiService {
  const OfficialAiService();

  static const _modelKey = 'ai.officialModel';
  static const _backend = AppBackendClient();

  static const _cacheDuration = Duration(minutes: 2);
  static final _cache =
      <String, ({DateTime expires, Future<Map<String, dynamic>> data})>{};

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
    final key = '$baseUrl:${session.appId}:${session.userId}:$path';
    final now = DateTime.now();
    _cache.removeWhere((_, entry) => !entry.expires.isAfter(now));
    final cached = _cache[key];
    if (!refresh && cached != null) return cached.data;
    final request = _backend.get(
      path,
      query: {'appId': session.appId, ...query},
      authenticated: true,
    );
    _cache[key] = (expires: now.add(_cacheDuration), data: request);
    try {
      return await request;
    } on Object {
      if (identical(_cache[key]?.data, request)) _cache.remove(key);
      rethrow;
    }
  }

  Future<List<OfficialAiModel>> loadModels({bool refresh = false}) async {
    final result = await _getCatalogData(
      '/api/ai/models',
      query: {'type': 'chat'},
      refresh: refresh,
    );
    final rows = result['data'] ?? result['models'];
    if (rows is! List) throw const FormatException('官方 AI 模型列表格式异常');
    final models = <String, OfficialAiModel>{};
    for (final row in rows) {
      if (row is Map && row['type'] != null && row['type'] != 'chat') continue;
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
          {bool refresh = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_modelKey);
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
    OfficialAiModel? defaultModel;
    if (models.isNotEmpty) {
      final preference = await _getCatalogData(
        '/api/ai/model-preference',
        refresh: refresh,
      );
      final id = preference['defaultModel'];
      final platform = preference['defaultPlatformId'];
      for (final model in models) {
        if (model.id == id &&
            (platform == null || model.platformId == platform)) {
          defaultModel = model;
          break;
        }
      }
    }
    return (
      model: defaultModel,
      followsDefault: true,
      selectionUnavailable: saved != null
    );
  }

  Future<OfficialAiModel?> resolveModel(List<OfficialAiModel> models) async =>
      (await resolveSelection(models)).model;

  Future<void> saveModel(OfficialAiModel? model) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = model == null
        ? await prefs.remove(_modelKey)
        : await prefs.setString(_modelKey, model.key);
    if (!saved) throw StateError('无法保存模型偏好');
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
