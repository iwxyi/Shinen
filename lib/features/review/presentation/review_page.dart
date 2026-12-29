import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FontFeature;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import '../../../core/theme/memory_cards.dart';
import '../../diary/presentation/diary_summaries.dart';
import '../../../core/theme/scene_paper.dart';
import '../../../core/theme/theme_engine.dart';
import '../../../core/theme/memory_atlas.dart';
import '../../diary/presentation/diary_color_picker.dart';
import 'package:trace_stone/data/repositories/sync_preferences.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/routing/app_routes.dart';
import '../../../core/theme/app_motion.dart';
import '../../ai_insight/presentation/summary_copy_button.dart';
import '../../diary/presentation/diary_edit_page.dart';
import '../../diary/presentation/diary_preview_dialog.dart';
import '../../diary/presentation/diary_surface_transition.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/simple_markdown_text.dart';
import '../../../data/models/ai_analysis_job.dart';
import '../../../data/models/diary_entry.dart';
import '../../../data/models/period_summary.dart';
import '../../../data/repositories/ai_analysis_queue_bus.dart';
import '../../../data/repositories/ai_analysis_queue_repository.dart';
import '../../../data/repositories/diary_change_bus.dart';
import '../../../data/repositories/diary_repository.dart';
import '../../../data/repositories/developer_settings_repository.dart';
import '../../../data/repositories/memory_repository.dart';
import '../../../data/repositories/period_summary_repository.dart';
import '../../../data/services/ai_analysis_queue_runner.dart';

class ReviewPage extends StatefulWidget {
  const ReviewPage({super.key, this.active = true, this.activity, this.initialPeriod});

  /// Explicit navigation must not change the user's preferred calendar tab.
  final ({PeriodSummaryType type, DateTime date})? initialPeriod;

  final bool active;
  final ValueListenable<bool>? activity;

  @override
  State<ReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends State<ReviewPage> {
  bool _routeCurrent = true;
  bool _entriesDirty = false;

  bool get _visible =>
      (widget.activity?.value ?? widget.active) && _routeCurrent;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _routeCurrent = ModalRoute.isCurrentOf(context) ?? true;
    _flushRefresh();
  }

  @override
  void didUpdateWidget(covariant ReviewPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activity != widget.activity) {
      oldWidget.activity?.removeListener(_flushRefresh);
      widget.activity?.addListener(_flushRefresh);
    }
    _flushRefresh();
  }

  void _flushRefresh() {
    if (!_visible) return;
    if (_entriesDirty) _refreshEntries();
  }

  final _repository = const DiaryRepository();
  int _selectedIndex = 2;
  bool _classic=false;

  @override
  void initState() {
    super.initState();
    widget.activity?.addListener(_flushRefresh);
    DiaryChangeBus.version.addListener(_refreshEntries);
    final period = widget.initialPeriod;
    if (period == null) {
      _loadViewPreference();
    } else {
      _selectedIndex = period.type == PeriodSummaryType.year ? 0 : 1;
      _selectedYear = period.date.year;
      _selectedMonth = _selectedDay = DateTime(period.date.year, period.date.month);
      _hasOpenedMonth = _selectedIndex == 1;
    }
    _loadEntries(showLoading: true);
  }

  Future<void> _loadViewPreference() async {
    final prefs = await SharedPreferences.getInstance();
    final selectedIndex = _safeGetInt(prefs, 'review.selectedIndex');
    if (selectedIndex == null || !mounted) return;
    setState(() => _selectedIndex = selectedIndex.clamp(0, 2));
    _loadEntries();
  }

  Future<void> _saveViewPreference(int index) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('review.selectedIndex', index);
  }

  int? _safeGetInt(SharedPreferences prefs, String key) {
    try {
      final value = prefs.get(key);
      return value is int ? value : null;
    } on Object {
      return null;
    }
  }

  @override
  void dispose() {
    widget.activity?.removeListener(_flushRefresh);
    DiaryChangeBus.version.removeListener(_refreshEntries);
    super.dispose();
  }

  void _refreshEntries() {
    _dateIndex = null;
    if (!_visible) {
      _entriesDirty = true;
      return;
    }
    _entriesDirty = false;
    _loadEntries();
  }

  int? _selectedYear;
  DateTime _selectedMonth = DateTime(DateTime.now().year, DateTime.now().month);
  DateTime _selectedDay =
      DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day);
  bool _hasOpenedMonth = false;
  final Set<String> _selectedIds = <String>{};
  List<DiaryEntry> _entries = const [];
  Future<_ReviewDateIndex>? _dateIndex;
  Map<String, String> _entryDates = const {};
  Map<String, int> _dayCounts = const {};
  _ReviewDateIndex? _calendarIndex;
  int _loadedDayCount = 14;
  bool _loadingMore = false;

  Future<void> _loadMoreEntries() async {
    if (_loadingMore || _selectedIndex != 2) return;
    if (_loadedDayCount >= _dayCounts.length) return;
    _loadingMore = true;
    _loadedDayCount += 14;
    try {
      await _loadEntries();
    } finally {
      _loadingMore = false;
    }
  }

  Object? _entriesError;
  bool _isLoadingEntries = true;
  int _entriesLoadGeneration = 0;

  bool get _isSelectionMode => _selectedIds.isNotEmpty;

  Future<void> _colorSelected() async {
    final ids = Set<String>.of(_selectedIds);
    final colors = _entries.where((entry) => ids.contains(entry.id))
        .map((entry) => entry.backgroundColor).toSet();
    final color = await showDiaryColorPicker(
      context,
      selected: colors.length == 1 ? colors.single : null,
    );
    if (!mounted || color == null) return;
    try {
      await _repository.setBackgroundColor(ids, color);
      if (mounted) setState(() => _selectedIds.clear());
    } on Object {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('日记颜色保存失败，请重试')),
      );
    }
  }

  void _toggleSelection(String id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
      } else {
        _selectedIds.add(id);
      }
    });
  }

  Future<void> _deleteSelected() async {
    if (_selectedIds.isEmpty) return;
    await _repository.moveManyToTrash(_selectedIds);
    setState(() {
      _selectedIds.clear();
    });
    _loadEntries();
  }

  Future<DiaryReadingSequence?> _readerSequence(String id) async {
    if (_isSelectionMode) {
      _toggleSelection(id);
      return null;
    }
    final ids = await _repository.chronologicalIds({
      for (final item in _entryDates.entries)
        if (_selectedIndex != 0 ||
            item.value.startsWith('$_selectedYear-') ||
            item.key == id)
          item.key: item.value,
    });
    return DiaryReadingSequence(id, ids);
  }

  Future<void> _openEntry(String id, BuildContext origin) async {
    final source = ModalRoute.of(context);
    final reading = await _readerSequence(id);
    if (reading == null || !mounted || !origin.mounted || source?.isCurrent == false) return;
    Navigator.of(context).pushNamed(
      AppRoutes.diaryEditPath(id),
      arguments: DiaryRouteArguments(
        reading: reading,
        motion: DiarySurfaceMotion(() => origin,
            reduced: MediaQuery.disableAnimationsOf(origin)),
      ),
    );
  }

  void _startSelection(String id) => _toggleSelection(id);

  String get _appBarTitle =>
      _isSelectionMode ? '已选择 ${_selectedIds.length} 篇' : '时光';

  Future<void> _loadEntries({bool showLoading = false}) async {
    final generation = ++_entriesLoadGeneration;
    if (showLoading && mounted) {
      setState(() {
        _isLoadingEntries = true;
        _entriesError = null;
      });
    }
    try {
      final index = await (_dateIndex ??=
          _repository.listEntryDates().then(_ReviewDateIndex.new));
      if (!mounted || generation != _entriesLoadGeneration) return;
      final isMonthView = _selectedIndex == 1;
      var month = _selectedMonth;
      var selectedDay = _selectedDay;
      if (isMonthView &&
          !_hasOpenedMonth &&
          index.months.isNotEmpty &&
          !index.datesByMonth.containsKey(month)) {
        month = index.months.last;
        selectedDay = index.lastDayByMonth[month]!;
      }
      final dates = isMonthView
          ? index.datesByMonth[month] ?? const <String, String>{}
          : index.dates;
      final counts = <String, int>{};
      for (final day in dates.values) {
        counts.update(day, (count) => count + 1, ifAbsent: () => 1);
      }
      final days = counts.keys.toList()..sort((a, b) => b.compareTo(a));
      final List<DiaryEntry> entries;
      if (_selectedIndex == 0 || days.isEmpty) {
        entries = [];
      } else {
        final wantedDays = isMonthView
            ? {DiaryEntry.dateKey(selectedDay)}
            : days.take(_loadedDayCount).toSet();
        final wantedIds = dates.entries
            .where((item) => wantedDays.contains(item.value))
            .map((item) => item.key)
            .toSet();
        final reusable = <String, DiaryEntry>{
          if (!showLoading && _loadingMore)
            for (final entry in _entries)
              if (wantedIds.contains(entry.id)) entry.id: entry,
        };
        final loaded = await _repository
            .getEntriesByIds(wantedIds.difference(reusable.keys.toSet()));
        entries = [...reusable.values, ...loaded]..sort((a, b) {
            final date = b.date.compareTo(a.date);
            return date == 0 ? b.createdAt.compareTo(a.createdAt) : date;
          });
      }
      if (!mounted || generation != _entriesLoadGeneration) return;
      setState(() {
        _entries = entries;
        _entryDates = dates;
        _dayCounts = counts;
        _calendarIndex = index;
        if (isMonthView) _hasOpenedMonth = true;
        _selectedMonth = month;
        _selectedDay = selectedDay;
        _entriesError = null;
        _isLoadingEntries = false;
        if (_selectedIds.isNotEmpty) {
          final ids = dates.keys.toSet();
          _selectedIds.removeWhere((id) => !ids.contains(id));
        }
      });
    } catch (error) {
      if (!mounted || generation != _entriesLoadGeneration) return;
      _dateIndex = null;
      setState(() {
        _entriesError = error;
        _isLoadingEntries = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: AppConstants.diaryPageMaxWidth,
        ),
        child: _buildReview(),
      ),
    );
  }

  Widget _buildReview() {
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 20,
        centerTitle: !_isSelectionMode,
        leadingWidth: _isSelectionMode ? null : 72,
        leading: _isSelectionMode ? null : Padding(
          padding: const EdgeInsets.only(left: 20),
          child: Align(alignment: Alignment.centerLeft, child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(_appBarTitle, style: Theme.of(context).textTheme.titleLarge),
          )),
        ),
        title: _isSelectionMode
            ? Text(_appBarTitle)
            : _ReviewViewSwitcher(
                selectedIndex: _selectedIndex,
                onChanged: (index) {
                  setState(() => _selectedIndex = index);
                  _saveViewPreference(index);
                  _loadEntries(showLoading: true);
                },
              ),
        actionsPadding: const EdgeInsets.only(right: 12),
        actionsIconTheme: IconThemeData(color: Theme.of(context).colorScheme.onSurface),
        actions: [
          if (_isSelectionMode) ...[
            IconButton(
              tooltip: '设置选中日记颜色',
              onPressed: _colorSelected,
              icon: const Icon(Icons.palette_outlined),
            ),
            IconButton(
              tooltip: '删除选中日记',
              onPressed: _deleteSelected,
              icon: const Icon(Icons.delete_outline),
            ),
            IconButton(
              tooltip: '取消选择',
              onPressed: () => setState(() => _selectedIds.clear()),
              icon: const Icon(Icons.close),
            ),
          ] else ...[
            IconButton(
              tooltip: '搜索',
              onPressed: () =>
                  Navigator.of(context).pushNamed(AppRoutes.search),
              icon: const Icon(Icons.search),
            ),
          ],
        ],
      ),
      body: ScenePaper(child: _themedHistory()),
    );
  }

  Widget _themedHistory(){
    final kind=ThemeLayout.of(context).history;
    if(kind==HistoryLayout.classic||_selectedIndex!=2||_isSelectionMode||_isLoadingEntries||_entriesError!=null){
      return _buildBody();
    }
    if (_classic) {
      return Column(children: [
        Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.only(right: 20),
            child: TextButton.icon(
              onPressed: () => setState(() => _classic = false),
              icon: const Icon(Icons.auto_awesome),
              label: const Text('主题视图'),
            ),
          ),
        ),
        Expanded(child: _buildBody()),
      ]);
    }
    return ListView(
      key: PageStorageKey(('review-atlas-scroll', kind)),
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
      children: [
        MemorySource(load: loadDiarySummaries, snapshot: _entryDates, child: MemoryAtlas(
          kind: kind,
          dates: _entryDates,
          open: _openEntry,
          onTimeline: () => setState(() => _classic = true),
        )),
      ],
    );
  }

  Widget _buildBody() {
    if (_entriesError != null && _entries.isEmpty) {
      return Center(
        child: FilledButton.icon(
          onPressed: _refreshEntries,
          icon: const Icon(Icons.refresh),
          label: const Text('加载日记失败，点击重试'),
        ),
      );
    }
    if (_isLoadingEntries && _dayCounts.isEmpty) {
      return _ReviewLoadingPlaceholder(selectedIndex: _selectedIndex);
    }
    if (_dayCounts.isEmpty && _selectedIndex != 1) {
      final theme = Theme.of(context);
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Text(
            '还没有保存过日记。',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }
    if (_selectedIndex == 2) {
      return _DayTimeline(
        key: const PageStorageKey('review-day-timeline'),
        onLoadMore: _loadMoreEntries,
        entries: _entries,
        onOpenEntry: _openEntry,
        onLongSelectEntry: _startSelection,
        selectedIds: _selectedIds,
      );
    }

    final availableYears = _dayCounts.keys
        .map((day) => DateTime.parse(day).year)
        .toSet()
        .toList()
      ..sort((a, b) => b.compareTo(a));
    if (availableYears.isNotEmpty &&
        (_selectedYear == null || !availableYears.contains(_selectedYear))) {
      _selectedYear = availableYears.first;
    }
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
          sliver: SliverToBoxAdapter(
            child: _selectedIndex == 0
                ? _YearList(
                    dayCounts: _dayCounts,
                    selectedYear: _selectedYear!,
                    onSelectYear: (year) =>
                        setState(() => _selectedYear = year),
                    readerSequence: _readerSequence,
                    onLongSelectEntry: _startSelection,
                    selectedIds: {
                      for (final id in _selectedIds)
                        if (_entryDates[id] case final day?) day,
                    },
                  )
                : _MonthCalendar(
                    dayCounts: _dayCounts,
                    index: _calendarIndex!,
                    entries: _entries,
                    selectedMonth: _selectedMonth,
                    selectedDay: _selectedDay,
                    onChangeMonth: (month) {
                      setState(() {
                        _selectedMonth = month;
                        _selectedDay =
                            _calendarIndex?.lastDayByMonth[month] ?? month;
                      });
                      _loadEntries();
                    },
                    onSelectDay: (day) {
                      setState(() => _selectedDay = day);
                      _loadEntries();
                    },
                    onOpenEntry: _openEntry,
                    onLongSelectEntry: _startSelection,
                    selectedIds: _selectedIds,
                  ),
          ),
        ),
      ],
    );
  }
}

