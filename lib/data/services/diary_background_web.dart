// ignore_for_file: deprecated_member_use, avoid_web_libraries_in_flutter
import 'dart:async';
import 'dart:convert';
import 'dart:html' as html;

// Hidden tabs can batch consecutive zero-delay timers a minute apart. Yield
// to a browser task without making each page of records wait for a timer.
Future<void> yieldDiaryWork() async {
  if (html.document.hidden != true) {
    return Future<void>.delayed(Duration.zero);
  }
  final channel = html.MessageChannel();
  try {
    final ready = channel.port1.onMessage.first;
    channel.port2.postMessage(null);
    await ready;
  } finally {
    channel.port1.close();
    channel.port2.close();
  }
}

html.Worker? _worker;
final _requests = <int, Completer<Object?>>{};
int _nextRequest = 0;

html.Worker _backgroundWorker() {
  if (_worker case final worker?) return worker;
  final url =
      html.Url.createObjectUrlFromBlob(html.Blob([_source], 'text/javascript'));
  final worker = html.Worker(url);
  html.Url.revokeObjectUrl(url);
  _worker = worker;
  worker.onMessage.listen((event) {
    final data = event.data as Map;
    final result = _requests.remove(data['id']);
    if (result == null) return;
    if (data['error'] != null) {
      result.completeError(StateError(data['error'] as String));
    } else {
      result.complete(data['value']);
    }
  });
  worker.onError.listen((event) {
    if (!identical(_worker, worker)) return;
    _worker = null;
    worker.terminate();
    final pending = _requests.values.toList();
    _requests.clear();
    for (final result in pending) {
      result.completeError(StateError('Diary worker failed'));
    }
  });
  return worker;
}

Future<Object?> _run(String operation, List<String> records,
    {String? format, String? exportedAt, Object? payload}) {
  final worker = _backgroundWorker();
  final id = ++_nextRequest;
  final result = Completer<Object?>();
  _requests[id] = result;
  try {
    worker.postMessage({
      'id': id,
      'operation': operation,
      'records': records,
      'format': format,
      'exportedAt': exportedAt,
      'payload': payload
    });
  } catch (error, stack) {
    _requests.remove(id);
    result.completeError(error, stack);
  }
  return result.future;
}

Future<List<Map<String, dynamic>>> decodeDiaryRecords(
    List<String> records) async {
  if (records.isEmpty) return [];
  final result = await _typedJson(await _run('decode', records)) as List;
  return result.cast<Map<String, dynamic>>();
}

Future<String> encodeDiaryExport(
        List<String> records, String format, String exportedAt) async =>
    await _run('export', records, format: format, exportedAt: exportedAt)
        as String;

Future<Object?> decodeJsonInBackground(String source) async {
  return _typedJson(await _run('json', [source]));
}

// Structured cloning from a Worker produces untyped maps at every depth.
// Reconstruct the complete tree before passing records to model parsers.
Future<Object?> _typedJson(Object? raw) async {
  final pending = <(Object, Object)>[];
  Object? typed(Object? value) {
    if (value is Map) {
      final target = <String, dynamic>{};
      pending.add((value, target));
      return target;
    }
    if (value is List) {
      final target = <dynamic>[];
      pending.add((value, target));
      return target;
    }
    return value;
  }

  final result = typed(raw);
  var processed = 0;
  while (pending.isNotEmpty) {
    final (source, target) = pending.removeLast();
    if (source is Map) {
      for (final item in source.entries) {
        (target as Map<String, dynamic>)[item.key as String] =
            typed(item.value);
        if (++processed % 128 == 0) await yieldDiaryWork();
      }
    } else {
      for (final value in source as List) {
        (target as List).add(typed(value));
        if (++processed % 128 == 0) await yieldDiaryWork();
      }
    }
  }
  return result;
}

Future<List<double>> scoreVectorsInBackground(
    List<double> query, List<List<double>> vectors) async {
  final values = await _run('vectors', [], payload: [query, vectors]) as List;
  return values.map((value) => (value as num).toDouble()).toList();
}

Future<List<List<String>>> tokenizeInBackground(List<String> texts) async {
  final values = await _run('tokens', texts) as List;
  return values.map((row) => (row as List).cast<String>()).toList();
}

Future<List<List<String>>> parseCsvInBackground(
    String source, String delimiter) async {
  final values = await _run('csv', [source, delimiter]) as List;
  return values.map((row) => (row as List).cast<String>()).toList();
}

Future<List<Map<String, dynamic>>> splitTextInBackground(
    String source, String pattern, int? startYear, int skipLines) async {
  final values =
      await _run('text', [source, pattern, jsonEncode(startYear), '$skipLines'])
          as List;
  return values.map((row) => Map<String, dynamic>.from(row as Map)).toList();
}

