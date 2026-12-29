import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import '../../core/constants/retry_backoff.dart';
import '../../core/routing/app_routes.dart';
import '../../features/review/presentation/review_page.dart';
import '../models/ai_analysis_job.dart';
import '../models/diary_analysis_status.dart';
import '../models/diary_entry.dart';
import '../models/diary_insight.dart';
import '../models/period_summary.dart';
import '../models/narrative_thread.dart';
import '../repositories/ai_analysis_queue_bus.dart';
import '../repositories/ai_analysis_queue_repository.dart';
import '../repositories/ai_prompt_trace_repository.dart';
import '../repositories/app_auth_repository.dart';
import '../repositories/sync_preferences.dart';
import 'ai_backend_preference.dart';
import '../repositories/developer_settings_repository.dart';
import '../repositories/diary_change_bus.dart';
import '../repositories/diary_repository.dart';
import '../repositories/entry_summary_repository.dart';
import '../repositories/insight_repository.dart';
import '../repositories/memory_repository.dart';
import '../repositories/period_summary_repository.dart';
import 'ai_analysis_queue_runner.dart';
import 'ai_queue_storage.dart';
import 'ai_user_profile_service.dart';
import 'local_data_cleanup.dart';
import 'narrative_sample_service.dart';
import 'shinen_mcp_session_stub.dart'
    if (dart.library.js_interop) 'shinen_mcp_session_web.dart' as session_state;

class AppRuntimeInfo {
  static DateTime? _started;
  static void markStarted() {
    _started ??= DateTime.now().toUtc();
  }

  static Map<String, String?> get state => {
    'appStartedAt': _started?.toIso8601String(),
    'buildId': const bool.hasEnvironment('SHINEN_BUILD_ID')
        ? const String.fromEnvironment('SHINEN_BUILD_ID') : null,
    'builtAt': const bool.hasEnvironment('SHINEN_BUILT_AT')
        ? const String.fromEnvironment('SHINEN_BUILT_AT') : null,
  };
}

class ShinenMcpBridge extends ValueNotifier<String> {
  ShinenMcpBridge._() : super('未连接');

  static final instance = ShinenMcpBridge._();
  static const _developer = DeveloperSettingsRepository();
  static const _uuid = Uuid();
  static const _credentials = FlutterSecureSessionStore();
  static const _credentialsKey = 'shinen.developer.mcp.connection.v1';

  bool Function()? canAccess;
  final draftChecks = <Object, bool Function()>{};
  _BridgeSession? _session;
  int _connectionRevision = 0;
  Future<void>? _credentialChange;
  bool hasSavedPairing = false;
  bool get connected => _session != null;
  bool get canChangeAccess => _session?.paired == true;
  bool get canReconnectNow => _session?.retryTimer?.isActive == true;
  int? get port => _session?.port;
  bool get writable => _session?.dispatcher.writable ?? false;

  Future<void> connect({
    required int port,
    required String token,
    required bool writable,
    required NavigatorState navigator,
  }) async {
    if (port < 1 || port > 65535 || token.trim().isEmpty) {
      throw const FormatException('请输入端口和配对令牌');
    }
    if (canAccess?.call() != true ||
        !await _developer.isDeveloperModeEnabled()) {
      throw StateError('请在解锁后开启开发者模式');
    }
    await disconnect();
    if (!navigator.mounted ||
        canAccess?.call() != true ||
        !await _developer.isDeveloperModeEnabled()) return;
    final session = _BridgeSession(
      port: port,
      token: token.trim(),
      owner: _uuid.v4(),
      dispatcher: ShinenMcpTools(navigator: navigator, writable: writable),
    );
    _start(session);
  }

  Future<void> restore(NavigatorState? navigator) async {
    if (connected) {
      reconnectNow();
      return;
    }
    if (navigator == null ||
        canAccess?.call() != true ||
        !await _developer.isDeveloperModeEnabled()) return;
    if (connected || !navigator.mounted || canAccess?.call() != true) return;
    final revision = _connectionRevision;
    final tab = session_state.readMcpSession();
    Map<String, dynamic>? saved;
    try {
      await _credentialChange;
      final raw = await _credentials.read(_credentialsKey);
      if (raw != null)
        saved = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } on Object {
      value = '无法读取已保存的 MCP 配对';
    }
    if (revision != _connectionRevision ||
        connected ||
        !navigator.mounted ||
        canAccess?.call() != true) return;
    if (saved != null &&
        tab?['writable'] == false &&
        tab?['port'] == saved['port'] &&
        tab?['token'] == saved['token']) {
      saved['writable'] = false;
    }
    final remembered = saved != null;
    hasSavedPairing = remembered || tab?['token'] is String;
    saved ??= tab;
    if (saved == null) return;
    final port = saved['port'];
    final token = saved['token'];
    if (port is! int ||
        port < 1 ||
        port > 65535 ||
        token is! String ||
        token.isEmpty) return;
    final tabOwner = tab != null && tab['port'] == port ? tab['owner'] : null;
    final tabRevision =
        tab == null || tabOwner is! String ? null : tab['revision'];
    _start(_BridgeSession(
      port: port,
      token: token,
      owner: tabOwner is String ? tabOwner : _uuid.v4(),
      previousRevision: tabRevision is int ? tabRevision : null,
      dispatcher: ShinenMcpTools(
          navigator: navigator, writable: saved['writable'] == true),
    )..remembered = remembered);
  }

  void _start(_BridgeSession session) {
    _session = session;
    if (session.remembered) session.saveTab();
    value = '正在连接';
    unawaited(_listen(session));
  }

  Future<void> disconnect({bool forget = true}) async {
    _connectionRevision++;
    final session = _session;
    _session = null;
    session?.wakeRetry();
    session?.stopWatching?.call();
    if (forget) {
      hasSavedPairing = false;
      session_state.saveMcpSession(null);
    }
    value = '未连接';
    if (forget)
      await _changeCredentials(() async {
        try {
          await _credentials.delete(_credentialsKey);
        } on Object {
          hasSavedPairing = true;
          value = '连接已断开，无法清除本机配对凭据';
        }
      });
    if (session == null) return;
    try {
      await session.post('disconnect', {
        'reason': forget ? 'disabled' : 'access_unavailable',
      });
    } on Object {
      // A stopped bridge expires the browser's session automatically.
    } finally {
      session.client.close();
    }
  }

  Future<void> _listen(_BridgeSession session) async {
    var failures = 0;
    var probing = false;
    try {
      while (identical(session, _session)) {
        if (!await _developer.isDeveloperModeEnabled()) {
          await disconnect();
          return;
        }
        if (canAccess?.call() != true) {
          await disconnect(forget: false);
          return;
        }
        final Map<String, dynamic> call;
        try {
          call = await session.post('poll', {
            ...session.toolCatalog,
            'pageState': session_state.pageState,
            'runtime': AppRuntimeInfo.state,
            'wait': session.paired && failures == 0 && !probing,
          });
        } on Object catch (error) {
          if (error is! http.ClientException &&
              error is! TimeoutException &&
              error is! FormatException &&
              !(error is _McpBridgeHttpError && error.retryable)) rethrow;
          if (!identical(session, _session)) return;
          final ownerBusy = error is _McpBridgeHttpError && error.status == 409;
          // A suspended page may resume with an already expired long poll.
          // Probe immediately once, then use the normal outage backoff.
          if (error is TimeoutException && session.paired && failures == 0 && !probing) {
            probing = true;
            continue;
          }
          final delay = RetryBackoff.delayFor(++failures);
          final waiting = session.waitForRetry(delay);
          final next = DateTime.now().add(delay).toLocal();
          final clock = next.toIso8601String().substring(11, 19);
          final reason = ownerBusy ? '等待上一页面释放连接' : '等待本机桥接恢复';
          value = '$reason · $clock 重连';
          await waiting;
          if (ownerBusy && identical(session, _session) && session.remembered) {
            final writable = await _storedWritable(session);
            if (identical(session, _session) &&
                writable != session.dispatcher.writable) {
              session.setWritable(writable);
              session.saveTab();
            }
          }
          continue;
        }
        if (!identical(session, _session)) return;
        probing = false;
        failures = 0;
        session.stopWatching ??= session_state.watchConnection(reconnectNow);
        if (!session.paired && !session.remembered) await _remember(session);
        if (!identical(session, _session)) return;
        session.paired = true;
        _showConnected(session);
        if (call['id'] case final String id) {
          final name = call['name'] as String;
          final arguments = Map<String, dynamic>.from(call['arguments'] as Map);
          if (name == 'queue_status' && !session.readingQueue) {
            // The snapshot may wait on storage. Keep polling so the bridge
            // can still answer diagnostics. Never start a second snapshot.
            session.readingQueue = true;
            unawaited(_completeCall(session, id, name, arguments)
                .whenComplete(() => session.readingQueue = false));
          } else if (name == 'queue_status') {
            await _completeCall(session, id, name, arguments, busy: true);
          } else if (name == 'queue_wait') {
            unawaited(_completeCall(session, id, name, arguments));
          } else {
            await _completeCall(session, id, name, arguments);
          }
        }
      }
    } on Object catch (error) {
      if (!identical(session, _session)) return;
      _session = null;
      session.stopWatching?.call();
      session.client.close();
      value = '连接已断开 · ${error is _McpBridgeHttpError ? error.message : error}';
    }
  }

