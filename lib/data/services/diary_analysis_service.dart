import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models/diary_analysis_status.dart';
import '../models/diary_entry.dart';
import '../models/diary_insight.dart';
import '../models/diary_segment.dart';
import '../models/ai_feedback.dart';
import '../models/memory_entry.dart';
import '../models/ai_context_package.dart';
import '../models/ai_profile.dart';
import '../models/memory_retrieval_result.dart';
import '../models/ai_prompt_trace.dart';
import '../models/stone_task.dart';
import '../models/narrative_proposal.dart';
import '../models/narrative_thread.dart';
import '../repositories/ai_prompt_trace_repository.dart';
import '../repositories/ai_feedback_repository.dart';
import '../repositories/insight_repository.dart';
import '../repositories/entry_summary_repository.dart';
import '../repositories/diary_repository.dart';
import '../repositories/memory_repository.dart';
import '../utils/ai_source_formatter.dart';
import 'ai_client_service.dart';
import 'ai_queue_storage.dart';
import 'ai_context_builder.dart';
import 'narrative_evidence_service.dart';
import 'narrative_schema.dart';

typedef _DayNarrative = ({
  String title,
  String narrative,
  String quote,
  String anchor,
  NarrativeProposal proposal,
});

class DiaryAnalysisService {
  const DiaryAnalysisService({
    AiClientService? client,
    AiPromptTraceRepository? promptTraceRepository,
    AiFeedbackRepository? feedbackRepository,
    AiContextBuilder? contextBuilder,
    MemoryRepository? memoryRepository,
    InsightRepository? insightRepository,
  })  : _client = client ?? const AiClientService(),
        _promptTraceRepository =
            promptTraceRepository ?? const AiPromptTraceRepository(),
        _feedbackRepository =
            feedbackRepository ?? const AiFeedbackRepository(),
        _contextBuilder = contextBuilder ?? const AiContextBuilder(),
        _memoryRepository = memoryRepository ?? const MemoryRepository(),
        _insightRepository = insightRepository ?? const InsightRepository();

  final AiClientService _client;
  final AiPromptTraceRepository _promptTraceRepository;
  final AiFeedbackRepository _feedbackRepository;
  final AiContextBuilder _contextBuilder;
  final MemoryRepository _memoryRepository;
  final InsightRepository _insightRepository;

  Future<DiaryInsight> analyzeEntry(DiaryEntry entry,
      {int? retryGeneration,
      bool Function()? isCancelled,
      void Function(String)? onProgress,
      Future<bool> Function()? canPublish}) async {
    await _insightRepository.saveStatus(DiaryAnalysisStatus(
      entryId: entry.id,
      state: DiaryAnalysisState.analyzing,
      updatedAt: DateTime.now(),
    ));
    final context = await AiQueueStorage.run(() {
      _checkCancelled(isCancelled);
      return _contextBuilder.buildForTodayInsight(entry);
    });
    final feedback = await _feedbackRepository.getCorrection(entry.id);
    final threadRepository = const MemoryRepository().threads();
    const evidenceService = NarrativeEvidenceService();
    final recalledThreads =
        await threadRepository.archive(asOf: entry.date, sourceIds: {
      entry.id,
      ...context.recentEntries.map((item) => item.id),
      ...context.searchMatches.map((item) => item.entryId),
      ...context.relatedMemories
          .expand((item) => item.memory.allSourceEntryIds),
    });
    final names = recalledThreads
            .any((thread) => thread.type == NarrativeThreadType.relationship)
        ? await NarrativeRelationshipNames.read()
        : const NarrativeRelationshipNames();
    final currentText = '${entry.title ?? ''}\n${entry.content}'.toLowerCase();
    final ranked = [
      for (final thread in recalledThreads.where(names.isVisible))
        (
          thread: thread,
          score: (currentText.contains(
                      NarrativeEvidenceService.threadSubject(thread)
                          .toLowerCase())
                  ? 4
                  : 0) +
              (thread.chain.any(
                      (certificate) => certificate.evidence.entryId == entry.id)
                  ? 2
                  : 0) +
              (thread.verdicts.isNotEmpty ? 1 : 0),
        ),
    ]..sort((a, b) {
        final score = b.score.compareTo(a.score);
        if (score != 0) return score;
        return b.thread.lastSeen.compareTo(a.thread.lastSeen);
      });
    final knownThreads = ranked.take(16).map((row) => row.thread).toList();
    const systemPrompt =
        '你是拾年的日记洞察助手。你要先读懂今天这篇日记，再谨慎参考历史记忆、关系档案、长期画像和成长线索，帮助用户看见真实感受、生活脉络和可能的变化。当前日记永远优先，历史只能辅助；不做成长评分、任务催促或空洞说教，不虚构事实。若日记出现轻生、自伤、无法保证安全、极端绝望、被伤害或可能伤害他人的信号，必须进入用户关怀/危机安全模式：先稳定、温暖、直接地回应痛苦，鼓励联系身边可信任的人和当地紧急/危机支持资源，不做成长解读或任务式建议。输出必须是 JSON。';
    final userPrompt = _buildPrompt(context,
        feedback: feedback,
        threadContext: evidenceService.promptContext(knownThreads,
            includeCorrectionTargets: true, excludingCurrentEntry: entry.id));
    _checkCancelled(isCancelled);
    await _savePromptTrace(
      id: entry.id,
      scenario: context.scenario.name,
      contextSummary: context.debugSummary,
      systemPrompt: systemPrompt,
      userPrompt: userPrompt,
    );
    _checkCancelled(isCancelled);
    onProgress?.call('正在请求 AI 分析');
    final response = await _completeInsightJson(
      entry: entry,
      context: context,
      knownThreads: knownThreads,
      systemPrompt: systemPrompt,
      userPrompt: userPrompt,
      retryGeneration: retryGeneration,
      isCancelled: isCancelled,
      onProgress: onProgress,
    );
    final jsonText = response.content;
    _checkCancelled(isCancelled);
    onProgress?.call('已收到 AI 回复，正在核对和保存');
    await _savePromptTrace(
      id: entry.id,
      scenario: context.scenario.name,
      contextSummary: context.debugSummary,
      systemPrompt: response.systemPrompt,
      userPrompt: response.userPrompt,
      rawResponse: jsonText,
    );
    final decoded = jsonDecode(jsonText);
    final parsed = _mapValue(decoded);
    final evidenceStats = _EvidenceFilterStats();
    final insight = _parseInsight(entry, parsed, context, evidenceStats);
    if (evidenceStats.hasFilteredSources) {
      await _savePromptTrace(
        id: entry.id,
        scenario: context.scenario.name,
        contextSummary: '${context.debugSummary} ${evidenceStats.debugSummary}',
        systemPrompt: response.systemPrompt,
        userPrompt: response.userPrompt,
        rawResponse: jsonText,
      );
    }
    try {
      await AiQueueStorage.run(() async {
        _checkCancelled(isCancelled);
        if (canPublish != null && !await canPublish()) return;
        final rawIncrements = parsed['thread_increments'];
        final schema = await NarrativeSchema.load();
        final increments = evidenceService.extract(
            entry,
            rawIncrements is List
                ? rawIncrements
                    .where((item) => schema.accepts('increment', item))
                    .toList()
                : null,
            knownThreads);
        final day = parsed['day_summary'];
        if (day != null && day is! Map<String, dynamic>) {
          _rejectDayAnalysis('日记分析字段 day_summary 应为 JSON 对象。');
        }
        if (day is Map<String, dynamic> && day.isNotEmpty) {
          final result =
              _buildDayNarrative(entry, day, increments, knownThreads, schema);
          await _saveDayNarrative(entry, result, increments);
        } else {
          if (insight.reflection.trim().isEmpty) {
            _rejectDayAnalysis('AI 返回中缺少日记分析正文。');
          }
          if (increments.isNotEmpty) {
            await threadRepository.replaceObservations(entry, increments);
          }
          const summaries = EntrySummaryRepository();
          final summary = await summaries.getSummary(entry.id);
          if (summary?.dayProposal != null &&
              summary!.entryUpdatedAt.isAtSameMomentAs(entry.updatedAt)) {
            await summaries.saveSummary(summary.copyWith(
                dayTitle: '',
                dayNarrative: '',
                dayQuote: '',
                dayAnchor: '',
                clearDayProposal: true));
          }
        }
        _checkCancelled(isCancelled);
        await _insightRepository.saveInsight(insight);
        _checkCancelled(isCancelled);
        // Only pre-archive responses use the compatibility format. Modern
        // responses publish their verified evidence once, to the thread archive.
        if (parsed.containsKey('thread_increments')) return;
        await _memoryRepository.applyContradictions(
          contradictions: insight.contradictions,
          source: entry,
        );
        final memory = _memoryFromInsight(insight, entry, feedback);
        _checkCancelled(isCancelled);
        if (memory != null) {
          await _memoryRepository.saveGeneratedMemory(memory);
        }
      });
    } on AiClientException catch (error) {
      await _savePromptTrace(
        id: entry.id,
        scenario: context.scenario.name,
        contextSummary:
            '${context.debugSummary} ${evidenceStats.debugSummary} validation=${error.message}',
        systemPrompt: response.systemPrompt,
        userPrompt: response.userPrompt,
        rawResponse: jsonText,
      );
      rethrow;
    }
    return insight;
  }

