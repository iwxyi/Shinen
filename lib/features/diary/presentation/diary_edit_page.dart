import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:calendar_date_picker2/calendar_date_picker2.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:trace_stone/data/repositories/sync_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../../core/widgets/simple_markdown_text.dart';
import '../../../core/routing/app_routes.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/models/diary_analysis_status.dart';
import '../../../data/models/diary_attachment.dart';
import '../../../data/models/diary_entry.dart';
import '../../../data/models/diary_version.dart';
import 'diary_history_dialog.dart';
import '../../../data/models/diary_insight.dart';
import '../../../data/models/entry_summary.dart';
import '../../../data/repositories/developer_settings_repository.dart';
import '../../../data/repositories/diary_media_repository.dart';
import '../../../data/repositories/diary_repository.dart';
import '../../../data/repositories/diary_change_bus.dart';
import '../../../data/repositories/entry_summary_repository.dart';
import '../../../data/repositories/insight_repository.dart';
import '../../../data/repositories/memory_repository.dart';
import '../../../data/services/ai_analysis_queue_runner.dart';
import '../../../data/services/ai_repair_service.dart';
import '../../../data/services/location_weather_service.dart';
import '../../ai_insight/presentation/summary_copy_button.dart';
import 'diary_preview_dialog.dart' show DiaryPreviewLink;
import 'map_picker_page.dart';

class DiaryEditPage extends StatefulWidget {
  const DiaryEditPage(
      {super.key,
      this.entryId,
      this.onEditingChanged,
      this.onNavigate,
      this.onEntryEdited,
      this.aiRepairService = const AiRepairService(),
      this.focusTitle = false});

  final bool focusTitle;

  final String? entryId;
  final ValueChanged<bool>? onEditingChanged;
  final ValueChanged<int>? onNavigate;
  final VoidCallback? onEntryEdited;
  final AiRepairService aiRepairService;

  @override
  State<DiaryEditPage> createState() => _DiaryEditPageState();
}

