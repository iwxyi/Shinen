// ignore_for_file: deprecated_member_use, avoid_web_libraries_in_flutter
import 'dart:async';
import 'dart:convert';
import 'dart:html' as html;
import 'package:flutter/services.dart' show rootBundle;

Future<html.Worker>? _opening;
int _nextId = 0;
final _pending = <int, Completer<Object?>>{};

Future<html.Worker> _open() async {
  final source = await rootBundle.loadString('assets/workers/ai_cpu_worker.js');
  final url =
      html.Url.createObjectUrlFromBlob(html.Blob([source], 'text/javascript'));
  final worker = html.Worker(url);
  html.Url.revokeObjectUrl(url);
  worker.onMessage.listen((event) {
    final message = jsonDecode(event.data as String) as Map<String, dynamic>;
    final result = _pending.remove(message['id']);
    if (result == null) return;
    if (message['error'] != null) {
      result.completeError(StateError(message['error'] as String),
          StackTrace.fromString(message['stack'] as String? ?? ''));
    } else {
      result.complete(message['value']);
    }
  });
  worker.onError.listen((event) {
    _opening = null;
    worker.terminate();
    final pending = _pending.values.toList();
    _pending.clear();
    for (final result in pending) {
      result.completeError(StateError('AI CPU Worker failed: ${event.type}'));
    }
  });
  return worker;
}

Future<Object?> runAiCpuTask(Map<String, dynamic> request) async {
  final opening = _opening ??= _open();
  final html.Worker worker;
  try {
    worker = await opening;
  } catch (_) {
    if (identical(_opening, opening)) _opening = null;
    rethrow;
  }
  final id = ++_nextId;
  final result = Completer<Object?>();
  _pending[id] = result;
  try {
    worker.postMessage(jsonEncode({'id': id, 'request': request}));
    return await result.future.timeout(const Duration(minutes: 2));
  } finally {
    _pending.remove(id);
  }
}