class _ReviewViewSwitcher extends StatelessWidget {
  const _ReviewViewSwitcher(
      {required this.selectedIndex, required this.onChanged});

  final int selectedIndex;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SegmentedButton<int>(
      showSelectedIcon: false,
      style: ButtonStyle(
        minimumSize: const WidgetStatePropertyAll(Size(44, 36)),
        side: WidgetStatePropertyAll(BorderSide(color: colors.outline)),
        foregroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? colors.onPrimaryContainer
              : colors.onSurfaceVariant,
        ),
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? colors.primaryContainer
              : Colors.transparent,
        ),
        padding: WidgetStateProperty.all(
          const EdgeInsets.symmetric(horizontal: 10),
        ),
      ),
      segments: const [
        ButtonSegment(value: 2, label: Text('日')),
        ButtonSegment(value: 1, label: Text('月')),
        ButtonSegment(value: 0, label: Text('年')),
      ],
      selected: {selectedIndex},
      onSelectionChanged: (value) => onChanged(value.first),
    );
  }
}

class _ReviewLoadingPlaceholder extends StatelessWidget {
  const _ReviewLoadingPlaceholder({required this.selectedIndex});

  final int selectedIndex;

  @override
  Widget build(BuildContext context) {
    if (selectedIndex == 2) return const _DayTimelineSkeleton();
    return const _CalendarReviewSkeleton();
  }
}

class _DayTimelineSkeleton extends StatelessWidget {
  const _DayTimelineSkeleton();

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
      itemCount: 5,
      itemBuilder: (context, index) {
        return const Padding(
          padding: EdgeInsets.only(bottom: 16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SkeletonDateRail(),
              SizedBox(width: 12),
              Expanded(child: _SkeletonEntryCard()),
            ],
          ),
        );
      },
    );
  }
}

class _CalendarReviewSkeleton extends StatelessWidget {
  const _CalendarReviewSkeleton();

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
      children: [
        const Row(
          children: [
            _SkeletonBlock(width: 88, height: 30),
            Spacer(),
            _SkeletonBlock(width: 128, height: 30),
          ],
        ),
        const SizedBox(height: 18),
        LayoutBuilder(
          builder: (context, constraints) {
            final width = (constraints.maxWidth - 6 * 8) / 7;
            return Wrap(
              spacing: 8,
              runSpacing: 10,
              children: [
                for (var index = 0; index < 35; index++)
                  _SkeletonBlock(width: width, height: 42),
              ],
            );
          },
        ),
        const SizedBox(height: 20),
        const _SkeletonEntryCard(),
        const SizedBox(height: 12),
        const _SkeletonEntryCard(),
      ],
    );
  }
}

class _SkeletonDateRail extends StatelessWidget {
  const _SkeletonDateRail();

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      width: 42,
      height: 104,
      child: Column(
        children: [
          _SkeletonBlock(width: 34, height: 42),
          Expanded(
            child: _SkeletonVerticalLine(),
          ),
        ],
      ),
    );
  }
}

class _SkeletonVerticalLine extends StatelessWidget {
  const _SkeletonVerticalLine();

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context)
        .colorScheme
        .surfaceContainerHighest
        .withValues(alpha: 0.58);
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 1,
          child: DecoratedBox(
            decoration: BoxDecoration(color: color),
          ),
        ),
      ],
    );
  }
}

class _SkeletonEntryCard extends StatelessWidget {
  const _SkeletonEntryCard();

  @override
  Widget build(BuildContext context) {
    return const DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.all(Radius.circular(10)),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(14, 13, 14, 13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _SkeletonBlock(width: double.infinity, height: 18),
            SizedBox(height: 10),
            _SkeletonBlock(width: double.infinity, height: 12),
            SizedBox(height: 7),
            _SkeletonBlock(width: 180, height: 12),
          ],
        ),
      ),
    );
  }
}

class _SkeletonBlock extends StatelessWidget {
  const _SkeletonBlock({required this.width, required this.height});

  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context)
        .colorScheme
        .surfaceContainerHighest
        .withValues(alpha: 0.58);
    return SizedBox(
      width: width,
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(height <= 2 ? 0 : 7),
        ),
      ),
    );
  }
}

enum _YearHeatmapMode { months, continuous }

class _YearList extends StatefulWidget {
  const _YearList(
      {required this.dayCounts,
      required this.selectedYear,
      required this.onSelectYear,
      required this.readerSequence,
      required this.onLongSelectEntry,
      required this.selectedIds});

  final Map<String, int> dayCounts;
  final int selectedYear;
  final ValueChanged<int> onSelectYear;
  final Future<DiaryReadingSequence?> Function(String) readerSequence;
  final ValueChanged<String> onLongSelectEntry;
  final Set<String> selectedIds;

  @override
  State<_YearList> createState() => _YearListState();
}

class _YearListState extends State<_YearList> {
  _YearHeatmapMode? _mode;