class _DiaryEditPageState extends State<DiaryEditPage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  static const _recentLocationsKey = 'diary.recentLocations';

  final _controller = TextEditingController();
  final _titleController = TextEditingController();
  final _focusNode = FocusNode();
  final _titleFocusNode = FocusNode();
  final _picker = ImagePicker();
  final _repository = const DiaryRepository();
  final _mediaRepository = const DiaryMediaRepository();
  final _insightRepository = const InsightRepository();
  late final _developerMode =
      const DeveloperSettingsRepository().isDeveloperModeEnabled();
  final _analysisQueueRunner = const AiAnalysisQueueRunner();
  final _locationWeatherService = const LocationWeatherService();
  final _attachments = <DiaryAttachment>[];

  bool _routeLoaded = false;
  bool _isEditing = true;
  bool _isPreview = false;
  bool _isAiFixing = false;
  bool _isAnalyzingDiary = false;
  bool _isLoadingLocation = false;
  bool _suppressHistory = false;
  String _lastObservedText = '';
  String _lastObservedTitle = '';
  String _lastPersistedSignature = '';
  bool _hasUnpublishedSave = false;
  final List<String> _undoStack = [];
  final List<String> _redoStack = [];
  String _lastHistoryValue = '';
  bool _hasManualLocation = false;
  bool _hasManualWeather = false;
  bool _autoSave = true;
  bool _hasUnsavedChanges = false;
  DiaryVersion? _viewedVersion;
  ({String title, String body, List<DiaryAttachment> attachments, String baseline})?
      _historicalEdit;
  bool _isBootstrapping = true;
  bool _isClosing = false;
  bool _useCustomAiFix = false;
  String _customAiFixRule = '';
  String? _analysisError;
  String? _analysisSourceSignature;
  Future<_ReadInsightData>? _insightFuture;
  Timer? _insightPollTimer;
  Timer? _evidenceRefreshTimer;
  Timer? _autoSaveTimer;
  Future<void> _autoSaveTail = Future.value();

  String _entryId = const Uuid().v4();
  String? _sourceEntryId;
  DateTime _createdAt = DateTime.now();
  DateTime? _firstSavedAt;
  DateTime _selectedDate = DateTime.now();
  String _selectedLocation = '定位中';
  String _weather = '';
  String? _temperature;
  Map<String, dynamic> _locationDetails = const {};
  int _headingLevel = 2;
  _ListStyle _listStyle = _ListStyle.unordered;

  late final String _placeholder = _weightedPlaceholder();

  bool get _isExistingEntry => _sourceEntryId != null;

  @override
  void initState() {
    super.initState();
    DiaryChangeBus.syncVersion.addListener(_scheduleEvidenceRefresh);
    _controller.addListener(_onTextChanged);
    _loadEditorPreferences();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_routeLoaded) return;
    _routeLoaded = true;
    final arguments = ModalRoute.of(context)?.settings.arguments;
    final routeId = widget.entryId ?? (arguments is String ? arguments : null);
    final urlId = Uri.base.queryParameters['id'];
    final id = routeId ?? urlId;
    _sourceEntryId = id;
    if (id == null) {
      _isEditing = true;
      _loadNewEntryState();
    } else {
      _isEditing = false;
      _loadExistingEntryState(id);
    }
  }

  @override
  void dispose() {
    DiaryChangeBus.syncVersion.removeListener(_scheduleEvidenceRefresh);
    _evidenceRefreshTimer?.cancel();
    if (_hasUnpublishedSave) scheduleMicrotask(DiaryChangeBus.refreshPages);
    _insightPollTimer?.cancel();
    _autoSaveTimer?.cancel();
    _controller.removeListener(_onTextChanged);
    _focusNode.dispose();
    _titleFocusNode.dispose();
    _controller.dispose();
    _titleController.dispose();
    super.dispose();
  }

  Future<void> _loadEditorPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _headingLevel =
          (_safeGetInt(prefs, 'diary.headingLevel') ?? 2).clamp(1, 6);
      final listIndex = (_safeGetInt(prefs, 'diary.listStyle') ?? 0)
          .clamp(0, _ListStyle.values.length - 1);
      _listStyle = _ListStyle.values[listIndex];
      _autoSave = _safeGetBool(prefs, 'diary.autoSave') ?? true;
      _useCustomAiFix = _safeGetBool(prefs, 'diary.aiFix.useCustom') ?? false;
      _customAiFixRule = _safeGetString(prefs, 'diary.aiFix.customRule') ?? '';
    });
  }

  Future<void> _loadNewEntryState() async {
    if (!mounted) return;
    _controller.removeListener(_onTextChanged);
    _controller.clear();
    _titleController.clear();
    _controller.addListener(_onTextChanged);
    setState(() {
      _entryId = const Uuid().v4();
      _viewedVersion = null;
      _historicalEdit = null;
      _createdAt = DateTime.now();
      _firstSavedAt = null;
      _selectedDate = DateTime.now();
      _selectedLocation = '定位中';
      _weather = '';
      _temperature = null;
      _locationDetails = const {};
      _attachments.clear();
      _hasManualLocation = false;
      _hasManualWeather = false;
      _hasUnsavedChanges = false;
      _analysisSourceSignature = null;
      _undoStack.clear();
      _redoStack.clear();
      _lastHistoryValue = '';
      _lastObservedText = '';
      _lastObservedTitle = '';
      _lastPersistedSignature = '';
      _isBootstrapping = false;
    });
    _restoreFocus();
    await _loadCurrentLocationWeather();
  }

  Future<bool> _loadExistingEntryState(String id) async {
    DiaryEntry? entry = await _repository.getEntryById(id);
    entry ??= await _repository.getRecoverySnapshot(id);
    if (!mounted) return false;
    if (entry == null) {
      setState(() => _isBootstrapping = false);
      return false;
    }
    final resolvedEntry = entry;
    final signature = _entrySignature(resolvedEntry);
    final refreshInsight =
        _insightFuture == null || _analysisSourceSignature != signature;
    _controller.removeListener(_onTextChanged);
    _controller.text = resolvedEntry.content;
    _titleController.text = resolvedEntry.title ?? '';
    _controller.addListener(_onTextChanged);
    setState(() {
      _entryId = resolvedEntry.id;
      _viewedVersion = null;
      _historicalEdit = null;
      _createdAt = resolvedEntry.createdAt;
      _firstSavedAt = resolvedEntry.firstSavedAt;
      _selectedDate = resolvedEntry.date;
      _selectedLocation = resolvedEntry.location;
      _weather = resolvedEntry.weather;
      _temperature = resolvedEntry.temperature;
      _locationDetails = resolvedEntry.locationDetails;
      _attachments
        ..clear()
        ..addAll(resolvedEntry.attachments);
      _hasManualLocation = resolvedEntry.location.trim().isNotEmpty &&
          resolvedEntry.location != '未选择地点' &&
          resolvedEntry.location != '点击选择地点';
      _hasManualWeather = resolvedEntry.weather.trim().isNotEmpty &&
          resolvedEntry.weather != '天气';
      _hasUnsavedChanges = false;
      _analysisSourceSignature = signature;
      _undoStack.clear();
      _redoStack.clear();
      _lastHistoryValue = resolvedEntry.content;
      _lastObservedText = resolvedEntry.content;
      _lastObservedTitle = resolvedEntry.title ?? '';
      _lastPersistedSignature = _persistenceSignature(resolvedEntry);
      _isBootstrapping = false;
    });
    if (refreshInsight) _loadOrAnalyzeInsight(resolvedEntry);
    return true;
  }

  DiaryEntry _currentEntry() {
    return DiaryEntry(
      id: _entryId,
      date: _selectedDate,
      createdAt: _createdAt,
      firstSavedAt: _firstSavedAt,
      content: _controller.text,
      title: _titleController.text.trim().isEmpty
          ? null
          : _titleController.text.trim(),
      location: _persistedLocation(_selectedLocation),
      weather: _weather,
      temperature: _temperature,
      updatedAt: DateTime.now().toUtc(),
      locationDetails: _locationDetails,
      attachments: List.unmodifiable(_attachments),
    );
  }

  String _persistedLocation(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty || trimmed == '定位中') return '未选择地点';
    return trimmed;
  }

  Future<DiaryEntry?> _saveEntry({bool notify = true}) async {
    if (_controller.text.trim().isEmpty && _titleController.text.trim().isEmpty)
      return null;
    if (!_isExistingEntry) _firstSavedAt ??= DateTime.now();
    final entry = _currentEntry();
    final signature = _persistenceSignature(entry);
    final historicalEdit = _historicalEdit;
    if (signature == historicalEdit?.baseline) {
      _hasUnsavedChanges = false;
      return _repository.getEntryById(entry.id);
    }
    if (signature == _lastPersistedSignature) {
      _hasUnsavedChanges = false;
      return entry;
    }
    if (_viewedVersion case final version?) {
      for (final attachment in entry.attachments) {
        if (version.imageBytes(attachment) case final bytes?) {
          await _mediaRepository.saveAttachmentBytes(
              attachment: attachment, bytes: bytes);
        }
      }
    }
    await _repository.saveEntry(entry,
        notify: notify,
        editingHistoricalVersion: historicalEdit != null);
    if (historicalEdit != null) {
      _historicalEdit = null;
      _viewedVersion = null;
    }
    if (mounted) {
      _hasUnpublishedSave = !notify;
    } else if (!notify) {
      DiaryChangeBus.refreshPages();
    }
    _lastPersistedSignature = signature;
    if (mounted) {
      if (_hasUnsavedChanges) setState(() => _hasUnsavedChanges = false);
    } else {
      _hasUnsavedChanges = false;
    }
    return entry;
  }

  String _entrySignature(DiaryEntry entry) {
    return jsonEncode({
      'date': DateTime(entry.date.year, entry.date.month, entry.date.day)
          .toIso8601String(),
      'content': entry.content,
      'title': entry.title,
      'location': entry.location,
      'weather': entry.weather,
      'temperature': entry.temperature,
      'locationDetails': entry.locationDetails,
    });
  }

  String _persistenceSignature(DiaryEntry entry) =>
      jsonEncode(entry.toJson()..remove('updatedAt'));

  Future<void> _loadOrAnalyzeInsight(DiaryEntry entry) async {
    setState(() {
      _analysisError = null;
      _insightFuture = _loadReadInsightData(entry.id);
    });
  }

  Future<_ReadInsightData> _loadReadInsightData(String entryId) async {
    final insight = await _insightRepository.getInsight(entryId);
    final status = await _insightRepository.getStatus(entryId);
    final developerMode = await _developerMode;
    final summary = await const EntrySummaryRepository().getSummary(entryId);
    final source = await _repository.getEntryById(entryId);
    final proposal = summary?.dayProposal;
    final proposalAnchored = summary?.hasVerifiedDayNarrative(source) ?? false;
    final archive = const MemoryRepository().threads(diaries: _repository);
    final proposalReplaced = proposalAnchored &&
        (await archive.proposalsWithReplacedEvidence([proposal!],
                asOf: DateTime.now()))
            .isNotEmpty;
    final data = _ReadInsightData(
        insight: insight,
        status: status,
        source: source,
        summary: summary,
        relatedEntries: await RelatedDiaryList.load(insight, _repository),
        proposalAnchored: proposalAnchored,
        proposalReplaced: proposalReplaced,
        developerMode: developerMode);
    _scheduleInsightPollIfNeeded(entryId, data);
    return data;
  }

  void _scheduleEvidenceRefresh() {
    if (_insightFuture == null || _isEditing) return;
    _evidenceRefreshTimer?.cancel();
    _evidenceRefreshTimer = Timer(const Duration(milliseconds: 180), () {
      if (!_isEditing) _reloadInsightStatus(_entryId);
    });
  }

  void _reloadInsightStatus(String entryId) {
    if (!mounted) return;
    setState(() {
      _insightFuture = _loadReadInsightData(entryId);
    });
  }

  void _scheduleInsightPollIfNeeded(String entryId, _ReadInsightData data) {
    final state = data.status?.state;
    if (state != DiaryAnalysisState.queued &&
        state != DiaryAnalysisState.analyzing) {
      _insightPollTimer?.cancel();
      _insightPollTimer = null;
      return;
    }
    if (_insightPollTimer?.isActive ?? false) return;
    _insightPollTimer = Timer(const Duration(seconds: 1), () {
      if (!mounted) return;
      setState(() {
        _insightFuture = _loadReadInsightData(entryId);
      });
    });
  }

  Future<void> _refreshInsight() async {
    if (_isAnalyzingDiary) return;
    setState(() {
      _isAnalyzingDiary = true;
      _analysisError = null;
    });
    try {
      final entry = await _repository.getEntryById(_entryId);
      if (entry == null || entry.content.trim().isEmpty || !mounted) return;
      await _analysisQueueRunner.enqueue(entry, start: false);
      if (!mounted) return;
      setState(() {
        _insightFuture = _loadReadInsightData(entry.id);
      });
      await _analysisQueueRunner.processNext();
      if (!mounted) return;
      setState(() {
        _insightFuture = _loadReadInsightData(entry.id);
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _analysisError = error.toString());
    } finally {
      if (mounted) setState(() => _isAnalyzingDiary = false);
    }
  }

  void _onTextChanged() {
    if (_isBootstrapping || !_isEditing) return;
    final text = _controller.text;
    final title = _titleController.text;
    final textChanged = text != _lastObservedText;
    final titleChanged = title != _lastObservedTitle;
    if (!textChanged && !titleChanged) return;
    if (textChanged && !_suppressHistory) {
      _undoStack.add(_lastObservedText);
      _lastHistoryValue = text;
      _redoStack.clear();
    }
    _lastObservedText = text;
    _lastObservedTitle = title;
    if (!_hasUnsavedChanges) {
      setState(() => _hasUnsavedChanges = true);
    }
    if (_autoSave) _scheduleAutoSave();
  }

  void _scheduleAutoSave() {
    _autoSaveTimer?.cancel();
    _autoSaveTimer = Timer(const Duration(milliseconds: 750), () {
      _autoSaveTail = _autoSaveTail.then((_) async {
        if (!mounted) return;
        try {
          await _saveEntry(notify: false);
        } on Exception catch (error) {
          _showEditorMessage('自动保存失败：$error');
        }
      });
    });
  }

  Future<void> _waitForPendingAutoSave() async {
    _autoSaveTimer?.cancel();
    _autoSaveTimer = null;
    await _autoSaveTail;
  }

  void _cancelPendingAutoSave() {
    _autoSaveTimer?.cancel();
    _autoSaveTimer = null;
  }

  void _restoreText(String value) {
    _suppressHistory = true;
    _controller.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    _lastHistoryValue = value;
    _suppressHistory = false;
    _restoreFocus();
  }

  void _undo() {
    if (_undoStack.isEmpty) return;
    _redoStack.add(_controller.text);
    _restoreText(_undoStack.removeLast());
  }

  void _redo() {
    if (_redoStack.isEmpty) return;
    _undoStack.add(_controller.text);
    _restoreText(_redoStack.removeLast());
  }

  Future<void> _runAiFix() async {
    if (_controller.text.trim().isEmpty || _isAiFixing) return;
    setState(() => _isAiFixing = true);
    final navigator = Navigator.of(context, rootNavigator: true);
    var progressOpen = true;
    void closeProgress() {
      if (!progressOpen) return;
      progressOpen = false;
      navigator.pop();
    }

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => const PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              CircularProgressIndicator(),
              SizedBox(width: 16),
              Expanded(child: Text('AI 正在修复日记内容…')),
            ],
          ),
        ),
      ),
    );

    try {
      final original = _currentEntry();
      final before = original.content;
      final result = await widget.aiRepairService.repair(
        before,
        customRule: _useCustomAiFix ? _customAiFixRule : null,
      );
      if (!mounted) return;

      final hasTextChange = result.correctedText != before;
      final shouldApplyResult = result.applied &&
          (_useCustomAiFix ? hasTextChange : result.totalFixes > 0);

      final messenger = ScaffoldMessenger.of(context);
      messenger.clearSnackBars();
      if (!shouldApplyResult) {
        closeProgress();
        messenger.showSnackBar(const SnackBar(
          content: Text('无需优化'),
          duration: Duration(seconds: 2),
        ));
      } else {
        await _repository.saveBeforeAiRepair(original, source: _viewedVersion);
        if (!mounted) return;
        closeProgress();
        _undoStack.add(before);
        _redoStack.clear();
        _restoreText(result.correctedText);
        if (_autoSave) {
          await _waitForPendingAutoSave();
          if (!mounted) return;
          await _saveEntry();
        }
        if (!mounted) return;
        final message = _useCustomAiFix
            ? '已完成自定义修复'
            : '已修复 ${result.typoCount} 个错别字，${result.grammarCount} 个语法问题，${result.punctuationCount} 个标点问题';
        messenger.showSnackBar(
          SnackBar(
            content: Text(message),
            duration: const Duration(seconds: 3),
            action: SnackBarAction(label: '撤回', onPressed: _undo),
          ),
        );
      }
      if (result.warnings.isNotEmpty && mounted) {
        final title = result.applied ? 'AI 修复提醒' : 'AI 修复未自动应用';
        showDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(title),
            content: Text(result.warnings.join('\n')),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('知道了'),
              ),
            ],
          ),
        );
      }
    } on AiRepairException catch (error) {
      if (!mounted) return;
      closeProgress();
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error.message)));
    } on Object catch (error) {
      if (!mounted) return;
      closeProgress();
      _showEditorMessage('无法完成 AI 修复：$error');
    } finally {
      if (mounted) setState(() => _isAiFixing = false);
    }
  }

  bool get _canUndo => _undoStack.isNotEmpty;
  bool get _canRedo => _redoStack.isNotEmpty;
  bool get _canAiFix => !_isAiFixing && _controller.text.trim().isNotEmpty;

  Future<void> _openAiFixMenu([Offset? position]) async {
    if (!context.mounted) return;
    final action = await showMenu<_AiFixMenuAction>(
      context: context,
      position: _menuPosition(position),
      items: [
        CheckedPopupMenuItem(
          value: _AiFixMenuAction.toggleCustom,
          checked: _useCustomAiFix,
          child: const Text('启用自定义修复'),
        ),
        PopupMenuItem(
          value: _AiFixMenuAction.custom,
          enabled: _useCustomAiFix,
          child: const Text('自定义修复'),
        ),
      ],
    );
    if (!mounted || action == null) return;
    if (action == _AiFixMenuAction.toggleCustom) {
      await _setAiFixMode(!_useCustomAiFix);
      return;
    }
    if (action == _AiFixMenuAction.custom) {
      final controller = TextEditingController(text: _customAiFixRule);
      if (!context.mounted) return;
      final result = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('自定义修复'),
          content: TextField(
            controller: controller,
            maxLines: 6,
            decoration: const InputDecoration(
              hintText: '例如：\n只修复错别字\n统一标题和列表格式\n轻微润色，但保留原意',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.of(context).pop(controller.text.trim()),
              child: const Text('保存并启用'),
            ),
          ],
        ),
      );
      if (result == null) return;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('diary.aiFix.customRule', result);
      await prefs.setBool('diary.aiFix.useCustom', true);
      setState(() {
        _customAiFixRule = result;
        _useCustomAiFix = true;
      });
    }
  }

  Future<void> _chooseListStyle([Offset? position]) async {
    final style = await showMenu<_ListStyle>(
      context: context,
      position: _menuPosition(position),
      items: const [
        PopupMenuItem(value: _ListStyle.unordered, child: Text('无序列表  - 列表项')),
        PopupMenuItem(value: _ListStyle.ordered, child: Text('有序列表  1. 列表项')),
        PopupMenuItem(
            value: _ListStyle.checkbox, child: Text('复选框  - [ ] 待办项')),
      ],
    );
    if (style == null) return;
    setState(() => _listStyle = style);
    await _saveListStyle(style);
    _restoreFocus();
  }

  RelativeRect _menuPosition(Offset? position) {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final offset = position ?? overlay.size.center(Offset.zero);
    return RelativeRect.fromRect(
      Rect.fromCircle(center: offset, radius: 1),
      Offset.zero & overlay.size,
    );
  }

  Future<void> _chooseHeadingLevel([Offset? position]) async {
    final level = await showMenu<int>(
      context: context,
      position: _menuPosition(position),
      items: [
        for (var level = 1; level <= 6; level++)
          PopupMenuItem(
              value: level, child: Text('H$level  ${'#' * level} 标题')),
      ],
    );
    if (level == null) return;
    setState(() => _headingLevel = level);
    await _saveHeadingLevel(level);
    _restoreFocus();
  }

  Future<void> _saveHeadingLevel(int level) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('diary.headingLevel', level);
  }

  Future<void> _saveListStyle(_ListStyle style) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('diary.listStyle', style.index);
  }

  Future<void> _setAutoSave(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('diary.autoSave', value);
    setState(() => _autoSave = value);
    if (value) {
      await _saveEntry();
    } else {
      _cancelPendingAutoSave();
      if (_controller.text.trim().isNotEmpty) {
        setState(() => _hasUnsavedChanges = true);
      }
    }
  }

  Future<void> _setAiFixMode(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('diary.aiFix.useCustom', value);
    setState(() => _useCustomAiFix = value);
  }

  Future<void> _editCustomAiFixRule() async {
    final controller = TextEditingController(text: _customAiFixRule);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('自定义修复'),
        content: TextField(
          controller: controller,
          maxLines: 6,
          decoration: const InputDecoration(
            hintText: '例如：\n只修复错别字\n统一 Markdown 标题和列表格式\n轻微润色，但保留原意',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('保存并启用'),
          ),
        ],
      ),
    );
    if (result == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('diary.aiFix.customRule', result);
    await prefs.setBool('diary.aiFix.useCustom', true);
    setState(() {
      _customAiFixRule = result;
      _useCustomAiFix = true;
    });
  }

  Future<void> _finishEditing() async {
    await _waitForPendingAutoSave();
    if (!mounted) return;
    final entry = await _saveEntry();
    if (entry == null && _isExistingEntry) {
      if (_hasUnsavedChanges) {
        _showEditorMessage('请填写标题或正文');
      } else {
        _returnToReading();
      }
      return;
    }
    final signature = entry == null ? null : _entrySignature(entry);
    final refreshInsight = signature != _analysisSourceSignature;
    if (entry != null && refreshInsight) {
      await _analysisQueueRunner.enqueue(entry, start: false);
      _analysisSourceSignature = signature;
    }
    if (!mounted) return;
    if (_isExistingEntry && entry != null) {
      _returnToReading();
      if (refreshInsight) _loadOrAnalyzeInsight(entry);
      widget.onEntryEdited?.call();
    } else {
      if (entry == null) await _repository.discardUnsavedVersions(_entryId);
      if (!mounted) return;
      Navigator.of(context).pop(entry ?? true);
    }
  }

  void _returnToReading() {
    _focusNode.unfocus();
    _titleFocusNode.unfocus();
    setState(() {
      _isEditing = false;
      _isPreview = false;
      if (_historicalEdit case final edit?) {
        _setEditorText(edit.title, edit.body);
        _attachments
          ..clear()
          ..addAll(edit.attachments);
        _historicalEdit = null;
      }
    });
    widget.onEditingChanged?.call(false);
    if (_hasUnpublishedSave) {
      _hasUnpublishedSave = false;
      DiaryChangeBus.refreshPages();
    }
  }

  Future<void> _discardEditing() async {
    await _waitForPendingAutoSave();
    if (!mounted) return;
    final sourceId = _sourceEntryId;
    final viewedVersion = _viewedVersion;
    if (sourceId != null && await _loadExistingEntryState(sourceId)) {
      if (mounted) {
        _viewedVersion = viewedVersion;
        _returnToReading();
      }
    } else if (mounted) {
      await _repository.discardUnsavedVersions(_entryId);
      if (mounted) Navigator.of(context).pop();
    }
  }

  void _showEditorMessage(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  void _enterEditMode({TextPosition? position, bool title = false}) {
    if (_isBootstrapping || _isEditing || _isClosing) return;
    if (_viewedVersion case final version?) {
      final latestTitle = _titleController.text;
      final latestBody = _controller.text;
      final latestAttachments = List<DiaryAttachment>.of(_attachments);
      _setEditorText(version.title ?? '', version.content);
      if (version.attachments case final attachments?) {
        _attachments
          ..clear()
          ..addAll(attachments);
      }
      _historicalEdit = (
        title: latestTitle,
        body: latestBody,
        attachments: latestAttachments,
        baseline: _persistenceSignature(_currentEntry()),
      );
    }
    if (position != null) {
      final controller = title ? _titleController : _controller;
      controller.selection = TextSelection.collapsed(
        offset: position.offset.clamp(0, controller.text.length),
        affinity: position.affinity,
      );
    }
    setState(() {
      _isEditing = true;
      _isPreview = false;
    });
    widget.onEditingChanged?.call(true);
    _restoreFocus(title ? _titleFocusNode : _focusNode);
  }

  void _setEditorText(String title, String body) {
    _controller.removeListener(_onTextChanged);
    _titleController.text = title;
    _controller.text = body;
    _controller.addListener(_onTextChanged);
    _lastObservedTitle = title;
    _lastObservedText = body;
    _lastHistoryValue = body;
    _undoStack.clear();
    _redoStack.clear();
  }

  Future<Uint8List?> _readImage(DiaryAttachment attachment) async =>
      _viewedVersion?.imageBytes(attachment) ??
      await _mediaRepository.readAttachment(attachment);

  Future<void> _closeEditor({_LeaveAction? action}) async {
    if (_isClosing) return;
    if (!_isEditing) {
      _isClosing = true;
      _cancelPendingAutoSave();
      Navigator.of(context).pop(true);
      return;
    }
    setState(() => _isClosing = true);
    try {
      final decision = action ?? await _confirmLeave();
      if (!mounted || decision == _LeaveAction.cancel) return;
      if (decision == _LeaveAction.discard) {
        await _discardEditing();
      } else {
        await _finishEditing();
      }
    } on Exception catch (error) {
      _showEditorMessage('无法退出编辑：$error');
    } finally {
      if (mounted) setState(() => _isClosing = false);
    }
  }

  Future<void> _deleteEntry() async {
    if (_isClosing) return;
    _isClosing = true;
    final entryId = _entryId;
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      _cancelPendingAutoSave();
      await _repository.moveToTrash(entryId);
      if (mounted) {
        Navigator.of(context).pop(true);
      }
      messenger?.clearSnackBars();
      messenger?.showSnackBar(SnackBar(
        content: const Text('已删除日记'),
        action: SnackBarAction(
          label: '撤销',
          onPressed: () {
            unawaited(_repository.restoreFromTrash(entryId));
          },
        ),
      ));
    } finally {
      if (mounted) _isClosing = false;
    }
  }

  Future<void> _openHistory() async {
    final id = _entryId;
    final latestBody = _controller.text;
    final versions = _repository.listVersions(id);
    await showDialog<void>(
      context: context,
      builder: (_) => DiaryHistoryDialog(
        versions: versions,
        latestBody: latestBody,
        selected: _viewedVersion,
        onSelected: (version) {
          if (mounted && _entryId == id && !_isEditing) {
            setState(() => _viewedVersion = version);
          }
        },
      ),
    );
  }

  Future<void> _openReadMenu() async {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final top = MediaQuery.paddingOf(context).top + kToolbarHeight;
    final action = await showMenu<_EditorMenuAction>(
      context: context,
      position: RelativeRect.fromLTRB(
        overlay.size.width - 56,
        top,
        12,
        0,
      ),
      items: const [
        PopupMenuItem(
          value: _EditorMenuAction.history,
          child: ListTile(
            leading: Icon(Icons.history),
            title: Text('历史版本'),
            contentPadding: EdgeInsets.zero,
            dense: true,
          ),
        ),
        PopupMenuItem(
          value: _EditorMenuAction.delete,
          child: Row(
            children: [
              Icon(Icons.delete_outline, color: Colors.red),
              SizedBox(width: 8),
              Text('删除这篇日记', style: TextStyle(color: Colors.red)),
            ],
          ),
        ),
      ],
    );
    if (action == _EditorMenuAction.delete) {
      await _deleteEntry();
    } else if (action == _EditorMenuAction.history && mounted) {
      await _openHistory();
    }
  }

  Future<void> _openEditorMenu() async {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final top = MediaQuery.paddingOf(context).top + kToolbarHeight;
    final action = await showMenu<_EditorMenuAction>(
      context: context,
      position: RelativeRect.fromLTRB(
        overlay.size.width - 56,
        top,
        12,
        0,
      ),
      items: [
        PopupMenuItem(
          value: _EditorMenuAction.togglePreview,
          child: Row(
            children: [
              Icon(
                  _isPreview ? Icons.edit_outlined : Icons.visibility_outlined),
              const SizedBox(width: 8),
              Text(_isPreview ? '编辑' : '预览'),
            ],
          ),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: _EditorMenuAction.toggleAutoSave,
          child: Row(
            children: [
              Icon(_autoSave ? Icons.toggle_on : Icons.toggle_off),
              const SizedBox(width: 8),
              Text(_autoSave ? '关闭自动保存' : '开启自动保存'),
            ],
          ),
        ),
        PopupMenuItem(
          value: _EditorMenuAction.toggleAiFixMode,
          child: Row(
            children: [
              Icon(_useCustomAiFix ? Icons.tune : Icons.auto_fix_high),
              const SizedBox(width: 8),
              Text(_useCustomAiFix ? '切换到标准修复' : '切换到自定义修复'),
            ],
          ),
        ),
        const PopupMenuItem(
          value: _EditorMenuAction.customAiFix,
          child: Row(
            children: [
              Icon(Icons.edit_note_outlined),
              SizedBox(width: 8),
              Text('编辑自定义修复'),
            ],
          ),
        ),
        const PopupMenuItem(
          value: _EditorMenuAction.discard,
          child: Row(
            children: [
              Icon(Icons.undo_outlined),
              SizedBox(width: 8),
              Text('舍弃编辑'),
            ],
          ),
        ),
        if (_isExistingEntry) ...[
          const PopupMenuDivider(),
          const PopupMenuItem(
            value: _EditorMenuAction.delete,
            child: Row(
              children: [
                Icon(Icons.delete_outline, color: Colors.red),
                SizedBox(width: 8),
                Text('删除这篇日记', style: TextStyle(color: Colors.red)),
              ],
            ),
          ),
        ],
      ],
    );
    if (action == null) return;
    switch (action) {
      case _EditorMenuAction.history:
        break;
      case _EditorMenuAction.togglePreview:
        setState(() => _isPreview = !_isPreview);
      case _EditorMenuAction.toggleAutoSave:
        await _setAutoSave(!_autoSave);
      case _EditorMenuAction.toggleAiFixMode:
        await _setAiFixMode(!_useCustomAiFix);
      case _EditorMenuAction.customAiFix:
        await _editCustomAiFixRule();
      case _EditorMenuAction.discard:
        await _closeEditor(action: _LeaveAction.discard);
      case _EditorMenuAction.delete:
        await _deleteEntry();
    }
  }

  Future<_LeaveAction> _confirmLeave() async {
    if (_autoSave || !_hasUnsavedChanges) return _LeaveAction.save;
    final signature = _persistenceSignature(_currentEntry());
    if (signature == _lastPersistedSignature ||
        signature == _historicalEdit?.baseline) {
      return _LeaveAction.save;
    }
    final action = await showDialog<_LeaveAction>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('保存这次编辑吗？'),
        content: const Text('关闭自动保存后，返回前需要确认是否保存。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(_LeaveAction.discard),
            child: const Text('不保存'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(_LeaveAction.cancel),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(_LeaveAction.save),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    return action ?? _LeaveAction.cancel;
  }

  void _toggleHeading() {
    final selection = _controller.selection;
    final text = _controller.text;
    final start = selection.start < 0 ? text.length : selection.start;
    final lineStart = text.lastIndexOf('\n', start - 1);
    final actualStart = lineStart == -1 ? 0 : lineStart + 1;
    final lineEndIndex = text.indexOf('\n', start);
    final actualEnd = lineEndIndex == -1 ? text.length : lineEndIndex;
    final line = text.substring(actualStart, actualEnd);
    final atxPattern = RegExp(r'^#{1,6}\s+');

    final nextLine = atxPattern.hasMatch(line)
        ? line.replaceFirst(atxPattern, '')
        : '${'#' * _headingLevel} $line';

    _controller.value = TextEditingValue(
      text: text.replaceRange(actualStart, actualEnd, nextLine),
      selection: TextSelection.collapsed(offset: actualStart + nextLine.length),
    );
    _restoreFocus();
  }

  void _toggleLinePrefix(String prefix, {List<String> alternates = const []}) {
    final selection = _controller.selection;
    final text = _controller.text;
    final start = selection.start < 0 ? text.length : selection.start;
    final lineStart = text.lastIndexOf('\n', start - 1);
    final actualStart = lineStart == -1 ? 0 : lineStart + 1;
    final lineEndIndex = text.indexOf('\n', start);
    final actualEnd = lineEndIndex == -1 ? text.length : lineEndIndex;
    final line = text.substring(actualStart, actualEnd);

    String nextLine = line;
    if (line.startsWith(prefix)) {
      nextLine = line.substring(prefix.length);
    } else {
      final alternate = alternates.where(line.startsWith).firstOrNull;
      if (alternate != null) {
        nextLine = '$prefix${line.substring(alternate.length)}';
      } else {
        nextLine = '$prefix$line';
      }
    }

    _controller.value = TextEditingValue(
      text: text.replaceRange(actualStart, actualEnd, nextLine),
      selection: TextSelection.collapsed(offset: actualStart + nextLine.length),
    );
    _restoreFocus();
  }

  void _toggleQuote() => _toggleLinePrefix('> ');

  void _insertList() {
    switch (_listStyle) {
      case _ListStyle.unordered:
        _toggleLinePrefix('- ', alternates: ['1. ', '- [ ] ']);
      case _ListStyle.ordered:
        _toggleLinePrefix('1. ', alternates: ['- ', '- [ ] ']);
      case _ListStyle.checkbox:
        _toggleLinePrefix('- [ ] ', alternates: ['- ', '1. ']);
    }
  }

  void _insertDivider() {
    final selection = _controller.selection;
    final text = _controller.text;
    final start = selection.start < 0 ? text.length : selection.start;
    final before = text.substring(0, start);
    final after = text.substring(start);

    final needsLeadingBreaks = before.isEmpty
        ? 0
        : before.endsWith('\n\n')
            ? 0
            : before.endsWith('\n')
                ? 1
                : 2;
    final needsTrailingBreaks = after.isEmpty
        ? 0
        : after.startsWith('\n\n\n')
            ? 0
            : after.startsWith('\n\n')
                ? 1
                : 2;

    final insert =
        '${'\n' * needsLeadingBreaks}---${'\n' * needsTrailingBreaks}';
    final nextText = text.replaceRange(start, start, insert);
    _controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: start + insert.length),
    );
    _restoreFocus();
  }

  void _insertImageMarkdown(DiaryAttachment attachment) {
    final name = attachment.fileName.isEmpty ? 'image' : attachment.fileName;
    _insertMarkdown('\n![$name](shinen-media://${attachment.id})\n');
  }

  Future<void> _loadCurrentLocationWeather() async {
    setState(() => _isLoadingLocation = true);
    try {
      final value = await _locationWeatherService.getCachedCurrent();
      if (!mounted) return;
      setState(() {
        if (!_hasManualLocation) {
          _selectedLocation =
              value.locationName.isEmpty ? '当前位置' : value.locationName;
          _locationDetails = value.details;
        }
        if (!_hasManualWeather) {
          _weather = value.weather;
          _temperature = value.temperature;
        }
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        if (!_hasManualLocation) {
          _selectedLocation = '未选择地点';
        }
      });
    } finally {
      if (mounted) setState(() => _isLoadingLocation = false);
    }
  }

  Future<void> _pickImages() async {
    final picked = await _picker.pickMultiImage(imageQuality: 82);
    if (picked.isEmpty) return;
    final saved = <DiaryAttachment>[];
    for (final image in picked) {
      saved.add(await _mediaRepository.saveImage(
        entryId: _entryId,
        file: image,
      ));
    }
    if (!mounted) return;
    setState(() {
      _attachments.addAll(saved);
      _hasUnsavedChanges = true;
    });
    if (_autoSave) {
      _scheduleAutoSave();
    }
  }

  Future<void> _openLocationMenu() async {
    final recentLocations = await _recentLocations();
    if (!mounted) return;
    final value = await showModalBottomSheet<LocationWeather>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => _LocationSheet(
        recentLocations: recentLocations,
        currentLocation: _selectedLocation,
        weather: _weather,
        temperature: _temperature,
      ),
    );
    if (value == null) return;
    await _rememberLocation(value);
    if (!mounted) return;
    setState(() {
      _selectedLocation = value.locationName;
      _weather = value.weather;
      _temperature = value.temperature;
      _locationDetails = value.details;
      _hasManualLocation = true;
      _hasManualWeather = true;
      _hasUnsavedChanges = true;
    });
  }

  Future<List<LocationWeather>> _recentLocations() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = _safeGetStringList(prefs, _recentLocationsKey) ?? [];
    return saved.map(_locationFromStorage).take(5).toList();
  }

  Future<void> _rememberLocation(LocationWeather value) async {
    final location = value.locationName.trim();
    if (location.isEmpty || location == '未选择地点' || location == '点击选择地点') {
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    final current = _safeGetStringList(prefs, _recentLocationsKey) ?? [];
    final next = <String>[_locationToStorage(value)];
    for (final item in current) {
      final stored = _locationFromStorage(item);
      if (stored.locationName == location) continue;
      next.add(item);
      if (next.length >= 10) break;
    }
    await prefs.setStringList(_recentLocationsKey, next);
  }

  String? _safeGetString(SharedPreferences prefs, String key) {
    try {
      final value = prefs.get(key);
      return value is String ? value : null;
    } on Object {
      return null;
    }
  }

  int? _safeGetInt(SharedPreferences prefs, String key) {
    try {
      final value = prefs.get(key);
      return value is int ? value : null;
    } on Object {
      return null;
    }
  }

  bool? _safeGetBool(SharedPreferences prefs, String key) {
    try {
      final value = prefs.get(key);
      return value is bool ? value : null;
    } on Object {
      return null;
    }
  }

  List<String>? _safeGetStringList(SharedPreferences prefs, String key) {
    try {
      final value = prefs.get(key);
      if (value is List<String>) return List<String>.from(value);
      if (value is List) return value.whereType<String>().toList();
      return null;
    } on Object {
      return null;
    }
  }

  String _locationToStorage(LocationWeather value) => [
        value.locationName,
        value.weather,
        value.temperature,
        value.latitude.toString(),
        value.longitude.toString(),
        jsonEncode(value.details),
      ].join('');

  LocationWeather _locationFromStorage(String value) {
    final parts = value.split('');
    return LocationWeather(
      latitude: parts.length > 3 ? double.tryParse(parts[3]) ?? 0 : 0,
      longitude: parts.length > 4 ? double.tryParse(parts[4]) ?? 0 : 0,
      locationName: parts.isNotEmpty ? parts[0] : '',
      weather: parts.length > 1 ? parts[1] : _weather,
      temperature: parts.length > 2 ? parts[2] : (_temperature ?? ''),
      details: parts.length > 5
          ? (jsonDecode(parts[5]) as Map<String, dynamic>? ?? const {})
          : const {},
    );
  }

  Future<void> _openDatePicker() async {
    final values = await showCalendarDatePicker2Dialog(
      context: context,
      config: CalendarDatePicker2WithActionButtonsConfig(
        calendarType: CalendarDatePicker2Type.single,
        firstDate: DateTime(1970),
        lastDate: DateTime.now().add(const Duration(days: 3650)),
        selectedDayHighlightColor: Theme.of(context).colorScheme.primary,
      ),
      dialogSize: const Size(392, 420),
      value: [_selectedDate],
    );
    final date = values?.firstOrNull;
    if (date == null) return;

    if (_isExistingEntry) {
      final source = await _repository.getEntryById(_entryId);
      if (!mounted) return;
      setState(() {
        _selectedDate = date;
        _hasUnsavedChanges = true;
        if (source != null) {
          _selectedLocation = source.location;
          _weather = source.weather;
          _temperature = source.temperature;
        }
      });
      return;
    }

    setState(() {
      _selectedDate = date;
      _hasUnsavedChanges = true;
    });
    if (_autoSave) _scheduleAutoSave();
  }

  Future<void> _openWeatherMenu() async {
    final result = await showModalBottomSheet<_WeatherEditResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => _WeatherSheet(
        weather: _weather,
        temperature: _temperature,
      ),
    );
    if (result == null) return;
    if (!mounted) return;
    setState(() {
      _weather = result.weather;
      _temperature = result.temperature;
      _hasManualWeather = true;
      _hasUnsavedChanges = true;
    });
  }

  void _restoreFocus([FocusNode? node]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) (node ?? _focusNode).requestFocus();
    });
  }

  void _insertMarkdown(String before, [String after = '']) {
    final selection = _controller.selection;
    final text = _controller.text;
    final start = selection.start < 0 ? text.length : selection.start;
    final end = selection.end < 0 ? text.length : selection.end;
    final selected = text.substring(start, end);
    final nextText = text.replaceRange(start, end, '$before$selected$after');
    _controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(
          offset: start + before.length + selected.length),
    );
    _restoreFocus();
  }

  void _toggleMarkdown(String marker) {
    final selection = _controller.selection;
    final text = _controller.text;
    final start = selection.start < 0 ? text.length : selection.start;
    final end = selection.end < 0 ? text.length : selection.end;

    if (start >= marker.length &&
        end + marker.length <= text.length &&
        text.substring(start - marker.length, start) == marker &&
        text.substring(end, end + marker.length) == marker) {
      final nextText = text
          .replaceRange(end, end + marker.length, '')
          .replaceRange(start - marker.length, start, '');
      _controller.value = TextEditingValue(
        text: nextText,
        selection: TextSelection(
            baseOffset: start - marker.length,
            extentOffset: end - marker.length),
      );
    } else {
      final selected = text.substring(start, end);
      final nextText = text.replaceRange(start, end, '$marker$selected$marker');
      _controller.value = TextEditingValue(
        text: nextText,
        selection: TextSelection(
            baseOffset: start + marker.length,
            extentOffset: end + marker.length),
      );
    }
    _restoreFocus();
  }

  String get _dateLabel {
    final date = _selectedDate;
    const weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    return '${date.month}月${date.day}日 ${weekdays[date.weekday - 1]}';
  }

  String _weightedPlaceholder() {
    final now = DateTime.now();
    final seed = (now.microsecondsSinceEpoch % 100).abs();
    final pool = switch (seed) {
      < 40 => _DiaryPlaceholders.gentle,
      < 65 => _DiaryPlaceholders.emotional,
      < 80 => _DiaryPlaceholders.perspective,
      _ => _DiaryPlaceholders.review,
    };
    return pool[now.millisecond % pool.length];
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final viewedVersion = _viewedVersion;
    final readTitle = viewedVersion == null
        ? _titleController.text
        : viewedVersion.title ?? '';
    final page = Focus(
      onKeyEvent: (_, event) {
        if (!_isEditing ||
            event is! KeyDownEvent ||
            _isBootstrapping ||
            _isClosing ||
            (_controller.value.composing.isValid &&
                !_controller.value.composing.isCollapsed)) {
          return KeyEventResult.ignored;
        }
        final keyboard = HardwareKeyboard.instance;
        final key = event.logicalKey;
        if (keyboard.isControlPressed || keyboard.isMetaPressed) {
          if (key == LogicalKeyboardKey.keyS) {
            unawaited(_saveWithFeedback());
          } else if (key == LogicalKeyboardKey.keyZ) {
            keyboard.isShiftPressed ? _redo() : _undo();
          } else if (key == LogicalKeyboardKey.keyY) {
            _redo();
          } else {
            return KeyEventResult.ignored;
          }
          return KeyEventResult.handled;
        }
        if (keyboard.isAltPressed &&
            widget.onNavigate != null &&
            (key == LogicalKeyboardKey.pageUp ||
                key == LogicalKeyboardKey.pageDown)) {
          unawaited(
              _navigateFromEditor(key == LogicalKeyboardKey.pageUp ? -1 : 1));
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: PopScope(
        canPop: _isExistingEntry && !_isEditing,
        onPopInvokedWithResult: (didPop, _) async {
          if (didPop) return;
          await _closeEditor();
        },
        child: Scaffold(
          appBar: AppBar(
            leading: IconButton(
              tooltip: '返回',
              onPressed: _isClosing ? null : _closeEditor,
              icon: const Icon(Icons.arrow_back),
            ),
            title: _isEditing
                ? TextField(
                    controller: _titleController,
                    focusNode: _titleFocusNode,
                    readOnly: _isClosing,
                    selectAllOnFocus: false,
                    autofocus: !_isExistingEntry && widget.focusTitle,
                    onChanged: (_) => _onTextChanged(),
                    style: Theme.of(context).textTheme.titleLarge,
                    decoration: InputDecoration(
                      border: InputBorder.none,
                      hintText: '写日记',
                      hintStyle: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  )
                : _DiaryReadText(
                    onEdit: (position) =>
                        _enterEditMode(position: position, title: true),
                    child: Text(
                      readTitle.trim().isEmpty ? '日记' : readTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: readTitle.trim().isEmpty
                          ? TextStyle(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant,
                            )
                          : null,
                    ),
                  ),
            actions: [
              if (!_isEditing && widget.onNavigate != null) ...[
                IconButton(
                  tooltip: '上一篇',
                  onPressed: () => widget.onNavigate!(-1),
                  icon: const Icon(Icons.chevron_left),
                ),
                IconButton(
                  tooltip: '下一篇',
                  onPressed: () => widget.onNavigate!(1),
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
              if (_isEditing)
                TextButton(
                  onPressed: _isBootstrapping || _isClosing
                      ? null
                      : () => _closeEditor(action: _LeaveAction.save),
                  child: const Text('完成'),
                ),
              if (_isEditing)
                IconButton(
                  tooltip: '更多',
                  onPressed: _isClosing ? null : _openEditorMenu,
                  icon: const Icon(Icons.more_vert),
                ),
              if (!_isEditing && _isExistingEntry && !_isBootstrapping)
                IconButton(
                  tooltip: '更多',
                  onPressed: _openReadMenu,
                  icon: const Icon(Icons.more_vert),
                ),
            ],
          ),
          resizeToAvoidBottomInset: true,
          floatingActionButton: _isEditing
              ? null
              : FloatingActionButton(
                  heroTag: null,
                  onPressed: _enterEditMode,
                  child: const Icon(Icons.edit_outlined),
                ),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Column(
                children: [
                  _DiaryMetaBar(
                    isEditing: _isEditing,
                    dateLabel: _dateLabel,
                    location: _selectedLocation,
                    weather: _weather,
                    temperature: _temperature,
                    isLoadingLocation: _isLoadingLocation,
                    onOpenDate: _isEditing ? _openDatePicker : null,
                    onOpenLocation: _isEditing ? _openLocationMenu : null,
                    onOpenWeather: _isEditing ? _openWeatherMenu : null,
                  ),
                  Expanded(
                    child: _isEditing
                        ? (_isPreview
                            ? _MarkdownPreview(
                                text: _controller.text,
                                attachments: _attachments,
                                readImage: _readImage,
                              )
                            : Center(
                                child: ConstrainedBox(
                                  constraints:
                                      const BoxConstraints(maxWidth: 760),
                                  child: TextField(
                                    controller: _controller,
                                    focusNode: _focusNode,
                                    readOnly: _isClosing,
                                    autofocus:
                                        !_isExistingEntry && !widget.focusTitle,
                                    expands: true,
                                    maxLines: null,
                                    minLines: null,
                                    keyboardType: TextInputType.multiline,
                                    textAlignVertical: TextAlignVertical.top,
                                    style: const TextStyle(
                                      fontSize: 17,
                                      height: 1.72,
                                      letterSpacing: 0,
                                    ),
                                    decoration: InputDecoration(
                                      contentPadding: const EdgeInsets.fromLTRB(
                                          22, 22, 22, 28),
                                      border: InputBorder.none,
                                      enabledBorder: InputBorder.none,
                                      focusedBorder: InputBorder.none,
                                      filled: false,
                                      hintText: _placeholder,
                                    ),
                                  ),
                                ),
                              ))
                        : _DiaryReadView(
                            scrollKey: PageStorageKey(viewedVersion == null
                                ? 'diary-read-$_entryId'
                                : 'diary-read-$_entryId-${viewedVersion.kind.name}-${viewedVersion.recordedAt.toIso8601String()}'),
                            text: viewedVersion?.content ?? _controller.text,
                            onEdit: (position) =>
                                _enterEditMode(position: position),
                            attachments: viewedVersion?.attachments ?? _attachments,
                            readImage: _readImage,
                            isHistorical: viewedVersion != null,
                            isAnalyzing: _isAnalyzingDiary,
                            insightFuture: _insightFuture,
                            error: _analysisError,
                            onRefresh: () => _refreshInsight(),
                          ),
                  ),
                  if (_isEditing && _attachments.isNotEmpty)
                    _ImageStrip(
                      attachments: _attachments,
                      readImage: _readImage,
                      onInsert: _insertImageMarkdown,
                      onRemove: (attachment) {
                        setState(() {
                          _attachments.remove(attachment);
                          _hasUnsavedChanges = true;
                        });
                        if (_autoSave) {
                          _scheduleAutoSave();
                        }
                      },
                    ),
                  if (_isEditing)
                    SafeArea(
                      top: false,
                      child: _EditorAccessoryBar(
                        headingLevel: _headingLevel,
                        onHeading: _toggleHeading,
                        onHeadingLongPress: _chooseHeadingLevel,
                        onBold: () => _toggleMarkdown('**'),
                        onItalic: () => _toggleMarkdown('*'),
                        onQuote: _toggleQuote,
                        onList: _insertList,
                        onListLongPress: _chooseListStyle,
                        onDivider: _insertDivider,
                        onImage: _pickImages,
                        onUndo: _undo,
                        onRedo: _redo,
                        onAiFix: _runAiFix,
                        onAiFixLongPress: _openAiFixMenu,
                        canUndo: _canUndo,
                        canRedo: _canRedo,
                        canAiFix: _canAiFix,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return widget.onNavigate == null ? SelectionArea(child: page) : page;
  }

  Future<void> _saveWithFeedback() async {
    try {
      await _waitForPendingAutoSave();
      if (!mounted || _isClosing || !_isEditing) return;
      final entry = await _saveEntry();
      if (mounted && entry != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已保存')));
      }
    } on Exception catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存失败：$error')));
      }
    }
  }

  Future<void> _navigateFromEditor(int direction) async {
    if (_isClosing) return;
    _isClosing = true;
    try {
      if (_hasUnsavedChanges) {
        if (!_autoSave && await _confirmLeave() != _LeaveAction.save) return;
        if (!mounted) return;
        _cancelPendingAutoSave();
        await _autoSaveTail;
        if (await _saveEntry() == null) return;
      }
      if (!mounted) return;
      _returnToReading();
      widget.onNavigate?.call(direction);
    } on Exception catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存失败：$error')));
      }
    } finally {
      _isClosing = false;
    }
  }
}

class DiaryReadingSequence {
  const DiaryReadingSequence(this.id, this.ids, {this.onEntryEdited});

  final String id;
  final List<String> ids;
  final VoidCallback? onEntryEdited;
}

ScrollBehavior diaryPageScrollBehavior(BuildContext context) {
  final inherited = ScrollConfiguration.of(context);
  return inherited.copyWith(dragDevices: {
    ...inherited.dragDevices,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
  });
}

class DiaryReader extends StatefulWidget {
  const DiaryReader({
    super.key,
    required this.sequence,
    this.onDismissFromEdge,
  });

  final DiaryReadingSequence sequence;
  final VoidCallback? onDismissFromEdge;

  @override
  State<DiaryReader> createState() => _DiaryReaderState();
}

class _DiaryReaderState extends State<DiaryReader> {
  late final List<String> _ids =
      widget.sequence.ids.contains(widget.sequence.id)
          ? widget.sequence.ids
          : [widget.sequence.id];
  late int _page = _ids.indexOf(widget.sequence.id) + 1;
  late final _controller = PageController(initialPage: _page);
  bool _editing = false;
  bool _leaving = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _move(int direction) {
    if (!_controller.hasClients || _leaving) return;
    final next = _page + direction;
    if (next < 0 || next > _ids.length) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.jumpToPage(next);
      if (next == 0) _close(fromPageEdge: true);
      return;
    }
    _controller.animateToPage(next,
        duration: AppMotion.page, curve: AppMotion.settle);
  }

  void _close({bool fromPageEdge = false}) {
    if (_leaving) return;
    _leaving = true;
    if (fromPageEdge) widget.onDismissFromEdge?.call();
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final reader = Focus(
      autofocus: true,
      onKeyEvent: (_, event) {
        if (_editing || event is! KeyDownEvent) return KeyEventResult.ignored;
        switch (event.logicalKey) {
          case LogicalKeyboardKey.escape:
            _close();
          case LogicalKeyboardKey.arrowLeft:
            _move(-1);
          case LogicalKeyboardKey.arrowRight:
            _move(1);
          default:
            return KeyEventResult.ignored;
        }
        return KeyEventResult.handled;
      },
      child: NotificationListener<ScrollEndNotification>(
        onNotification: (notification) {
          if (notification.depth == 0 && _controller.page == 0 && !_leaving) {
            final binding = WidgetsBinding.instance;
            binding.addPostFrameCallback((_) {
              if (mounted && _controller.hasClients && _controller.page == 0) {
                _close(fromPageEdge: true);
              }
            });
            // A drag ending at the page edge may leave no frame scheduled.
            binding.ensureVisualUpdate();
          }
          return false;
        },
        child: PageView.builder(
          controller: _controller,
          physics: _editing ? const NeverScrollableScrollPhysics() : null,
          scrollBehavior: diaryPageScrollBehavior(context),
          itemCount: _ids.length + 1,
          onPageChanged: (page) => _page = page,
          itemBuilder: (context, index) {
            if (index == 0) return const SizedBox.expand();
            final id = _ids[index - 1];
            return DiaryEditPage(
              key: ValueKey(id),
              entryId: id,
              onEditingChanged: (editing) => setState(() => _editing = editing),
              onNavigate: _move,
              onEntryEdited: widget.sequence.onEntryEdited,
            );
          },
        ),
      ),
    );
    // Let the inner PageView claim horizontal drags before text selection.
    return SelectionArea(child: reader);
  }
}

class _DiaryMetaBar extends StatelessWidget {
  const _DiaryMetaBar({
    required this.isEditing,
    required this.dateLabel,
    required this.location,
    required this.weather,
    required this.temperature,
    required this.isLoadingLocation,
    required this.onOpenDate,
    required this.onOpenLocation,
    required this.onOpenWeather,
  });

  final bool isEditing;
  final String dateLabel;
  final String location;
  final String weather;
  final String? temperature;
  final bool isLoadingLocation;
  final VoidCallback? onOpenDate;
  final VoidCallback? onOpenLocation;
  final VoidCallback? onOpenWeather;

  @override
  Widget build(BuildContext context) {
    final baseWeather = weather.trim().isEmpty ? '天气' : weather;
    final temperatureLabel = _temperatureLabel(temperature);
    final weatherLabel = temperatureLabel == null
        ? baseWeather
        : '$baseWeather $temperatureLabel';

    final locationLabel = _locationLabel(location, isLoadingLocation);

    if (!isEditing) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(22, 2, 22, 10),
        child: Center(
          child: Container(
            width: double.infinity,
            constraints: const BoxConstraints(maxWidth: 760),
            child: Align(
              alignment: Alignment.centerLeft,
              child: _ReadMetaTags(
                dateLabel: dateLabel,
                locationLabel: locationLabel,
                weatherLabel: weatherLabel.trim().isEmpty ? '天气' : weatherLabel,
              ),
            ),
          ),
        ),
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          bottom:
              BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
        ),
      ),
      child: SizedBox(
        height: 48,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 7),
          children: [
            _MetaPill(
              icon: Icons.calendar_today_outlined,
              label: dateLabel,
              onTap: onOpenDate,
            ),
            const SizedBox(width: 8),
            _MetaPill(
              icon: Icons.place_outlined,
              label: locationLabel,
              isLoading: isLoadingLocation,
              onTap: isLoadingLocation ? null : onOpenLocation,
            ),
            const SizedBox(width: 8),
            _MetaPill(
              icon: _weatherMaterialIcon(weather),
              label: weatherLabel.trim().isEmpty ? '天气' : weatherLabel,
              onTap: onOpenWeather,
            ),
          ],
        ),
      ),
    );
  }

  IconData _weatherMaterialIcon(String weather) {
    if (weather.contains('雨')) return Icons.water_drop_outlined;
    if (weather.contains('雪')) return Icons.ac_unit;
    if (weather.contains('云')) return Icons.cloud_outlined;
    if (weather.contains('雾')) return Icons.blur_on;
    if (weather.contains('雷')) return Icons.thunderstorm_outlined;
    if (weather.contains('晴')) return Icons.wb_sunny_outlined;
    return Icons.thermostat_outlined;
  }

  String _locationLabel(String value, bool loading) {
    final trimmed = value.trim();
    if (loading && trimmed == '定位中') return '定位中';
    if (trimmed.isEmpty || trimmed == '定位中') return '未选择地点';
    return trimmed;
  }

  String? _temperatureLabel(String? value) {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    final normalized = trimmed
        .replaceFirst(RegExp(r'\s*(℃|°C|C|°)$', caseSensitive: false), '')
        .trim();
    return normalized.isEmpty ? null : '$normalized℃';
  }
}

class _MetaPill extends StatelessWidget {
  const _MetaPill({
    required this.icon,
    required this.label,
    required this.onTap,
    this.isLoading = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool isLoading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final shinen = theme.shinenColors;
    final enabled = onTap != null;
    final outline = shinen.cardBorderSide(theme.colorScheme.outlineVariant);
    final bg = switch (shinen.chipStyle) {
      ShinenChipStyle.softFill => theme.colorScheme.surface,
      ShinenChipStyle.tinted =>
        theme.colorScheme.primary.withValues(alpha: 0.08),
      ShinenChipStyle.outline => Colors.transparent,
      ShinenChipStyle.ghost => Colors.transparent,
    };
    return Material(
      color: bg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(
          shinen.chipStyle == ShinenChipStyle.tinted ? 14 : 999,
        ),
        side: outline,
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(
          shinen.chipStyle == ShinenChipStyle.tinted ? 14 : 999,
        ),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isLoading)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 1.6),
                )
              else
                Icon(
                  icon,
                  size: 15,
                  color: enabled
                      ? theme.colorScheme.primary
                      : theme.colorScheme.onSurfaceVariant,
                ),
              const SizedBox(width: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 220),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: enabled
                        ? theme.colorScheme.onSurface
                        : theme.colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w500,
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

class _ReadMetaTags extends StatelessWidget {
  const _ReadMetaTags({
    required this.dateLabel,
    required this.locationLabel,
    required this.weatherLabel,
  });

  final String dateLabel;
  final String locationLabel;
  final String weatherLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final shinen = theme.shinenColors;
    final style = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant.withValues(
        alpha: shinen.navStyle == ShinenNavStyle.dot ? 0.9 : 0.78,
      ),
      height: 1.45,
      fontWeight: FontWeight.w400,
    );
    final items = [
      dateLabel,
      locationLabel,
      if (weatherLabel.trim().isNotEmpty) weatherLabel,
    ];
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (shinen.navStyle == ShinenNavStyle.underline)
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0)
              Text('/',
                  style: style?.copyWith(color: theme.colorScheme.outline)),
            Text(items[i], style: style),
          ]
        else
          for (final item in items)
            DecoratedBox(
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest
                    .withValues(alpha: 0.42),
                borderRadius: BorderRadius.circular(
                  shinen.navStyle == ShinenNavStyle.pill ? 999 : 8,
                ),
                border: Border.all(color: theme.colorScheme.outlineVariant),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Text(item, style: style),
              ),
            ),
      ],
    );
  }
}

