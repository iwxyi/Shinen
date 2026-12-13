// Local end-to-end measurement with fixed model responses over HTTP.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trace_stone/data/models/ai_research_session.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/repositories/ai_research_session_repository.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/data/repositories/diary_storage_io.dart';
import 'package:trace_stone/data/repositories/sync_preferences.dart' as journal;
import 'package:trace_stone/data/services/ai_diary_timeline_service.dart';
import 'package:trace_stone/data/services/companion_answer_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  test('complete companion flow with replayed model decisions over HTTP',
      () async {
    sqfliteFfiInit();
    final database = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        singleInstance: false,
        version: 2,
        onCreate: (db, _) async {
          await db.execute(
              'CREATE TABLE records (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
          await db.execute(
              'CREATE TABLE dates (id TEXT PRIMARY KEY, day TEXT NOT NULL)');
          await db.execute('CREATE INDEX dates_day ON dates(day)');
        },
      ),
    );
    addTearDown(database.close);
    DiaryRepository.useStorageForTesting(SqliteDiaryStorage(database));
    journal.SharedPreferences.useDatabaseForTesting = true;
    addTearDown(() => journal.SharedPreferences.useDatabaseForTesting = false);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var turns = 0;
    var groundedTurns = 0;
    var embeddingRequests = 0;
    const answer = '你记录了参与槐花项目。';
    server.listen((request) async {
      final payload =
          jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      request.response.headers.contentType = ContentType.json;
      if (request.uri.path.endsWith('/embeddings')) {
        embeddingRequests++;
        request.response.write(jsonEncode({
          'data': [
            {
              'embedding': [1.0, 0.0]
            }
          ]
        }));
      } else if (request.uri.path.endsWith('/chat/completions') &&
          payload['model'] == 'replay') {
        final decision = switch (turns++ % 3) {
          0 => {
              'action': 'timeline',
              'terms': ['从未出现的专用词']
            },
          1 => {'action': 'search', 'query': '槐花项目'},
          _ => {
              'action': 'answer',
              'answer': answer,
              'claims': [
                {
                  'text': answer,
                  'refs': ['T1', 'T2']
                }
              ],
            },
        };
        if (decision['action'] == 'answer') {
          final user = (payload['messages'] as List).last['content'] as String;
          final turn = jsonDecode(user) as Map;
          final refs = {
            for (final result in turn['results'] as List)
              if (result['matches'] case final List matches)
                for (final match in matches)
                  if (match case final Map item) item['ref'],
          };
          if (refs.containsAll(['T1', 'T2']) && user.contains('记录了参与槐花项目')) {
            groundedTurns++;
          }
        }
        request.response.write(jsonEncode({
          'choices': [
            {
              'message': {'content': jsonEncode(decision)}
            }
          ],
        }));
      } else {
        request.response.statusCode = HttpStatus.notFound;
      }
      await request.response.close();
    });
    SharedPreferences.setMockInitialValues({
      'ai.useOfficial': false,
      'ai.baseUrl': 'http://127.0.0.1:${server.port}/v1',
      'ai.apiKey': 'loopback-fixture',
      'ai.model': 'replay',
    });
    await const DiaryRepository().saveImportedEntries([
      for (var i = 0; i < 2400; i++)
        DiaryEntry(
          id: 'replay-$i',
          date: DateTime(2017, 1, i + 1),
          createdAt: DateTime(2017, 1, i + 1),
          updatedAt: DateTime(2017, 1, i + 1),
          content: i < 6 ? '今天记录了参与槐花项目，和朋友讨论了分工。' : '日常记录。',
          location: '',
          weather: '',
          temperature: null,
        ),
    ]);

    const sessions = AiResearchSessionRepository();
    final sessionIds = <String>[];
    for (var run = 1; run <= 3; run++) {
      final diary = _CountedDiaries();
      final embeddingsBefore = embeddingRequests;
      final stopwatch = Stopwatch()..start();
      final result = await CompanionAnswerService(
        timelineService: AiDiaryTimelineService(diaryRepository: diary),
      ).answerInConversation('这些日记里，我怎么参与这个项目？');
      stopwatch.stop();
      expect(result.usedFallback, isFalse);
      expect(result.answer, contains(answer));
      expect(result.sources, hasLength(2));
      expect(groundedTurns, run);
      expect(turns, run * 3);
      sessionIds.add((await sessions.getLastSession())!.id);
      // ignore: avoid_print
      print(jsonEncode({
        'run': run,
        'corpus': 2400,
        'elapsedUs': stopwatch.elapsedMicroseconds,
        'timelineSingleReads': diary.single,
        'timelineBatchReads': diary.batch,
        'modelResponses': 3,
        'embeddingRequests': embeddingRequests - embeddingsBefore,
      }));
    }
    await journal.SharedPreferences.flush();
    SharedPreferences.setMockInitialValues({});
    expect(sessionIds.toSet(), hasLength(3));
    for (final id in sessionIds) {
      final session = await sessions.getSession(id);
      expect(session?.state, AiResearchSessionState.completed);
      expect(session?.answerPreview, contains(answer));
      expect(session?.evidenceCount, greaterThanOrEqualTo(2));
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}

class _CountedDiaries extends DiaryRepository {
  int single = 0;
  int batch = 0;

  @override
  Future<DiaryEntry?> getEntryById(String id) {
    single++;
    return super.getEntryById(id);
  }

  @override
  Future<List<DiaryEntry>> getEntriesByIds(Iterable<String> ids) {
    batch++;
    return super.getEntriesByIds(ids);
  }
}