  void reconnectNow() {
    if (!canReconnectNow || canAccess?.call() != true) return;
    value = '正在重新连接';
    _session?.wakeRetry();
  }

  Future<Map<String, dynamic>> historyPage(int page) async {
    final session = _session;
    if (session == null ||
        !session.paired ||
        canAccess?.call() != true ||
        !await _developer.isDeveloperModeEnabled() ||
        !identical(session, _session)) {
      throw StateError('请在开发者模式连接 MCP 后查看调用记录');
    }
    return session.post('history', {'page': page});
  }

  Future<bool> _storedWritable(_BridgeSession session) async {
    try {
      final raw = await _credentials.read(_credentialsKey);
      final saved = raw == null ? null : jsonDecode(raw) as Map;
      return saved?['port'] == session.port &&
          saved?['token'] == session.token &&
          saved?['writable'] == true;
    } on Object {
      return false;
    }
  }

  void _showConnected(_BridgeSession session) {
    final mode = session.dispatcher.writable ? '可修改' : '只读';
    value = session.remembered ? '已连接 · $mode' : '已连接 · $mode · 无法保存配对';
  }

  Future<void> setWritable(bool writable) async {
    final session = _session;
    if (session == null ||
        !session.paired ||
        session.dispatcher.writable == writable) return;
    if (canAccess?.call() != true ||
        !await _developer.isDeveloperModeEnabled() ||
        !identical(session, _session)) return;
    if (!writable) session.setWritable(false);
    await _remember(session, writable: writable);
    if (!identical(session, _session)) return;
    if (writable && !session.remembered) {
      throw StateError('无法保存权限设置，MCP 保持只读');
    }
    if (writable) session.setWritable(true);
    session.saveTab();
    try {
      await session.post('tools', session.toolCatalog);
      if (identical(session, _session)) _showConnected(session);
    } on Object {
      // A regular poll also publishes the current catalog after reconnecting.
    }
    if (!session.remembered && identical(session, _session)) {
      throw StateError('本次连接已改为只读，无法保存权限设置');
    }
  }

  Future<void> _changeCredentials(Future<void> Function() change) {
    late final Future<void> pending;
    pending = (_credentialChange ?? Future<void>.value())
        .then((_) => change())
        .whenComplete(() {
      if (identical(_credentialChange, pending)) _credentialChange = null;
    });
    return _credentialChange = pending;
  }

  Future<void> _remember(_BridgeSession session, {bool? writable}) =>
      _changeCredentials(() async {
        if (!identical(session, _session)) return;
        try {
          await _credentials.write(
              _credentialsKey,
              jsonEncode({
                'port': session.port,
                'token': session.token,
                'writable': writable ?? session.dispatcher.writable,
              }));
          if (!identical(session, _session)) return;
          hasSavedPairing = true;
          session.remembered = true;
          session.saveTab();
        } on Object {
          if (writable == false && session.remembered) {
            try {
              await _credentials.delete(_credentialsKey);
            } on Object {
              // The status exposes the persistence failure.
            }
          }
          session.remembered = false;
          if (!identical(session, _session)) return;
          session.saveTab();
        }
      });

  Future<void> _completeCall(_BridgeSession session, String id, String name,
      Map<String, dynamic> args, {bool busy = false}) async {
    Map<String, Object> result;
    try {
      final developerEnabled = await _developer.isDeveloperModeEnabled();
      if (!identical(session, _session)) return;
      final writeAllowed =
          !session.dispatcher.isWriteTool(name) || await _storedWritable(session);
      if (!identical(session, _session)) return;
      if (!developerEnabled || canAccess?.call() != true) {
        result = ShinenMcpTools.error('拾年已锁定或关闭开发者模式');
      } else if (busy) {
        result = ShinenMcpTools.error('上一条队列状态查询尚未完成，请稍后再试');
      } else if (!writeAllowed) {
        result = ShinenMcpTools.error('MCP 当前为只读');
      } else {
        result = await session.dispatcher.call(name, args);
      }
      if (!identical(session, _session)) return;
      if (canAccess?.call() != true || !await _developer.isDeveloperModeEnabled()) {
        result = ShinenMcpTools.error('拾年已锁定或关闭开发者模式');
      }
    } on Object {
      if (name != 'queue_status' && name != 'queue_wait') rethrow;
      result = ShinenMcpTools.error('无法完成后台队列查询，请稍后再试');
    }
    if (!identical(session, _session)) return;
    try {
      await session.post('finish', {
        'id': id,
        'result': result,
      });
      if (name == 'app_reload' &&
          result['isError'] != true &&
          !draftChecks.values.any((check) => check())) {
        session_state.reloadMcpPage();
      }
    } on Object {
      // A lost acknowledgement does not replay a mutation.
    }
  }
}

class _BridgeSession {
  _BridgeSession({
    required this.port,
    required this.token,
    required this.owner,
    required this.dispatcher,
    int? previousRevision,
  }) : revision = (previousRevision ?? 0) + 1;

  final int port;
  final String token, owner;
  ShinenMcpTools dispatcher;
  final client = http.Client();
  bool remembered = false;
  bool paired = false;
  bool readingQueue = false;
  int revision;
  void Function()? stopWatching;
  Timer? retryTimer;
  Completer<void>? _retryWake;

  Future<void> waitForRetry(Duration delay) {
    final wake = _retryWake = Completer<void>();
    retryTimer = Timer(delay, wakeRetry);
    return wake.future;
  }

  void wakeRetry() {
    retryTimer?.cancel();
    retryTimer = null;
    _retryWake?.complete();
    _retryWake = null;
  }

  void setWritable(bool writable) {
    dispatcher =
        ShinenMcpTools(navigator: dispatcher.navigator, writable: writable);
    revision++;
  }

  Map<String, Object?> get toolCatalog => {
        'tools': dispatcher.specs,
        'revision': revision,
      };

  void saveTab() => session_state.saveMcpSession({
        'port': port,
        'owner': owner,
        'revision': revision,
        if (!remembered) 'token': token,
        if (!remembered) 'writable': dispatcher.writable,
      });

  Future<Map<String, dynamic>> post(String action,
      [Map<String, Object?> fields = const {}]) async {
    final response = await client
        .post(
          Uri.http('127.0.0.1:$port', '/bridge/$action'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'owner': owner, ...fields}),
        )
        .timeout(Duration(seconds: action == 'poll' ? 20 : 5));
    if (response.statusCode != 200) {
      throw _McpBridgeHttpError(
          response.statusCode,
          switch (response.statusCode) {
            401 => '配对令牌无效',
            409 => '端口已与另一页配对，或请求已过期',
            _ => '桥接进程返回 HTTP ${response.statusCode}',
          });
    }
    final payload = jsonDecode(utf8.decode(response.bodyBytes));
    if (payload is! Map<String, dynamic>) {
      throw const FormatException('本机桥接响应格式异常');
    }
    return payload;
  }
}

class _McpBridgeHttpError implements Exception {
  const _McpBridgeHttpError(this.status, this.message);
  final int status;
  final String message;
  bool get retryable =>
      status == 408 ||
      status == 409 ||
      status == 429 ||
      (status >= 500 && status <= 599);
}

class ShinenMcpTools {
  const ShinenMcpTools({this.navigator, required this.writable});

  final NavigatorState? navigator;
  final bool writable;
  static const _diaries = DiaryRepository();
  static const _summaries = EntrySummaryRepository();
  static const _insights = InsightRepository();
  static const _periods = PeriodSummaryRepository();
  static const _queue = AiAnalysisQueueRepository();
  static const _runner = AiAnalysisQueueRunner();
  static const _uuid = Uuid();
  static const _string = {'type': 'string'};
  static const _integer = {'type': 'integer', 'minimum': 0};
  static const _boolean = {'type': 'boolean'};
  static const _targets = {'type': 'array', 'items': _string, 'maxItems': 100};
  static const _kind = {
    'type': 'string',
    'enum': ['day', 'month', 'year']
  };
  static const _pages = {
    'today': AppRoutes.home,
    'review': AppRoutes.review,
    'profile': AppRoutes.profile,
    'companion': AppRoutes.companion,
    'search': AppRoutes.search,
    'queue': AppRoutes.aiTaskQueue,
    'settings': AppRoutes.settings,
    'mcp': AppRoutes.mcp,
  };