  Future<void> _openEntryPreview(DateTime date, BuildContext cell) async {
    final entries = await const DiaryRepository().getEntriesForDate(date);
    if (entries.isEmpty || !mounted) return;
    await showDiaryPreview(
      context: context,
      entryIds: entries.reversed.map((entry) => entry.id).toList(),
      initialIndex: entries.length - 1,
      origin: () => cell,
      readerSequence: widget.readerSequence,
    );
  }

  @override
  Widget build(BuildContext context) {
    final counts = <int, int>{};
    for (final day in widget.dayCounts.entries) {
      counts.update(DateTime.parse(day.key).year, (value) => value + day.value,
          ifAbsent: () => day.value);
    }
    final years = counts.keys.toList()..sort((a, b) => b.compareTo(a));
    final dayGroups = <String, int>{
      for (final day in widget.dayCounts.entries)
        if (day.key.startsWith('${widget.selectedYear}-')) day.key: day.value,
    };
    final activeDays = dayGroups.length;
    final longestStreak = _longestYearStreak(dayGroups.keys);
    final busiestDay = dayGroups.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final busiestLabel = busiestDay.isEmpty
        ? '无'
        : '${DateTime.parse(busiestDay.first.key).month}月${DateTime.parse(busiestDay.first.key).day}日 · ${busiestDay.first.value}篇';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final year in years)
              ChoiceChip(
                label: Text('$year · ${counts[year]}篇'),
                selected: year == widget.selectedYear,
                onSelected: (_) => widget.onSelectYear(year),
              ),
          ],
        ),
        const SizedBox(height: 16),
        _YearStats(
          entryCount: counts[widget.selectedYear] ?? 0,
          activeDays: activeDays,
          longestStreak: longestStreak,
          busiestLabel: busiestLabel,
        ),
        const SizedBox(height: 16),
        _PeriodSummaryCard(
          summaryKey: PeriodSummaryRepository.yearId(widget.selectedYear),
          type: PeriodSummaryType.year,
          period: DateTime(widget.selectedYear),
        ),
        const SizedBox(height: 16),
        LayoutBuilder(
          builder: (context, constraints) {
            final effectiveMode = _mode ??
                (constraints.maxWidth >= 720
                    ? _YearHeatmapMode.continuous
                    : _YearHeatmapMode.months);
            final modeSwitcher = Center(
              child: SegmentedButton<_YearHeatmapMode>(
                showSelectedIcon: false,
                style: ButtonStyle(
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  padding: WidgetStateProperty.all(
                    const EdgeInsets.symmetric(horizontal: 14),
                  ),
                ),
                segments: const [
                  ButtonSegment(
                      value: _YearHeatmapMode.months,
                      label: Text('月份', softWrap: false)),
                  ButtonSegment(
                      value: _YearHeatmapMode.continuous,
                      label: Text('全年', softWrap: false)),
                ],
                selected: {effectiveMode},
                onSelectionChanged: (value) =>
                    setState(() => _mode = value.first),
              ),
            );

            if (effectiveMode == _YearHeatmapMode.continuous) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  modeSwitcher,
                  const SizedBox(height: 12),
                  _YearContinuousHeatmap(
                    year: widget.selectedYear,
                    dayGroups: dayGroups,
                    selectedIds: widget.selectedIds,
                    onOpenEntries: _openEntryPreview,
                    onLongSelectEntry: widget.onLongSelectEntry,
                  ),
                ],
              );
            }

            final columns = constraints.maxWidth >= 760
                ? 3
                : constraints.maxWidth >= 520
                    ? 2
                    : 1;
            final gap = columns == 1 ? 0.0 : 12.0;
            final width =
                (constraints.maxWidth - gap * (columns - 1)) / columns;
            return Wrap(
              spacing: gap,
              runSpacing: 12,
              children: [
                SizedBox(width: constraints.maxWidth, child: modeSwitcher),
                for (var month = 1; month <= 12; month++)
                  SizedBox(
                    width: width,
                    child: _YearMonthHeatmap(
                      year: widget.selectedYear,
                      month: month,
                      dayGroups: dayGroups,
                      selectedIds: widget.selectedIds,
                      onOpenEntries: _openEntryPreview,
                      onLongSelectEntry: widget.onLongSelectEntry,
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  int _longestYearStreak(Iterable<String> dayKeys) {
    final days = dayKeys.map(DateTime.parse).toList()
      ..sort((a, b) => a.compareTo(b));
    var longest = 0;
    var current = 0;
    DateTime? previous;
    for (final day in days) {
      if (previous == null || day.difference(previous).inDays == 1) {
        current += 1;
      } else {
        current = 1;
      }
      if (current > longest) longest = current;
      previous = day;
    }
    return longest;
  }
}

class _YearStats extends StatelessWidget {
  const _YearStats(
      {required this.entryCount,
      required this.activeDays,
      required this.longestStreak,
      required this.busiestLabel});

  final int entryCount;
  final int activeDays;
  final int longestStreak;
  final String busiestLabel;

  @override
  Widget build(BuildContext context) {
    final items = [
      ('总篇数', '$entryCount'),
      ('记录天数', '$activeDays'),
      ('最长连续', '$longestStreak天'),
      ('最密集', busiestLabel),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 640 ? 4 : 2;
        final width = (constraints.maxWidth - 10 * (columns - 1)) / columns;
        return Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (final item in items)
              SizedBox(
                width: width,
                child: Card(
                  elevation: 0,
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.$1,
                          style:
                              Theme.of(context).textTheme.labelMedium?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          item.$2,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

typedef _OpenDayPreview = void Function(DateTime date, BuildContext cell);

class _YearMonthHeatmap extends StatelessWidget {
  const _YearMonthHeatmap(
      {required this.year,
      required this.month,
      required this.dayGroups,
      required this.selectedIds,
      required this.onOpenEntries,
      required this.onLongSelectEntry});

  final int year;
  final int month;
  final Map<String, int> dayGroups;
  final Set<String> selectedIds;
  final _OpenDayPreview onOpenEntries;
  final ValueChanged<String> onLongSelectEntry;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final metrics = _MonthHeatmapMetrics(year: year, month: month);
    final monthEntryCount = [
      for (var day = 1; day <= metrics.daysInMonth; day++)
        dayGroups[DiaryEntry.dateKey(DateTime(year, month, day))] ?? 0,
    ].fold<int>(0, (sum, count) => sum + count);

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('$month月', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(width: 8),
                Text(
                  '$monthEntryCount篇',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, constraints) {
                final size = metrics.sizeForWidth(constraints.maxWidth);
                return _HeatmapGrid(
                  size: size,
                  dates: [
                    for (var day = 1; day <= metrics.daysInMonth; day++)
                      DateTime(year, month, day),
                  ],
                  rectForDate: (date) => metrics.rectForDay(date.day, size),
                  dayGroups: dayGroups,
                  onOpenEntries: onOpenEntries,
                  onLongSelectEntry: onLongSelectEntry,
                  painter: _MonthHeatmapPainter(
                    metrics: metrics,
                    dayGroups: dayGroups,
                    selectedIds: selectedIds,
                    colorScheme: colorScheme,
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _YearContinuousHeatmap extends StatelessWidget {
  const _YearContinuousHeatmap(
      {required this.year,
      required this.dayGroups,
      required this.selectedIds,
      required this.onOpenEntries,
      required this.onLongSelectEntry});

  final int year;
  final Map<String, int> dayGroups;
  final Set<String> selectedIds;
  final _OpenDayPreview onOpenEntries;
  final ValueChanged<String> onLongSelectEntry;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final metrics = _ContinuousHeatmapMetrics(year: year);

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final paintWidth = math.max(constraints.maxWidth, 760.0);
            final size = metrics.sizeForWidth(paintWidth);
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: _HeatmapGrid(
                size: size,
                dates: [
                  for (var day = 1; day <= metrics.daysInYear; day++)
                    DateTime(year, 1, day),
                ],
                rectForDate: (date) => metrics.rectForDate(date, size),
                dayGroups: dayGroups,
                onOpenEntries: onOpenEntries,
                onLongSelectEntry: onLongSelectEntry,
                painter: _ContinuousHeatmapPainter(
                  metrics: metrics,
                  dayGroups: dayGroups,
                  selectedIds: selectedIds,
                  colorScheme: colorScheme,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _HeatmapGrid extends StatelessWidget {
  const _HeatmapGrid({
    required this.size,
    required this.dates,
    required this.rectForDate,
    required this.dayGroups,
    required this.onOpenEntries,
    required this.onLongSelectEntry,
    required this.painter,
  });

  final Size size;
  final List<DateTime> dates;
  final Rect Function(DateTime) rectForDate;
  final Map<String, int> dayGroups;
  final _OpenDayPreview onOpenEntries;
  final ValueChanged<String> onLongSelectEntry;
  final CustomPainter painter;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox.fromSize(
      size: size,
      child: Stack(
        children: [
          Positioned.fill(child: CustomPaint(painter: painter)),
          for (final date in dates)
            Positioned.fromRect(
              rect: rectForDate(date),
              child: _buildCell(date, colors),
            ),
        ],
      ),
    );
  }

  Widget _buildCell(DateTime date, ColorScheme colors) {
    final key = DiaryEntry.dateKey(date);
    final count = dayGroups[key] ?? 0;
    return Tooltip(
      message: '$key · $count 篇日记',
      child: Material(
        type: MaterialType.transparency,
        child: Builder(
          builder: (cell) => InkWell(
            borderRadius: BorderRadius.circular(4),
            hoverColor: colors.onSurface.withValues(alpha: 0.22),
            splashColor: colors.onSurface.withValues(alpha: 0.30),
            onTap: count == 0 ? null : () => onOpenEntries(date, cell),
            onLongPress: count == 0
                ? null
                : () async {
                    final entries =
                        await const DiaryRepository().getEntriesForDate(date);
                    if (entries.isNotEmpty) onLongSelectEntry(entries.first.id);
                  },
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
  }
}

class _MonthHeatmapMetrics {
  const _MonthHeatmapMetrics({required this.year, required this.month});

  final int year;
  final int month;
  static const gap = 5.0;

  int get leading => DateTime(year, month).weekday - 1;
  int get daysInMonth => DateTime(year, month + 1, 0).day;
  int get rows => ((leading + daysInMonth + 6) / 7).floor();

  Size sizeForWidth(double width) {
    final cell = (width - gap * 6) / 7;
    return Size(width, rows * cell + (rows - 1) * gap);
  }

  Rect rectForDay(int day, Size size) {
    final cell = (size.width - gap * 6) / 7;
    final index = leading + day - 1;
    final row = index ~/ 7;
    final col = index % 7;
    return Rect.fromLTWH(
      col * (cell + gap),
      row * (cell + gap),
      cell,
      cell,
    );
  }

  int? dayAt(Offset position, Size size) {
    final cell = (size.width - gap * 6) / 7;
    final col = position.dx ~/ (cell + gap);
    final row = position.dy ~/ (cell + gap);
    if (col < 0 || col > 6 || row < 0 || row >= rows) return null;
    final dx = position.dx - col * (cell + gap);
    final dy = position.dy - row * (cell + gap);
    if (dx > cell || dy > cell) return null;
    final day = row * 7 + col - leading + 1;
    if (day < 1 || day > daysInMonth) return null;
    return day;
  }
}

class _ContinuousHeatmapMetrics {
  const _ContinuousHeatmapMetrics({required this.year});

  final int year;
  static const gap = 4.0;
  static const monthLabelHeight = 18.0;

  int get leading => DateTime(year).weekday - 1;
  int get daysInYear => DateTime(year + 1).difference(DateTime(year)).inDays;
  int get columns => ((leading + daysInYear + 6) / 7).floor();

  Size sizeForWidth(double width) {
    final cell = (width - gap * (columns - 1)) / columns;
    return Size(width, monthLabelHeight + 7 * cell + 6 * gap);
  }

  Rect rectForDate(DateTime date, Size size) {
    final cell = (size.width - gap * (columns - 1)) / columns;
    final dayIndex = date.difference(DateTime(year)).inDays;
    final index = leading + dayIndex;
    final col = index ~/ 7;
    final row = index % 7;
    return Rect.fromLTWH(
      col * (cell + gap),
      monthLabelHeight + row * (cell + gap),
      cell,
      cell,
    );
  }

  DateTime? dateAt(Offset position, Size size) {
    if (position.dy < monthLabelHeight) return null;
    final cell = (size.width - gap * (columns - 1)) / columns;
    final col = position.dx ~/ (cell + gap);
    final row = (position.dy - monthLabelHeight) ~/ (cell + gap);
    if (col < 0 || col >= columns || row < 0 || row > 6) return null;
    final dx = position.dx - col * (cell + gap);
    final dy = position.dy - monthLabelHeight - row * (cell + gap);
    if (dx > cell || dy > cell) return null;
    final dayIndex = col * 7 + row - leading;
    if (dayIndex < 0 || dayIndex >= daysInYear) return null;
    return DateTime(year).add(Duration(days: dayIndex));
  }
}

class _MonthHeatmapPainter extends CustomPainter {
  const _MonthHeatmapPainter(
      {required this.metrics,
      required this.dayGroups,
      required this.selectedIds,
      required this.colorScheme});

  final _MonthHeatmapMetrics metrics;
  final Map<String, int> dayGroups;
  final Set<String> selectedIds;
  final ColorScheme colorScheme;

  @override
  void paint(Canvas canvas, Size size) {
    for (var day = 1; day <= metrics.daysInMonth; day++) {
      final date = DateTime(metrics.year, metrics.month, day);
      final count = dayGroups[DiaryEntry.dateKey(date)] ?? 0;
      final selected = selectedIds.contains(DiaryEntry.dateKey(date));
      _paintHeatmapCell(
        canvas: canvas,
        rect: metrics.rectForDay(day, size),
        count: count,
        selected: selected,
        colorScheme: colorScheme,
        label: '$day',
      );
    }
  }

  @override
  bool shouldRepaint(covariant _MonthHeatmapPainter oldDelegate) {
    return oldDelegate.dayGroups != dayGroups ||
        oldDelegate.selectedIds != selectedIds ||
        oldDelegate.colorScheme != colorScheme;
  }
}

class _ContinuousHeatmapPainter extends CustomPainter {
  const _ContinuousHeatmapPainter(
      {required this.metrics,
      required this.dayGroups,
      required this.selectedIds,
      required this.colorScheme});

  final _ContinuousHeatmapMetrics metrics;
  final Map<String, int> dayGroups;
  final Set<String> selectedIds;
  final ColorScheme colorScheme;

  @override
  void paint(Canvas canvas, Size size) {
    final textPainter = TextPainter(
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.left,
    );
    for (var month = 1; month <= 12; month++) {
      final rect = metrics.rectForDate(DateTime(metrics.year, month), size);
      textPainter.text = TextSpan(
        text: '$month月',
        style: TextStyle(
          color: colorScheme.onSurfaceVariant,
          fontSize: 10,
        ),
      );
      textPainter.layout();
      textPainter.paint(canvas, Offset(rect.left, 0));
    }

    for (var i = 0; i < metrics.daysInYear; i++) {
      final date = DateTime(metrics.year).add(Duration(days: i));
      final count = dayGroups[DiaryEntry.dateKey(date)] ?? 0;
      final selected = selectedIds.contains(DiaryEntry.dateKey(date));
      _paintHeatmapCell(
        canvas: canvas,
        rect: metrics.rectForDate(date, size),
        count: count,
        selected: selected,
        colorScheme: colorScheme,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ContinuousHeatmapPainter oldDelegate) {
    return oldDelegate.dayGroups != dayGroups ||
        oldDelegate.selectedIds != selectedIds ||
        oldDelegate.colorScheme != colorScheme;
  }
}

void _paintHeatmapCell({
  required Canvas canvas,
  required Rect rect,
  required int count,
  required bool selected,
  required ColorScheme colorScheme,
  String? label,
}) {
  // Make the first entry stand out, then use smaller steps between active days.
  const light = [0xffebedf0, 0xff96c3a0, 0xff7eaf8b, 0xff689b77, 0xff548765];
  const dark = [0xff21262d, 0xff3c6e52, 0xff4a8060, 0xff59926e, 0xff6ba47e];
  final palette = colorScheme.brightness == Brightness.dark ? dark : light;
  final fill = Color(palette[math.min(count, 4)]);
  final radius = Radius.circular(rect.width < 12 ? 3 : 5);
  final rrect = RRect.fromRectAndRadius(rect, radius);
  canvas.drawRRect(rrect, Paint()..color = fill);
  if (selected) {
    canvas.drawRRect(
      rrect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = colorScheme.primary,
    );
  }
  if (label == null || rect.width < 18) return;
  final textPainter = TextPainter(
    text: TextSpan(
      text: label,
      style: TextStyle(
        color: count == 0
            ? colorScheme.onSurfaceVariant
            : fill.computeLuminance() > 0.18
                ? Colors.black
                : Colors.white,
        fontSize: rect.width < 28 ? 9 : 10,
      ),
    ),
    textDirection: TextDirection.ltr,
    textAlign: TextAlign.center,
  )..layout(maxWidth: rect.width);
  textPainter.paint(
    canvas,
    Offset(
      rect.left + (rect.width - textPainter.width) / 2,
      rect.top + (rect.height - textPainter.height) / 2,
    ),
  );
}

class _ReviewDateIndex {
  _ReviewDateIndex(this.dates) {
    for (final entry in dates.entries) {
      final day = DateTime.parse(entry.value);
      final month = DateTime(day.year, day.month);
      (datesByMonth[month] ??= {})[entry.key] = entry.value;
      yearCounts.update(day.year, (count) => count + 1, ifAbsent: () => 1);
      final lastDay = lastDayByMonth[month];
      if (lastDay == null || day.isAfter(lastDay)) lastDayByMonth[month] = day;
    }
    months = datesByMonth.keys.toList()..sort();
    for (final month in months) {
      (monthCountsByYear[month.year] ??= {})[month.month] =
          datesByMonth[month]!.length;
    }
  }

  final Map<String, String> dates;
  final datesByMonth = <DateTime, Map<String, String>>{};
  final lastDayByMonth = <DateTime, DateTime>{};
  final yearCounts = <int, int>{};
  final monthCountsByYear = <int, Map<int, int>>{};
  late final List<DateTime> months;
}

class _MonthCalendar extends StatelessWidget {
  const _MonthCalendar(
      {required this.entries,
      required this.dayCounts,
      required this.index,
      required this.selectedMonth,
      required this.selectedDay,
      required this.onChangeMonth,
      required this.onSelectDay,
      required this.onOpenEntry,
      required this.onLongSelectEntry,
      required this.selectedIds});

  final List<DiaryEntry> entries;
  final Map<String, int> dayCounts;
  final _ReviewDateIndex index;
  final DateTime selectedMonth;
  final DateTime selectedDay;
  final ValueChanged<DateTime> onChangeMonth;
  final ValueChanged<DateTime> onSelectDay;
  final void Function(String, BuildContext) onOpenEntry;
  final ValueChanged<String> onLongSelectEntry;
  final Set<String> selectedIds;

  @override
  Widget build(BuildContext context) {
    final firstDay = DateTime(selectedMonth.year, selectedMonth.month);
    final daysInMonth =
        DateTime(selectedMonth.year, selectedMonth.month + 1, 0).day;
    final leading = firstDay.weekday - 1;
    final years = index.yearCounts.keys.toList()
      ..sort((a, b) => b.compareTo(a));
    final monthCounts =
        index.monthCountsByYear[selectedMonth.year] ?? const <int, int>{};
    final previousIndex =
        index.months.lastIndexWhere((month) => month.isBefore(selectedMonth));
    final nextIndex =
        index.months.indexWhere((month) => month.isAfter(selectedMonth));
    final previous = previousIndex < 0 ? null : index.months[previousIndex];
    final next = nextIndex < 0 ? null : index.months[nextIndex];
    final counts = <int, int>{
      for (final item in dayCounts.entries)
        if (item.key
            .startsWith('${DiaryEntry.dateKey(firstDay).substring(0, 7)}-'))
          DateTime.parse(item.key).day: item.value,
    };
    final dayEntries = entries
        .where((e) =>
            DiaryEntry.dateKey(e.date) == DiaryEntry.dateKey(selectedDay))
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    final calendar = Card(
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                IconButton(
                  tooltip: '上个月',
                  onPressed:
                      previous == null ? null : () => onChangeMonth(previous),
                  icon: const Icon(Icons.chevron_left),
                ),
                Flexible(
                  child: Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      _MonthDateMenu(
                        tooltip: '选择年份',
                        value: selectedMonth.year,
                        counts: {
                          for (final year in years) year: index.yearCounts[year]!,
                        },
                        suffix: '年',
                        onSelected: (year) => onChangeMonth(
                            DateTime(year, selectedMonth.month)),
                      ),
                      _MonthDateMenu(
                        tooltip: '选择月份',
                        value: selectedMonth.month,
                        counts: monthCounts,
                        suffix: '月',
                        onSelected: (month) => onChangeMonth(
                            DateTime(selectedMonth.year, month)),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: '下个月',
                  onPressed: next == null ? null : () => onChangeMonth(next),
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
            const SizedBox(height: 4),
            const Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                Text('一'),
                Text('二'),
                Text('三'),
                Text('四'),
                Text('五'),
                Text('六'),
                Text('日')
              ],
            ),
            const SizedBox(height: 4),
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: leading + daysInMonth,
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 7,
                mainAxisExtent: 44,
              ),
              itemBuilder: (context, index) {
                if (index < leading) return const SizedBox.shrink();
                final day = index - leading + 1;
                final count = counts[day] ?? 0;
                final isSelected = selectedDay.year == selectedMonth.year &&
                    selectedDay.month == selectedMonth.month &&
                    selectedDay.day == day;
                return _MonthDayCell(
                  day: day,
                  count: count,
                  selected: isSelected,
                  onTap: () => onSelectDay(
                      DateTime(selectedMonth.year, selectedMonth.month, day)),
                );
              },
            ),
          ],
        ),
      ),
    );
    final summary = _PeriodSummaryCard(
      summaryKey: PeriodSummaryRepository.monthId(selectedMonth),
      type: PeriodSummaryType.month,
      period: selectedMonth,
    );
    Widget diaryList({required bool showFullBody}) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (dayEntries.isEmpty)
          Card(
              elevation: 0,
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Text(monthCounts.containsKey(selectedMonth.month)
                    ? '当天没有日记。'
                    : '这个月没有日记。'),
              ))
        else
          for (final entry in dayEntries) ...[
            _ReviewEntryCard(
              key: ValueKey(entry.id),
              entry: entry,
              selected: selectedIds.contains(entry.id),
              showFullBody: showFullBody,
              onTap: (card) => onOpenEntry(entry.id, card),
              onLongPress: () => onLongSelectEntry(entry.id),
            ),
            const SizedBox(height: 10),
          ],
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 680) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              calendar,
              const SizedBox(height: 12),
              diaryList(showFullBody: false),
              const SizedBox(height: 12),
              summary,
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [calendar, const SizedBox(height: 12), summary],
              ),
            ),
            const SizedBox(width: 20),
            Expanded(child: diaryList(showFullBody: true)),
          ],
        );
      },
    );
  }
}

class _MonthDateMenu extends StatelessWidget {
  const _MonthDateMenu({
    required this.tooltip,
    required this.value,
    required this.counts,
    required this.suffix,
    required this.onSelected,
  });

  final String tooltip;
  final int value;
  final Map<int, int> counts;
  final String suffix;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final hasOptions = counts.isNotEmpty;
    final radius = BorderRadius.circular(20);
    return PopupMenuButton<int>(
      tooltip: counts.isEmpty ? '暂无日记' : tooltip,
      enabled: hasOptions,
      borderRadius: radius,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      position: PopupMenuPosition.under,
      offset: const Offset(0, 4),
      initialValue: counts.containsKey(value) ? value : null,
      onSelected: (selected) {
        if (selected != value) onSelected(selected);
      },
      itemBuilder: (context) => [
        for (final item in counts.entries)
          PopupMenuItem(
            value: item.key,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('${item.key}$suffix'),
                const SizedBox(width: 18),
                Text(
                  '${item.value} 篇',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('$value$suffix', style: theme.textTheme.titleMedium),
            if (hasOptions) ...[
              const SizedBox(width: 2),
              Icon(Icons.expand_more, size: 15, color: colors.onSurfaceVariant),
            ],
          ],
        ),
      ),
    );
  }
}

class _ReviewEntryCard extends StatelessWidget {
  const _ReviewEntryCard({
    super.key,
    required this.entry,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
    this.showFullBody = false,
  });

  final DiaryEntry entry;
  final bool selected;
  final ValueChanged<BuildContext> onTap;
  final VoidCallback onLongPress;
  final bool showFullBody;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final title = entry.title;
    return Card(
      elevation: 0,
      color: diaryBackground(context, entry.backgroundColor),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => onTap(context),
        onLongPress: onLongPress,
        child: AnimatedContainer(
          duration: AppMotion.duration(context, AppMotion.response),
          curve: AppMotion.settle,
          padding: const EdgeInsets.fromLTRB(16, 13, 14, 13),
          color: selected
              ? colorScheme.primary.withValues(alpha: 0.08)
              : Colors.transparent,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (showFullBody) ...[
                      if (title != null && title.trim().isNotEmpty) ...[
                        Text(title, style: theme.textTheme.titleMedium),
                        if (entry.content.trim().isNotEmpty)
                          const SizedBox(height: 8),
                      ],
                      if (entry.content.trim().isNotEmpty)
                        SimpleMarkdownText(text: entry.content),
                    ] else ...[
                      Text(
                        title ?? entry.bodyPreview,
                        maxLines: title == null ? 5 : 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          height: 1.28,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (title != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          entry.bodyPreview,
                          maxLines: 5,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            height: 1.4,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
              AnimatedSwitcher(
                duration: AppMotion.duration(context, AppMotion.response),
                child: selected
                    ? Padding(
                        key: const ValueKey('selected'),
                        padding: const EdgeInsets.only(left: 10, top: 2),
                        child: Icon(Icons.check_circle,
                            size: 18, color: colorScheme.primary),
                      )
                    : const SizedBox.shrink(key: ValueKey('unselected')),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MonthDayCell extends StatelessWidget {
  const _MonthDayCell(
      {required this.day,
      required this.count,
      required this.selected,
      required this.onTap});

  final int day;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final dotCount = count.clamp(0, 3);

    return Center(
      child: SizedBox(
        width: 40,
        height: 40,
        child: Material(
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          color: selected
              ? colorScheme.primary.withValues(alpha: 0.15)
              : Colors.transparent,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  '$day',
                  maxLines: 1,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        height: 1,
                      ),
                ),
                if (dotCount > 0) ...[
                  const SizedBox(height: 3),
                  SizedBox(
                    height: 4,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        for (var i = 0; i < dotCount; i++) ...[
                          Container(
                            width: 4,
                            height: 4,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: colorScheme.primary,
                            ),
                          ),
                          if (i != dotCount - 1) const SizedBox(width: 2),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PeriodSummaryCard extends StatefulWidget {
  const _PeriodSummaryCard({
    required this.summaryKey,
    required this.type,
    required this.period,
    DeveloperSettingsRepository? developerSettings,
  }) : _developerSettings =
            developerSettings ?? const DeveloperSettingsRepository();

  final String summaryKey;
  final PeriodSummaryType type;
  final DateTime period;
  final DeveloperSettingsRepository _developerSettings;

  @override
  State<_PeriodSummaryCard> createState() => _PeriodSummaryCardState();
}

class _PeriodSummaryCardState extends State<_PeriodSummaryCard> {
  final _repository = const PeriodSummaryRepository();
  final _queueRepository = const AiAnalysisQueueRepository();
  final _runner = const AiAnalysisQueueRunner();
  late Future<_PeriodSummaryCardData> _future;
  Object? _regeneration;
  bool get _isRegenerating => _regeneration != null;

  @override
  void initState() {
    super.initState();
    _future = _load();
    AiAnalysisQueueBus.version.addListener(_refreshFromQueue);
    DiaryChangeBus.syncVersion.addListener(_refreshFromQueue);
  }

  @override
  void dispose() {
    AiAnalysisQueueBus.version.removeListener(_refreshFromQueue);
    DiaryChangeBus.syncVersion.removeListener(_refreshFromQueue);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _PeriodSummaryCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.summaryKey != widget.summaryKey) {
      _future = _load();
      _regeneration = null;
    }
  }

  Future<_PeriodSummaryCardData> _load() async {
    final summary = await _repository.getSummary(widget.summaryKey);
    final status = await _repository.getStatus(widget.summaryKey);
    final job = await _queueRepository.getJob(widget.summaryKey);
    final versions =
        summary?.passageSourceVersions ?? const <String, DateTime>{};
    final proposals = summary?.narrativeProposals.toList() ?? const [];
    final sourceIds = {
      ...versions.keys,
      ...?summary?.representativeEntryIds,
      if (summary?.archiveOnly == true) ...summary!.coveredEntryIds,
      for (final proposal in proposals)
        for (final source in proposal.sources) source.entryId,
    };
    final current = {
      if (sourceIds.isNotEmpty)
        for (final entry
            in await const DiaryRepository().getEntriesByIds(sourceIds))
          entry.id: entry,
    };
    final evidenceByThread = summary?.crossingEvidenceByThread;
    if (evidenceByThread != null) {
      for (final proposal in proposals) {
        for (final id in proposal.threadIds) {
          evidenceByThread.putIfAbsent(id, () => []).addAll(proposal.sources);
        }
      }
    }
    final archive = const MemoryRepository().threads();
    final replaced = evidenceByThread == null
        ? const <String, Set<String>>{}
        : await archive.replacedEvidenceByThread(evidenceByThread,
            asOf: DateTime.now());
    final changedEndings = summary == null
        ? const <String>{}
        : await archive.proposalsWithChangedEndings(summary.proposalUserEndings,
            asOf: summary.endDate);
    return _PeriodSummaryCardData(
      summary: summary,
      status: status,
      job: job,
      sourceEntries: current,
      staleProposals: {
        ...changedEndings,
        for (final proposal in proposals)
          if (proposal.sources.any((source) =>
              !source.matches(current[source.entryId]) ||
              proposal.threadIds
                  .any((id) => replaced[id]?.contains(source.id) == true)))
            proposal.id,
      },
    );
  }

  void _refreshFromQueue() {
    if (!mounted) return;
    setState(() {
      _future = _load();
    });
  }

  Future<void> _regenerate() async {
    final request = Object();
    final period = widget.period;
    final isYear = widget.type == PeriodSummaryType.year;
    bool isCurrent() => mounted && identical(_regeneration, request);
    setState(() => _regeneration = request);
    try {
      if (isYear) {
        await _queueRepository.enqueueYearSummary(period.year);
      } else {
        await _queueRepository.enqueueMonthSummary(period);
      }
      if (isCurrent()) setState(() => _future = _load());
      await _runner.processUntilIdle(maxJobs: isYear ? 14 : 1);
      if (!isCurrent()) return;
      setState(() => _future = _load());
      final title = isYear ? '年度总结' : '月度总结';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已加入后台重新生成：$title')),
      );
    } finally {
      if (isCurrent()) setState(() => _regeneration = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_PeriodSummaryCardData>(
      future: _future,
      builder: (context, snapshot) {
        final data = snapshot.data;
        final refreshing = _isRegenerating || data?.isActive == true;
        final summary = refreshing ? null : data?.summary;
        if (summary == null) {
          final title =
              widget.type == PeriodSummaryType.month ? '月度总结' : '年度总结';
          final message = _isRegenerating ? '正在生成$title' : data?.generationIssue ?? data?.status?.message ??
              (data?.isActive ?? false ? '${title}正在等待后台整理' : '等待生成$title');
          return Card(
            elevation: 0,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  if (refreshing)
                    const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2))
                  else
                    const Icon(Icons.insights_outlined, size: 18),
                  const SizedBox(width: 10),
                  Expanded(child: Text(message)),
                  IconButton(
                    tooltip: '重新生成$title',
                    onPressed: _isRegenerating ? null : _regenerate,
                    style: _quietIconButtonStyle(context),
                    icon: const Icon(Icons.refresh_outlined),
                  ),
                ],
              ),
            ),
          );
        }
        final title = summary.type == PeriodSummaryType.month ? '月度总结' : '年度总结';
        final updateMessage = data?.status?.needsUpdate ?? false
            ? _updateMessage(data!.status!)
            : '';
        return FutureBuilder<bool>(
          future: widget._developerSettings.isDeveloperModeEnabled(),
          builder: (context, developerSnapshot) {
            final developerMode = developerSnapshot.data ?? false;
            return Card(
              elevation: 0,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.insights_outlined, size: 20),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(title,
                              style: Theme.of(context).textTheme.titleMedium),
                        ),
                        Text('${summary.entryCount}篇',
                            style: Theme.of(context).textTheme.bodySmall),
                        const SizedBox(width: 4),
                        if (developerMode)
                          SummaryCopyButton(
                            title: title,
                            style: _quietIconButtonStyle(context),
                            buildText: () => periodSummaryCopyText(summary,
                                update: updateMessage,
                                status: data?.status),
                          ),
                        IconButton(
                          tooltip: '重新生成$title',
                          style: _quietIconButtonStyle(context),
                          icon: _isRegenerating
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.refresh_outlined),
                          onPressed: _isRegenerating ? null : _regenerate,
                        ),
                      ],
                    ),
                    if (data?.isActive == true && data?.generationIssue == null)
                      Text(
                        data?.status?.message ?? '队列中',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    const SizedBox(height: 12),
                    if (summary.generator.startsWith('local-fallback'))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                            summary.generator == 'local-fallback-evidence-v2'
                                ? '快速整理（等待跨期线索）'
                                : '快速整理（AI 精读暂不可用）',
                            style: Theme.of(context).textTheme.bodySmall),
                      ),
                    if (data?.generationIssue case final reason?)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(reason,
                            style: Theme.of(context).textTheme.bodySmall),
                      ),
                    if (summary.archiveOnly) ...[
                      Text(summary.archiveNotice),
                    ] else if (summary.passages.isEmpty)
                      Text(summary.brief)
                    else ...[
                      for (final passage in summary.readerPassages)
                        _PeriodReadingParagraph(
                          text: passage.text,
                          needsReview: data?.staleProposals
                                  .contains(passage.proposal?.id) == true,
                        ),
                      if (summary.type == PeriodSummaryType.month) ...[
                        for (final line in summary.relationshipHighlights)
                          _PeriodReadingParagraph(text: line),
                        for (final line in summary.quietThreads)
                          if (!summary.visiblePassages.any((passage) => passage.text.contains(line)))
                            _PeriodReadingParagraph(text: line),
                      ],
                      if (summary.type == PeriodSummaryType.year) ...[
                        if (summary.outlook.isNotEmpty) Text(summary.outlook),
                        if (summary.evidenceBoundary.isNotEmpty && summary.representativeEntryIds.isEmpty)
                          Text(summary.evidenceBoundary, style: Theme.of(context).textTheme.bodySmall),
                      ],
                    ],
                    if (data case final loaded? when summary.type == PeriodSummaryType.month) ...[
                      for (final current in [true, false])
                        DiaryEvidenceDisclosure(
                          title: current ? '本月日记' : '跨期证据',
                          note: current ? null : summary.evidenceBoundary,
                          sources: [
                            for (final proposal in summary.narrativeProposals)
                              if (!loaded.staleProposals.contains(proposal.id))
                                for (final anchor in proposal.sources)
                                  if (loaded.sourceEntries[anchor.entryId] case final entry?
                                      when (entry.date.year == summary.startDate.year && entry.date.month == summary.startDate.month) == current)
                                    (entryId: entry.id, label: '${entry.dayKey} ${entry.title ?? ''}'.trim(), excerpt: anchor.quote),
                            for (final id in {...summary.representativeEntryIds, ...summary.passageSourceVersions.keys})
                              if (loaded.sourceEntries[id] case final entry?
                                  when (entry.date.year == summary.startDate.year && entry.date.month == summary.startDate.month) == current &&
                                      (summary.passageSourceVersions[id]?.isAtSameMomentAs(entry.updatedAt) ?? true) &&
                                      !summary.narrativeProposals.any((proposal) => proposal.sources.any((anchor) => anchor.entryId == id)))
                                (entryId: id, label: '${entry.dayKey} ${entry.title ?? ''}'.trim(), excerpt: null),
                          ],
                        ),
                    ] else if (data case final loaded?)
                      DiaryEvidenceDisclosure(
                        note: !summary.archiveOnly && summary.representativeEntryIds.isNotEmpty
                            ? summary.evidenceBoundary : null,
                        sources: [
                          if (!summary.archiveOnly)
                          for (final proposal in summary.narrativeProposals)
                            if (!loaded.staleProposals.contains(proposal.id))
                              for (final anchor in proposal.sources)
                                if (loaded.sourceEntries[anchor.entryId]
                                    case final entry? when entry.date.year == summary.startDate.year)
                                  (
                                    entryId: entry.id,
                                    label: '${entry.dayKey} ${entry.title ?? ''}'.trim(),
                                    excerpt: anchor.quote,
                                  ),
                          if (summary.archiveOnly || summary.narrativeProposals.isEmpty ||
                              summary.passages.any((p) => p.proposal == null))
                            for (final id in summary.archiveOnly ? summary.coveredEntryIds : summary.representativeEntryIds)
                              if (loaded.sourceEntries[id] case final entry? when entry.date.year == summary.startDate.year &&
                                  (summary.passageSourceVersions[id]?.isAtSameMomentAs(entry.updatedAt) ?? true))
                                (
                                  entryId: id,
                                  label: '${entry.dayKey} ${entry.title ?? ''}'.trim(),
                                  excerpt: summary.archiveOnly ? String.fromCharCodes(entry.content.runes.take(90)) : null,
                                ),
                        ],
                      ),
                    if (updateMessage.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(updateMessage,
                            style: Theme.of(context).textTheme.bodySmall),
                      ),
                    if (developerMode &&
                        (summary.contextDebugSummary.isNotEmpty ||
                            summary.contextSourceLines.isNotEmpty)) ...[
                      const SizedBox(height: 12),
                      _PeriodSummaryDebugSources(summary: summary),
                    ],
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  String _updateMessage(PeriodSummaryStatus status) {
    final percent = (status.changeRatio * 100).round();
    if (status.shouldAutoUpdate()) {
      return '日记变化较多，正在排队更新这个总结。';
    }
    return '有 ${status.changedEntryIds.length} 篇日记变化，约占 $percent%，暂不自动更新。';
  }

  ButtonStyle _quietIconButtonStyle(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return IconButton.styleFrom(
      foregroundColor: color.withValues(alpha: 0.72),
      disabledForegroundColor: color.withValues(alpha: 0.32),
      backgroundColor: Colors.transparent,
      hoverColor: color.withValues(alpha: 0.08),
      focusColor: color.withValues(alpha: 0.08),
      highlightColor: color.withValues(alpha: 0.08),
    );
  }
}

class _PeriodReadingParagraph extends StatelessWidget {
  const _PeriodReadingParagraph({required this.text, this.needsReview = false});
  final String text;
  final bool needsReview;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(text, style: theme.textTheme.bodyMedium?.copyWith(height: 1.55)),
          if (needsReview)
            Text('原文有变化，这段待复核。', style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }
}

class _PeriodSummaryCardData {
  const _PeriodSummaryCardData({
    this.summary,
    this.status,
    this.job,
    this.staleProposals = const {},
    this.sourceEntries = const {},
  });

  final PeriodSummary? summary;
  final PeriodSummaryStatus? status;
  final AiAnalysisJob? job;
  final Set<String> staleProposals;
  final Map<String, DiaryEntry> sourceEntries;

  String? get generationIssue {
    if (job?.unresolvedError case final reason?) {
      return job!.state == AiAnalysisJobState.failed
          ? '总结生成失败\n$reason'
          : '总结生成暂未完成，等待重试\n$reason';
    }
    if (!isActive && status?.state == PeriodSummaryState.failed) {
      return status?.message;
    }
    return null;
  }

  bool get isActive => switch (job?.state) {
        AiAnalysisJobState.pending ||
        AiAnalysisJobState.running ||
        AiAnalysisJobState.incomplete =>
          true,
        _ => false,
      };
}

class _PeriodSummaryDebugSources extends StatelessWidget {
  const _PeriodSummaryDebugSources({required this.summary});

  final PeriodSummary summary;

  @override
  Widget build(BuildContext context) {
    return ExpansionTile(
      key: PageStorageKey(('period-debug-sources', summary.id)),
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 4),
      title: Text('开发者来源', style: Theme.of(context).textTheme.titleSmall),
      children: [
        if (summary.contextDebugSummary.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: SelectableText('context: ${summary.contextDebugSummary}',
                  key: const PageStorageKey('period-debug-context-text')),
            ),
          ),
        for (final (index, line) in summary.contextSourceLines.take(8).indexed)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: SelectableText('source: $line',
                  key: PageStorageKey(('period-debug-source-text', index))),
            ),
          ),
      ],
    );
  }
}

class _DayTimeline extends StatefulWidget {
  const _DayTimeline(
      {super.key,
      required this.entries,
      required this.onLoadMore,
      required this.onOpenEntry,
      required this.onLongSelectEntry,
      required this.selectedIds});

  final List<DiaryEntry> entries;
  final VoidCallback onLoadMore;
  final void Function(String, BuildContext) onOpenEntry;
  final ValueChanged<String> onLongSelectEntry;
  final Set<String> selectedIds;

  @override
  State<_DayTimeline> createState() => _DayTimelineState();
}

class _DayTimelineState extends State<_DayTimeline> {
  static const _initialMonthCount = 4;
  static const _monthPageSize = 3;
  static const _loadAheadExtent = 900.0;

  final Set<int> _collapsedYears = <int>{};
  final Set<String> _collapsedMonths = <String>{};
  final ScrollController _scrollController = ScrollController();
  int _visibleMonthCount = _initialMonthCount;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_handleScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensureFilled());
  }

  @override
  void didUpdateWidget(covariant _DayTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entries != widget.entries) {
      final bucketCount = _monthBuckets.length;
      _visibleMonthCount = math.min(
          math.max(_visibleMonthCount, _initialMonthCount), bucketCount);
      final buckets = _monthBuckets;
      final monthKeys = buckets.map((bucket) => bucket.key).toSet();
      _collapsedMonths.removeWhere((key) => !monthKeys.contains(key));
      final years = buckets.map((bucket) => bucket.year).toSet();
      _collapsedYears.removeWhere((year) => !years.contains(year));
      WidgetsBinding.instance.addPostFrameCallback((_) => _ensureFilled());
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_handleScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _handleScroll() {
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.extentAfter < _loadAheadExtent) {
      _loadMoreMonths();
    }
  }

  void _loadMoreMonths() {
    final bucketCount = _monthBuckets.length;
    if (_visibleMonthCount >= bucketCount) {
      widget.onLoadMore();
      return;
    }
    setState(() {
      _visibleMonthCount =
          (_visibleMonthCount + _monthPageSize).clamp(0, bucketCount);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensureFilled());
  }

  void _ensureFilled() {
    if (!mounted) return;
    final bucketCount = _monthBuckets.length;
    if (bucketCount == 0) return;
    if (_visibleMonthCount >= bucketCount) {
      if (_scrollController.hasClients &&
          _scrollController.position.hasContentDimensions &&
          _scrollController.position.extentAfter < _loadAheadExtent) {
        widget.onLoadMore();
      }
      return;
    }

    final canPreload = !_scrollController.hasClients ||
        !_scrollController.position.hasContentDimensions ||
        _scrollController.position.extentAfter < _loadAheadExtent;
    final needsMoreVisibleContent =
        _loadedBuckets.every((bucket) => _collapsedYears.contains(bucket.year));
    if (needsMoreVisibleContent || canPreload) {
      _loadMoreMonths();
    }
  }

  List<DiaryEntry>? _bucketEntries;
  List<_TimelineMonthBucket> _cachedBuckets = const [];

  List<_TimelineMonthBucket> get _monthBuckets {
    if (identical(_bucketEntries, widget.entries)) return _cachedBuckets;
    _bucketEntries = widget.entries;
    final sorted = [...widget.entries]..sort((a, b) {
        final byDate = b.date.compareTo(a.date);
        if (byDate != 0) return byDate;
        return b.createdAt.compareTo(a.createdAt);
      });

    final months = <String, List<DiaryEntry>>{};
    for (final entry in sorted) {
      final key = _monthKey(entry.date);
      months.putIfAbsent(key, () => []).add(entry);
    }

    return _cachedBuckets = [
      for (final monthEntries in months.values)
        _TimelineMonthBucket(monthEntries),
    ];
  }

  List<_TimelineMonthBucket> get _loadedBuckets {
    final buckets = _monthBuckets;
    return buckets.take(_visibleMonthCount.clamp(0, buckets.length)).toList();
  }

  void _toggleYear(int year) {
    setState(() {
      if (!_collapsedYears.remove(year)) {
        _collapsedYears.add(year);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensureFilled());
  }

  void _toggleMonth(String monthKey) {
    setState(() {
      if (!_collapsedMonths.remove(monthKey)) {
        _collapsedMonths.add(monthKey);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensureFilled());
  }

  @override
  Widget build(BuildContext context) {
    final buckets = _monthBuckets;
    final loadedBuckets = buckets.take(_visibleMonthCount).toList();
    final hasMore = _visibleMonthCount < buckets.length;
    var lastYear = -1;
    final slivers = <Widget>[
      const SliverToBoxAdapter(child: SizedBox(height: 8)),
    ];

    for (final bucket in loadedBuckets) {
      final startsNewYear = bucket.year != lastYear;
      if (!_collapsedYears.contains(bucket.year)) {
        final monthCollapsed = _collapsedMonths.contains(bucket.key);
        final groupSlivers = <Widget>[
          _TimelineStickyHeaderSliver(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: _TimelineMonthHeader(
                yearLabel: '${bucket.year}年',
                monthLabel: bucket.monthLabel,
                entryCount: bucket.entryCount,
                yearCollapsed: false,
                monthCollapsed: monthCollapsed,
                indentLeft: false,
                onToggleYear: () => _toggleYear(bucket.year),
                onToggleMonth: () => _toggleMonth(bucket.key),
              ),
            ),
          ),
        ];
        if (!monthCollapsed) {
          groupSlivers.add(SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, index) {
                  final day = bucket.dayGroups[index];
                  return _TimelineDayGroup(
                    day: day,
                    hasLineBefore: index == 0 && !startsNewYear,
                    hasLineAfter: index < bucket.dayGroups.length - 1,
                    onOpenEntry: widget.onOpenEntry,
                    onLongSelectEntry: widget.onLongSelectEntry,
                    selectedIds: widget.selectedIds,
                  );
                },
                childCount: bucket.dayGroups.length,
              ),
            ),
          ));
        }
        slivers.add(SliverMainAxisGroup(slivers: groupSlivers));
      } else if (startsNewYear) {
        slivers.add(SliverMainAxisGroup(slivers: [
          _TimelineStickyHeaderSliver(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: _TimelineMonthHeader(
                yearLabel: '${bucket.year}年',
                monthLabel: null,
                entryCount: buckets
                    .where((item) => item.year == bucket.year)
                    .fold<int>(0, (total, item) => total + item.entryCount),
                yearCollapsed: true,
                monthCollapsed: true,
                indentLeft: false,
                onToggleYear: () => _toggleYear(bucket.year),
                onToggleMonth: () => _toggleYear(bucket.year),
              ),
            ),
          ),
        ]));
      }
      lastYear = bucket.year;
    }

    if (hasMore) {
      slivers.add(
        const SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 18),
            child: Center(
              child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2)),
            ),
          ),
        ),
      );
    }
    slivers.add(const SliverToBoxAdapter(child: SizedBox(height: 20)));

    return CustomScrollView(
      key: const PageStorageKey('review-day-timeline-scroll'),
      controller: _scrollController,
      slivers: slivers,
    );
  }
}

