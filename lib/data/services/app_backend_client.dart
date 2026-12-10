import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/app_auth_session.dart';
import 'app_auth_service.dart';
import '../repositories/app_auth_repository.dart';

class AppBackendClient {
  const AppBackendClient({
    AppAuthRepository? repository,
    http.Client? client,
  })  : _repository = repository ?? const AppAuthRepository(),
        _client = client;

  final AppAuthRepository _repository;
  final http.Client? _client;

  Future<Map<String, dynamic>> get(
    String path, {
    Map<String, Object?> query = const {},
    bool authenticated = false,
  }) async {
    return _request(
      'GET',
      path,
      query: query,
      authenticated: authenticated,
    );
  }

  Future<Map<String, dynamic>> post(
    String path, {
    Map<String, Object?> body = const {},
    bool authenticated = false,
    Map<String, String> extraHeaders = const {},
    Duration timeout = const Duration(seconds: 15),
  }) async {
    return _request(
      'POST',
      path,
      body: body,
      authenticated: authenticated,
      extraHeaders: extraHeaders,
      timeout: timeout,
    );
  }

  /// Retry only explicitly transient AI POST failures. Reuse the idempotency
  /// key for every attempt so a lost upstream response cannot duplicate work.
  Future<Map<String, dynamic>> postWithRetry(
    String path, {
    required Map<String, Object?> body,
    required String idempotencyKey,
    bool authenticated = false,
    int maxRetries = 5,
    Duration timeout = const Duration(seconds: 75),
  }) async {
    for (var attempt = 0;; attempt++) {
      try {
        return await post(path,
            body: body,
            authenticated: authenticated,
            extraHeaders: {'Idempotency-Key': idempotencyKey},
            timeout: timeout);
      } on AppBackendException catch (error) {
        if (!error.retryable || attempt >= maxRetries) rethrow;
        final delay = error.retryAfter ?? _retryDelay(attempt);
        await Future<void>.delayed(delay);
      }
    }
  }

  static Duration _retryDelay(int attempt) {
    final seconds = 5 * (1 << attempt.clamp(0, 4));
    final jitter = Random().nextInt((seconds ~/ 4) + 1);
    return Duration(seconds: seconds + jitter);
  }

