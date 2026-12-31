import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/app/trace_stone_app.dart';
import 'package:trace_stone/core/errors/app_error_reporter.dart';
import 'package:trace_stone/core/routing/app_routes.dart';
import 'package:trace_stone/core/widgets/animated_queue_progress.dart';
import 'package:trace_stone/core/widgets/app_error_overlay.dart';
import 'package:trace_stone/core/widgets/simple_markdown_text.dart';
import 'package:trace_stone/data/models/ai_analysis_job.dart';
import 'package:trace_stone/data/models/ai_embedding.dart';
import 'package:trace_stone/data/models/ai_feedback.dart';
import 'package:trace_stone/data/models/ai_profile_preference.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/models/diary_analysis_status.dart';
import 'package:trace_stone/data/models/diary_insight.dart';
import 'package:trace_stone/data/models/ai_prompt_trace.dart';
import 'package:trace_stone/data/models/ai_retrieval_trace.dart';
import 'package:trace_stone/data/models/ai_research_session.dart';
import 'package:trace_stone/data/models/app_auth_session.dart';
import 'package:trace_stone/data/models/app_lock_settings.dart';
import 'package:trace_stone/data/models/companion_answer.dart';
import 'package:trace_stone/data/models/narrative_proposal.dart';
import 'package:trace_stone/data/models/narrative_thread.dart';
import 'package:trace_stone/data/models/memory_entry.dart';
import 'package:trace_stone/data/models/period_summary.dart';
import 'package:trace_stone/data/models/stone_task.dart';
import 'package:trace_stone/data/repositories/ai_analysis_queue_repository.dart';
import 'package:trace_stone/data/repositories/ai_analysis_queue_bus.dart';
import 'package:trace_stone/data/repositories/ai_embedding_repository.dart';
import 'package:trace_stone/data/repositories/ai_feedback_repository.dart';
import 'package:trace_stone/data/repositories/ai_profile_preference_repository.dart';
import 'package:trace_stone/data/repositories/ai_prompt_trace_repository.dart';
import 'package:trace_stone/data/repositories/ai_retrieval_trace_repository.dart';
import 'package:trace_stone/data/repositories/ai_research_session_repository.dart';
import 'package:trace_stone/data/repositories/app_lock_repository.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/data/repositories/entry_summary_repository.dart';
import 'package:trace_stone/data/repositories/insight_repository.dart';
import 'package:trace_stone/data/repositories/memory_repository.dart';
import 'package:trace_stone/data/repositories/period_summary_repository.dart';
import 'package:trace_stone/data/repositories/stone_task_repository.dart';
import 'package:trace_stone/data/services/app_lock_authenticator.dart';
import 'package:trace_stone/data/services/ai_context_builder.dart';
import 'package:trace_stone/data/services/ai_feedback_service.dart';
import 'package:trace_stone/data/services/app_startup_service.dart';
import 'package:trace_stone/data/services/webdav_auto_sync.dart';
import 'package:trace_stone/data/services/companion_answer_service.dart';
import 'package:trace_stone/data/services/embedding_service.dart';
import 'package:trace_stone/data/services/entry_summary_service.dart';
import 'package:trace_stone/data/services/period_summary_service.dart';
import 'package:trace_stone/features/auth/presentation/account_page.dart';
import 'package:trace_stone/features/ai_insight/presentation/ai_feedback_bar.dart';
import 'package:trace_stone/features/ai_insight/presentation/insight_page.dart';
import 'package:trace_stone/features/ai_insight/presentation/narrative_verdict_actions.dart';
import 'package:trace_stone/features/companion/presentation/companion_page.dart';
import 'package:trace_stone/features/diary/presentation/diary_edit_page.dart';
import 'package:trace_stone/features/diary/presentation/diary_preview_dialog.dart';
import 'package:trace_stone/features/diary/presentation/today_page.dart';
import 'package:trace_stone/features/relationships/presentation/relationships_page.dart';
import 'package:trace_stone/features/review/presentation/review_page.dart';
import 'package:trace_stone/features/settings/presentation/calendar_memory_page.dart';
import 'package:trace_stone/features/settings/presentation/custom_ai_page.dart';
import 'package:trace_stone/features/settings/presentation/diary_lock_page.dart';
import 'package:trace_stone/features/settings/presentation/ai_debug_page.dart';
import 'package:trace_stone/features/settings/presentation/ai_task_queue_page.dart';
import 'package:trace_stone/features/settings/presentation/memory_management_page.dart';
import 'package:trace_stone/features/settings/presentation/recycle_bin_page.dart';
import 'package:trace_stone/features/search/presentation/search_page.dart';
import 'package:trace_stone/features/shaping_stone/presentation/shaping_stone_page.dart';