class _TimelineMonthBucket {
  _TimelineMonthBucket(List<DiaryEntry> entries)
      : entries = [...entries],
        year = entries.first.date.year,
        month = entries.first.date.month,
        key = _monthKey(entries.first.date) {
    final grouped = <String, List<DiaryEntry>>{};
    for (final entry in entries) {
      grouped.putIfAbsent(entry.dayKey, () => []).add(entry);
    }
    dayGroups = grouped.entries
        .map((entry) => _TimelineDayBucket(entry.value))
        .toList()
      ..sort((a, b) => b.date.compareTo(a.date));
  }

  final List<DiaryEntry> entries;
  final int year;
  final int month;
  final String key;
  late final List<_TimelineDayBucket> dayGroups;

  int get entryCount => entries.length;
  String get label => '$year年$month月';
  String get yearMonthLabel => '$year年 · $month月';
  String get monthLabel => '$month月';
  String get contextLabel => '$year · $month月';
}

class _TimelineDayBucket {
  _TimelineDayBucket(List<DiaryEntry> entries)
      : entries =
            ([...entries]..sort((a, b) => b.createdAt.compareTo(a.createdAt))),
        date = entries.first.date,
        key = entries.first.dayKey;

  final List<DiaryEntry> entries;
  final DateTime date;
  final String key;
}

