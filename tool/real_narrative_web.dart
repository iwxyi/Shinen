import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart' as raw;
import 'package:trace_stone/data/models/app_auth_session.dart';
import 'package:trace_stone/data/models/diary_entry.dart';
import 'package:trace_stone/data/models/narrative_proposal.dart';
import 'package:trace_stone/data/models/narrative_thread.dart';
import 'package:trace_stone/data/repositories/app_auth_repository.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/data/repositories/diary_storage.dart';
import 'package:trace_stone/data/repositories/entry_summary_repository.dart';
import 'package:trace_stone/data/repositories/memory_repository.dart';
import 'package:trace_stone/data/repositories/period_summary_repository.dart';
import 'package:trace_stone/data/repositories/sync_preferences.dart'
    show cloudKey, cloudName;
import 'package:trace_stone/data/services/ai_client_service.dart';
import 'package:trace_stone/data/services/ai_user_profile_service.dart';
import 'package:trace_stone/data/services/companion_answer_service.dart';
import 'package:trace_stone/data/services/diary_analysis_service.dart';
import 'package:trace_stone/data/services/narrative_companion_service.dart';
import 'package:trace_stone/data/services/period_summary_service.dart';
import 'package:trace_stone/data/utils/ai_source_formatter.dart';

void main() => runApp(const MaterialApp(home: _RealSamplePage()));

enum _SummarySample {
  all('运行四项抽样'),
  day('只试跑日总结'),
  month('只试跑月总结'),
  year('只试跑年总结');

  const _SummarySample(this.label);
  final String label;
}

class _RealSamplePage extends StatefulWidget {
  const _RealSamplePage();

  @override
  State<_RealSamplePage> createState() => _RealSamplePageState();
}

class _RealSamplePageState extends State<_RealSamplePage> {
  final _day = TextEditingController();
  final _month = TextEditingController();
  final _question = TextEditingController();
  final _verdictNote = TextEditingController();
  final _results = <String, Object?>{};
  Map<String, Object>? _samplePreferences;
  AiClientService? _profileClient;
  List<NarrativeProposal> _profileProposals = const [];
  String? _selectedProposalId;
  bool _running = false;
  String _status = '';

  @override
  void initState() {
    super.initState();
    final query = Uri.base.queryParameters;
    _day.text = query['day'] ?? '';
    _month.text = query['month'] ?? '';
    _question.text = query['question'] ?? '';
  }

  @override
  void dispose() {
    _day.dispose();
    _month.dispose();
    _question.dispose();
    _verdictNote.dispose();
    super.dispose();
  }