  List<Map<String, Object>> get specs => [
        _spec('get_state',
            'Check app startup UTC, build timestamp and build ID before testing.', {}),
        _spec(
            'diary_list',
            'Page diary titles and dates without returning bodies or analysis. Dates are YYYY-MM-DD, inclusive.',
            {
              'from': _string,
              'through': _string,
              'offset': _integer,
              'limit': _integer,
              'include_metadata': _boolean,
              'analysis_ignored': _boolean,
            }),
        _spec(
            'diary_get',
            'Read one complete diary and optionally its stored analysis.',
            {'id': _string, 'include_analysis': _boolean},
            required: ['id']),
        _spec('diary_search',
            'Find literal text in local diary titles and bodies.', {
          'query': _string,
          'from': _string,
          'through': _string,
          'offset': _integer,
          'limit': _integer
        },
            required: [
              'query'
            ]),
        _spec(
            'trash_list',
            'List recoverable diaries without returning their full text.',
            {'offset': _integer, 'limit': _integer}),
        _spec(
            'analysis_list',
            'List IDs of stored day, month or year analyses.',
            {'kind': _kind, 'offset': _integer, 'limit': _integer},
            required: ['kind']),
        _spec(
            'analysis_get',
            'Read one stored analysis and its status. Use diary ID for day, YYYY-MM for month, YYYY for year.',
            {'kind': _kind, 'target': _string},
            required: ['kind', 'target']),
        _spec('ai_session_status',
            'Read AI backend, account endpoint category and sign-in state only. No secrets, model calls or token refresh.', {}),
        _spec('profile_get',
            'Read the stored user profile and its queue state.', {}),
        _spec(
            'queue_status',
            'Read queue counts, running tasks, retry time and pause state without scanning dependencies.',
            {}),
        _spec(
            'queue_diagnostics',
            'Find failed AI generations even after local fallback, blocked jobs and scheduled retries. Read-only. Suggested recovery is never executed.',
            {'batch_id':_string,'offset':_integer,'limit':_integer}),
        _spec(
            'queue_get',
            'Read an analysis job, its stage logs and optional dependency reason.',
            {'id': _string, 'include_dependencies': _boolean},
            required: ['id']),
        _spec(
            'queue_list',
            'List jobs and dependency reasons. Filter by state, type or batch ID.',
            {
              'state': _string,
              'type': _string,
              'batch_id': _string,
              'offset': _integer,
              'limit': _integer
            }),
        _spec(
            'queue_wait',
            'Wait up to 20 seconds for one job. Returns immediately when it completes, fails or the queue is paused.',
            {
              'id': _string,
              'timeout_seconds': {
                'type': 'integer',
                'minimum': 0,
                'maximum': 20
              }
            },
            required: [
              'id'
            ]),
        _spec(
            'analysis_verify',
            'Check stored proposal citations against current diary versions and line replacements.',
            {'kind': _kind, 'target': _string},
            required: ['kind', 'target']),
        _spec(
            'debug_trace_get',
            'Read model request diagnostics. Prompt and response text require include_payload=true.',
            {'id': _string, 'include_payload': _boolean, 'limit': _integer},
            required: ['id']),
        _spec('threads_list', 'List thread metadata without diary quotations.',
            {'query': _string, 'offset': _integer, 'limit': _integer}),
        _spec('thread_get', 'Read one thread and its diary evidence.',
            {'id': _string},
            required: ['id']),
        _spec(
            'narrative_sample_get',
            'Read an isolated sample run state and its evidence receipt.',
            {'id': _string},
            required: ['id']),
        _spec(
            'page_open',
            'Open a Shinen page in the paired app. Set id when opening a diary.',
            {
              'page': {
                'type': 'string',
                'enum': [..._pages.keys, 'diary']
              },
              'id': _string
            },
            required: ['page'],
            readOnly: false),
        if (writable)
          _spec('analysis_verify_ui',
              'Temporarily open the calendar and compare rendered summary paragraphs with saved text. Returns counts only.',
              {'kind': {'type':'string','enum':['year','month']}, 'target': _string},
              required: ['kind','target'], readOnly: false),
        if (session_state.supportsMcpReload)
          _spec(
              'app_reload',
              'Refresh the paired web app after deployment. Unsaved drafts prevent reload.',
              {},
              readOnly: false),
        if (writable) ...[
          _spec(
              'narrative_sample_start',
              'Run one diary narrative sample in memory. May call the configured AI. Does not update live diaries, analyses, or the queue.',
              {
                'kind': {
                  'type': 'string',
                  'enum': NarrativeSampleKind.values
                      .map((kind) => kind.name)
                      .toList()
                },
                'target': _string,
                'simulate_outage': _boolean,
                'include_model_response': _boolean,
                'continue_from': _string,
                'verdict_note': _string,
                'profile_sources': {
                  'type':'object',
                  'properties':{
                    'corpus_revision':_string,
                    'draft':{'type':'string','minLength':1,'maxLength':6000},
                    'sources':{'type':'array','minItems':1,'maxItems':8,'items':{
                      'type':'object','properties':{'entry_id':_string,'quote':_string},
                      'required':['entry_id','quote'],'additionalProperties':false,
                    }},
                  },
                  'required':['corpus_revision','sources'],'additionalProperties':false,
                },
                'day_quotes': {
                  'type': 'object',
                  'properties': {
                    'entry_id': _string, 'corpus_revision': _string,
                    'quotes': {'type': 'array', 'items': _string, 'minItems': 1},
                  },
                  'required': ['entry_id', 'corpus_revision', 'quotes'],
                  'additionalProperties': false,
                },
                'period_draft': {
                  'type': 'object',
                  'properties': {
                    'corpus_revision': _string, 'text': _string,
                    'comparison': {'type':'string','enum':['details','revision','referents','reader','provenance','question']},
                    'second': _string,
                    'first_count': {'type':'integer','minimum':1,'maximum':19},
                    'after': _string,
                    'checks': {'type':'array', 'minItems':1, 'maxItems':12,
                      'items': {'type':'object', 'properties':{'claim':_string, 'issue':_string, 'changed':_string},
                        'required':['claim','issue'], 'additionalProperties':false}},
                    'sources': {'type': 'array', 'items': _string, 'minItems': 1, 'maxItems': 20},
                  },
                  'required': ['corpus_revision', 'text', 'sources'],
                  'additionalProperties': false,
                },
                'day_draft': {
                  'type':'object',
                  'properties': {'title':_string,'analysis':_string,'entry_id':_string,'corpus_revision':_string},
                  'required':['title','analysis','entry_id','corpus_revision'],
                  'additionalProperties':false,
                },
                'reference_memories': {
                  'type': 'array',
                  'maxItems': 48,
                  'items': {
                    'type': 'object',
                    'properties': {
                      'entry_id': _string,
                      'version': _integer,
                      'people': {
                        'type': 'array',
                        'maxItems': 6,
                        'items': _string
                      },
                    },
                    'required': ['entry_id', 'version'],
                    'additionalProperties': false,
                  },
                },
              },
              required: ['kind'],
              readOnly: false),
          _spec(
              'diary_create',
              'Create a diary. Reuse operation_id to retry a create without duplicating a diary.',
              {
                'date': _string,
                'content': _string,
                'title': _string,
                'operation_id': _string
              },
              required: ['date', 'content'],
              readOnly: false),
          _spec(
              'diary_update',
              'Update only supplied diary fields. Pass if_updated_at for a version check.',
              {
                'id': _string,
                'date': _string,
                'content': _string,
                'title': _string,
                'if_updated_at': _string
              },
              required: ['id'],
              readOnly: false),
          _spec('diary_delete', 'Move a diary to the recoverable trash.',
              {'id': _string, 'if_updated_at': _string},
              required: ['id'], readOnly: false),
          _spec('diary_restore', 'Restore a diary from the trash.',
              {'id': _string},
              required: ['id'], readOnly: false),
          _spec(
              'analysis_edit_passage',
              'Correct one period passage in the app, retaining evidence and queue state.',
              {'kind': {'type':'string','enum':['month','year']}, 'target': _string,
                'proposal_id': _string, 'expected_text': _string, 'text': _string,
                'direction': _string, 'question': _string, 'append_thread': _string,
                'hypothesis_key': _string,
                'citations': {'type':'array','items':{'type':'object','properties':{
                  'entry_id':_string,'quote':_string},'required':['entry_id','quote']}}},
              required: ['kind','target','proposal_id','expected_text','text'],
              readOnly: false),
          _spec(
              'analysis_put',
              'Create or replace one analysis with manually supplied text.',
              {'kind': _kind, 'target': _string, 'text': _string},
              required: ['kind', 'target', 'text'],
              readOnly: false),
          _spec(
              'analysis_clear',
              'Clear all generated results and jobs for explicitly selected kinds. Pause queue first. Preserves diaries, ignored choices and corrections. Does not start regeneration.',
              {'kinds': {'type': 'array', 'items': {'type': 'string', 'enum': ['day','month','year','profile']}, 'minItems': 1, 'maxItems': 4}, 'confirm': _boolean},
              required: ['kinds','confirm'],
              readOnly: false,
              destructive: true),
          _spec(
              'analysis_delete',
              'Delete one analysis result. Diary originals and indexed diary text remain.',
              {'kind': _kind, 'target': _string},
              required: ['kind', 'target'],
              readOnly: false,
              destructive: true),
          _spec(
              'analysis_refresh',
              'Queue regeneration for the selected analysis. Monthly correction is optional. For a year set include_month_summaries=false to reuse saved months without enqueuing monthly work.',
              {'kind': _kind, 'target': _string, 'correction': _string,
                'include_month_summaries': _boolean, 'first_passage_only': {'type': 'boolean'}},
              required: ['kind', 'target'],
              readOnly: false),
          _spec(
              'profile_refresh',
              'Queue regeneration of the user profile using the configured AI.',
              {},
              readOnly: false),
          _spec(
              'year_refresh_saved_inputs',
              'Regenerate and publish only the selected year using existing diary and monthly results. Poll narrative_sample_get with the returned run ID.',
              {'year': _string}, required: ['year'], readOnly: false),
          _spec(
              'analysis_refresh_batch',
              'Queue selected diary, month (YYYY-MM), year (YYYY), and profile regenerations as one batch. Requires explicit targets. Set start to run the active queue.',
              {
                'day_ids': _targets,
                'months': _targets,
                'years': _targets,
                'profile': _boolean,
                'start': _boolean
              },
              readOnly: false),
          _spec(
              'queue_retry',
              'Retry a failed or scheduled job, or restore an ignored diary job. Preserves manual pause.',
              {'id': _string},
              required: ['id'],
              readOnly: false),
          _spec(
              'queue_ignore_diary',
              'Ignore one failed diary job for its current revision and unblock period summaries. Restore using queue_retry.',
              {'id': _string},
              required: ['id'],
              readOnly: false),
          _spec(
              'queue_cancel',
              'Cancel one queued job and retain its last saved result. Running jobs are left alone.',
              {'id': _string},
              required: ['id'],
              readOnly: false),
          _spec(
              'queue_set_paused',
              'Pause or resume the app queue. Resuming may run other queued jobs.',
              {'paused': _boolean},
              required: ['paused'],
              readOnly: false),
        ],
      ];