String _monthKey(DateTime date) =>
    '${date.year}-${date.month.toString().padLeft(2, '0')}';

class _TimelineStickyHeaderSliver extends StatelessWidget {
  const _TimelineStickyHeaderSliver({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return SliverPersistentHeader(
      pinned: true,
      delegate: _TimelineStickyHeaderDelegate(child: child),
    );
  }
}

class _TimelineStickyHeaderDelegate extends SliverPersistentHeaderDelegate {
  const _TimelineStickyHeaderDelegate({required this.child});

  final Widget child;

  @override
  double get minExtent => _TimelineMonthHeader.height;

  @override
  double get maxExtent => _TimelineMonthHeader.height;

  @override
  Widget build(
      BuildContext context, double shrinkOffset, bool overlapsContent) {
    final theme = Theme.of(context);
    return Material(
      color: theme.scaffoldBackgroundColor.withValues(alpha: 0.965),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: overlapsContent
                  ? theme.colorScheme.outlineVariant.withValues(alpha: 0.52)
                  : Colors.transparent,
            ),
          ),
        ),
        child: child,
      ),
    );
  }

  @override
  bool shouldRebuild(covariant _TimelineStickyHeaderDelegate oldDelegate) {
    return oldDelegate.child != child;
  }
}

class _TimelineMonthHeader extends StatelessWidget {
  const _TimelineMonthHeader(
      {required this.yearLabel,
      this.monthLabel,
      required this.entryCount,
      required this.yearCollapsed,
      required this.monthCollapsed,
      required this.indentLeft,
      required this.onToggleYear,
      required this.onToggleMonth});