  Never _rejectDayAnalysis(String reason) => throw AiClientException(
        '日记分析未能保存。$reason',
        retryable: false,
        kind: AiClientErrorKind.responseFormat,
      );

  Future<void> _saveDayNarrative(DiaryEntry entry, _DayNarrative result,
      List<ThreadObservation> increments) async {
    const repository = EntrySummaryRepository();
    final current = await const DiaryRepository().getEntryById(entry.id);
    if (current == null ||
        !current.updatedAt.isAtSameMomentAs(entry.updatedAt) ||
        current.content != entry.content) {
      _rejectDayAnalysis('日记在生成期间已修改或删除。');
    }
    final summary = await repository.getSummary(entry.id);
    if (summary == null ||
        !summary.entryUpdatedAt.isAtSameMomentAs(entry.updatedAt)) {
      _rejectDayAnalysis('这版日记的索引摘要尚未准备好。');
    }
    final archive = _memoryRepository.threads();
    if ((await archive.proposalsRequiringVerdictReview([result.proposal]))
        .isNotEmpty) {
      _rejectDayAnalysis('生成期间这条解释收到新反馈，请重新分析。');
    }
    if (!await archive.replaceObservations(entry, increments)) {
      _rejectDayAnalysis('日记原文或线索记录已变化，证据未能保存。');
    }
    // Update analysis fields without changing the indexing summary or edits.
    await repository.saveSummary(summary.copyWith(
      dayTitle: result.title,
      dayNarrative: result.narrative,
      dayQuote: result.quote,
      dayAnchor: result.anchor,
      dayProposal: result.proposal,
    ));
  }

  _DayNarrative _buildDayNarrative(
      DiaryEntry entry,
      Map<String, dynamic> data,
      List<ThreadObservation> increments,
      List<NarrativeThread> threads,
      NarrativeSchema schema) {
    final modern = data.containsKey('analysis');
    final violation =
        schema.firstViolation(modern ? 'day_analysis' : 'day', data);
    if (violation != null) _rejectDayAnalysis('AI 返回的格式有误（$violation）。');
    final claim =
        _stringValue(data[modern ? 'analysis' : 'candidate_meaning_chain'])
            .trim();
    final narrative = modern ? claim : _stringValue(data['narrative']).trim();
    final title = modern ? '日记分析' : _stringValue(data['title']).trim();
    final quote = modern ? '' : _stringValue(data['quote']).trim();
    final anchor = _stringValue(data['anchor']).trim();
    if (claim.isEmpty || narrative.isEmpty) {
      _rejectDayAnalysis('AI 返回的分析正文为空。');
    }
    if (anchor.isEmpty || !entry.content.contains(anchor)) {
      _rejectDayAnalysis('AI 引用的片段在当前版本的日记原文中找不到。');
    }
    final question = modern
        ? '这条解释和你当时的感受贴合吗？'
        : _stringValue(data['verdict_question']).trim();
    final hypothesis = _stringValue(data['hypothesis_key']).trim();
    if (hypothesis.isEmpty) _rejectDayAnalysis('AI 未提供分析标识。');
    final evidence = increments.where((item) =>
        item.evidence.quote.contains(anchor) ||
        anchor.contains(item.evidence.quote));
    if (evidence.isEmpty) {
      _rejectDayAnalysis('AI 引用的原文找到了，但没有提供与该片段对应的有效线索。');
    }
    final related = evidence.map((item) => item.threadId).toSet();
    final proposal = NarrativeProposal.create(
      scope: 'day:${entry.id}',
      hypothesis: hypothesis,
      claim: claim,
      question: question,
      threadIds: related,
      sources: [for (final item in evidence) item.evidence],
    ).respecting(threads
        .where((thread) => related.contains(thread.id))
        .expand((thread) => thread.verdicts));
    if (proposal == null) _rejectDayAnalysis('这条解释和你此前的反馈有冲突。');
    return (
      title: title,
      narrative: narrative,
      quote: entry.content.contains(quote) ? quote : '',
      anchor: anchor,
      proposal: proposal
    );
  }