  static Map<String, Object> _spec(
    String name,
    String description,
    Map<String, Object> properties, {
    List<String> required = const [],
    bool readOnly = true,
    bool destructive = false,
  }) =>
      {
        'name': name,
        'description': description,
        'inputSchema': {
          'type': 'object',
          'properties': properties,
          'required': required,
          'additionalProperties': false,
        },
        'annotations': {
          'readOnlyHint': readOnly,
          'destructiveHint': destructive,
          'openWorldHint': false
        },
      };

  static Map<String, Object> error(String message) => {
        'content': [
          {'type': 'text', 'text': message}
        ],
        'isError': true,
      };

  bool isWriteTool(String name) =>
      writable &&
      !const ShinenMcpTools(writable: false)
          .specs
          .any((tool) => tool['name'] == name);

  Future<Map<String, Object>> call(
      String name, Map<String, dynamic> args) async {
    if (!specs.any((tool) => tool['name'] == name)) return error('该工具未启用');
    try {
      final result = await _invoke(name, args);
      return {
        'structuredContent': result,
        'content': [
          {'type': 'text', 'text': jsonEncode(result)}
        ],
      };
    } on Object catch (exception) {
      return error(exception.toString());
    }
  }

  Future<Map<String, Object?>> _invoke(
      String name, Map<String, dynamic> args) async {
    switch (name) {
      case 'diary_list':
        return _listDiaries(args);
      case 'diary_get':
        final entry = await _entry(_text(args, 'id'));
        return {
          'entry': entry.toJson(),
          ..._diaryQueueFields(entry, await _queue.getJob(entry.id)),
          if (args['include_analysis'] != false)
            'analysis':
                await _analysis('analysis_get', 'day', entry.id, const {}),
        };
      case 'diary_search':
        return _searchDiaries(args);
      case 'trash_list':
        return _page(
            (await _diaries.listTrashEntries()).map((item) => {
                  'id': item.entry.id,
                  'date': item.entry.dayKey,
                  'title': item.entry.title,
                  'deletedAt': item.deletedAt.toIso8601String(),
                }),
            args);
      case 'diary_create':
      case 'diary_update':
        final old =
            name == 'diary_update' ? await _entry(_text(args, 'id')) : null;
        if (old != null) _checkRevision(old, args);
        final operationId = args['operation_id'] as String?;
        final id = old?.id ??
            (operationId == null
                ? _uuid.v4()
                : _uuid.v5(
                    Namespace.url.value, 'shinen:diary_create:$operationId'));
        final now = DateTime.now();
        final entry = DiaryEntry.fromJson({
          ...?old?.toJson(),
          'id': id,
          'date': args.containsKey('date')
              ? _day(args, 'date').toIso8601String()
              : (old?.date ?? _day(args, 'date')).toIso8601String(),
          if (args.containsKey('title')) 'title': args['title'] as String,
          if (args.containsKey('content') || old == null)
            'content': _text(args, 'content', allowEmpty: true),
          'createdAt': (old?.createdAt ?? now).toIso8601String(),
          'firstSavedAt': (old?.firstSavedAt ?? now).toIso8601String(),
          'updatedAt': now.toIso8601String(),
        });
        if (operationId == null) {
          await _diaries.saveEntry(entry, expectedRevision: old?.updatedAt);
        } else if (!await _diaries.createEntryIfAbsent(entry)) {
          final saved = await _diaries.getEntryById(id);
          if (saved == null ||
              saved.dayKey != entry.dayKey ||
              saved.title != entry.title ||
              saved.content != entry.content) {
            throw StateError('这个 operation_id 已用于另一篇日记或记录已变更，请先查询');
          }
          return {'entry': saved.toJson(), 'replayed': true};
        }
        return {'entry': entry.toJson()};
      case 'diary_delete':
        final entry = await _entry(_text(args, 'id'));
        _checkRevision(entry, args);
        await _diaries.moveToTrash(entry.id, expectedRevision: entry.updatedAt);
        return {'id': entry.id, 'trashed': true};
      case 'diary_restore':
        final id = _text(args, 'id');
        await _diaries.restoreFromTrash(id);
        return {'entry': (await _entry(id)).toJson()};
      case 'analysis_clear':
        const scopes = {
          'day': LocalDataKind.daily,
          'month': LocalDataKind.monthly,
          'year': LocalDataKind.yearly,
          'profile': LocalDataKind.profile,
        };
        final kinds = args['kinds'];
        if (args['confirm'] != true || kinds is! List || kinds.isEmpty ||
            kinds.length > 4 || !kinds.every(scopes.containsKey)) {
          throw const FormatException('请明确指定分析类别并确认清空');
        }
        if (!await _queue.isPaused()) throw StateError('请先暂停整理队列');
        await clearLocalData({for (final kind in kinds) scopes[kind]!},
            enqueueRebuild: false);
        return {'cleared': kinds.toSet().toList(), 'paused': true};
      case 'analysis_list':
        final kind = _analysisKind(args);
        final values = kind == 'day'
            ? (await _insights.listInsights()).map((item) => item.entryId)
            : (await _periods.listSummaries())
                .where((item) => item.type.name == kind)
                .map((item) => item.id.split(':').last);
        return _page(values, args);
      case 'analysis_get':
      case 'analysis_edit_passage':
      case 'analysis_put':
      case 'analysis_delete':
      case 'analysis_refresh':
        return _analysis(
            name, _analysisKind(args), _text(args, 'target'), args);
      case 'profile_get':
        final state = await const AiUserProfileService().currentState();
        return {
          'profile': state.profile?.toJson(),
          'entryCount': state.totalEntryCount,
          'job':
              (await _queue.getJob(AiAnalysisQueueRepository.userProfileJobId))
                  ?.toJson(),
        };
      case 'profile_refresh':
        final job = await _queue.enqueueUserProfile();
        unawaited(
            _runner.processNext().then<void>((_) {}, onError: (Object _) {}));
        return {'job': job.toJson()};
      case 'analysis_refresh_batch':
        return _refreshBatch(args);
      case 'year_refresh_saved_inputs':
        final year = _period('year', _text(args, 'year')).year;
        return NarrativeSampleService.instance.startSavedYear(year);
      case 'queue_diagnostics':
        return _diagnostics(args);
      case 'get_state':
        return AppRuntimeInfo.state;
      case 'ai_session_status':
        final backend = AiBackendPreference.read(await SharedPreferences.getInstance());
        if (backend == AiBackendPreference.custom) {
          return {'backend': backend.name, 'session': 'not_required'};
        }
        const auth = AppAuthRepository();
        final saved = await auth.loadSession(allowExpired: true);
        return {
          'backend': backend.name,
          'account_endpoint': _accountEndpoint(await auth.loadBaseUrl()),
          'session': saved == null ? 'missing' : saved.isValid ? 'valid' : 'expired',
          'can_refresh': saved?.refreshToken.isNotEmpty == true,
        };
      case 'queue_status':
        return _queueStatus();
      case 'queue_get':
        final id = _text(args, 'id');
        final job = await _queue.getJob(id);
        final reason = job != null && args['include_dependencies'] == true
            ? (await _queue.snapshot(liveDisplay:true)).dependencyReasons[id] : null;
        return {
          if(job!=null) 'diagnosis':_diagnosis(job,_periodJob(job)?await _periods.getStatus(job.targetId):null,reason),
          'job': job?.toJson(),
          if (job != null) 'ignored': job.state == AiAnalysisJobState.ignored,
          if (job != null && args['include_dependencies'] == true)
            'dependencyReason':reason,
          if (AiQueueProgressBus.byJob.value[id] case final progress?)
            'progress': _jobProgress(progress),
        };
      case 'app_reload':
        if (ShinenMcpBridge.instance.draftChecks.values
            .any((check) => check())) {
          throw StateError('有未保存的日记草稿，无法刷新');
        }
        return {'reloadAccepted': true};
      case 'queue_list':
        return _listJobs(args);
      case 'queue_wait':
        return _waitForJob(args);
      case 'queue_retry':
        final id = _text(args, 'id');
        final existing=await _queue.getJob(id);
        if(existing!=null && _periodJob(existing) && existing.state==AiAnalysisJobState.completed &&
            (await _periods.getStatus(existing.targetId))?.state==PeriodSummaryState.failed){
          throw StateError('该任务已结束但 AI 生成失败，请按 queue_get 的 diagnosis.recovery 单独刷新总结。');
        }
        final job = await _queue.retryJob(id);
        if (job == null) throw StateError('任务不存在');
        if (job.canRun) _startQueue();
        return {
          'job': job.toJson(),
          'pauseState': (await _queue.pauseState()).name
        };
      case 'queue_cancel':
        return _cancelJob(_text(args, 'id'));
      case 'queue_ignore_diary':
        final job = await _queue.ignoreFailedDiary(_text(args, 'id'));
        if (job == null) throw StateError('只有当前版本整理失败的日记可以忽略');
        if (!await _queue.isPaused()) _startQueue(drain: true);
        return {'job': job.toJson()};
      case 'queue_set_paused':
        final paused = args['paused'] as bool;
        await _queue.setPaused(paused);
        if (!paused) _startQueue(drain: true);
        return {'pauseState': (await _queue.pauseState()).name};
      case 'analysis_verify':
        return _verifyAnalysis(_analysisKind(args), _text(args, 'target'));
      case 'debug_trace_get':
        return _readTrace(args);
      case 'threads_list':
      case 'thread_get':
        final archive = await const MemoryRepository()
            .threads()
            .archive(asOf: DateTime.now());
        if (name == 'thread_get') {
          final id = _text(args, 'id');
          return {
            'thread':
                archive.where((thread) => thread.id == id).firstOrNull?.toJson()
          };
        }
        final query = (args['query'] as String? ?? '').toLowerCase().trim();
        return _page(
            archive
                .where((thread) => thread.name.toLowerCase().contains(query))
                .map((thread) => {
                      'id': thread.id,
                      'name': thread.name,
                      'type': thread.type.name,
                      'stage': thread.stage.name,
                      'evidenceCount': thread.chain.length,
                    }),
            args);
      case 'narrative_sample_get':
        return NarrativeSampleService.instance.read(_text(args, 'id'));
      case 'narrative_sample_start':
        final kind = NarrativeSampleKind.values.byName(_text(args, 'kind'));
        const trials = {'compare-pairs', 'compare-scope', 'compare-index','fixed-scenes'};
        final target = kind == NarrativeSampleKind.profile && !trials.contains(args['target'])
            ? '' : _text(args, 'target');
        if (kind == NarrativeSampleKind.profile && trials.contains(target) &&
            args['include_model_response'] != true) {
          throw StateError('画像实验需要开启 include_model_response');
        }
        return NarrativeSampleService.instance.start(kind, target,
            simulateOutage: args['simulate_outage'] == true,
            includeModelResponse: args['include_model_response'] == true,
            continueFrom: args['continue_from'] as String?,
            verdictNote: args['verdict_note'] as String?,
            profileSources: args['profile_sources'] as Map<String,dynamic>?,
            periodDraft: args['period_draft'] as Map<String, dynamic>?,
            dayDraft: args['day_draft'] as Map<String, dynamic>?,
            dayQuotes: args['day_quotes'] as Map<String, dynamic>?,
            references: (args['reference_memories'] as List? ?? [])
                .cast<Map<String, dynamic>>()
                .map(NarrativeSampleReference.fromJson)
                .toList());
      case 'analysis_verify_ui':
        return _verifyPeriodUi(_analysisKind(args), _text(args, 'target'));
      case 'page_open':
        final page = _text(args, 'page');
        final id =
            page == 'diary' ? (await _entry(_text(args, 'id'))).id : null;
        final route = id == null ? _pages[page] : AppRoutes.diaryEditPath(id);
        if (route == null || navigator?.mounted != true) {
          throw StateError('无法打开所选页面');
        }
        unawaited(navigator!.pushNamed<void>(route, arguments: id));
        return {'page': page, if (id != null) 'id': id};
      default:
        throw StateError('未知工具');
    }
  }