import 'flutter_test_config.dart' show TestDiaryStorage;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    // Secure storage has no native plugin in widget tests. Complete reads
    // immediately so fixture creation can await embeddings before pumping.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async {
        if (call.method == 'read') return null;
        throw MissingPluginException();
      },
    );
  });
  testWidgets('publishes errors reported during build after the frame',
      (tester) async {
    AppErrorReporter.clear();
    addTearDown(AppErrorReporter.clear);
    await tester.pumpWidget(MaterialApp(
      home: AppErrorOverlay(
        child: Builder(builder: (context) {
          AppErrorReporter.report(
            StateError('analysis result render failed'),
            StackTrace.current,
            source: 'test',
          );
          return const SizedBox.shrink();
        }),
      ),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(
        find.textContaining('analysis result render failed'), findsOneWidget);
  });

  testWidgets('shows a copyable diagnostic for uncaught errors',
      (tester) async {
    AppErrorReporter.clear();
    await tester.pumpWidget(const MaterialApp(
      home: AppErrorOverlay(child: SizedBox.shrink()),
    ));

    AppErrorReporter.report(
      StateError('unexpected queue state'),
      StackTrace.fromString('test stack trace'),
      source: 'test',
    );
    await tester.pump();

    expect(find.textContaining('发生未处理错误'), findsOneWidget);
    final report = AppErrorReporter.latest.value;
    expect(report?.diagnosticText, contains('test stack trace'));

    AppErrorReporter.clear();
  });

  testWidgets(
      'profile cloud sync entry follows enabled state and live progress',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 850));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    WebDavAutoSync.enabled.value = false;
    WebDavAutoSync.status.value = '';
    addTearDown(() {
      WebDavAutoSync.cancel();
      WebDavAutoSync.enabled.value = false;
      WebDavAutoSync.status.value = '';
    });
    await tester.pumpWidget(const TraceStoneApp());
    await tester.tap(find.text('我'));
    await _settle(tester);
    expect(find.text('WebDAV 云同步'), findsNothing);
    WebDavAutoSync.enabled.value = true;
    WebDavAutoSync.status.value = '等待同步';
    await tester.pump();
    await tester.scrollUntilVisible(find.text('WebDAV 云同步'), 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('等待同步'), findsOneWidget);
    final title = find.text('WebDAV 云同步');
    expect(tester.getCenter(find.text('等待同步')).dy,
        closeTo(tester.getCenter(title).dy, 1));
    expect(tester.getTopLeft(find.text('等待同步')).dx,
        greaterThan(tester.getTopLeft(title).dx));
    WebDavAutoSync.status.value = '正在同步 3/20 篇';
    await tester.pump();
    expect(find.text('正在同步 3/20 篇'), findsOneWidget);
    WebDavAutoSync.status.value = '同步完成';
    await tester.pump();
    expect(find.text('同步完成'), findsOneWidget);
    WebDavAutoSync.status.value = '同步失败：network details';
    await tester.pump();
    expect(find.text('备份或同步失败，点击查看详情'), findsOneWidget);
    expect(
        tester.getTopLeft(find.text('备份或同步失败，点击查看详情')).dy,
        greaterThan(tester.getTopLeft(title).dy));
    expect(find.textContaining('network details'), findsNothing);
    WebDavAutoSync.enabled.value = false;
    await tester.pump();
    expect(find.text('WebDAV 云同步'), findsNothing);
  });

  testWidgets('shows simplified main tabs', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const TraceStoneApp());

    expect(find.text('今日'), findsWidgets);
    expect(find.text('时光'), findsOneWidget);
    expect(find.text('树洞'), findsOneWidget);
    expect(find.text('我'), findsOneWidget);
  });

  testWidgets(
      'tab switching preserves chat input and hides inactive page semantics',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const TraceStoneApp());
    await _settle(tester);
    Future<void> select(String label) async {
      await tester.tap(find.descendant(
          of: find.byType(NavigationBar), matching: find.text(label)));
      await _settle(tester);
    }

    await select('树洞');
    await tester.enterText(find.byType(TextField), '保留未发送的内容');
    await select('我');
    expect(find.text('保留未发送的内容'), findsNothing);
    await select('时光');
    await select('树洞');
    expect(find.text('保留未发送的内容'), findsOneWidget);
    await select('今日');
    expect(find.text('保留未发送的内容'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('resumes AI queue when app returns to foreground',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    var resumeCount = 0;
    final startupService = AppStartupService(
      resumeAiQueue: () async {
        resumeCount += 1;
      },
    );
    await tester.pumpWidget(TraceStoneApp(startupService: startupService));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 700));

    expect(resumeCount, 1);
  });

  testWidgets('app lock gate requires pin on startup', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = _FakeAppLockSecureStore();
    final repository = AppLockRepository(secureStore: store);
    await repository.setLocalSecret(
      method: AppLockMethod.pin,
      secret: '1234',
      requireAfterSeconds: 0,
    );

    await tester.pumpWidget(TraceStoneApp(
      appLockRepository: repository,
      appLockAuthenticator: const _FakeAppLockAuthenticator(),
      startupService: AppStartupService(resumeAiQueue: () async {}),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('拾年已锁定'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '0000');
    await tester.tap(find.widgetWithText(FilledButton, '解锁'));
    await _settle(tester);
    expect(find.text('密码不正确'), findsOneWidget);
    expect(find.text('拾年已锁定'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '1234');
    await tester.tap(find.widgetWithText(FilledButton, '解锁'));
    await _settle(tester);
    expect(find.text('拾年已锁定'), findsNothing);
    expect(find.text('今日'), findsWidgets);
  });

  testWidgets('companion keeps chat free of feedback actions',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final service = _ControllableCompanionAnswerService(
      interpretations: const ['压力可能来自同时处理多件事。'],
    );
    await tester
        .pumpWidget(MaterialApp(home: CompanionPage(answerService: service)));
    await _settle(tester);
    final input = find.byType(TextField);
    await tester.enterText(input, '为什么总觉得累？');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    service.complete();
    await _settle(tester);
    expect(find.text('回应这些解释'), findsNothing);
    expect(find.byTooltip('给出你的看法'), findsNothing);
    await tester.enterText(input, '不对，我不是这个意思');
    expect(tester.widget<TextField>(input).controller!.text, '不对，我不是这个意思');
    expect(service.requests, 1);
  });

  testWidgets('companion starters prepare editable drafts without sending',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final service = _ControllableCompanionAnswerService();
    tester.view.physicalSize = const Size(360, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester
        .pumpWidget(MaterialApp(home: CompanionPage(answerService: service)));
    await _settle(tester);

    expect(find.text('从哪里聊起？'), findsNothing);
    await tester.tap(find.text('回看一段变化'));
    await _settle(tester);
    final input = find.byType(TextField);
    final controller = tester.widget<TextField>(input).controller!;
    expect(controller.text, '我想回看自己在这件事上的变化：');
    expect(controller.selection.baseOffset, controller.text.length);
    expect(service.requests, 0);
    await tester.enterText(input, '我想保留的内容');
    await tester.tap(find.text('找回一篇日记'));
    await _settle(tester);
    expect(controller.text, '我想保留的内容\n\n帮我找找以前写过的一件事：');
    expect(service.requests, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('related diary previews preserve the full reader history',
      (tester) async {
    SharedPreferences.setMockInitialValues({'ai.analysis.jobs.paused': true});
    final now = DateTime.now();
    const diary = DiaryRepository();
    for (final (id, date, content) in [
      ('today-conversation-current', now, '今天开始想重新安排周末。'),
      (
        'today-conversation-past',
        now.subtract(const Duration(days: 35)),
        '以前把周末留给家人。'
      ),
    ]) {
      await diary.saveEntry(DiaryEntry(
          id: id,
          date: date,
          createdAt: date,
          updatedAt: date,
          content: content,
          title: id.endsWith('past') ? '留给家人的周末' : '今天的周末安排',
          location: '',
          weather: '',
          temperature: null));
    }
    await const InsightRepository().saveInsight(DiaryInsight.fromJson({
      'entryId': 'today-conversation-current',
      'entryDate': now.toIso8601String(),
      'reflection': '周末的安排似乎变了。',
      'relatedMemories': [
        {
          'entryId': 'today-conversation-past',
          'title': '留给家人的周末',
          'reason': '同样在想怎么安排周末。'
        },
      ],
    }));
    await const InsightRepository().saveInsight(DiaryInsight.fromJson({
      'entryId': 'today-conversation-past',
      'entryDate': now.subtract(const Duration(days: 35)).toIso8601String(),
      'reflection': '你把周末留给了家人。',
      'relatedMemories': [
        {'entryId': 'today-conversation-current', 'title': '今天的周末安排'},
      ],
    }));
    await tester.pumpWidget(const MaterialApp(
        onGenerateRoute: AppRoutes.onGenerateRoute, home: TodayPage()));
    await _settle(tester);

    final related = find.text('关联日记 1 篇');
    await tester.scrollUntilVisible(related, 250,
        scrollable: find.byType(Scrollable).first);
    await _settle(tester);
    final past = find.ancestor(
      of: find.textContaining('留给家人的周末'),
      matching: find.byType(TextButton),
    );
    expect(past, findsNothing);
    await tester.tap(related);
    await _settle(tester);
    expect(past, findsOneWidget);
    expect(find.text('继续聊'), findsNothing);
    await tester.tap(past);
    await _settle(tester);
    final preview = find.byType(DiaryPreviewDialog);
    final open = find.widgetWithText(FilledButton, '打开完整日记');
    expect(preview, findsOneWidget);
    expect(find.text('以前把周末留给家人。', findRichText: true), findsOneWidget);
    final previewBounds = tester.getRect(
        find.descendant(of: preview, matching: find.byType(PageView)));
    await tester.tap(open);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final readerPaper =
        find.byKey(const ValueKey('diary-reader-expanding-paper'));
    final expanding = tester.getRect(readerPaper);
    expect(expanding.width, greaterThan(previewBounds.width));
    expect((expanding.center - previewBounds.center).distance, lessThan(24));
    expect(preview, findsOneWidget);
    await _settle(tester);
    expect(preview, findsNothing);
    final pastReader = find.byWidgetPredicate((widget) =>
        widget is DiaryEditPage && widget.entryId == 'today-conversation-past');
    final pastRelated = find.descendant(of: pastReader, matching: related);
    await tester.ensureVisible(pastRelated);
    await tester.tap(pastRelated);
    await _settle(tester);
    final currentLink = find.ancestor(
      of: find.descendant(
          of: pastReader, matching: find.textContaining('今天的周末安排')),
      matching: find.byType(TextButton),
    );
    await tester.ensureVisible(currentLink);
    await tester.tap(currentLink);
    await _settle(tester);
    expect(preview, findsOneWidget);
    await tester.tap(open);
    await _settle(tester);
    final activeReader = find.byElementPredicate((element) =>
        element.widget is DiaryReader && ModalRoute.isCurrentOf(element) == true);
    expect(
      tester.widget<DiaryReader>(activeReader).sequence.id,
      'today-conversation-current',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(
      tester.widget<DiaryReader>(activeReader).sequence.id,
      'today-conversation-past',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(find.byType(TodayPage), findsOneWidget);
  });

  testWidgets('companion page shows progress before revealing answer',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime(2026, 7, 3);
    await const DiaryRepository().saveEntry(DiaryEntry(
      id: 'companion-diary-source',
      date: date,
      createdAt: date,
      updatedAt: date,
      content: '那天我把工作时段和休息分开。',
      location: '',
      weather: '',
      temperature: null,
    ));
    final service = _ControllableCompanionAnswerService();
    await tester.pumpWidget(MaterialApp(
      home: CompanionPage(
        answerService: service,
        developerModeFuture: Future.value(false),
      ),
    ));
    await _settle(tester);

    await tester.enterText(find.byType(TextField), '最近我在担心什么？');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));

    expect(find.text('查找相关记录'), findsOneWidget);
    expect(find.text('睡眠'), findsNothing);

    service.complete();
    await tester.pumpAndSettle(const Duration(milliseconds: 20));

    expect(
      find.textContaining('你最近反复提到睡眠和工作节奏', findRichText: true),
      findsOneWidget,
    );
    expect(find.text('7月3日日记'), findsNothing);
    final related = find.text('相关日记 1 篇');
    await tester.ensureVisible(related);
    await tester.tap(related);
    await _settle(tester);
    expect(find.text('7月3日日记'), findsOneWidget);
    expect(find.text('复制问答'), findsNothing);
    expect(find.text('查找相关记录'), findsNothing);
    final source = find.widgetWithText(TextButton, '7月3日日记');
    await tester.ensureVisible(source);
    await tester.tap(source);
    await _settle(tester);
    expect(find.byType(DiaryPreviewDialog), findsOneWidget);
    expect(find.text('那天我把工作时段和休息分开。', findRichText: true), findsOneWidget);
  });

  testWidgets('companion page shows an error when answer generation fails',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(MaterialApp(
      home: CompanionPage(
        answerService: const _FailingCompanionAnswerService(),
        developerModeFuture: Future.value(false),
      ),
    ));
    await _settle(tester);

    await tester.enterText(find.byType(TextField), '这次为什么失败？');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await _settle(tester);

    expect(
      find.textContaining('暂时没有整理成功', findRichText: true),
      findsOneWidget,
    );
    expect(find.text('查找相关记录'), findsNothing);
  });

  testWidgets('companion page shows research steps in developer mode',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final service = _ControllableCompanionAnswerService();
    await tester.pumpWidget(MaterialApp(
      home: CompanionPage(
        answerService: service,
        developerModeFuture: Future.value(true),
      ),
    ));
    await _settle(tester);

    await tester.enterText(find.byType(TextField), '帮我看看睡眠');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await tester.pump(const Duration(milliseconds: 20));

    service.complete();
    await tester.pumpAndSettle(const Duration(milliseconds: 20));

    final analysisSteps = find.textContaining(RegExp(r'^\d+ 步分析$'));
    expect(analysisSteps, findsOneWidget);
    expect(find.text('检索基础资料'), findsNothing);
    await tester.ensureVisible(analysisSteps);
    await tester.tap(analysisSteps);
    await _settle(tester);
    expect(find.text('检索基础资料'), findsWidgets);
    expect(find.text('完成'), findsOneWidget);
  });

  testWidgets('companion developer copy matches each answer to its question',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(900, 1300));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final date = DateTime(2026, 7, 3);
    DiaryEntry source(String content, DateTime version) => DiaryEntry(
          id: 'companion-diary-source',
          date: date,
          createdAt: date,
          updatedAt: version,
          content: content,
          location: '',
          weather: '',
          temperature: null,
        );
    const diaries = DiaryRepository();
    await tester
        .runAsync(() => diaries.saveEntry(source('那天我把工作时段和休息分开。', date)));
    final proposal = NarrativeProposal.create(
      scope: 'hollow',
      hypothesis: '休息前的界线',
      claim: '分开时段可能让你的休息更完整。',
      question: '你那天分开这两段时间是为了休息吗？',
      threadIds: {'rest'},
      noCounterFound: true,
      evidenceBoundary: '依据是 7 月的记录。8 月没有日记。',
      sources: [
        ThreadEvidence(
            id: 'rest-source',
            entryId: 'companion-diary-source',
            date: date,
            quote: '那天我把工作时段和休息分开。',
            increment: ThreadIncrement.newEvidence,
            context: '工作与休息',
            version: date.microsecondsSinceEpoch,
            recordedAt: date)
      ],
    );
    final service = _ControllableCompanionAnswerService(proposals: [proposal]);
    await tester.pumpWidget(MaterialApp(
      home: CompanionPage(
        answerService: service,
        developerModeFuture: Future.value(true),
      ),
    ));
    await _settle(tester);

    await tester.enterText(find.byType(TextField), '最近我写过哪些睡眠变化？');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('复制问答'), findsNothing);
    service.complete();
    await _settle(tester);

    await tester.enterText(find.byType(TextField), '这些变化是什么时候开始的？');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await _settle(tester);

    final copyButtons = find.widgetWithText(TextButton, '复制问答');
    expect(copyButtons, findsNWidgets(2));
    final firstCopy = copyButtons.first;
    await tester.ensureVisible(firstCopy);
    await tester.tap(firstCopy);
    await tester.pump();
    expect(copied, startsWith('问题\n最近我写过哪些睡眠变化？'));
    expect(copied, contains('回答\n你最近反复提到睡眠和工作节奏'));
    expect(copied, contains(proposal.claim));
    expect(copied, contains(proposal.counterSearchNote));
    expect(copied, contains(proposal.evidenceBoundary));
    expect(copied, contains('追问\n要不要继续看看这些担心最早从什么时候开始？'));
    expect(
        copied, contains('7月3日日记 · 2026-07-03（entry:companion-diary-source）'));
    expect(copied, contains('日记原文片段\n\n````\n那天我把工作时段和休息分开。\n```\n````'));
    expect(copied, contains('```json narrative-evidence\n{\n  "question":'));
    expect(copied, contains('"proposals": ['));
    expect(copied, isNot(contains('这些变化是什么时候开始的？')));

    expect(find.text('这说的是我'), findsNothing);
    expect(find.byTooltip('回应这段解读'), findsNothing);
    await tester.runAsync(() => diaries
        .saveEntry(source('那天工作结束后我继续开会。', date.add(const Duration(days: 1)))));
    await _settle(tester);
    expect(find.text('原文有变化，这条读法待复核'), findsWidgets);
    expect(find.text('这说的是我'), findsNothing);
  });

  testWidgets('review page ignores invalid stored tab preference',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'review.selectedIndex': <String>['bad'],
    });
    await tester.pumpWidget(const TraceStoneApp());

    expect(find.text('时光'), findsOneWidget);
  });

  testWidgets('review empty state keeps view controls and search',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const MaterialApp(home: ReviewPage()));
    await _settle(tester);

    expect(find.text('还没有保存过日记。'), findsOneWidget);
    expect(find.byTooltip('搜索'), findsOneWidget);
    expect(find.byType(SegmentedButton<int>), findsOneWidget);
  });

  testWidgets('review page hides transient locating metadata', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime.now();
    await const DiaryRepository().saveEntry(DiaryEntry(
      id: 'review-transient-location',
      date: date,
      createdAt: date,
      content: '这篇日记保存时定位还没有完成。',
      location: '定位中',
      weather: '',
      temperature: null,
      updatedAt: date,
    ));

    await tester.pumpWidget(const MaterialApp(home: ReviewPage()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('这篇日记保存时定位还没有完成'), findsOneWidget);
    expect(find.text('定位中'), findsNothing);
  });

  testWidgets('review month jumps by year and month and shows full wide diaries',
      (tester) async {
    SharedPreferences.setMockInitialValues({'review.selectedIndex': 1});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1160, 1100);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final now = DateTime.now();
    final year = now.year - 2;
    const month = 3;
    final day = DateTime(year, month);
    const firstEnd = '第一篇完整正文的末行';
    const secondEnd = '第二篇完整正文的末行';
    for (final (index, date, title, end) in [
      (1, day, '同一天第一篇', firstEnd),
      (2, day, null, secondEnd),
      (3, DateTime(year, 12, 18), '十二月的日记', '十二月正文'),
      (4, DateTime(now.year, 12, 6), '最近一年的日记', '最近正文'),
    ]) {
      final written = date.add(Duration(hours: index));
      await const DiaryRepository().saveEntry(DiaryEntry(
        id: 'month-jump-$index',
        title: title,
        date: date,
        createdAt: written,
        updatedAt: written,
        content: [...List.generate(6, (line) => '正文第 ${line + 1} 行'), end]
            .join('\n'),
        location: '',
        weather: '',
        temperature: null,
      ));
    }

    await tester.pumpWidget(const MaterialApp(home: ReviewPage()));
    await _settle(tester);
    for (final tooltip in ['选择年份', '选择月份']) {
      final menu = find.byWidgetPredicate(
        (widget) => widget is PopupMenuButton<int> && widget.tooltip == tooltip,
      );
      expect(menu, findsOneWidget);
      expect(
        find.descendant(of: menu, matching: find.byType(Ink)),
        findsNothing,
      );
    }
    await tester.tap(find.byTooltip('选择年份'));
    await tester.pumpAndSettle();
    expect(find.text('${now.year - 1}年'), findsNothing);
    expect(find.text('3 篇'), findsOneWidget);
    expect(find.text('1 篇'), findsOneWidget);
    await tester.tap(find.text('${year}年').last);
    await _settle(tester);
    expect(find.text('${year}年'), findsOneWidget);
    expect(find.text('12月'), findsOneWidget);
    expect(find.text('十二月的日记'), findsOneWidget);
    await tester.tap(find.byTooltip('选择月份'));
    await tester.pumpAndSettle();
    expect(find.text('4月'), findsNothing);
    expect(find.text('2 篇'), findsOneWidget);
    expect(find.text('1 篇'), findsOneWidget);
    await tester.tap(find.text('${month}月').last);
    await _settle(tester);

    expect(find.text('${month}月'), findsOneWidget);
    expect(find.text('同一天第一篇'), findsOneWidget);
    expect(find.text(firstEnd, findRichText: true), findsOneWidget);
    expect(find.text(secondEnd, findRichText: true), findsOneWidget);
    await tester.tap(find.byTooltip('选择年份'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('${now.year}年').last);
    await _settle(tester);
    expect(find.text('${now.year}年'), findsOneWidget);
    expect(find.text('${month}月'), findsOneWidget);
    expect(find.text('这个月没有日记。'), findsOneWidget);
    await tester.tap(find.byTooltip('选择月份'));
    await tester.pumpAndSettle();
    expect(find.text('12月'), findsOneWidget);
    expect(find.text('1 篇'), findsOneWidget);
    await tester.tapAt(const Offset(15, 15));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('下个月'));
    await _settle(tester);
    expect(find.text('12月'), findsOneWidget);
    expect(find.text('最近一年的日记'), findsOneWidget);
  });

  testWidgets('inline diary topics open search and follow body edits',
      (tester) async {
    SharedPreferences.setMockInitialValues({'diary.autoSave': true});
    const repository = DiaryRepository();
    final date = DateTime(2026, 7, 3);
    for (final (title, body) in [
      ('话题日记甲', '#旅行\n\n昨晚到了海边。'),
      ('话题日记乙', '在车上聊了几件事。 #旅行\n#家人'),
      ('无话题日记', '# 旅行只是 Markdown 标题。\nhttps://example.test/#旅行'),
    ]) {
      await repository.saveEntry(DiaryEntry(
        id: title,
        date: date,
        createdAt: date,
        updatedAt: date,
        title: title,
        content: body,
        location: '家',
        weather: '晴',
        temperature: null,
      ));
    }
    Future<List<String>> findTopicIds(String topic) => _withBackgroundWork(tester, () async =>
        (await repository.searchTopic(topic)).map((entry) => entry.id).toList());
    expect(await findTopicIds('#旅行'),
        unorderedEquals(['话题日记甲', '话题日记乙']));
    await tester.pumpWidget(MaterialApp(
      routes: {AppRoutes.search: AppRoutes.routes[AppRoutes.search]!},
      home: const DiaryEditPage(entryId: '话题日记甲'),
    ));
    await _settle(tester);
    final topic = find.byWidgetPredicate((widget) =>
        widget is RichText && widget.text.toPlainText() == '#旅行');
    final span = tester.widget<RichText>(topic).text as TextSpan;
    final tapSpan = span.getSpanForPosition(const TextPosition(offset: 1)) as TextSpan;
    expect(tapSpan.style?.color, Theme.of(tester.element(topic)).colorScheme.primary);
    final paragraph = tester.renderObject<RenderParagraph>(topic);
    final box = paragraph.getBoxesForSelection(
        const TextSelection(baseOffset: 0, extentOffset: 3)).single;
    await tester.tapAt(paragraph.localToGlobal(box.toRect().center));
    await _settle(tester);
    expect(find.text('#旅行 · 2 篇日记'), findsOneWidget);
    await tester.enterText(find.byType(SearchBar), '＃家人');
    await tester.tap(find.byTooltip('搜索'));
    await _settle(tester);
    expect(find.text('#家人 · 1 篇日记'), findsOneWidget);
    await tester.pageBack();
    await _settle(tester);
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pump();
    await tester.enterText(find.byWidgetPredicate(
      (widget) => widget is TextField && widget.maxLines == null,
    ), '昨晚到了海边。 #散步');
    await tester.pump(const Duration(milliseconds: 900));
    await _settle(tester);
    expect(await findTopicIds('#旅行'), ['话题日记乙']);
    expect(await findTopicIds('#散步'), ['话题日记甲']);
  });

  testWidgets('day selection colors two diaries and reader can reset one',
      (tester) async {
    SharedPreferences.setMockInitialValues({'review.selectedIndex': 2});
    const repository = DiaryRepository();
    final date = DateTime(2026, 7, 3);
    for (final id in ['color-a', 'color-b']) {
      await repository.saveEntry(DiaryEntry(
        id: id,
        date: date,
        createdAt: date,
        updatedAt: date,
        title: id,
        content: '颜色测试',
        location: '家',
        weather: '晴',
        temperature: null,
      ));
    }
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.dark(),
      home: const ReviewPage(),
    ));
    await _settle(tester);
    await tester.longPress(find.text('color-a'));
    await tester.pump();
    await tester.tap(find.text('color-b'));
    await tester.pump();
    final palette = find.byTooltip('设置选中日记颜色');
    expect(find.text('已选择 2 篇'), findsOneWidget);
    expect(tester.widget<AppBar>(find.byType(AppBar)).actionsIconTheme?.color,
        Theme.of(tester.element(palette)).colorScheme.onSurface);
    await tester.tap(palette);
    await _settle(tester);
    await tester.tap(find.byTooltip('雾蓝'));
    await _settle(tester);
    for (final id in ['color-a', 'color-b']) {
      expect((await repository.getEntryById(id))?.backgroundColor, DiaryColor.blue);
    }

    await tester.pumpWidget(const MaterialApp(
      home: DiaryEditPage(entryId: 'color-a'),
    ));
    await _settle(tester);
    expect(find.text('家'), findsOneWidget);
    expect(find.text('晴'), findsOneWidget);
    await tester.tap(find.byTooltip('更多'));
    await _settle(tester);
    final colorItem = find.text('设置颜色');
    final historyItem = find.text('历史版本');
    final deleteItem = find.text('删除');
    expect(tester.getCenter(colorItem).dy,
        lessThan(tester.getCenter(historyItem).dy));
    expect(tester.getCenter(historyItem).dy,
        lessThan(tester.getCenter(deleteItem).dy));
    await tester.tap(colorItem);
    await _settle(tester);
    await tester.tap(find.byTooltip('默认颜色'));
    await _settle(tester);
    expect((await repository.getEntryById('color-a'))?.backgroundColor, DiaryColor.none);
    expect((await repository.getEntryById('color-b'))?.backgroundColor, DiaryColor.blue);

    await tester.tap(find.byType(FloatingActionButton));
    await tester.pump();
    expect(find.text('完成'), findsNothing);
    await tester.tap(find.byTooltip('更多'));
    await _settle(tester);
    expect(find.byWidgetPredicate((widget) => widget is PopupMenuItem),
        findsNWidgets(3));
    expect(find.text('关闭自动保存'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    await tester.tap(find.text('设置颜色'));
    await _settle(tester);
    await tester.tap(find.byTooltip('蜜黄'));
    await _settle(tester);
    expect((await repository.getEntryById('color-a'))?.backgroundColor, DiaryColor.honey);
  });

  testWidgets('review page keeps timeline position after diary refresh',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    const repository = DiaryRepository();
    final now = DateTime(2026, 7, 20, 20);
    final entries = <DiaryEntry>[];
    for (var index = 0; index < 12; index++) {
      final date = DateTime(2026, 7 - index, 10, 20);
      final entry = DiaryEntry(
        id: 'review-scroll-entry-$index',
        date: date,
        createdAt: date,
        content: '滚动保持测试 $index',
        location: '未选择地点',
        weather: '晴',
        temperature: '26',
        updatedAt: now,
      );
      entries.add(entry);
      await repository.saveEntry(entry);
    }

    await tester.pumpWidget(const MaterialApp(home: ReviewPage()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final timeline =
        find.byKey(const PageStorageKey('review-day-timeline-scroll'));
    for (var attempt = 0;
        attempt < 12 && find.textContaining('滚动保持测试 7').evaluate().isEmpty;
        attempt++) {
      await tester.drag(timeline, const Offset(0, -480));
      await tester.pump();
    }
    expect(find.textContaining('滚动保持测试 7'), findsWidgets);
    final scrollView = tester.widget<CustomScrollView>(timeline);
    final beforePixels = scrollView.controller!.position.pixels;

    final anchor = entries[7];
    await repository.saveEntry(DiaryEntry(
      id: anchor.id,
      date: anchor.date,
      createdAt: anchor.createdAt,
      content: '滚动保持测试 7 已编辑',
      location: anchor.location,
      weather: anchor.weather,
      temperature: anchor.temperature,
      updatedAt: now.add(const Duration(minutes: 1)),
      locationDetails: anchor.locationDetails,
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final afterScrollView = tester.widget<CustomScrollView>(timeline);
    expect(afterScrollView.controller!.position.pixels, greaterThan(0));
    expect(
      (afterScrollView.controller!.position.pixels - beforePixels).abs(),
      lessThan(80),
    );
    expect(find.textContaining('滚动保持测试 7 已编辑'), findsWidgets);
  });

  testWidgets('review timeline entry handles long preview without overflow',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime(2026, 7, 28, 20);
    await const DiaryRepository().saveEntry(DiaryEntry(
      id: 'review-long-preview',
      date: date,
      createdAt: date,
      content:
          '# 一个很长很长的标题用来测试时光页面右侧日记摘要卡片不会因为标题和正文太多而出现底部溢出\n\n今天记录了很多事情，包括工作复盘、关系变化、晚饭、运动、睡眠和一些临时想到的计划。这里故意写得比较长，用来覆盖摘要卡片在较大字体和窄屏下的布局。',
      location: '一个很长的地点名称',
      weather: '多云',
      temperature: '26',
      updatedAt: date,
    ));

    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: Size(360, 720),
            textScaler: TextScaler.linear(1.35),
          ),
          child: ReviewPage(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('一个很长很长的标题'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('review period summary shows developer source lines',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'review.selectedIndex': 1,
      'settings.developerMode': true,
    });
    final date = DateTime(DateTime.now().year, DateTime.now().month, 4);
    await const DiaryRepository().saveEntry(DiaryEntry(
      id: 'review-period-source',
      date: date,
      createdAt: date,
      content: '今天只保存了原始日记，还没有摘要。',
      location: '未选择地点',
      weather: '晴',
      temperature: '26',
      updatedAt: date,
    ));
    await const PeriodSummaryRepository().saveSummary(PeriodSummary(
      id: PeriodSummaryRepository.monthId(DateTime.now()),
      type: PeriodSummaryType.month,
      startDate: DateTime(DateTime.now().year, DateTime.now().month),
      endDate: DateTime(DateTime.now().year, DateTime.now().month + 1, 0),
      generatedAt: DateTime(DateTime.now().year, DateTime.now().month + 1, 0),
      entryCount: 1,
      brief: '这个月记录了原始日记。',
      themes: ['记录'],
      emotions: ['平稳'],
      representativeEntryIds: ['review-period-source'],
      generator: 'test',
      contextDebugSummary: 'context: periodSummary',
      contextSourceLines: ['source: period_entry:review-period-source'],
    ));

    await tester.pumpWidget(const MaterialApp(home: ReviewPage()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('月'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.scrollUntilVisible(
      find.byTooltip('重新生成月度总结'),
      260,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('开发者来源'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('开发者来源'),
      260,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('开发者来源'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('context: periodSummary'), findsOneWidget);
    expect(
      find.textContaining('source: period_entry:review-period-source'),
      findsOneWidget,
    );
  });

  testWidgets('review keeps the month job when leaving during regeneration',
      (tester) async {
    final storage = _SlowReviewDiaryStorage();
    DiaryRepository.useStorageForTesting(storage, alreadyMigrated: true);
    SharedPreferences.setMockInitialValues({
      'review.selectedIndex': 1,
      'ai.analysis.jobs.paused': true,
    });
    final now = DateTime.now();
    final month = DateTime(now.year, now.month);
    final id = PeriodSummaryRepository.monthId(month);
    await const PeriodSummaryRepository().saveSummary(_widgetPeriodSummary(
      id: id,
      type: PeriodSummaryType.month,
      start: month,
    ));
    await tester.pumpWidget(const MaterialApp(home: ReviewPage()));
    await _settle(tester);
    final regenerate = find.byTooltip('重新生成月度总结');
    await tester.scrollUntilVisible(regenerate, 260,
        scrollable: find.byType(Scrollable).first);

    final gate = Completer<void>();
    storage.dateReadGate = gate.future;
    await tester.tap(regenerate);
    await tester.pump();
    expect(await const AiAnalysisQueueRepository().getJob(id), isNull);
    expect(find.text('正在生成月度总结'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    gate.complete();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect((await const AiAnalysisQueueRepository().getJob(id))?.targetId, id);
  });

  for (final (tab, label, type, index) in [
    ('月', '月度总结', PeriodSummaryType.month, 1),
    ('年', '年度总结', PeriodSummaryType.year, 0),
  ]) {
    testWidgets('review copies the $label in developer mode', (tester) async {
      SharedPreferences.setMockInitialValues({
        'review.selectedIndex': index,
        'settings.developerMode': true,
      });
      final messenger = tester.binding.defaultBinaryMessenger;
      String? copied;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(() =>
          messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final now = DateTime.now();
      final date = DateTime(now.year, now.month, 2);
      final entry = DiaryEntry(
        id: 'copy-period-entry',
        date: date,
        createdAt: date,
        updatedAt: date,
        content: '这段原始日记正文无需随总结复制。',
        location: '',
        weather: '',
        temperature: '',
      );
      await const DiaryRepository().saveEntry(entry);
      final proposal = NarrativeProposal.create(
        scope: '${type.name}:copy-period',
        hypothesis: '留下一段原文',
        claim: '留下原始日记可能有助于回看。',
        question: '这篇记录对你有这个用处吗？',
        threadIds: {'review-period-source-thread'},
        sources: [
          ThreadEvidence.anchor(
              entry, '原始日记', ThreadIncrement.newEvidence, '回看时的依据', date),
        ],
      );
      final archive = const MemoryRepository().threads();
      final endingThread = proposal.threadIds.single;
      if (type == PeriodSummaryType.month) {
        await archive.markEnded(endingThread, date);
      }
      await const PeriodSummaryRepository().saveSummary(PeriodSummary(
        id: type == PeriodSummaryType.month
            ? PeriodSummaryRepository.monthId(date)
            : PeriodSummaryRepository.yearId(date.year),
        type: type,
        startDate: DateTime(
            date.year, type == PeriodSummaryType.month ? date.month : 1),
        endDate: type == PeriodSummaryType.month
            ? DateTime(date.year, date.month + 1, 0)
            : DateTime(date.year, 12, 31),
        generatedAt: now,
        entryCount: 1,
        brief: '$label正文。',
        themes: const ['工作'],
        emotions: const [],
        representativeEntryIds: [entry.id],
        growthHighlights: const ['开始给爱好留时间。'],
        passages: [
          PeriodPassage(
            text: proposal.claim,
            entryIds: [entry.id],
            proposal: proposal,
            userEndings: {
              if (type == PeriodSummaryType.month) endingThread: date,
            },
          ),
        ],
        annualContinuations: [
          if (type == PeriodSummaryType.year)
            AnnualThreadContinuation(
              threadId: 'review-period-source-thread',
              threadName: '留下原文',
              firstSeen: '2025-01-01',
              lastSeen: entry.dayKey,
              priorQuote: '去年想留下一段原文。',
              fate: AnnualThreadFate.continued,
              note: '这一年继续留下了一段原文。',
              entryIds: [entry.id],
              proposal: NarrativeProposal.create(
                scope: 'year:copy-period',
                hypothesis: '上年前情延续',
                claim: '这一年继续留下了一段原文。',
                question: '你记得是这样延续的吗？',
                threadIds: {'review-period-source-thread'},
                sources: proposal.sources,
              ),
            ),
        ],
        generator: 'test',
      ));

      final summaryId = type == PeriodSummaryType.month
          ? PeriodSummaryRepository.monthId(date)
          : PeriodSummaryRepository.yearId(date.year);
      await const AiAnalysisQueueRepository().saveJob(AiAnalysisJob(
        id: summaryId,
        entryId: summaryId,
        pipelineVersion: 1,
        type: type == PeriodSummaryType.month
            ? AiAnalysisJobType.monthSummary : AiAnalysisJobType.yearSummary,
        state: AiAnalysisJobState.failed,
        currentStage: AiAnalysisStage.generatingSummary,
        createdAt: now,
        updatedAt: now,
        lastError: '总结已生成，但写入本地存储失败：存储空间不足',
      ));
      await tester.pumpWidget(const MaterialApp(home: ReviewPage()));
      await _settle(tester);
      await tester.tap(find.text(tab));
      await _settle(tester);
      final copy = find.byTooltip('复制$label');
      await tester.scrollUntilVisible(copy, 260,
          scrollable: find.byType(Scrollable).first);
      expect(find.textContaining('写入本地存储失败：存储空间不足'), findsOneWidget);
      await tester.tap(copy);
      await tester.pump();
      expect(copied, startsWith(label));
      expect(copied, contains('$label正文。'));
      if (type == PeriodSummaryType.month) {
        expect(copied, contains('\n${proposal.question}\n来源'));
      }
      expect(copied, contains('成长线索\n- 开始给爱好留时间。'));
      if (type == PeriodSummaryType.month) {
        expect(copied, contains('entry:copy-period-entry'));
      } else {
        expect(copied!.split('验收数据').first, isNot(contains('entry:copy-period-entry')));
        expect(copied, contains('copy-period-entry'));
      }
      expect(
          copied, contains('```json narrative-evidence\n{\n  "${type.name}":'));
      expect(copied, isNot(contains(entry.content)));

      // Historical index cards are metadata, not a second reading.
      const proposalCount = 1;
      expect(find.text('这说的是我'), findsNothing);
      if (type == PeriodSummaryType.month) {
        await _withBackgroundWork(
            tester, () => archive.clearEnding(endingThread));
      } else {
        await _withBackgroundWork(
            tester,
            () => const DiaryRepository().saveEntry(DiaryEntry.fromJson({
                  ...entry.toJson(),
                  'updatedAt':
                      date.add(const Duration(hours: 1)).toIso8601String(),
                  'content': '这篇日记后来补记了别的事。',
                })));
      }
      await _settle(tester);
      expect(find.text('原文有变化，这段待复核。'), findsNWidgets(proposalCount));
      expect(find.text('这说的是我'), findsNothing);
      expect(find.text(proposal.claim), findsOneWidget);
    });
  }

  testWidgets('review period summary keeps small stale changes manual',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'review.selectedIndex': 1,
    });
    final date = DateTime(DateTime.now().year, DateTime.now().month, 4);
    await const DiaryRepository().saveEntry(DiaryEntry(
      id: 'review-period-small-stale',
      date: date,
      createdAt: date,
      content: '七月里新增了一篇日记。',
      location: '未选择地点',
      weather: '晴',
      temperature: '26',
      updatedAt: date,
    ));
    const periodRepository = PeriodSummaryRepository();
    final summaryId = PeriodSummaryRepository.monthId(
        DateTime(DateTime.now().year, DateTime.now().month));
    await periodRepository.saveSummary(PeriodSummary(
      id: summaryId,
      type: PeriodSummaryType.month,
      startDate: DateTime(DateTime.now().year, DateTime.now().month),
      endDate: DateTime(
          DateTime.now().year, DateTime.now().month + 1, 0, 23, 59, 59),
      generatedAt: date,
      entryCount: 4,
      brief: '旧的七月总结',
      themes: const ['散步'],
      emotions: const [],
      representativeEntryIds: const ['old-entry-1'],
      generator: 'ai-month-summary-v1',
      coveredEntryIds: const [
        'old-entry-1',
        'old-entry-2',
        'old-entry-3',
        'old-entry-4',
      ],
    ));
    await periodRepository.saveStatus(PeriodSummaryStatus(
      id: summaryId,
      state: PeriodSummaryState.completed,
      updatedAt: date,
      message: '有 1 篇日记变化，周期总结需要更新',
      needsUpdate: true,
      changedEntryIds: const ['review-period-small-stale'],
      baseEntryCount: 4,
      currentEntryCount: 5,
    ));

    await tester.pumpWidget(const MaterialApp(home: ReviewPage()));
    await _settle(tester);

    expect(find.text('旧的七月总结'), findsOneWidget);
    expect(find.byTooltip('复制月度总结'), findsNothing);
    expect(find.textContaining('暂不自动更新'), findsOneWidget);
    expect(await const AiAnalysisQueueRepository().getJob(summaryId), isNull);
  });

  testWidgets(
      'review period summary keeps large stale changes manual on navigation',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'review.selectedIndex': 1,
    });
    final date = DateTime(DateTime.now().year, DateTime.now().month, 4);
    await const DiaryRepository().saveEntry(DiaryEntry(
      id: 'review-period-large-stale',
      date: date,
      createdAt: date,
      content: '七月里变化明显，需要更新总结。',
      location: '未选择地点',
      weather: '晴',
      temperature: '26',
      updatedAt: date,
    ));
    const periodRepository = PeriodSummaryRepository();
    final summaryId = PeriodSummaryRepository.monthId(
        DateTime(DateTime.now().year, DateTime.now().month));
    await periodRepository.saveSummary(PeriodSummary(
      id: summaryId,
      type: PeriodSummaryType.month,
      startDate: DateTime(DateTime.now().year, DateTime.now().month),
      endDate: DateTime(
          DateTime.now().year, DateTime.now().month + 1, 0, 23, 59, 59),
      generatedAt: date,
      entryCount: 4,
      brief: '旧的七月总结',
      themes: const ['散步'],
      emotions: const [],
      representativeEntryIds: const ['old-entry-1'],
      generator: 'ai-month-summary-v1',
      coveredEntryIds: const [
        'old-entry-1',
        'old-entry-2',
        'old-entry-3',
        'old-entry-4',
      ],
    ));
    await periodRepository.saveStatus(PeriodSummaryStatus(
      id: summaryId,
      state: PeriodSummaryState.completed,
      updatedAt: date,
      message: '有 2 篇日记变化，周期总结需要更新',
      needsUpdate: true,
      changedEntryIds: const [
        'review-period-large-stale',
        'deleted-period-entry',
      ],
      baseEntryCount: 4,
      currentEntryCount: 5,
    ));

    await tester.pumpWidget(const MaterialApp(home: ReviewPage()));
    await _settle(tester);

    final job = await const AiAnalysisQueueRepository().getJob(summaryId);
    final status = await periodRepository.getStatus(summaryId);
    final summary = await periodRepository.getSummary(summaryId);

    expect(job, isNull);
    expect(status?.needsUpdate, isTrue);
    expect(summary?.brief, '旧的七月总结');
  });

  testWidgets('shows AI user profile on profile tab', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime(2026, 7, 3);
    await const MemoryRepository().saveMemory(MemoryEntry(
      id: 'ai-user-profile',
      sourceEntryId: 'entry',
      date: date,
      createdAt: date,
      summary:
          '用户正在学习把项目经历沉淀成可复用的方法，也在寻找更稳定的恢复节奏。\n\n关系和工作建议需要避免空泛鼓励，最好结合具体场景。',
      keywords: ['项目经验', '恢复节奏'],
      emotion: '需要具体、克制的建议',
      people: const [],
      tags: const ['用户画像', 'AI综合画像'],
      evidenceEntryIds: ['entry'],
      importance: 0.9,
      confidence: 0.72,
    ));

    await tester.pumpWidget(const TraceStoneApp());
    await tester.tap(find.text('我'));
    await _settle(tester);

    await const AiAnalysisQueueRepository().saveJob(AiAnalysisJob(
      id: AiAnalysisQueueRepository.userProfileJobId,
      entryId: 'ai-user-profile',
      type: AiAnalysisJobType.userProfile,
      pipelineVersion: 1,
      state: AiAnalysisJobState.failed,
      currentStage: AiAnalysisStage.generatingSummary,
      createdAt: date,
      updatedAt: date,
      lastError: '画像反例引文与所选日记原文不符',
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await _settle(tester);

    expect(find.text('用户画像'), findsOneWidget);
    expect(find.textContaining('画像反例引文与所选日记原文不符'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '重新生成'), findsOneWidget);
    expect(find.text('画像决策'), findsNothing);
    expect(find.textContaining('用户正在学习把项目经历沉淀'), findsOneWidget);
    expect(find.textContaining('关系和工作建议需要避免空泛鼓励'), findsOneWidget);
    expect(find.text('self_regulation'), findsNothing);
    expect(find.byTooltip('复制画像'), findsNothing);
  });

  testWidgets('profile button follows queued work, recovery and completion',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const TraceStoneApp());
    await tester.tap(find.text('我'));
    await _settle(tester);
    const queue = AiAnalysisQueueRepository();
    final job = await queue.enqueueUserProfile();

    for (final state in [
      AiAnalysisJobState.pending,
      AiAnalysisJobState.running,
      AiAnalysisJobState.incomplete,
      AiAnalysisJobState.completed,
    ]) {
      await queue.saveJob(job.copyWith(state: state, updatedAt: DateTime.now()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      final busy = state != AiAnalysisJobState.completed;
      final label = busy ? '正在生成' : '重新生成';
      final button = find.widgetWithText(FilledButton, label);
      expect(button, findsOneWidget, reason: state.name);
      expect(tester.widget<FilledButton>(button).onPressed == null, busy);
    }
    await _settle(tester);
  });

  for (final version in ['legacy', 'edited', 'current']) {
  testWidgets('developer mode copies the $version profile with observation sources',
      (tester) async {
    SharedPreferences.setMockInitialValues({'settings.developerMode': true});
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final from = DateTime(2026, 7, 1);
    final through = DateTime(2026, 7, 3);
    const observationText = '你几次写到散步有助于恢复。';
    await const DiaryRepository().saveImportedEntries([
      for (final (id, date, content) in [
        ('profile-entry-one', from, '我晚饭后出门走了一会儿。'),
        ('profile-entry-two', through, '今天留在家看书。'),
      ])
        DiaryEntry(
          id: id,
          date: date,
          createdAt: date,
          updatedAt: date,
          content: content,
          location: '',
          weather: '',
          temperature: null,
        ),
    ]);
    await const MemoryRepository().saveMemory(MemoryEntry(
      id: 'ai-user-profile',
      sourceEntryId: 'profile-entry-one',
      date: through,
      createdAt: through,
      summary: observationText,
      keywords: const ['散步'],
      emotion: '',
      people: const [],
      tags: const ['用户画像'],
      profileObservations: [
        ProfileObservation(
          text: observationText,
          kind: ProfileObservationKind.stablePreference,
          sourceIds: const ['profile-entry-one', 'profile-entry-two'],
          from: from,
          through: through,
          userRevised: version == 'edited',
          portrait: ProfilePortrait(
            scene: '那天晚饭后，你出了门。',
            meaning: '你给自己留了一小段空白。',
            tension: '它留下喘息的时间，但也有过冲突。',
            counterpoint: '有一次，你选择留在家里。',
            question: version == 'current' ? '' : '这段空白对你来说还重要吗？',
            quote: '晚饭后出门',
            quoteSourceId: 'profile-entry-one',
            counterQuote: '今天留在家',
            counterSourceId: 'profile-entry-two',
            possibleProtection: '你可能在守住能喘口气的时间。',
            possibleCost: '你可能因此少了一些一起吃饭的机会。',
            counterCondition: '你想和家人坐一会儿的时候，也会留下。',
            stage: '回响',
          ),
        ),
      ],
      confidence: 0.72,
    ));

    await tester.pumpWidget(const TraceStoneApp());
    await tester.tap(find.text('我'));
    await _settle(tester);
    expect(find.textContaining('这段空白对你来说还重要吗？'), findsNothing);
    if (version == 'legacy') {
    expect(find.textContaining('那天晚饭后，你出了门。'), findsOneWidget);
    expect(find.textContaining('你可能在守住能喘口气的时间。'), findsOneWidget);
    expect(find.textContaining('你可能因此少了一些一起吃饭的机会。'), findsOneWidget);
    expect(find.textContaining('你想和家人坐一会儿的时候，也会留下。'), findsOneWidget);
    } else {
      expect(find.text(observationText), findsOneWidget);
      expect(find.textContaining('那天晚饭后，你出了门。'), findsNothing);
    }
    expect(find.text('查看观察依据与原文'), findsOneWidget);
    expect(find.textContaining('持续偏好 ·'), findsNothing);
    final copy = find.byTooltip('复制画像');
    await tester.ensureVisible(copy);
    await tester.tap(copy);
    await tester.pump();

    expect(find.text('已复制用户画像'), findsOneWidget);
    expect(copied, contains(observationText));
    expect(copied, contains('持续偏好 · 2026年7月1日 · 2026年7月3日'));
    if (version == 'edited') expect(copied, contains('已由你改写'));
    expect(copied, contains('entry:profile-entry-one、entry:profile-entry-two'));
    expect(copied, contains('可信度 0.72'));
    expect(copied, contains('线索阶段 回响'));
    expect(copied, contains('```json narrative-evidence\n{\n  "profile":'));
  });

  }

  testWidgets('profile tab no longer renders old profile candidates',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime(2026, 7, 3);
    await const InsightRepository().saveInsight(DiaryInsight(
      entryId: 'entry',
      entryDate: date,
      generatedAt: date,
      reflection: '洞察',
      relatedMemories: const [],
      emotion: '',
      keywords: const [],
      people: const [],
      stoneTitle: '',
      stoneDescription: '',
      memorySummary: '',
      memoryTags: const [],
      profileUpdateCandidates: const [
        ProfileUpdateCandidate(
          field: 'self_regulation',
          value: '运动可能帮助恢复状态',
          confidence: 0.62,
        ),
      ],
    ));

    await tester.pumpWidget(const TraceStoneApp());
    await tester.tap(find.text('我'));
    await _settle(tester);

    expect(find.text('用户画像'), findsOneWidget);
    expect(find.text('暂无画像'), findsOneWidget);
    expect(find.text('自我调节'), findsNothing);
    expect(find.textContaining('运动可能帮助恢复状态'), findsNothing);
  });

  testWidgets('today insight developer structure respects developer mode',
      (tester) async {
    final now = DateTime.now();
    final entry = DiaryEntry(
      id: 'today-dev-entry',
      date: now,
      createdAt: now,
      content: '今天散步以后，焦虑下降了一些。',
      location: '未选择地点',
      weather: '晴',
      temperature: '26',
      updatedAt: now,
    );
    final insight = DiaryInsight(
      entryId: entry.id,
      entryDate: now,
      generatedAt: now,
      reflection: '散步后状态有所恢复。',
      relatedMemories: const [],
      emotion: '放松',
      keywords: const ['散步'],
      people: const [],
      stoneTitle: '',
      stoneDescription: '',
      memorySummary: '',
      memoryTags: const [],
      facts: const [
        InsightClaim(
          text: '今天记录了散步。',
          evidence: [
            InsightEvidence(type: 'current_entry', id: 'today-dev-entry#s1'),
          ],
        ),
      ],
      hypotheses: const [
        InsightClaim(
          text: '散步可能帮助恢复状态。',
          confidence: 0.62,
          evidence: [
            InsightEvidence(type: 'memory', id: 'memory-walk'),
          ],
        ),
      ],
      profileUpdateCandidates: const [
        ProfileUpdateCandidate(
          field: 'self_regulation',
          value: '散步可能帮助恢复状态',
          confidence: 0.58,
        ),
      ],
      suggestions: const [
        InsightClaim(text: '明天晚饭后散步 10 分钟。'),
      ],
    );

    SharedPreferences.setMockInitialValues({});
    await const DiaryRepository().saveEntry(entry);
    await tester.pumpWidget(const MaterialApp(home: TodayPage()));
    await _settle(tester);
    expect(find.text('给我的建议'), findsNothing);

    await const InsightRepository().saveInsight(insight);
    AiAnalysisQueueBus.bump();
    await _settle(tester);
    expect(find.text('给我的建议'), findsNothing);
    expect(find.textContaining('明天晚饭后散步 10 分钟'), findsNothing);
    expect(find.text('开发者分析结构'), findsNothing);
    expect(find.text('有帮助'), findsNothing);

    SharedPreferences.setMockInitialValues({
      'settings.developerMode': true,
    });
    await const DiaryRepository().saveEntry(entry);
    await const InsightRepository().saveInsight(insight);
    await tester.pumpWidget(const MaterialApp(home: TodayPage()));
    await _settle(tester);
    expect(find.text('开发者分析结构'), findsOneWidget);
    expect(find.textContaining('facts=1'), findsOneWidget);
    await tester.tap(find.text('开发者分析结构'));
    await _settle(tester);
    expect(find.textContaining('evidence=current_entry:today-dev-entry#s1'),
        findsOneWidget);
    expect(find.textContaining('confidence=0.62'), findsOneWidget);
    expect(find.textContaining('profile self_regulation=散步可能帮助恢复状态'),
        findsOneWidget);
  });

  testWidgets('today queue card shows resumable batch progress',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    const queueRepository = AiAnalysisQueueRepository();
    const diaryRepository = DiaryRepository();
    await queueRepository.setPaused(true);
    final date = DateTime.now();
    for (final id in [
      'queued-home-entry',
      'queued-home-entry-2',
      'queued-home-entry-3',
    ]) {
      await diaryRepository.saveEntry(DiaryEntry(
        id: id,
        date: date,
        createdAt: date,
        updatedAt: date,
        content: '补建测试日记 $id',
        location: '未选择地点',
        weather: '晴',
        temperature: '26',
      ));
    }
    await queueRepository.saveJob(AiAnalysisJob(
      id: 'queued-home-entry',
      entryId: 'queued-home-entry',
      pipelineVersion: 1,
      state: AiAnalysisJobState.running,
      currentStage: AiAnalysisStage.embedding,
      createdAt: date,
      updatedAt: date,
      batchId: 'backfill:home',
      batchLabel: '补建缺失资料',
      completedStages: const [
        AiAnalysisStage.preparing,
        AiAnalysisStage.segmenting,
      ],
      lastError: '上次整理被中断，等待继续',
    ));
    for (final id in ['queued-home-entry-2', 'queued-home-entry-3']) {
      await queueRepository.saveJob(AiAnalysisJob(
        id: id,
        entryId: id,
        pipelineVersion: 1,
        state: AiAnalysisJobState.pending,
        currentStage: AiAnalysisStage.queued,
        createdAt: date.add(const Duration(seconds: 1)),
        updatedAt: date.add(const Duration(seconds: 1)),
        batchId: 'backfill:home',
        batchLabel: '补建缺失资料',
      ));
    }

    await tester.pumpWidget(const MaterialApp(home: TodayPage()));
    await _settle(tester);

    expect(find.text('整理已暂停'), findsOneWidget);
    expect(find.text('已完成 0 / 3 项'), findsOneWidget);
    expect(find.textContaining('个阶段'), findsNothing);
    expect(find.widgetWithText(TextButton, '继续'), findsOneWidget);
  });

  testWidgets(
      'today queue progress counts rebuilt diaries separately from old summaries',
      (tester) async {
    SharedPreferences.setMockInitialValues({'ai.analysis.jobs.paused': true});
    const queue = AiAnalysisQueueRepository();
    const diaries = DiaryRepository();
    final now = DateTime.now();
    for (var i = 0; i < 3; i++) {
      final entry = DiaryEntry(
          id: 'rebuild-today-$i',
          date: now,
          createdAt: now,
          updatedAt: now,
          content: '需要重新整理的日记 $i',
          location: '',
          weather: '',
          temperature: null);
      await diaries.saveEntry(entry);
      await queue.saveJob(AiAnalysisJob(
        id: entry.id,
        entryId: entry.id,
        pipelineVersion: now.microsecondsSinceEpoch,
        state:
            i == 0 ? AiAnalysisJobState.completed : AiAnalysisJobState.pending,
        currentStage:
            i == 0 ? AiAnalysisStage.completed : AiAnalysisStage.queued,
        createdAt: now,
        updatedAt: now,
        batchId: '${AiAnalysisJob.dailyRebuildBatchPrefix}today-test',
      ));
    }
    const old = 'month:2001-01';
    await queue.saveJob(AiAnalysisJob(
        id: old,
        entryId: old,
        type: AiAnalysisJobType.monthSummary,
        pipelineVersion: 1,
        state: AiAnalysisJobState.completed,
        currentStage: AiAnalysisStage.completed,
        createdAt: now,
        updatedAt: now));

    await tester.pumpWidget(const MaterialApp(home: TodayPage()));
    await _settle(tester);
    expect(find.text('已整理 1 / 3 篇日记'), findsOneWidget);
    expect(find.text('已完成 2 / 4 项'), findsNothing);
    expect(find.widgetWithText(TextButton, '继续'), findsOneWidget);
  });

  testWidgets('today queue card shows paused state', (tester) async {
    SharedPreferences.setMockInitialValues({});
    const queueRepository = AiAnalysisQueueRepository();
    await queueRepository.setPaused(true);
    final date = DateTime(2026, 7, 3);
    await queueRepository.saveJob(AiAnalysisJob(
      id: 'paused-home-entry',
      entryId: 'paused-home-entry',
      pipelineVersion: 1,
      state: AiAnalysisJobState.pending,
      currentStage: AiAnalysisStage.queued,
      createdAt: date,
      updatedAt: date,
    ));

    await tester.pumpWidget(const MaterialApp(home: TodayPage()));
    await _settle(tester);

    expect(find.text('整理已暂停'), findsOneWidget);
    expect(find.textContaining('待继续日记：'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('home-queue-counts-toggle')));
    await _settle(tester);
    expect(find.textContaining('待继续日记：'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '继续'), findsOneWidget);
  });

  testWidgets('today queue shows separate progress and opens adjacent diaries',
      (tester) async {
    SharedPreferences.setMockInitialValues({'ai.analysis.jobs.paused': true});
    const diaries = DiaryRepository();
    const queue = AiAnalysisQueueRepository();
    final entries = [
      ('preview-third', 3, '第三篇', '第三篇正文', AiAnalysisStage.embedding),
      (
        'preview-second',
        2,
        '第二篇',
        List.generate(40, (index) => '第二篇正文第 ${index + 1} 段。').join('\n\n'),
        AiAnalysisStage.generatingInsight,
      ),
      ('preview-first', 1, '第一篇', '队列外正文', AiAnalysisStage.queued),
    ];
    for (final (id, day, title, content, stage) in entries) {
      final date = DateTime(2025, 1, day);
      await diaries.saveEntry(DiaryEntry(
        id: id,
        date: date,
        createdAt: date,
        updatedAt: date,
        title: title,
        content: content,
        location: '',
        weather: '',
        temperature: '',
      ));
      if (stage != AiAnalysisStage.queued) {
        final now = DateTime.now();
        await queue.saveJob(AiAnalysisJob(
          id: id,
          entryId: id,
          pipelineVersion: date.microsecondsSinceEpoch,
          state: AiAnalysisJobState.running,
          currentStage: stage,
          createdAt: now,
          updatedAt: now,
        ));
      }
    }
    AiQueueProgressBus.report('preview-third', 'embedding', '建立相似记忆索引', 5, 9);
    addTearDown(() => AiQueueProgressBus.clear('preview-third'));
    await const InsightRepository().saveInsight(DiaryInsight.fromJson({
      'entryId': 'preview-first',
      'entryDate': '2025-01-01',
      'reflection': '已有的日记洞察',
    }));
    final thirdEntry = (await diaries.getEntryById('preview-third'))!;
    final thirdAnalysis = NarrativeProposal.create(
      scope: 'day:${thirdEntry.id}',
      hypothesis: '留下一段记录',
      claim: '你可能想保留这一刻发生的事。',
      question: '这段记录对你来说重要吗？',
      threadIds: {'keeping-a-record'},
      sources: [
        ThreadEvidence.anchor(thirdEntry, thirdEntry.content,
            ThreadIncrement.newEvidence, '具体场景', thirdEntry.date),
      ],
    );
    await const EntrySummaryRepository().saveSummary(
      const EntrySummaryService().buildSummary(thirdEntry, []).copyWith(
        dayNarrative: thirdAnalysis.claim,
        dayAnchor: thirdEntry.content,
        dayProposal: thirdAnalysis,
      ),
    );

    await tester.pumpWidget(const MaterialApp(home: TodayPage()));
    await _settle(tester);

    expect(find.text('2025年1月3日 第三篇'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('home-queue-counts-toggle')));
    await _settle(tester);
    expect(find.text('2025年1月3日 第三篇'), findsOneWidget);
    expect(find.text('2025年1月2日 第二篇'), findsOneWidget);
    expect(find.text('（建立相似记忆索引 5/9）'), findsOneWidget);
    expect(find.text('（分析日记 6/7）'), findsOneWidget);
    expect(find.textContaining('第二篇正文'), findsNothing);

    final link = find.byKey(const ValueKey('home-queue-diary-preview-second'));
    await tester.ensureVisible(link);
    await tester.tap(link);
    await _settle(tester);
    final open = find.widgetWithText(FilledButton, '打开完整日记');
    final dialog = find.byType(Dialog);
    final empty = find.descendant(of: dialog, matching: find.text('等待分析'));
    final pager = find.descendant(of: dialog, matching: find.byType(PageView));
    expect(open, findsOneWidget);
    expect(find.text('2/3'), findsOneWidget);
    expect(empty, findsOneWidget);
    expect(tester.widget<Text>(empty).textAlign, TextAlign.center);
    expect(tester.getCenter(empty).dx, closeTo(tester.getCenter(dialog).dx, 1));
    expect(tester.getCenter(open).dx, closeTo(tester.getCenter(dialog).dx, 1));
    expect(tester.getTopLeft(open).dy,
        greaterThan(tester.getBottomLeft(pager).dy));
    expect(tester.getCenter(empty).dy, lessThan(tester.getCenter(open).dy));
    expect(
        tester.getCenter(empty).dy, greaterThan(tester.getCenter(dialog).dy));

    final body =
        find.byKey(const PageStorageKey('preview-body-preview-second'));
    final scroll = tester.state<ScrollableState>(
        find.descendant(of: body, matching: find.byType(Scrollable)));
    expect(scroll.position.maxScrollExtent, greaterThan(420));
    await tester.sendEventToBinding(PointerScrollEvent(
      kind: PointerDeviceKind.mouse,
      position: tester.getCenter(body),
      scrollDelta: const Offset(0, 120),
    ));
    await _settle(tester);
    final wheelPosition = scroll.position.pixels;
    expect(wheelPosition, greaterThan(0));
    await tester.drag(body, const Offset(0, -140),
        kind: PointerDeviceKind.mouse);
    await _settle(tester);
    final mousePosition = scroll.position.pixels;
    expect(mousePosition, greaterThan(wheelPosition));
    await tester.drag(body, const Offset(0, -140),
        kind: PointerDeviceKind.trackpad);
    await _settle(tester);
    expect(scroll.position.pixels, greaterThan(mousePosition));
    expect(find.text('2/3'), findsOneWidget);

    final nextEdge = find.byKey(const ValueKey('diary-paper-next-1'));
    final restEdgeX = tester.getTopRight(nextEdge).dx;
    final buttonPosition = tester.getCenter(open);
    final swipe = await tester.startGesture(tester.getCenter(pager),
        kind: PointerDeviceKind.mouse);
    await swipe.moveBy(const Offset(-25, 0));
    await swipe.moveBy(const Offset(-140, 0));
    await tester.pump();
    expect(tester.widget<PageView>(pager).controller!.page, greaterThan(2));
    expect(open, findsOneWidget);
    expect(tester.getCenter(open), buttonPosition);
    expect(tester.getTopRight(nextEdge).dx, greaterThan(restEdgeX));
    await swipe.moveBy(const Offset(-280, 0));
    await swipe.up();
    await _settle(tester);
    expect(find.text('3/3'), findsOneWidget);
    expect(nextEdge, findsNothing);
    expect(find.text('第三篇正文', findRichText: true), findsOneWidget);
    expect(find.text(thirdAnalysis.claim, findRichText: true), findsOneWidget);
    expect(find.text('AI 分析'), findsNothing);
    final right = find.descendant(
        of: dialog,
        matching: find.widgetWithIcon(IconButton, Icons.chevron_right));
    expect(tester.widget<IconButton>(right).onPressed, isNull);

    await tester.drag(pager, const Offset(420, 0),
        kind: PointerDeviceKind.trackpad);
    await _settle(tester);
    expect(find.text('2/3'), findsOneWidget);
    await tester.sendEventToBinding(PointerScrollEvent(
      kind: PointerDeviceKind.trackpad,
      position: tester.getCenter(pager),
      scrollDelta: const Offset(420, 0),
    ));
    await _settle(tester);
    expect(find.text('3/3'), findsOneWidget);

    await tester.tap(
        find.descendant(of: dialog, matching: find.byIcon(Icons.chevron_left)));
    await _settle(tester);
    expect(find.text('2/3'), findsOneWidget);
    await tester.drag(pager, const Offset(420, 0));
    await _settle(tester);
    expect(find.text('1/3'), findsOneWidget);
    expect(find.text('队列外正文', findRichText: true), findsOneWidget);
    expect(find.text('已有的日记洞察', findRichText: true), findsOneWidget);
    expect(find.text('AI 分析'), findsNothing);
    expect(
        find.descendant(of: dialog, matching: find.text('有帮助')), findsNothing);
    expect(
        find.descendant(of: dialog, matching: find.text('不准确')), findsNothing);
    expect(empty, findsNothing);
    await tester.tap(right);
    await _settle(tester);
    expect(find.text('2/3'), findsOneWidget);
    await tester.drag(pager, const Offset(420, 0));
    await _settle(tester);
    await tester.drag(pager, const Offset(420, 0));
    await _settle(tester);
    expect(dialog, findsNothing);

    final third = (await queue.getJob('preview-third'))!;
    await queue.saveJob(third.copyWith(
      state: AiAnalysisJobState.pending,
      currentStage: AiAnalysisStage.retrieving,
      completedStages: const [AiAnalysisStage.embedding],
    ));
    await _settle(tester);
    expect(find.text('（分析日记 6/7）'), findsOneWidget);
    expect(find.text('另有 1 篇日记在等前面的日记完成分析和记忆更新'), findsOneWidget);
  });

  testWidgets('diary preview shows at most two paper edges per side',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(MaterialApp(
      home: DiaryPreviewDialog(
        entryIds: List.generate(7, (index) => 'layer-$index'),
        initialIndex: 3,
        onOpenEntry: (_) {},
      ),
    ));
    await _settle(tester);

    for (final side in ['previous', 'next']) {
      expect(find.byKey(ValueKey('diary-paper-$side-1')), findsOneWidget);
      expect(find.byKey(ValueKey('diary-paper-$side-2')), findsOneWidget);
      expect(find.byKey(ValueKey('diary-paper-$side-3')), findsNothing);
    }
  });

  testWidgets('diary preview expands from its title and returns to that title',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final start = DateTime(2025, 1, 1);
    for (var index = 0; index < 2; index++) {
      final date = start.add(Duration(days: index));
      await const DiaryRepository().saveEntry(DiaryEntry(
        id: 'motion-diary-$index',
        date: date,
        createdAt: date,
        updatedAt: date,
        content: '预览正文 $index',
        location: '',
        weather: '',
        temperature: '',
      ));
    }
    final showTitle = ValueNotifier(true);
    addTearDown(showTitle.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(24),
          child: ValueListenableBuilder<bool>(
            valueListenable: showTitle,
            builder: (context, visible, _) => visible
                ? const DiaryPreviewLink(
                    entryId: 'motion-diary-1', title: '可展开的日记标题')
                : const SizedBox.shrink(),
          ),
        ),
      ),
    ));
    final title = find.text('可展开的日记标题');
    final dialog = find.byType(DiaryPreviewDialog);
    final paper = find.byKey(const ValueKey('diary-preview-expanding-paper'));
    final origin = tester.getRect(title);
    await tester.tap(title);
    for (var frame = 0; frame < 20 && dialog.evaluate().isEmpty; frame++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(dialog, findsOneWidget);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 63));
    final expanding = tester.getRect(paper);
    expect(expanding.width, greaterThan(origin.width));
    expect((expanding.center - origin.center).distance, lessThan(50));
    await _settle(tester);
    expect(paper, findsNothing);
    Future<void> turnPage(IconData arrow, int index) async {
      await tester.tap(
          find.descendant(of: dialog, matching: find.byIcon(arrow)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text('预览正文 $index', findRichText: true), findsOneWidget);
      expect(
        find.descendant(
            of: dialog, matching: find.byType(CircularProgressIndicator)),
        findsNothing,
      );
    }

    await turnPage(Icons.chevron_right, 1);
    await _settle(tester);
    expect(find.text('2/2'), findsOneWidget);
    await turnPage(Icons.chevron_left, 0);
    await _settle(tester);
    expect(find.text('1/2'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 165));
    final closing = tester.getRect(paper);
    expect((closing.center - origin.center).distance, lessThan(55));
    await _settle(tester);
    expect(dialog, findsNothing);

    await tester.tap(title);
    await _settle(tester);
    expect(dialog, findsOneWidget);
    showTitle.value = false;
    await tester.pump();
    await tester.tap(find.byTooltip('关闭'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(paper, findsNothing);
    await _settle(tester);
    expect(dialog, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('review year heatmap opens a preview from the selected day',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime(2025, 1, 2);
    for (final (id, hour, body) in [
      ('heatmap-older', 1, '当天较早写的日记'),
      ('heatmap-newer', 2, '当天较晚写的日记'),
    ]) {
      final created = date.add(Duration(hours: hour));
      await const DiaryRepository().saveEntry(DiaryEntry(
        id: id,
        date: date,
        createdAt: created,
        updatedAt: created,
        content: body,
        location: '',
        weather: '',
        temperature: '',
      ));
    }
    await tester.pumpWidget(const MaterialApp(home: ReviewPage()));
    await _settle(tester);
    await tester.tap(find.text('年'));
    await _settle(tester);
    final cell = find.byTooltip('2025-01-02 · 2 篇日记');
    await tester.ensureVisible(cell);
    await tester.tap(cell);
    await _settle(tester);
    final dialog = find.byType(DiaryPreviewDialog);
    Finder withinPreview(Finder matching) =>
        find.descendant(of: dialog, matching: matching);
    expect(withinPreview(find.text('当天较晚写的日记', findRichText: true)),
        findsOneWidget);
    final right =
        withinPreview(find.widgetWithIcon(IconButton, Icons.chevron_right));
    expect(tester.widget<IconButton>(right).onPressed, isNull);
    await tester.tap(withinPreview(find.byIcon(Icons.chevron_left)));
    await _settle(tester);
    expect(withinPreview(find.text('当天较早写的日记', findRichText: true)),
        findsOneWidget);
    await tester.tap(right);
    await _settle(tester);
    expect(withinPreview(find.text('当天较晚写的日记', findRichText: true)),
        findsOneWidget);
  });

  testWidgets('queue progress only animates after its measured value changes',
      (tester) async {
    Widget progress(double value, {bool reduced = false}) => MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: reduced),
            child: Material(
              child: AnimatedQueueProgress(
                value: value,
                builder: (value) => LinearProgressIndicator(value: value),
              ),
            ),
          ),
        );
    double? visibleValue() => tester
        .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
        .value;

    await tester.pumpWidget(progress(0.25));
    expect(visibleValue(), 0.25);
    await tester.pumpWidget(progress(0.75));
    await tester.pump(const Duration(milliseconds: 65));
    expect(visibleValue(), allOf(greaterThan(0.25), lessThan(0.75)));
    await tester.pumpAndSettle();
    expect(visibleValue(), 0.75);
    await tester.pumpWidget(progress(0.9, reduced: true));
    expect(visibleValue(), 0.9);
  });

  testWidgets('today queue card preserves blocked jobs while paused',
      (tester) async {
    SharedPreferences.setMockInitialValues({'ai.analysis.jobs.paused': true});
    const diaryRepository = DiaryRepository();
    const queueRepository = AiAnalysisQueueRepository();
    final date = DateTime(2026, 8, 3);
    await diaryRepository.saveEntry(DiaryEntry(
      id: 'blocked-home-entry',
      date: date,
      createdAt: date,
      updatedAt: date,
      content: '被月总结依赖挡住的测试日记',
      location: '未选择地点',
      weather: '晴',
      temperature: '26',
    ));
    await queueRepository.saveJob(AiAnalysisJob(
      id: 'month:2026-08',
      entryId: 'month:2026-08',
      type: AiAnalysisJobType.monthSummary,
      targetId: 'month:2026-08',
      pipelineVersion: 1,
      state: AiAnalysisJobState.pending,
      currentStage: AiAnalysisStage.queued,
      createdAt: date,
      updatedAt: date,
    ));

    await tester.pumpWidget(const MaterialApp(home: TodayPage()));
    await _settle(tester);

    expect(find.text('整理已暂停'), findsOneWidget);
    expect(find.text('月总结 0/1'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('home-queue-counts-toggle')));
    await tester.pump();
    expect(find.text('月总结 0/1'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('home-queue-counts-toggle')));
    await tester.pump();
    expect(find.text('月总结 0/1'), findsNothing);
    expect(find.textContaining('等待 1 篇日记整理完成'), findsWidgets);
    expect(find.widgetWithText(TextButton, '继续'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '暂停'), findsNothing);

    final jobs = await queueRepository.listJobs();
    expect(jobs.map((job) => job.id), contains('month:2026-08'));
  });

  testWidgets(
      'today queue card keeps failed jobs when retry configuration is missing',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    const queueRepository = AiAnalysisQueueRepository();
    const diaryRepository = DiaryRepository();
    final date = DateTime.now();
    await diaryRepository.saveEntry(DiaryEntry(
      id: 'failed-home-entry',
      date: date,
      createdAt: date,
      updatedAt: date,
      content: '失败重试测试日记',
      location: '未选择地点',
      weather: '晴',
      temperature: '26',
    ));
    await queueRepository.saveJob(AiAnalysisJob(
      id: 'failed-home-entry',
      entryId: 'failed-home-entry',
      pipelineVersion: date.microsecondsSinceEpoch,
      state: AiAnalysisJobState.failed,
      currentStage: AiAnalysisStage.generatingInsight,
      createdAt: date,
      updatedAt: date,
      retryCount: 3,
      lastError: 'AI 请求失败：500',
    ));

    await tester.pumpWidget(const MaterialApp(home: TodayPage()));
    await _settle(tester);

    expect(find.text('1 项失败'), findsOneWidget);
    expect(find.text('查看整理详情 →'), findsOneWidget);
    expect(find.textContaining('个阶段'), findsNothing);

    await tester.tap(find.widgetWithText(TextButton, '重试失败项'));
    await _settle(tester);
    final retried = await queueRepository.getJob('failed-home-entry');
    expect(retried?.retryCount, 3);
    expect(retried?.state, AiAnalysisJobState.failed);
    expect(retried?.lastError, contains('500'));
    expect(find.textContaining('无法重试'), findsOneWidget);
  });

  testWidgets('today page shows pending period summary count', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime.now();
    await const DiaryRepository().saveEntry(DiaryEntry(
      id: 'today-pending-summary-entry',
      date: date,
      createdAt: date,
      updatedAt: date,
      content: '今天写了一篇还没有进入周期总结的日记。',
      location: '未选择地点',
      weather: '晴',
      temperature: '26',
    ));

    await tester.pumpWidget(const MaterialApp(home: TodayPage()));
    await _settle(tester);

    expect(find.text('1 篇日记待总结'), findsOneWidget);
    expect(find.text('1 个月 · 1 年'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '立即总结'), findsOneWidget);
  });

  testWidgets('today page offers to update existing period summaries',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime.now();
    final entry = DiaryEntry(
      id: 'today-update-summary-entry',
      date: date,
      createdAt: date,
      updatedAt: date,
      content: '今天补充了一篇会影响已有周期总结的日记。',
      location: '未选择地点',
      weather: '晴',
      temperature: '26',
    );
    await const DiaryRepository().saveEntry(entry);
    const periodRepository = PeriodSummaryRepository();
    final monthId = PeriodSummaryRepository.monthId(date);
    final yearId = PeriodSummaryRepository.yearId(date.year);
    await periodRepository.saveSummary(_widgetPeriodSummary(
      id: monthId,
      type: PeriodSummaryType.month,
      start: DateTime(date.year, date.month),
      coveredEntryIds: const ['old-month-entry'],
    ));
    await periodRepository.saveSummary(_widgetPeriodSummary(
      id: yearId,
      type: PeriodSummaryType.year,
      start: DateTime(date.year),
      coveredEntryIds: const ['old-year-entry'],
    ));
    for (final id in [monthId, yearId]) {
      await periodRepository.saveStatus(PeriodSummaryStatus(
        id: id,
        state: PeriodSummaryState.completed,
        updatedAt: date,
        needsUpdate: true,
        changedEntryIds: [entry.id],
        baseEntryCount: 1,
        currentEntryCount: 2,
      ));
    }

    await tester.pumpWidget(const MaterialApp(home: TodayPage()));
    await _settle(tester);

    expect(find.text('1 篇日记待更新总结'), findsOneWidget);
    expect(find.text('1 个月 · 1 年'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '立即更新总结'), findsOneWidget);
  });

  testWidgets('today page shows month and year rhythm card', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final now = DateTime.now();
    await const DiaryRepository().saveEntry(DiaryEntry(
      id: 'today-progress-entry',
      date: now,
      createdAt: now,
      updatedAt: now,
      content: '今天留下了一点记录。',
      location: '未选择地点',
      weather: '晴',
      temperature: '26',
    ));

    await tester.pumpWidget(const MaterialApp(home: TodayPage()));
    await _settle(tester);

    expect(find.text('时光刻度'), findsOneWidget);
    expect(find.text('本月'), findsOneWidget);
    expect(find.text('今年'), findsOneWidget);
    expect(find.text('1 天 · 1 篇'), findsWidgets);
  });

  testWidgets('today page shows every entry with an optional title',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final now = DateTime.now();
    const repository = DiaryRepository();
    await repository.saveEntry(DiaryEntry(
      id: 'today-titled-entry',
      date: now,
      createdAt: now,
      updatedAt: now,
      title: '晨间片段',
      content: '有标题日记的内容。',
      location: '未选择地点',
      weather: '晴',
      temperature: '26',
    ));
    await repository.saveEntry(DiaryEntry(
      id: 'today-untitled-entry',
      date: now,
      createdAt: now,
      updatedAt: now,
      content: '没有标题日记的内容。',
      location: '未选择地点',
      weather: '晴',
      temperature: '26',
    ));

    await tester.pumpWidget(const MaterialApp(
      home: TodayPage(),
      onGenerateRoute: AppRoutes.onGenerateRoute,
    ));
    await _settle(tester);

    final title = find.text('晨间片段');
    expect(title, findsOneWidget);
    expect(find.text('有标题日记的内容。'), findsOneWidget);
    expect(find.text('没有标题日记的内容。'), findsOneWidget);

    final card = find.ancestor(of: title, matching: find.byType(Card)).first;
    final origin = tester.getRect(card);
    final paper = find.byKey(const ValueKey('diary-reader-expanding-paper'));
    await tester.tap(title);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final early = tester.getRect(paper);
    await tester.pump(const Duration(milliseconds: 60));
    final middle = tester.getRect(paper);
    expect(early.width, greaterThan(origin.width));
    expect(middle.width - early.width, greaterThan(early.width - origin.width));
    await _settle(tester);
    await tester.tap(find.byTooltip('返回'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 165));
    final closing = tester.getRect(paper);
    expect((closing.center - origin.center).distance, lessThan(50));
    await _settle(tester);
    expect(find.byType(DiaryReader), findsNothing);
    expect(title.hitTestable(), findsOneWidget);
  });

  for (final titled in [true, false]) {
    testWidgets('today composer focuses the latest saved field (title: $titled)',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      const repository = DiaryRepository();
      final day = DateTime.now().subtract(Duration(days: titled ? 0 : 1));
      for (final latest in [false, true]) {
        final created = day.add(Duration(minutes: latest ? 1 : 0));
        await repository.saveEntry(DiaryEntry(
          id: latest ? 'a-newer' : 'z-older',
          date: day,
          createdAt: created,
          updatedAt: created,
          title: latest == titled ? '单独的标题' : null,
          content: '# 正文里的标题\n今天的记录',
          location: '',
          weather: '',
          temperature: null,
        ));
      }
      await tester.pumpWidget(const MaterialApp(
        home: TodayPage(),
        onGenerateRoute: AppRoutes.onGenerateRoute,
      ));
      await _settle(tester);
      await tester.tap(find.byType(FloatingActionButton));
      await _settle(tester);
      final fields = tester.widgetList<TextField>(find.descendant(
          of: find.byType(DiaryEditPage), matching: find.byType(TextField)));
      expect(fields.singleWhere((f) => f.decoration?.hintText == '写日记')
          .focusNode!.hasFocus, titled);
      expect(fields.singleWhere((f) => f.expands).focusNode!.hasFocus, !titled);
    });
  }

  testWidgets('diary composer honors reduced motion', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(MaterialApp(
      home: const TodayPage(),
      onGenerateRoute: AppRoutes.onGenerateRoute,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: child!,
      ),
    ));
    await _settle(tester);
    await tester.tap(find.byType(FloatingActionButton));
    // A focused editor can keep scheduling frames after the route is ready.
    for (var i = 0; i < 10 && find.byType(DiaryEditPage).evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    }
    await tester.pump();
    final editor = find.byType(DiaryEditPage);
    expect(editor, findsOneWidget);
    final route = ModalRoute.of(tester.element(editor))!;
    expect(route.transitionDuration, Duration.zero);
    expect(route.reverseTransitionDuration, Duration.zero);
    expect(
        find.byKey(const ValueKey('diary-reader-expanding-paper')), findsNothing);
  });

  testWidgets(
      'today echo previews adjacent diaries and can reopen after swiping back',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final now = DateTime.now();
    final oldDate = DateTime(now.year - 1, now.month, now.day);
    for (final (id, date, title) in [
      ('today-echo-old-entry', oldDate, '去年的今天'),
      (
        'today-echo-earlier-entry',
        oldDate.subtract(const Duration(days: 20)),
        '更早的一篇',
      ),
      ('today-echo-later-entry', now, '今天的一篇'),
    ]) {
      await const DiaryRepository().saveEntry(DiaryEntry(
        id: id,
        date: date,
        createdAt: date,
        updatedAt: date,
        title: title,
        content: '那天也写下了一个小片段。',
        location: '未选择地点',
        weather: '晴',
        temperature: '26',
      ));
    }

    await tester.pumpWidget(const MaterialApp(
      home: TodayPage(),
      onGenerateRoute: AppRoutes.onGenerateRoute,
    ));
    await _settle(tester);

    expect(find.text('今日回声'), findsOneWidget);
    expect(find.textContaining('1 年前'), findsOneWidget);
    final echo = find.text('去年的今天');
    expect(echo, findsOneWidget);
    await tester.ensureVisible(echo);
    await tester.pumpAndSettle();
    await tester.tap(echo);
    await _settle(tester);

    final preview = find.byType(DiaryPreviewDialog);
    final previewPager =
        find.descendant(of: preview, matching: find.byType(PageView));
    expect(find.text('2/3'), findsOneWidget);
    expect(
        find.byKey(const PageStorageKey('preview-body-today-echo-old-entry')),
        findsOneWidget);
    await tester.drag(previewPager, const Offset(420, 0));
    await _settle(tester);
    expect(find.text('1/3'), findsOneWidget);
    expect(
        find.byKey(
            const PageStorageKey('preview-body-today-echo-earlier-entry')),
        findsOneWidget);

    Future<void> swipeToDismiss(Finder owner, Finder pager) async {
      final swipe = await tester.startGesture(tester.getCenter(pager),
          kind: PointerDeviceKind.trackpad);
      await swipe.moveBy(const Offset(30, 0),
          timeStamp: const Duration(milliseconds: 20));
      await swipe.moveBy(Offset(tester.getSize(pager).width, 0),
          timeStamp: const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(tester.widget<PageView>(pager).controller!.page, 0);
      expect(owner, findsOneWidget);
      await swipe.up(timeStamp: const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(owner, findsNothing);
    }

    await swipeToDismiss(preview, previewPager);

    await tester.tap(echo);
    await _settle(tester);
    expect(find.text('2/3'), findsOneWidget);
    await tester.drag(previewPager, const Offset(-420, 0));
    await _settle(tester);
    expect(find.text('3/3'), findsOneWidget);
    expect(
        find.byKey(const PageStorageKey('preview-body-today-echo-later-entry')),
        findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '打开完整日记'));
    await _settle(tester);

    final reader = find.byType(DiaryReader);
    expect(reader, findsOneWidget);
    expect(find.descendant(of: reader, matching: find.text('今天的一篇')),
        findsOneWidget);
    final readerPager =
        find.descendant(of: reader, matching: find.byType(PageView));
    await tester.tap(find.byTooltip('上一篇').hitTestable());
    await _settle(tester);
    expect(find.byKey(const ValueKey('today-echo-old-entry')).hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('下一篇').hitTestable());
    await _settle(tester);
    expect(find.byKey(const ValueKey('today-echo-later-entry')).hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('上一篇').hitTestable());
    await _settle(tester);
    await tester.tap(find.byTooltip('上一篇').hitTestable());
    await _settle(tester);
    expect(find.byKey(const ValueKey('today-echo-earlier-entry')).hitTestable(), findsOneWidget);
    await swipeToDismiss(reader, readerPager);
  });

  testWidgets('profile page exposes AI assets and task queue', (tester) async {
    SharedPreferences.setMockInitialValues({'ai.analysis.jobs.paused': true});

    await tester.pumpWidget(const TraceStoneApp());
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('我'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));

    expect(find.text('日记整理进度'), findsOneWidget);
    final queueProgress = find.widgetWithText(ListTile, '日记整理进度');
    expect(find.descendant(of: queueProgress, matching: find.text('0/0')),
        findsOneWidget);
    expect(find.text('线索档案'), findsOneWidget);
    expect(find.text('纪念日'), findsNothing);
    expect(find.text('MCP'), findsNothing);
    final now = DateTime(2026, 7, 1);
    await const AiAnalysisQueueRepository().saveJob(AiAnalysisJob(
      id: 'month:2026-07',
      entryId: '',
      type: AiAnalysisJobType.monthSummary,
      pipelineVersion: 1,
      state: AiAnalysisJobState.completed,
      currentStage: AiAnalysisStage.completed,
      createdAt: now,
      updatedAt: now,
    ));
    await _settle(tester);
    expect(find.descendant(of: queueProgress, matching: find.text('1/1')),
        findsOneWidget);

    await tester.tap(find.byTooltip('设置'));
    await _settle(tester);

    expect(find.text('设置'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('自定义 AI'),
      220,
      scrollable: find.byType(Scrollable).first,
    );
    await _settle(tester);
    expect(find.text('自定义 AI'), findsOneWidget);
    expect(find.text('MCP'), findsNothing);
    expect(find.text('日记整理进度'), findsNothing);
    final developerMode = find.widgetWithText(SwitchListTile, '开发者模式');
    await tester.scrollUntilVisible(developerMode, 180);
    await tester.tap(developerMode);
    await _settle(tester);
    final mcpTile = find.widgetWithText(ListTile, 'MCP');
    expect(find.descendant(of: mcpTile, matching: find.text('未连接')),
        findsOneWidget);
    await tester.tap(developerMode);
    await _settle(tester);
    expect(find.text('MCP'), findsNothing);
    expect(find.text('导入导出'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('导入导出').hitTestable(),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await _settle(tester);
    await tester.tap(find.text('导入导出'));
    await _settle(tester);
    expect(find.text('选择文件'), findsOneWidget);
    expect(find.text('导出'), findsWidgets);
    expect(find.text('线索档案'), findsNothing);
    expect(find.text('纪念日'), findsNothing);
  });

  testWidgets('profile page opens login page and shows saved account',
      (tester) async {
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(const TraceStoneApp());
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('我'),
      ),
    );
    await tester.pump();
    await _settle(tester);

    expect(find.text('点击登录'), findsOneWidget);

    await tester.tap(find.text('点击登录'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('登录 / 注册'), findsWidgets);

    Navigator.of(tester.element(find.text('登录 / 注册').first)).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
    await _settle(tester);

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'app.auth.session',
      jsonEncode(const AppAuthSession(
        token: 'jwt-token',
        userId: 42,
        mobile: '13800138000',
        appId: '1003',
      ).toJson()),
    );

    await tester.pumpWidget(const TraceStoneApp());
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('我'),
      ),
    );
    await tester.pump();
    await _settle(tester);

    await tester.pump(const Duration(seconds: 2));
    await _settle(tester);
    expect(find.text('账号'), findsOneWidget);
    expect(find.text('会员状态'), findsOneWidget);
    final membershipRow = find.widgetWithText(ListTile, '会员状态');
    expect(tester.widget<ListTile>(membershipRow).onTap, isNotNull);
    expect(
      tester.element(membershipRow).findAncestorWidgetOfExactType<Card>(),
      same(tester.element(find.text('账号')).findAncestorWidgetOfExactType<Card>()),
    );
    expect(find.text('138****8000'), findsNothing);
    expect(find.text('13800138000'), findsNothing);
  });

  testWidgets('account page shows saved account details', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'app.auth.session',
      jsonEncode(const AppAuthSession(
        token: 'jwt-token',
        userId: 42,
        mobile: '13800138000',
        appId: '1003',
      ).toJson()),
    );
    await prefs.setString(
      'account.profile.http://localhost:8888.1003.42',
      jsonEncode({'id': 42, 'mobile': '13800138000', 'nickname': '拾年用户'}),
    );

    await tester.pumpWidget(const MaterialApp(home: AccountPage()));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));

    expect(find.text('账号'), findsOneWidget);
    expect(find.text('账号信息'), findsNothing);
    expect(find.text('拾年用户'), findsOneWidget);
    expect(find.text('13800138000'), findsOneWidget);
    expect(find.text('138****8000'), findsNothing);
    expect(find.byTooltip('编辑昵称'), findsOneWidget);
    final accountCard =
        tester.element(find.text('拾年用户')).findAncestorWidgetOfExactType<Card>();
    expect(
      tester.element(find.text('会员状态')).findAncestorWidgetOfExactType<Card>(),
      same(accountCard),
    );
    final membershipIcon = find.byIcon(Icons.star_outline_rounded);
    expect(membershipIcon, findsOneWidget);
    expect(
      tester.getTopLeft(membershipIcon).dx,
      tester.getTopLeft(find.byIcon(Icons.auto_awesome_outlined)).dx,
    );
    expect(
      tester.getTopLeft(find.text('会员状态')).dx,
      tester.getTopLeft(find.text('AI 点数')).dx,
    );
    expect(find.text('文字模型'), findsOneWidget);
    expect(find.text('向量模型'), findsOneWidget);
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    expect(find.text('复制用户ID'), findsOneWidget);
    final resetItem =
        find.widgetWithText(PopupMenuItem<VoidCallback>, '忘记密码');
    expect(tester.widget<PopupMenuItem<VoidCallback>>(resetItem).enabled,
        isFalse);
    expect(find.text('注销账号'), findsOneWidget);
    await tester.tap(find.text('注销账号'));
    await tester.pumpAndSettle();
    expect(find.text('获取验证码'), findsOneWidget);
    final confirmClosure = find.widgetWithText(FilledButton, '确认注销');
    expect(tester.widget<FilledButton>(confirmClosure).enabled, isFalse);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('设置密码'),
      220,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    expect(find.text('设置密码'), findsOneWidget);
    expect(find.text('用于密码登录'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));

    await tester.pumpWidget(const SizedBox.shrink());
    await prefs.setString(
      'account.profile.http://localhost:8888.1003.42',
      jsonEncode({
        'id': 42,
        'mobile': '13800138000',
        'nickname': '拾年用户',
        'passwordEnabled': true,
      }),
    );
    await tester.pumpWidget(const MaterialApp(home: AccountPage()));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));

    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    expect(
        tester.widget<PopupMenuItem<VoidCallback>>(resetItem).enabled, isTrue);
    await tester.tap(resetItem);
    await tester.pumpAndSettle();
    expect(find.text('重置密码'), findsOneWidget);
    expect(find.text('获取验证码'), findsOneWidget);
  });

  testWidgets('diary lock page configures pin and lock timing', (tester) async {
    final store = _FakeAppLockSecureStore();
    final repository = AppLockRepository(secureStore: store);
    await tester.pumpWidget(MaterialApp(
      home: DiaryLockPage(
        repository: repository,
        authenticator: const _FakeAppLockAuthenticator(),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('日记锁'), findsOneWidget);
    expect(find.text('未启用'), findsOneWidget);
    expect(find.text('PIN、密码或系统认证'), findsNothing);

    await tester.tap(find.byType(Switch).first);
    await _settle(tester);
    expect(find.text('设置独立 PIN'), findsOneWidget);

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '1234');
    await tester.enterText(fields.at(1), '1234');
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await _settle(tester);

    expect(find.text('已保护'), findsOneWidget);
    expect(find.text('独立 PIN'), findsOneWidget);
    expect(await repository.verifySecret('1234'), isTrue);
    expect(store.values.values.single, isNot(contains('1234')));

    await tester.ensureVisible(find.widgetWithText(ChoiceChip, '15 分钟'));
    await tester.pump();
    await tester.tap(find.widgetWithText(ChoiceChip, '15 分钟'));
    await _settle(tester);
    final settings = await repository.loadSettings();
    expect(settings.requireAfterSeconds, 900);
  });

  testWidgets('diary lock page ignores save completion after leaving',
      (tester) async {
    final store = _SlowAppLockSecureStore();
    final repository = AppLockRepository(secureStore: store);
    await repository.setLocalSecret(
      method: AppLockMethod.pin,
      secret: '1234',
      requireAfterSeconds: 0,
    );
    store.writeGate = Completer<void>();

    await tester.pumpWidget(MaterialApp(
      home: DiaryLockPage(
        repository: repository,
        authenticator: const _FakeAppLockAuthenticator(),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.byType(Switch).first);
    await tester.pump();
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    store.writeGate!.complete();
    await _settle(tester);

    expect(tester.takeException(), isNull);
  });

  testWidgets('diary lock page disables lock from main switch', (tester) async {
    final store = _FakeAppLockSecureStore();
    final repository = AppLockRepository(secureStore: store);
    await repository.setLocalSecret(
      method: AppLockMethod.pin,
      secret: '1234',
      requireAfterSeconds: 0,
    );

    await tester.pumpWidget(MaterialApp(
      home: DiaryLockPage(
        repository: repository,
        authenticator: const _FakeAppLockAuthenticator(),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('已保护'), findsOneWidget);
    await tester.tap(find.byType(Switch).first);
    await _settle(tester);

    final settings = await repository.loadSettings();
    expect(settings.enabled, isFalse);
    expect(find.text('未启用'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'AI task queue identifies diaries and filters failed records on a narrow screen',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({'ai.analysis.jobs.paused': true});
    const repository = DiaryRepository();
    const queue = AiAnalysisQueueRepository();
    final at = DateTime(2026, 12, 8);
    for (final id in ['named', 'untitled']) {
      await repository.saveEntry(DiaryEntry(
          id: id,
          date: at,
          createdAt: at,
          updatedAt: at,
          title: id == 'named' ? '和妈妈在湖边散步' : null,
          content: id == 'named' ? '晚饭后走了很久。' : '雨停之后，终于把积压的工作做完了。',
          location: '杭州',
          weather: '晴',
          temperature: '20'));
      await queue.saveJob(AiAnalysisJob(
          id: id,
          entryId: id,
          pipelineVersion: at.microsecondsSinceEpoch,
          state: id == 'named'
              ? AiAnalysisJobState.pending
              : AiAnalysisJobState.failed,
          currentStage: AiAnalysisStage.embedding,
          createdAt: at,
          updatedAt: at,
          lastError: id == 'untitled' ? '测试网络故障' : null));
    }
    await tester.pumpWidget(const MaterialApp(home: AiTaskQueuePage()));
    await _settle(tester);
    expect(find.text('待继续日记：2026年12月8日 和妈妈在湖边散步'), findsOneWidget);
    expect(find.text('重试失败项'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -1000));
    await _settle(tester);
    await tester.tap(find.widgetWithText(ChoiceChip, '失败 1'));
    await _settle(tester);
    await tester.scrollUntilVisible(
        find.text('2026年12月8日 雨停之后，终于把积压的工作做完了。'), 200,
        scrollable: find.byType(Scrollable).first);
    final record = find.byKey(const PageStorageKey('queue-record-untitled'));
    final title =
        find.widgetWithText(TextButton, '2026年12月8日 雨停之后，终于把积压的工作做完了。');
    expect(title, findsOneWidget);
    final header = find.descendant(of: record, matching: find.byType(ListTile));
    Offset headerWhitespace() {
      final rect = tester.getRect(header);
      return Offset(rect.center.dx, rect.top + 4);
    }

    await tester.tapAt(headerWhitespace());
    await _settle(tester);
    expect(find.text('测试网络故障'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '打开完整日记'), findsNothing);
    await tester.tapAt(headerWhitespace());
    await _settle(tester);
    expect(find.text('测试网络故障'), findsNothing);
    expect(find.widgetWithText(FilledButton, '打开完整日记'), findsNothing);
    await tester.tap(title);
    await _settle(tester);
    expect(find.widgetWithText(FilledButton, '打开完整日记'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await _settle(tester);
    expect(find.text('测试网络故障'), findsNothing);
    await tester.tap(find.descendant(
      of: find.byKey(const PageStorageKey('queue-record-untitled')),
      matching: find.byIcon(Icons.expand_more),
    ));
    await _settle(tester);
    expect(find.text('测试网络故障'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('任务操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('忽略'));
    await _settle(tester);
    expect(find.widgetWithText(ChoiceChip, '失败 0'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, '已忽略 1'), findsOneWidget);
    expect(record, findsNothing);

    final ignored = find.widgetWithText(ChoiceChip, '已忽略 1');
    await tester.ensureVisible(ignored);
    await tester.tap(ignored);
    await _settle(tester);
    await tester.ensureVisible(find.byTooltip('任务操作'));
    await tester.tap(find.byTooltip('任务操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消忽略并重试'));
    await _settle(tester);
    expect((await queue.getJob('untitled'))?.state, AiAnalysisJobState.incomplete);
    expect(await queue.isPaused(), isTrue);
  });

  testWidgets('AI task queue can run a retry before its countdown expires',
      (tester) async {
    SharedPreferences.setMockInitialValues({'ai.useOfficial': false});
    const queue = AiAnalysisQueueRepository();
    final day = DateTime(2026, 7, 7);
    final entry = DiaryEntry(
      id: 'queue-retry-now',
      date: day,
      createdAt: day,
      updatedAt: day,
      content: '等待重试的记录',
      location: '',
      weather: '',
      temperature: '',
    );
    await const DiaryRepository().saveEntry(entry);
    final job = await queue.enqueueEmbeddingRebuildEntry(entry);
    await queue.saveJob(job.copyWith(
      state: AiAnalysisJobState.incomplete,
      retryCount: 3,
      nextRetryAt: DateTime.now().add(const Duration(hours: 1)),
    ));
    await tester.pumpWidget(const MaterialApp(home: AiTaskQueuePage()));
    await _settle(tester);
    expect(find.text('等待自动重试'), findsOneWidget);
    await tester.tap(find.text('立即重试'));
    await _settle(tester);
    expect(find.text('等待自动重试'), findsNothing);
    final completed = await queue.getJob(job.id);
    expect(completed?.state, AiAnalysisJobState.completed);
    expect(completed?.retryCount, 3);
  });

  testWidgets('AI task queue page shows unified queue progress',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    const queueRepository = AiAnalysisQueueRepository();
    const diaryRepository = DiaryRepository();
    final now = DateTime(2026, 7, 7);
    await diaryRepository.saveEntry(DiaryEntry(
      id: 'queue-page-entry',
      date: now,
      createdAt: now,
      updatedAt: now,
      content: '任务队列测试日记',
      location: '未选择地点',
      weather: '晴',
      temperature: '26',
    ));
    await queueRepository.saveJob(AiAnalysisJob(
      id: 'queue-page-entry',
      entryId: 'queue-page-entry',
      pipelineVersion: 1,
      state: AiAnalysisJobState.pending,
      currentStage: AiAnalysisStage.queued,
      createdAt: now,
      updatedAt: now,
    ));
    final earlier = DateTime(2026, 7, 1);
    final oldEntry = DiaryEntry(
      id: 'queue-page-older-entry',
      date: earlier,
      createdAt: earlier,
      updatedAt: earlier,
      content: '排在前面的旧日记',
      location: '未选择地点',
      weather: '晴',
      temperature: '26',
    );
    await diaryRepository.saveEntry(oldEntry);
    await queueRepository.enqueueEntry(oldEntry);

    await tester.pumpWidget(const MaterialApp(home: AiTaskQueuePage()));
    await _settle(tester);

    expect(find.text('日记整理进度'), findsOneWidget);
    expect(find.text('运行/待处理'), findsOneWidget);
    expect(find.text('全量重建向量'), findsNothing);
    expect(find.text('待处理'), findsOneWidget);
    expect(find.byKey(const ValueKey('queue-current-queue-page-older-entry')),
        findsOneWidget);
    expect(find.text('记录完成率'), findsOneWidget);
  });

  testWidgets('AI task queue page shows queued period jobs in unified list',
      (tester) async {
    SharedPreferences.setMockInitialValues({'ai.analysis.jobs.paused': true});
    await const AiAnalysisQueueRepository().saveJob(AiAnalysisJob(
      id: 'year:2026',
      entryId: '',
      type: AiAnalysisJobType.yearSummary,
      targetId: 'year:2026',
      pipelineVersion: 1,
      state: AiAnalysisJobState.pending,
      currentStage: AiAnalysisStage.queued,
      createdAt: DateTime(2026, 7, 1),
      updatedAt: DateTime(2026, 7, 1),
    ));

    await tester.pumpWidget(const TraceStoneApp());
    await tester.tap(find.text('我'));
    await _settle(tester);
    await tester.tap(find.text('日记整理进度'));
    await _settle(tester);

    expect(find.text('日记整理进度'), findsOneWidget);
    expect(find.text('运行/待处理'), findsOneWidget);
    expect(find.text('2026年'), findsWidgets);
    expect(find.text('待继续的任务'), findsOneWidget);
  });

  testWidgets('AI task queue displays every running job and saves its limit',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    const queue = AiAnalysisQueueRepository();
    final now = DateTime.now();
    await const DiaryRepository().saveEntry(DiaryEntry(
      id: 'active-one',
      date: DateTime(2025, 1, 2),
      createdAt: now,
      updatedAt: now,
      title: '整理中的日记标题',
      content: '整理中的预览正文',
      location: '',
      weather: '',
      temperature: '',
    ));
    for (final id in ['active-one', 'active-two']) {
      await queue.saveJob(AiAnalysisJob(
        id: id,
        entryId: id,
        pipelineVersion: 1,
        state: AiAnalysisJobState.running,
        currentStage: AiAnalysisStage.generatingInsight,
        createdAt: now,
        updatedAt: now,
      ));
    }

    await tester.pumpWidget(const MaterialApp(home: AiTaskQueuePage()));
    await _settle(tester);
    final task = find.byKey(const ValueKey('queue-current-active-one'));
    expect(task, findsOneWidget);
    expect(
        find.byKey(const ValueKey('queue-current-active-two')), findsOneWidget);
    final running = find.text('运行中 2/3');
    final pause = find.widgetWithText(FilledButton, '暂停整理');
    expect(running, findsOneWidget);
    expect(find.text('AI 整理队列'), findsNothing);
    expect(find.textContaining('全部任务记录'), findsNothing);
    expect(find.textContaining('可以离开此页面'), findsNothing);
    expect(
        tester.getCenter(pause).dx, greaterThan(tester.getCenter(running).dx));
    expect(tester.getCenter(pause).dy, tester.getCenter(running).dy);
    expect(tester.getTopLeft(pause).dy,
        lessThan(tester.getTopLeft(find.byType(CircularProgressIndicator)).dy));
    final overview = find.ancestor(of: pause, matching: find.byType(Card));
    final captions = [
      for (final label in ['运行/待处理', '已完成', '失败'])
        tester.getCenter(
            find.descendant(of: overview, matching: find.text(label))),
    ];
    expect(captions[0].dy, captions[1].dy);
    expect(captions[1].dy, captions[2].dy);
    expect(captions[1].dx - captions[0].dx,
        closeTo(captions[2].dx - captions[1].dx, .01));
    final arrows = find.descendant(of: task, matching: find.byType(ClipPath));
    expect(arrows, findsNWidgets(7));
    expect(
        find.descendant(of: task, matching: find.text('分析日记')), findsOneWidget);
    expect(find.descendant(of: task, matching: find.text('等待确认任务状态')),
        findsOneWidget);
    addTearDown(() => AiQueueProgressBus.clear('active-one'));
    AiQueueProgressBus.report(
        'active-one', 'generatingInsight', '正在准备相关资料', 0, 0);
    await tester.pump();
    expect(find.textContaining('正在准备相关资料 · 已用时'), findsOneWidget);
    AiQueueProgressBus.report(
        'active-one', 'generatingInsight', '正在请求 AI 分析', 0, 0);
    await tester.pump();
    expect(find.textContaining('正在请求 AI 分析 · 已用时'), findsOneWidget);
    final firstSize = tester.getSize(arrows.first);
    final firstPath =
        tester.widget<ClipPath>(arrows.first).clipper!.getClip(firstSize);
    expect(firstPath.contains(const Offset(.5, .5)), isFalse);
    expect(firstPath.contains(Offset(1, firstSize.height / 2)), isTrue);
    final middleSize = tester.getSize(arrows.at(1));
    final middlePath =
        tester.widget<ClipPath>(arrows.at(1)).clipper!.getClip(middleSize);
    expect(middlePath.contains(Offset(1, middleSize.height / 2)), isFalse);
    expect(middlePath.contains(Offset(5, middleSize.height / 2)), isTrue);
    expect(
        middlePath
            .contains(Offset(middleSize.width - 2, middleSize.height / 2)),
        isTrue);
    final lastSize = tester.getSize(arrows.last);
    final lastPath =
        tester.widget<ClipPath>(arrows.last).clipper!.getClip(lastSize);
    expect(lastPath.contains(Offset(lastSize.width - .5, lastSize.height - .5)),
        isFalse);
    expect(lastPath.contains(Offset(lastSize.width - 1, lastSize.height / 3)),
        isTrue);
    expect(
        find.descendant(of: task, matching: find.byType(Chip)), findsNothing);
    final diaryLink =
        find.widgetWithText(TextButton, '正在整理日记：2025年1月2日 整理中的日记标题');
    final taskStatus = find.descendant(of: task, matching: find.text('运行中'));
    expect(tester.getCenter(diaryLink).dy, tester.getCenter(taskStatus).dy);
    await tester.ensureVisible(diaryLink);
    await tester.tap(diaryLink);
    await _settle(tester);
    expect(
        find.descendant(
            of: find.byType(Dialog),
            matching: find.text('整理中的预览正文', findRichText: true)),
        findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await _settle(tester);
    final menu = find.descendant(
        of: find.byType(AppBar),
        matching: find.byKey(const ValueKey('ai-queue-concurrency')));
    expect(find.descendant(of: menu, matching: find.byIcon(Icons.more_vert)),
        findsOneWidget);
    await tester.tap(menu);
    await _settle(tester);
    expect(
        find.widgetWithText(PopupMenuItem<String>, '重建整理队列'), findsOneWidget);
    await tester.tap(find.widgetWithText(PopupMenuItem<String>, '线程上限'));
    await _settle(tester);
    final dialog = find.byType(SimpleDialog);
    expect(find.descendant(of: dialog, matching: find.text('线程上限')),
        findsOneWidget);
    expect(
        find.descendant(
            of: find.widgetWithText(SimpleDialogOption, '3 线程'),
            matching: find.byIcon(Icons.check)),
        findsOneWidget);
    await tester.tap(find.widgetWithText(SimpleDialogOption, '6 线程'));
    await _settle(tester);
    expect(await queue.concurrencyLimit(), 6);
    expect(find.text('运行中 2/6'), findsOneWidget);
    await tester.tap(menu);
    await _settle(tester);
    await tester.tap(find.widgetWithText(PopupMenuItem<String>, '重建整理队列'));
    await _settle(tester);
    expect(find.widgetWithText(AlertDialog, '重建整理队列'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await _settle(tester);
    expect(find.text('运行中 2/6'), findsOneWidget);
    await tester.tap(menu);
    await _settle(tester);
    await tester.tap(find.widgetWithText(PopupMenuItem<String>, '重建整理队列'));
    await _settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, '重建队列'));
    await _settle(tester);
    expect(await queue.isPaused(), isTrue);
    expect((await queue.listJobs()).map((job) => job.batchLabel).toSet().single,
        startsWith('重建整理队列'));
  });

  testWidgets('AI task queue continue processes a serial batch',
      (tester) async {
    SharedPreferences.setMockInitialValues({'ai.analysis.jobs.paused': true});
    const diaryRepository = DiaryRepository();
    const queueRepository = AiAnalysisQueueRepository();
    final now = DateTime(2026, 7, 10);
    for (var index = 0; index < 12; index++) {
      final entry = DiaryEntry(
        id: 'queue-continue-$index',
        date: now,
        createdAt: now,
        updatedAt: now,
        content: '第 ${index + 1} 篇队列日记。',
        location: '未选择地点',
        weather: '晴',
        temperature: '26',
      );
      await diaryRepository.saveEntry(entry);
      await queueRepository.enqueueEmbeddingRebuildEntry(entry);
    }

    await tester.pumpWidget(const MaterialApp(home: AiTaskQueuePage()));
    await _settle(tester);

    await tester.tap(find.text('继续整理'));
    await _settle(tester);

    final jobs = await queueRepository.listJobs();
    expect(
      jobs
          .where((job) => job.type == AiAnalysisJobType.embeddingRebuild)
          .where((job) => job.state == AiAnalysisJobState.completed),
      hasLength(12),
    );
  });

  testWidgets('AI task queue page queues full embedding rebuild',
      (tester) async {
    SharedPreferences.setMockInitialValues({'ai.analysis.jobs.paused': true});
    const diaryRepository = DiaryRepository();
    const embeddingRepository = AiEmbeddingRepository();
    final entry = DiaryEntry(
      id: 'queue-stale-embedding',
      date: DateTime(2026, 7, 8),
      createdAt: DateTime(2026, 7, 8),
      updatedAt: DateTime(2026, 7, 8),
      content: '这篇日记的历史相似度索引需要重建。',
      location: '家',
      weather: '晴',
      temperature: '26C',
    );
    final freshEntry = DiaryEntry(
      id: 'queue-current-embedding',
      date: DateTime(2026, 7, 9),
      createdAt: DateTime(2026, 7, 9),
      updatedAt: DateTime(2026, 7, 9),
      content: '这篇日记已有当前向量，但也应当支持全量重建。',
      location: '家',
      weather: '晴',
      temperature: '27C',
    );
    await diaryRepository.saveEntry(entry);
    await diaryRepository.saveEntry(freshEntry);
    await embeddingRepository.saveEmbedding(AiEmbedding(
      id: 'entry:${entry.id}',
      sourceType: AiEmbeddingSourceType.entry,
      sourceId: entry.id,
      entryId: entry.id,
      modelId: 'legacy-hashing-embedding',
      modelVersion: 'v0',
      dimensions: 64,
      vector: List<double>.filled(64, 0),
      generatedAt: DateTime(2026, 7, 1),
      textHash: 'stale',
    ));
    final currentEmbedding = const EmbeddingService().embed(freshEntry.content);
    await embeddingRepository.saveEmbedding(AiEmbedding(
      id: 'entry:${freshEntry.id}',
      sourceType: AiEmbeddingSourceType.entry,
      sourceId: freshEntry.id,
      entryId: freshEntry.id,
      modelId: currentEmbedding.modelId,
      modelVersion: currentEmbedding.modelVersion,
      dimensions: currentEmbedding.dimensions,
      vector: currentEmbedding.vector,
      generatedAt: DateTime(2026, 7, 1),
      textHash: currentEmbedding.textHash,
    ));

    await tester.pumpWidget(const TraceStoneApp());
    await tester.tap(find.text('我'));
    await _settle(tester);
    await tester.tap(find.text('日记整理进度'));
    await _settle(tester);

    expect(find.text('日记整理进度'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('维护工具'), 400,
        scrollable: find.byType(Scrollable).last);
    await tester.tap(find.text('维护工具'));
    await _settle(tester);
    await tester.ensureVisible(find.text('全量重建向量'));
    await tester.drag(
        find.byType(CustomScrollView).last, const Offset(0, -200));
    await _settle(tester);
    await tester.tap(find.text('全量重建向量'));
    await _settle(tester);

    final jobs = await const AiAnalysisQueueRepository().listJobs();
    expect(
      jobs
          .where((job) => job.type == AiAnalysisJobType.embeddingRebuild)
          .map((job) => job.entryId),
      containsAll([entry.id, freshEntry.id]),
    );
  });

  testWidgets('unknown named route does not fall back to today page',
      (tester) async {
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(MaterialApp(
      onGenerateRoute: AppRoutes.onGenerateRoute,
      onUnknownRoute: AppRoutes.onUnknownRoute,
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).pushNamed('/missing-route'),
          child: const Text('打开缺失页面'),
        ),
      ),
    ));
    await tester.tap(find.text('打开缺失页面'));
    await _settle(tester);

    expect(find.text('页面不存在'), findsOneWidget);
    expect(find.text('没有找到页面：/missing-route'), findsOneWidget);
  });

  testWidgets('insight page exports insight package in developer mode',
      (tester) async {
    final date = DateTime(2026, 7, 3);
    final insight = DiaryInsight(
      entryId: 'insight-export-entry',
      entryDate: date,
      generatedAt: date,
      reflection: '散步以后状态变轻松。',
      relatedMemories: const [
        RelatedMemoryInsight(
          title: '去年夏天的散步',
          reason: '同样提到散步后状态恢复',
          entryId: 'entry-2025-walk',
        ),
        RelatedMemoryInsight(
          title: '未验证的旧记忆',
          reason: 'AI 没有返回有效来源',
        ),
      ],
      emotion: '放松',
      keywords: const ['散步'],
      people: const [],
      stoneTitle: '',
      stoneDescription: '',
      memorySummary: '',
      memoryTags: const [],
      facts: [
        InsightClaim(
          text: '今天记录了散步。',
          evidence: [
            InsightEvidence(
              type: 'current_entry',
              id: 'insight-export-entry',
              date: date,
              summary: '晚饭后散步，状态变轻松。',
              quote: '走完以后轻松一点',
              relevance: '当前日记事实来源',
            ),
          ],
        ),
        InsightClaim(text: '这条结论没有有效来源。'),
      ],
      suggestions: const [
        InsightClaim(text: '明天晚饭后散步 10 分钟。'),
      ],
    );
    String? copiedText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText =
              (call.arguments as Map<Object?, Object?>?)?['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    SharedPreferences.setMockInitialValues({
      'settings.developerMode': true,
    });
    await const InsightRepository().saveInsight(insight);
    await tester.pumpWidget(const MaterialApp(home: InsightPage()));
    await _settle(tester);
    expect(find.text('今日分析'), findsWidgets);
    expect(find.text('今日分析包'), findsNothing);
    expect(find.text('证据来源'), findsOneWidget);
    expect(
      find.textContaining(
          'current_entry:insight-export-entry｜2026-07-03｜晚饭后散步，状态变轻松。'),
      findsOneWidget,
    );
    expect(find.textContaining('证据缺失：结论没有有效来源'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.widgetWithText(OutlinedButton, '复制分析包'),
      260,
      scrollable: find.byType(Scrollable).first,
    );
    await _settle(tester);
    expect(find.widgetWithText(OutlinedButton, '复制分析包'), findsOneWidget);
    await tester.tap(find.widgetWithText(OutlinedButton, '复制分析包'));
    await _settle(tester);
    expect(find.text('复制分析包？'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '复制'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(copiedText, contains('## Diary Insight'));
    expect(copiedText, contains('entryId=insight-export-entry'));
    expect(copiedText, contains('## Raw JSON'));
    expect(copiedText, contains('"facts"'));
    expect(copiedText, contains('明天晚饭后散步 10 分钟'));
    await tester.scrollUntilVisible(
      find.text('去年夏天的散步'),
      260,
      scrollable: find.byType(Scrollable).first,
    );
    await _settle(tester);
    expect(find.textContaining('来源 entry=entry-2025-walk'), findsOneWidget);
    expect(find.textContaining('来源未验证'), findsOneWidget);
  });

  testWidgets('insight page edits entry summary', (tester) async {
    SharedPreferences.setMockInitialValues({
      'settings.developerMode': true,
    });
    String? copiedText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText =
              (call.arguments as Map<Object?, Object?>?)?['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });
    final date = DateTime(2026, 7, 3);
    final entry = DiaryEntry(
      id: 'insight-summary-edit-entry',
      date: date,
      createdAt: date,
      content: '晚上散步以后，焦虑下降了一些，也整理了明天计划。',
      location: '未选择地点',
      weather: '晴',
      temperature: '26',
      updatedAt: date,
    );
    final summaryService = const EntrySummaryService();
    final segments = summaryService.buildSegments(entry);
    await const DiaryRepository().saveEntry(entry);
    final summary = summaryService.buildSummary(entry, segments).copyWith(
      dayNarrative: '没有证据的旧分析',
      keyPoints: const ['旧关键词切片'],
      importantQuotes: const ['日记里面没有这一句'],
    );
    await const EntrySummaryRepository().saveSummary(summary);
    await const InsightRepository().saveInsight(DiaryInsight(
      entryId: entry.id,
      entryDate: date,
      generatedAt: date,
      reflection: '散步后状态轻了一点。',
      relatedMemories: const [],
      emotion: '放松',
      keywords: const ['散步'],
      people: const [],
      stoneTitle: '',
      stoneDescription: '',
      memorySummary: '',
      memoryTags: const [],
    ));

    await tester.pumpWidget(const MaterialApp(home: InsightPage()));
    await _settle(tester);

    expect(find.text('日记摘要'), findsOneWidget);
    expect(find.text('日总结待复核'), findsOneWidget);
    expect(find.text('原文节选 · 2026-07-03'), findsOneWidget);
    expect(find.text(entry.content), findsOneWidget);
    expect(find.text('没有证据的旧分析'), findsNothing);
    expect(find.textContaining('旧关键词切片'), findsNothing);
    expect(find.textContaining('日记里面没有这一句'), findsNothing);
    await tester.tap(find.byTooltip('修正摘要'));
    await _settle(tester);
    await tester.enterText(
      find.widgetWithText(TextField, '摘要标题'),
      '散步恢复',
    );
    await tester.enterText(
      find.widgetWithText(TextField, '更准确的日记摘要'),
      '晚上散步后，焦虑感有所下降，也简单安排了明天。',
    );
    await tester.enterText(
      find.widgetWithText(TextField, '关键要点，每行一条'),
      '散步后焦虑下降\n整理明天计划',
    );
    await tester.tap(find.text('保存'));
    await _settle(tester);

    expect(find.text('散步恢复'), findsOneWidget);
    expect(
      find.textContaining(
        '晚上散步后，焦虑感有所下降',
        findRichText: true,
      ),
      findsWidgets,
    );
    expect(find.text('• 散步后焦虑下降'), findsOneWidget);
    final updated = await const EntrySummaryRepository()
        .getSummary('insight-summary-edit-entry');
    expect(updated?.generator, 'user-corrected');
    expect(updated?.qualityScore, greaterThan(0.5));
    expect(updated?.keyPoints, ['散步后焦虑下降', '整理明天计划']);
    expect(find.text('修订历史 1'), findsOneWidget);
    expect(find.textContaining('r2'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, '复制修订'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(copiedText, contains('## Entry Summary Revision Audit'));
    expect(copiedText, contains('entryId=insight-summary-edit-entry'));
    expect(copiedText, contains('currentRevision=2'));
    expect(copiedText, contains('previousBrief='));
    expect(copiedText, contains('updatedBrief=晚上散步后，焦虑感有所下降，也简单安排了明天。'));
  });

  testWidgets('verdict stays visible across matching proposals and a reopen',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    NarrativeProposal reading(String id) => NarrativeProposal(
          id: id,
          claim: '散步可能给你留出了写下来之前的停顿。',
          question: '这接近你当时想留出的时间吗？',
          threadIds: const ['walk'],
          sources: const [],
          hypothesisKey: 'time-to-pause',
        );
    Widget page() => MaterialApp(
          home: Scaffold(
            body: Column(children: [
              NarrativeVerdictActions(proposal: reading('day:walk')),
              NarrativeVerdictActions(proposal: reading('profile:walk')),
            ]),
          ),
        );
    await tester.pumpWidget(page());
    await _settle(tester);
    expect(find.text('想试一试'), findsNWidgets(2));

    await tester.tap(find.text('完全不对').first);
    await _settle(tester);
    expect(find.text('你已否定这条读法。'), findsNWidgets(2));
    expect(find.text('想试一试'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester);
    await tester.pumpWidget(page());
    await _settle(tester);
    expect(find.text('你已否定这条读法。'), findsNWidgets(2));
    await tester.tap(find.text('这说的是我').last);
    await _settle(tester);
    expect(find.text('你已认同这条读法。'), findsNWidgets(2));
    expect(find.text('想试一试'), findsNWidgets(2));
    expect(await const MemoryRepository().threads().verdictHistory(),
        hasLength(2));
  });

  testWidgets('insight feedback dialog keeps debug copy developer-only',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: AiFeedbackBar(entryId: 'feedback-copy-entry')),
    ));
    await tester.tap(find.text('不准确'));
    await _settle(tester);

    expect(find.text('哪里不准确？'), findsOneWidget);
    expect(find.textContaining('帮我重新核对这篇日记'), findsOneWidget);
    expect(find.textContaining('调试'), findsNothing);

    await tester.tap(find.text('取消'));
    await _settle(tester);

    SharedPreferences.setMockInitialValues({
      'settings.developerMode': true,
    });
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: AiFeedbackBar(entryId: 'feedback-copy-entry')),
    ));
    await tester.tap(find.text('不准确'));
    await _settle(tester);

    expect(find.textContaining('帮我重新核对这篇日记'), findsOneWidget);
    expect(find.textContaining('写入 AI 调试记录'), findsOneWidget);
  });

  testWidgets('inaccurate feedback starts regeneration feedback flow',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    var regenerationQueued = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: AiFeedbackBar(
          entryId: 'feedback-regeneration-entry',
          onRegenerationQueued: () => regenerationQueued = true,
        ),
      ),
    ));

    await tester.tap(find.text('不准确'));
    await _settle(tester);
    await tester.tap(find.widgetWithText(TextButton, '跳过'));
    await _settle(tester);

    final feedback = await const AiFeedbackRepository()
        .getFeedback('feedback-regeneration-entry');
    expect(feedback?.value, AiFeedbackValue.inaccurate);
    expect(regenerationQueued, isTrue);
    expect(find.text('已标记为不准确，正在重新整理'), findsOneWidget);
  });

  testWidgets('relationships page shows developer decision review',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'settings.developerMode': true,
    });
    String? copiedText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText =
              (call.arguments as Map<Object?, Object?>?)?['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });
    final date = DateTime(2026, 7, 3);
    const preferenceRepository = AiProfilePreferenceRepository();
    await const InsightRepository().saveInsight(DiaryInsight(
      entryId: 'relationship-decision-entry',
      entryDate: date,
      generatedAt: date,
      reflection: '洞察',
      relatedMemories: const [],
      emotion: '',
      keywords: const [],
      people: const ['小李'],
      stoneTitle: '',
      stoneDescription: '',
      memorySummary: '',
      memoryTags: const [],
      relationshipUpdates: const [
        RelationshipUpdateCandidate(
          personName: '小李',
          relationship: '同事',
          summary: '一起讨论了项目推进。',
          confidence: 0.62,
        ),
        RelationshipUpdateCandidate(
          personName: '小王',
          relationship: '朋友',
          summary: '简单聊了近况。',
          confidence: 0.54,
        ),
      ],
    ));
    await preferenceRepository.setConfirmed(
      targetType: AiProfilePreferenceTargetType.relationship,
      targetId: '小李',
      confirmed: true,
    );

    await tester.pumpWidget(const MaterialApp(home: RelationshipsPage()));
    await _settle(tester);

    expect(find.text('关系决策'), findsOneWidget);
    expect(find.text('全部 2'), findsOneWidget);
    expect(find.text('已确认 1'), findsOneWidget);
    expect(find.text('用户已确认'), findsOneWidget);
    expect(find.text('小李'), findsWidgets);
    expect(find.textContaining('preference=confirmed'), findsOneWidget);
    await tester.tap(find.text('已确认 1'));
    await _settle(tester);
    expect(find.text('显示 1/1'), findsOneWidget);
    expect(find.text('继续观察'), findsNothing);

    await tester.tap(find.widgetWithText(TextButton, '复制审计'));
    await _settle(tester);

    expect(find.text('已复制关系决策审计'), findsOneWidget);
    expect(copiedText, contains('## Relationship Decision Audit'));
    expect(copiedText, contains('kind=confirmed'));
    expect(copiedText, contains('targetId=小李'));
    expect(copiedText, contains('preference=confirmed'));
  });

  testWidgets('relationships page merges people and supports undo',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'settings.developerMode': true,
    });
    String? copiedText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText =
              (call.arguments as Map<Object?, Object?>?)?['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });
    final date = DateTime(2026, 7, 3);
    await const InsightRepository().saveInsight(DiaryInsight(
      entryId: 'relationship-merge-first',
      entryDate: date,
      generatedAt: date,
      reflection: '洞察',
      relatedMemories: const [],
      emotion: '',
      keywords: const [],
      people: const ['小李'],
      stoneTitle: '',
      stoneDescription: '',
      memorySummary: '',
      memoryTags: const [],
      relationshipUpdates: const [
        RelationshipUpdateCandidate(
          personName: '小李',
          relationship: '同事',
          summary: '一起讨论项目推进。',
          emotion: '平和',
          confidence: 0.62,
        ),
      ],
    ));
    await const InsightRepository().saveInsight(DiaryInsight(
      entryId: 'relationship-merge-second',
      entryDate: date.add(const Duration(days: 1)),
      generatedAt: date,
      reflection: '洞察',
      relatedMemories: const [],
      emotion: '',
      keywords: const [],
      people: const ['李同学'],
      stoneTitle: '',
      stoneDescription: '',
      memorySummary: '',
      memoryTags: const [],
      relationshipUpdates: const [
        RelationshipUpdateCandidate(
          personName: '李同学',
          relationship: '同事',
          summary: '继续沟通方案。',
          emotion: '专注',
          confidence: 0.58,
        ),
      ],
    ));

    await tester.pumpWidget(const MaterialApp(home: RelationshipsPage()));
    await _settle(tester);

    expect(find.text('小李'), findsWidgets);
    expect(find.text('李同学'), findsWidgets);

    await tester.ensureVisible(find.byTooltip('关系操作').first);
    await _settle(tester);
    await tester.tap(find.byTooltip('关系操作').first);
    await _settle(tester);
    await tester.tap(find.text('合并人物'));
    await _settle(tester);

    expect(find.text('合并人物'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '合并'));
    await _settle(tester);

    expect(find.textContaining('已将'), findsOneWidget);
    expect(find.text('已合并人物'), findsOneWidget);
    expect(find.textContaining('preference=merged'), findsOneWidget);
    expect(find.text('合并历史'), findsOneWidget);
    expect(find.textContaining('合并：'), findsOneWidget);
    await tester.ensureVisible(find.widgetWithText(TextButton, '复制审计'));
    await _settle(tester);
    await tester.tap(find.widgetWithText(TextButton, '复制审计'));
    await _settle(tester);
    expect(copiedText, contains('## Relationship Decision Audit'));
    expect(copiedText, contains('### Merge History'));
    expect(copiedText, contains('action=merge'));
    await tester.scrollUntilVisible(
      find.text('别名 2 个'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await _settle(tester);
    expect(find.text('别名 2 个'), findsOneWidget);
    expect(find.textContaining('也包括：'), findsOneWidget);
    expect(find.byTooltip('关系操作'), findsOneWidget);

    await tester.ensureVisible(find.text('最近互动'));
    await _settle(tester);
    await tester.tap(find.text('最近互动'));
    await _settle(tester);

    expect(find.text('合并依据'), findsOneWidget);
    expect(find.textContaining('aliases='), findsOneWidget);
    expect(find.textContaining('小李'), findsWidgets);
    expect(find.textContaining('李同学'), findsWidgets);
    expect(find.textContaining('| interactions=2 |'), findsOneWidget);

    await tester.tap(find.text('撤销'));
    await _settle(tester);

    final preferences =
        await const AiProfilePreferenceRepository().listPreferences();
    final mergeHistory = await const AiProfilePreferenceRepository()
        .listRelationshipMergeHistory();
    expect(preferences.where((item) => item.mergedInto.isNotEmpty), isEmpty);
    expect(mergeHistory.map((item) => item.action),
        contains(AiRelationshipMergeEventAction.merge));
    expect(mergeHistory.map((item) => item.action),
        contains(AiRelationshipMergeEventAction.undo));
    expect(find.text('小李'), findsWidgets);
    expect(find.text('李同学'), findsWidgets);
  });

  testWidgets('corrects long term memory summary', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime(2026, 7, 3);
    await const MemoryRepository().saveMemory(MemoryEntry(
      id: 'memory-correct-widget',
      sourceEntryId: 'entry',
      date: date,
      createdAt: date,
      summary: '散步一定能解决所有压力。',
      keywords: const ['散步'],
      emotion: '',
      people: const [],
      tags: const ['运动'],
    ));

    await tester.pumpWidget(
      const MaterialApp(home: MemoryManagementPage()),
    );
    await _settle(tester);
    await tester.tap(find.byTooltip('记忆操作').first);
    await _settle(tester);
    await tester.tap(find.text('修正'));
    await _settle(tester);
    await tester.enterText(
      find.widgetWithText(TextField, '更准确的记忆摘要'),
      '散步有时能帮助缓解压力。',
    );
    await tester.tap(find.text('保存'));
    await _settle(tester);

    expect(find.text('散步有时能帮助缓解压力。'), findsOneWidget);
  });

  testWidgets('memory page can merge and undo without replacing source records',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime(2025, 1, 1);
    const repository = MemoryRepository();
    for (final label in ['散步之后', '散步时']) {
      await const DiaryRepository().saveEntry(DiaryEntry(
        id: label,
        date: date,
        createdAt: date,
        updatedAt: date,
        content: label,
        location: '',
        weather: '',
        temperature: null,
      ));
      await repository.saveMemory(MemoryEntry(
        id: label,
        sourceEntryId: label,
        date: date,
        createdAt: date,
        summary: label,
        keywords: const ['散步'],
        emotion: '',
        people: const [],
        tags: [label],
      ));
    }
    await tester.pumpWidget(const MaterialApp(home: MemoryManagementPage()));
    await _settle(tester);
    await tester.tap(find.byTooltip('记忆操作').first);
    await _settle(tester);
    await tester.tap(find.text('与相似记忆合并'));
    await _settle(tester);
    final candidate = find.descendant(
        of: find.byType(AlertDialog), matching: find.byType(ListTile));
    expect(candidate, findsOneWidget);
    await tester.tap(candidate);
    await _settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, '合并召回'));
    await _settle(tester);
    expect(await repository.listUsableMemories(), hasLength(1));
    expect(await repository.listMemories(), hasLength(2));
    await tester.tap(find.byTooltip('记忆操作').first);
    await _settle(tester);
    await tester.tap(find.text('撤销合并'));
    await _settle(tester);
    expect(await repository.listUsableMemories(), hasLength(2));
  });

  testWidgets('memory page keeps lifecycle metrics out of normal mode',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime(2026, 7, 3);
    await const MemoryRepository().saveMemory(MemoryEntry(
      id: 'memory-normal-lifecycle',
      sourceEntryId: 'normal-entry',
      evidenceEntryIds: const ['normal-entry', 'older-entry'],
      date: date,
      createdAt: date,
      summary: '散步有时能帮助缓解压力。',
      keywords: const ['散步'],
      emotion: '',
      people: const [],
      tags: const ['运动'],
      importance: 0.72,
      confidence: 0.16,
      referenceCount: 3,
      decay: 0.4,
    ));

    await tester.pumpWidget(
      const MaterialApp(home: MemoryManagementPage()),
    );
    await _settle(tester);

    expect(find.text('来自 2 篇日记'), findsOneWidget);
    expect(find.text('低置信'), findsOneWidget);
    expect(find.textContaining('重要度'), findsNothing);
    expect(find.textContaining('置信度'), findsNothing);
    expect(find.textContaining('引用'), findsNothing);
    expect(find.textContaining('衰减'), findsNothing);
  });

  testWidgets('memory page shows source entries in developer mode',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'settings.developerMode': true,
    });
    final date = DateTime(2026, 7, 3);
    await const MemoryRepository().saveMemory(MemoryEntry(
      id: 'memory-source-widget',
      sourceEntryId: 'first-entry',
      evidenceEntryIds: const ['first-entry', 'second-entry'],
      date: date,
      createdAt: date,
      summary: '散步有时能帮助缓解压力。',
      keywords: const ['散步'],
      emotion: '',
      people: const [],
      tags: const ['运动'],
    ));

    await tester.pumpWidget(
      const MaterialApp(home: MemoryManagementPage()),
    );
    await _settle(tester);

    expect(find.text('证据来源'), findsOneWidget);
    expect(find.text('调试信息'), findsOneWidget);
    expect(find.text('memory:memory-source-widget'), findsOneWidget);
    expect(find.text('sourceEntry:first-entry'), findsOneWidget);
    expect(find.text('updatedAt:${date.toIso8601String()}'), findsOneWidget);
    expect(find.text('lastReferencedAt:${date.toIso8601String()}'),
        findsOneWidget);
    expect(find.text('entry:first-entry'), findsOneWidget);
    expect(find.text('entry:second-entry'), findsOneWidget);
  });

  testWidgets('memory page copies lifecycle audit in developer mode',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'settings.developerMode': true,
    });
    String? copiedText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText =
              (call.arguments as Map<Object?, Object?>?)?['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });
    final date = DateTime(2026, 7, 3);
    await const MemoryRepository().saveMemory(MemoryEntry(
      id: 'memory-audit-widget',
      sourceEntryId: 'audit-entry',
      evidenceEntryIds: const ['audit-entry', 'older-audit-entry'],
      date: date,
      createdAt: date,
      lastReferencedAt: DateTime(2026, 7, 4),
      summary: '散步有时能帮助缓解压力。',
      keywords: const ['散步', '压力'],
      emotion: '放松',
      people: const ['小李'],
      tags: const ['运动'],
      importance: 0.72,
      confidence: 0.64,
      referenceCount: 5,
      decay: 0.18,
    ));

    await tester.pumpWidget(
      const MaterialApp(home: MemoryManagementPage()),
    );
    await _settle(tester);
    await tester.tap(find.widgetWithText(TextButton, '复制审计'));
    await _settle(tester);

    expect(find.text('已复制记忆审计'), findsOneWidget);
    expect(copiedText, contains('# Memory Audit'));
    expect(copiedText, contains('id=memory-audit-widget'));
    expect(copiedText, contains('source=memory:memory-audit-widget'));
    expect(copiedText, contains('sourceEntry=audit-entry'));
    expect(copiedText, contains('importance=0.720'));
    expect(copiedText, contains('confidence=0.640'));
    expect(copiedText, contains('referenceCount=5'));
    expect(copiedText, contains('decay=0.180'));
    expect(copiedText, contains('- entry:older-audit-entry'));
    expect(copiedText, contains('keywords=散步, 压力'));
    expect(copiedText, contains('people=小李'));
  });

  testWidgets('shows shaping stone candidates', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime(2026, 7, 3);
    await const InsightRepository().saveInsight(DiaryInsight(
      entryId: 'entry',
      entryDate: date,
      generatedAt: date,
      reflection: '洞察',
      relatedMemories: const [],
      emotion: '平静',
      keywords: const ['散步'],
      people: const [],
      stoneTitle: '晚饭后散步 10 分钟',
      stoneDescription: '不用追求速度，走一小圈即可。',
      memorySummary: '',
      memoryTags: const [],
    ));

    await tester.pumpWidget(
      const MaterialApp(home: ShapingStonePage()),
    );
    await _settle(tester);

    expect(find.text('成长线索'), findsOneWidget);
    expect(find.text('可以轻轻尝试'), findsOneWidget);
    expect(find.text('候选'), findsNothing);
    expect(find.text('晚饭后散步 10 分钟'), findsOneWidget);
    expect(find.text('散步'), findsOneWidget);
  });

  testWidgets('shows shaping stone progress hints from later diaries',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime(2026, 7, 3);
    await const StoneTaskRepository().saveTask(StoneTask(
      id: 'stone:walk',
      sourceEntryId: 'source-entry',
      title: '晚饭后散步 10 分钟',
      description: '焦虑时走一小圈即可。',
      createdAt: date,
      updatedAt: date,
      tags: const ['散步', '焦虑'],
    ));
    await const DiaryRepository().saveEntry(DiaryEntry(
      id: 'later-entry',
      date: DateTime(2026, 7, 4),
      createdAt: DateTime(2026, 7, 4),
      content: '晚上真的去散步了，焦虑下降了一些。',
      location: '未选择地点',
      weather: '晴',
      temperature: '26',
      updatedAt: DateTime(2026, 7, 4),
    ));

    await tester.pumpWidget(
      const MaterialApp(home: ShapingStonePage()),
    );
    await _settle(tester);

    expect(find.text('最近日记可能提到了这一步'), findsOneWidget);
    expect(find.text('记为有变化'), findsOneWidget);
  });

  testWidgets('edits shaping stone task title', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime(2026, 7, 3);
    await const StoneTaskRepository().saveTask(StoneTask(
      id: 'stone:edit',
      sourceEntryId: 'entry',
      title: '散步 10 分钟',
      description: '走一小圈即可。',
      createdAt: date,
      updatedAt: date,
    ));

    await tester.pumpWidget(
      const MaterialApp(home: ShapingStonePage()),
    );
    await _settle(tester);
    await tester.tap(find.text('编辑').first);
    await _settle(tester);
    await tester.enterText(
        find.widgetWithText(TextField, '散步 10 分钟'), '散步 15 分钟');
    await tester.tap(find.text('保存'));
    await _settle(tester);

    expect(find.text('散步 15 分钟'), findsOneWidget);
  });

  testWidgets('records shaping stone check-in', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime(2026, 7, 3);
    await const StoneTaskRepository().saveTask(StoneTask(
      id: 'stone:checkin',
      sourceEntryId: 'entry',
      title: '散步 10 分钟',
      description: '走一小圈即可。',
      createdAt: date,
      updatedAt: date,
    ));

    await tester.pumpWidget(
      const MaterialApp(home: ShapingStonePage()),
    );
    await _settle(tester);
    await tester.tap(find.text('写下变化'));
    await _settle(tester);
    await tester.enterText(find.byType(TextField).last, '今天散步了 8 分钟');
    await tester.tap(find.text('保存'));
    await _settle(tester);

    expect(find.text('进展 1 次'), findsOneWidget);
    expect(find.textContaining('今天散步了 8 分钟'), findsOneWidget);
  });

  testWidgets('adds calendar memory from settings page', (tester) async {
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(
      const MaterialApp(home: CalendarMemoryPage()),
    );
    await _settle(tester);
    await tester.tap(find.text('新增'));
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, '名称'), '外婆生日');
    await tester.enterText(find.widgetWithText(TextField, '备注'), '重要家庭纪念日');
    await tester.tap(find.text('保存'));
    await _settle(tester);

    expect(find.text('外婆生日'), findsOneWidget);
    expect(find.text('重要家庭纪念日'), findsOneWidget);
  });

  testWidgets('adds lunar calendar memory from settings page', (tester) async {
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(
      const MaterialApp(home: CalendarMemoryPage()),
    );
    await _settle(tester);
    await tester.tap(find.text('新增'));
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, '名称'), '农历生日');
    await tester.tap(find.text('农历'));
    await _settle(tester);
    await tester.tap(find.text('保存'));
    await _settle(tester);

    expect(find.text('农历生日'), findsOneWidget);
    expect(find.textContaining('农历'), findsWidgets);
  });

  testWidgets('custom ai requires privacy confirmation', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    await tester.pumpWidget(
      const MaterialApp(home: CustomAiPage()),
    );
    await _settle(tester);
    await tester.tap(find.widgetWithText(SwitchListTile, '使用官方 AI'));
    await _settle(tester);

    expect(find.textContaining('会将必要上下文'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextField, '接口 URL'),
      'https://example.invalid/v1',
    );
    await tester.enterText(find.widgetWithText(TextField, '秘钥'), 'test-key');
    await tester.enterText(find.widgetWithText(TextField, '模型'), 'test-model');
    expect(find.text('历史相似度'), findsOneWidget);
    expect(find.widgetWithText(TextField, '向量模型'), findsNothing);
    await tester.drag(find.byType(ListView), const Offset(0, -320));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('保存设置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('使用第三方 AI？'), findsOneWidget);
    expect(find.textContaining('日记原文'), findsOneWidget);

    await tester.tap(find.text('我理解并继续'));
    await _settle(tester);

    expect(find.text('已保存 AI 设置；历史相似度使用本地模式'), findsOneWidget);
    expect(prefs.getBool('ai.embeddingUseChatConfig'), isTrue);
    expect(prefs.getString('ai.embeddingModel'), 'text-embedding-3-small');
    expect(prefs.getBool('ai.embeddingRemoteAvailable'), isFalse);
  });

  testWidgets('custom ai settings ignore invalid stored preference types',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'ai.useOfficial': <String>['bad'],
      'ai.platform': <String>['OpenAI'],
      'ai.baseUrl': <String>['https://bad.example'],
      'ai.apiKey': <String>['bad-key'],
      'ai.model': <String>['bad-model'],
      'ai.embeddingUseChatConfig': <String>['bad'],
      'ai.embeddingPlatform': <String>['OpenAI'],
      'ai.embeddingBaseUrl': <String>['https://bad.example'],
      'ai.embeddingApiKey': <String>['bad-key'],
      'ai.embeddingModel': <String>['bad-embedding-model'],
      'ai.customPrivacyAccepted': <String>['bad'],
    });

    await tester.pumpWidget(
      const MaterialApp(home: CustomAiPage()),
    );
    await _settle(tester);

    expect(find.text('自定义 AI'), findsOneWidget);
    expect(find.text('使用官方 AI'), findsOneWidget);
    expect(find.text('gpt-4.1-mini'), findsOneWidget);
    expect(find.text('历史相似度'), findsOneWidget);
    expect(find.text('text-embedding-3-small'), findsNothing);
  });

  testWidgets('diary editor ignores invalid stored preference types',
      (tester) async {
    final date = DateTime(2026, 7, 3);
    SharedPreferences.setMockInitialValues({
      'diary.headingLevel': <String>['bad'],
      'diary.listStyle': <String>['bad'],
      'diary.autoSave': <String>['bad'],
      'diary.aiFix.useCustom': <String>['bad'],
      'diary.aiFix.customRule': <String>['bad'],
      'diary.recentLocations': 'bad',
    });
    await const DiaryRepository().saveEntry(DiaryEntry(
      id: 'editor-invalid-prefs',
      date: date,
      createdAt: date,
      content: '已有日记内容',
      location: '家',
      weather: '晴',
      temperature: '26',
      updatedAt: date,
    ));

    await tester.pumpWidget(MaterialApp(
      onGenerateRoute: (_) => MaterialPageRoute(
        settings: const RouteSettings(arguments: 'editor-invalid-prefs'),
        builder: (_) => const DiaryEditPage(),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('日记'), findsWidgets);
    expect(find.textContaining('已有日记内容'), findsOneWidget);
  });

  testWidgets(
      'diary reader copies the original and analysis in separate blocks',
      (tester) async {
    SharedPreferences.setMockInitialValues({'settings.developerMode': true});
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final date = DateTime(2026, 7, 3);
    final entry = DiaryEntry(
      id: 'copy-historical-summary',
      date: date,
      createdAt: date,
      updatedAt: date,
      content: '这段原始正文与摘要分开。\n\n```notes\n原文内的代码块\n```',
      location: '',
      weather: '',
      temperature: '',
    );
    await const DiaryRepository().saveEntry(entry);
    const service = EntrySummaryService();
    final summary = service.buildSummary(entry, service.buildSegments(entry));
    await const EntrySummaryRepository().saveSummary(summary.copyWith(
      brief: '历史日记的摘要。',
      importantQuotes: const ['今天开始画画。'],
    ));

    await const InsightRepository().saveInsight(DiaryInsight.fromJson({
      'entryId': entry.id,
      'entryDate': date.toIso8601String(),
      'reflection': '你可能想给尚未说完的话留出一点空间。',
    }));

    await tester.pumpWidget(MaterialApp(
      onGenerateRoute: (_) => MaterialPageRoute(
        settings: RouteSettings(arguments: entry.id),
        builder: (_) => const DiaryEditPage(),
      ),
    ));
    await _settle(tester);
    final copy = find.byTooltip('复制日记分析');
    await tester.ensureVisible(copy);
    final refresh = find.byTooltip('重新分析');
    expect(refresh, findsOneWidget);
    expect(tester.getCenter(copy).dx, lessThan(tester.getCenter(refresh).dx));
    await tester.tap(copy);
    await tester.pump();
    expect(copied, startsWith('# 日记与 AI 分析 · 2026-07-03'));
    expect(copied, contains('历史日记的摘要。'));
    expect(copied, contains('## 日记原文\n\n````text\n${entry.content}\n````'));
    expect(
        copied,
        contains('## AI 分析\n\n```text\n'
            '你可能想给尚未说完的话留出一点空间。\n```'));
    expect(copied, contains('## 开发者调试'));
    expect(copied, contains('entry:copy-historical-summary'));
    expect(copied, contains('```json narrative-evidence\n{\n  "day":'));
  });

  testWidgets(
      'diary reader hides the analysis when another diary corrects its evidence',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final now = DateTime.now();
    final day = DateTime(now.year, now.month, now.day);
    DiaryEntry entry(String id, DateTime date, String content) => DiaryEntry(
        id: id,
        date: date,
        createdAt: date,
        updatedAt: date,
        content: content,
        location: '',
        weather: '',
        temperature: null);
    final source = entry('day-replaced-evidence',
        day.subtract(const Duration(days: 1)), '我记得是当面问清楚的。');
    const diaries = DiaryRepository();
    await diaries.saveEntry(source);
    const type = NarrativeThreadType.pattern;
    const name = '核对事情经过';
    final threadId = ThreadObservation.idFor(type, name);
    final archive = const MemoryRepository().threads();
    final original = ThreadEvidence.anchor(source, source.content,
        ThreadIncrement.newEvidence, '当面询问', source.date);
    await archive.replaceObservations(source, [
      ThreadObservation(threadId, type, name, original),
    ]);
    final proposal = NarrativeProposal.create(
      scope: 'day:${source.id}',
      hypothesis: '当面问清楚',
      claim: '当面问清可能让事情有了着落。',
      question: '你当时在意的是这件事吗？',
      threadIds: {threadId},
      sources: [original],
    );
    await const EntrySummaryRepository().saveSummary(
        const EntrySummaryService().buildSummary(source, []).copyWith(
      dayTitle: '当面问过的一件事',
      dayNarrative: '你在日记里记下一次谈话。',
      dayAnchor: original.quote,
      dayProposal: proposal,
    ));
    await tester
        .pumpWidget(MaterialApp(home: DiaryEditPage(entryId: source.id)));
    await _settle(tester);
    expect(find.text(proposal.claim, findRichText: true), findsOneWidget);

    final correction =
        entry('day-corrected-evidence', day, '回看消息，原来那次是在电话里问的。');
    await _withBackgroundWork(tester, () async {
      await diaries.saveEntry(correction);
      await archive.replaceObservations(correction, [
        ThreadObservation(
            threadId,
            type,
            name,
            ThreadEvidence.anchor(correction, correction.content,
                ThreadIncrement.counterExample, '更正询问方式', day),
            supersedesEvidenceId: original.id),
      ]);
    });
    await _settle(tester);
    expect(find.text('原文有变化，分析待复核。'), findsOneWidget);
    expect(find.text(proposal.claim, findRichText: true), findsNothing);
    expect(find.text('这说的是我'), findsNothing);
  });

  testWidgets('diary lists real related entries and opens the selected diary',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final today = DateTime(2026, 7, 3);
    final earlier = today.subtract(const Duration(days: 1));
    final current = DiaryEntry(
        id: 'related-list-current',
        date: today,
        createdAt: today,
        updatedAt: today,
        title: '今天',
        content: '后来我才意识到我在等她说清什么时候来。',
        location: '',
        weather: '',
        temperature: null);
    final original = DiaryEntry(
        id: 'related-list-original',
        date: earlier,
        createdAt: earlier,
        updatedAt: earlier,
        content: '# 以前的约定\n\n这一篇是关联日记的完整原文。',
        location: '',
        weather: '',
        temperature: null);
    const diaries = DiaryRepository();
    await diaries.saveEntry(current);
    await diaries.saveEntry(original);
    await const InsightRepository().saveInsight(DiaryInsight(
        entryId: current.id,
        entryDate: today,
        generatedAt: today,
        reflection: '你可能在等一句能拿来安排自己时间的话。',
        relatedMemories: [
          RelatedMemoryInsight(
              title: '旧名字', reason: '过去的约定', entryId: original.id),
          RelatedMemoryInsight(title: '没对应原文', reason: '', entryId: 'deleted'),
          RelatedMemoryInsight(title: '重复', reason: '', entryId: original.id),
        ],
        emotion: '',
        keywords: const [],
        people: const [],
        stoneTitle: '旧版独立建议',
        stoneDescription: '额外建议',
        memorySummary: '',
        memoryTags: const []));
    await tester.pumpWidget(MaterialApp(
        onGenerateRoute: AppRoutes.onGenerateRoute,
        home: DiaryEditPage(entryId: current.id)));
    await _settle(tester);
    final related = find.text('关联日记 1 篇');
    expect(related, findsOneWidget);
    await tester.ensureVisible(related);
    await tester.tap(related);
    await _settle(tester);
    final link = find.byWidgetPredicate((widget) =>
        widget is DiaryPreviewLink && widget.entryId == original.id);
    expect(link, findsOneWidget);
    final title = tester.widget<DiaryPreviewLink>(link).title;
    expect(title, contains('2026-07-02'));
    expect(title, contains('以前的约定'));
    expect(find.text('没对应原文'), findsNothing);
    expect(find.text('旧版独立建议'), findsNothing);
    await tester.ensureVisible(link);
    await tester.tap(link);
    await _settle(tester);
    final preview = find.byType(DiaryPreviewDialog);
    expect(
      find.descendant(
        of: preview,
        matching: find.text('这一篇是关联日记的完整原文。', findRichText: true),
      ),
      findsOneWidget,
    );
  });

  testWidgets('diary hides stale interpretations and retired extra text',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime(2026, 7, 3);
    final original = DiaryEntry(
        id: 'stale-day-proposal',
        date: date,
        createdAt: date,
        updatedAt: date,
        content: '我在纸上写下要说的话。',
        location: '',
        weather: '',
        temperature: null);
    final revised = DiaryEntry.fromJson({
      ...original.toJson(),
      'content': '后来只在心里想了一遍。',
      'updatedAt': date.add(const Duration(minutes: 1)).toIso8601String()
    });
    await const DiaryRepository().saveEntry(revised);
    const preparation = EntrySummaryService();
    final summary =
        preparation.buildSummary(original, preparation.buildSegments(original));
    final proposal = NarrativeProposal.create(
        scope: 'day:${original.id}',
        hypothesis: '写下才说得清楚',
        claim: '写在纸上，可能让你先找到一句有把握的话。',
        question: '当时你想过给自己一点时间吗？',
        threadIds: {
          'notes'
        },
        sources: [
          ThreadEvidence.anchor(original, original.content,
              ThreadIncrement.newEvidence, '先写下', date)
        ]);
    await const EntrySummaryRepository().saveSummary(summary.copyWith(
        dayTitle: '早先的分析标题',
        dayNarrative: '你把话留在纸上。',
        dayAnchor: original.content,
        dayProposal: proposal,
        dayUserLine: '我当时只是怕忘记。'));
    await tester
        .pumpWidget(MaterialApp(home: DiaryEditPage(entryId: revised.id)));
    await _settle(tester);
    expect(find.text('早先的分析标题'), findsNothing);
    expect(find.text(proposal.question), findsNothing);
    expect(find.textContaining('我当时只是怕忘记。'), findsNothing);
  });

  testWidgets('diary reader selects text, pages, and edits at the tapped caret',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime(2026, 7, 3);
    const firstLine = 'Opening';
    const heading = 'Second paragraph';
    for (final (id, title, content) in [
      ('gesture-first', 'First diary', '$firstLine\n# $heading'),
      ('gesture-next', 'Next diary', 'Other entry'),
    ]) {
      await const DiaryRepository().saveEntry(DiaryEntry(
        id: id,
        date: date,
        createdAt: date,
        updatedAt: date,
        content: content,
        title: title,
        location: '家',
        weather: '晴',
        temperature: '26',
      ));
    }
    await tester.pumpWidget(MaterialApp(
      onGenerateRoute: AppRoutes.onGenerateRoute,
      home: Scaffold(body: Builder(builder: (context) {
        return TextButton(
          onPressed: () => Navigator.of(context).pushNamed(
            AppRoutes.diaryEditPath('gesture-first'),
            arguments: const DiaryReadingSequence(
              'gesture-first',
              ['gesture-first', 'gesture-next'],
            ),
          ),
          child: const Text('打开日记'),
        );
      })),
    ));

    final open = find.text('打开日记');
    await tester.tap(open);
    await _settle(tester);

    RenderParagraph paragraph(String text) => tester.renderObject(
          find.descendant(of: find.text(text), matching: find.byType(RichText)),
        );
    Future<void> doubleTapAt(String text, int offset,
        {PointerDeviceKind kind = PointerDeviceKind.touch}) async {
      final render = paragraph(text);
      final glyph = render
          .getBoxesForSelection(TextSelection(
            baseOffset: offset,
            extentOffset: offset + 1,
          ))
          .single;
      final point = render.localToGlobal(
          Offset(glyph.left + 1, (glyph.top + glyph.bottom) / 2));
      await tester.tapAt(point, kind: kind);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(point, kind: kind);
      await tester.pumpAndSettle();
    }

    await tester.longPress(find.text(firstLine));
    await tester.pumpAndSettle();
    expect(paragraph(firstLine).selections, isNotEmpty);
    expect(find.byType(TextField), findsNothing);
    tester
        .state<SelectableRegionState>(find.byType(SelectableRegion))
        .clearSelection();
    await tester.pumpAndSettle();

    await tester.drag(find.text(firstLine), const Offset(-500, 0));
    await _settle(tester);
    expect(find.text('Next diary').hitTestable(), findsOneWidget);
    await tester.drag(find.text('Other entry'), const Offset(500, 0),
        kind: PointerDeviceKind.mouse);
    await _settle(tester);
    expect(find.text('First diary').hitTestable(), findsOneWidget);

    await doubleTapAt('First diary', 3, kind: PointerDeviceKind.mouse);
    final titleField = tester.widget<TextField>(find.byWidgetPredicate(
        (widget) =>
            widget is TextField && widget.controller?.text == 'First diary'));
    expect(titleField.focusNode!.hasFocus, isTrue);
    expect(titleField.controller!.selection.baseOffset, 3);
    expect(titleField.controller!.selection.isCollapsed, isTrue);
    await tester.tap(find.byTooltip('返回'));
    await _settle(tester);
    expect(find.byType(DiaryReader), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('First diary').hitTestable(), findsOneWidget);

    await doubleTapAt(heading, 4);
    final bodyField = tester.widget<TextField>(find.byWidgetPredicate(
        (widget) => widget is TextField && widget.maxLines == null));
    expect(bodyField.focusNode!.hasFocus, isTrue);
    expect(bodyField.controller!.selection.baseOffset, firstLine.length + 7);
    expect(bodyField.controller!.selection.isCollapsed, isTrue);
  });

  testWidgets('editing a diary returns to the same reading position',
      (tester) async {
    SharedPreferences.setMockInitialValues({'diary.autoSave': false});
    const id = 'reading-position-after-edit';
    final date = DateTime(2026, 7, 3);
    const diaryRepository = DiaryRepository();
    await diaryRepository.saveEntry(DiaryEntry(
      id: id,
      date: date,
      createdAt: date,
      updatedAt: date,
      title: '原来的标题',
      content: List.generate(60, (index) => '长日记第 ${index + 1} 行').join('\n'),
      location: '家',
      weather: '晴',
      temperature: null,
    ));
    await tester.pumpWidget(MaterialApp(
      onGenerateRoute: AppRoutes.onGenerateRoute,
      home: Scaffold(body: Builder(builder: (context) {
        return TextButton(
          onPressed: () => Navigator.of(context).pushNamed(
            AppRoutes.diaryEditPath(id),
            arguments: const DiaryReadingSequence(id, [id]),
          ),
          child: const Text('阅读日记'),
        );
      })),
    ));
    final open = find.text('阅读日记');
    await tester.tap(open);
    await _settle(tester);

    final body = find.byKey(const PageStorageKey('diary-read-$id'));
    final scrollable = find.descendant(
        of: body, matching: find.byType(Scrollable)).first;
    double readOffset() =>
        tester.state<ScrollableState>(scrollable).position.pixels;
    await tester.drag(body, const Offset(0, -450));
    await tester.pumpAndSettle();
    final offset = readOffset();
    expect(offset, greaterThan(0));

    final edit = find.byType(FloatingActionButton);
    final titleField = find.descendant(
        of: find.byType(AppBar), matching: find.byType(TextField));
    await tester.tap(edit);
    await tester.pump();
    await tester.enterText(titleField, '未保存的标题');
    await tester.binding.handlePopRoute();
    await _settle(tester);
    await tester.tap(find.text('不保存'));
    await _settle(tester);
    expect(find.text('原来的标题'), findsOneWidget);
    expect(readOffset(), closeTo(offset, 1));
    expect((await diaryRepository.getEntryById(id))!.title, '原来的标题');

    await tester.tap(edit);
    await tester.pump();
    await tester.enterText(titleField, '保存后的标题');
    await tester.tap(find.byTooltip('返回'));
    await _settle(tester);
    await tester.tap(find.text('保存'));
    await _settle(tester);
    expect(find.text('保存后的标题'), findsOneWidget);
    expect(readOffset(), closeTo(offset, 1));
    expect((await diaryRepository.getEntryById(id))!.title, '保存后的标题');
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(open.hitTestable(), findsOneWidget);
  });

  testWidgets('diary reader explains persisted AI waiting status',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime(2026, 7, 3);
    await const DiaryRepository().saveEntry(DiaryEntry(
      id: 'editor-ai-waiting-status',
      date: date,
      createdAt: date,
      content: '今天保存后等待 AI 继续分析。',
      location: '家',
      weather: '晴',
      temperature: '26',
      updatedAt: date,
    ));
    await const InsightRepository().saveStatus(DiaryAnalysisStatus(
      entryId: 'editor-ai-waiting-status',
      state: DiaryAnalysisState.incomplete,
      updatedAt: date,
      message: '本地资料已整理，等待 AI 可用后生成今日分析',
    ));

    await tester.pumpWidget(MaterialApp(
      onGenerateRoute: (_) => MaterialPageRoute(
        settings: const RouteSettings(arguments: 'editor-ai-waiting-status'),
        builder: (_) => const DiaryEditPage(),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('分析未完成'), findsNothing);
    expect(find.text('本地资料已整理，等待 AI 可用后生成今日分析'), findsOneWidget);
    expect(find.text('可以稍后点底部刷新重新分析。'), findsNothing);
    expect(find.text('正在结合历史记录与相关日记生成分析。'), findsNothing);
  });

  testWidgets('diary evidence sections ignore a saved scroll offset',
      (tester) async {
    final date = DateTime(2025, 12, 16);
    final entry = DiaryEntry(
      id: 'evidence-scroll-entry',
      date: date,
      createdAt: date,
      updatedAt: date,
      title: '发生过的事',
      content: '写下今天发生的事。',
      location: '',
      weather: '',
      temperature: null,
    );
    final bucket = PageStorageBucket();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PageStorage(
          bucket: bucket,
          child: Builder(
            key: const PageStorageKey('diary-scroll-offset'),
            builder: (context) {
              bucket.writeState(context, 69);
              return Column(children: [
                RelatedDiaryList(entries: [entry]),
                DiaryEvidenceDisclosure(title: '证据日记', sources: [
                  (entryId: entry.id, label: '证据链接', excerpt: null),
                ]),
              ]);
            },
          ),
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('关联日记 1 篇'));
    await _settle(tester);
    expect(find.text('2025-12-16  发生过的事'), findsOneWidget);
    expect(find.text('证据链接'), findsNothing);
    await tester.tap(find.text('证据日记 1 篇'));
    await _settle(tester);
    expect(find.text('证据链接'), findsOneWidget);
  });

  testWidgets('diary deep link back skips the unregistered diary prefix',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime(2025, 12, 16);
    for (final id in ['first-diary-link', 'second-diary-link']) {
      await const DiaryRepository().saveEntry(DiaryEntry(
        id: id,
        date: date,
        createdAt: date,
        updatedAt: date,
        content: id,
        location: '',
        weather: '',
        temperature: null,
      ));
    }
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigator,
      initialRoute: AppRoutes.diaryEditPath('first-diary-link'),
      onGenerateRoute: AppRoutes.onGenerateRoute,
      onUnknownRoute: AppRoutes.onUnknownRoute,
      home: const Scaffold(body: Text('返回测试首页')),
    ));
    await _settle(tester);
    expect(tester.widget<DiaryEditPage>(find.byType(DiaryEditPage)).entryId,
        'first-diary-link');
    unawaited(navigator.currentState!.pushNamed<void>(
        AppRoutes.diaryEditPath('second-diary-link')));
    await _settle(tester);
    await navigator.currentState!.maybePop();
    await _settle(tester);
    expect(tester.widget<DiaryEditPage>(find.byType(DiaryEditPage)).entryId,
        'first-diary-link');
    await navigator.currentState!.maybePop();
    await _settle(tester);
    expect(find.text('返回测试首页'), findsOneWidget);
    expect(find.text('页面不存在'), findsNothing);
  });

  testWidgets('day analysis formats at most one inline emphasis', (tester) async {
    const visible = '# 普通行\n你把没说完的话留在纸上，也给自己留了余地。';
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SimpleMarkdownText.boldOnly(
          text: '# 普通行\n你把**没说完的话**留在纸上，也给自己**留了余地**。',
        ),
      ),
    ));
    final rendered = tester.widget<Text>(find.text(visible));
    final spans = (rendered.textSpan! as TextSpan).children!.whereType<TextSpan>();
    expect(spans.where((span) => span.style?.fontWeight == FontWeight.w700)
        .map((span) => span.text), ['没说完的话']);
  });

  testWidgets('diary reader shows a rejected analysis reason with refresh',
      (tester) async {
    SharedPreferences.setMockInitialValues({'settings.developerMode': true});
    final date = DateTime(2026, 7, 3);
    const reason = '日记分析未能保存。AI 引用的片段在当前版本的日记原文中找不到。';
    const id = 'editor-ai-rejected-analysis';
    final entry = DiaryEntry(
      id: id,
      date: date,
      createdAt: date,
      updatedAt: date,
      content: '今天核对了旧相册。',
      location: '',
      weather: '',
      temperature: null,
    );
    await const DiaryRepository().saveEntry(entry);
    final anchor = ThreadEvidence.anchor(entry, entry.content,
        ThreadIncrement.newEvidence, '旧相册', date);
    final proposal = NarrativeProposal.create(
      scope: 'day:$id',
      hypothesis: '查看旧相册',
      claim: '重新核对旧照片的时间，可能让你能放心把记不清的地方留空。',
      question: '你当时是想给哪段记忆留一点余地？',
      threadIds: {ThreadObservation.idFor(NarrativeThreadType.event, '旧相册')},
      sources: [anchor],
    );
    await const EntrySummaryRepository().saveSummary(
      const EntrySummaryService().buildSummary(entry, []).copyWith(
        dayNarrative: proposal.claim,
        dayAnchor: anchor.quote,
        dayProposal: proposal,
      ),
    );
    await const InsightRepository().saveStatus(DiaryAnalysisStatus(
      entryId: id,
      state: DiaryAnalysisState.failed,
      updatedAt: date,
      message: reason,
    ));
    await tester
        .pumpWidget(const MaterialApp(home: DiaryEditPage(entryId: id)));
    await _settle(tester);
    expect(find.text(reason), findsOneWidget);
    expect(find.text(proposal.claim, findRichText: true), findsNothing);
    expect(find.text(proposal.question), findsNothing);
    final copy = tester.getCenter(find.byTooltip('复制日记分析'));
    final refresh = tester.getCenter(find.byTooltip('重新分析'));
    expect(find.byTooltip('回应这段解读'), findsNothing);
    expect(copy.dx, lessThan(refresh.dx));
    expect(copy.dy, refresh.dy);
    expect(refresh.dy, greaterThan(tester.getBottomLeft(find.text(reason)).dy));
  });

  testWidgets('diary reader refreshes AI status until insight is ready',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 540);
    tester.view.padding = const FakeViewPadding(bottom: 24);
    tester.view.viewPadding = const FakeViewPadding(bottom: 24);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final date = DateTime(2026, 7, 3);
    const entryId = 'editor-ai-polling-status';
    await const DiaryRepository().saveEntry(DiaryEntry(
      id: entryId,
      date: date,
      createdAt: date,
      content: '今天刷新以后等待分析完成。',
      location: '家',
      weather: '晴',
      temperature: '26',
      updatedAt: date,
    ));
    await const InsightRepository().saveStatus(DiaryAnalysisStatus(
      entryId: entryId,
      state: DiaryAnalysisState.analyzing,
      updatedAt: date,
      message: '分析中',
    ));

    await tester.pumpWidget(MaterialApp(
      onGenerateRoute: (_) => MaterialPageRoute(
        settings: const RouteSettings(arguments: entryId),
        builder: (_) => const DiaryEditPage(),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('正在分析这篇日记'), findsNothing);
    expect(find.text('分析中'), findsOneWidget);
    expect(find.textContaining('个阶段'), findsNothing);

    await const InsightRepository().saveInsight(DiaryInsight(
      entryId: entryId,
      entryDate: date,
      generatedAt: date,
      reflection: '刷新后生成的新洞察。',
      relatedMemories: [],
      emotion: '平静',
      keywords: [],
      people: [],
      stoneTitle: '',
      stoneDescription: '',
      memorySummary: '',
      memoryTags: [],
    ));
    await const InsightRepository().saveStatus(DiaryAnalysisStatus(
      entryId: entryId,
      state: DiaryAnalysisState.completed,
      updatedAt: date,
      message: '整理完成',
    ));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));

    expect(
      find.textContaining('刷新后生成的新洞察', findRichText: true),
      findsOneWidget,
    );
    expect(find.text('分析中'), findsNothing);

    final refresh = find.byTooltip('重新分析');
    await tester.ensureVisible(refresh);
    await tester.pumpAndSettle();
    final viewport =
        find.ancestor(of: refresh, matching: find.byType(ListView));
    final viewportRect = tester.getRect(viewport);
    final editButtonRect = tester.getRect(find.byType(FloatingActionButton));
    expect(viewportRect.bottom, lessThan(editButtonRect.top));
    expect(refresh.hitTestable(), findsOneWidget);
    expect(find.byTooltip('复制日记分析'), findsNothing);
    expect(find.text('有帮助'), findsNothing);
    expect(find.text('不准确'), findsNothing);
  });

  testWidgets('diary editor queues AI pipeline when leaving with saved content',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'diary.autoSave': true,
    });
    const queueRepository = AiAnalysisQueueRepository();

    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => FilledButton(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => const DiaryEditPage(),
          )),
          child: const Text('open editor'),
        ),
      ),
    ));
    await tester.tap(find.text('open editor'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.enterText(find.byType(TextField).first, '今天散步后状态恢复。');
    await tester.pump();

    expect((await queueRepository.listJobs()), isEmpty);

    await tester.tap(find.byTooltip('返回'));
    await tester.pump(const Duration(milliseconds: 100));
    final jobs = await queueRepository.listJobs();
    final entries = await _withBackgroundWork(
        tester, () => const DiaryRepository().listEntries());

    expect(entries.single.content, '今天散步后状态恢复。');
    expect(entries.single.firstSavedAt, isNotNull);
    expect(entries.single.location, '未选择地点');
    expect(jobs.single.entryId, entries.single.id);
    expect(jobs.single.canRun, isTrue);
    expect(jobs.single.state, isNot(AiAnalysisJobState.completed));
  });

  testWidgets('diary editor saves new yesterday entry when auto save is off',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'diary.autoSave': false,
    });
    const queueRepository = AiAnalysisQueueRepository();
    final yesterday = DateTime.now().subtract(const Duration(days: 1));
    final navigatorKey = GlobalKey<NavigatorState>();

    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigatorKey,
      home: Builder(
        builder: (context) => FilledButton(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => const DiaryEditPage(),
          )),
          child: const Text('open editor'),
        ),
      ),
    ));
    await tester.tap(find.text('open editor'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.enterText(find.byType(TextField).first, '昨天补写的一篇日记。');
    await tester.pump();

    await tester.tap(find.byIcon(Icons.calendar_today_outlined));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    navigatorKey.currentState!.pop(<DateTime?>[yesterday]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    await tester.tap(find.byTooltip('返回'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text('保存'),
    ));
    await tester.pump(const Duration(milliseconds: 300));

    final entries = await _withBackgroundWork(
        tester, () => const DiaryRepository().listEntries());
    final jobs = await queueRepository.listJobs();

    expect(entries, hasLength(1));
    expect(entries.single.content, '昨天补写的一篇日记。');
    expect(entries.single.dayKey, DiaryEntry.dateKey(yesterday));
    expect(jobs.single.entryId, entries.single.id);
  });

  testWidgets('diary editor does not requeue unchanged existing entry',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'diary.autoSave': true,
    });
    const queueRepository = AiAnalysisQueueRepository();
    final date = DateTime(2026, 7, 3);
    await const DiaryRepository().saveEntry(DiaryEntry(
      id: 'unchanged-existing-entry',
      date: date,
      createdAt: date,
      content: '这篇日记只是打开看看，没有修改。',
      location: '家',
      weather: '晴',
      temperature: '26',
      updatedAt: date,
    ));

    await tester.pumpWidget(MaterialApp(
      onGenerateRoute: (_) => MaterialPageRoute(
        settings: const RouteSettings(arguments: 'unchanged-existing-entry'),
        builder: (_) => const DiaryEditPage(),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pump();
    await tester.tap(find.byTooltip('返回'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(await queueRepository.listJobs(), isEmpty);
  });

  testWidgets('diary editor moves existing entry to trash and can undo',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime.now();
    await const DiaryRepository().saveEntry(DiaryEntry(
      id: 'delete-existing-entry',
      date: date,
      createdAt: date,
      content: '今天要删除的日记。',
      location: '家',
      weather: '晴',
      temperature: '26',
      updatedAt: date,
    ));

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => FilledButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
              settings: const RouteSettings(arguments: 'delete-existing-entry'),
              builder: (_) => const DiaryEditPage(),
            )),
            child: const Text('open existing'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open existing'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('今天要删除的日记'), findsOneWidget);
    await tester.tap(find.byTooltip('更多'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('删除'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(
        await _withBackgroundWork(
            tester, () => const DiaryRepository().listEntries()),
        isEmpty);
    final trash = await const DiaryRepository().listTrashEntries();
    expect(trash.single.entry.id, 'delete-existing-entry');
    expect(find.text('已删除日记'), findsOneWidget);

    await tester.tap(find.text('撤销'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    final restored = await _withBackgroundWork(
        tester, () => const DiaryRepository().listEntries());
    expect(restored.single.id, 'delete-existing-entry');
    expect(await const DiaryRepository().listTrashEntries(), isEmpty);
  });

  testWidgets('recycle bin restores entry without replacing the list',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    const repository = DiaryRepository();
    final date = DateTime(2026, 7, 8);
    await repository.saveEntry(DiaryEntry(
      id: 'recycle-restore-entry',
      date: date,
      createdAt: date,
      content: '这篇日记需要从回收站恢复。',
      location: '家',
      weather: '晴',
      temperature: '26',
      updatedAt: date,
    ));
    await repository.moveToTrash('recycle-restore-entry');

    await tester.pumpWidget(const MaterialApp(home: RecycleBinPage()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('这篇日记需要从回收站恢复'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '恢复'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('回收站是空的'), findsOneWidget);
    expect(
        (await _withBackgroundWork(tester, repository.listEntries)).single.id,
        'recycle-restore-entry');
    expect(await repository.listTrashEntries(), isEmpty);
  });

  testWidgets('relationships page filters and asks about a person',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime(2026, 7, 3);
    await const InsightRepository().saveInsight(DiaryInsight(
      entryId: 'relationship-mom',
      entryDate: date,
      generatedAt: date,
      reflection: '洞察',
      relatedMemories: const [],
      emotion: '',
      keywords: const [],
      people: const ['妈妈'],
      stoneTitle: '',
      stoneDescription: '',
      memorySummary: '',
      memoryTags: const [],
      relationshipUpdates: const [
        RelationshipUpdateCandidate(
          personName: '妈妈',
          relationship: 'family',
          summary: '晚饭后沟通更平和',
          emotion: '平和',
          pattern: '晚间沟通更顺畅',
          confidence: 0.64,
        ),
      ],
    ));
    await const InsightRepository().saveInsight(DiaryInsight(
      entryId: 'relationship-coworker',
      entryDate: date,
      generatedAt: date,
      reflection: '洞察',
      relatedMemories: const [],
      emotion: '',
      keywords: const [],
      people: const ['小林'],
      stoneTitle: '',
      stoneDescription: '',
      memorySummary: '',
      memoryTags: const [],
      relationshipUpdates: const [
        RelationshipUpdateCandidate(
          personName: '小林',
          relationship: '同事',
          summary: '讨论产品方案',
          confidence: 0.58,
        ),
      ],
    ));

    await tester.pumpWidget(
      const MaterialApp(home: RelationshipsPage()),
    );
    await _settle(tester);

    expect(find.text('妈妈'), findsOneWidget);
    expect(find.text('小林'), findsOneWidget);
    expect(find.text('最近互动'), findsWidgets);
    expect(find.text('候选记录'), findsNothing);

    await tester.enterText(find.byType(SearchBar), '妈妈');
    await _settle(tester);

    expect(find.text('找到 1 位相关人物'), findsOneWidget);
    expect(find.text('妈妈'), findsWidgets);
    expect(find.text('小林'), findsNothing);

    await tester.tap(find.text('询问这段关系'));
    await _settle(tester);

    expect(find.byType(RelationshipsPage), findsNothing);
    expect(find.byType(CompanionPage), findsOneWidget);
  });

  testWidgets('corrects relationship type', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime(2026, 7, 3);
    await const InsightRepository().saveInsight(DiaryInsight(
      entryId: 'relationship-correct',
      entryDate: date,
      generatedAt: date,
      reflection: '洞察',
      relatedMemories: const [],
      emotion: '',
      keywords: const [],
      people: const ['阿姨'],
      stoneTitle: '',
      stoneDescription: '',
      memorySummary: '',
      memoryTags: const [],
      relationshipUpdates: const [
        RelationshipUpdateCandidate(
          personName: '阿姨',
          relationship: '未知',
          summary: '聊了身体情况',
          confidence: 0.58,
        ),
      ],
    ));

    await tester.pumpWidget(
      const MaterialApp(home: RelationshipsPage()),
    );
    await _settle(tester);
    await tester.tap(find.byTooltip('关系操作').first);
    await _settle(tester);
    await tester.tap(find.text('修正关系'));
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, '关系类型'), '家人');
    await tester.tap(find.text('保存'));
    await _settle(tester);

    expect(find.text('家人'), findsOneWidget);
    expect(find.text('已确认'), findsOneWidget);
  });

  testWidgets('relationships page shows evidence sources in developer mode',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'settings.developerMode': true,
    });
    final date = DateTime(2026, 7, 3);
    await const InsightRepository().saveInsight(DiaryInsight(
      entryId: 'relationship-evidence',
      entryDate: date,
      generatedAt: date,
      reflection: '洞察',
      relatedMemories: const [],
      emotion: '',
      keywords: const [],
      people: const ['妈妈'],
      stoneTitle: '',
      stoneDescription: '',
      memorySummary: '',
      memoryTags: const [],
      relationshipUpdates: const [
        RelationshipUpdateCandidate(
          personName: '妈妈',
          relationship: 'family',
          summary: '晚饭后沟通更平和',
          confidence: 0.64,
        ),
      ],
    ));

    await tester.pumpWidget(
      const MaterialApp(home: RelationshipsPage()),
    );
    await _settle(tester);
    await tester.scrollUntilVisible(
      find.text('最近互动'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -80));
    await _settle(tester);
    await tester.tap(find.text('最近互动'));
    await _settle(tester);

    expect(find.text('证据来源'), findsOneWidget);
    expect(find.textContaining('current_entry:relationship-evidence'),
        findsOneWidget);
  });

  testWidgets(
      'date review opens sourced diaries without calling semantic search',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await _seedSearchEntry();
    await tester.pumpWidget(const MaterialApp(home: SearchPage()));
    await tester.enterText(find.byType(SearchBar), '散步');
    await tester.tap(find.byTooltip('按日期回看'));
    await _settle(tester);
    expect(find.text('代表日记'), findsOneWidget);
    final source = find.descendant(
        of: find.byType(AlertDialog), matching: find.byType(DiaryPreviewLink));
    expect(source, findsOneWidget);
    await tester.tap(source);
    await _settle(tester);
    expect(find.text('打开完整日记'), findsOneWidget);
  });

  testWidgets('search hides debug scores outside developer mode',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await _seedSearchEntry();

    await tester.pumpWidget(const MaterialApp(home: SearchPage()));
    await tester.enterText(find.byType(SearchBar), '妈妈 散步');
    await tester.tap(find.byIcon(Icons.arrow_forward));
    await _settle(tester);

    expect(find.textContaining('晚上散步'), findsWidgets);
    expect(find.textContaining('score'), findsNothing);
    expect(find.textContaining('entry_summary:search-entry'), findsNothing);
  });

  testWidgets('search shows profile relationship and stone sources',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime(2026, 7, 3);
    await const InsightRepository().saveInsight(DiaryInsight(
      entryId: 'search-context',
      entryDate: date,
      generatedAt: date,
      reflection: '洞察',
      relatedMemories: const [],
      emotion: '平和',
      keywords: const ['散步'],
      people: const ['妈妈'],
      stoneTitle: '',
      stoneDescription: '',
      memorySummary: '',
      memoryTags: const [],
      profileUpdateCandidates: const [
        ProfileUpdateCandidate(
          field: 'self_regulation',
          value: '散步可能帮助恢复状态',
          confidence: 0.64,
        ),
      ],
      relationshipUpdates: const [
        RelationshipUpdateCandidate(
          personName: '妈妈',
          relationship: 'family',
          summary: '晚饭后沟通更平和',
          confidence: 0.64,
        ),
      ],
    ));
    await const MemoryRepository().saveMemory(MemoryEntry(
      id: 'ai-user-profile',
      sourceEntryId: 'search-context',
      date: date,
      createdAt: date,
      summary: '用户画像：散步可能帮助恢复状态，和妈妈沟通时需要温和具体的建议。',
      keywords: const ['散步', '恢复', '妈妈'],
      emotion: '需要具体建议',
      people: const ['妈妈'],
      tags: const ['用户画像', 'AI综合画像'],
      evidenceEntryIds: const ['search-context'],
      importance: 0.9,
      confidence: 0.72,
    ));
    await const StoneTaskRepository().saveTask(StoneTask(
      id: 'stone:search',
      sourceEntryId: 'search-context',
      title: '晚饭后散步 10 分钟',
      description: '走一小圈即可。',
      createdAt: date,
      updatedAt: date,
      tags: const ['散步'],
    ));

    await tester.pumpWidget(const MaterialApp(home: SearchPage()));
    await tester.enterText(find.byType(SearchBar), '妈妈 散步');
    await tester.tap(find.byIcon(Icons.arrow_forward));
    await _settle(tester);

    expect(find.textContaining('用户画像：散步可能帮助恢复状态'), findsOneWidget);
    expect(find.textContaining('自我调节'), findsNothing);
    expect(find.text('self_regulation'), findsNothing);
    expect(find.text('妈妈'), findsOneWidget);
    expect(find.text('晚饭后散步 10 分钟'), findsOneWidget);

    await tester.tap(find.text('关系'));
    await _settle(tester);

    expect(find.text('妈妈'), findsOneWidget);
    expect(find.text('self_regulation'), findsNothing);
    expect(find.textContaining('散步可能帮助恢复状态'), findsNothing);
    expect(find.text('晚饭后散步 10 分钟'), findsNothing);
  });

  testWidgets('search places long term memory matches under memory filter',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime(2026, 7, 3);
    await const MemoryRepository().saveMemory(MemoryEntry(
      id: 'memory-search-widget',
      sourceEntryId: 'memory-search-source',
      date: date,
      createdAt: date,
      summary: '骑车以后压力下降，整个人更放松。',
      keywords: const ['骑车', '压力', '放松'],
      emotion: '放松',
      people: const [],
      tags: const ['运动恢复'],
      importance: 0.78,
      confidence: 0.74,
    ));

    await tester.pumpWidget(const MaterialApp(home: SearchPage()));
    await tester.enterText(find.byType(SearchBar), '骑车 压力');
    await tester.tap(find.byIcon(Icons.arrow_forward));
    await _settle(tester);

    expect(find.text('运动恢复'), findsOneWidget);
    expect(find.text('长期记忆'), findsOneWidget);

    await tester.tap(find.text('日记'));
    await _settle(tester);
    expect(find.text('运动恢复'), findsNothing);
    expect(find.text('暂时没有找到相关记录。'), findsOneWidget);

    await tester.tap(find.text('记忆'));
    await _settle(tester);
    expect(find.text('运动恢复'), findsOneWidget);
  });

  testWidgets('search shows archived memory status in normal mode',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime(2026, 7, 3);
    await const MemoryRepository().saveMemory(MemoryEntry(
      id: 'memory-archived-widget',
      sourceEntryId: 'memory-archived-source',
      date: date,
      createdAt: date,
      summary: '散步后焦虑下降，但这条记忆已归档。',
      keywords: const ['散步', '焦虑'],
      emotion: '放松',
      people: const [],
      tags: const ['运动恢复'],
      archived: true,
    ));

    await tester.pumpWidget(const MaterialApp(home: SearchPage()));
    await tester.enterText(find.byType(SearchBar), '散步 焦虑');
    await tester.tap(find.byIcon(Icons.arrow_forward));
    await _settle(tester);

    expect(find.text('运动恢复'), findsOneWidget);
    expect(find.text('已归档记忆'), findsOneWidget);
    expect(find.textContaining('score'), findsNothing);
  });

  testWidgets('search shows debug scores in developer mode', (tester) async {
    SharedPreferences.setMockInitialValues({
      'settings.developerMode': true,
    });
    await _seedSearchEntry();

    await tester.pumpWidget(const MaterialApp(home: SearchPage()));
    await tester.enterText(find.byType(SearchBar), '妈妈 散步');
    await tester.tap(find.byIcon(Icons.arrow_forward));
    await _settle(tester);

    expect(find.textContaining('晚上散步'), findsWidgets);
    expect(find.textContaining('score'), findsWidgets);
    expect(find.textContaining('entry_summary:search-entry'), findsWidgets);
    expect(find.textContaining('matched='), findsWidgets);
  });

  testWidgets('search developer mode copies debug context', (tester) async {
    SharedPreferences.setMockInitialValues({
      'settings.developerMode': true,
    });
    String? copiedText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText =
              (call.arguments as Map<Object?, Object?>?)?['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });
    await _seedSearchEntry();

    await tester.pumpWidget(const MaterialApp(home: SearchPage()));
    await tester.enterText(find.byType(SearchBar), '散步 焦虑');
    await tester.tap(find.byIcon(Icons.arrow_forward));
    await _settle(tester);
    expect(find.text('复制上下文'), findsOneWidget);
    await tester.tap(find.text('复制上下文'));
    await _settle(tester);
    expect(find.text('复制搜索调试上下文？'), findsOneWidget);
    expect(copiedText, isNull);
    await tester.tap(find.widgetWithText(FilledButton, '复制'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(copiedText, contains('## Summary'));
    expect(copiedText, contains('query=散步 焦虑'));
    expect(copiedText, contains('entry_summary:search-entry'));
    expect(copiedText, contains('evidence=current_entry:search-context'));
    expect(copiedText, contains('晚饭后散步 10 分钟'));
    expect(copiedText, contains('interaction=search-context'));
    expect(copiedText, contains('stone:search-debug'));
    expect(copiedText, contains('sourceEntry=search-context'));
    expect(copiedText, contains('checkIn=checkin:search-debug'));
    expect(copiedText, contains('## Retrieval Trace'));
  });

  testWidgets('AI debug page shows recent search and question retrieval traces',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    String? copiedText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText =
              (call.arguments as Map<Object?, Object?>?)?['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });
    await _seedSearchEntry();
    const builder = AiContextBuilder();
    await _withBackgroundWork(tester, () async {
      await builder.buildForSearch('散步 焦虑');
      await builder.buildForQuestion('为什么散步后焦虑会下降');
      await builder.buildForPeriodSummary(
        start: DateTime(2026, 7, 1),
        end: DateTime(2026, 7, 31, 23, 59, 59),
      );
      final entries = await const DiaryRepository().listEntriesForMonth(
        DateTime(2026, 7),
      );
      await const PeriodSummaryService().buildMonthSummary(
        DateTime(2026, 7),
        entries,
      );
    });
    await tester.pumpWidget(const MaterialApp(home: AiDebugPage()));
    await _settle(tester);

    expect(find.text('最近检索上下文'), findsOneWidget);
    expect(find.textContaining('搜索:'), findsOneWidget);
    expect(find.textContaining('问答:'), findsOneWidget);
    expect(find.textContaining('周期总结:'), findsOneWidget);
    expect(find.textContaining('entry_summary:search-entry'), findsWidgets);
    expect(find.textContaining('segment:'), findsWidgets);
    expect(find.textContaining('entry_summary:'), findsWidgets);
    expect(find.textContaining('budget'), findsWidgets);
    expect(find.textContaining('searchMatches:'), findsWidgets);
    expect(find.textContaining('avg='), findsWidgets);
    await tester.tap(find.widgetWithText(TextButton, '复制').first);
    await _settle(tester);
    expect(find.text('复制调试上下文？'), findsOneWidget);
    expect(copiedText, isNull);
    await tester.tap(find.widgetWithText(FilledButton, '复制'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(copiedText, contains('## Recent Retrieval Traces'));
    expect(copiedText, contains('### 搜索'));
    expect(copiedText, contains('### 问答'));
    expect(copiedText, contains('### 周期总结'));
    expect(copiedText, contains('entry_summary:search-entry'));
    expect(copiedText, contains('sources='));
    expect(copiedText, contains('budget=searchMatches:'));
    expect(copiedText, contains('signals='));
    expect(copiedText, contains('avg='));
    expect(copiedText, contains('max='));

    await tester.scrollUntilVisible(
      find.text('最近周期总结'),
      520,
      scrollable: find.byType(Scrollable).first,
    );
    await _settle(tester);
    expect(find.text('最近周期总结'), findsOneWidget);
    expect(find.textContaining('月度总结 2026-07'), findsOneWidget);
    expect(find.textContaining('context=periodSummary'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '复制总结'));
    await _settle(tester);
    expect(find.text('复制调试上下文？'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '复制'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(copiedText, contains('## Recent Period Summaries'));
    expect(copiedText, contains('### 月度总结 2026-07'));
    expect(copiedText, contains('context=periodSummary'));
    expect(copiedText, contains('source=entry_summary:search-entry'));

    await tester.scrollUntilVisible(
      find.text('最近检索上下文'),
      -520,
      scrollable: find.byType(Scrollable).first,
    );
    await _settle(tester);
    await tester.tap(find.widgetWithText(TextButton, '清除').first);
    await _settle(tester);

    expect(find.text('最近检索上下文'), findsNothing);
  });

  testWidgets('AI debug page copies companion prompt trace', (tester) async {
    SharedPreferences.setMockInitialValues({});
    String? copiedText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText =
              (call.arguments as Map<Object?, Object?>?)?['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });
    await const AiPromptTraceRepository().saveTrace(AiPromptTrace(
      id: 'companion:last',
      scenario: 'question',
      createdAt: DateTime(2026, 7, 3),
      contextSummary: 'question sources=3',
      systemPromptPreview: 'system preview',
      userPromptPreview: 'user preview',
      systemPromptLength: 13,
      userPromptLength: 11,
      rawResponsePreview: '{"answer":"preview"}',
      rawResponseLength: 16,
      systemPrompt: '完整 system prompt',
      userPrompt: '完整 user prompt',
      rawResponse: '{"answer":"raw"}',
    ));
    await const AiResearchSessionRepository().saveSession(AiResearchSession(
      id: 'companion:test',
      question: '我什么时候去的新加坡',
      startedAt: DateTime(2026, 7, 3, 20),
      updatedAt: DateTime(2026, 7, 3, 20, 1),
      state: AiResearchSessionState.completed,
      answerPreview: '第一次明确记录新加坡是在 2025 年。',
      steps: [
        CompanionResearchStep(
          title: '整理“新加坡”',
          status: '找到 16 条候选资料',
          detail: '候选资料较多，已压缩成 2 组摘要。',
          batchSummaries: [
            CompanionResearchBatchSummary(
              title: 'entry_summary / 新加坡',
              summary: '集中在 新加坡、旅行',
              candidateCount: 16,
              evidence: const [
                CompanionResearchEvidence(
                  title: '新加坡计划',
                  summary: '计划去新加坡。',
                  reason: '地点匹配：新加坡',
                  score: 10,
                  sourceType: 'entry_summary',
                  sourceId: 'singapore-entry',
                  entryId: 'singapore-entry',
                ),
              ],
              developerDetail: 'query=新加坡 kept=1/16',
            ),
          ],
        ),
      ],
    ));

    await tester.pumpWidget(const MaterialApp(home: AiDebugPage()));
    await _settle(tester);
    expect(find.text('最近陪伴问答'), findsOneWidget);
    expect(find.textContaining('research.state'), findsOneWidget);
    expect(find.textContaining('compressed=16'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '复制'));
    await _settle(tester);
    expect(find.text('复制调试上下文？'), findsOneWidget);
    expect(copiedText, isNull);
    await tester.tap(find.widgetWithText(FilledButton, '复制'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(copiedText, contains('## Companion Prompt Trace'));
    expect(copiedText, contains('context=question sources=3'));
    expect(copiedText, contains('SYSTEM:'));
    expect(copiedText, contains('完整 system prompt'));
    expect(copiedText, contains('USER:'));
    expect(copiedText, contains('完整 user prompt'));
    expect(copiedText, contains('RAW RESPONSE:'));
    expect(copiedText, contains('{"answer":"raw"}'));
    expect(copiedText, contains('## Research Session'));
    expect(copiedText, contains('question=我什么时候去的新加坡'));
    expect(copiedText, contains('compressedCandidates=16'));
    expect(copiedText, contains('batch=entry_summary / 新加坡 count=16'));

    await tester.tap(find.widgetWithText(TextButton, '清除'));
    await _settle(tester);

    expect(find.text('最近陪伴问答'), findsNothing);
    expect(await const AiResearchSessionRepository().getLastSession(), isNull);
  });

  testWidgets('AI debug page clears debug records without deleting artifacts',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    const promptRepository = AiPromptTraceRepository();
    const retrievalRepository = AiRetrievalTraceRepository();
    const feedbackRepository = AiFeedbackRepository();
    const summaryRepository = EntrySummaryRepository();
    final date = DateTime(2026, 7, 3);
    final entry = DiaryEntry(
      id: 'debug-clear-entry',
      date: date,
      createdAt: date,
      content: '今天散步后状态放松了一些。',
      location: '',
      weather: '',
      temperature: null,
      updatedAt: date,
    );
    await const DiaryRepository().saveEntry(entry);
    final segments = const EntrySummaryService().buildSegments(entry);
    await summaryRepository.saveSummary(
      const EntrySummaryService().buildSummary(entry, segments),
    );
    await promptRepository.saveTrace(AiPromptTrace(
      id: 'companion:last',
      scenario: 'question',
      createdAt: date,
      contextSummary: 'question sources=1 sourceFiltered=1',
      systemPromptPreview: 'system',
      userPromptPreview: 'user',
      systemPromptLength: 6,
      userPromptLength: 4,
    ));
    await retrievalRepository.saveTrace(AiRetrievalTrace(
      entryId: 'search:last',
      generatedAt: date,
      scenario: 'search',
      contextSummary: 'search sources=1',
      sourceCount: 1,
      items: const [],
    ));
    await feedbackRepository.saveFeedback(AiFeedback(
      entryId: entry.id,
      value: AiFeedbackValue.inaccurate,
      createdAt: date,
      note: '来源不对',
    ));

    await tester.pumpWidget(const MaterialApp(home: AiDebugPage()));
    await _settle(tester);
    expect(find.text('最近检索上下文'), findsOneWidget);
    expect(find.text('最近陪伴问答'), findsOneWidget);

    await tester.tap(find.byTooltip('清除调试记录'));
    await _settle(tester);
    expect(find.text('清除 AI 调试记录？'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '清除'));
    await _settle(tester);

    expect(await promptRepository.getTrace('companion:last'), isNull);
    expect(await retrievalRepository.getTrace('search:last'), isNull);
    expect(await feedbackRepository.getFeedback(entry.id), isNull);
    expect(await summaryRepository.getSummary(entry.id), isNotNull);
    expect(find.text('最近检索上下文'), findsNothing);
    expect(find.text('最近陪伴问答'), findsNothing);
  });

  testWidgets('AI debug page copies AI data inventory', (tester) async {
    SharedPreferences.setMockInitialValues({
      'ai.entrySummaries.entry-1': jsonEncode({
        'entryId': 'entry-1',
        'date': '2026-07-03T00:00:00.000',
        'entryUpdatedAt': '2026-07-03T00:00:00.000',
        'generatedAt': '2026-07-03T00:00:00.000',
        'title': '散步',
        'brief': '散步。',
        'keyPoints': <String>[],
        'topics': <String>[],
        'people': <String>[],
        'places': <String>[],
        'emotion': '',
        'importance': 0.4,
        'importantQuotes': <String>[],
        'generator': 'test',
        'qualityScore': 0.32,
        'qualityWarnings': <String>['摘要过短', '缺少关键点'],
      }),
      'ai.embeddings.summary:entry-1': '{}',
      'ai.promptTraces.companion:last': '{}',
      'ai.retrievalTraces.search:last': '{}',
      'ai.analysis.jobs.entry-1': '{}',
      'stone.tasks.stone:1': jsonEncode({
        'id': 'stone:1',
        'sourceEntryId': 'entry-1',
        'title': '晚饭后散步',
        'description': '走 10 分钟',
        'createdAt': '2026-07-03T00:00:00.000',
        'updatedAt': '2026-07-04T00:00:00.000',
        'status': 'completed',
        'tags': <String>['运动', '恢复'],
        'checkIns': [
          {
            'id': 'checkin:1',
            'createdAt': '2026-07-04T00:00:00.000',
            'note': '完成了',
            'sourceEntryId': 'entry-2',
          }
        ],
      }),
      'calendar.memories.anniversary': jsonEncode({
        'id': 'anniversary',
        'title': '农历家庭日',
        'month': 5,
        'day': 5,
        'createdAt': '2026-07-03T00:00:00.000',
        'updatedAt': '2026-07-03T00:00:00.000',
        'type': 'lunar',
        'note': '家里的重要日子',
        'enabled': false,
      }),
    });
    String? copiedText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText =
              (call.arguments as Map<Object?, Object?>?)?['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    await tester.pumpWidget(const MaterialApp(home: AiDebugPage()));
    await _settle(tester);

    await tester.scrollUntilVisible(
      find.text('AI 数据清单'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await _settle(tester);
    expect(find.text('AI 数据清单'), findsOneWidget);
    expect(find.text('日记摘要 1'), findsOneWidget);
    expect(find.text('向量索引 1'), findsOneWidget);
    expect(find.text('调试记录 2'), findsOneWidget);
    expect(find.text('纪念日 1'), findsOneWidget);
    expect(find.text('成长线索 1'), findsOneWidget);
    expect(find.text('日记摘要'), findsOneWidget);
    expect(find.text('summaryObjects=1'), findsOneWidget);
    expect(find.textContaining('averageQuality=0.32'), findsOneWidget);
    expect(find.textContaining('lowQuality=1'), findsOneWidget);
    expect(find.text('warningSummaries=1'), findsOneWidget);
    expect(find.text('向量索引'), findsOneWidget);
    expect(find.text('objects=1'), findsWidgets);
    expect(find.text('纪念日'), findsOneWidget);
    expect(find.textContaining('lunar=1'), findsOneWidget);
    expect(find.text('成长线索'), findsOneWidget);
    expect(find.textContaining('completed=1'), findsOneWidget);
    expect(find.textContaining('缺少 entry/type 索引'), findsOneWidget);
    expect(find.textContaining('高敏感类别'), findsOneWidget);
    expect(find.textContaining('需核对类别'), findsOneWidget);
    expect(find.textContaining('调试记录可能包含 prompt'), findsOneWidget);
    await tester.tap(find.widgetWithText(ChoiceChip, '需核对'));
    await _settle(tester);
    expect(find.text('日记摘要 1'), findsOneWidget);
    expect(find.text('向量索引 1'), findsOneWidget);
    expect(find.text('纪念日 1'), findsNothing);
    expect(find.text('成长线索 1'), findsNothing);
    expect(find.textContaining('缺少 entry/type 索引'), findsOneWidget);
    await tester
        .tap(find.byKey(const ValueKey('copy-filtered-ai-data-inventory')));
    await _settle(tester);
    expect(find.text('复制调试上下文？'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '复制'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(copiedText, contains('scope=需核对'));
    expect(copiedText, contains('### 日记摘要'));
    expect(copiedText, contains('### 向量索引'));
    expect(copiedText, isNot(contains('### 纪念日')));
    expect(copiedText, isNot(contains('### 成长线索')));
    expect(find.text('已复制需核对 AI 数据清单'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.tap(find.widgetWithText(ChoiceChip, '全部'));
    await _settle(tester);
    expect(find.text('纪念日 1'), findsOneWidget);
    expect(find.text('成长线索 1'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byTooltip('复制日记摘要清单'),
      160,
      scrollable: find.byType(Scrollable).first,
    );
    await _settle(tester);
    await tester.tap(find.byTooltip('复制日记摘要清单'));
    await _settle(tester);
    expect(find.text('复制调试上下文？'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '复制'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(copiedText, contains('### 日记摘要'));
    expect(copiedText, contains('summaryObjects=1'));
    expect(copiedText, isNot(contains('### 向量索引')));

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('copy-ai-data-inventory')),
      -160,
      scrollable: find.byType(Scrollable).first,
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('copy-ai-data-inventory')));
    await _settle(tester);
    expect(find.text('复制调试上下文？'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '复制'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(copiedText, contains('拾年 AI Data Inventory'));
    expect(copiedText, contains('policy=AI 衍生数据默认视为日记数据的一部分'));
    expect(copiedText, contains('### 日记摘要'));
    expect(copiedText, contains('summaryObjects=1'));
    expect(copiedText, contains('warningSummaries=1'));
    expect(copiedText, contains('warnings=摘要过短:1,缺少关键点:1'));
    expect(copiedText, contains('### 向量索引'));
    expect(copiedText, contains('details=objects=1'));
    expect(copiedText, contains('warning=存在缺少 entry/type 索引的向量对象'));
    expect(copiedText, contains('### 纪念日'));
    expect(copiedText, contains('lunar=1'));
    expect(copiedText, contains('disabled=1'));
    expect(copiedText, contains('topMonths=lunar-5:1'));
    expect(copiedText, contains('### 成长线索'));
    expect(copiedText, contains('completed=1'));
    expect(copiedText, contains('checkIns=1'));
    expect(copiedText, contains('topTags=恢复:1,运动:1'));
    expect(copiedText, contains('sensitivity=critical'));
    expect(copiedText, contains('backupPolicy=默认不建议云备份'));
  });

  testWidgets('AI debug page imports developer diary seed data',
      (tester) async {
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(const MaterialApp(home: AiDebugPage()));
    await _settle(tester);

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('import-dev-diary-seed-data')),
      500,
      scrollable: find.byType(Scrollable).first,
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('import-dev-diary-seed-data')));
    await _settle(tester);
    expect(find.text('导入开发者测试日记？'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '导入'));
    await _settle(tester);

    final entries = await _withBackgroundWork(
        tester, () => const DiaryRepository().listEntries());
    final jobs = await _withBackgroundWork(
        tester, () => const AiAnalysisQueueRepository().listJobs());

    expect(
      entries.where((entry) => entry.id.startsWith('dev-seed-')).length,
      greaterThanOrEqualTo(30),
    );
    expect(
      jobs.where((job) => job.id.startsWith('dev-seed-')).length,
      greaterThanOrEqualTo(30),
    );
    expect(find.textContaining('已导入测试日记'), findsOneWidget);
  });

  testWidgets('AI debug page moves existing diaries to trash before reimport',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    const diaryRepository = DiaryRepository();
    const queueRepository = AiAnalysisQueueRepository();
    final date = DateTime(2026, 7, 3);
    final first = DiaryEntry(
      id: 'clear-debug-entry-1',
      date: date,
      createdAt: date,
      updatedAt: date,
      content: '准备清空的第一篇日记。',
      location: '未选择地点',
      weather: '晴',
      temperature: '26',
    );
    final second = DiaryEntry(
      id: 'clear-debug-entry-2',
      date: date.add(const Duration(days: 1)),
      createdAt: date,
      updatedAt: date,
      content: '准备清空的第二篇日记。',
      location: '未选择地点',
      weather: '晴',
      temperature: '26',
    );
    await diaryRepository.saveEntry(first);
    await diaryRepository.saveEntry(second);
    await queueRepository.enqueueEntry(first);
    await queueRepository.enqueueEntry(second);

    await tester.pumpWidget(const MaterialApp(home: AiDebugPage()));
    await _settle(tester);

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('clear-existing-diary-entries')),
      500,
      scrollable: find.byType(Scrollable).first,
    );
    await _settle(tester);
    await tester
        .tap(find.byKey(const ValueKey('clear-existing-diary-entries')));
    await _settle(tester);
    expect(find.text('清空已有日记？'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '移入回收站'));
    await _settle(tester);

    expect(await _withBackgroundWork(tester, diaryRepository.listEntries),
        isEmpty);
    expect(await diaryRepository.listTrashEntries(), hasLength(2));
    expect(await queueRepository.getJob(first.id), isNull);
    expect(await queueRepository.getJob(second.id), isNull);
    expect(find.textContaining('已移入回收站：2 篇日记'), findsOneWidget);
  });

  testWidgets('AI debug page collapses long debug text by default',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final longPreview =
        List.filled(36, '这是一段很长的调试上下文，用于验证页面不会被无限撑开。').join('\n');
    await const AiPromptTraceRepository().saveTrace(AiPromptTrace(
      id: 'companion:last',
      scenario: 'companion',
      createdAt: DateTime(2026, 7, 3),
      contextSummary: 'long debug trace',
      systemPromptPreview: longPreview,
      userPromptPreview: longPreview,
      systemPromptLength: longPreview.length,
      userPromptLength: longPreview.length,
      rawResponsePreview: longPreview,
      rawResponseLength: longPreview.length,
    ));

    await tester.pumpWidget(const MaterialApp(home: AiDebugPage()));
    await _settle(tester);

    expect(find.text('展开完整内容'), findsWidgets);

    await tester.scrollUntilVisible(
      find.text('展开完整内容').first,
      160,
      scrollable: find.byType(Scrollable).first,
    );
    await _settle(tester);
    await tester.tap(find.text('展开完整内容').first);
    await _settle(tester);

    expect(find.text('收起'), findsOneWidget);
  });

  testWidgets('AI debug page repairs embedding indexes', (tester) async {
    SharedPreferences.setMockInitialValues({
      'ai.embeddings.summary:entry-1': jsonEncode({
        'id': 'summary:entry-1',
        'sourceType': 'summary',
        'sourceId': 'entry-1',
        'entryId': 'entry-1',
        'modelId': 'test',
        'modelVersion': '1',
        'dimensions': 2,
        'vector': [0.1, 0.2],
        'generatedAt': '2026-07-03T00:00:00.000',
        'textHash': 'hash',
      }),
    });

    await tester.pumpWidget(const MaterialApp(home: AiDebugPage()));
    await _settle(tester);
    await tester.scrollUntilVisible(
      find.text('AI 数据清单'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await _settle(tester);

    expect(find.textContaining('缺少 entry/type 索引'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('repair-embedding-indexes')));
    await _settle(tester);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('ai.embeddings.entryIndex.entry-1'),
        ['summary:entry-1']);
    expect(prefs.getStringList('ai.embeddings.typeIndex.summary'),
        ['summary:entry-1']);
    expect(find.textContaining('已修复向量索引'), findsOneWidget);
    expect(find.textContaining('缺少 entry/type 索引'), findsNothing);
    expect(find.text('向量索引 3'), findsOneWidget);
  });

  testWidgets('AI debug page rebuilds outdated embeddings from inventory',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    const diaryRepository = DiaryRepository();
    const embeddingRepository = AiEmbeddingRepository();
    final date = DateTime(2026, 7, 3, 20);
    final entry = DiaryEntry(
      id: 'debug-outdated-embedding',
      date: date,
      createdAt: date,
      content: '这篇日记的向量模型已经过期，需要从数据清单重建。',
      location: '未选择地点',
      weather: '晴',
      temperature: '26',
      updatedAt: date,
    );
    await diaryRepository.saveEntry(entry);
    await embeddingRepository.saveEmbedding(AiEmbedding(
      id: 'entry:${entry.id}',
      sourceType: AiEmbeddingSourceType.entry,
      sourceId: entry.id,
      entryId: entry.id,
      modelId: 'legacy-hashing-embedding',
      modelVersion: 'v0',
      dimensions: 64,
      vector: List<double>.filled(64, 0),
      generatedAt: DateTime(2026, 7, 1),
      textHash: 'legacy',
    ));

    await tester.pumpWidget(const MaterialApp(home: AiDebugPage()));
    await _settle(tester);
    await tester.scrollUntilVisible(
      find.text('AI 数据清单'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await _settle(tester);

    expect(find.textContaining('staleModel=1'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('rebuild-outdated-embeddings')));
    await _settle(tester);

    final embeddings = await embeddingRepository.listForEntry(entry.id);
    expect(embeddings.map((embedding) => embedding.modelId).toSet(),
        {EmbeddingService.modelId});
    expect(embeddings.map((embedding) => embedding.dimensions).toSet(),
        {EmbeddingService.dimensions});
    expect(find.textContaining('已重建旧向量：entries=1/1'), findsOneWidget);
    expect(find.textContaining('staleModel=1'), findsNothing);
  });

  testWidgets('AI debug queue overview separates recoverable job states',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    String? copiedText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText =
              (call.arguments as Map<Object?, Object?>?)?['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });
    const queueRepository = AiAnalysisQueueRepository();
    final date = DateTime(2026, 7, 3);
    await queueRepository.saveJob(AiAnalysisJob(
      id: 'debug-pending',
      entryId: 'debug-pending',
      pipelineVersion: 1,
      state: AiAnalysisJobState.pending,
      currentStage: AiAnalysisStage.queued,
      createdAt: date,
      updatedAt: date,
      batchId: 'batch-debug',
      batchLabel: '导入 2026 年日记',
    ));
    await queueRepository.saveJob(AiAnalysisJob(
      id: 'debug-incomplete',
      entryId: 'debug-incomplete',
      pipelineVersion: 1,
      state: AiAnalysisJobState.incomplete,
      currentStage: AiAnalysisStage.embedding,
      createdAt: date,
      updatedAt: date,
      batchId: 'batch-debug',
      batchLabel: '导入 2026 年日记',
      stageLogs: [
        AiAnalysisStageLog(
          stage: AiAnalysisStage.embedding,
          startedAt: date,
          message: '上次整理被系统中断',
          inputSummary: 'entry=debug-incomplete',
          outputSummary: 'summaryId=debug-incomplete',
          error: '超过 10 分钟未更新',
          retryCount: 1,
        ),
      ],
    ));
    await queueRepository.saveJob(AiAnalysisJob(
      id: 'debug-retryable-failed',
      entryId: 'debug-retryable-failed',
      pipelineVersion: 1,
      state: AiAnalysisJobState.failed,
      currentStage: AiAnalysisStage.retrieving,
      createdAt: date,
      updatedAt: date,
      retryCount: 2,
    ));
    await queueRepository.saveJob(AiAnalysisJob(
      id: 'debug-blocked-failed',
      entryId: 'debug-blocked-failed',
      pipelineVersion: 1,
      state: AiAnalysisJobState.failed,
      currentStage: AiAnalysisStage.generatingInsight,
      createdAt: date,
      updatedAt: date,
      retryCount: 3,
    ));

    await tester.pumpWidget(const MaterialApp(home: AiDebugPage()));
    await _settle(tester);

    expect(find.text('队列概览'), findsOneWidget);
    expect(find.text('待开始 1'), findsOneWidget);
    expect(find.text('待恢复 1'), findsOneWidget);
    expect(find.text('可重试失败 1'), findsOneWidget);
    expect(find.text('失败 1'), findsOneWidget);
    expect(find.text('paused: false'), findsOneWidget);
    expect(find.text('remainingStages: 14'), findsOneWidget);
    expect(find.text('estimatedRemaining: 约 2 分钟'), findsOneWidget);
    expect(find.text('estimateSamples: 0'), findsOneWidget);
    expect(find.text('avgStageDuration: 约 8 秒'), findsOneWidget);
    expect(find.text('批次进度'), findsOneWidget);
    expect(find.text('导入 2026 年日记'), findsOneWidget);
    expect(find.text('0/2'), findsOneWidget);
    expect(find.text('待处理 2｜运行中 0｜失败 0'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '复制队列'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '继续队列'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, '暂停队列'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, '复制队列'));
    await _settle(tester);
    expect(find.text('复制调试上下文？'), findsOneWidget);
    expect(copiedText, isNull);
    await tester.tap(find.widgetWithText(FilledButton, '复制'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('已复制队列审计'), findsOneWidget);
    expect(copiedText, contains('## AI Analysis Queue Audit'));
    expect(copiedText, contains('paused=false'));
    expect(copiedText, contains('states=pending:1,running:0,incomplete:1'));
    expect(copiedText, contains('## Batches'));
    expect(copiedText, contains('batch-debug 导入 2026 年日记'));
    expect(copiedText, contains('debug-incomplete'));
    expect(copiedText, contains('stageLogs=1'));
    expect(copiedText, contains('上次整理被系统中断'));
    expect(copiedText, contains('error=超过 10 分钟未更新'));
  });

  testWidgets('AI debug page shows inaccurate feedback and requeue trace',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    String? copiedText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText =
              (call.arguments as Map<Object?, Object?>?)?['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });
    final date = DateTime(2026, 7, 3);
    final entry = DiaryEntry(
      id: 'debug-feedback-entry',
      date: date,
      createdAt: date,
      content: '今天的洞察判断不太准确。',
      location: '未选择地点',
      weather: '晴',
      temperature: '26',
      updatedAt: date,
    );
    await const DiaryRepository().saveEntry(entry);
    await const InsightRepository().saveInsight(DiaryInsight(
      entryId: entry.id,
      entryDate: date,
      generatedAt: date,
      reflection: '旧洞察',
      relatedMemories: const [],
      emotion: '平静',
      keywords: const [],
      people: const [],
      stoneTitle: '',
      stoneDescription: '',
      memorySummary: '',
      memoryTags: const [],
    ));
    await const AiFeedbackService().submitInsightFeedback(
      entryId: entry.id,
      value: AiFeedbackValue.inaccurate,
      note: '把情绪判断错了',
    );

    await tester.pumpWidget(const MaterialApp(home: AiDebugPage()));
    await _settle(tester);
    await _expandFirstAiDebugJob(tester);

    expect(find.textContaining('用户标记分析不准确'), findsWidgets);
    expect(find.textContaining('value=inaccurate'), findsOneWidget);
    expect(find.textContaining('note=把情绪判断错了'), findsWidgets);

    await tester.scrollUntilVisible(
      find.widgetWithText(TextButton, '复制上下文').first,
      260,
      scrollable: find.byType(Scrollable).first,
    );
    await _settle(tester);
    await tester.tap(find.widgetWithText(TextButton, '复制上下文').first);
    await _settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, '复制'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(copiedText, contains('## AI Pipeline Job'));
    expect(copiedText, contains('用户标记分析不准确，重新生成今日分析'));
    expect(copiedText, contains('value=inaccurate'));
    expect(copiedText, contains('note=把情绪判断错了'));
  });

  testWidgets('AI debug page shows claim evidence and confidence',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    String? copiedText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText =
              (call.arguments as Map<Object?, Object?>?)?['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });
    final date = DateTime(2026, 7, 3);
    const entryId = 'debug-claim-evidence-entry';
    await const DiaryRepository().saveEntry(DiaryEntry(
      id: entryId,
      date: date,
      createdAt: date,
      content: '今天散步以后状态轻松了一些。',
      location: '未选择地点',
      weather: '晴',
      temperature: '26',
      updatedAt: date,
    ));
    await const InsightRepository().saveInsight(DiaryInsight(
      entryId: entryId,
      entryDate: date,
      generatedAt: date,
      reflection: '散步后状态轻松。',
      relatedMemories: [],
      emotion: '轻松',
      keywords: ['散步'],
      people: [],
      stoneTitle: '',
      stoneDescription: '',
      memorySummary: '',
      memoryTags: [],
      facts: [
        InsightClaim(
          text: '今天散步后状态更轻松。',
          evidence: [
            InsightEvidence(type: 'current_entry', id: '$entryId#s1'),
          ],
        ),
      ],
      hypotheses: [
        InsightClaim(
          text: '散步可能帮助恢复状态。',
          confidence: 0.62,
          evidence: [
            InsightEvidence(type: 'memory', id: 'memory-walk'),
          ],
        ),
      ],
      suggestions: [
        InsightClaim(text: '明天晚饭后散步 10 分钟。'),
      ],
    ));
    await const AiAnalysisQueueRepository().saveJob(AiAnalysisJob(
      id: entryId,
      entryId: entryId,
      pipelineVersion: 1,
      state: AiAnalysisJobState.completed,
      currentStage: AiAnalysisStage.completed,
      createdAt: date,
      updatedAt: date,
    ));

    await tester.pumpWidget(const MaterialApp(home: AiDebugPage()));
    await _settle(tester);
    await _expandFirstAiDebugJob(tester);

    expect(find.textContaining('evidence=current_entry:$entryId#s1'),
        findsOneWidget);
    expect(find.textContaining('confidence=0.62'), findsOneWidget);
    expect(find.textContaining('evidence=memory:memory-walk'), findsOneWidget);
    expect(find.textContaining('evidence=missing'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.widgetWithText(TextButton, '复制上下文').first,
      260,
      scrollable: find.byType(Scrollable).first,
    );
    await _settle(tester);
    await tester.tap(find.widgetWithText(TextButton, '复制上下文').first);
    await _settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, '复制'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(copiedText, contains('## Claims'));
    expect(copiedText, contains('evidence=current_entry:$entryId#s1'));
    expect(copiedText, contains('confidence=0.62'));
    expect(copiedText, contains('evidence=missing'));
  });

  testWidgets('AI debug page rebuilds embeddings from job actions',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    const diaryRepository = DiaryRepository();
    const summaryRepository = EntrySummaryRepository();
    const queueRepository = AiAnalysisQueueRepository();
    final date = DateTime(2026, 7, 3);
    final entry = DiaryEntry(
      id: 'debug-partial-rebuild-entry',
      date: date,
      createdAt: date,
      content: '今天散步以后，焦虑下降了一些。',
      location: '未选择地点',
      weather: '晴',
      temperature: '26',
      updatedAt: date,
    );
    await diaryRepository.saveEntry(entry);
    final segments = const EntrySummaryService().buildSegments(entry);
    await summaryRepository.saveSegments(entry.id, segments);
    await summaryRepository.saveSummary(
      const EntrySummaryService().buildSummary(entry, segments),
    );
    await queueRepository.enqueueEntry(entry);

    await tester.pumpWidget(const MaterialApp(home: AiDebugPage()));
    await _settle(tester);
    await _expandFirstAiDebugJob(tester);
    await tester.scrollUntilVisible(
      find.text('局部重建'),
      260,
      scrollable: find.byType(Scrollable).first,
    );
    await _settle(tester);
    await tester.tap(find.widgetWithText(TextButton, '局部重建'));
    await _settle(tester);

    expect(find.text('局部重建本篇资料'), findsOneWidget);
    expect(find.text('摘要和片段'), findsOneWidget);
    expect(find.text('多级向量'), findsOneWidget);
    expect(find.text('今日分析'), findsOneWidget);
    await tester.tap(find.text('多级向量'));
    await _settle(tester);

    final job = await queueRepository.getJob(entry.id);
    expect(find.text('已重建多级向量'), findsOneWidget);
    expect(job?.stageLogs.last.message, '开发者重建多级向量');
    expect(job?.embeddingIds, contains('entry:${entry.id}'));
  });

  testWidgets('corrects entry summary from AI debug page', (tester) async {
    SharedPreferences.setMockInitialValues({});
    String? copiedText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText =
              (call.arguments as Map<Object?, Object?>?)?['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });
    const diaryRepository = DiaryRepository();
    const summaryRepository = EntrySummaryRepository();
    const queueRepository = AiAnalysisQueueRepository();
    final date = DateTime(2026, 7, 3);
    final entry = DiaryEntry(
      id: 'debug-summary-entry',
      date: date,
      createdAt: date,
      content: '今天散步以后，焦虑下降了一些。',
      location: '未选择地点',
      weather: '晴',
      temperature: '26',
      updatedAt: date,
    );
    await diaryRepository.saveEntry(entry);
    final segments = const EntrySummaryService().buildSegments(entry);
    await summaryRepository.saveSummary(
      const EntrySummaryService().buildSummary(entry, segments),
    );
    await queueRepository.enqueueEntry(entry);

    await tester.pumpWidget(const MaterialApp(home: AiDebugPage()));
    await _settle(tester);
    await _expandFirstAiDebugJob(tester);
    await tester.scrollUntilVisible(
      find.text('修正摘要'),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await _settle(tester);
    await tester.tap(find.text('修正摘要'));
    await _settle(tester);
    await tester.enterText(
      find.widgetWithText(TextField, '更准确的日记摘要'),
      '晚上散步后，焦虑感有所下降。',
    );
    await tester.enterText(
      find.widgetWithText(TextField, '摘要标题'),
      '散步恢复',
    );
    await tester.enterText(
      find.widgetWithText(TextField, '情绪'),
      '放松',
    );
    await tester.enterText(
      find.widgetWithText(TextField, '重要度 0-1'),
      '0.91',
    );
    await tester.enterText(
      find.widgetWithText(TextField, '关键点（每行一条）'),
      '完成散步\n焦虑下降',
    );
    await tester.enterText(
      find.widgetWithText(TextField, '重要原文短句（每行一条）'),
      '走完以后轻松一点',
    );
    await tester.tap(find.text('保存'));
    await _settle(tester);

    final summary = await summaryRepository.getSummary(entry.id);
    final job = await queueRepository.getJob(entry.id);
    expect(summary?.brief, '晚上散步后，焦虑感有所下降。');
    expect(summary?.title, '散步恢复');
    expect(summary?.emotion, '放松');
    expect(summary?.importance, 0.91);
    expect(summary?.keyPoints, ['完成散步', '焦虑下降']);
    expect(summary?.importantQuotes, ['走完以后轻松一点']);
    expect(summary?.generator, 'user-corrected');
    expect(job?.stageLogs.map((log) => log.message), contains('用户修正摘要包'));

    await tester.pump(const Duration(seconds: 4));
    await _settle(tester);
    await tester.scrollUntilVisible(
      find.text('详情').first,
      260,
      scrollable: find.byType(Scrollable).first,
    );
    await _settle(tester);
    await tester.tap(find.text('详情').first);
    await _settle(tester);

    expect(find.textContaining('summary keyPoints'), findsOneWidget);
    expect(find.textContaining('summary quality:'), findsOneWidget);
    expect(find.textContaining('summary revisionHistory'), findsOneWidget);
    expect(find.textContaining('完成散步；焦虑下降'), findsOneWidget);
    expect(find.textContaining('summary quotes'), findsOneWidget);
    expect(find.textContaining('summary:debug-summary-entry'), findsWidgets);
    expect(find.textContaining('entry:debug-summary-entry'), findsWidgets);
    expect(find.textContaining('hash='), findsWidgets);
    await tester.tap(find.byIcon(Icons.close));
    await _settle(tester);

    await tester.tap(find.widgetWithText(TextButton, '复制上下文').first);
    await _settle(tester);
    expect(find.text('复制调试上下文？'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '复制'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(copiedText, contains('## AI Pipeline Job'));
    expect(copiedText, contains('entryId=debug-summary-entry'));
    expect(copiedText, contains('## Stage Logs'));
    expect(copiedText, contains('用户修正摘要包'));
    expect(copiedText, contains('## Context'));
    expect(copiedText, contains('summary:debug-summary-entry'));
    expect(copiedText, contains('entry:debug-summary-entry'));
  });
}

class _ControllableCompanionAnswerService extends CompanionAnswerService {
  _ControllableCompanionAnswerService(
      {this.interpretations = const [], this.proposals = const []});
  final List<String> interpretations;
  final List<NarrativeProposal> proposals;
  int requests = 0;

  final Completer<void> _completer = Completer<void>();

  void complete() {
    if (!_completer.isCompleted) _completer.complete();
  }

  @override
  Future<CompanionAnswer> answer(
    String question, {
    CompanionResearchProgress? onProgress,
  }) async {
    requests++;
    onProgress?.call(const CompanionResearchStep(
      title: '检索基础资料',
      status: '正在查找相关日记',
      detail: '睡眠；工作节奏',
    ));
    await _completer.future;
    return CompanionAnswer(
      answer: '你最近反复提到睡眠和工作节奏，可以先从今晚的休息开始。',
      followUp: '要不要继续看看这些担心最早从什么时候开始？',
      usedFallback: false,
      interpretations: interpretations,
      proposals: proposals,
      sources: const [
        CompanionAnswerSource(
          title: '7月3日日记',
          reason: '提到睡眠和工作节奏',
          score: 8,
          sourceType: 'entry',
          sourceId: 'companion-diary-source',
          diaryDate: '2026-07-03',
          originalExcerpt: '那天我把工作时段和休息分开。\n```',
        ),
      ],
      researchSteps: const [
        CompanionResearchStep(
          title: '检索基础资料',
          status: '完成',
          detail: '睡眠；工作节奏',
        ),
      ],
    );
  }
}

class _FailingCompanionAnswerService extends CompanionAnswerService {
  const _FailingCompanionAnswerService();

  @override
  Future<CompanionAnswer> answer(
    String question, {
    CompanionResearchProgress? onProgress,
  }) async {
    onProgress?.call(const CompanionResearchStep(
      title: '检索基础资料',
      status: '正在查找相关日记',
      detail: '睡眠',
    ));
    throw StateError('测试失败');
  }
}

Future<void> _expandFirstAiDebugJob(WidgetTester tester) async {
  final expandButton = find.widgetWithText(TextButton, '展开调试资料');
  await tester.scrollUntilVisible(
    expandButton,
    260,
    scrollable: find.byType(Scrollable).first,
  );
  await _settle(tester);
  await tester.tap(expandButton.first);
  await _settle(tester);
}

Future<void> _seedSearchEntry() async {
  const diaryRepository = DiaryRepository();
  const summaryRepository = EntrySummaryRepository();
  final date = DateTime(2026, 7, 3);
  final entry = DiaryEntry(
    id: 'search-entry',
    date: date,
    createdAt: date,
    content: '晚上散步以后，焦虑下降了一些。',
    location: '未选择地点',
    weather: '晴',
    temperature: '26',
    updatedAt: date,
  );
  await diaryRepository.saveEntry(entry);
  final segments = const EntrySummaryService().buildSegments(entry);
  await summaryRepository.saveSegments(entry.id, segments);
  await summaryRepository.saveSummary(
    const EntrySummaryService().buildSummary(entry, segments),
  );
  await const InsightRepository().saveInsight(DiaryInsight(
    entryId: 'search-context',
    entryDate: date,
    generatedAt: date,
    reflection: '搜索调试上下文',
    relatedMemories: const [],
    emotion: '放松',
    keywords: const ['散步', '焦虑'],
    people: const ['妈妈'],
    stoneTitle: '',
    stoneDescription: '',
    memorySummary: '',
    memoryTags: const [],
    profileUpdateCandidates: const [
      ProfileUpdateCandidate(
        field: 'self_regulation',
        value: '散步可能帮助恢复状态',
        confidence: 0.64,
        evidence: [
          InsightEvidence(
            type: 'current_entry',
            id: 'search-context',
            summary: '晚饭后散步后状态恢复',
          ),
        ],
      ),
    ],
    relationshipUpdates: const [
      RelationshipUpdateCandidate(
        personName: '妈妈',
        relationship: 'family',
        summary: '晚饭后沟通更平和',
        confidence: 0.64,
        evidence: [
          InsightEvidence(
            type: 'current_entry',
            id: 'search-context',
            summary: '和妈妈晚饭后沟通更平和',
          ),
        ],
      ),
    ],
  ));
  await const StoneTaskRepository().saveTask(StoneTask(
    id: 'stone:search-debug',
    sourceEntryId: 'search-context',
    title: '晚饭后散步 10 分钟',
    description: '走一小圈即可。',
    createdAt: date,
    updatedAt: date,
    tags: const ['散步'],
    checkIns: [
      StoneTaskCheckIn(
        id: 'checkin:search-debug',
        createdAt: date,
        note: '完成了一次散步',
        sourceEntryId: 'search-context',
      ),
    ],
  ));
}

PeriodSummary _widgetPeriodSummary({
  required String id,
  required PeriodSummaryType type,
  required DateTime start,
  List<String> coveredEntryIds = const [],
}) {
  final end = type == PeriodSummaryType.month
      ? DateTime(start.year, start.month + 1, 0, 23, 59, 59)
      : DateTime(start.year, 12, 31, 23, 59, 59);
  return PeriodSummary(
    id: id,
    type: type,
    startDate: start,
    endDate: end,
    generatedAt: end,
    entryCount: coveredEntryIds.length,
    brief: '已有周期总结',
    themes: const ['记录'],
    emotions: const [],
    representativeEntryIds: const [],
    generator: type == PeriodSummaryType.month
        ? 'ai-month-summary-v1'
        : 'ai-year-summary-v1',
    coveredEntryIds: coveredEntryIds,
  );
}

class _FakeAppLockSecureStore implements AppLockSecureStore {
  final values = <String, String>{};

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

class _SlowAppLockSecureStore extends _FakeAppLockSecureStore {
  Completer<void>? writeGate;

  @override
  Future<void> write(String key, String value) async {
    final gate = writeGate;
    if (gate != null && !gate.isCompleted) {
      await gate.future;
    }
    await super.write(key, value);
  }
}

class _SlowReviewDiaryStorage extends TestDiaryStorage {
  Future<void>? dateReadGate;

  @override
  Future<Map<String, String>> dates(String start, String end) async {
    await dateReadGate;
    return super.dates(start, end);
  }
}

class _FakeAppLockAuthenticator implements AppLockAuthenticator {
  const _FakeAppLockAuthenticator();

  @override
  Future<bool> authenticate({required String reason}) async => true;

  @override
  Future<List<String>> availableBiometrics() async => const ['指纹'];

  @override
  Future<bool> isSystemAuthAvailable() async => true;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
  }
  await tester.pumpAndSettle();
}

Future<T> _withBackgroundWork<T>(
    WidgetTester tester, Future<T> Function() operation) async {
  var done = false;
  T? value;
  Object? error;
  StackTrace? stack;
  unawaited(operation().then((result) {
    value = result;
    done = true;
  }, onError: (Object e, StackTrace st) {
    error = e;
    stack = st;
    done = true;
  }));
  for (var i = 0; i < 500 && !done; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  if (!done) throw StateError('Background operation did not complete');
  if (error != null) Error.throwWithStackTrace(error!, stack!);
  return value as T;
}
