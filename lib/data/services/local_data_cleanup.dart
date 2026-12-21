import 'dart:convert';

import 'package:trace_stone/data/repositories/sync_preferences.dart';

import '../models/ai_embedding.dart';
import '../models/diary_entry.dart';
import '../models/diary_version.dart';
import '../repositories/ai_analysis_queue_bus.dart';
import '../repositories/ai_embedding_repository.dart';
import '../repositories/ai_analysis_queue_repository.dart';
import '../repositories/ai_prompt_trace_repository.dart';
import '../repositories/ai_research_session_repository.dart';
import '../repositories/ai_retrieval_trace_repository.dart';
import '../repositories/diary_change_bus.dart';
import '../repositories/diary_repository.dart';
import '../repositories/memory_repository.dart';
import '../repositories/period_summary_repository.dart';
import 'ai_analysis_queue_runner.dart';
import 'ai_user_profile_service.dart';

enum LocalDataKind {
  diaries('所有日记（含草稿及附件）'),
  trash('日记回收站'),
  versions('版本记录'),
  daily('每日总结和分析'),
  embeddings('日记向量'),
  monthly('每月总结'),
  yearly('年度总结'),
  profile('用户画像'),
  companion('树洞记录'),
  diagnostics('AI 调试记录'),
  settings('程序设置'),
  accountCache('账号资料缓存');

  const LocalDataKind(this.label);

  final String label;
}

const _diaryVectorTypes = [
  AiEmbeddingSourceType.entry,
  AiEmbeddingSourceType.summary,
  AiEmbeddingSourceType.segment,
];

const _settingsKeys = {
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

bool _isSetting(String key) =>
    _settingsKeys.contains(key) ||
    const ['theme.', 'settings.', 'review.', 'diary.aiFix.']
        .any(key.startsWith);

bool _isAccountCache(String key) => key.startsWith('account.profile.');

Future<Map<LocalDataKind, String>> loadLocalDataCounts() async {
  final prefs = await SharedPreferences.getInstance();
  final keys = prefs.getKeys();
  int count(String prefix, {Set<String> exclude = const {}}) => keys
      .where((key) => key.startsWith(prefix) && !exclude.contains(key))
      .length;
  final diaryCounts = await const DiaryRepository().recordCounts();
  final summaries = await const PeriodSummaryRepository().listSummaries();
  int countPeriods(String prefix) => summaries
      .map((summary) => summary.id)
      .where((id) => id.startsWith(prefix))
      .toSet()
      .length;
  final vectors = await Future.wait(
    _diaryVectorTypes.map(const AiEmbeddingRepository().listByType),
  );
  final profile = (await const MemoryRepository().listMemories())
      .any((memory) => memory.id == AiUserProfileService.profileMemoryId);
  final dailyIds = <String>{
    for (final key in keys)
      if (key.startsWith('ai.entrySummaries.'))
        key.substring('ai.entrySummaries.'.length)
      else if (key.startsWith('diary.insights.status.'))
        key.substring('diary.insights.status.'.length)
      else if (key.startsWith('diary.insights.') &&
          key != 'diary.insights.index' &&
          key != 'diary.insights.latest')
        key.substring('diary.insights.'.length),
  };
  return {
    LocalDataKind.diaries: '${diaryCounts['diaries']} 篇',
    LocalDataKind.trash: '${diaryCounts['trash']} 篇',
    LocalDataKind.versions:
        '${await const DiaryRepository().countVersions()} 篇',
    LocalDataKind.daily: '${dailyIds.length} 篇日记',
    LocalDataKind.embeddings:
        '${vectors.fold<int>(0, (sum, items) => sum + items.length)} 条',
    LocalDataKind.monthly: '${countPeriods('month:')} 份',
    LocalDataKind.yearly: '${countPeriods('year:')} 份',
    LocalDataKind.profile: '${profile ? 1 : 0} 份',
    LocalDataKind.companion: '${count('ai.researchSessions.', exclude: {
          'ai.researchSessions.index',
          'ai.researchSessions.last'
        })} 条',
    LocalDataKind.diagnostics:
        '${count('ai.promptTraces.') + count('ai.retrievalTraces.')} 条',
    LocalDataKind.settings: '${keys.where(_isSetting).length} 项',
    LocalDataKind.accountCache: '${keys.where(_isAccountCache).length} 份',
  };
}