  Future<Map<String, Object>> _verifyPeriodUi(String kind, String target) async {
    final nav = navigator;
    if (kind == 'day' || nav == null || !nav.mounted) throw StateError('需要月或年时光页面');
    final date = _period(kind, target);
    final saved = await _periods.getSummary('$kind:$target');
    if (saved == null || !nav.mounted) throw StateError('没有可核对的总结');
    final texts = saved.archiveOnly ? [saved.archiveNotice] : saved.readerPassages.map((p) => p.text).toList();
    if (texts.isEmpty) texts.add(saved.brief);
    final key = GlobalKey();
    final route = MaterialPageRoute<void>(builder: (_) => ReviewPage(key: key,
      initialPeriod: (type: saved.type, date: date)));
    unawaited(nav.push<void>(route));
    try {
      final timer = Stopwatch()..start();
      var matched = 0;
      do {
        await Future<void>.delayed(const Duration(milliseconds: 150));
        if (!route.isCurrent || !nav.mounted) throw StateError('时光页面已切换');
        final rendered = <String>{};
        void collect(Element e) {
          final w = e.widget;
          if (w is Offstage && w.offstage) return;
          if (w is RichText) {
            final box = e.renderObject;
            if (box is RenderBox && box.attached && box.hasSize && !box.size.isEmpty) {
              rendered.add(w.text.toPlainText());
            }
          }
          e.visitChildren(collect);
        }
        key.currentContext?.visitChildElements(collect);
        matched = texts.where(rendered.contains).length;
      } while (matched != texts.length && timer.elapsedMilliseconds < 8000);
      return {'id':saved.id,'matched':matched,'expected':texts.length,'ok':matched == texts.length};
    } finally {
      if (nav.mounted && route.isActive) nav.removeRoute(route);
    }
  }

  static Future<List<MapEntry<String, String>>> _dates(
      Map<String, dynamic> args) async {
    final from = args['from'] == null ? null : _day(args, 'from');
    final through = args['through'] == null ? null : _day(args, 'through');
    if (from != null && through != null && from.isAfter(through)) {
      throw const FormatException('日期范围无效');
    }
    return (await _diaries.listEntryDates(from: from, through: through))
        .entries
        .toList()
      ..sort((a, b) {
        final day = b.value.compareTo(a.value);
        return day != 0 ? day : a.key.compareTo(b.key);
      });
  }

  static Future<Map<String, Object?>> _listDiaries(
      Map<String, dynamic> args) async {
    final filter = args['analysis_ignored'] as bool?;
    final ignored = filter == null ? null : await _queue.ignoredDiaryIds();
    final dates = (await _dates(args)).where((item) =>
        ignored == null || ignored.contains(item.key) == filter).toList();
    final offset = (args['offset'] as int? ?? 0).clamp(0, dates.length);
    final limit = (args['limit'] as int? ?? 30).clamp(1, 100);
    final end = (offset + limit).clamp(0, dates.length);
    final page = dates.sublist(offset, end);
    final metadata = args['include_metadata'] != false;
    final entries = {
      if (metadata)
        for (final entry
            in await _diaries.getEntriesByIds(page.map((item) => item.key)))
          entry.id: entry,
    };
    final pageJobs = await Future.wait(page.map((item) => _queue.getJob(item.key)));
    final jobs = {for (final job in pageJobs.nonNulls) job.id: job};
    final ignoredOnPage = ignored ?? await _queue.ignoredDiaryIds(jobs: jobs.values.toList());
    return {
      'items': [
        for (final item in page)
          {
            'id': item.key,
            'date': item.value,
            'analysisIgnored': ignoredOnPage.contains(item.key),
            'analysisQueueState': jobs[item.key]?.state.name,
            if (entries[item.key] case final entry?) ...{
              'title': entry.title,
              'createdAt': entry.createdAt.toIso8601String(),
              'updatedAt': entry.updatedAt.toIso8601String(),
            },
          },
      ],
      'total': dates.length,
      'nextOffset': end < dates.length ? end : null,
    };
  }