  Future<({String content, String systemPrompt, String userPrompt})>
      _completeInsightJson({
    required DiaryEntry entry,
    required AiContextPackage context,
    required List<NarrativeThread> knownThreads,
    required String systemPrompt,
    required String userPrompt,
    required int? retryGeneration,
    bool Function()? isCancelled,
    void Function(String)? onProgress,
  }) async {
    final key = retryGeneration == null
        ? null
        : sha256.convert(utf8.encode(
            '${entry.id}:${entry.updatedAt.microsecondsSinceEpoch}:$retryGeneration',
          ));
    _checkCancelled(isCancelled);
    try {
      final content = await _client.completeJson(
        systemPrompt: systemPrompt,
        userPrompt: userPrompt,
        maxTokens: 8192,
        idempotencyKey: key == null ? null : 'diary-insight:$key',
        retryTransientFailures: retryGeneration == null,
      );
      return (
        content: content,
        systemPrompt: systemPrompt,
        userPrompt: userPrompt,
      );
    } on AiClientException catch (error) {
      final invalidJson = error.kind == AiClientErrorKind.responseFormat;
      if (!invalidJson &&
          !error.message.contains('finish_reason=length') &&
          !error.message.contains('choices[0].message.content 为空')) {
        rethrow;
      }
      _checkCancelled(isCancelled);
      onProgress?.call('上次回复不完整，正在请求精简分析');
      final retryPrompt = invalidJson
          ? '$userPrompt\n\n上次回复未形成完整 JSON。请保留原有字段，'
              '用更短的内容重新回答。除逐字引语外，每条用一句话；每个数组最多一项，'
              '每条只附一条最直接的证据，无依据就留空。只输出一个完整的 JSON 对象。'
          : _truncatedInsightRetryPrompt(entry, context, knownThreads);
      try {
        final content = await _client.completeJson(
          systemPrompt: systemPrompt,
          userPrompt: retryPrompt,
          maxTokens: 8192,
          idempotencyKey: key == null ? null : 'diary-insight-retry:$key',
          retryTransientFailures: retryGeneration == null,
          requireJsonResponse: !invalidJson,
        );
        return (
          content: content,
          systemPrompt: systemPrompt,
          userPrompt: retryPrompt,
        );
      } on AiClientException catch (retryError) {
        final formatFailure =
            retryError.kind == AiClientErrorKind.responseFormat;
        final firstDetails = error.gatewayDetails;
        if (!formatFailure && firstDetails == null) rethrow;
        final message = formatFailure
            ? '精简重试后仍未收到完整 JSON：${retryError.message}'
            : '精简重试失败：${retryError.message}';
        throw AiClientException(
          firstDetails == null ? message : '$message\n首轮网关诊断：$firstDetails',
          kind: retryError.kind,
          retryable: !formatFailure && retryError.retryable,
          retryAfter: retryError.retryAfter,
        );
      }
    }
  }

  void _checkCancelled(bool Function()? isCancelled) {
    if (isCancelled?.call() == true) throw StateError('日记分析已超时');
  }

  String _truncatedInsightRetryPrompt(
    DiaryEntry entry,
    AiContextPackage context,
    List<NarrativeThread> knownThreads,
  ) {
    final sourceId = '${entry.id}#s1';
    return '''上一轮输出因长度被截断。请用极简 JSON 重试：每个数组最多 1 项；没有明确证据就用空数组或空字符串；所有 evidence 只能使用 current_entry/$sourceId。只写一段有依据的分析。材料很少时缩短，如实描述把握。

日记日期：${_dateLabel(entry.date)}
日记内容：${entry.content}
本地摘要：${context.currentSummary?.brief ?? '无'}
近期线索与裁决：${const NarrativeEvidenceService().promptContext(knownThreads.take(4), excludingCurrentEntry: entry.id)}

只输出下列键，不能增加键：
{"day_summary":{"analysis":"一段贴着真实场景的第二人称分析，使用可能或也许标明推测","anchor":"本篇原文中的一个逐字片段","hypothesis_key":"可复用的解释短名"},"thread_increments":[{"thread_id":"近期线索 ID，无对应时留空","type":"event|relationship|pattern|state","name":"可复用的主题名","increment_type":"new|state_change|counter_example|silence_broken","quote":"当天原文片段","context":"这一段与线索的关系"}],"reflection":"仅危机场景填写安全支持，其他留空","related_memories":[],"facts":[{"text":"","evidence":[{"type":"current_entry","id":"$sourceId"}]}],"signals":[],"short_term_context":[],"long_term_context":[],"user_wishes":[],"hypotheses":[],"emotion":"","keywords":[],"people":[],"memory_update":{"summary":"","tags":[]},"profile_update_candidates":[],"relationship_updates":[],"contradictions":[]}''';
  }

