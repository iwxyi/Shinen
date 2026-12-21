import 'dart:convert';

import 'package:trace_stone/data/repositories/sync_preferences.dart';

import '../models/app_auth_session.dart';
import '../models/app_user_profile.dart';
import '../repositories/app_auth_repository.dart';
import 'app_backend_client.dart';
import 'app_auth_service.dart';

class AppAccountSnapshot {
  const AppAccountSnapshot({
    required this.session,
    required this.profile,
    required this.memberStatus,
    this.remoteError = '',
  });

  final AppAuthSession? session;
  final AppUserProfile? profile;
  final AppMemberStatus? memberStatus;
  final String remoteError;

  bool get hasRemoteProfile => profile != null;
}

class AppAccountService {
  const AppAccountService({
    AppBackendClient? client,
  }) : _client = client ?? const AppBackendClient();

  final AppBackendClient _client;

  String _profileKey(AppAuthSession session, String baseUrl) =>
      'account.profile.$baseUrl.${session.appId}.${session.userId}';

  Future<AppUserProfile?> cachedProfile(AppAuthSession session) async {
    final prefs = await SharedPreferences.getInstance();
    final baseUrl = await const AppAuthRepository().loadBaseUrl();
    try {
      final raw = prefs.getString(_profileKey(session, baseUrl));
      if (raw == null) return null;
      final data = jsonDecode(raw);
      return data is Map<String, dynamic>
          ? AppUserProfile.fromJson(data)
          : null;
    } on Object {
      return null;
    }
  }

  Future<AppUserProfile?> refreshProfile(AppAuthSession session) async {
    final baseUrl = await const AppAuthRepository().loadBaseUrl();
    final data = await _client.get('/api/user/profile', authenticated: true);
    return _cacheProfile(session, baseUrl, data);
  }

