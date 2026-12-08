import 'dart:convert';
import 'package:web/web.dart' as web;
import '../lib/data/services/diary_background_web.dart';
import '../lib/data/models/diary_entry.dart';

Future<void> main() async {
  try {
    final records = List.generate(
        356,
        (i) => jsonEncode({
              'id': '$i',
              'date': '2025-01-01',
              'createdAt': '2025-01-01',
              'content': '正文',
              'title': null,
              'locationDetails': {
                'address': {'city': '杭州'},
                'coordinates': [120.1, 30.2]
              },
              'attachments': []
            }));
    final results = await Future.wait([
      decodeDiaryRecords(records),
      encodeDiaryExport(records, 'json', '2026-12-03'),
      tokenizeInBackground(['晚饭后散步 10 分钟']),
      scoreVectorsInBackground([
        1,
        0
      ], [
        [1, 0],
        [0, 1],
        [0, 0]
      ]),
      parseCsvInBackground(
          'date,title,content\r\n2026-01-01,"a,b","第一行\n第二行 ""引号"""', ','),
      splitTextInBackground('12.31 年末\n第一行\n01.01 新年\n第二行',
          r'^\s*(?<month>\d{1,2})\.(?<day>\d{1,2})\s*(?<title>.*)$', 2026, 0)
    ]);
    if ((results[0] as List).length != 356 ||
        !(results[1] as String).contains('正文'))
      throw StateError('export/decode');
    for (final row in results[0] as List) {
      final entry = DiaryEntry.fromJson(row as Map<String, dynamic>);
      if (entry.locationDetails['address'] is! Map<String, dynamic>)
        throw StateError('nested record map type');
      if (entry.locationDetails['address']['city'] != '杭州')
        throw StateError('location metadata lost');
    }
    if (!(results[2] as List).first.contains('散步')) throw StateError('tokens');
    if ((results[3] as List).join(',') != '1,0,0' &&
        (results[3] as List).join(',') != '1.0,0.0,0.0')
      throw StateError('vectors');
    if ((results[4] as List)[1][2] != '第一行\n第二行 "引号"') throw StateError('csv');
    if ((results[5] as List)[1]['year'] != 2027) throw StateError('rollover');
    try {
      await decodeJsonInBackground('{broken');
      throw StateError('missing error');
    } catch (error) {
      if (error.toString().contains('missing error')) rethrow;
    }
    if ((await decodeJsonInBackground('{"ok":true}')) is! Map<String, dynamic>)
      throw StateError('JSON map runtime type');
    if ((await decodeJsonInBackground('{"ok":true}') as Map)['ok'] != true)
      throw StateError('worker recovery');
    final embeddingIds = await findEmbeddingIdsInBackground([
      '{"id":"wanted","entryId":"target","vector":[0.1,0.2]}',
      '{"id":"other","entryId":"other","vector":[0.3]}',
      '{broken',
      'null',
      '[]',
      '{"entryId":"target"}'
    ], 'target');
    if (embeddingIds.join(',') != 'wanted') throw StateError('embedding IDs');
    web.document.body!.textContent =
        'PASS 356 records; concurrent worker JSON/text/CSV/token/vector tasks and recovery';
  } catch (error) {
    web.document.body!.textContent = 'FAIL $error';
  }
}
