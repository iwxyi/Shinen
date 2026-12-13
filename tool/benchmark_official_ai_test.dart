// Opt-in: requires SHINEN_BENCH_AI_BASE_URL, SHINEN_BENCH_AI_TOKEN,
// SHINEN_BENCH_AI_USER_ID and SHINEN_BENCH_AI_MODEL in the process environment.
// Only the repository's developer fixtures are sent to the test account.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trace_stone/data/models/ai_analysis_job.dart';
import 'package:trace_stone/data/models/app_auth_session.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/repositories/ai_analysis_queue_repository.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/data/repositories/diary_storage_io.dart';
import 'package:trace_stone/data/services/ai_analysis_queue_runner.dart';
import 'package:trace_stone/data/services/ai_client_service.dart';
import 'package:trace_stone/data/services/companion_answer_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  final env = Platform.environment;
  final baseUrl = env['SHINEN_BENCH_AI_BASE_URL'];
  test('official AI queue and complete companion answer', () async {
    final endpoint = Uri.parse(baseUrl!);
    final token = env['SHINEN_BENCH_AI_TOKEN'];
    final userId = int.tryParse(env['SHINEN_BENCH_AI_USER_ID'] ?? '') ?? 0;
    final model = env['SHINEN_BENCH_AI_MODEL'];
    if ((endpoint.scheme != 'https' &&
            !(endpoint.scheme == 'http' && endpoint.host == '127.0.0.1')) ||
        endpoint.userInfo.isNotEmpty ||
        endpoint.hasQuery ||
        endpoint.hasFragment ||
        token == null ||
        token.isEmpty ||
        userId <= 0 ||
        model == null ||
        model.isEmpty) {
      fail('A test session, safe endpoint and pinned model are required.');
    }
    final session =
        AppAuthSession(token: token, userId: userId, mobile: '', appId: '1003');
    if (!session.isValid) fail('The test session has expired.');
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
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      'app.backend.baseUrl': baseUrl,
      'app.auth.session': jsonEncode(session.toJson()),
      'ai.useOfficial': true,
    });
    const diary = DiaryRepository();
    final data = jsonDecode(
        await File('assets/dev/diary_seed_dataset.json').readAsString()) as Map;
    final entries = (data['entries'] as List)
        .cast<Map<String, dynamic>>()
        .map(DiaryEntry.fromJson)
        .toList();
    await diary.saveImportedEntries(entries);
    final byId = {for (final entry in entries) entry.id: entry};
    const target = 'dev-seed-2024-06-09-singapore-arrival';
    final selected = [
      byId['dev-seed-2024-01-20-xiaohong-first']!,
      byId[target]!,
      byId['dev-seed-2025-06-06-xiaohong-boundary']!,
    ];
    final AiClientConfig config;
    try {
      config = await const AiClientService().loadConfig();
    } on Object catch (error) {
      fail('The test model could not be resolved (${error.runtimeType}).');
    }
    if (config.model != model)
      fail('The effective model differs from the pin.');

    const runner = AiAnalysisQueueRunner();
    const queue = AiAnalysisQueueRepository();
    final timer = Stopwatch()..start();
    try {
      for (final entry in selected) {
        await runner.enqueue(entry, start: false);
      }
      await runner.processUntilIdle();
    } on Object catch (error) {
      fail('Queue execution failed (${error.runtimeType}).');
    }
    timer.stop();
    final jobs = await queue.listJobs();
    final completed =
        jobs.where((job) => job.state == AiAnalysisJobState.completed).length;
    // ignore: avoid_print
    print(jsonEncode({
      'operation': 'queue',
      'elapsedMs': timer.elapsedMilliseconds,
      'fixtureEntries': entries.length,
      'completed': completed,
      'jobs': jobs.length,
    }));
    expect(completed, selected.length);
    expect(jobs, hasLength(selected.length));

    timer
      ..reset()
      ..start();
    final answer = await const CompanionAnswerService()
        .answerInConversation('我什么时候实际到的新加坡，不是计划？');
    timer.stop();
    final matched = answer.sources.any((source) => source.sourceId == target);
    final correctDate = RegExp(
      r'(?:2024\s*[-/.年]\s*0?6\s*[-/.月]\s*0?9(?!\d)|'
      r'0?6\s*月\s*0?9\s*[日号]|六月\s*九\s*[日号])',
    ).hasMatch(answer.answer);
    // ignore: avoid_print
    print(jsonEncode({
      'operation': 'companion',
      'elapsedMs': timer.elapsedMilliseconds,
      'fallback': answer.usedFallback,
      'sources': answer.sources.length,
      'expectedSource': matched,
      'expectedArrivalDate': correctDate,
    }));
    expect(answer.usedFallback, isFalse);
    expect(answer.answer.trim(), isNotEmpty);
    expect(matched, isTrue);
    expect(correctDate, isTrue);
  }, skip: baseUrl == null, timeout: const Timeout(Duration(minutes: 15)));
}