  Future<AppUserProfile?> _cacheProfile(
    AppAuthSession session,
    String baseUrl,
    Map<String, dynamic> data,
  ) async {
    final profile = AppUserProfile.fromJson(data);
    if (profile == null || profile.id != session.userId) return null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_profileKey(session, baseUrl), jsonEncode(data));
    return profile;
  }

  Future<num> loadAiPoints(AppAuthSession session) async {
    final data = await _client.get(
      '/api/ai/points',
      authenticated: true,
      query: {'appId': session.appId},
    );
    final balance = data['balancePoints'];
    if (balance is! num || !balance.isFinite) {
      throw const FormatException('无效的 AI 点数余额');
    }
    return balance;
  }

  Future<({List<Map<String, dynamic>> items, bool hasMore})> loadAiTransactions(
    AppAuthSession session,
    int page,
  ) async {
    final data = await _client.get(
      '/api/ai/points/transactions',
      authenticated: true,
      query: {'appId': session.appId, 'page': page, 'size': 20},
    );
    final content = data['content'];
    if (content is! List || data['last'] is! bool) {
      throw const FormatException('无效的 AI 点数明细');
    }
    return (
      items: content.cast<Map<String, dynamic>>().toList(),
      hasMore: data['last'] == false,
    );
  }

  Future<AppAccountSnapshot> loadSnapshot() async {
    final session = await const AppAuthService().restoreSession();
    if (session == null || !session.isValid) {
      return const AppAccountSnapshot(
        session: null,
        profile: null,
        memberStatus: null,
      );
    }
    var profile = await cachedProfile(session);
    AppMemberStatus? memberStatus;
    var remoteError = '';
    try {
      profile = await refreshProfile(session) ?? profile;
    } on Object catch (error) {
      remoteError = error.toString();
    }
    try {
      memberStatus = await loadMemberStatus(session);
    } on Object catch (error) {
      remoteError = [
        if (remoteError.isNotEmpty) remoteError,
        error.toString(),
      ].join('\n');
    }
    final currentSession = await const AppAuthRepository().loadSession();
    if (currentSession == null ||
        !currentSession.isValid ||
        currentSession.userId != session.userId ||
        currentSession.appId != session.appId) {
      return AppAccountSnapshot(
        session: null,
        profile: null,
        memberStatus: null,
        remoteError: remoteError,
      );
    }
    return AppAccountSnapshot(
      session: currentSession,
      profile: profile,
      memberStatus: memberStatus,
      remoteError: remoteError,
    );
  }

  Future<void> setPassword(String password) async {
    final value = password.trim();
    if (value.length < 6) {
      throw const AppBackendException('密码至少需要 6 位');
    }
    await _client.post(
      '/api/user/password/set',
      authenticated: true,
      body: {'password': value},
    );
  }

  Future<void> closeAccount({
    required AppAuthSession account,
    required String code,
  }) async {
    if (!RegExp(r'^[0-9]{6}$').hasMatch(code)) {
      throw const AppBackendException('请输入 6 位短信验证码');
    }
    const repository = AppAuthRepository();
    final baseUrl = await repository.loadBaseUrl();
    final session = await const AppAuthService().restoreSession();
    if (session == null ||
        session.userId != account.userId ||
        session.appId != account.appId ||
        await repository.loadBaseUrl() != baseUrl) {
      throw const AppBackendException('登录信息已变更，请重新打开注销窗口');
    }
    // Bind the destructive request to the verified session without a 401 retry.
    await _client.post(
      '/api/user/close-account',
      extraHeaders: {'Authorization': 'Bearer ${session.token}'},
      body: {'code': code},
    );
    final current = await repository.loadSession(allowExpired: true);
    if (current?.userId == session.userId &&
        current?.appId == session.appId &&
        await repository.loadBaseUrl() == baseUrl) {
      await repository.clearSession();
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_profileKey(session, baseUrl));
  }

  Future<AppUserProfile?> updateProfile({
    required String nickname,
  }) async {
    final value = nickname.trim();
    if (value.length > 24) {
      throw const AppBackendException('昵称最多 24 个字');
    }
    const repository = AppAuthRepository();
    final session = await repository.requireSession();
    final baseUrl = await repository.loadBaseUrl();
    final data = await _client.put(
      '/api/user/profile',
      authenticated: true,
      body: {
        'nickname': value,
      },
    );
    return _cacheProfile(session, baseUrl, data);
  }

  Future<AppMemberStatus> loadMemberStatus(AppAuthSession session) async {
    final data = await _client.get(
      '/api/member/status',
      authenticated: true,
      query: {
        'appId': session.appId,
        'userId': session.userId,
      },
    );
    return AppMemberStatus.fromJson(data);
  }

  Future<Uri> createPurchaseSession() async {
    const repository = AppAuthRepository();
    final session = await const AppAuthService().restoreSession();
    if (session == null) throw const AppBackendException('请先登录');
    final baseUrl = await repository.loadBaseUrl();
    final data = await _client.post(
      '/api/purchase/session',
      authenticated: true,
      body: {'appId': session.appId},
    );
    final current = await repository.loadSession();
    if (current?.userId != session.userId ||
        current?.appId != session.appId ||
        await repository.loadBaseUrl() != baseUrl) {
      throw const AppBackendException('登录信息已变更，请重试');
    }
    final base = Uri.parse(baseUrl);
    final path =
        Uri.tryParse(data['url'] is String ? data['url'] as String : '');
    final expiresIn = data['expiresIn'];
    if (path == null ||
        path.hasScheme ||
        path.hasAuthority ||
        !path.path.startsWith('/') ||
        path.fragment.isEmpty ||
        expiresIn is! int ||
        expiresIn <= 0) {
      throw const AppBackendException('官方商城返回的购买链接无效');
    }
    final url = base.resolveUri(path);
    if (url.origin != base.origin || url.userInfo.isNotEmpty) {
      throw const AppBackendException('官方商城返回的购买链接无效');
    }
    return url;
  }
}