  String _buildPrompt(
    AiContextPackage context, {
    AiFeedback? feedback,
    required String threadContext,
  }) {
    final entry = context.currentEntry!;
    final feedbackBlock = _feedbackBlock(feedback);
    return '''请分析用户刚写完的日记。分析必须优先尊重原文，只能引用已给出的历史材料。你要回答“这个细节可能对你意味着什么”，不要把原文换句话复述。

输出 JSON 格式：
{
  "day_summary": {"analysis":"直接对你说的一段分析，通常120–240字。抓住一个具体动作、停顿或两难，说清它可能在保护什么、你可能付出了什么、和旧记录相比哪里变了。只写有依据的内容。", "anchor":"本篇可以逐字定位的场景、动作或原话", "hypothesis_key":"可复用的解释短名"},
  "thread_increments": [{"thread_id":"已有线索 ID；新线索留空","type":"event|relationship|pattern|state","name":"清晰而可复用的主题名","increment_type":"new|state_change|counter_example|silence_broken","quote":"当天逐字原文片段","context":"单句说明与线索的关系","unresolved_tension":"有原文依据的未解张力，可留空"}],
  "reflection": "仅危机场景填写关怀与即时安全支持，其他情况留空",
  "related_memories": [{"title": "过往经历标题", "reason": "为什么和今天有关", "entry_id": "必须来自上方 entry/sourceEntry/evidenceEntries 中的一个 ID"}],
  "facts": [{"text": "明确发生的事实", "evidence": [{"type": "current_entry", "id": "entryId#s1"}]}],
  "signals": [{"text": "较稳妥的情绪或主题信号", "evidence": [{"type": "current_entry", "id": "entryId#s1"}]}],
  "short_term_context": [{"text": "近期仍相关的处境、事件、互动、负担、需要、安排或变化，保留时间条件", "evidence": [{"type": "current_entry", "id": "entryId#s1"}]}],
  "long_term_context": [{"text": "可能长期有用的经历、关系、价值、偏好、边界、习惯、承诺或转折，说明依据和适用条件", "evidence": [{"type": "current_entry", "id": "entryId#s1"}]}],
  "user_wishes": [{"text": "日记里亲口表达愿想的原句，逐字引用", "evidence": [{"type": "current_entry", "id": "entryId#s1"}]}],
  "hypotheses": [{"text": "谨慎表达的模式推测", "confidence": 0.6, "evidence": [{"type": "memory", "id": "memoryId"}]}],
  "emotion": "主要情绪",
  "keywords": ["关键词"],
  "people": ["人物名"],
  "memory_update": {"summary": "这篇日记值得长期记住的摘要", "tags": ["长期标签"]},
  "profile_update_candidates": [],
  "relationship_updates": [{"person": "人物名", "relationship": "朋友/家人/同事/未知", "summary": "本次互动摘要", "emotion": "互动情绪", "pattern": "谨慎的互动模式候选", "confidence": 0.55, "evidence": [{"type": "current_entry", "id": "entryId#s1"}]}],
  "contradictions": [{"old_memory_id": "memoryId", "new_evidence": "新日记中的反证", "interpretation": "旧记忆可能需要降权或增加条件", "confidence": 0.55, "evidence": [{"type": "current_entry", "id": "entryId#s1"}]}]
}

今天日记：
日期：${_dateLabel(entry.date)}
地点天气：${entry.location} ${entry.weather} ${entry.temperature ?? ''}
内容：
${entry.content}

本地摘要包：
${context.currentSummary == null ? '无' : _summaryBlock(context)}

本地分段：
${context.currentSegments.isEmpty ? '无' : context.currentSegments.map(_segmentLine).join('\n')}

最近日记摘要：
${context.recentEntries.isEmpty ? '无' : context.recentEntries.map((entry) => _recentEntryLine(context, entry)).join('\n')}

先前洞察（AI 整理的线索，需回到日记证据核对）：
${context.recentInsights.isEmpty ? '无' : context.recentInsights.map(_priorInsightLine).join('\n')}

相关历史记忆：
${context.relatedMemories.isEmpty ? '无' : context.relatedMemories.map(_memoryLine).join('\n')}

按日期排列的相关日记证据：
${context.searchMatches.isEmpty ? '无' : context.searchMatches.map(_historicalEvidenceLine).join('\n')}

多年今日：
${context.calendarMatches.isEmpty ? '无' : context.calendarMatches.map(_calendarLine).join('\n')}

长期用户画像：
${context.profileFacts.isEmpty ? '无' : context.profileFacts.asMap().entries.map((entry) => _profileLine(entry.key, entry.value)).join('\n')}

关系档案：
${context.relationshipProfiles.isEmpty ? '无' : context.relationshipProfiles.asMap().entries.map((entry) => _relationshipLine(entry.key, entry.value)).join('\n')}

正在留意的成长线索：
${context.stoneTasks.isEmpty ? '无' : context.stoneTasks.map(_stoneLine).join('\n')}

用户反馈：
$feedbackBlock

其他相关日记中的用户纠正（只用于标明的日记）：
${context.userCorrections.isEmpty ? '无' : context.userCorrections.entries.map((item) => '- entry:${item.key}｜${item.value}').join('\n')}

要求：
1. 先理解今天日记本身；历史记忆、画像、关系档案和成长线索只能辅助解释，不能覆盖今天的表达；
2. related_memories 只能来自“最近日记摘要”、“相关历史记忆”或“按日期排列的相关日记证据”。引用日记时使用 entry 后的日记 ID；如果历史材料不足，就诚实少引用，不要编造；
4. 多个事件只挑最有解释价值的场景；不要逐件复述，也不要把一个场景说成整个人。
5. facts 只能写当前日记或历史材料明确给出的事实；
6. signals 写稳妥的情绪/主题观察；
7. hypotheses 必须用“可能/看起来/也许”等谨慎措辞，并给 confidence；
9. 每条重要结论尽量带 evidence；
10. profile_update_candidates 已废弃，保持空数组；长期用户画像由单独的大模型综合流程生成，不要在单篇日记里输出画像候选；
11. relationship_updates 只记录本次互动或谨慎模式候选，不给关系下绝对结论；
12. 多年今日可以作为成长对照，但只能引用上方列出的日记，不要编造农历节日；
13. contradictions 只在新材料明显不同于历史记忆时输出；
14. 稳定画像、关系档案和成长线索只能作为辅助背景，不能替代今天日记；
如果日记主动提到与收藏意图相关的经历，可以轻轻回指当时的想法或问后来发生了什么。无需评价执行情况；
15. 如果今天提到曾经有效的一小步或相似经历，可以温和做成长归因，但必须有来源支撑；没有来源就不要说“你一直以来”；
16. memory_update.summary 不超过 80 字；
17. 如果“用户反馈”指出了上次洞察不准确，本次必须避开该错误，并优先重新核对当前日记原文和证据；
18. 如果今天日记出现轻生、自伤、想消失、无法保证安全、极端绝望、被伤害或可能伤害他人的信号，reflection 必须优先表达关怀和即时安全支持，可以写“现在先联系一个可信任的人/当地紧急或危机支持资源”这类低压力安全下一步；不要把痛苦包装成成长；
19. 不输出成长评分、完成率、打卡、任务催促或“你应该”。
20. 遇到跨日记的线索，区分短期感受、用户明确表达的长期愿想和仍待确认的联系。旧洞察不能作事实证据，用户的新表述可修正旧判断。
22. user_wishes 只收录这篇日记中用户自己表达愿望、在意的方向或价值的连续原话，最多四条，必须附原文或片段 ID。转述别人的愿望、AI 推测和只剩词组的断章不要填；没有就留空。
23. short_term_context 和 long_term_context 按信息的时间适用范围选择，没有固定主题。各最多四条，每条最多160字，必须引用本篇证据。短期信息标明何时、在什么情况下成立；信息后来改变时保留前后区别。长期经历和用户明确表达的长期偏好可以收录；把短期状态推成稳定特征或尚待验证的模式时，只能放入 hypotheses。
24. 对照同一件事在不同日期的原文片段或摘要，区分持续、改变和例外。相关程度不能证明存在因果；只有多条证据支持时才描述跨时间的模式。
25. day_summary.analysis 只写一段分析，使用第二人称。以当天原文锚点为起点；有更早的具体证据时，可以联系长期线索。用自然的措辞给推测留余地，例如“像是”“似乎”或“可能”。建议只有在与原文中已经出现的困境或选择直接相关时才自然融入这段话。避免通用劝导、复述、另列建议或要求用户回应。
26. 线索是可以跨日追踪的事件、关系、模式或状态。用当日索引摘要定位，回到当日原文逐字核对。已有线索引用原 ID；新线索仅在有明确目标、人物或反复证据时提出。日提案的 anchor 必须与其中一条增量的原文片段重合。尊重已否认或说重了的提案。危机支持优先，此时不提交候选解释。

已有线索与用户裁决：
${NarrativeProposal.verdictPrompt}
仅当今天原文明示纠正了同一条线索上曾记下的事实或当时判断，才为相应 thread_increments 填 supersedes_evidence_id，从该线索的 possible_correction_targets 选证据 ID。处境变化、反例和沉默可以增加证据，仍需保留它们所对照的原记录。
$threadContext''';
  }

