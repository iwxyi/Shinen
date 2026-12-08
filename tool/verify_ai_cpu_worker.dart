import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'package:web/web.dart' as web;
import '../lib/data/models/diary_entry.dart';
import '../lib/data/services/ai_cpu_tasks.dart';

Future<void> main() async {
  final worker = web.Worker('/_cpu_worker.js'.toJS);
  final pending = <int, Completer<Object?>>{};
  var nextId = 0;
  worker.onmessage = ((web.MessageEvent e) {
    final result = jsonDecode((e.data as JSString).toDart) as Map;
    final completer = pending.remove(result['id']);
    if (result['error'] != null) {
      completer?.completeError(StateError(result['error'] as String));
    } else {
      completer?.complete(result['value']);
    }
  }).toJS;
  worker.onerror = ((web.Event e) {
    web.document.body!.textContent = 'FAIL Worker ${e.type}';
  }).toJS;
  Future<Object?> call(Map<String, dynamic> request) {
    final id = ++nextId;
    final result = Completer<Object?>();
    pending[id] = result;
    worker.postMessage(jsonEncode({'id': id, 'request': request}).toJS);
    return result.future.timeout(const Duration(seconds: 30));
  }

  try {
    // Both paths execute the exact same Dart algorithm in this browser. This
    // catches JS number/hash differences that native-only tests would miss.
    for (final text in ['', '散步以后心情很好。', 'abc 123 😀 杭州']) {
      final request = {'operation': 'localEmbedding', 'text': text};
      if (jsonEncode(await call(request)) !=
          jsonEncode(executeAiCpuTask(request))) {
        throw StateError('Embedding behavior changed');
      }
    }
    final at = DateTime(2026, 12, 8);
    final entry = DiaryEntry(
        id: 'browser-worker',
        date: at,
        createdAt: at,
        updatedAt: at,
        content:
            List.filled(150, '# 早晨\n散步以后状态很好。\n\n# 下午\n完成工作后休息。').join('\n\n'),
        location: '杭州',
        weather: '晴',
        temperature: '20');
    var ticks = 0;
    var clickHandled = false;
    final button = web.HTMLButtonElement()..textContent = '响应检查';
    button.onclick = ((web.Event e) {
      clickHandled = true;
    }).toJS;
    web.document.body!.append(button);
    final heartbeat = Timer.periodic(const Duration(milliseconds: 10), (_) {
      ticks++;
    });
    Timer(const Duration(milliseconds: 10), () => button.click());
    final rows =
        await call({'operation': 'segments', 'entry': entry.toJson()}) as List;
    final summary = await call(
            {'operation': 'summary', 'entry': entry.toJson(), 'segments': rows})
        as Map;
    await call({
      'operation': 'localEmbedding',
      'text': List.filled(10000, '大规模日记内容').join()
    });
    heartbeat.cancel();
    if (rows.isEmpty ||
        summary['entryId'] != entry.id ||
        !clickHandled ||
        ticks < 2) {
      throw StateError(
          'No UI progress while CPU worker was active: ticks=$ticks click=$clickHandled');
    }
    try {
      await call({'operation': 'unknown'});
      throw StateError('missing error');
    } catch (error) {
      if (error.toString().contains('missing error')) rethrow;
    }
    if (await call({'operation': 'estimate', 'jobs': []}) != null)
      throw StateError('empty ETA');
    web.document.body!.textContent =
        'PASS compiled Dart Worker; embedding parity; segments=${rows.length}; heartbeat=$ticks; click=$clickHandled; error recovery';
  } catch (error) {
    web.document.body!.textContent = 'FAIL $error';
  } finally {
    worker.terminate();
  }
}