class _EditorAccessoryBar extends StatelessWidget {
  const _EditorAccessoryBar({
    required this.headingLevel,
    required this.onHeading,
    required this.onHeadingLongPress,
    required this.onBold,
    required this.onItalic,
    required this.onQuote,
    required this.onList,
    required this.onListLongPress,
    required this.onDivider,
    required this.onImage,
    required this.onUndo,
    required this.onRedo,
    required this.onAiFix,
    required this.onAiFixLongPress,
    required this.canUndo,
    required this.canRedo,
    required this.canAiFix,
  });

  final int headingLevel;
  final VoidCallback onHeading;
  final Future<void> Function([Offset? position]) onHeadingLongPress;
  final VoidCallback onBold;
  final VoidCallback onItalic;
  final VoidCallback onQuote;
  final VoidCallback onList;
  final Future<void> Function([Offset? position]) onListLongPress;
  final VoidCallback onDivider;
  final VoidCallback onImage;
  final VoidCallback onUndo;
  final VoidCallback onRedo;
  final VoidCallback onAiFix;
  final Future<void> Function([Offset? position]) onAiFixLongPress;
  final bool canUndo;
  final bool canRedo;
  final bool canAiFix;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface.withValues(alpha: 0.96),
        border: Border(top: BorderSide(color: colors.outlineVariant)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 7, 8, 7),
        child: Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GestureDetector(
                      onSecondaryTapDown: (details) =>
                          onHeadingLongPress(details.globalPosition),
                      onLongPressStart: (details) =>
                          onHeadingLongPress(details.globalPosition),
                      child: _ToolButton(
                        tooltip: '小标题',
                        onPressed: onHeading,
                        child: Text('H$headingLevel',
                            style:
                                const TextStyle(fontWeight: FontWeight.w700)),
                      ),
                    ),
                    _ToolButton(
                      tooltip: '加粗',
                      onPressed: onBold,
                      icon: Icons.format_bold,
                    ),
                    _ToolButton(
                      tooltip: '斜体',
                      onPressed: onItalic,
                      icon: Icons.format_italic,
                    ),
                    _ToolButton(
                      tooltip: '引用',
                      onPressed: onQuote,
                      icon: Icons.format_quote,
                    ),
                    GestureDetector(
                      onSecondaryTapDown: (details) =>
                          onListLongPress(details.globalPosition),
                      onLongPressStart: (details) =>
                          onListLongPress(details.globalPosition),
                      child: _ToolButton(
                        tooltip: '列表',
                        onPressed: onList,
                        icon: Icons.format_list_bulleted,
                      ),
                    ),
                    _ToolButton(
                      tooltip: '分割线',
                      onPressed: onDivider,
                      icon: Icons.horizontal_rule,
                    ),
                    _ToolButton(
                      tooltip: '图片',
                      onPressed: onImage,
                      icon: Icons.image_outlined,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
            _ToolButton(
              tooltip: '撤销',
              onPressed: canUndo ? onUndo : null,
              icon: Icons.undo,
            ),
            _ToolButton(
              tooltip: '重做',
              onPressed: canRedo ? onRedo : null,
              icon: Icons.redo,
            ),
            GestureDetector(
              onSecondaryTapDown: (details) =>
                  onAiFixLongPress(details.globalPosition),
              onLongPressStart: (details) =>
                  onAiFixLongPress(details.globalPosition),
              child: _ToolButton(
                tooltip: 'AI修复',
                onPressed: canAiFix ? onAiFix : null,
                icon: Icons.auto_fix_high,
                isProminent: true,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    required this.tooltip,
    required this.onPressed,
    this.icon,
    this.child,
    this.isProminent = false,
  });

  final String tooltip;
  final VoidCallback? onPressed;
  final IconData? icon;
  final Widget? child;
  final bool isProminent;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final enabled = onPressed != null;
    final foreground = isProminent && enabled
        ? colors.primary
        : enabled
            ? colors.onSurfaceVariant
            : colors.onSurface.withValues(alpha: 0.32);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 1),
      child: IconButton(
        tooltip: tooltip,
        visualDensity: VisualDensity.compact,
        constraints: const BoxConstraints.tightFor(width: 38, height: 38),
        style: IconButton.styleFrom(
          foregroundColor: foreground,
          backgroundColor: isProminent && enabled
              ? colors.primary.withValues(alpha: 0.10)
              : Colors.transparent,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
        onPressed: onPressed,
        icon: child ?? Icon(icon, size: 21),
      ),
    );
  }
}

