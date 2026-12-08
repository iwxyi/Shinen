// Compile with tool/build_ai_worker.dart. This entry point has no Flutter runtime.
import 'dart:convert';
import 'dart:js_interop';
import 'package:web/web.dart' as web;
import 'ai_cpu_tasks.dart';

@JS('self')
external web.DedicatedWorkerGlobalScope get _scope;

void main() {
  _scope.onmessage = ((web.MessageEvent event) {
    final request =
        jsonDecode((event.data as JSString).toDart) as Map<String, dynamic>;
    final id = request['id'];
    try {
      final value =
          executeAiCpuTask(request['request'] as Map<String, dynamic>);
      _scope.postMessage(jsonEncode({'id': id, 'value': value}).toJS);
    } catch (error, stack) {
      _scope.postMessage(
          jsonEncode({'id': id, 'error': '$error', 'stack': '$stack'}).toJS);
    }
  }).toJS;
}