  static Map<String, Object?> _diaryQueueFields(DiaryEntry entry, AiAnalysisJob? job) => {
        'analysisIgnored': job?.isIgnoredFor(entry.updatedAt.microsecondsSinceEpoch) == true,
        'analysisQueueState': job?.state.name,
      };

  static Map<String, Object> _jobProgress(AiQueueTaskProgress progress) => {
        'stage': progress.stage,
        'label': progress.label,
        'completed': progress.completed,
        'total': progress.total,
      };

  // A finished queue task can publish a local reading after a provider
  // failure. Keep scheduling state separate from the result the reader got.
  static bool _periodJob(AiAnalysisJob job) =>
      job.type == AiAnalysisJobType.monthSummary ||
      job.type == AiAnalysisJobType.yearSummary;

  static Map<String, Object?> _diagnosis(AiAnalysisJob job,
      PeriodSummaryStatus? status, String? blocked) {
    final done = job.state == AiAnalysisJobState.completed;
    final failed = job.state == AiAnalysisJobState.failed;
    final periodFailed = done && status?.state == PeriodSummaryState.failed;
    final fallback = done && _periodJob(job) &&
        job.stageLogs.lastOrNull?.outputSummary.contains('generator=local-fallback') == true;
    final scheduled = job.canRun && job.nextRetryAt != null;
    final outcome = periodFailed ? 'generation_failed'
        : fallback ? 'fallback'
        : scheduled ? 'retry_scheduled'
        : job.canRun && blocked != null ? 'blocked' : job.state.name;
    final message = periodFailed ? status?.message :
        failed || job.canRun ? job.lastError : null;
    final match = RegExp(r'\bHTTP\s*[:=]?\s*([45]\d\d)\b',
        caseSensitive: false).firstMatch(message ?? '');
    final http = int.tryParse(match?.group(1) ?? '');
    final category = switch (http) {
      401 || 403 => 'access',
      429 => 'rate_limit',
      413 => 'request_size',
      408 || 504 => 'timeout',
      int code when code >= 500 => 'server',
      != null => 'request',
      _ => null,
    };
    return {
      'outcome': outcome,
      'needsAttention': failed || periodFailed || scheduled || fallback ||
          (job.canRun && (blocked != null || message != null)),
      if (_periodJob(job)) ...{
        'publishedState': status?.state.name,
        'fallback': fallback,
        if (status != null) 'publishedAt': status.updatedAt.toIso8601String(),
      },
      if (message != null) 'error': message,
      if (http != null) 'httpStatus': http,
      if (category != null) 'category': category,
      if (job.nextRetryAt != null) 'nextRetryAt': job.nextRetryAt!.toIso8601String(),
      if (blocked != null) 'dependencyReason': blocked,
      if (periodFailed || failed || scheduled || blocked != null || fallback)
        'nextStep': switch (category) {
          'access' => 'check_access',
          'request_size' => 'check_request_size',
          'request' => 'inspect_request',
          _ when scheduled => 'wait_for_retry',
          _ when blocked != null && job.canRun => 'inspect_dependencies',
          _ when category == 'server' || category == 'rate_limit' => 'wait_then_retry',
          _ when fallback && !periodFailed => 'inspect_evidence',
          _ => 'inspect_error',
        },
      if (periodFailed)
        'recovery': {
          'tool': 'analysis_refresh',
          'arguments': {
            'kind': job.type == AiAnalysisJobType.monthSummary ? 'month' : 'year',
            'target': job.targetId.split(':').last,
          },
        }
      else if (failed)
        'recovery': {'tool':'queue_retry','arguments':{'id':job.id}},
    };
  }

  static Future<Map<String, Object?>> _diagnostics(Map<String,dynamic> args) async {
    final snapshot = await _queue.snapshot(liveDisplay: true);
    final statuses = {for (final s in await _periods.listStatuses()) s.id:s};
    final items = <Map<String,Object?>>[];
    final counts = <String,int>{};
    for (final job in snapshot.jobs) {
      if (args['batch_id'] != null && job.batchId != args['batch_id']) continue;
      final info = _diagnosis(job, statuses[job.targetId], snapshot.dependencyReasons[job.id]);
      if (info['needsAttention'] != true) continue;
      final key = info['outcome'] as String;
      counts[key] = (counts[key] ?? 0) + 1;
      items.add({
        'id':job.id, 'type':job.type.name, 'state':job.state.name,
        'stage':job.currentStage.name, 'updatedAt':job.updatedAt.toIso8601String(),
        'retryCount':job.retryCount, ...info,
      });
    }
    return {
      'pauseState':(await _queue.pauseState()).name,
      'total':items.length, 'counts':counts, ..._page(items,args),
    };
  }

  static Future<Map<String, Object?>> _queueStatus() async {
    final jobs = await _queue.listJobs();
    final snapshot = AiAnalysisQueueSnapshot(jobs: jobs);
    final finishedPeriods={for(final job in jobs) if(_periodJob(job) && job.state==AiAnalysisJobState.completed) job.targetId};
    final counts = {
      for (final state in AiAnalysisJobState.values) state.name: 0
    };
    for (final job in jobs) {
      counts.update(job.state.name, (count) => count + 1);
    }
    return {
      'pauseState': (await _queue.pauseState()).name,
      'concurrency': await _queue.concurrencyLimit(),
      'total': jobs.length,
      'ignoredCount': snapshot.ignoredCount,
      'counts': counts,
      'generationFailedIds': [
        for(final s in await _periods.listStatuses())
          if(s.state==PeriodSummaryState.failed && finishedPeriods.contains(s.id)) s.id
      ],
      'runningIds': snapshot.runningJobs.map((job) => job.id).toList(),
      'nextRetryAt':
          snapshot.nextScheduledRetry?.nextRetryAt?.toIso8601String(),
    };
  }

  static Future<Map<String, Object?>> _refreshBatch(
      Map<String, dynamic> args) async {
    Set<String> targets(String key) {
      final value = args[key];
      if (value == null) return {};
      if (value is! List ||
          value.length > 100 ||
          value.any((item) => item is! String || item.trim().isEmpty)) {
        throw FormatException('$key 必须是最多 100 项的非空字符串列表');
      }
      return value.cast<String>().map((item) => item.trim()).toSet();
    }

    final ids = targets('day_ids');
    final months =
        targets('months').map((item) => _period('month', item)).toList();
    final years =
        targets('years').map((item) => _period('year', item).year).toList();
    final profile = args['profile'] == true;
    if (ids.length + months.length + years.length + (profile ? 1 : 0) == 0) {
      throw const FormatException('请至少指定一个刷新目标');
    }
    if (months.length + years.length > 24) {
      throw const FormatException('同一批最多刷新 24 个月或年度');
    }
    final batch = 'mcp-analysis:${_uuid.v4()}';
    const label = 'MCP 批量刷新';
    final jobs = await AiQueueStorage.run(() async {
      final entries = await _diaries.getEntriesByIds(ids);
      final loaded = entries.map((entry) => entry.id).toSet();
      if (!loaded.containsAll(ids)) {
        throw StateError('找不到日记：${ids.difference(loaded).join('、')}');
      }
      if (entries.any((entry) => entry.content.trim().isEmpty)) {
        throw StateError('部分日记没有正文，无法刷新');
      }
      if (months.isNotEmpty || years.isNotEmpty || profile) {
        final dates = (await _diaries.listEntryDates()).values;
        final monthKeys = dates.map((day) => day.substring(0, 7)).toSet();
        final yearKeys =
            monthKeys.map((month) => int.parse(month.substring(0, 4))).toSet();
        for (final month in months) {
          final key = DiaryEntry.dateKey(month).substring(0, 7);
          if (!monthKeys.contains(key)) throw StateError('$key 没有日记');
        }
        for (final year in years) {
          if (!yearKeys.contains(year)) throw StateError('$year 年没有日记');
        }
        if (profile && monthKeys.isEmpty) throw StateError('没有可生成画像的日记');
      }
      final result = await _queue.enqueueEntries(entries, refresh: true,
          batchId: batch, batchLabel: label);
      for (final job in result.where((job) => job.batchId == batch)) {
        await _insights.saveStatus(DiaryAnalysisStatus(
          entryId: job.entryId,
          state: DiaryAnalysisState.queued,
          updatedAt: job.updatedAt,
          message: '等待整理',
        ));
      }
      return [
        ...result,
        for (final month in months)
          await _queue.enqueueMonthSummary(month,
              batchId: batch, batchLabel: label),
        for (final year in years)
          await _queue.enqueueYearSummary(year,
              batchId: batch, batchLabel: label),
        if (profile)
          await _queue.enqueueUserProfile(batchId: batch, batchLabel: label),
      ];
    });
    final pause = await _queue.pauseState();
    final startRequested =
        args['start'] == true && pause == AiQueuePauseState.active;
    if (startRequested) _startQueue(drain: true);
    return {
      'batchId': batch,
      'pauseState': pause.name,
      'startRequested': startRequested,
      'jobs': [
        for (final job in jobs)
          {
            'id': job.id,
            'type': job.type.name,
            'target': job.targetId,
            'state': job.state.name,
            'reused': job.batchId != batch,
            'ignored': job.state == AiAnalysisJobState.ignored,
          },
      ],
    };
  }

