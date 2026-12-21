import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_theme.dart';
import '../../../data/models/memory_entry.dart';
import '../../../data/models/narrative_thread.dart';
import '../../../data/repositories/developer_settings_repository.dart';
import '../../../data/repositories/memory_repository.dart';
import '../../../data/utils/ai_source_formatter.dart';
import '../../diary/presentation/diary_preview_dialog.dart';

class _MemoryThreadCard extends StatelessWidget {
  const _MemoryThreadCard({required this.thread, required this.onEnd});
  final NarrativeThread thread;
  final VoidCallback onEnd;
  static const _stages = {
    ThreadStage.seed: '首次写到',
    ThreadStage.active: '持续记录',
    ThreadStage.turning: '出现转折',
    ThreadStage.dormant: '近期沉寂',
    ThreadStage.echo: '再次写到',
    ThreadStage.ended: '已结束',
  };

  @override
  Widget build(BuildContext context) => ExpansionTile(
        key: PageStorageKey(thread.id),
        title: Text(thread.name),
        subtitle: Text(
            '${_stages[thread.stage]} · 最近写到 ${thread.lastSeen.toIso8601String().substring(0, 10)}'),
        children: [
          if (thread.tension case final tension?) Text(tension),
          for (final certificate in thread.chain.reversed)
            DiaryPreviewLink(
              entryId: certificate.evidence.entryId,
              title: certificate.evidence.quote,
            ),
          TextButton(
              onPressed: onEnd,
              child: Text(thread.manuallyEnded ? '撤销手动结束' : '标记线索结束')),
        ],
      );
}

class MemoryManagementPage extends StatefulWidget {
  const MemoryManagementPage({super.key});

  @override
  State<MemoryManagementPage> createState() => _MemoryManagementPageState();
}