  String _historicalEvidenceLine(AiSearchMatch match) => [
        '- ${formatAiSourceId(match.sourceType, match.sourceId)}',
        'entry:${match.entryId}',
        if (match.date != null) _dateLabel(match.date!),
        match.summary,
      ].join('｜');

  String _priorInsightLine(DiaryInsight insight) {
    final text = insight.memorySummary.isNotEmpty
        ? insight.memorySummary
        : insight.reflection;
    final observation = String.fromCharCodes(
        text.replaceAll(RegExp(r'\s+'), ' ').runes.take(240));
    final wishes =
        insight.userWishes.map((wish) => wish.text).take(2).join('；');
    return [
      '- entry:${insight.entryId}｜${_dateLabel(insight.entryDate)}｜${insight.emotion}｜$observation',
      for (final item in insight.shortTermContext.take(2)) '当时的处境：${item.text}',
      for (final item in insight.longTermContext.take(2)) '长期线索：${item.text}',
      if (wishes.isNotEmpty) '当时的原话：$wishes',
    ].join('｜');
  }

  String _feedbackBlock(AiFeedback? feedback) {
    if (feedback == null || feedback.value != AiFeedbackValue.inaccurate) {
      return '无';
    }
    final note = feedback.note?.replaceAll(RegExp(r'\s+'), ' ').trim();
    final previous =
        feedback.previousInsightSummary?.replaceAll(RegExp(r'\s+'), ' ').trim();
    final sources = feedback.previousInsightSources.take(12).join('、');
    return [
      '上一版洞察被用户标记为不准确。',
      note == null || note.isEmpty
          ? '用户曾标记上一版洞察不准确，但没有填写具体原因。'
          : '用户指出：${note.length <= 240 ? note : '${note.substring(0, 240)}...'}',
      if (previous != null && previous.isNotEmpty)
        '上一版洞察快照：${previous.length <= 700 ? previous : '${previous.substring(0, 700)}...'}',
      if (sources.isNotEmpty) '上一版使用过的来源：$sources',
      '请不要机械重复上一版判断，尤其要核对用户指出的问题。',
    ].join('\n');
  }

  String _summaryBlock(AiContextPackage context) {
    final summary = context.currentSummary!;
    return [
      'context：${context.debugSummary}',
      'brief：${summary.brief}',
      if (summary.dayUserLine.isNotEmpty) '作者为这一天补写的话：${summary.dayUserLine}',
      if (summary.keyPoints.isNotEmpty)
        'keyPoints：${summary.keyPoints.join('；')}',
      if (summary.topics.isNotEmpty) 'topics：${summary.topics.join('、')}',
    ].join('\n');
  }

  String _segmentLine(DiarySegment segment) =>
      '- ${formatAiSourceId('segment', segment.id)}｜entry:${segment.entryId}｜s${segment.index + 1}｜${segment.summary}｜${segment.topics.join('、')}';

  String _entryLine(DiaryEntry entry) =>
      '- ${formatAiSourceId('entry', entry.id)}｜${_dateLabel(entry.date)}｜${entry.title ?? entry.excerpt}｜${entry.excerpt}';

  String _recentEntryLine(AiContextPackage context, DiaryEntry entry) {
    final summary = context.recentSummaries
        .where((summary) => summary.entryId == entry.id)
        .firstOrNull;
    if (summary == null) return _entryLine(entry);
    final title = summary.title.isNotEmpty ? summary.title : entry.excerpt;
    final body = [
      summary.brief,
      if (summary.dayUserLine.isNotEmpty) '作者补写：${summary.dayUserLine}',
      ...summary.keyPoints.take(3),
    ].map((part) => part.trim()).where((part) => part.isNotEmpty).join('；');
    return '- ${formatAiSourceId('entry_summary', summary.entryId)}｜entry:${entry.id}｜${_dateLabel(summary.date)}｜$title｜$body';
  }