  static Future<Map<String, Object?>> _searchDiaries(
      Map<String, dynamic> args) async {
    final query = _text(args, 'query').trim().toLowerCase();
    final offset = (args['offset'] as int? ?? 0).clamp(0, 100000);
    final limit = (args['limit'] as int? ?? 20).clamp(1, 100);
    final dates = await _dates(args);
    final items = <Map<String, Object?>>[];
    var found = 0;
    for (var cursor = 0; cursor < dates.length; cursor += 48) {
      final ids = dates.skip(cursor).take(48).map((item) => item.key);
      final entries = {
        for (final entry in await _diaries.getEntriesByIds(ids)) entry.id: entry
      };
      for (final id in ids) {
        final entry = entries[id];
        if (entry == null) continue;
        final body = entry.content;
        final index = body.toLowerCase().indexOf(query);
        if (index < 0 && !(entry.title ?? '').toLowerCase().contains(query)) {
          continue;
        }
        if (found++ < offset) continue;
        if (items.length == limit) {
          return {'items': items, 'nextOffset': offset + limit};
        }
        final start = (index - 35).clamp(0, body.length);
        final end = (start + 150).clamp(0, body.length);
        items.add({
          'id': entry.id,
          'date': entry.dayKey,
          'title': entry.title,
          'excerpt': body.substring(start, end),
          ..._diaryQueueFields(entry, await _queue.getJob(entry.id)),
        });
      }
      await Future<void>.delayed(Duration.zero);
    }
    return {'items': items, 'nextOffset': null};
  }

  static Future<Map<String, Object?>> _listJobs(
      Map<String, dynamic> args) async {
    final snapshot = await _queue.snapshot(liveDisplay: true);
    final statuses={for(final s in await _periods.listStatuses()) s.id:s};
    return {
      ..._page(
          snapshot.jobs
              .where((job) =>
                  (args['state'] == null || job.state.name == args['state']) &&
                  (args['type'] == null || job.type.name == args['type']) &&
                  (args['batch_id'] == null || job.batchId == args['batch_id']))
              .map((job) => {
                    ...job.toJson()..remove('stageLogs'),
                    'diagnosis':_diagnosis(job,statuses[job.targetId],snapshot.dependencyReasons[job.id]),
                    'ignored': job.state == AiAnalysisJobState.ignored,
                    'dependencyReason': snapshot.dependencyReasons[job.id],
                  }),
          args),
      'pauseState': (await _queue.pauseState()).name,
      'counts': {
        'running': snapshot.runningJobs.length,
        'blocked': snapshot.dependencyReasons.length,
        'failed': snapshot.failedCount,
        'ignored': snapshot.ignoredCount,
        'runnable': snapshot.runnableCount,
        'completed': snapshot.completedCount,
      },
    };
  }

  static Future<Map<String, Object?>> _waitForJob(
      Map<String, dynamic> args) async {
    final id = _text(args, 'id');
    final seconds = (args['timeout_seconds'] as int? ?? 15).clamp(0, 20);
    final clock = Stopwatch()..start();
    while (true) {
      final job = await _queue.getJob(id);
      final pause = await _queue.pauseState();
      final outcome = switch (job?.state) {
        null => 'missing',
        AiAnalysisJobState.completed => 'completed',
        AiAnalysisJobState.failed => 'failed',
        AiAnalysisJobState.ignored => 'ignored',
        _ when pause != AiQueuePauseState.active => 'paused',
        _ when clock.elapsed.inMilliseconds >= seconds * 1000 => 'timeout',
        _ => null,
      };
      if (outcome != null) {
        final reason = outcome == 'timeout' && job?.canRun == true
            ? (await _queue.snapshot(liveDisplay: true)).dependencyReasons[id]
            : null;
        return {
          'outcome': outcome,
          if(job!=null) 'diagnosis':_diagnosis(job,_periodJob(job)?await _periods.getStatus(job.targetId):null,reason),
          'pauseState': pause.name,
          'job': job?.toJson(),
          'dependencyReason': reason,
        };
      }
      await Future<void>.delayed(const Duration(milliseconds: 600));
    }
  }

  static Future<Map<String, Object?>> _cancelJob(String id) async {
    final job = await _queue.cancelQueuedJob(id);
    if (job == null) throw StateError('只能取消尚未运行或已经失败的任务');
    if (job.type == AiAnalysisJobType.diary) {
      await _insights.saveStatus(DiaryAnalysisStatus(
        entryId: job.entryId,
        state: DiaryAnalysisState.idle,
        updatedAt: DateTime.now(),
        message: '整理已取消',
      ));
    } else if (job.type == AiAnalysisJobType.monthSummary ||
        job.type == AiAnalysisJobType.yearSummary) {
      final previous = await _periods.getStatus(id);
      await _periods.saveStatus(PeriodSummaryStatus(
        id: id,
        state: PeriodSummaryState.failed,
        updatedAt: DateTime.now(),
        message: '整理已取消',
        needsUpdate: previous?.needsUpdate ?? false,
        changedEntryIds: previous?.changedEntryIds ?? const [],
        baseEntryCount: previous?.baseEntryCount ?? 0,
        currentEntryCount: previous?.currentEntryCount ?? 0,
      ));
    }
    return {'id': id, 'cancelled': true};
  }

  static void _startQueue({bool drain = false}) {
    final run = drain ? _runner.processUntilIdle() : _runner.processNext();
    unawaited(run.then<void>((_) {}, onError: (Object _) {}));
  }

  static Future<Map<String, Object?>> _verifyAnalysis(
      String kind, String target) async {
    final day = kind == 'day' ? await _summaries.getSummary(target) : null;
    final period =
        kind == 'day' ? null : await _periods.getSummary('$kind:$target');
    final proposals = [
      if (day?.dayProposal case final proposal?) proposal,
      ...?period?.narrativeProposals,
    ];
    final ids = {
      ...?period?.passageSourceVersions.keys,
      for (final proposal in proposals)
        for (final anchor in proposal.sources) anchor.entryId,
    };
    final current = {
      for (final entry in await _diaries.getEntriesByIds(ids)) entry.id: entry
    };
    final archive = const MemoryRepository().threads();
    final replaced = await archive.proposalsWithReplacedEvidence(proposals,
        asOf: DateTime.now());
    final invalidVersions = [
      if (period != null)
        for (final source in period.passageSourceVersions.entries)
          if (current[source.key]?.updatedAt.isAtSameMomentAs(source.value) !=
              true)
            source.key,
    ];
    final checks = [
      for (final proposal in proposals)
        {
          'proposalId': proposal.id,
          'replaced': replaced.contains(proposal.id),
          'invalidSources': [
            for (final anchor in proposal.sources)
              if (!anchor.matches(current[anchor.entryId])) anchor.entryId,
          ],
        },
    ];
    final invalidDay = day?.dayProposal != null &&
        !day!.hasVerifiedDayNarrative(current[target], historical: current);
    return {
      'outcome': proposals.isEmpty
          ? 'no_verified_proposal'
          : invalidDay ||
                  invalidVersions.isNotEmpty ||
                  checks.any((item) =>
                      item['replaced'] == true ||
                      (item['invalidSources'] as List).isNotEmpty)
              ? 'stale'
              : 'verified',
      'proposals': checks,
      'invalidVersions': invalidVersions,
    };
  }

  static Future<Map<String, Object?>> _readTrace(
      Map<String, dynamic> args) async {
    final trace =
        await const AiPromptTraceRepository().getTrace(_text(args, 'id'));
    if (trace == null) return {'trace': null};
    final limit = (args['limit'] as int? ?? 6000).clamp(1, 40000);
    String clip(String? value) {
      final text = value ?? '';
      return text.length > limit ? text.substring(0, limit) : text;
    }

    return {
      'trace': {
        'id': trace.id,
        'scenario': trace.scenario,
        'createdAt': trace.createdAt.toIso8601String(),
        'systemPromptLength': trace.systemPromptLength,
        'userPromptLength': trace.userPromptLength,
        'rawResponseLength': trace.rawResponseLength,
        if (args['include_payload'] == true) ...{
          'systemPrompt': clip(trace.systemPrompt),
          'userPrompt': clip(trace.userPrompt),
          'rawResponse': clip(trace.rawResponse),
        },
      }
    };
  }