enum _EditorMenuAction {
  history,
  togglePreview,
  toggleAutoSave,
  toggleAiFixMode,
  customAiFix,
  discard,
  delete
}

enum _AiFixMenuAction { toggleCustom, custom }

enum _ListStyle { unordered, ordered, checkbox }

enum _LeaveAction { save, discard, cancel }

class _DiaryPlaceholders {
  const _DiaryPlaceholders._();
  static const gentle = [
    '今天有什么一闪而过的小事？',
    '一句也行。趁它还没消失。',
    '随便写点什么，不一定要有意义。',
    '今天哪一刻，你差点忘了，但还是想记下来？',
    '不用很长。一句话的真实，胜过千言万语。',
    '哪怕只是“今天吃了很好吃的面”。',
    '有什么微小到不好意思发朋友圈的事？',
    '今天有没有哪一秒，世界突然安静了？'
  ];
  static const emotional = [
    '你此刻的感受，值得被看见。',
    '没有别人的目光，只有你自己的。',
    '今天，有什么不想忘掉的？',
    '那个不被理解的瞬间，是什么？',
    '如果没人问你今天过得好不好，这里会。',
    '今天有没有一句话，让你忍住了没说？',
    '所有的情绪，在这里都是被允许的。',
    '今天，你对自己温柔了吗？'
  ];
  static const perspective = [
    '今天学到的最小的一件事是什么？',
    '如果今天是一部电影，最精彩的那一幕是？',
    '今天，你和谁说了最多的话？',
    '今天的哪个决定，可能会影响明天？',
    '有没有一个瞬间，让你觉得“活着真好”？',
    '今天的你，和昨天的你，有什么不同？',
    '如果今天是一首歌，歌名会是什么？',
    '今天，什么让你多停留了几秒？'
  ];
  static const review = [
    '今天有什么事情，让你觉得有点难？',
    '有没有一件事，你处理得比上次更好了？',
    '今天有没有什么，是你想停下来的？',
    '如果明天可以重来，今天你会改变什么？',
    '今天有什么，是你想感谢自己的？',
    '那个小小的进步，你注意到了吗？',
    '今天有没有什么，让你觉得离想要的自己更近了？',
    '如果给今天的自己一个拥抱，因为什么？'
  ];
}