  static const height = 46.0;
  static const _contentHeight = 34.0;

  final String? yearLabel;
  final String? monthLabel;
  final int entryCount;
  final bool yearCollapsed;
  final bool monthCollapsed;
  final bool indentLeft;
  final VoidCallback onToggleYear;
  final VoidCallback onToggleMonth;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final shinen = theme.shinenColors;
    return Padding(
      padding: EdgeInsets.only(left: indentLeft ? 56 : 0),
      child: SizedBox(
        height: height,
        child: Padding(
          padding: const EdgeInsets.only(top: 2, bottom: 10),
          child: SizedBox(
            height: _contentHeight,
            child: Row(
              children: [
                if (yearLabel != null) ...[
                  _TimelineHeaderButton(
                    label: yearLabel!,
                    collapsed: yearCollapsed,
                    onTap: onToggleYear,
                    iconSize: 17,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: Text(
                      '/',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.outline.withValues(alpha: 0.72),
                      ),
                    ),
                  ),
                ],
                if (monthLabel != null) ...[
                  _TimelineHeaderButton(
                    label: monthLabel!,
                    collapsed: monthCollapsed,
                    onTap: onToggleMonth,
                    iconSize: 20,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                const Spacer(),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: switch (shinen.chipStyle) {
                      ShinenChipStyle.outline ||
                      ShinenChipStyle.ghost =>
                        Colors.transparent,
                      ShinenChipStyle.softFill => colorScheme
                          .surfaceContainerHighest
                          .withValues(alpha: 0.44),
                      ShinenChipStyle.tinted =>
                        colorScheme.primary.withValues(alpha: 0.1),
                    },
                    borderRadius: BorderRadius.circular(
                      shinen.chipStyle == ShinenChipStyle.softFill ? 8 : 999,
                    ),
                    border: Border.all(
                      color: shinen.chipStyle == ShinenChipStyle.ghost
                          ? Colors.transparent
                          : colorScheme.outlineVariant,
                    ),
                  ),
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    child: Text(
                      '$entryCount篇',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TimelineHeaderButton extends StatelessWidget {
  const _TimelineHeaderButton({
    required this.label,
    required this.collapsed,
    required this.onTap,
    required this.style,
    required this.iconSize,
  });

  final String label;
  final bool collapsed;
  final VoidCallback onTap;
  final TextStyle? style;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(2, 5, 5, 5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedRotation(
              turns: collapsed ? -0.25 : 0,
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOutCubic,
              child: Icon(Icons.keyboard_arrow_down, size: iconSize),
            ),
            const SizedBox(width: 2),
            Text(label, style: style),
          ],
        ),
      ),
    );
  }
}

class _TimelineDayGroup extends StatelessWidget {
  const _TimelineDayGroup(
      {required this.day,
      required this.hasLineBefore,
      required this.hasLineAfter,
      required this.onOpenEntry,
      required this.onLongSelectEntry,
      required this.selectedIds});

  final _TimelineDayBucket day;
  final bool hasLineBefore;
  final bool hasLineAfter;
  final void Function(String, BuildContext) onOpenEntry;
  final ValueChanged<String> onLongSelectEntry;
  final Set<String> selectedIds;

  @override
  Widget build(BuildContext context) {
    final date = day.date;
    const weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    final weekday = weekdays[date.weekday - 1];

    final colorScheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    final shinen = theme.shinenColors;
    final railColor = shinen.cardStyle == ShinenCardStyle.glass &&
            theme.brightness == Brightness.dark
        ? shinen.accent
        : colorScheme.primary;
    final lineColor = railColor.withValues(alpha: 0.32);

    return Stack(
      children: [
        if (hasLineBefore)
          Positioned(
            left: 21,
            top: 0,
            height: _TimelineDateBadge.height / 2,
            child: _TimelineRailLine(color: lineColor),
          ),
        if (hasLineAfter)
          Positioned(
            left: 21,
            top: _TimelineDateBadge.height,
            bottom: 0,
            child: _TimelineRailLine(color: lineColor),
          ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 42,
              child: Align(
                alignment: Alignment.topCenter,
                child: _TimelineDateBadge(
                  day: date.day,
                  weekday: weekday,
                  selected: true,
                  railColor: railColor,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var index = 0; index < day.entries.length; index++) ...[
                    _TimelineEntry(
                      key: ValueKey(day.entries[index].id),
                      entry: day.entries[index],
                      onOpenEntry: onOpenEntry,
                      onLongSelectEntry: onLongSelectEntry,
                      selected: selectedIds.contains(day.entries[index].id),
                    ),
                    SizedBox(
                      height: index == day.entries.length - 1 ? 6 : 8,
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _TimelineRailLine extends StatelessWidget {
  const _TimelineRailLine({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOutCubic,
      width: 1,
      color: color,
    );
  }
}

class _TimelineDateBadge extends StatelessWidget {
  const _TimelineDateBadge({
    required this.day,
    required this.weekday,
    required this.selected,
    required this.railColor,
  });

  static const height = 46.0;

  final int day;
  final String weekday;
  final bool selected;
  final Color railColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final shinen = theme.shinenColors;
    final isPaper = shinen.cardStyle == ShinenCardStyle.paper;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      width: 34,
      height: height,
      padding: const EdgeInsets.symmetric(vertical: 5),
      decoration: BoxDecoration(
        color: selected
            ? railColor.withValues(alpha: 0.12)
            : isPaper
                ? Colors.transparent
                : colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(shinen.controlRadius),
        border: selected || !isPaper
            ? Border.all(color: railColor.withValues(alpha: 0.32))
            : null,
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.center,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '$day',
              style: theme.textTheme.titleLarge?.copyWith(
                fontSize: 19,
                height: 1.05,
                fontFeatures: const [FontFeature.tabularFigures()],
                color: selected ? railColor : colorScheme.onSurface,
              ),
            ),
            Text(
              weekday,
              maxLines: 1,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                    height: 1.05,
                  ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TimelineEntry extends StatelessWidget {
  const _TimelineEntry(
      {super.key,
      required this.entry,
      required this.onOpenEntry,
      required this.onLongSelectEntry,
      required this.selected});

  final DiaryEntry entry;
  final void Function(String, BuildContext) onOpenEntry;
  final ValueChanged<String> onLongSelectEntry;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final meta = [
      if (isVisibleDiaryLocation(entry.location)) entry.location,
      if (entry.weather.trim().isNotEmpty && entry.weather != '天气')
        entry.weather,
      if (diaryTemperatureLabel(entry.temperature) != null)
        diaryTemperatureLabel(entry.temperature)!,
    ].join(' · ');

    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final shinen = theme.shinenColors;
    final radius = shinen.cardRadius;
    final isDark = theme.brightness == Brightness.dark;
    final isPaper = shinen.cardStyle == ShinenCardStyle.paper;
    final isGlass = shinen.cardStyle == ShinenCardStyle.glass;

    final background = diaryBackground(context, entry.backgroundColor);
    return Material(
      color: background ?? (selected
          ? colorScheme.primary.withValues(alpha: isDark ? 0.1 : 0.055)
          : shinen.cardColor(colorScheme.surface, isDark)),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: BorderSide(
          color: selected
              ? colorScheme.primary.withValues(alpha: isDark ? 0.46 : 0.34)
              : shinen
                  .cardBorderSide(colorScheme.outlineVariant)
                  .color
                  .withValues(alpha: 0.72),
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(radius),
        onTap: () => onOpenEntry(entry.id, context),
        onLongPress: () => onLongSelectEntry(entry.id),
        child: AnimatedContainer(
          duration: AppMotion.duration(context, AppMotion.response),
          curve: AppMotion.settle,
          padding: EdgeInsets.symmetric(
            horizontal: isGlass ? 20 : 16,
            vertical: 16,
          ),
          color: Colors.transparent,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      entry.title ?? entry.bodyPreview,
                      maxLines: entry.title == null
                          ? AppConstants.diaryPreviewMaxLines
                          : 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontSize: isPaper ? 17 : 16,
                        fontWeight: entry.title == null
                            ? FontWeight.w400
                            : isPaper
                                ? FontWeight.w700
                                : FontWeight.w600,
                        height: isGlass ? 1.5 : 1.4,
                      ),
                    ),
                    if (entry.title != null || meta.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      if (meta.isNotEmpty) ...[
                        Text(
                          meta,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              Theme.of(context).textTheme.labelSmall?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                        ),
                        if (entry.title != null) const SizedBox(height: 4),
                      ],
                      if (entry.title != null)
                        Text(
                          entry.bodyPreview,
                          maxLines: AppConstants.diaryPreviewMaxLines,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                            height: isGlass ? 1.6 : 1.5,
                          ),
                        ),
                    ],
                  ],
                ),
              ),
              AnimatedSwitcher(
                duration: AppMotion.duration(context, AppMotion.response),
                child: selected
                    ? Padding(
                        key: const ValueKey('selected'),
                        padding: const EdgeInsets.only(left: 10, top: 1),
                        child: Icon(Icons.check_circle,
                            size: 18, color: colorScheme.primary),
                      )
                    : const SizedBox.shrink(key: ValueKey('unselected')),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