Future<List<List<String>?>> readEmbeddingOwners(List<String> records) async {
  final values = await _run('embeddingOwners', records) as List;
  return values.map((value) => (value as List?)?.cast<String>()).toList();
}

const _source = r'''
self.onmessage = function(event) {
  try {
    const task = event.data;
    if (task.operation === 'embeddingOwners') {
      const owners = task.records.map(raw => {
        try {
          const value = JSON.parse(raw);
          if (value && typeof value === 'object' && !Array.isArray(value)) {
            return [String(value.id ?? ''), String(value.entryId ?? ''), String(value.sourceType ?? '')];
          }
        } catch (_) { /* Ignore corrupt legacy records. */ }
        return null;
      });
      self.postMessage({id:task.id,value:owners});return;
    }
    if(task.operation==='text'){
      const regex=new RegExp(task.records[1]);let year=JSON.parse(task.records[2]),prev=null,current=null,body=[];const rows=[];
      function flush(){if(current){current.body=body.join('\n').trim();rows.push(current);}body=[];}
      for(const line of task.records[0].split(/\r\n|\n|\r/).slice(Number(task.records[3]))){
        const match=regex.exec(line);
        if(!match){if(line.trim()!=='---'&&current)body.push(line);continue;}
        const g=match.groups||{},month=Number(g.month),day=Number(g.day),explicit=g.year?Number(g.year):null;
        if(!month||!day)throw Error('正则缺少 month 或 day 分组');
        if(explicit===null&&year===null)throw Error('当前格式没有年份，需要填写起始年份');
        if(explicit===null&&prev!==null&&month<prev)year++;prev=month;flush();
        current={year:explicit===null?year:explicit,month:month,day:day,title:(g.title||'').trim()};
      }
      flush();self.postMessage({id:task.id,value:rows});return;
    }
    if (task.operation === 'csv') {
      const source=task.records[0].replace(/\r\n/g,'\n').replace(/\r/g,'\n'), delimiter=task.records[1];
      const rows=[]; let row=[],cell='',quoted=false;
      for(let i=0;i<source.length;i++){
        const c=source[i];
        if(c==='"'){
          if(quoted && i+1<source.length && source[i+1]==='"'){cell+='"';i++;}else{quoted=!quoted;}
        }else if(c===delimiter && !quoted){row.push(cell);cell='';}
        else if(c==='\n' && !quoted){row.push(cell);cell='';if(row.some(v=>v.trim().length))rows.push(row);row=[];}
        else{cell+=c;}
      }
      row.push(cell);if(row.some(v=>v.trim().length))rows.push(row);
      self.postMessage({id:task.id,value:rows});return;
    }
    if (task.operation === 'tokens') {
      const values=task.records.map(text=>{
        const result=new Set();
        for(const part of text.replace(/[\s\n\r\t，。！？；：、“”‘’（）《》【】,.!?;:#>*_`\[\](){}/\\-]+/g,' ').trim().split(' ')){
          const value=part.trim(); if(value.length>=2)result.add(value);
          if(value.length>=4)for(let i=0;i<=value.length-2;i++)result.add(value.substring(i,i+2));
        }
        return Array.from(result);
      }); self.postMessage({id:task.id,value:values}); return;
    }
    if (task.operation === 'json') {
      self.postMessage({id:task.id,value:JSON.parse(task.records[0])}); return;
    }
    if (task.operation === 'vectors') {
      const data=task.payload, q=data[0];
      self.postMessage({id:task.id,value:data[1].map(v=>{
        let dot=0,an=0,bn=0;
        for(let i=0;i<Math.min(q.length,v.length);i++){dot+=q[i]*v[i];an+=q[i]*q[i];bn+=v[i]*v[i];}
        return an===0||bn===0?0:dot/(Math.sqrt(an)*Math.sqrt(bn));
      })}); return;
    }
    const entries = task.records.map(raw => JSON.parse(raw));
    if (task.operation === 'decode') {
      entries.sort((a,b) => new Date(b.date) - new Date(a.date) || new Date(b.createdAt || 0) - new Date(a.createdAt || 0));
      self.postMessage({id:task.id,value: entries});
      return;
    }
    entries.sort((a,b) => a.date.localeCompare(b.date) || a.createdAt.localeCompare(b.createdAt));
    const value = task.format === 'json'
      ? JSON.stringify({app:'Shinen',exportedAt:task.exportedAt,entries:entries},null,2)
      : entries.map(entry => '【'+entry.date.substring(0,10).replace(/-/g,'.')+'】'+
          (entry.title ? ' '+entry.title : '')+'\n\n'+entry.content.trim()).join('\n\n---\n\n');
    self.postMessage({id:task.id,value:value});
  } catch(error) { self.postMessage({id:event.data.id,error:String(error)}); }
};
''';
