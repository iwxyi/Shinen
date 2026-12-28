import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import '../../../core/theme/scene_paper.dart';
import '../../../core/theme/theme_engine.dart';
import '../../../core/theme/conversation_views.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:trace_stone/data/repositories/sync_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/simple_markdown_text.dart';
import '../../../data/models/companion_answer.dart';
import '../../../data/models/diary_entry.dart';
import '../../../data/models/narrative_proposal.dart';
import '../../../data/repositories/developer_settings_repository.dart';
import '../../../data/repositories/diary_change_bus.dart';
import '../../../data/repositories/diary_repository.dart';
import '../../../data/repositories/memory_repository.dart';
import '../../../data/services/companion_answer_service.dart';
import '../../../data/services/ai_client_service.dart';
import '../../../data/utils/ai_source_formatter.dart';
import '../../diary/presentation/diary_preview_dialog.dart';

class CompanionPage extends StatefulWidget {
  const CompanionPage({
    super.key,
    this.initialQuestion,
    this.initialDraft,
    this.draftDiaryIds = const [],
    this.answerService,
    this.developerModeFuture,
  });

  final String? initialQuestion;
  final String? initialDraft;
  final List<String> draftDiaryIds;
  final CompanionAnswerService? answerService;
  final Future<bool>? developerModeFuture;

  @override
  State<CompanionPage> createState() => _CompanionPageState();
}

class _CompanionPageState extends State<CompanionPage> {
  final _controller = TextEditingController();
  final _composerFocus = FocusNode();
  final _scrollController = ScrollController();
  final _listKey = GlobalKey();
  late final CompanionAnswerService _service =
      widget.answerService ?? const CompanionAnswerService();
  late final Future<bool> _developerModeFuture = widget.developerModeFuture ??
      const DeveloperSettingsRepository().isDeveloperModeEnabled();
  final _messages = <_ChatMessage>[];
  Future<Set<String>>? _evidenceReview;
  final _messageKeys = <GlobalKey>[];
  final _arrivingMessages = <GlobalKey>{};
  bool _isSending = false;
  bool _isUserScrolling = false;
  bool _autoScrollCancelledByUser = false;
  static const _historyPrefix = 'companion.history.';
  static const _activeChatKey = 'companion.history';
  bool _restoringChat = true;
  String? _chatId;
  String _title = '';
  List<String> _draftDiaryIds = const [];
  bool _isContextualDraft = false;
  String? _lastStarter;

  void _reviewSavedEvidence() {
    final proposals = _messages.expand((message) => message.proposals).toList();
    if (proposals.isEmpty && _evidenceReview == null) return;
    setState(() {
      _evidenceReview =
          proposals.isEmpty ? null : _findStaleProposals(proposals);
    });
  }

  Future<Set<String>> _findStaleProposals(
      List<NarrativeProposal> proposals) async {
    const diaries = DiaryRepository();
    final ids = proposals
        .expand((item) => item.sources.map((source) => source.entryId))
        .toSet();
    final entries = {
      for (final entry in await diaries.getEntriesByIds(ids)) entry.id: entry,
    };
    final replaced = await const MemoryRepository()
        .threads()
        .proposalsWithReplacedEvidence(proposals, asOf: DateTime.now());
    return {
      ...replaced,
      for (final item in proposals)
        if (item.sources
            .any((source) => !source.matches(entries[source.entryId])))
          item.id,
    };
  }