  Future<Map<String, Object?>> _analysis(String name, String kind,
      String target, Map<String, dynamic> args) async {
    final day = kind == 'day';
    final date = day ? null : _period(kind, target);
    final id = day ? target : '$kind:$target';
    if (name == 'analysis_edit_passage') {
      if (day) throw ArgumentError('仅支持月总结和年总结');
      final proposalId = _text(args, 'proposal_id');
      final citations = <ThreadEvidence>[];
      for (final row in args['citations'] as List? ?? const []) {
        final entry = await _entry(row['entry_id'] as String);
        final quote = (row['quote'] as String).trim();
        if (quote.isEmpty || !entry.content.contains(quote)) throw StateError('引文与原文不一致');
        citations.add(ThreadEvidence.anchor(entry, quote, ThreadIncrement.none,
          '原文对照', DateTime.now(), role: EvidenceRole.historicalComparison));
      }
      await _periods.editPassage(id, proposalId: proposalId,
          hypothesisKey: args['hypothesis_key'] as String?,
          direction: args['direction'] as String?, question: args['question'] as String?,
          appendThread: args['append_thread'] as String?, citations: citations,
          expectedText: _text(args, 'expected_text'), replacement: _text(args, 'text'));
      return {'id': id, 'updatedProposal': proposalId};
    }
    if (name == 'analysis_get') {
      if (day) {
        final entry = await _diaries.getEntryById(id);
        return {
              'summary': (await _summaries.getSummary(id))?.toJson(),
              'insight': (await _insights.getInsight(id))?.toJson(),
              'status': (await _insights.getStatus(id))?.toJson(),
              if (entry != null) ..._diaryQueueFields(entry, await _queue.getJob(id)),
            };
      }
      final period = date!;
      final from = kind == 'month' ? period : DateTime(period.year);
      final through = kind == 'month'
          ? DateTime(period.year, period.month + 1, 0)
          : DateTime(period.year, 12, 31);
      final ignored = await _queue.ignoredDiaryIds();
      final dates = ignored.isEmpty ? const <String, String>{} :
          await _diaries.listEntryDates(from: from, through: through);
      return {
              'summary': (await _periods.getSummary(id))?.toJson(),
              'status': (await _periods.getStatus(id))?.toJson(),
              'ignoredDiaries': [
                for (final item in dates.entries)
                  if (ignored.contains(item.key)) {'id': item.key, 'date': item.value},
              ],
            };
    }
    final job = await _queue.getJob(id);
    if (job?.state == AiAnalysisJobState.running) {
      throw StateError('该任务正在运行，请等它结束');
    }
    if (name == 'analysis_refresh') {
      if (args.containsKey('correction')) {
        if (kind != 'month') throw const FormatException('补充仅用于月总结');
        final note = _text(args, 'correction').trim();
        final month = date!;
        final entries = await _diaries.listEntryDates(
          from: month,
          through: DateTime(month.year, month.month + 1, 0),
        );
        final target = 'period:$id';
        const memories = MemoryRepository();
        final saved = await memories.getUserCorrection(target);
        final prior = saved?.summary.trim();
        final label = args['first_passage_only'] == true ? '月总结首段' : '月总结';
        if ((prior?.contains(note) != true || saved?.tags.contains(label) != true) &&
            !await memories.saveUserCorrection(
              target: target,
              label: label,
              text: prior?.contains(note) == true ? prior! :
                  [if (prior != null && prior.isNotEmpty) prior, note].join('\n'),
              sourceIds: entries.keys,
            )) {
          throw StateError('当月没有可用于保存补充的日记');
        }
      }
      final AiAnalysisJob refreshed;
      if (day) {
        final entry = await _entry(id);
        if (entry.content.trim().isEmpty) throw StateError('该日记没有正文');
        await _runner.enqueue(entry, start: false);
        refreshed = (await _queue.getJob(id))!;
      } else {
        refreshed = kind == 'month'
            ? await _queue.enqueueMonthSummary(date!)
            : await _queue.enqueueYearSummary(date!.year,
                includeMonthSummaries:args['include_month_summaries'] != false);
      }
      unawaited(
          _runner.processNext().then<void>((_) {}, onError: (Object _) {}));
      return {'job': refreshed.toJson()};
    }
    final text = name == 'analysis_put' ? _text(args, 'text') : null;
    await _queue.deleteJob(id);
    if (day) {
      final entry = await _entry(id);
      final summary = await _summaries.getSummary(id);
      if (summary != null) {
        await _summaries.saveSummary(summary.copyWith(
            dayNarrative: '',
            dayAnchor: '',
            dayQuote: '',
            clearDayProposal: true));
      }
      if (text == null) {
        await _insights.deleteForEntry(id);
      } else {
        await _insights.saveInsight(DiaryInsight.fromJson({
          'entryId': id,
          'entryDate': entry.date.toIso8601String(),
          'reflection': text,
        }));
      }
      await _diaries.markPeriodAnalysisChanged(entry);
    } else if (text == null) {
      await _periods.deleteSummary(id);
    } else {
      final byMonth = kind == 'month';
      final entries = byMonth
          ? await _diaries.listEntriesForMonth(date!)
          : await _diaries.listEntriesForYear(date!.year);
      if (entries.isEmpty) throw StateError('该周期没有日记');
      await _periods.saveSummary(PeriodSummary(
        id: id,
        type: byMonth ? PeriodSummaryType.month : PeriodSummaryType.year,
        startDate: date,
        endDate: byMonth
            ? DateTime(date.year, date.month + 1, 0)
            : DateTime(date.year, 12, 31),
        generatedAt: DateTime.now(),
        entryCount: entries.length,
        brief: text,
        themes: const [],
        emotions: const [],
        representativeEntryIds: const [],
        coveredEntryIds: entries.map((entry) => entry.id).toList(),
        generator: 'developer-manual',
      ));
      await _periods.saveStatus(PeriodSummaryStatus(
          id: id,
          state: PeriodSummaryState.completed,
          updatedAt: DateTime.now()));
    }
    DiaryChangeBus.bump();
    AiAnalysisQueueBus.bump();
    return {'id': id, 'deleted': text == null};
  }

  // The configured URL can contain private hostnames or credentials.
  static String _accountEndpoint(String base) {
    if (base == AppAuthRepository.defaultBaseUrl) return 'default_local';
    final uri = Uri.tryParse(base);
    if (uri == null || !{'http', 'https'}.contains(uri.scheme) || uri.host.isEmpty) {
      return 'invalid';
    }
    if (uri.host == 'localhost' || uri.host == '::1' ||
        RegExp(r'^127(?:\.[0-9]{1,3}){3}$').hasMatch(uri.host)) {
      return 'custom_loopback';
    }
    return 'custom_other';
  }

  static String _text(Map<String, dynamic> args, String key,
      {bool allowEmpty = false}) {
    final value = args[key];
    if (value is String && (allowEmpty || value.trim().isNotEmpty)) {
      return value;
    }
    throw FormatException('缺少有效的 $key');
  }

  static String _analysisKind(Map<String, dynamic> args) {
    final kind = _text(args, 'kind');
    if (!const {'day', 'month', 'year'}.contains(kind)) {
      throw const FormatException('无效的分析类型');
    }
    return kind;
  }

  static DateTime _day(Map<String, dynamic> args, String key) {
    final text = _text(args, key);
    final value = DateTime.tryParse(text);
    if (value == null || DiaryEntry.dateKey(value) != text) {
      throw FormatException('$key 应为有效的 YYYY-MM-DD');
    }
    return value;
  }

  static DateTime _period(String kind, String target) {
    final key = kind == 'month' ? '$target-01' : '$target-01-01';
    return _day({'date': key}, 'date');
  }

  static Future<DiaryEntry> _entry(String id) async =>
      await _diaries.getEntryById(id) ?? (throw StateError('日记不存在'));

  static void _checkRevision(DiaryEntry entry, Map<String, dynamic> args) {
    if (args.containsKey('if_updated_at') &&
        _text(args, 'if_updated_at') != entry.updatedAt.toIso8601String()) {
      throw StateError('日记已被修改，请重新读取');
    }
  }

  static Map<String, Object?> _page(
      Iterable<Object> values, Map<String, dynamic> args) {
    final offset = (args['offset'] as int? ?? 0).clamp(0, values.length);
    final limit = (args['limit'] as int? ?? 30).clamp(1, 100);
    final items = values.skip(offset).take(limit).toList();
    final end = offset + items.length;
    return {'items': items, 'nextOffset': end < values.length ? end : null};
  }
}
