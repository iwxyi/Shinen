import 'dart:convert';
import 'package:web/web.dart' as web;
import '../lib/data/repositories/diary_storage_backend.dart';
import '../lib/data/repositories/diary_storage_web.dart';
import '../lib/data/services/diary_background_web.dart';
import '../lib/data/models/diary_entry.dart';
import '../lib/data/models/narrative_thread.dart';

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
    final owners = await readEmbeddingOwners([
      '{"id":"wanted","entryId":"target","sourceType":"summary","vector":[0.1,0.2]}',
      '{"id":"other","entryId":"other","vector":[0.3]}',
      '{broken',
      'null',
      '[]',
      '{"entryId":"target"}'
    ]);
    if (jsonEncode(owners) !=
        '[["wanted","target","summary"],["other","other",""],null,null,null,["","target",""]]') {
      throw StateError('embedding owner projection');
    }
    final storage = await openDiaryStorage();
    const setting = 'browser.diary-test.preference';
    const diary = 'diary.entries.browser-test';
    const first = '{"id":"browser-test","date":"2026-01-02"}';
    const second = '{"id":"browser-test","date":"2026-02-03"}';
    Future<Map<String, String>> dates() =>
        storage.dates('2026-01-01', '2026-03-01');
    if (!await storage.compareAndWrite({setting: null}, {setting: 'value'}) ||
        await storage.compareAndWrite({setting: null}, {setting: 'stale'}) ||
        await storage.read(setting) != 'value' ||
        (await dates()).isNotEmpty) {
      throw StateError('record-only conditional write');
    }
    if (!await storage.compareAndWrite({diary: null}, {diary: first}) ||
        await storage.compareAndWrite({diary: null}, {diary: second}) ||
        await storage.read(diary) != first ||
        (await dates())['browser-test'] != '2026-01-02') {
      throw StateError('diary and date conditional write');
    }
    if (!await storage.compareAndWrite({diary: first}, {diary: second}) ||
        await storage.read(diary) != second ||
        (await dates())['browser-test'] != '2026-02-03') {
      throw StateError('diary and date update');
    }
    await storage.write({diary: null, setting: null});
    if (await storage.read(diary) != null || (await dates()).isNotEmpty) {
      throw StateError('diary and date removal');
    }
    await _verifyNarrativeStorage(storage);
    web.document.body!.textContent =
        'PASS 356 records; worker recovery and IndexedDB atomic diary, narrative and sync journal writes';
  } catch (error) {
    web.document.body!.textContent = 'FAIL $error';
  }
}

Future<void> _verifyNarrativeStorage(DiaryStorage storage) async {
  final date = DateTime(2025, 12, 19);
  final original = DiaryEntry(
    id: 'browser-narrative',
    date: date,
    createdAt: date,
    updatedAt: date,
    content: '我决定见面时再问清楚。',
    location: '',
    weather: '',
    temperature: null,
  );
  const type = NarrativeThreadType.pattern;
  const name = '当面核对';
  final threadId = ThreadObservation.idFor(type, name);
  final quote = ThreadEvidence.anchor(
      original, original.content, ThreadIncrement.newEvidence, '当面确认经过', date);
  final diaryKey = 'diary.entries.${original.id}';
  final archiveKey = '${narrativeArchivePrefix}observations.v2.${original.id}';
  final verdict = NarrativeVerdict('browser-verdict', 'browser-proposal',
      [threadId], '当面问可能是为了保留解释的空间。', ProposalVerdict.overstated, date,
      hypothesisKey: '当面确认', note: '那次只是顺路。');
  final verdictKey = '${narrativeArchivePrefix}verdicts.v2.${verdict.id}';
  final diaryValue = jsonEncode(original.toJson());
  final archiveValue =
      jsonEncode([ThreadObservation(threadId, type, name, quote).toJson()]);
  final verdictValue = jsonEncode(verdict.toJson());
  String suffix(String key) => base64Url.encode(utf8.encode(key));
  String mirror(String key) => 'sync.aux.value.${suffix(key)}';
  String pending(String key) => 'sync.aux.pending.${suffix(key)}';
  if (!await storage.compareAndWrite({
    diaryKey: null
  }, {
    diaryKey: diaryValue,
    archiveKey: archiveValue,
    verdictKey: verdictValue,
  })) throw StateError('archive initial commit');
  final saved = await storage.readMany([
    archiveKey,
    verdictKey,
    mirror(archiveKey),
    mirror(verdictKey),
    pending(archiveKey),
    pending(verdictKey)
  ]);
  if (saved[mirror(archiveKey)] != jsonEncode(archiveValue) ||
      saved[mirror(verdictKey)] != jsonEncode(verdictValue) ||
      saved[pending(archiveKey)] == null ||
      saved[pending(verdictKey)] == null) {
    throw StateError('archive sync journal');
  }
  final stored = ThreadObservation.fromJson(
      (jsonDecode(saved[archiveKey]!) as List).single as Map<String, dynamic>);
  final restored = NarrativeVerdict.fromJson(
      jsonDecode(saved[verdictKey]!) as Map<String, dynamic>);
  if (!stored.evidence.matches(original) ||
      restored.note != verdict.note ||
      restored.hypothesisKey != verdict.hypothesisKey)
    throw StateError('archive evidence and verdict round trip');
  if (await storage.compareAndWrite({diaryKey: null}, {archiveKey: '[]'}) ||
      await storage.read(archiveKey) != archiveValue ||
      await storage.read(pending(archiveKey)) != saved[pending(archiveKey)]) {
    throw StateError('stale narrative write changed IndexedDB or its journal');
  }
  await storage.write({diaryKey: null, archiveKey: null, verdictKey: null});
  if (await storage.read(mirror(archiveKey)) != 'null' ||
      await storage.read(archiveKey) != null) {
    throw StateError('archive deletion journal');
  }
}