  Future<void> _saveChat() async {
    final id = _chatId;
    if (id == null) return;
    final value = jsonEncode({
      'title': _title,
      'updated': DateTime.now().millisecondsSinceEpoch,
      'messages': [
        for (final message in _messages.skip(1))
          if (!message.isPending) message.toJson(),
      ],
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!await prefs.setString('$_historyPrefix$id', value)) {
        throw StateError('无法保存会话');
      }
      await prefs.setString(_activeChatKey, id);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('聊天记录保存失败')),
        );
      }
    }
  }

  Future<void> _generateTitle(String id, String question) async {
    try {
      final raw = await const AiClientService().completeJson(
        systemPrompt: '根据用户提问生成不超过 20 字的聊天标题。只返回 JSON，字段为 title。',
        userPrompt: question,
        maxTokens: 100,
      );
      final data = jsonDecode(raw);
      final title = data is Map ? data['title'] : null;
      if (title is! String || title.trim().isEmpty) return;
      final prefs = await SharedPreferences.getInstance();
      final key = '$_historyPrefix$id';
      final stored = prefs.getString(key);
      if (stored == null) return;
      final chat = jsonDecode(stored) as Map<String, dynamic>;
      final name = String.fromCharCodes(title.trim().runes.take(30));
      chat['title'] = name;
      if (_chatId == id) _title = name;
      await prefs.setString(key, jsonEncode(chat));
    } catch (_) {
      // The first question remains the title.
    }
  }

  void _openChat(String? id, String title, List<_ChatMessage> messages) {
    setState(() {
      _chatId = id;
      _restoringChat = false;
      _title = title;
      _controller.clear();
      _draftDiaryIds = const [];
      _isContextualDraft = false;
      _lastStarter = null;
      _messages.removeRange(1, _messages.length);
      _messageKeys.removeRange(1, _messageKeys.length);
      _arrivingMessages.clear();
      for (final message in messages) {
        _addMessage(message);
      }
      _isUserScrolling = false;
      _autoScrollCancelledByUser = false;
    });
    _reviewSavedEvidence();
    _scrollWithUserAnchor(userIndex: _messages.length - 1, force: true);
  }

  Future<void> _selectChat(
      String? id, String title, List<_ChatMessage> messages) async {
    _openChat(id, title, messages);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_activeChatKey, id ?? '');
  }

  Future<void> _restoreChat() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final active = prefs.getString(_activeChatKey);
      var updated = -1;
      String? id;
      var title = '';
      var messages = <_ChatMessage>[];
      final keys = active == null
          ? prefs.getKeys().where((key) => key.startsWith(_historyPrefix))
          : [if (active.isNotEmpty) '$_historyPrefix$active'];
      for (final key in keys) {
        try {
          final data =
              jsonDecode(prefs.getString(key)!) as Map<String, dynamic>;
          final timestamp = data['updated'] as int;
          if (timestamp <= updated) continue;
          final entries = (data['messages'] as List)
              .cast<Map<String, dynamic>>()
              .map(_ChatMessage.fromJson)
              .toList();
          title = data['title'] as String;
          id = key.substring(_historyPrefix.length);
          messages = entries;
          updated = timestamp;
        } catch (_) {
          continue;
        }
      }
      if (mounted && id != null) _openChat(id, title, messages);
    } finally {
      if (mounted && _restoringChat) {
        setState(() => _restoringChat = false);
      }
    }
  }

  Future<void> _showHistory() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted || _isSending) return;
    final chats = <({
      String key,
      String title,
      int updated,
      List<_ChatMessage> messages
    })>[];
    for (final key
        in prefs.getKeys().where((key) => key.startsWith(_historyPrefix))) {
      try {
        final data = jsonDecode(prefs.getString(key)!) as Map<String, dynamic>;
        chats.add((
          key: key,
          title: data['title'] as String,
          updated: data['updated'] as int,
          messages: (data['messages'] as List)
              .cast<Map<String, dynamic>>()
              .map(_ChatMessage.fromJson)
              .toList(),
        ));
      } catch (_) {
        continue;
      }
    }
    chats.sort((a, b) => b.updated.compareTo(a.updated));
    await showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (dialogContext, update) => AlertDialog(
          title: const Text('聊天历史'),
          content: SizedBox(
            width: 360,
            height: chats.isEmpty ? 48 : 280,
            child: chats.isEmpty
                ? const Center(child: Text('暂无聊天记录'))
                : ListView.builder(
                    itemCount: chats.length,
                    itemBuilder: (context, index) {
                      final chat = chats[index];
                      return ListTile(
                        title: Text(chat.title,
                            maxLines: 2, overflow: TextOverflow.ellipsis),
                        onTap: () {
                          Navigator.of(dialogContext).pop();
                          _selectChat(chat.key.substring(_historyPrefix.length),
                              chat.title, chat.messages);
                        },
                        trailing: IconButton(
                          tooltip: '删除会话',
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () async {
                            if (!await prefs.remove(chat.key)) return;
                            if (mounted &&
                                _chatId ==
                                    chat.key.substring(_historyPrefix.length)) {
                              await _selectChat(null, '', const []);
                            }
                            if (dialogContext.mounted)
                              update(() => chats.remove(chat));
                          },
                        ),
                      );
                    },
                  ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('关闭')),
          ],
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    DiaryChangeBus.syncVersion.addListener(_reviewSavedEvidence);
    _addMessage(const _ChatMessage.assistant(
      text: '',
    ));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_initializeChat());
    });
  }

  Future<void> _initializeChat() async {
    final draft = widget.initialDraft?.trim();
    if (draft != null && draft.isNotEmpty) {
      setState(() {
        _restoringChat = false;
        _isContextualDraft = true;
        _draftDiaryIds = widget.draftDiaryIds
            .where((id) => id.isNotEmpty)
            .toSet()
            .take(2)
            .toList();
      });
      _setDraftText(draft);
      return;
    }
    await _restoreChat();
    final question = widget.initialQuestion?.trim();
    if (!mounted || question == null || question.isEmpty) return;
    _controller.text = question;
    await _send();
  }

  @override
  void dispose() {
    DiaryChangeBus.syncVersion.removeListener(_reviewSavedEvidence);
    _controller.dispose();
    _composerFocus.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _controller.text.trim();
    if (text.isEmpty || _isSending || _restoringChat) return;
    final diaryIds = _draftDiaryIds;
    final isNew = _chatId == null;
    if (isNew) {
      _chatId = const Uuid().v4();
      _title = text;
    }
    late final int userIndex;
    setState(() {
      _autoScrollCancelledByUser = false;
      _addMessage(_ChatMessage.user(text: text), animate: true);
      userIndex = _messages.length - 1;
      _addMessage(
        const _ChatMessage.assistant(
          text: '理解问题',
          isPending: true,
          researchSteps: [],
        ),
        animate: true,
      );
      _isSending = true;
      _controller.clear();
      _draftDiaryIds = const [];
      _lastStarter = null;
    });
    _scrollWithUserAnchor(userIndex: userIndex, force: true);
    final progressIndex = _messages.length - 1;
    final researchSteps = <CompanionResearchStep>[];
    await _saveChat();
    if (!mounted) return;
    try {
      void onProgress(CompanionResearchStep step) {
        if (!mounted) return;
        researchSteps.add(step);
        setState(() {
          _messages[progressIndex] = _ChatMessage.assistant(
            text: _publicStatusFor(step),
            isPending: true,
            thinkingHints: _publicHintsFor(step),
            researchSteps: List.unmodifiable(researchSteps),
          );
        });
        _scrollWithUserAnchor(userIndex: userIndex);
      }

      final answer = widget.answerService != null && diaryIds.isEmpty
          ? await _service.answer(text, onProgress: onProgress)
          : await _service.answerInConversation(
              text,
              startingDiaryIds: diaryIds,
              priorThreadIds: userIndex > 1 &&
                      !_messages[userIndex - 1].isUser &&
                      !_messages[userIndex - 1].isError
                  ? _messages[userIndex - 1].verifiedThreadIds
                  : const [],
              priorThreadContext:
                  userIndex > 1 ? _messages[userIndex - 1].threadContext : null,
              history: [
                for (final message in _messages.getRange(1, userIndex))
                  if (!message.isError)
                    (
                      role: message.isUser ? 'user' : 'assistant',
                      text: message.text,
                    ),
              ],
              onProgress: onProgress,
            );
      if (!mounted) return;
      setState(() {
        _messages[progressIndex] = _ChatMessage.assistant(
          text: answer.answer,
          followUp: answer.followUp,
          sources: answer.sources,
          interpretations: answer.interpretations,
          proposals: answer.proposals,
          threadIds: answer.threadIds,
          threadContext: answer.threadContext,
          usedFallback: answer.usedFallback,
          researchSteps: answer.researchSteps,
        );
      });
      _reviewSavedEvidence();
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _messages[progressIndex] = _ChatMessage.assistant(
          text: '暂时没有整理成功：$error',
          isError: true,
          researchSteps: List.unmodifiable(researchSteps),
        );
      });
    }
    await _saveChat();
    if (!mounted) return;
    setState(() => _isSending = false);
    if (isNew && widget.answerService == null) {
      final id = _chatId;
      if (id != null) unawaited(_generateTitle(id, text));
    }
    _scrollWithUserAnchor(userIndex: userIndex);
  }

  void _setDraftText(String text) {
    _controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void _startDraft(String starter) {
    final current = _controller.text.trimRight();
    if (_lastStarter == starter && _controller.text == starter) {
      _composerFocus.requestFocus();
      return;
    }
    final text = current.isEmpty || _controller.text == _lastStarter
        ? starter
        : '$current\n\n$starter';
    _lastStarter = starter;
    _setDraftText(text);
    _composerFocus.requestFocus();
  }

  void _addMessage(_ChatMessage message, {bool animate = false}) {
    final key = GlobalKey();
    _messages.add(message);
    _messageKeys.add(key);
    if (animate && !MediaQuery.disableAnimationsOf(context)) {
      _arrivingMessages.add(key);
    }
  }

  String _publicStatusFor(CompanionResearchStep step) {
    final title = step.title;
    if (title.contains('理解问题')) return '理解问题';
    if (title.contains('检索基础资料')) return '查找相关记录';
    if (title.contains('规划研究路径')) return '整理分析路径';
    if (title.startsWith('研究第')) return '补充线索';
    if (title.startsWith('整理')) return '整理线索';
    if (title.contains('AI 判断下一步')) return '判断资料是否足够';
    if (title.contains('评估证据覆盖')) return '核对线索';
    if (title.contains('生成回答')) return '生成回答';
    return title.trim().isEmpty ? '整理中' : title;
  }

  List<String> _publicHintsFor(CompanionResearchStep step) {
    final hints = <String>[];
    void add(String value) {
      final normalized = value.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (normalized.length < 2) return;
      if (normalized.contains('=') || normalized.contains('：')) return;
      if (normalized.contains('候选资料') || normalized.contains('证据')) return;
      final clipped = normalized.length <= 12
          ? normalized
          : '${normalized.substring(0, 11)}…';
      if (!hints.contains(clipped)) hints.add(clipped);
    }

    if (step.evidence.isNotEmpty) {
      for (final item in step.evidence) {
        add(item.title);
        if (hints.length >= 4) return hints;
      }
    }
    for (final part in step.detail.split(RegExp(r'[；;，,、\n]'))) {
      add(part);
      if (hints.length >= 4) break;
    }
    return hints;
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (notification is UserScrollNotification) {
      _isUserScrolling = notification.direction != ScrollDirection.idle;
      if (_isUserScrolling && !_isNearBottom()) {
        final lastUserTop = _lastUserTopInViewport();
        if (lastUserTop == null || lastUserTop >= -8) {
          _autoScrollCancelledByUser = true;
        }
      }
      if (_isNearBottom()) _autoScrollCancelledByUser = false;
    } else if (notification is ScrollEndNotification) {
      _isUserScrolling = false;
      if (_isNearBottom()) _autoScrollCancelledByUser = false;
    }
    return false;
  }

  void _scrollWithUserAnchor({
    required int userIndex,
    bool force = false,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      if (!force && _isUserScrolling) return;
      final userTop = _messageTopInViewport(userIndex);
      final pinnedAtTop = userTop != null && userTop.abs() <= 10;
      final passedTop = userTop != null && userTop < -10;
      if (!force) {
        if (_autoScrollCancelledByUser && !passedTop) return;
        if (pinnedAtTop) return;
      }
      final position = _scrollController.position;
      if (!position.hasContentDimensions || !position.hasPixels) return;
      position.animateTo(
        position.maxScrollExtent,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutQuart,
      );
    });
  }

  bool _isNearBottom() {
    if (!_scrollController.hasClients) return true;
    final position = _scrollController.position;
    if (!position.hasContentDimensions || !position.hasPixels) return true;
    return (position.maxScrollExtent - position.pixels) <= 28;
  }

  double? _lastUserTopInViewport() {
    for (var index = _messages.length - 1; index >= 0; index--) {
      if (_messages[index].isUser) return _messageTopInViewport(index);
    }
    return null;
  }

  double? _messageTopInViewport(int index) {
    if (index < 0 || index >= _messageKeys.length) return null;
    final listContext = _listKey.currentContext;
    final itemContext = _messageKeys[index].currentContext;
    if (listContext == null || itemContext == null) return null;
    final listBox = listContext.findRenderObject();
    final itemBox = itemContext.findRenderObject();
    if (listBox is! RenderBox || itemBox is! RenderBox) return null;
    final listTop = listBox.localToGlobal(Offset.zero).dy;
    final itemTop = itemBox.localToGlobal(Offset.zero).dy;
    return itemTop - listTop;
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: AppConstants.diaryPageMaxWidth,
        ),
        child: _buildConversation(context),
      ),
    );
  }

  Widget _buildConversation(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 20,
        actionsPadding: const EdgeInsets.only(right: 12),
        title: Text(ThemeLayout.of(context).chat == ChatLayout.terminal
            ? '树洞 / Chat.exe'
            : '树洞', maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: '新建会话',
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            onPressed: _isSending || _restoringChat
                ? null
                : () => _selectChat(null, '', const []),
            icon: const Icon(Icons.edit_outlined),
          ),
          IconButton(
            tooltip: '聊天历史',
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            onPressed: _isSending || _restoringChat ? null : _showHistory,
            icon: const Icon(Icons.history),
          ),
        ],
      ),
      body: ScenePaper(
          child: Column(
        children: [
          Expanded(
            child: FutureBuilder<bool>(
              future: _developerModeFuture,
              builder: (context, snapshot) {
                final developerMode = snapshot.data ?? false;
                return NotificationListener<ScrollNotification>(
                  onNotification: _handleScrollNotification,
                  child: ListView.builder(
                    key: _listKey,
                    controller: _scrollController,
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                    itemCount: _messages.length,
                    itemBuilder: (context, index) {
                      if (index == 0) {
                        if (_restoringChat || _messages.length > 1)
                          return const SizedBox.shrink();
                        if (_isContextualDraft) {
                          return Padding(
                            padding: const EdgeInsets.only(top: 16),
                            child: Text('沿着这段记忆聊下去',
                                style:
                                    Theme.of(context).textTheme.headlineSmall),
                          );
                        }
                        return _ConversationStarters(onChoose: _startDraft);
                      }
                      final key = _messageKeys[index];
                      return KeyedSubtree(
                        key: key,
                        child: _AnimatedMessageEntry(
                          arriving: _arrivingMessages.contains(key),
                          onEntered: () => _arrivingMessages.remove(key),
                          child: _MessageBubble(
                            message: _messages[index],
                            question: index > 0 && _messages[index - 1].isUser
                                ? _messages[index - 1].text
                                : null,
                            developerMode: developerMode,
                            evidenceReview: _evidenceReview,
                          ),
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          ),
          SafeArea(
            top: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_draftDiaryIds.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: InputChip(
                        avatar: const Icon(Icons.article_outlined, size: 16),
                        label: Text('带上 ${_draftDiaryIds.length} 篇日记'),
                        deleteButtonTooltipMessage: '移除日记上下文',
                        onDeleted: () =>
                            setState(() => _draftDiaryIds = const []),
                      ),
                    ),
                  ),
                _ComposerBar(
                  controller: _controller,
                  focusNode: _composerFocus,
                  isSending: _isSending,
                  onSend: _send,
                ),
              ],
            ),
          ),
        ],
      )),
    );
  }
}

