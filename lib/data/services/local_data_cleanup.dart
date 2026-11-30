import 'package:shared_preferences/shared_preferences.dart';

import '../repositories/ai_analysis_queue_bus.dart';
import '../repositories/ai_analysis_queue_repository.dart';
import '../repositories/ai_prompt_trace_repository.dart';
import '../repositories/ai_research_session_repository.dart';
import '../repositories/ai_retrieval_trace_repository.dart';
import '../repositories/diary_change_bus.dart';
import '../repositories/diary_repository.dart';
import '../repositories/memory_repository.dart';
import 'ai_analysis_queue_runner.dart';
import 'ai_user_profile_service.dart';

enum LocalDataKind {
  diaries('所有日记（含回收站、草稿及附件）'),
  daily('每日总结和分析'),
  monthly('每月总结'),
  yearly('年度总结'),
  profile('用户画像'),
  companion('树洞研究记录'),
  diagnostics('AI 调试记录'),
  settings('程序设置（主题、编辑偏好和自定义 AI 配置）');

  const LocalDataKind(this.label);

  final String label;
}

Future<void> clearLocalData(Set<LocalDataKind> selected) async {
  const queue = AiAnalysisQueueRepository();
  final paused = await queue.isPaused();
  await queue.setPaused(true);
  try {
    await AiAnalysisQueueRunner.waitUntilIdle();
    final prefs = await SharedPreferences.getInstance();
    if (selected.contains(LocalDataKind.diaries)) {
      await const DiaryRepository().clearAllDiaries();
    }
    if (selected.contains(LocalDataKind.profile)) {
      await const MemoryRepository()
          .deleteMemory(AiUserProfileService.profileMemoryId);
    }
    if (selected.contains(LocalDataKind.companion)) {
      await const AiResearchSessionRepository().deleteAllSessions();
    }
    if (selected.contains(LocalDataKind.diagnostics)) {
      await const AiPromptTraceRepository().deleteAllTraces();
      await const AiRetrievalTraceRepository().deleteAllTraces();
    }

    final prefixes = <String>[
      if (selected.contains(LocalDataKind.daily)) ...[
        'diary.insights.',
        'ai.entrySummaries.',
        'ai.entrySummaryRevisions.',
        'ai.entrySegments.',
        'ai.embeddings.',
      ],
      if (selected.contains(LocalDataKind.monthly)) ...[
        'ai.periodSummaries.month:',
        'ai.periodSummaryStatuses.month:',
      ],
      if (selected.contains(LocalDataKind.yearly)) ...[
        'ai.periodSummaries.year:',
        'ai.periodSummaryStatuses.year:',
      ],
      if (selected.contains(LocalDataKind.settings)) ...[
        'theme.',
        'settings.',
        'review.',
        'diary.aiFix.',
      ],
    ];
    const settings = {
      'diary.headingLevel',
      'diary.listStyle',
      'diary.autoSave',
      'diary.recentLocations',
      'ai.useOfficial',
      'ai.platform',
      'ai.baseUrl',
      'ai.apiKey',
      'ai.model',
      'ai.embeddingUseChatConfig',
      'ai.embeddingPlatform',
      'ai.embeddingBaseUrl',
      'ai.embeddingApiKey',
      'ai.embeddingModel',
      'ai.embeddingRemoteAvailable',
      'ai.customPrivacyAccepted',
    };
    for (final key in prefs.getKeys()) {
      if (prefixes.any(key.startsWith) ||
          (selected.contains(LocalDataKind.settings) &&
              settings.contains(key))) {
        if (!await prefs.remove(key)) throw StateError('本地存储删除失败');
      }
    }
    for (final job in await queue.listJobs()) {
      final remove = switch (job.type.name) {
        'diary' ||
        'embeddingRebuild' =>
          selected.contains(LocalDataKind.diaries) ||
              selected.contains(LocalDataKind.daily),
        'monthSummary' => selected.contains(LocalDataKind.monthly),
        'yearSummary' => selected.contains(LocalDataKind.yearly),
        'userProfile' => selected.contains(LocalDataKind.profile),
        _ => false,
      };
      if (remove) await queue.deleteJob(job.id);
    }
  } finally {
    await queue.setPaused(paused);
    DiaryChangeBus.bump();
    AiAnalysisQueueBus.bump();
  }
}