class _MemoryManagementPageState extends State<MemoryManagementPage> {
  final _repository = const MemoryRepository();
  final _developerSettings = const DeveloperSettingsRepository();
  late final Future<bool> _developerModeFuture =
      _developerSettings.isDeveloperModeEnabled();
  List<MemoryEntry> _memories = const [];
  List<NarrativeThread> _threads = const [];
  Map<String, MemorySourceStatus> _sourceStatuses = const {};
  Map<String, String> _mergeGroups = const {};
  Object? _loadError;
  bool _loadingInitial = true;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _loadMemories(showLoading: true);
  }

  Future<void> _loadMemories({bool showLoading = false}) async {
    final generation = ++_loadGeneration;
    if (showLoading) {
      setState(() {
        _loadingInitial = true;
        _loadError = null;
      });
    }
    try {
      final memories = await _repository.listMemories();
      final statuses = await _repository.sourceStatuses(memories);
      final archive = _repository.threads();
      await archive.importVerifiedMemories(memories.where(
          (memory) => statuses[memory.id] != MemorySourceStatus.needsReview));
      final threads = await archive.archive(asOf: DateTime.now());
      final groups = await _repository.activeMergeGroups(memories
          .where(
              (memory) => statuses[memory.id] != MemorySourceStatus.needsReview)
          .toList());
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _memories = memories;
        _threads = threads;
        _sourceStatuses = statuses;
        _mergeGroups = groups;
        _loadError = null;
        _loadingInitial = false;
      });
    } catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _loadError = error;
        _loadingInitial = false;
      });
    }
  }

  Future<void> _delete(MemoryEntry memory) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除这条记忆？'),
        content: const Text('删除后，AI 后续不会再主动引用这条长期记忆。原始日记不会被删除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _repository.deleteMemory(memory.id);
    if (!mounted) return;
    await _loadMemories();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('已删除记忆')));
  }

  Future<void> _toggleArchive(MemoryEntry memory) async {
    await _repository.archiveMemory(memory.id, archived: !memory.archived);
    if (!mounted) return;
    await _loadMemories();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(memory.archived ? '已恢复记忆' : '已归档记忆'),
    ));
  }

  Future<void> _correct(MemoryEntry memory) async {
    final corrected = await showDialog<String>(
      context: context,
      builder: (context) => _MemoryCorrectionDialog(memory: memory),
    );
    if (corrected == null) return;
    await _repository.correctSummary(id: memory.id, summary: corrected);
    if (!mounted) return;
    await _loadMemories();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('已修正记忆')));
  }

  bool _canMerge(MemoryEntry memory) =>
      memory.id != 'ai-user-profile' &&
      !memory.archived &&
      memory.allSourceEntryIds.isNotEmpty &&
      _sourceStatuses[memory.id] != MemorySourceStatus.needsReview &&
      !_mergeGroups.containsKey(memory.id) &&
      !_mergeGroups.containsValue(memory.id);

  Future<void> _merge(MemoryEntry memory) async {
    final candidates = _repository.suggestMergeCandidates(memory,
        _memories.where((item) => item.id != memory.id && _canMerge(item)));
    final selected = await showDialog<MemoryEntry>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('选择相似记忆'),
        content: SizedBox(
          width: 440,
          height: MediaQuery.sizeOf(context).height * 0.45,
          child: candidates.isEmpty
              ? const Text('暂无可合并的记忆')
              : ListView.builder(
                  itemCount: candidates.length,
                  itemBuilder: (context, index) {
                    final item = candidates[index];
                    return ListTile(
                      title: Text(item.title),
                      subtitle: Text(item.summary,
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                      onTap: () => Navigator.of(context).pop(item),
                    );
                  },
                ),
        ),
      ),
    );
    if (selected == null || !mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('一起召回这两条记忆？'),
        content: SingleChildScrollView(
            child: Text(
                '${memory.summary}\n\n${selected.summary}\n\n原文和两条记忆都会保留，可随时撤销。')),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('合并召回')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final success = await _repository.mergeMemories(memory, selected);
    if (!mounted) return;
    await _loadMemories();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(success ? '已合并召回' : '来源或记忆已有变化，请重新选择')));
    }
  }

  Future<void> _undoMerge(String group) async {
    await _repository.undoMemoryMerge(group);
    if (mounted) await _loadMemories();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('线索档案')),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    final empty = _memories.isEmpty && _threads.isEmpty;
    if (_loadingInitial && empty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_loadError != null && empty) {
      return Center(
        child: FilledButton.icon(
          onPressed: () => _loadMemories(showLoading: true),
          icon: const Icon(Icons.refresh),
          label: const Text('加载失败，点击重试'),
        ),
      );
    }
    if (empty) return const _EmptyMemoryState();
    return FutureBuilder<bool>(
      future: _developerModeFuture,
      builder: (context, developerSnapshot) {
        final developerMode = developerSnapshot.data ?? false;
        return RefreshIndicator(
          onRefresh: _loadMemories,
          child: ListView.separated(
            key: const PageStorageKey('memory-management-list'),
            padding: const EdgeInsets.all(20),
            itemCount: _threads.isEmpty
                ? _memories.length
                : _threads.length + (_memories.isEmpty ? 0 : 1),
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (context, index) {
              if (index < _threads.length) {
                final thread = _threads[index];
                return _MemoryThreadCard(
                    thread: thread,
                    onEnd: () async {
                      final archive = _repository.threads();
                      if (thread.manuallyEnded) {
                        await archive.clearEnding(thread.id);
                      } else {
                        await archive.markEnded(thread.id, DateTime.now());
                      }
                      if (mounted) await _loadMemories();
                    });
              }
              if (_threads.isNotEmpty) {
                return ExpansionTile(
                  key: const PageStorageKey('legacy-ai-memories'),
                  title: const Text('早期整理'),
                  subtitle: Text('${_memories.length} 条，可回看原有整理'),
                  children: [
                    for (final memory in _memories)
                      _legacyCard(memory, developerMode),
                  ],
                );
              }
              return _legacyCard(_memories[index], developerMode);
            },
          ),
        );
      },
    );
  }

  Widget _legacyCard(MemoryEntry memory, bool developerMode) {
    final group = _mergeGroups.containsKey(memory.id)
        ? memory.id
        : _mergeGroups.entries
            .where((item) => item.value == memory.id)
            .firstOrNull
            ?.key;
    return _MemoryCard(
      memory: memory,
      sourceStatus: _sourceStatuses[memory.id],
      developerMode: developerMode,
      onDelete: () => _delete(memory),
      onToggleArchive: () => _toggleArchive(memory),
      onCorrect: () => _correct(memory),
      onToggleImportant: () async {
        await _repository.markImportant(memory.id,
            important: !memory.userImportant);
        if (mounted) await _loadMemories();
      },
      onMerge: _canMerge(memory) ? () => _merge(memory) : null,
      onUndoMerge: group == null ? null : () => _undoMerge(group),
    );
  }
}

class _EmptyMemoryState extends StatelessWidget {
  const _EmptyMemoryState();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.psychology_alt_outlined, size: 48),
            SizedBox(height: 16),
            Text('暂无长期记忆'),
          ],
        ),
      ),
    );
  }
}