class _ChatMessage {
  Map<String, dynamic> toJson() => {
        'text': text,
        'user': isUser,
        'followUp': followUp,
        'fallback': usedFallback,
        'error': isError,
        'steps': researchSteps.map((step) => step.toJson()).toList(),
        'sources': [
          for (final source in sources)
            {
              'title': source.title,
              'reason': source.reason,
              'score': source.score,
              'type': source.sourceType,
              'id': source.sourceId,
              if (source.diaryDate != null) 'date': source.diaryDate,
              if (source.originalExcerpt != null)
                'excerpt': source.originalExcerpt,
            },
        ],
        if (interpretations.isNotEmpty) 'interpretations': interpretations,
        if (proposals.isNotEmpty)
          'proposals': proposals.map((item) => item.toJson()).toList(),
        if (threadIds.isNotEmpty) 'threadIds': threadIds,
        if (threadContext case final context?)
          'threadContext': context.toJson(),
      };

  factory _ChatMessage.fromJson(Map<String, dynamic> data) => _ChatMessage(
        text: data['text'] as String,
        isUser: data['user'] == true,
        followUp: data['followUp'] as String,
        usedFallback: data['fallback'] == true,
        isError: data['error'] == true,
        researchSteps: (data['steps'] as List)
            .cast<Map<String, dynamic>>()
            .map(CompanionResearchStep.fromJson)
            .toList(),
        sources: [
          for (final source
              in (data['sources'] as List).cast<Map<String, dynamic>>())
            CompanionAnswerSource(
              title: source['title'] as String,
              reason: source['reason'] as String,
              score: source['score'] as int,
              sourceType: source['type'] as String?,
              sourceId: source['id'] as String?,
              diaryDate: source['date'] as String?,
              originalExcerpt: source['excerpt'] as String?,
            ),
        ],
        interpretations: data['interpretations'] is List
            ? (data['interpretations'] as List).whereType<String>().toList()
            : const [],
        proposals: (data['proposals'] as List? ?? [])
            .map(NarrativeProposal.tryFromJson)
            .whereType<NarrativeProposal>()
            .toList(),
        threadIds:
            (data['threadIds'] as List? ?? []).whereType<String>().toList(),
        threadContext: CompanionThreadContext.fromJson(data['threadContext']),
      );
  const _ChatMessage({
    required this.text,
    required this.isUser,
    this.followUp = '',
    this.sources = const [],
    this.interpretations = const [],
    this.proposals = const [],
    this.threadIds = const [],
    this.threadContext,
    this.usedFallback = false,
    this.researchSteps = const [],
    this.thinkingHints = const [],
    this.isPending = false,
    this.isError = false,
  });