class _WeatherSheet extends StatefulWidget {
  const _WeatherSheet({required this.weather, required this.temperature});

  final String weather;
  final String? temperature;

  @override
  State<_WeatherSheet> createState() => _WeatherSheetState();
}

class _WeatherSheetState extends State<_WeatherSheet> {
  late String _weather = widget.weather;
  late final TextEditingController _temperatureController =
      TextEditingController(
          text: widget.temperature?.replaceAll('℃', '') ?? '');
  bool _showTemperature = true;

  static const _weatherOptions = [
    ('☀️', '晴'),
    ('⛅', '多云'),
    ('🌧️', '雨'),
    ('❄️', '雪'),
    ('🌫️', '雾'),
    ('⛈️', '雷雨')
  ];

  @override
  void initState() {
    super.initState();
    _showTemperature =
        widget.temperature != null && widget.temperature!.isNotEmpty;
  }

  @override
  void dispose() {
    _temperatureController.dispose();
    super.dispose();
  }

  void _submit({String? weather}) {
    final value = _temperatureController.text.trim();
    Navigator.of(context).pop(_WeatherEditResult(
        weather: weather ?? _weather,
        temperature: _showTemperature && value.isNotEmpty ? '$value℃' : null));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(
            left: 20,
            right: 20,
            bottom: MediaQuery.viewInsetsOf(context).bottom + 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('天气温度',
                style: theme.textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final option in _weatherOptions)
                  ChoiceChip(
                    label: Text('${option.$1} ${option.$2}'),
                    selected: _weather == option.$2,
                    onSelected: (_) => setState(() => _weather = option.$2),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _temperatureController,
              enabled: _showTemperature,
              keyboardType: TextInputType.number,
              decoration:
                  const InputDecoration(labelText: '温度', suffixText: '℃'),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('显示温度'),
              value: _showTemperature,
              onChanged: (value) => setState(() => _showTemperature = value),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                TextButton.icon(
                  onPressed: () => _submit(weather: ''),
                  icon: const Icon(Icons.clear),
                  label: const Text('清空'),
                ),
                const Spacer(),
                TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('取消')),
                const SizedBox(width: 8),
                FilledButton(onPressed: _submit, child: const Text('保存')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _WeatherEditResult {
  const _WeatherEditResult({required this.weather, required this.temperature});

  final String weather;
  final String? temperature;
}

class _LocationSheet extends StatefulWidget {
  const _LocationSheet({
    required this.recentLocations,
    required this.currentLocation,
    required this.weather,
    required this.temperature,
  });

  final List<LocationWeather> recentLocations;
  final String currentLocation;
  final String weather;
  final String? temperature;

  @override
  State<_LocationSheet> createState() => _LocationSheetState();
}

class _LocationSheetState extends State<_LocationSheet> {
  late final TextEditingController _manualController;

  String get _initialLocation =>
      widget.currentLocation == '未选择地点' || widget.currentLocation == '点击选择地点'
          ? ''
          : widget.currentLocation;

  @override
  void initState() {
    super.initState();
    _manualController = TextEditingController(text: _initialLocation);
  }

  @override
  void dispose() {
    _manualController.dispose();
    super.dispose();
  }

  Future<void> _openMapPicker() async {
    final result = await Navigator.of(context).push<LocationWeather>(
      MaterialPageRoute(
        builder: (_) => MapPickerPage(
          weather: widget.weather,
          temperature: widget.temperature,
        ),
      ),
    );
    if (result == null || !mounted) return;
    Navigator.of(context).pop(result);
  }

  void _submitManualLocation() {
    final location = _manualController.text.trim();
    if (location.isEmpty) return;
    Navigator.of(context).pop(LocationWeather(
      latitude: 0,
      longitude: 0,
      locationName: location,
      weather: widget.weather,
      temperature: widget.temperature ?? '',
    ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          bottom: MediaQuery.viewInsetsOf(context).bottom + 20,
        ),
        child: ListView(
          shrinkWrap: true,
          children: [
            Text('选择地点',
                style: theme.textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 14),
            TextField(
              controller: _manualController,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submitManualLocation(),
              decoration: InputDecoration(
                labelText: '手动输入地点',
                hintText: '例如：上海 · 徐汇，或者家附近的咖啡店',
                prefixIcon: const Icon(Icons.edit_location_alt_outlined),
                suffixIcon: IconButton(
                  tooltip: '使用输入地点',
                  onPressed: _submitManualLocation,
                  icon: const Icon(Icons.check),
                ),
              ),
            ),
            const SizedBox(height: 12),
            ListTile(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              leading: const Icon(Icons.my_location_outlined),
              title: Text(
                  '当前（${_initialLocation.isEmpty ? '未选择地点' : _initialLocation}）'),
              subtitle: Text([
                widget.weather,
                if (widget.temperature?.isNotEmpty ?? false)
                  widget.temperature!,
              ].join(' · ')),
              onTap: _initialLocation.isEmpty
                  ? null
                  : () => Navigator.of(context).pop(LocationWeather(
                        latitude: 0,
                        longitude: 0,
                        locationName: _initialLocation,
                        weather: widget.weather,
                        temperature: widget.temperature ?? '',
                      )),
            ),
            const SizedBox(height: 10),
            ListTile(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              leading: const Icon(Icons.map_outlined),
              title: const Text('地图选点'),
              subtitle: const Text('搜索地点、定位或移动地图中心点'),
              trailing: const Icon(Icons.chevron_right),
              onTap: _openMapPicker,
            ),
            const Divider(height: 28),
            Text('最近使用', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 6),
            if (widget.recentLocations.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text('无最近使用的地点',
                    style: Theme.of(context)
                        .textTheme
                        .bodyMedium
                        ?.copyWith(color: Theme.of(context).disabledColor)),
              )
            else
              for (final item in widget.recentLocations)
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  leading: const Icon(Icons.history),
                  title: Text(item.locationName),
                  subtitle: Text([
                    item.weather,
                    if (item.temperature.isNotEmpty) item.temperature,
                  ].join(' · ')),
                  onTap: () => Navigator.of(context).pop(item),
                ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('取消'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ImageStrip extends StatelessWidget {
  const _ImageStrip({
    required this.attachments,
    required this.readImage,
    required this.onInsert,
    required this.onRemove,
  });

  final List<DiaryAttachment> attachments;
  final Future<Uint8List?> Function(DiaryAttachment) readImage;
  final ValueChanged<DiaryAttachment> onInsert;
  final ValueChanged<DiaryAttachment> onRemove;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 104,
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        scrollDirection: Axis.horizontal,
        itemBuilder: (context, index) {
          final attachment = attachments[index];
          return Stack(
            children: [
              InkWell(
                onTap: () => onInsert(attachment),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: _AttachmentImage(
                    attachment: attachment,
                    readImage: readImage,
                    width: 88,
                    height: 88,
                    fit: BoxFit.cover,
                  ),
                ),
              ),
              Positioned(
                right: 2,
                top: 2,
                child: IconButton.filledTonal(
                  visualDensity: VisualDensity.compact,
                  onPressed: () => onRemove(attachment),
                  icon: const Icon(Icons.close, size: 16),
                ),
              ),
            ],
          );
        },
        separatorBuilder: (_, __) => const SizedBox(width: 10),
        itemCount: attachments.length,
      ),
    );
  }
}

class _AttachmentImage extends StatelessWidget {
  const _AttachmentImage({
    required this.attachment,
    required this.readImage,
    this.width,
    this.height,
    this.fit,
  });

  final DiaryAttachment attachment;
  final Future<Uint8List?> Function(DiaryAttachment) readImage;
  final double? width;
  final double? height;
  final BoxFit? fit;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: readImage(attachment),
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        if (bytes == null || bytes.isEmpty) {
          return Container(
            width: width,
            height: height,
            alignment: Alignment.center,
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: const Icon(Icons.image_not_supported_outlined, size: 20),
          );
        }
        return Image.memory(bytes, width: width, height: height, fit: fit);
      },
    );
  }
}

class _DiaryReadView extends StatelessWidget {
  const _DiaryReadView({
    required this.scrollKey,
    required this.text,
    required this.onEdit,
    required this.attachments,
    required this.readImage,
    required this.isHistorical,
    required this.isAnalyzing,
    required this.insightFuture,
    required this.error,
    required this.onRefresh,
  });

  final PageStorageKey<String> scrollKey;
  final String text;
  final ValueChanged<TextPosition> onEdit;
  final List<DiaryAttachment> attachments;
  final Future<Uint8List?> Function(DiaryAttachment) readImage;
  final bool isHistorical;
  final bool isAnalyzing;
  final Future<_ReadInsightData>? insightFuture;
  final String? error;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final lines = text.isEmpty ? ['还没有内容。'] : text.split('\n');
    final paragraphs = <Widget>[];
    var offset = 0;
    for (final line in lines) {
      final lineOffset = offset;
      paragraphs.add(_PreviewLine(
        line: line,
        attachments: attachments,
        readImage: readImage,
        onEdit: (position) => onEdit(TextPosition(
          offset: lineOffset + position.offset,
          affinity: position.affinity,
        )),
      ));
      offset += line.length + 1;
    }
    if (isHistorical) {
      final inlineImageIds = RegExp(r'^!\[[^\]]*\]\(shinen-media://([^)]+)\)$',
              multiLine: true)
          .allMatches(text)
          .map((match) => match.group(1))
          .toSet();
      for (final attachment in attachments) {
        if (inlineImageIds.contains(attachment.id)) continue;
        paragraphs.add(Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _AttachmentImage(
            attachment: attachment,
            readImage: readImage,
            fit: BoxFit.contain,
          ),
        ));
      }
    }
    const editButtonClearance = 56.0 + kFloatingActionButtonMargin + 8.0;
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.paddingOf(context).bottom + editButtonClearance,
      ),
      child: ListView(
        key: scrollKey,
        padding: const EdgeInsets.fromLTRB(22, 18, 22, 16),
        children: [
          ...paragraphs,
          const SizedBox(height: 26),
          _SoftDivider(),
          const SizedBox(height: 20),
          if (!isHistorical)
            _ReadInsightSection(
              isAnalyzing: isAnalyzing,
              insightFuture: insightFuture,
              error: error,
              onRefresh: onRefresh,
            ),
          const SizedBox(height: 24),
          const _ReadEndMark(),
        ],
      ),
    );
  }
}