Future<List<String>> loadLocalDataPreview(LocalDataKind kind) async {
  final prefs = await SharedPreferences.getInstance();
  final keys = prefs.getKeys().toList()..sort();
  const diaries = DiaryRepository();
  if (kind == LocalDataKind.settings) {
    return keys.where(_isSetting).take(100).toList();
  }
  if (kind == LocalDataKind.accountCache) {
    return [
      for (final key in keys.where(_isAccountCache).take(100))
        '账号 ${key.split('.').last} 的资料缓存',
    ];
  }
  if (kind == LocalDataKind.trash) {
    return (await diaries.listTrashEntries())
        .take(100)
        .map((item) => _diaryPreview(item.entry))
        .toList();
  }
  if (kind == LocalDataKind.embeddings) {
    const repository = AiEmbeddingRepository();
    final items = <String>[];
    for (final type in _diaryVectorTypes) {
      final label = switch (type) {
        AiEmbeddingSourceType.entry => '正文',
        AiEmbeddingSourceType.summary => '摘要',
        _ => '分段',
      };
      for (final vector in await repository.listByType(type)) {
        items.add('$label · ${vector.sourceId}');
        if (items.length == 100) return items;
      }
    }
    return items;
  }
  if (kind == LocalDataKind.monthly || kind == LocalDataKind.yearly) {
    final prefix = kind == LocalDataKind.monthly ? 'month:' : 'year:';
    final summaries = await const PeriodSummaryRepository().listSummaries();
    return summaries
        .map((summary) => summary.id)
        .where((id) => id.startsWith(prefix))
        .toSet()
        .take(100)
        .map((id) => id.substring(prefix.length))
        .toList();
  }
  if (kind == LocalDataKind.profile) {
    final memories = await const MemoryRepository().listMemories();
    return memories
            .any((item) => item.id == AiUserProfileService.profileMemoryId)
        ? ['用户画像']
        : [];
  }
  if (kind == LocalDataKind.diaries) {
    final items = <String, DiaryEntry>{};
    final trashIds =
        (await diaries.listTrashEntries()).map((item) => item.entry.id).toSet();
    await for (final page in diaries.scanEntries()) {
      for (final entry in page) {
        items[entry.id] = entry;
        if (items.length >= 100)
          return items.values.map(_diaryPreview).toList();
      }
    }
    for (final draft in await diaries.listRecoverySnapshots()) {
      if (!trashIds.contains(draft.id))
        items.putIfAbsent(draft.id, () => draft);
      if (items.length >= 100) break;
    }
    return items.values.map(_diaryPreview).toList();
  }
  final prefixes = switch (kind) {
    LocalDataKind.daily => [
        'diary.insights.status.',
        'diary.insights.',
        'ai.entrySummaries.'
      ],
    LocalDataKind.companion => ['ai.researchSessions.'],
    LocalDataKind.diagnostics => ['ai.promptTraces.', 'ai.retrievalTraces.'],
    _ => <String>[],
  };
  final items = <String, String>{};
  for (final key in keys) {
    for (final prefix in prefixes) {
      if (!key.startsWith(prefix)) continue;
      final id = key.substring(prefix.length);
      if (const {'index', 'last', 'latest'}.contains(id)) break;
      if (items.containsKey(id)) break;
      final diary = kind == LocalDataKind.diaries || kind == LocalDataKind.daily
          ? await diaries.getEntryById(id)
          : null;
      items[id] = diary != null
          ? _diaryPreview(diary)
          : _recordPreview(prefs.get(key), id);
      break;
    }
    if (items.length == 100) break;
  }
  return items.values.toList();
}

String _diaryPreview(DiaryEntry entry) =>
    '${entry.date.toIso8601String().split('T').first} · ${entry.title ?? entry.bodyPreview}';