  const _ChatMessage.user({required String text})
      : this(text: text, isUser: true);

  const _ChatMessage.assistant({
    required String text,
    String followUp = '',
    List<CompanionAnswerSource> sources = const [],
    List<String> interpretations = const [],
    List<NarrativeProposal> proposals = const [],
    List<String> threadIds = const [],
    CompanionThreadContext? threadContext,
    bool usedFallback = false,
    List<CompanionResearchStep> researchSteps = const [],
    List<String> thinkingHints = const [],
    bool isPending = false,
    bool isError = false,
  }) : this(
          text: text,
          isUser: false,
          followUp: followUp,
          sources: sources,
          interpretations: interpretations,
          proposals: proposals,
          threadIds: threadIds,
          threadContext: threadContext,
          usedFallback: usedFallback,
          researchSteps: researchSteps,
          thinkingHints: thinkingHints,
          isPending: isPending,
          isError: isError,
        );

  final String text;
  final bool isUser;
  final String followUp;
  final List<CompanionAnswerSource> sources;
  final List<String> interpretations;
  final List<NarrativeProposal> proposals;
  final List<String> threadIds;
  final CompanionThreadContext? threadContext;
  List<String> get verifiedThreadIds => threadIds.isNotEmpty
      ? threadIds
      : proposals.expand((item) => item.threadIds).toSet().toList();
  final bool usedFallback;
  final List<CompanionResearchStep> researchSteps;
  final List<String> thinkingHints;
  final bool isPending;
  final bool isError;
}