class _SoftDivider extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Center(
      child: SizedBox(
        width: 92,
        height: 12,
        child: CustomPaint(
          painter: _InkWashDividerPainter(
            color: Theme.of(context).colorScheme.outline,
          ),
        ),
      ),
    );
  }
}

class _InkWashDividerPainter extends CustomPainter {
  const _InkWashDividerPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final centerY = size.height * 0.52;
    final shader = LinearGradient(
      colors: [
        color.withValues(alpha: 0),
        color.withValues(alpha: 0.30),
        color.withValues(alpha: 0.78),
        color.withValues(alpha: 0.30),
        color.withValues(alpha: 0),
      ],
      stops: const [0, 0.22, 0.52, 0.82, 1],
    ).createShader(Offset.zero & size);

    final basePaint = Paint()
      ..shader = shader
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 1.6;

    final path = Path()
      ..moveTo(0, centerY + 0.8)
      ..cubicTo(size.width * 0.24, centerY - 0.9, size.width * 0.46,
          centerY + 0.9, size.width * 0.66, centerY)
      ..cubicTo(size.width * 0.78, centerY - 0.5, size.width * 0.9,
          centerY + 0.4, size.width, centerY - 0.2);
    canvas.drawPath(path, basePaint);

    final corePaint = Paint()
      ..color = color.withValues(alpha: 0.34)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2.6;
    canvas.drawLine(
      Offset(size.width * 0.39, centerY + 0.1),
      Offset(size.width * 0.62, centerY - 0.1),
      corePaint,
    );