  String _memoryLine(MemoryRetrievalResult result) {
    final memory = result.memory;
    return '- ${formatAiSourceId('memory', memory.id)}｜sourceEntry:${memory.sourceEntryId}｜evidenceEntries:${memory.allSourceEntryIds.join(',')}｜${_dateLabel(memory.date)}｜score ${result.score}｜${memory.title}｜${memory.summary}｜${memory.emotion}｜${[
      ...memory.keywords,
      ...memory.people,
      ...memory.tags
    ].join('、')}｜原因：${result.reasons.join('；')}${result.rerankSignals.isEmpty ? '' : '｜signals:${_signalLine(result.rerankSignals)}'}';
  }

  String _calendarLine(AiCalendarMatch match) =>
      '- calendar:${match.calendarType}:${match.label ?? _dateLabel(match.entry.date)}｜entry:${match.entry.id}｜${_dateLabel(match.entry.date)}｜${match.reason}${match.label == null ? '' : '｜${match.calendarType}:${match.label}'}｜${match.contextTitle}｜${match.contextSummary}';

  String _profileLine(int index, ProfileFact profile) =>
      '- ${_profilePromptId(index)}｜${profile.field}｜${profile.value}｜${profile.evidenceCount} 条证据｜证据来源：${_evidenceRefs(profile.evidence)}｜置信度 ${profile.confidence.toStringAsFixed(2)}';

  String _relationshipLine(int index, RelationshipProfile profile) =>
      '- ${_relationshipPromptId(index)}｜${profile.personName}｜${profile.relationship ?? '未知关系'}｜${profile.interactionCount} 次互动｜证据来源：${_evidenceRefs(profile.evidence)}｜${[
        ...profile.emotions.take(2),
        ...profile.patterns.take(2),
      ].join('、')}';

  String _stoneLine(StoneTask task) =>
      '- ${formatAiSourceId('stone', task.id)}｜sourceEntry:${task.sourceEntryId}｜${task.title}｜${task.description}｜${task.tags.join('、')}';

  String _evidenceRefs(List<InsightEvidence> evidence) {
    if (evidence.isEmpty) return '无';
    return evidence
        .take(4)
        .map(formatInsightEvidenceId)
        .where((value) => value.isNotEmpty)
        .join('、');
  }

  String _dateLabel(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  String _signalLine(Map<String, double> signals) {
    return signals.entries
        .map((entry) => '${entry.key}:${entry.value.toStringAsFixed(2)}')
        .join(',');
  }

  DiaryInsight _parseInsight(
    DiaryEntry entry,
    Map<String, dynamic> parsed,
    AiContextPackage context,
    _EvidenceFilterStats evidenceStats,
  ) {
    final stone = _mapValue(parsed['stone_suggestion']);
    final memory = _mapValue(parsed['memory_update']);
    final allowedSourceIds = _allowedSourceIds(context);
    final suggestions =
        _claimList(parsed['suggestions'], allowedSourceIds, evidenceStats);
    return DiaryInsight(
      entryId: entry.id,
      entryDate: entry.date,
      generatedAt: DateTime.now(),
      reflection: _stringValue(parsed['reflection']).trim(),
      relatedMemories: _listValue(parsed['related_memories'])
          .map((item) => RelatedMemoryInsight.fromJson(_mapValue(item)))
          .map((item) => _sanitizeRelatedMemory(
                item,
                context,
                allowedSourceIds,
                evidenceStats,
              ))
          .where((item) => item.title.isNotEmpty || item.reason.isNotEmpty)
          .toList(),
      emotion: _stringValue(parsed['emotion']).trim(),
      keywords: _stringList(parsed['keywords']),
      people: _stringList(parsed['people']),
      stoneTitle: _stringValue(stone['title']).trim(),
      stoneDescription: _stringValue(stone['description']).trim(),
      memorySummary: _stringValue(memory['summary']).trim(),
      memoryTags: _stringList(memory['tags']),
      facts: _claimList(parsed['facts'], allowedSourceIds, evidenceStats),
      signals: _claimList(parsed['signals'], allowedSourceIds, evidenceStats),
      shortTermContext: _continuityClaims(
          parsed['short_term_context'], context, evidenceStats),
      longTermContext: _continuityClaims(
          parsed['long_term_context'], context, evidenceStats),
      userWishes:
          _explicitWishes(parsed['user_wishes'], context, evidenceStats),
      hypotheses:
          _claimList(parsed['hypotheses'], allowedSourceIds, evidenceStats),
      suggestions: suggestions.isNotEmpty
          ? suggestions
          : _fallbackSuggestion(stone, entry),
      profileUpdateCandidates: _profileUpdateList(
        parsed['profile_update_candidates'],
        allowedSourceIds,
        evidenceStats,
      ),
      relationshipUpdates: _relationshipUpdateList(
        parsed['relationship_updates'],
        allowedSourceIds,
        evidenceStats,
      ),
      contradictions: _contradictionList(
        parsed['contradictions'],
        allowedSourceIds,
        evidenceStats,
      ),
    );
  }

  List<InsightClaim> _explicitWishes(
      Object? value, AiContextPackage context, _EvidenceFilterStats stats) {
    final entry = context.currentEntry!;
    final sources = {
      entry.id: entry.content,
      for (final segment in context.currentSegments) segment.id: segment.text,
    };
    final ids = {
      ...sources.keys,
      for (final id in sources.keys) formatAiSourceId('current_entry', id),
    };
    return _claimList(value, ids, stats)
        .where((wish) =>
            wish.text.runes.length <= 160 &&
            wish.evidence.any((evidence) =>
                evidence.type == 'current_entry' &&
                sources[evidence.id]?.contains(wish.text) == true))
        .take(4)
        .toList(growable: false);
  }

  List<InsightClaim> _continuityClaims(
      Object? value, AiContextPackage context, _EvidenceFilterStats stats) {
    final currentIds = {
      context.currentEntry!.id,
      ...context.currentSegments.map((segment) => segment.id),
    };
    return _claimList(value, _allowedSourceIds(context), stats)
        .where((claim) =>
            claim.text.runes.length <= 160 &&
            claim.evidence.any((source) =>
                source.type == 'current_entry' &&
                currentIds.contains(source.id)))
        .take(4)
        .toList(growable: false);
  }

  List<InsightClaim> _claimList(
    Object? value,
    Set<String> allowedSourceIds,
    _EvidenceFilterStats evidenceStats,
  ) {
    return _listValue(value)
        .map((item) => InsightClaim.fromJson(_mapValue(item)))
        .map((item) => InsightClaim(
              text: item.text,
              confidence: item.confidence,
              evidence: _validEvidence(
                item.evidence,
                allowedSourceIds,
                evidenceStats,
              ),
            ))
        .where((item) => item.text.isNotEmpty)
        .toList();
  }

  List<ProfileUpdateCandidate> _profileUpdateList(
    Object? value,
    Set<String> allowedSourceIds,
    _EvidenceFilterStats evidenceStats,
  ) {
    return _listValue(value)
        .map((item) => ProfileUpdateCandidate.fromJson(_mapValue(item)))
        .map((item) => ProfileUpdateCandidate(
              field: item.field,
              value: item.value,
              action: item.action,
              confidence: item.confidence,
              evidence: _validEvidence(
                item.evidence,
                allowedSourceIds,
                evidenceStats,
              ),
            ))
        .where((item) => item.field.isNotEmpty && item.value.isNotEmpty)
        .toList();
  }

  List<RelationshipUpdateCandidate> _relationshipUpdateList(
    Object? value,
    Set<String> allowedSourceIds,
    _EvidenceFilterStats evidenceStats,
  ) {
    return _listValue(value)
        .map((item) => RelationshipUpdateCandidate.fromJson(_mapValue(item)))
        .map((item) => RelationshipUpdateCandidate(
              personName: item.personName,
              summary: item.summary,
              relationship: item.relationship,
              emotion: item.emotion,
              pattern: item.pattern,
              confidence: item.confidence,
              evidence: _validEvidence(
                item.evidence,
                allowedSourceIds,
                evidenceStats,
              ),
            ))
        .where((item) => item.personName.isNotEmpty || item.summary.isNotEmpty)
        .toList();
  }

  List<InsightContradiction> _contradictionList(
    Object? value,
    Set<String> allowedSourceIds,
    _EvidenceFilterStats evidenceStats,
  ) {
    return _listValue(value)
        .map((item) => InsightContradiction.fromJson(_mapValue(item)))
        .map((item) => InsightContradiction(
              oldMemoryId: item.oldMemoryId,
              newEvidence: item.newEvidence,
              interpretation: item.interpretation,
              confidence: item.confidence,
              evidence: _validEvidence(
                item.evidence,
                allowedSourceIds,
                evidenceStats,
              ),
            ))
        .where((item) =>
            item.oldMemoryId.isNotEmpty || item.newEvidence.isNotEmpty)
        .toList();
  }

  RelatedMemoryInsight _sanitizeRelatedMemory(
    RelatedMemoryInsight item,
    AiContextPackage context,
    Set<String> allowedSourceIds,
    _EvidenceFilterStats evidenceStats,
  ) {
    final entryId = item.entryId;
    final hasInvalidEntryId =
        entryId != null && !allowedSourceIds.contains(entryId);
    if (hasInvalidEntryId) {
      evidenceStats.filteredRelatedMemorySources += 1;
    }
    final canonicalEntryId = entryId == null || hasInvalidEntryId
        ? null
        : _canonicalSourceId(context, entryId);
    return RelatedMemoryInsight(
      title: item.title,
      reason: item.reason,
      entryId: canonicalEntryId,
    );
  }

  String? _canonicalSourceId(AiContextPackage context, String sourceId) {
    final trimmed = sourceId.trim();
    if (trimmed.isEmpty) return null;
    final withoutPrefix = _stripKnownSourcePrefix(trimmed);
    for (final match in context.searchMatches) {
      if (trimmed == formatAiSourceId(match.sourceType, match.sourceId) ||
          withoutPrefix == match.sourceId) {
        return match.entryId;
      }
    }
    for (final result in context.relatedMemories) {
      final memory = result.memory;
      if (trimmed == memory.id ||
          trimmed == formatAiSourceId('memory', memory.id)) {
        return memory.sourceEntryId.isNotEmpty
            ? memory.sourceEntryId
            : memory.allSourceEntryIds.firstOrNull;
      }
      if (memory.allSourceEntryIds.contains(trimmed) ||
          memory.allSourceEntryIds.contains(withoutPrefix)) {
        return withoutPrefix;
      }
    }
    return withoutPrefix;
  }

  String _stripKnownSourcePrefix(String value) {
    const prefixes = [
      'current_entry:',
      'entry_summary:',
      'entry:',
      'calendar:',
      'segment:',
      'memory:',
      'stone:',
      'profile:',
      'relationship:',
    ];
    for (final prefix in prefixes) {
      if (value.startsWith(prefix)) return value.substring(prefix.length);
    }
    return value;
  }

  List<InsightEvidence> _validEvidence(
    List<InsightEvidence> evidence,
    Set<String> allowedSourceIds,
    _EvidenceFilterStats evidenceStats,
  ) {
    final valid = evidence
        .where((item) {
          if (item.id.isEmpty) return false;
          return allowedSourceIds.contains(item.id);
        })
        .map(_normalizeEvidence)
        .toList(growable: false);
    evidenceStats.filteredEvidenceSources += evidence.length - valid.length;
    return valid;
  }

  InsightEvidence _normalizeEvidence(InsightEvidence evidence) {
    final prefix = evidence.type.isEmpty ? '' : '${evidence.type}:';
    final id = prefix.isNotEmpty && evidence.id.startsWith(prefix)
        ? evidence.id.substring(prefix.length)
        : evidence.id;
    return InsightEvidence(
      type: evidence.type,
      id: id,
      date: evidence.date,
      quote: evidence.quote,
      summary: evidence.summary,
      relevance: evidence.relevance,
    );
  }

  Set<String> _allowedSourceIds(AiContextPackage context) {
    final ids = <String>{
      if (context.currentEntry != null) context.currentEntry!.id,
      if (context.currentEntry != null)
        formatAiSourceId('current_entry', context.currentEntry!.id),
      if (context.currentSummary != null) ...[
        context.currentSummary!.entryId,
        formatAiSourceId('entry_summary', context.currentSummary!.entryId),
      ],
      for (final segment in context.currentSegments) ...[
        segment.id,
        formatAiSourceId('segment', segment.id),
        segment.entryId,
      ],
      for (final entry in context.recentEntries) ...[
        entry.id,
        formatAiSourceId('entry', entry.id),
      ],
      for (final summary in context.recentSummaries) ...[
        summary.entryId,
        formatAiSourceId('entry_summary', summary.entryId),
      ],
      for (final match in context.searchMatches) ...[
        match.sourceId,
        match.entryId,
        formatAiSourceId(match.sourceType, match.sourceId),
        formatAiSourceId('entry', match.entryId),
      ],
      for (final match in context.calendarMatches) ...[
        match.entry.id,
        formatAiSourceId('calendar', match.entry.id),
        if (match.summary != null)
          formatAiSourceId('entry_summary', match.summary!.entryId),
      ],
      for (final result in context.relatedMemories) ...[
        result.memory.id,
        formatAiSourceId('memory', result.memory.id),
        result.memory.sourceEntryId,
        ...result.memory.allSourceEntryIds,
      ],
      for (final fact in context.profileFacts) ...[
        for (final evidence in fact.evidence) evidence.id,
      ],
      for (final entry in context.profileFacts.asMap().entries) ...[
        _profilePromptId(entry.key),
      ],
      for (final entry in context.relationshipProfiles.asMap().entries) ...[
        _relationshipPromptId(entry.key),
        entry.value.personName,
        for (final evidence in entry.value.evidence) evidence.id,
        for (final interaction in entry.value.recentInteractions)
          interaction.entryId,
      ],
      for (final profile in context.relationshipProfiles) ...[
        for (final evidence in profile.evidence) evidence.id,
        for (final interaction in profile.recentInteractions)
          interaction.entryId,
      ],
      for (final task in context.stoneTasks) ...[
        task.id,
        task.sourceEntryId,
        for (final checkIn in task.checkIns)
          if (checkIn.sourceEntryId != null) checkIn.sourceEntryId!,
      ],
    };
    ids.removeWhere((id) => id.trim().isEmpty);
    return ids;
  }

  String _profilePromptId(int index) => 'profile:p${index + 1}';

  String _relationshipPromptId(int index) => 'relationship:r${index + 1}';

  List<InsightClaim> _fallbackSuggestion(
    Map<String, dynamic> stone,
    DiaryEntry entry,
  ) {
    final title = _stringValue(stone['title']).trim();
    final description = _stringValue(stone['description']).trim();
    final text =
        [title, description].where((item) => item.isNotEmpty).join('：');
    if (text.isEmpty) return const [];
    return [
      InsightClaim(
        text: text,
        evidence: [
          InsightEvidence(type: 'current_entry', id: entry.id),
        ],
      ),
    ];
  }

  MemoryEntry? _memoryFromInsight(
      DiaryInsight insight, DiaryEntry entry, AiFeedback? correction) {
    final baseSummary = insight.memorySummary.trim();
    final lastingDetails = insight.longTermContext
        .map((item) => item.text)
        .where((text) => !baseSummary.contains(text))
        .toSet();
    final summary = [
      if (baseSummary.isNotEmpty) baseSummary,
      if (lastingDetails.isNotEmpty) '长期线索：${lastingDetails.join('；')}',
    ].join('\n');
    if (summary.isEmpty) return null;
    return MemoryEntry(
      id: insight.entryId,
      sourceEntryId: insight.entryId,
      date: insight.entryDate,
      createdAt: insight.generatedAt,
      summary: summary,
      keywords: insight.keywords,
      emotion: insight.emotion,
      people: insight.people,
      tags: insight.memoryTags,
      evidenceEntryIds: [insight.entryId],
      sourceVersions: {entry.id: entry.updatedAt},
      correctionVersions: {
        if (correction != null) entry.id: correction.createdAt
      },
      importance: 0.64,
      confidence: 0.58,
    );
  }

  Future<void> _savePromptTrace({
    required String id,
    required String scenario,
    required String contextSummary,
    required String systemPrompt,
    required String userPrompt,
    String? rawResponse,
  }) async {
    await _promptTraceRepository.saveTrace(AiPromptTrace(
      id: id,
      scenario: scenario,
      createdAt: DateTime.now(),
      contextSummary: contextSummary,
      systemPromptPreview: _preview(systemPrompt),
      userPromptPreview: _preview(userPrompt),
      systemPromptLength: systemPrompt.length,
      userPromptLength: userPrompt.length,
      systemPrompt: systemPrompt,
      userPrompt: userPrompt,
      rawResponsePreview: rawResponse == null ? '' : _preview(rawResponse),
      rawResponseLength: rawResponse?.length ?? 0,
      rawResponse: rawResponse,
    ));
  }

  String _preview(String text) {
    final normalized = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return normalized.length <= 600
        ? normalized
        : '${normalized.substring(0, 600)}…';
  }

  Map<String, dynamic> _mapValue(Object? value) {
    if (value is! Map) return const {};
    return {
      for (final entry in value.entries)
        if (entry.key is String) entry.key as String: entry.value,
    };
  }

  List<dynamic> _listValue(Object? value) => value is List ? value : const [];

  String _stringValue(Object? value) =>
      value is String ? value : value?.toString() ?? '';

  List<String> _stringList(Object? value) => _listValue(value)
      .map((item) => item.toString().trim())
      .where((item) => item.isNotEmpty)
      .toList();
}

class _EvidenceFilterStats {
  int filteredEvidenceSources = 0;
  int filteredRelatedMemorySources = 0;

  bool get hasFilteredSources =>
      filteredEvidenceSources > 0 || filteredRelatedMemorySources > 0;

  String get debugSummary {
    return [
      if (filteredEvidenceSources > 0)
        'evidenceFiltered=$filteredEvidenceSources',
      if (filteredRelatedMemorySources > 0)
        'relatedSourceFiltered=$filteredRelatedMemorySources',
    ].join(' ');
  }
}