class _AnimatedMessageEntry extends StatelessWidget {
  const _AnimatedMessageEntry({
    required this.arriving,
    required this.onEntered,
    required this.child,
  });

  final bool arriving;
  final VoidCallback onEntered;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: arriving ? 0 : 1, end: 1),
      duration: AppMotion.duration(context, AppMotion.page),
      curve: AppMotion.settle,
      onEnd: onEntered,
      builder: (context, value, child) {
        return Opacity(
          opacity: value,
          child: Transform.translate(
            offset: Offset(0, 10 * (1 - value)),
            child: child,
          ),
        );
      },
      child: child,
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({
    required this.message,
    required this.question,
    required this.developerMode,
    required this.evidenceReview,
  });

  final _ChatMessage message;
  final String? question;
  final bool developerMode;
  final Future<Set<String>>? evidenceReview;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final shinen = theme.shinenColors;
    final isDark = theme.brightness == Brightness.dark;
    final radius = switch (shinen.cardStyle) {
      ShinenCardStyle.glass => 18.0,
      ShinenCardStyle.letter => 12.0,
      ShinenCardStyle.archive => 10.0,
      _ => shinen.cardRadius + 4,
    };
    final bubbleColor = message.isUser
        ? colors.primaryContainer.withValues(alpha: isDark ? 0.62 : 0.82)
        : message.isError
            ? colors.errorContainer.withValues(alpha: isDark ? 0.58 : 0.72)
            : shinen.cardColor(colors.surface, isDark);
    final borderColor = message.isUser
        ? colors.primary.withValues(alpha: isDark ? 0.26 : 0.14)
        : shinen.cardBorderSide(colors.outlineVariant).color;
    final layout=ThemeLayout.of(context).chat;
    if(layout!=ChatLayout.bubbles){
      final terminal=layout==ChatLayout.terminal;
      return Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
        Padding(padding:const EdgeInsets.symmetric(vertical:8),child:Text(
          terminal?(message.isUser?'YOU >':'SHINEN >'):(message.isUser?'我的来信':'树洞回信'),
          style:theme.textTheme.labelLarge?.copyWith(fontFamily:terminal?'Consolas':null,letterSpacing:2,color:colors.primary))),
        _buildBubble(context,terminal?0:4,message.isError?bubbleColor:colors.surface,borderColor),
        if(!message.isUser&&message.researchSteps.isNotEmpty)
          _ResearchStepsView(steps:message.researchSteps,developerMode:developerMode),
      ]);
    }
    return Align(
      alignment: message.isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Padding(
        padding: message.isUser
            ? const EdgeInsets.only(left: 24)
            : const EdgeInsets.only(right: 24),
        child: Column(
          crossAxisAlignment: message.isUser
              ? CrossAxisAlignment.end
              : CrossAxisAlignment.start,
          children: [
            IntrinsicWidth(
              child: _buildBubble(context, radius, bubbleColor, borderColor),
            ),
            if (!message.isUser && message.researchSteps.isNotEmpty)
              _ResearchStepsView(
                steps: message.researchSteps,
                developerMode: developerMode,
              ),

          ],
        ),
      ),
    );
  }

  Widget _buildBubble(
    BuildContext context,
    double radius,
    Color bubbleColor,
    Color borderColor,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          color: bubbleColor,
          borderRadius: BorderRadius.only(
            topLeft: Radius.circular(radius),
            topRight: Radius.circular(radius),
            bottomLeft: Radius.circular(message.isUser ? radius : 6),
            bottomRight: Radius.circular(message.isUser ? 6 : radius),
          ),
          border: Border.all(
            color: borderColor,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Material(
            type: MaterialType.transparency,
            child: AnimatedSwitcher(
              duration: AppMotion.duration(context, AppMotion.page),
              reverseDuration: AppMotion.duration(context, AppMotion.response),
              switchInCurve: AppMotion.settle,
              switchOutCurve: Curves.easeInCubic,
              layoutBuilder: (currentChild, _) =>
                  currentChild ?? const SizedBox.shrink(),
              transitionBuilder: (child, animation) {
                return FadeTransition(
                  opacity: animation,
                  child: SizeTransition(
                    sizeFactor: animation,
                    alignment: Alignment.topCenter,
                    child: child,
                  ),
                );
              },
              child: message.isPending
                  ? _ThinkingPanel(
                      key: const ValueKey('thinking'),
                      status: message.text,
                      hints: message.thinkingHints,
                      developerMode: developerMode,
                      steps: message.researchSteps,
                    )
                  : _MessageContent(
                      key: const ValueKey('reply'),
                      message: message,
                      question: question,
                      developerMode: developerMode,
                      evidenceReview: evidenceReview,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MessageContent extends StatelessWidget {
  const _MessageContent({
    super.key,
    required this.message,
    required this.question,
    required this.developerMode,
    required this.evidenceReview,
  });

  final _ChatMessage message;
  final String? question;
  final bool developerMode;
  final Future<Set<String>>? evidenceReview;

  Future<void> _copyAnswer(BuildContext context) async {
    final excerpts = {
      for (final step in message.researchSteps)
        for (final item in step.evidence)
          if (item.sourceId != null && item.summary.trim().isNotEmpty)
            formatAiSourceId(item.sourceType ?? '', item.sourceId!):
                item.summary,
    };
    final citations = <String>[];
    for (final source in message.sources) {
      final id =
          formatAiSourceId(source.sourceType ?? '', source.sourceId ?? '');
      final date = source.diaryDate;
      final title = '- ${source.title}'
          '${date == null || source.title.contains(date) ? '' : ' · $date'}'
          '${id.isEmpty ? '' : '（$id）'}'
          '${source.reason.isEmpty ? '' : ' · ${source.reason}'}';
      final original = source.originalExcerpt?.trim();
      final isOriginal = original?.isNotEmpty == true;
      final excerpt = isOriginal ? original! : excerpts[id]?.trim();
      if (excerpt == null || excerpt.isEmpty) {
        citations.add(title);
        continue;
      }
      final runes = excerpt.runes;
      final preview = runes.length <= 500
          ? excerpt
          : '${String.fromCharCodes(runes.take(500))}…';
      var fence = '```';
      while (preview.contains(fence)) {
        fence += '`';
      }
      final label = isOriginal ? '日记原文片段' : '当时取到的检索片段';
      citations.add('$title\n\n$label\n\n$fence\n$preview\n$fence');
    }
    final diagnostics = message.researchSteps
        .map((step) => step.developerDetail.trim())
        .where((detail) => detail.isNotEmpty)
        .join('\n');
    final structured = <String, Map<String, dynamic>>{};
    for (final step in message.researchSteps) {
      try {
        final value = jsonDecode(step.developerDetail);
        if (value is Map<String, dynamic> && value['route'] is String) {
          structured[value['route'] == 'threadState'
              ? 'thread_state'
              : 'trace'] = value;
        }
      } on FormatException {
        // Plain text diagnostics are already included in the readable copy.
      }
    }
    final sections = [
      if (question != null) '问题\n$question',
      '回答\n${message.text}',
      for (final proposal in message.proposals)
        [
          proposal.claim,
          if (proposal.counterSearchNote case final note?) note,
          if (proposal.evidenceBoundary case final boundary?) boundary,
        ].join('\n'),
      if (message.followUp.isNotEmpty) '追问\n${message.followUp}',
      if (message.usedFallback) '本地检索回答',
      if (message.interpretations.isNotEmpty)
        '相关解释\n${message.interpretations.map((text) => '- $text').join('\n')}',
      if (citations.isNotEmpty) '引用来源\n\n${citations.join('\n\n')}',
      if (diagnostics.isNotEmpty) '检索诊断\n$diagnostics',
      narrativeEvidenceCopyBlock({
        if (question != null) 'question': question,
        'answer': message.text,
        'follow_up': message.followUp,
        'used_fallback': message.usedFallback,
        'proposals': message.proposals.map((item) => item.toJson()).toList(),
        ...structured,
      }),
    ];
    var status = '已复制问答';
    try {
      await Clipboard.setData(ClipboardData(text: sections.join('\n\n')));
    } on PlatformException {
      status = '复制失败，请重试';
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(status)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SimpleMarkdownText(text: message.text),
        for (final proposal in message.proposals) ...[
          const SizedBox(height: 14),
          Text(proposal.claim),
          for (final anchor in proposal.sources
              .where((anchor) => proposal.counterEvidenceIds.contains(anchor.id))
              .take(1))
            Text('${DiaryEntry.dateKey(anchor.date)}，你也写过「${anchor.quote}」。'),
          if (proposal.counterSearchNote case final note?)
            Text(note, style: theme.textTheme.bodySmall),
          FutureBuilder<Set<String>>(
            future: evidenceReview,
            builder: (context, snapshot) {
              if (snapshot.hasError) return const Text('暂时无法核对这一读法的原文');
              if (snapshot.connectionState != ConnectionState.done ||
                  !snapshot.hasData) return const SizedBox.shrink();
              if (snapshot.data!.contains(proposal.id)) {
                return Text('原文有变化，这条读法待复核', style: theme.textTheme.bodySmall);
              }
              return const SizedBox.shrink();
            },
          ),
        ],
        if (message.followUp.isNotEmpty) ...[
          const SizedBox(height: 10),
          SimpleMarkdownText(text: '**${message.followUp}**'),
        ],
        if (message.usedFallback) ...[
          const SizedBox(height: 10),
          Text(
            '本地检索回答',
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.primary),
          ),
        ],
        for (final boundary in message.proposals
            .map((proposal) => proposal.evidenceBoundary).nonNulls.toSet())
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(boundary, style: theme.textTheme.bodySmall),
          ),
        if (message.sources.isNotEmpty || message.proposals.isNotEmpty) ...[
          const SizedBox(height: 12),
          DiaryEvidenceDisclosure(
            title: '相关日记',
            sources: [
              for (final source in message.sources)
                if ((source.sourceType == 'entry' ||
                        source.sourceType == 'entry_summary') &&
                    (source.sourceId?.isNotEmpty ?? false))
                  (
                    entryId: source.sourceId!,
                    label: _sourceTitle(source),
                    excerpt: source.originalExcerpt,
                  ),
              for (final proposal in message.proposals)
                for (final anchor in proposal.sources)
                  (
                    entryId: anchor.entryId,
                    label: DiaryEntry.dateKey(anchor.date),
                    excerpt: anchor.quote,
                  ),
            ],
          ),
          if (developerMode &&
              message.sources.any((source) => source.sourceType != 'entry' &&
                  source.sourceType != 'entry_summary'))
            _SourceChips(sources: message.sources.where((source) =>
                source.sourceType != 'entry' &&
                source.sourceType != 'entry_summary').toList()),
        ],
        if (developerMode && !message.isUser && !message.isError)
          TextButton.icon(
            onPressed: () => _copyAnswer(context),
            icon: const Icon(Icons.copy_outlined, size: 16),
            label: const Text('复制问答'),
          ),
      ],
    );
  }
}

class _ThinkingPanel extends StatefulWidget {
  const _ThinkingPanel({
    super.key,
    required this.status,
    required this.hints,
    required this.developerMode,
    required this.steps,
  });

  final String status;
  final List<String> hints;
  final bool developerMode;
  final List<CompanionResearchStep> steps;

  @override
  State<_ThinkingPanel> createState() => _ThinkingPanelState();
}

class _ThinkingPanelState extends State<_ThinkingPanel>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1300),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _ThinkingMark(controller: _controller),
            const SizedBox(width: 10),
            AnimatedSwitcher(
              duration: AppMotion.duration(context, AppMotion.response),
              switchInCurve: AppMotion.settle,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: (child, animation) {
                return FadeTransition(
                  opacity: animation,
                  child: SlideTransition(
                    position: Tween<Offset>(
                      begin: const Offset(0, 0.18),
                      end: Offset.zero,
                    ).animate(animation),
                    child: child,
                  ),
                );
              },
              child: Text(
                widget.status,
                key: ValueKey(widget.status),
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _ThinkingMark extends StatelessWidget {
  const _ThinkingMark({required this.controller});

  final Animation<double> controller;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var index = 0; index < 3; index++)
              Padding(
                padding: EdgeInsets.only(right: index == 2 ? 0 : 4),
                child: Transform.scale(
                  scale: _scaleFor(index),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: _alphaFor(index)),
                      shape: BoxShape.circle,
                    ),
                    child: const SizedBox(width: 7, height: 7),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  double _phase(int index) => (controller.value + index * 0.18) % 1;

  double _scaleFor(int index) {
    final wave = Curves.easeInOutCubic.transform(_phase(index));
    return 0.72 + wave * 0.42;
  }

  double _alphaFor(int index) {
    final wave = Curves.easeInOutCubic.transform(_phase(index));
    return 0.38 + wave * 0.48;
  }
}

class _ThinkingHintChips extends StatelessWidget {
  const _ThinkingHintChips({
    super.key,
    required this.hints,
  });

  final List<String> hints;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final hint in hints.take(4))
            DecoratedBox(
              decoration: BoxDecoration(
                color: colors.primary.withValues(alpha: 0.07),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: colors.primary.withValues(alpha: 0.12),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                child: Text(
                  hint,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SourceChips extends StatefulWidget {
  const _SourceChips({required this.sources});

  final List<CompanionAnswerSource> sources;

  @override
  State<_SourceChips> createState() => _SourceChipsState();
}

class _SourceChipsState extends State<_SourceChips> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final source
            in _expanded ? widget.sources : widget.sources.take(3))
          Tooltip(
            message: source.reason,
            child: (source.sourceType == 'entry' ||
                        source.sourceType == 'entry_summary') &&
                    (source.sourceId?.isNotEmpty ?? false)
                ? DiaryPreviewLink(
                    entryId: source.sourceId!, title: _sourceTitle(source))
                : Chip(
                    avatar: Icon(
                      Icons.article_outlined,
                      size: 16,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    label: Text(_sourceTitle(source)),
                  ),
          ),
        if (widget.sources.length > 3)
          TextButton(
            onPressed: () => setState(() => _expanded = !_expanded),
            child: Text(
                _expanded ? '收起来源' : '查看其余 ${widget.sources.length - 3} 条来源'),
          ),
      ],
    );
  }
}

String _sourceTitle(CompanionAnswerSource source) {
  final type = source.sourceType;
  final id = source.sourceId;
  if (type == null || id == null || id.isEmpty) return source.title;

  final reference = formatAiSourceId(type, id);
  final title = source.title.trimRight();
  if (!title.endsWith(reference) || title.length == reference.length) {
    return title;
  }
  return title.substring(0, title.length - reference.length).trimRight();
}

class _ConversationStarters extends StatelessWidget {
  const _ConversationStarters({required this.onChoose});

  final ValueChanged<String> onChoose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    const starters = [
      (Icons.chat_bubble_outline, '说说今天', '从眼下最想说的事开始', '我今天最想说的是：'),
      (Icons.timeline_rounded, '回看一段变化', '把不同日子的记录放在一起看', '我想回看自己在这件事上的变化：'),
      (
        Icons.bookmark_border_rounded,
        '找回一篇日记',
        '用一个人、一段时间或一句话来找',
        '帮我找找以前写过的一件事：'
      ),
    ];
    if (ThemeLayout.of(context).style.finish != Finish.original) {
      return ConversationCover(starters: starters, onChoose: onChoose);
    }
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.only(top: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('从哪里聊起？', style: theme.textTheme.headlineSmall),
              const SizedBox(height: 16),
              for (final (icon, title, detail, draft) in starters)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Card(
                    margin: EdgeInsets.zero,
                    color: colors.surfaceContainerLow,
                    elevation: 0,
                    child: ListTile(
                      leading: Icon(icon, color: colors.primary),
                      title: Text(title),
                      subtitle: Text(detail),
                      trailing: const Icon(Icons.chevron_right, size: 20),
                      onTap: () => onChoose(draft),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ComposerBar extends StatelessWidget {
  const _ComposerBar({
    required this.controller,
    required this.focusNode,
    required this.isSending,
    required this.onSend,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool isSending;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
      decoration: BoxDecoration(
        color: theme.scaffoldBackgroundColor.withValues(alpha: 0.96),
        border: Border(
          top: BorderSide(color: colors.outlineVariant),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              enabled: !isSending,
              minLines: 1,
              maxLines: 5,
              textInputAction: TextInputAction.send,
              decoration: InputDecoration(
                hintText: MediaQuery.sizeOf(context).width < 420
                    ? '想聊点什么？'
                    : '写下想问的事，或想整理的感受……',
                hintMaxLines: 1,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              ),
              onSubmitted: (_) => onSend(),
            ),
          ),
          const SizedBox(width: 10),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: controller,
            child: AnimatedSwitcher(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero : const Duration(milliseconds: 220),
              child: isSending
                  ? const SizedBox(
                      key: ValueKey('sending'),
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.arrow_upward, key: ValueKey('send')),
            ),
            builder: (context, value, icon) => IconButton.filled(
              tooltip: '发送',
              onPressed: isSending || value.text.trim().isEmpty ? null : onSend,
              icon: icon!,
            ),
          ),
        ],
      ),
    );
  }
}

class _ResearchStepsView extends StatelessWidget {
  const _ResearchStepsView({
    required this.steps,
    required this.developerMode,
  });

  final List<CompanionResearchStep> steps;
  final bool developerMode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: Text('${steps.length} 步分析',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          )),
      children: [
        for (final step in steps) _buildStep(step, theme),
      ],
    );
  }

  Widget _buildStep(CompanionResearchStep step, ThemeData theme) {
    final title = Text(step.title, style: theme.textTheme.bodySmall);
    final subtitle = Text(step.status, style: theme.textTheme.labelSmall);
    if (step.detail.trim().isEmpty &&
        !(developerMode && step.developerDetail.trim().isNotEmpty) &&
        step.evidence.isEmpty &&
        step.batchSummaries.isEmpty) {
      return ListTile(
        dense: true,
        visualDensity: VisualDensity.compact,
        minVerticalPadding: 2,
        contentPadding: EdgeInsets.zero,
        title: title,
        subtitle: subtitle,
      );
    }
    return ExpansionTile(
      dense: true,
      visualDensity: VisualDensity.compact,
      minTileHeight: 40,
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(left: 4, bottom: 4),
      title: title,
      subtitle: subtitle,
      children: [
        if (step.detail.trim().isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: Text(step.detail, style: theme.textTheme.bodySmall),
          ),
        if (developerMode && step.developerDetail.trim().isNotEmpty) ...[
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerLeft,
            child: Text(
              step.developerDetail,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.primary),
            ),
          ),
        ],
        if (step.evidence.isNotEmpty) ...[
          const SizedBox(height: 8),
          for (final item in step.evidence.take(8))
            _ResearchEvidenceTile(
              evidence: item,
              developerMode: developerMode,
            ),
        ],
        if (step.batchSummaries.isNotEmpty) ...[
          const SizedBox(height: 8),
          for (final batch in step.batchSummaries.take(6))
            _ResearchBatchTile(
              batch: batch,
              developerMode: developerMode,
            ),
        ],
      ],
    );
  }
}