  Future<Map<String, dynamic>> put(
    String path, {
    Map<String, Object?> body = const {},
    bool authenticated = false,
  }) async {
    return _request(
      'PUT',
      path,
      body: body,
      authenticated: authenticated,
    );
  }

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?> body = const {},
    bool authenticated = false,
    Map<String, String> extraHeaders = const {},
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final client = _client ?? http.Client();
    final shouldCloseClient = _client == null;
    try {
      final baseUrl = await _repository.loadBaseUrl();
      final uri = Uri.parse('$baseUrl$path').replace(
        queryParameters: _queryParameters(query),
      );
      final auth = AppAuthService(repository: _repository, client: client);
      var session = authenticated ? await auth.restoreSession() : null;
      if (authenticated && session == null) {
        throw const AppBackendException('登录暂不可用，请重试或重新登录');
      }
      final headers = {...extraHeaders, ..._headers(session)};
      var response = await _send(
        client,
        method,
        uri,
        headers: headers,
        body: body,
      ).timeout(timeout);
      if (response.statusCode == 401 &&
          session != null &&
          session.refreshToken.isNotEmpty) {
        final current = await _repository.loadSession(allowExpired: true);
        final refreshed = current?.token != session.token
            ? (current?.isValid == true ? current : null)
            : await auth.restoreSession(forceRefresh: true);
        if (refreshed != null && refreshed.isValid) {
          session = refreshed;
          response = await _send(client, method, uri,
                  headers: {...extraHeaders, ..._headers(session)}, body: body)
              .timeout(timeout);
        } else {
          throw const AppBackendException('登录续期失败，请重试或重新登录');
        }
      }
      if (response.statusCode == 401 && session != null) {
        if (session.refreshToken.isEmpty) {
          final current = await _repository.loadSession();
          if (current?.token == session.token) await _repository.clearSession();
        }
        throw const AppBackendException('登录已过期，请重新登录');
      }
      late final Map<String, dynamic> decoded;
      try {
        decoded = _decodeResponse(response.body);
      } on AppBackendException {
        if (response.statusCode < 200 || response.statusCode >= 300) {
          throw _responseException(path, response, const {});
        }
        if (path == '/api/ai/chat') {
          throw AppBackendException(
            '官方 AI 网关响应格式异常（HTTP ${response.statusCode}）',
            retryable: true,
            retryAfter: parseRetryAfter(response.headers['retry-after']),
          );
        }
        rethrow;
      }
      final httpSuccess =
          response.statusCode >= 200 && response.statusCode < 300;
      final code = decoded['code'];
      if (!httpSuccess || (code != null && code != 0 && code != 200)) {
        throw _responseException(path, response, decoded);
      }
      final data = decoded['data'];
      if (data is Map<String, dynamic>) return data;
      return const {};
    } on AppBackendException {
      rethrow;
    } on TimeoutException catch (error) {
      throw AppBackendException('网络请求超时：$error', retryable: true);
    } on http.ClientException catch (error) {
      if (kIsWeb) {
        throw AppBackendException('网络请求失败：浏览器无法访问后端，请检查后端 CORS 配置和地址。$error',
            retryable: true);
      }
      throw AppBackendException('网络请求失败：$error', retryable: true);
    } on AppAuthRequiredException catch (error) {
      throw AppBackendException(error.message);
    } on FormatException {
      rethrow;
    } on Object catch (error) {
      throw AppBackendException('网络请求失败：$error');
    } finally {
      if (shouldCloseClient) client.close();
    }
  }

  Future<http.Response> _send(
    http.Client client,
    String method,
    Uri uri, {
    required Map<String, String> headers,
    required Map<String, Object?> body,
  }) {
    switch (method) {
      case 'GET':
        return client.get(uri, headers: headers);
      case 'POST':
        return client.post(uri, headers: headers, body: jsonEncode(body));
      case 'PUT':
        return client.put(uri, headers: headers, body: jsonEncode(body));
      default:
        throw AppBackendException('不支持的请求方法：$method');
    }
  }

  Map<String, String> _headers(AppAuthSession? session) {
    return {
      'Content-Type': 'application/json',
      if (session != null) 'Authorization': 'Bearer ${session.token}',
    };
  }

  Map<String, String>? _queryParameters(Map<String, Object?> query) {
    final values = <String, String>{};
    for (final entry in query.entries) {
      final value = entry.value;
      if (value == null) continue;
      final text = value.toString();
      if (text.isEmpty) continue;
      values[entry.key] = text;
    }
    return values.isEmpty ? null : values;
  }

  Map<String, dynamic> _decodeResponse(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) return decoded;
    } on Object {
      // Fall through to a generic error below.
    }
    throw const AppBackendException('后端响应格式异常');
  }

  static bool isTransientStatus(int statusCode) =>
      statusCode == 408 ||
      statusCode == 429 ||
      (statusCode >= 500 && statusCode < 600);

  AppBackendException _responseException(
    String path,
    http.Response response,
    Map<String, dynamic> body,
  ) {
    final status = response.statusCode;
    final code = body['code'];
    final message = _responseMessage(body, status);
    var retryable = isTransientStatus(status);
    if (path == '/api/ai/chat') {
      final httpSuccess = status >= 200 && status < 300;
      final backendStatus = int.tryParse('$code');
      final explicitClientError = backendStatus != null &&
          backendStatus >= 400 &&
          backendStatus < 500 &&
          !isTransientStatus(backendStatus);
      // The gateway uses HTTP 400 for some opaque provider failures.
      final providerFailure = (httpSuccess || status == 400) &&
          (!explicitClientError || backendStatus == 400) &&
          RegExp(r'^[a-z][a-z0-9._-]*\s*调用失败$', caseSensitive: false)
              .hasMatch(message);
      const permanentMessages = {
        '请先登录以使用官方 AI',
        '登录已过期',
        '余额不足',
        '点数不足',
        '模型配置无效',
      };
      retryable = retryable ||
          (httpSuccess &&
              !explicitClientError &&
              !permanentMessages.contains(message)) ||
          providerFailure;
      return AppBackendException(
        '$message（HTTP $status${code == null ? '' : '，code=$code'}）',
        retryable: retryable,
        retryAfter: parseRetryAfter(response.headers['retry-after']),
      );
    }
    return AppBackendException(
      message,
      retryable: retryable,
      retryAfter: parseRetryAfter(response.headers['retry-after']),
    );
  }

  static Duration? parseRetryAfter(String? value) {
    if (value == null || value.trim().isEmpty) return null;
    final seconds = int.tryParse(value.trim());
    if (seconds != null) return Duration(seconds: seconds.clamp(0, 300));
    // HTTP-date form: Sun, 06 Nov 1994 08:49:37 GMT.
    final match = RegExp(
            r'^[A-Za-z]{3}, (\d{1,2}) ([A-Za-z]{3}) (\d{4}) (\d{2}):(\d{2}):(\d{2}) GMT$')
        .firstMatch(value.trim());
    if (match == null) return null;
    const months = {
      'Jan': 1,
      'Feb': 2,
      'Mar': 3,
      'Apr': 4,
      'May': 5,
      'Jun': 6,
      'Jul': 7,
      'Aug': 8,
      'Sep': 9,
      'Oct': 10,
      'Nov': 11,
      'Dec': 12
    };
    final month = months[match.group(2)];
    if (month == null) return null;
    final date = DateTime.utc(
        int.parse(match.group(3)!),
        month,
        int.parse(match.group(1)!),
        int.parse(match.group(4)!),
        int.parse(match.group(5)!),
        int.parse(match.group(6)!));
    final remaining = date.difference(DateTime.now().toUtc());
    if (remaining.isNegative) return Duration.zero;
    return remaining > const Duration(minutes: 5)
        ? const Duration(minutes: 5)
        : remaining;
  }

  String _responseMessage(Map<String, dynamic> body, int statusCode) {
    final message = body['message'];
    if (message is String && message.trim().isNotEmpty) return message.trim();
    return '请求失败：$statusCode';
  }
}

class AppBackendException implements Exception {
  const AppBackendException(this.message,
      {this.retryable = false, this.retryAfter});

  final String message;
  final bool retryable;
  final Duration? retryAfter;

  @override
  String toString() => message;
}