class _MemoryCard extends StatelessWidget {
  const _MemoryCard({
    required this.memory,
    required this.sourceStatus,
    required this.developerMode,
    required this.onDelete,
    required this.onToggleArchive,
    required this.onCorrect,
    required this.onToggleImportant,
    this.onMerge,
    this.onUndoMerge,
  });

  final MemoryEntry memory;
  final MemorySourceStatus? sourceStatus;
  final bool developerMode;
  final VoidCallback onDelete;
  final VoidCallback onToggleArchive;
  final VoidCallback onCorrect;
  final VoidCallback onToggleImportant;
  final VoidCallback? onMerge;
  final VoidCallback? onUndoMerge;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final chips = [
      if (memory.emotion.isNotEmpty) memory.emotion,
      ...memory.keywords,
      ...memory.people,
      ...memory.tags,
    ];

    return Card(
      elevation: theme.cardTheme.elevation ?? 0,
      color: theme.cardTheme.color,
      shape: theme.cardTheme.shape,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(memory.title,
                          style: const TextStyle(
                              fontSize: 17, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      Text(_dateLabel(memory.date),
                          style: theme.textTheme.bodySmall),
                    ],
                  ),
                ),
                PopupMenuButton<_MemoryAction>(
                  tooltip: '记忆操作',
                  onSelected: (action) {
                    switch (action) {
                      case _MemoryAction.archive:
                        onToggleArchive();
                      case _MemoryAction.correct:
                        onCorrect();
                      case _MemoryAction.delete:
                        onDelete();
                      case _MemoryAction.merge:
                        onMerge?.call();
                      case _MemoryAction.undoMerge:
                        onUndoMerge?.call();
                      case _MemoryAction.important:
                        onToggleImportant();
                    }
                  },
                  itemBuilder: (context) => [
                    PopupMenuItem(
                      value: _MemoryAction.archive,
                      child: Text(memory.archived ? '恢复引用' : '归档'),
                    ),
                    const PopupMenuItem(
                      value: _MemoryAction.correct,
                      child: Text('修正'),
                    ),
                    PopupMenuItem(
                      value: _MemoryAction.important,
                      child: Text(memory.userImportant ? '取消重要标记' : '标为重要'),
                    ),
                    if (onMerge != null)
                      const PopupMenuItem(
                          value: _MemoryAction.merge, child: Text('与相似记忆合并')),
                    if (onUndoMerge != null)
                      const PopupMenuItem(
                          value: _MemoryAction.undoMerge, child: Text('撤销合并')),
                    const PopupMenuItem(
                      value: _MemoryAction.delete,
                      child: Text('删除'),
                    ),
                  ],
                  icon: const Icon(Icons.more_horiz),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(memory.summary),
            if (memory.sourceEntryId.isNotEmpty)
              DiaryPreviewLink(entryId: memory.sourceEntryId, title: '查看来源日记'),
            if (memory.conflictSources.isNotEmpty)
              ExpansionTile(
                key: PageStorageKey(('memory-conflicts', memory.id)),
                tilePadding: EdgeInsets.zero,
                title: const Text('待核对的新记录'),
                children: [
                  for (final (index, id) in memory.conflictSources.keys.indexed)
                    DiaryPreviewLink(entryId: id, title: '查看新记录 ${index + 1}'),
                ],
              ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: developerMode
                  ? _developerMetricChips(memory)
                  : _userStatusChips(memory),
            ),
            if (chips.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final chip in chips.take(12)) Chip(label: Text(chip)),
                ],
              ),
            ],
            if (developerMode) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Text('调试信息', style: theme.textTheme.labelLarge),
                  ),
                  TextButton.icon(
                    onPressed: () => _copyAudit(context),
                    icon: const Icon(Icons.copy_all_outlined),
                    label: const Text('复制审计'),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(formatAiSourceId('memory', memory.id),
                  style: theme.textTheme.bodySmall),
              Text('sourceEntry:${memory.sourceEntryId}',
                  style: theme.textTheme.bodySmall),
              Text('updatedAt:${memory.updatedAt.toIso8601String()}',
                  style: theme.textTheme.bodySmall),
              Text(
                  'lastReferencedAt:${memory.lastReferencedAt.toIso8601String()}',
                  style: theme.textTheme.bodySmall),
              if (memory.allSourceEntryIds.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text('证据来源', style: theme.textTheme.labelLarge),
                const SizedBox(height: 4),
                for (final id in memory.allSourceEntryIds.take(8))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Text('entry:$id', style: theme.textTheme.bodySmall),
                  ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  String _dateLabel(DateTime date) => '${date.year}年${date.month}月${date.day}日';

  List<Widget> _userStatusChips(MemoryEntry memory) {
    return [
      _MetricChip(label: '来自 ${memory.allSourceEntryIds.length} 篇日记'),
      if (memory.userImportant) const _MetricChip(label: '你标为重要'),
      if (onUndoMerge != null) const _MetricChip(label: '已合并召回'),
      if (sourceStatus == MemorySourceStatus.needsReview)
        const _MetricChip(label: '来源有变化，待复核'),
      if (sourceStatus == MemorySourceStatus.unverified)
        const _MetricChip(label: '来源版本待核对'),
      if (memory.archived)
        const _MetricChip(label: '已归档')
      else if (memory.confidence < 0.2)
        const _MetricChip(label: '低置信')
      else if (memory.confidence >= 0.7)
        const _MetricChip(label: '较稳定')
      else
        const _MetricChip(label: '形成中'),
    ];
  }

  List<Widget> _developerMetricChips(MemoryEntry memory) {
    return [
      _MetricChip(label: '重要度 ${memory.importance.toStringAsFixed(2)}'),
      _MetricChip(label: '置信度 ${memory.confidence.toStringAsFixed(2)}'),
      _MetricChip(label: '证据 ${memory.allSourceEntryIds.length} 篇'),
      _MetricChip(label: '引用 ${memory.referenceCount}'),
      if (memory.decay > 0)
        _MetricChip(label: '衰减 ${memory.decay.toStringAsFixed(2)}'),
      if (memory.archived) const _MetricChip(label: '已归档'),
    ];
  }

  Future<void> _copyAudit(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: _auditText()));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制记忆审计')),
    );
  }

  String _auditText() {
    final lines = <String>[
      '# Memory Audit',
      'id=${memory.id}',
      'source=${formatAiSourceId('memory', memory.id)}',
      'sourceEntry=${memory.sourceEntryId}',
      'date=${memory.date.toIso8601String()}',
      'createdAt=${memory.createdAt.toIso8601String()}',
      'updatedAt=${memory.updatedAt.toIso8601String()}',
      'lastReferencedAt=${memory.lastReferencedAt.toIso8601String()}',
      'archived=${memory.archived}',
      'importance=${memory.importance.toStringAsFixed(3)}',
      'confidence=${memory.confidence.toStringAsFixed(3)}',
      'referenceCount=${memory.referenceCount}',
      'decay=${memory.decay.toStringAsFixed(3)}',
      '',
      'summary=${memory.summary}',
      if (memory.emotion.isNotEmpty) 'emotion=${memory.emotion}',
      if (memory.keywords.isNotEmpty) 'keywords=${memory.keywords.join(', ')}',
      if (memory.people.isNotEmpty) 'people=${memory.people.join(', ')}',
      if (memory.tags.isNotEmpty) 'tags=${memory.tags.join(', ')}',
      '',
      'evidenceEntries:',
      for (final id in memory.allSourceEntryIds) '- entry:$id',
    ];
    return lines.join('\n');
  }
}