    final washPaint = Paint()
      ..color = color.withValues(alpha: 0.12)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 4.2;
    canvas.drawLine(
      Offset(size.width * 0.45, centerY + 0.5),
      Offset(size.width * 0.56, centerY + 0.2),
      washPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _InkWashDividerPainter oldDelegate) {
    return oldDelegate.color != color;
  }
}

class _ReadEndMark extends StatelessWidget {
  const _ReadEndMark();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.outline.withValues(alpha: 0.72);
    return Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 18, height: 1, color: color.withValues(alpha: 0.42)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Text(
              'END',
              style: theme.textTheme.labelSmall?.copyWith(
                color: color,
                letterSpacing: 1.8,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Container(width: 18, height: 1, color: color.withValues(alpha: 0.42)),
        ],
      ),
    );
  }
}

class _ReadInsightSection extends StatelessWidget {
  const _ReadInsightSection({
    required this.isAnalyzing,
    required this.insightFuture,
    required this.error,
    required this.onRefresh,
  });

  final bool isAnalyzing;
  final Future<_ReadInsightData>? insightFuture;
  final String? error;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    if (isAnalyzing) return const _InsightLoadingBlock();
    return FutureBuilder<_ReadInsightData>(
      future: insightFuture,
      builder: (context, snapshot) {
        final data = snapshot.data;
        final status = data?.status;
        final summary = data?.summary;
        final busy = status?.state == DiaryAnalysisState.queued ||
            status?.state == DiaryAnalysisState.analyzing;
        final verified =
            data?.proposalAnchored == true && data?.proposalReplaced != true;
        final analysis = verified
            ? summary!.dayAnalysisText
            : summary?.dayProposal != null
                ? ''
                : data?.insight?.reflection.trim() ?? '';
        final copyStatus = error ??
            switch (status?.state) {
              DiaryAnalysisState.failed ||
              DiaryAnalysisState.incomplete ||
              DiaryAnalysisState.queued ||
              DiaryAnalysisState.analyzing =>
                status?.message ?? '分析未完成',
              _ when summary?.dayProposal != null && !verified =>
                '原文有变化，分析待复核。',
              _ => null,
            };
        final Widget content = error != null
            ? _InsightErrorBlock(message: error!)
            : switch (status?.state) {
                DiaryAnalysisState.failed =>
                  _InsightErrorBlock(message: status?.message ?? '分析失败'),
                DiaryAnalysisState.incomplete => _InsightIncompleteBlock(
                    message: status?.message ?? '分析未完成，稍后可以重新分析。'),
                DiaryAnalysisState.queued ||
                DiaryAnalysisState.analyzing =>
                  _InsightLoadingBlock(message: status?.message),
                _
                    when data?.proposalReplaced == true ||
                        (summary?.dayProposal != null && !verified) =>
                  const Text('原文有变化，分析待复核。'),
                _ when analysis.isEmpty && data?.insight != null =>
                  const Text('这篇日记暂时没有可核对的分析。'),
                _ when analysis.isEmpty => const _InsightEmptyBlock(),
                _ => SimpleMarkdownText(text: analysis),
              };
        final showRelated = !busy &&
            error == null &&
            analysis.isNotEmpty &&
            (status == null || status.state == DiaryAnalysisState.completed);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (data?.source case final source?
                    when data?.developerMode == true)
                  SummaryCopyButton(
                    title: '日记分析',
                    buildText: () => diaryAnalysisCopyText(
                      source: source,
                      analysis: copyStatus == null ? analysis : '',
                      summary: summary,
                      insight: data?.insight,
                      status: copyStatus,
                    ),
                    style: IconButton.styleFrom(iconSize: 17),
                  ),
                IconButton(
                  tooltip: '重新分析',
                  onPressed: busy ? null : onRefresh,
                  icon: const Icon(Icons.refresh, size: 18),
                ),
              ],
            ),
            const SizedBox(height: 8),
            content,
            if (showRelated && data!.relatedEntries.isNotEmpty) ...[
              const SizedBox(height: 22),
              RelatedDiaryList(entries: data.relatedEntries),
            ],
          ],
        );
      },
    );
  }
}