class _ResearchBatchTile extends StatelessWidget {
  const _ResearchBatchTile({
    required this.batch,
    required this.developerMode,
  });

  final CompanionResearchBatchSummary batch;
  final bool developerMode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color:
              theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${batch.title} · ${batch.candidateCount} 条',
                style: theme.textTheme.bodyMedium,
              ),
              if (batch.summary.isNotEmpty)
                Text(batch.summary, style: theme.textTheme.bodySmall),
              if (developerMode && batch.developerDetail.isNotEmpty)
                Text(
                  batch.developerDetail,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.primary),
                ),
              if (batch.evidence.isNotEmpty) ...[
                const SizedBox(height: 8),
                for (final item in batch.evidence.take(3))
                  _ResearchEvidenceTile(
                    evidence: item,
                    developerMode: developerMode,
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ResearchEvidenceTile extends StatelessWidget {
  const _ResearchEvidenceTile({
    required this.evidence,
    required this.developerMode,
  });

  final CompanionResearchEvidence evidence;
  final bool developerMode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final source = evidence.sourceType == null || evidence.sourceId == null
        ? ''
        : formatAiSourceId(evidence.sourceType!, evidence.sourceId!);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(color: theme.colorScheme.outlineVariant),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.only(left: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(evidence.title, style: theme.textTheme.bodyMedium),
              if (evidence.summary.isNotEmpty)
                Text(evidence.summary, style: theme.textTheme.bodySmall),
              if (evidence.reason.isNotEmpty)
                Text(evidence.reason, style: theme.textTheme.bodySmall),
              if (developerMode)
                Text(
                  [
                    if (source.isNotEmpty) source,
                    if (evidence.entryId?.isNotEmpty ?? false)
                      'entry=${evidence.entryId}',
                  ].join(' | '),
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.primary),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