class _MetricChip extends StatelessWidget {
  const _MetricChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final shinen = theme.shinenColors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: switch (shinen.chipStyle) {
          ShinenChipStyle.outline ||
          ShinenChipStyle.ghost =>
            Colors.transparent,
          ShinenChipStyle.softFill =>
            theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
          ShinenChipStyle.tinted =>
            theme.colorScheme.primary.withValues(alpha: 0.1),
        },
        borderRadius: BorderRadius.circular(
          shinen.chipStyle == ShinenChipStyle.softFill ? 8 : 999,
        ),
        border: Border.all(
          color: shinen.chipStyle == ShinenChipStyle.ghost
              ? Colors.transparent
              : theme.colorScheme.outlineVariant,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Text(label, style: theme.textTheme.labelSmall),
      ),
    );
  }
}

class _MemoryCorrectionDialog extends StatefulWidget {
  const _MemoryCorrectionDialog({required this.memory});

  final MemoryEntry memory;

  @override
  State<_MemoryCorrectionDialog> createState() =>
      _MemoryCorrectionDialogState();
}

class _MemoryCorrectionDialogState extends State<_MemoryCorrectionDialog> {
  late final _controller = TextEditingController(text: widget.memory.summary);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    final value = _controller.text.trim();
    if (value.isEmpty) return;
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('修正记忆'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        minLines: 4,
        maxLines: 8,
        decoration: const InputDecoration(
          labelText: '更准确的记忆摘要',
          border: OutlineInputBorder(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

enum _MemoryAction { archive, correct, delete, merge, undoMerge, important }