class RelatedDiaryList extends StatelessWidget {
  const RelatedDiaryList({super.key, required this.entries});

  final List<DiaryEntry> entries;

  static Future<List<DiaryEntry>> load(
      DiaryInsight? insight, DiaryRepository repository) async {
    if (insight == null) return const [];
    final ids = {
      for (final memory in insight.relatedMemories)
        if (memory.entryId case final id?
            when id.isNotEmpty && id != insight.entryId)
          id,
    };
    if (ids.isEmpty) return const [];
    final entries = await repository.getEntriesByIds(ids);
    final byId = {for (final entry in entries) entry.id: entry};
    return [
      for (final id in ids)
        if (byId[id] case final entry?) entry,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ExpansionTile(
      title: Text('关联日记 ${entries.length} 篇', style: theme.textTheme.titleSmall),
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 6),
      expandedAlignment: Alignment.centerLeft,
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      shape: const Border(),
      collapsedShape: const Border(),
      children: [
        for (final entry in entries)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: DiaryPreviewLink(
              entryId: entry.id,
              inline: true,
              title:
                  '${entry.dayKey}  ${entry.title?.trim().isNotEmpty == true ? entry.title!.trim() : entry.bodyPreview.split('\n').first.trim()}',
            ),
          ),
      ],
    );
  }
}

class _InsightLoadingBlock extends StatefulWidget {
  const _InsightLoadingBlock({this.message});

  final String? message;

  @override
  State<_InsightLoadingBlock> createState() => _InsightLoadingBlockState();
}

class _InsightLoadingBlockState extends State<_InsightLoadingBlock>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) => Opacity(
        opacity: 0.45 + _controller.value * 0.35,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(width: 10),
                Text('正在分析这篇日记',
                    style:
                        TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
              ],
            ),
            const SizedBox(height: 10),
            Text(widget.message ?? '分析中'),
          ],
        ),
      ),
    );
  }
}

class _InsightIncompleteBlock extends StatelessWidget {
  const _InsightIncompleteBlock({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('分析未完成',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
        const SizedBox(height: 10),
        Text(message),
        const SizedBox(height: 8),
        Text(
          '可以稍后点底部刷新重新分析。',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}

class _InsightEmptyBlock extends StatelessWidget {
  const _InsightEmptyBlock();

  @override
  Widget build(BuildContext context) {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('还没有分析结果',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
        SizedBox(height: 10),
        Text('等待分析'),
      ],
    );
  }
}

class _InsightErrorBlock extends StatelessWidget {
  const _InsightErrorBlock({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('分析失败',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
        const SizedBox(height: 10),
        Text(message),
      ],
    );
  }
}

class _ReadInsightData {
  const _ReadInsightData({
    required this.insight,
    required this.status,
    required this.source,
    required this.summary,
    required this.developerMode,
    required this.relatedEntries,
    this.proposalAnchored = false,
    this.proposalReplaced = false,
  });

  final DiaryInsight? insight;
  final DiaryAnalysisStatus? status;
  final DiaryEntry? source;
  final EntrySummary? summary;
  final bool developerMode;
  final List<DiaryEntry> relatedEntries;
  final bool proposalAnchored;
  final bool proposalReplaced;
}

class _MarkdownPreview extends StatelessWidget {
  const _MarkdownPreview({
    required this.text,
    required this.attachments,
    required this.readImage,
  });

  final String text;
  final List<DiaryAttachment> attachments;
  final Future<Uint8List?> Function(DiaryAttachment) readImage;

  @override
  Widget build(BuildContext context) {
    final lines = text.isEmpty ? ['还没有内容。'] : text.split('\n');
    return ListView(
      padding: const EdgeInsets.fromLTRB(22, 22, 22, 28),
      children: [
        for (final line in lines)
          _PreviewLine(
            line: line,
            attachments: attachments,
            readImage: readImage,
          ),
      ],
    );
  }
}

class _PreviewLine extends StatelessWidget {
  const _PreviewLine({
    required this.line,
    required this.attachments,
    required this.readImage,
    this.onEdit,
  });

  final String line;
  final List<DiaryAttachment> attachments;
  final Future<Uint8List?> Function(DiaryAttachment) readImage;
  final ValueChanged<TextPosition>? onEdit;

  Widget _text({int prefixLength = 0, TextStyle? style}) {
    final child = Text(line.substring(prefixLength), style: style);
    final edit = onEdit;
    if (edit == null) return child;
    return _DiaryReadText(
      onEdit: (position) => edit(TextPosition(
        offset: prefixLength + position.offset,
        affinity: position.affinity,
      )),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (line.startsWith('# ')) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: _text(
          prefixLength: 2,
          style: Theme.of(context).textTheme.headlineSmall,
        ),
      );
    }
    if (line.startsWith('> ')) {
      return Card(
        elevation: 0,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: _text(prefixLength: 2),
        ),
      );
    }
    final imageMatch = RegExp(r'^!\[[^\]]*\]\(([^)]+)\)$').firstMatch(line);
    if (imageMatch != null) {
      final path = imageMatch.group(1)!;
      final internal = RegExp(r'^shinen-media://(.+)$').firstMatch(path);
      if (internal != null) {
        final id = internal.group(1)!;
        final attachment =
            attachments.where((item) => item.id == id).firstOrNull;
        if (attachment != null) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: _AttachmentImage(
                attachment: attachment,
                readImage: readImage,
                fit: BoxFit.contain,
              ),
            ),
          );
        }
      }
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: kIsWeb
              ? Image.network(path,
                  errorBuilder: (_, __, ___) => const Text('图片无法加载'))
              : Image.file(File(path),
                  errorBuilder: (_, __, ___) => const Text('图片无法加载')),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: _text(),
    );
  }
}

class _DiaryReadText extends StatefulWidget {
  const _DiaryReadText({required this.child, required this.onEdit});

  final Text child;
  final ValueChanged<TextPosition> onEdit;

  @override
  State<_DiaryReadText> createState() => _DiaryReadTextState();
}

class _DiaryReadTextState extends State<_DiaryReadText> {
  Offset? _tapPosition;

  RenderParagraph? _findParagraph(RenderObject? object) {
    if (object is RenderParagraph) return object;
    RenderParagraph? paragraph;
    object?.visitChildren((child) => paragraph ??= _findParagraph(child));
    return paragraph;
  }

  void _editAtTap() {
    final tap = _tapPosition;
    final paragraph = _findParagraph(context.findRenderObject());
    if (tap == null || paragraph == null) return;
    widget.onEdit(paragraph.getPositionForOffset(paragraph.globalToLocal(tap)));
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onDoubleTapDown: (details) => _tapPosition = details.globalPosition,
      onDoubleTap: _editAtTap,
      child: widget.child,
    );
  }
}