String _recordPreview(Object? raw, String id) {
  if (raw is String) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        for (final key in ['title', 'date', 'updatedAt', 'createdAt']) {
          final label = decoded[key];
          if (label is String && label.trim().isNotEmpty) return '$label · $id';
        }
      }
    } on FormatException {
      return id;
    }
  }
  return id;
}

Future<int> clearLocalData(Set<LocalDataKind> selected,
    {DiaryVersionCleanup versionCleanup = DiaryVersionCleanup.all,
    bool enqueueRebuild = true}) async {
  const queue = AiAnalysisQueueRepository();
  final paused = await queue.isPaused();
  var keepPaused = paused;
  var queued = 0;
  await queue.setPaused(true);
  try {
    await AiAnalysisQueueRunner.waitUntilIdle();
    final prefs = await SharedPreferences.getInstance();
    if (selected.contains(LocalDataKind.diaries)) {
      await const DiaryRepository().clearAllDiaries(includeTrash: false);
    }
    if (selected.contains(LocalDataKind.trash)) {
      await const DiaryRepository().clearTrash();
    }
    if (selected.contains(LocalDataKind.versions)) {
      await const DiaryRepository().clearVersions(versionCleanup);
    }
    if (selected.contains(LocalDataKind.embeddings)) {
      const repository = AiEmbeddingRepository();
      for (final type in _diaryVectorTypes) {
        for (final vector in await repository.listByType(type)) {
          await repository.deleteBySource(
            sourceType: type,
            sourceId: vector.sourceId,
          );
        }
      }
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
      if (selected.contains(LocalDataKind.companion)) 'companion.history',
      if (selected.contains(LocalDataKind.daily)) ...[
        'diary.insights.',
        'ai.entrySummaries.',
        'ai.entrySummaryRevisions.',
        'ai.entrySegments.',
      ],
      if (selected.contains(LocalDataKind.monthly)) ...[
        'ai.periodSummaries.month:',
        'ai.periodSummaryStatuses.month:',
      ],
      if (selected.contains(LocalDataKind.yearly)) ...[
        'ai.periodSummaries.year:',
        'ai.periodSummaryStatuses.year:',
      ],
    ];
    for (final key in prefs.getKeys()) {
      if (prefixes.any(key.startsWith) ||
          (selected.contains(LocalDataKind.settings) && _isSetting(key)) ||
          (selected.contains(LocalDataKind.accountCache) &&
              _isAccountCache(key))) {
        if (!await prefs.remove(key)) throw StateError('本地存储删除失败');
      }
    }
    for (final job in await queue.listJobs()) {
      // Ignoring a diary is a user preference, not a generated result.
      if (!enqueueRebuild && !selected.contains(LocalDataKind.diaries) &&
          job.state.name == 'ignored') continue;
      final remove = switch (job.type.name) {
        'diary' => selected.contains(LocalDataKind.diaries) ||
            selected.contains(LocalDataKind.daily),
        'embeddingRebuild' => selected.contains(LocalDataKind.diaries) ||
            selected.contains(LocalDataKind.embeddings),
        'monthSummary' => selected.contains(LocalDataKind.diaries) ||
            selected.contains(LocalDataKind.monthly),
        'yearSummary' => selected.contains(LocalDataKind.diaries) ||
            selected.contains(LocalDataKind.yearly),
        'userProfile' => selected.contains(LocalDataKind.profile),
        _ => false,
      };
      if (remove) await queue.deleteJob(job.id);
    }
    if (enqueueRebuild && !selected.contains(LocalDataKind.diaries)) {
      const runner = AiAnalysisQueueRunner();
      if (selected.contains(LocalDataKind.daily)) {
        keepPaused = true;
        queued = await runner.enqueueAllDailyAnalysis();
      } else if (selected.contains(LocalDataKind.embeddings)) {
        keepPaused = true;
        queued = await runner.enqueueAllEmbeddingRebuild(limit: null);
      }
    }
  } finally {
    await queue.setPaused(keepPaused);
    DiaryChangeBus.bump();
    AiAnalysisQueueBus.bump();
  }
  return queued;
}