  Future<void> _run(_SummarySample sample) async {
    if (_running) return;
    final all = sample == _SummarySample.all;
    final needsDay = all || sample == _SummarySample.day;
    final needsMonth = all || sample == _SummarySample.month;
    final needsYear = all || sample == _SummarySample.year;
    final dayText = _day.text.trim();
    final monthText = _month.text.trim();
    final day = DateTime.tryParse(dayText);
    final month = DateTime.tryParse('$monthText-01');
    if (needsDay && (day == null || DiaryEntry.dateKey(day) != dayText)) {
      setState(() => _status = '请填写有效的日记日期。');
      return;
    }
    if ((needsMonth || needsYear) &&
        (month == null ||
            DiaryEntry.dateKey(month).substring(0, 7) != monthText)) {
      setState(() => _status = '请填写有效的月份。');
      return;
    }
    setState(() {
      _running = true;
      if (all) {
        _results.clear();
      } else {
        _results.remove(sample.name);
      }
      _status = '核对本机日记和 AI 登录';
    });
    try {
      final snapshot = await _SampleStorage.readCurrentOrigin();
      final originalEntries = await snapshot.dates('0001-01-01', '9999-12-31');
      final dates = originalEntries.values;
      if (needsDay && dates.where((date) => date == dayText).length != 1) {
        throw const FormatException('所选日期需恰好有一篇日记。');
      }
      if (needsMonth && !dates.any((date) => date.startsWith(monthText))) {
        throw const FormatException('所选月份没有日记。');
      }
      if (needsYear &&
          !dates.any((date) => date.startsWith(monthText.substring(0, 4)))) {
        throw const FormatException('所选年份没有日记。');
      }
      // Parse the same frozen records used by the date preflight. The normal
      // repository can schedule decoding elsewhere on web. A sample must use
      // exactly this snapshot and must stop rather than summarize an empty scope.
      final entries = snapshot.entries();
      if ((needsDay &&
              entries.where((entry) => entry.dayKey == dayText).length != 1) ||
          (needsMonth &&
              !entries.any((entry) => entry.dayKey.startsWith(monthText))) ||
          (needsYear &&
              !entries.any((entry) => entry.date.year == month!.year))) {
        throw const FormatException('读到的原文与日期索引不一致，无法进行抽样。');
      }
      final client = await _prepareSample(snapshot);
      if (needsDay) {
        await _step('日总结', 'day', () async {
          final entry = entries.singleWhere((item) => item.dayKey == dayText);
          await DiaryAnalysisService(client: client).analyzeEntry(entry);
          final summary =
              await const EntrySummaryRepository().getSummary(entry.id);
          if (summary?.dayProposal == null) {
            throw const FormatException('日总结缺少通过校验的提案。');
          }
          return summary!.toJson();
        });
      }
      final periods = PeriodSummaryService(client: client);
      if (needsMonth) {
        await _step('月总结', 'month', () async {
          final end = DateTime(month!.year, month.month + 1, 0, 23, 59, 59);
          final archive =
              await const MemoryRepository().threads().archive(asOf: end);
          final result = await periods.buildMonthSummary(month, entries);
          return {
            ...await _periodResult(result.id, result.toJson()),
            'eligibleThreadCount': archive.length,
          };
        });
      }
      if (needsYear) {
        await _step('年总结', 'year', () async {
          final result = await periods.buildYearSummary(month!.year, entries);
          return {
            ...await _periodResult(result.id, result.toJson()),
            'evidence_certificates': await _referencedCertificates(
                result.narrativeProposals,
                asOf: result.endDate),
          };
        });
      }
      if (all) {
        await _step('画像', 'profile', () => _generateProfileSample(client));
      }
      if (mounted) setState(() => _status = '抽样已结束，可复制结果。');
    } on Object catch (error) {
      if (mounted) setState(() => _status = _errorMessage(error));
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<AiClientService> _prepareSample(_SampleStorage snapshot,
      {bool localOnly = false}) async {
    _profileClient = null;
    _profileProposals = const [];
    _selectedProposalId = null;
    _verdictNote.clear();
    await _useSessionInMemory(requireOfficial: !localOnly);
    // ignore: invalid_use_of_visible_for_testing_member
    DiaryRepository.useStorageForTesting(snapshot, alreadyMigrated: true);
    final client =
        localOnly ? const _LocalSampleClient() : const AiClientService();
    if (localOnly) {
      _results['model'] = '本地日记与线索档案';
    } else {
      final model = await client.loadConfig();
      if (model.officialModel == null) {
        throw const FormatException('当前登录下没有可用的官方 AI 模型。');
      }
      _results['model'] = model.model;
    }
    const repository = MemoryRepository();
    final memories = await repository.listMemories();
    final originals = {for (final entry in snapshot.entries()) entry.id: entry};
    _results['sourceCounts'] = {
      ...snapshot.sourceCounts,
      'legacyMemories': memories.length,
      'matchingMemoryRevisions': memories.where((memory) {
        final version = memory.sourceVersions[memory.sourceEntryId];
        return !memory.archived &&
            memory.id != 'ai-user-profile' &&
            version != null &&
            originals[memory.sourceEntryId]
                    ?.updatedAt
                    .isAtSameMomentAs(version) ==
                true;
      }).length,
    };
    await repository.threads().importVerifiedMemories(memories);
    return client;
  }

  Future<Map<String, Object?>> _generateProfileSample(
      AiClientService client) async {
    final profile = await AiUserProfileService(client: client).rebuildProfile();
    final proposals = profile.profileObservations
        .map((item) => item.proposal)
        .nonNulls
        .toList();
    if (proposals.isEmpty) {
      throw const FormatException('画像缺少通过原文和反例校验的提案。');
    }
    _profileClient = client;
    _profileProposals = proposals;
    _selectedProposalId = proposals.first.id;
    return {
      'observations':
          profile.profileObservations.map((item) => item.toJson()).toList(),
      'evidence_certificates':
          await _referencedCertificates(proposals, asOf: profile.createdAt),
    };
  }

  Future<void> _runProfileOnly() async {
    if (_running) return;
    setState(() {
      _running = true;
      _results.remove('profile');
      _results.remove('verdict');
      _status = '核对本机日记和 AI 登录';
    });
    try {
      final client =
          await _prepareSample(await _SampleStorage.readCurrentOrigin());
      await _step('画像', 'profile', () => _generateProfileSample(client));
      if (mounted) setState(() => _status = '画像试跑已结束，可复制结果或挑选一条试跑裁决。');
    } on Object catch (error) {
      if (mounted) setState(() => _status = _errorMessage(error));
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  NarrativeProposal? get _selectedProposal => _profileProposals
      .where((item) => item.id == _selectedProposalId)
      .firstOrNull;

  Future<void> _runProfileVerdict() async {
    final before = _selectedProposal;
    final client = _profileClient;
    if (_running || before == null || client == null) return;
    setState(() {
      _running = true;
      _results.remove('verdict');
      _status = '正在尝试用你的裁决重新生成画像';
    });
    try {
      final verdict = await const MemoryRepository().threads().recordVerdict(
          proposalId: before.id,
          threadIds: before.threadIds,
          proposition: before.claim,
          hypothesisKey: before.hypothesisKey,
          verdict: ProposalVerdict.overstated,
          note: _verdictNote.text);
      final result = <String, Object?>{
        'run_id': _sampleRunId('verdict'),
        'before': before.toJson(),
        'verdict_id': verdict.id,
        'verdict': verdict.toJson(),
      };
      _results['verdict'] = result;
      final profile =
          await AiUserProfileService(client: client).rebuildProfile();
      final after = profile.profileObservations
          .map((item) => item.proposal)
          .nonNulls
          .where((item) => item.id == before.id)
          .firstOrNull;
      if (after != null) result['after'] = after.toJson();
      if (mounted) {
        setState(() => _status =
            after == null ? '本次没有重新生成同一条读法，裁决仍可复制。' : '已生成同一条读法的修订版，可对照原句并复制。');
      }
    } on Object catch (error) {
      if (mounted) setState(() => _status = _errorMessage(error));
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<void> _runHollow() async {
    final question = _question.text.trim();
    if (_running || question.isEmpty) return;
    final category = NarrativeCompanionService.classify(question);
    final localOnly = category == NarrativeQuestionKind.factual ||
        category == NarrativeQuestionKind.threadState;
    setState(() {
      _running = true;
      _results.remove('hollow');
      _status = localOnly ? '核对本机日记和线索档案' : '核对本机日记和 AI 登录';
    });
    try {
      final client = await _prepareSample(
          await _SampleStorage.readCurrentOrigin(),
          localOnly: localOnly);
      await _step('树洞回答', 'hollow', () async {
        final asOf = DateTime.now();
        final answer =
            await CompanionAnswerService(client: client).answer(question);
        return {
          'question': question,
          'classified_route': category.name,
          'answer': answer.answer,
          'follow_up': answer.followUp,
          'used_fallback': answer.usedFallback,
          'sources': [
            for (final source in answer.sources)
              {
                'entry_id': source.sourceId,
                'date': source.diaryDate,
                'quote': source.originalExcerpt,
              }
          ],
          'proposals': answer.proposals.map((item) => item.toJson()).toList(),
          'trace': [
            for (final step in answer.researchSteps)
              if (_routingTrace(step.developerDetail) case final trace?) trace
          ],
          'evidence_certificates':
              await _referencedCertificates(answer.proposals, asOf: asOf),
        };
      });
      if (mounted) setState(() => _status = '树洞试跑已结束，可复制验收结果。');
    } on Object catch (error) {
      if (mounted) setState(() => _status = _errorMessage(error));
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Map<String, dynamic>? _routingTrace(String detail) {
    if (detail.isEmpty) return null;
    try {
      final parsed = jsonDecode(detail);
      return parsed is Map<String, dynamic> && parsed['route'] is String
          ? parsed
          : null;
    } on FormatException {
      return null;
    }
  }

  Future<Map<String, Object?>> _periodResult(
      String id, Map<String, dynamic> summary) async {
    final status = await const PeriodSummaryRepository().getStatus(id);
    return {
      ...summary
        ..remove('contextSourceLines')
        ..remove('contextDebugSummary'),
      if (status != null) 'status': status.toJson(),
    };
  }

  String _resultLabel(MapEntry<String, Object?> row) {
    final value = row.value;
    if (value is! Map) return '${row.key} · $value';
    if (row.key == 'day' && value['dayProposal'] != null) {
      return 'day · 候选日总结已通过原文校验';
    }
    if (row.key == 'sourceCounts') {
      return '抽样输入 · ${value['diaryRecords']} 篇日记 · '
          '${value['storedMemoryRows']} 条旧记忆记录 · '
          '索引 ${value['indexedMemoryIds']} 项 · '
          '成功读取 ${value['legacyMemories']} 条 · '
          '原文版本一致 ${value['matchingMemoryRevisions']} 条 · '
          '已有线索记录 ${value['storedThreadRows']} 条';
    }
    final status = value['status'];
    return [
      row.key,
      value['error'] ?? value['generator'] ?? '已生成',
      if (value['entryCount'] case final int count) '$count 篇日记',
      if (value['eligibleThreadCount'] case final int count) '$count 条线索',
      if (status is Map && status['message'] != null) status['message'],
    ].join(' · ');
  }

  Future<void> _showReceipt() async {
    final receipt = narrativeEvidenceCopyBlock(_results);
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('验收结果'),
        content: SizedBox(
          width: 640,
          child: TextFormField(
            initialValue: receipt,
            readOnly: true,
            minLines: 8,
            maxLines: 18,
            decoration: const InputDecoration(labelText: '验收结果原文'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<Map<String, Object?>> _referencedCertificates(
      Iterable<NarrativeProposal> proposals,
      {required DateTime asOf}) async {
    final requested = <String, Set<String>>{};
    for (final proposal in proposals) {
      for (final threadId in proposal.threadIds) {
        requested
            .putIfAbsent(threadId, () => {})
            .addAll(proposal.sources.map((item) => item.id));
      }
    }
    if (requested.isEmpty) return const {};
    // Load the complete archive as of generation: unreferenced entries still
    // determine lifecycle transitions. Only cited certificates leave the page.
    final archive =
        await const MemoryRepository().threads().archive(asOf: asOf);
    return {
      for (final thread in archive)
        if (requested[thread.id] case final refs?)
          thread.id: {
            for (final certificate in thread.chain)
              if (refs.contains(certificate.evidence.id))
                certificate.evidence.id: certificate.toJson(),
          },
    };
  }

  Future<void> _step(String title, String key,
      Future<Map<String, Object?>> Function() action) async {
    if (mounted) setState(() => _status = '正在生成$title');
    final runId = _sampleRunId(key);
    try {
      _results[key] = {'run_id': runId, ...await action()};
    } on Object catch (error) {
      _results[key] = {'run_id': runId, 'error': _errorMessage(error)};
    }
    if (mounted) setState(() {});
  }

  String _sampleRunId(String section) =>
      '$section-${DateTime.now().microsecondsSinceEpoch}';

  String _errorMessage(Object error) => switch (error) {
        FormatException(:final message) => message,
        AiClientException(:final message) => message,
        _ => '本次试跑未能完成，请检查本机应用。',
      };

  Future<void> _useSessionInMemory({required bool requireOfficial}) async {
    final values = _samplePreferences ??= await _readBrowserPreferences();
    if (requireOfficial && !values.containsKey('app.auth.session')) {
      throw const FormatException('请先在同一个 Edge 配置中的拾年登录，再回来运行抽样。');
    }
    // Keep the same live inputs for each isolated run. The repository can
    // migrate legacy preferences out of each run's mutable in-memory store.
    // ignore: invalid_use_of_visible_for_testing_member
    raw.SharedPreferences.setMockInitialValues({
      for (final item in values.entries)
        if (requireOfficial || item.key != 'app.auth.session')
          item.key: item.value,
    });
  }

  Future<Map<String, Object>> _readBrowserPreferences() async {
    final browserPrefs = await raw.SharedPreferences.getInstance();
    await browserPrefs.reload();
    final backend = browserPrefs.getString('app.backend.baseUrl');
    final encoded = browserPrefs.getString('app.auth.session') ??
        await const FlutterSecureSessionStore().read('app.auth.secureSession');
    final data = encoded == null ? null : jsonDecode(encoded);
    final session =
        data is Map<String, dynamic> ? AppAuthSession.fromJson(data) : null;
    // Credentials remain in browser memory. The isolated run does not refresh
    // the live session or persist preferences to the app's localStorage.
    return {
      for (final key in browserPrefs.getKeys().where(_SampleStorage.isAppData))
        if (browserPrefs.get(key) case final value?) key: value,
      if (session?.isValid == true)
        'app.auth.session':
            jsonEncode(session!.toJson()..remove('refreshToken')),
      if (backend != null) 'app.backend.baseUrl': backend,
    };
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selectedProposal;
    final verdictSample = _results['verdict'] as Map<String, Object?>?;
    final before = verdictSample?['before'] as Map<String, Object?>?;
    final after = verdictSample?['after'] as Map<String, Object?>?;
    return Scaffold(
      appBar: AppBar(title: const Text('拾年真实日记抽样')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: ListView(
              padding: const EdgeInsets.all(24),
              shrinkWrap: true,
              children: [
                const Text('使用当前登录生成日、月、年总结或画像。结果只保留在本页。'),
                const SizedBox(height: 16),
                TextField(
                    controller: _day,
                    enabled: !_running,
                    decoration:
                        const InputDecoration(labelText: '日记日期（YYYY-MM-DD）')),
                TextField(
                    controller: _month,
                    enabled: !_running,
                    decoration: const InputDecoration(
                        labelText: '月份（YYYY-MM，年总结取其年份）')),
                const SizedBox(height: 16),
                FilledButton(
                    onPressed: _running ? null : () => _run(_SummarySample.all),
                    child: Text(_SummarySample.all.label)),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final sample in _SummarySample.values.skip(1))
                      OutlinedButton(
                          onPressed: _running ? null : () => _run(sample),
                          child: Text(sample.label)),
                  ],
                ),
                OutlinedButton(
                    onPressed: _running ? null : _runProfileOnly,
                    child: const Text('只试跑画像')),
                if (selected != null) ...[
                  DropdownButtonFormField<String>(
                    key: ValueKey(
                        _profileProposals.map((item) => item.id).join(',')),
                    initialValue: selected.id,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: '选择要回应的侧面像'),
                    items: [
                      for (final item in _profileProposals)
                        DropdownMenuItem(
                            value: item.id,
                            child: Text(item.claim.split('\n').first,
                                maxLines: 1, overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: _running
                        ? null
                        : (value) =>
                            setState(() => _selectedProposalId = value),
                  ),
                  const SizedBox(height: 8),
                  SelectableText(selected.claim),
                  TextField(
                      controller: _verdictNote,
                      enabled: !_running,
                      maxLength: 500,
                      decoration:
                          const InputDecoration(labelText: '哪里说重了（可选）')),
                  OutlinedButton(
                      onPressed: _running ? null : _runProfileVerdict,
                      child: const Text('这条说重了，重生成对照')),
                ],
                if (before case {'claim': final String original}) ...[
                  Text('裁决前', style: Theme.of(context).textTheme.titleSmall),
                  SelectableText(original),
                ],
                if (after case {'claim': final String revised}) ...[
                  Text('裁决后', style: Theme.of(context).textTheme.titleSmall),
                  SelectableText(revised),
                ],
                const SizedBox(height: 16),
                TextField(
                    controller: _question,
                    enabled: !_running,
                    maxLength: 500,
                    decoration: const InputDecoration(labelText: '树洞测试问题')),
                OutlinedButton(
                    onPressed: _running ? null : _runHollow,
                    child: const Text('只试跑树洞')),
                if (_status.isNotEmpty)
                  Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(_status)),
                for (final row in _results.entries) Text(_resultLabel(row)),
                if (_results.isNotEmpty && !_running) ...[
                  OutlinedButton(
                    onPressed: _showReceipt,
                    child: const Text('查看验收结果'),
                  ),
                  OutlinedButton(
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(
                            text: narrativeEvidenceCopyBlock(_results)));
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('已复制验收结果')));
                        }
                      },
                      child: const Text('复制验收结果')),
                ],
              ]),
        ),
      ),
    );
  }
}

class _LocalSampleClient extends AiClientService {
  const _LocalSampleClient();

  @override
  Future<String> completeJson({
    required String systemPrompt,
    required String userPrompt,
    required int maxTokens,
    String? idempotencyKey,
    bool retryTransientFailures = true,
    bool requireJsonResponse = true,
  }) async =>
      throw const AiClientException('本次抽样仅使用本地证据', retryable: false);
}

class _SampleStorage implements DiaryStorage {
  _SampleStorage(this._records);

  final Map<String, String> _records;

  static final _appData = RegExp(
      r'^(ai\.(entrySummaries|periodSummaries|periodSummaryStatuses|feedback|profilePreferences|relationshipMergeHistory|officialModel)\b|diary\.insights\.|memory\.entries\.)');

  static bool isAppData(String key) => _appData.hasMatch(key);

  Map<String, int> get sourceCounts {
    const memoryPrefix = 'memory.entries.';
    final memoryIndex = 'preferences.v1.${cloudKey('${memoryPrefix}index')}';
    final index = jsonDecode(_records[memoryIndex] ?? 'null');
    return {
      'diaryRecords': diaryEntryChanges(_records).length,
      'storedMemoryRows': _records.keys.where((key) {
        const prefix = 'preferences.v1.';
        return key != memoryIndex &&
            key.startsWith(prefix) &&
            cloudName(key.substring(prefix.length)).startsWith(memoryPrefix);
      }).length,
      'indexedMemoryIds': index is List ? index.length : 0,
      'storedThreadRows': _records.keys
          .where(
              (key) => key.startsWith('${narrativeArchivePrefix}observations.'))
          .length,
    };
  }

  List<DiaryEntry> entries() => [
        for (final row in diaryEntryChanges(_records))
          if (row.value case final value?)
            DiaryEntry.fromJson(jsonDecode(value) as Map<String, dynamic>),
      ];

  static Future<_SampleStorage> readCurrentOrigin() async {
    final source = await openDiaryStorage();
    final keys = <String>{};
    for (final prefix in [
      'diary.entries.',
      'memory.threads.',
      'preferences.v1.'
    ]) {
      keys.addAll(await source.keysWithPrefix(prefix));
    }
    final allowed = keys.where((key) =>
        !key.startsWith('preferences.v1.') ||
        isAppData(cloudName(key.substring('preferences.v1.'.length))));
    final selected = allowed.toList();
    final rows = <String, String>{};
    for (var offset = 0; offset < selected.length; offset += 64) {
      rows.addAll(await source.readMany(selected.skip(offset).take(64)));
    }
    return _SampleStorage(rows);
  }

  @override
  Future<String?> read(String key) async => _records[key];

  @override
  Future<Map<String, String>> readMany(Iterable<String> keys) async => {
        for (final key in keys)
          if (_records[key] case final value?) key: value,
      };

  @override
  Future<List<String>> keysWithPrefix(String prefix) async =>
      _records.keys.where((key) => key.startsWith(prefix)).toList();

  @override
  Future<void> write(Map<String, String?> changes) async {
    await compareAndWrite({}, changes);
  }

  @override
  Future<bool> compareAndWrite(
      Map<String, String?> expected, Map<String, String?> changes) async {
    if (expected.entries.any((entry) => _records[entry.key] != entry.value)) {
      return false;
    }
    changes.forEach((key, value) =>
        value == null ? _records.remove(key) : _records[key] = value);
    return true;
  }

  @override
  Future<Map<String, String>> dates(String start, String end) async => {
        for (final item in diaryDateChanges(_records).entries)
          if (item.value case final day?
              when day.compareTo(start) >= 0 && day.compareTo(end) < 0)
            item.key: day,
      };
}
