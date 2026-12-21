import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/routing/app_routes.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/simple_markdown_text.dart';
import '../../../data/models/diary_analysis_status.dart';
import '../../../data/models/diary_entry.dart';
import 'diary_color_picker.dart';
import 'diary_topics.dart';
import '../../../data/repositories/diary_repository.dart';
import '../../../data/repositories/entry_summary_repository.dart';
import '../../../data/repositories/insight_repository.dart';
import '../../../data/repositories/memory_repository.dart';
import 'diary_edit_page.dart';
import 'diary_surface_transition.dart';

String? diaryTemperatureLabel(String? value) {
  final trimmed = value?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  final normalized = trimmed
      .replaceFirst(RegExp(r'\s*(℃|°C|C|°)$', caseSensitive: false), '')
      .trim();
  return normalized.isEmpty ? null : '$normalized℃';
}

typedef DiaryEvidenceLink = ({String entryId, String label, String? excerpt});

class DiaryEvidenceDisclosure extends StatelessWidget {
  const DiaryEvidenceDisclosure({
    super.key,
    required this.sources,
    this.title = '关联日记',
    this.note,
  });

  final Iterable<DiaryEvidenceLink> sources;
  final String title;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final entries = <String, DiaryEvidenceLink>{};
    for (final source in sources) {
      final existing = entries[source.entryId];
      entries[source.entryId] = existing == null
          ? source
          : (
              entryId: existing.entryId,
              label: existing.label,
              excerpt: existing.excerpt ?? source.excerpt,
            );
    }
    if (entries.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return ExpansionTile(
      key: PageStorageKey(('diary-evidence', title, entries.keys.join(','))),
      title:
          Text('$title ${entries.length} 篇', style: theme.textTheme.titleSmall),
      tilePadding: EdgeInsets.zero,
      expandedAlignment: Alignment.centerLeft,
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      shape: const Border(),
      collapsedShape: const Border(),
      children: [
        if (note case final value? when value.isNotEmpty)
          Text(value, style: theme.textTheme.bodySmall),
        for (final source in entries.values)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DiaryPreviewLink(
                    entryId: source.entryId, title: source.label, inline: true),
                if (source.excerpt case final excerpt?
                    when excerpt.trim().isNotEmpty)
                  Text(excerpt,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall),
              ],
            ),
          ),
      ],
    );
  }
}

bool isVisibleDiaryLocation(String value) {
  final trimmed = value.trim();
  return trimmed.isNotEmpty &&
      trimmed != '未选择地点' &&
      trimmed != '点击选择地点' &&
      trimmed != '定位中';
}

class DiaryPreviewLink extends StatefulWidget {
  const DiaryPreviewLink({
    super.key,
    required this.entryId,
    required this.title,
    this.inline = false,
  });

  final String entryId;
  final String title;
  final bool inline;

  @override
  State<DiaryPreviewLink> createState() => _DiaryPreviewLinkState();
}

class _DiaryPreviewLinkState extends State<DiaryPreviewLink> {
  final _titleKey = GlobalKey();
  bool _opening = false;

  Future<void> _openPreview() async {
    if (_opening) return;
    _opening = true;
    try {
      await showDiaryTimelinePreview(
        context: context,
        entryId: widget.entryId,
        origin: () => _titleKey.currentContext,
      );
    } finally {
      _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: _openPreview,
      style: TextButton.styleFrom(
        alignment: Alignment.centerLeft,
        padding: widget.inline
            ? EdgeInsets.zero
            : const EdgeInsets.symmetric(horizontal: 2),
        minimumSize: widget.inline ? Size.zero : const Size(0, 36),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: Text(widget.title,
          key: _titleKey, maxLines: 2, overflow: TextOverflow.ellipsis),
    );
  }
}

Future<void> showDiaryTimelinePreview({
  required BuildContext context,
  required String entryId,
  required BuildContext? Function() origin,
}) async {
  final navigator = Navigator.of(context);
  final source = ModalRoute.of(context);
  const repository = DiaryRepository();
  final dates = await repository.listEntryDates();
  if (!dates.containsKey(entryId)) return;

  final previewIds = await repository.chronologicalIds(dates);
  if (!context.mounted || !navigator.mounted || source?.isCurrent == false) {
    return;
  }
  await showDiaryPreview(
    context: context,
    entryIds: previewIds,
    initialIndex: previewIds.indexOf(entryId),
    origin: origin,
    readerSequence: (id) => DiaryReadingSequence(id, previewIds),
  );
}

/// Shows [entryIds] from left to right, with the oldest entry first.
Future<void> showDiaryPreview({
  required BuildContext context,
  required List<String> entryIds,
  required FutureOr<DiaryReadingSequence?> Function(String) readerSequence,
  required BuildContext? Function() origin,
  int initialIndex = 0,
}) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final reduced = MediaQuery.disableAnimationsOf(context);
  final motion = DiarySurfaceMotion(origin, reduced: reduced);
  final paperKey = GlobalKey();
  final route = _DiaryPreviewRoute(
    reduced: reduced,
    label: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    pageBuilder: (dialogContext, animation, _) => SafeArea(
      child: DiaryPreviewDialog._animated(
        entryIds: entryIds,
        initialIndex: initialIndex,
        animation: animation,
        motion: motion,
        paperKey: paperKey,
        onOpenEntry: (id) async {
          final reading = await readerSequence(id);
          if (!dialogContext.mounted || ModalRoute.isCurrentOf(dialogContext) == false) return;
          final navigator = Navigator.of(dialogContext);
          if (reading == null) {
            navigator.pop();
            return;
          }
          final readerMotion = DiarySurfaceMotion.fromBounds(
            DiarySurfaceMotion.visibleBounds(paperKey.currentContext),
            returnTo: origin,
            reduced: MediaQuery.disableAnimationsOf(dialogContext),
          );
          // Keep the preview beneath the reader until the expansion completes.
          navigator.pushReplacementNamed(
            AppRoutes.diaryEditPath(id),
            arguments: DiaryRouteArguments(
              reading: reading,
              motion: readerMotion,
            ),
          );
        },
      ),
    ),
  );
  await navigator.push(route);
  await route.completed;
}

class _DiaryPreviewRoute extends RawDialogRoute<void> {
  _DiaryPreviewRoute({
    required super.pageBuilder,
    required this.reduced,
    required String label,
  }) : super(
          barrierLabel: label,
          transitionDuration: reduced ? Duration.zero : AppMotion.expand,
          transitionBuilder: (_, __, ___, child) => child,
          traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
        );

  final bool reduced;

  @override
  Duration get reverseTransitionDuration =>
      reduced ? Duration.zero : AppMotion.collapse;
}

class DiaryPreviewDialog extends StatefulWidget {
  const DiaryPreviewDialog({
    super.key,
    required this.entryIds,
    required this.onOpenEntry,
    this.initialIndex = 0,
  })  : _animation = null,
        _motion = null,
        _paperKey = null;

  const DiaryPreviewDialog._animated({
    required this.entryIds,
    required this.initialIndex,
    required this.onOpenEntry,
    required Animation<double> animation,
    required DiarySurfaceMotion motion,
    required GlobalKey paperKey,
  })  : _animation = animation,
        _motion = motion,
        _paperKey = paperKey;

  final List<String> entryIds;
  final int initialIndex;
  final ValueChanged<String> onOpenEntry;
  final Animation<double>? _animation;
  final DiarySurfaceMotion? _motion;
  final GlobalKey? _paperKey;

  @override
  State<DiaryPreviewDialog> createState() => _DiaryPreviewDialogState();
}

class _DiaryPreviewDialogState extends State<DiaryPreviewDialog> {
  static const _paperInset = 20.0;

  final _insightRepository = const InsightRepository();
  late final PageController _pageController;
  late final FocusNode _focusNode;
  late int _page;
  late int _settledPage;
  int _navigationRequest = 0;
  bool _leaving = false;
  final _entries = <String, Future<DiaryEntry?>>{};
  final _analyses = <String, Future<_PreviewAnalysis>>{};

  Future<DiaryEntry?> _entry(String id) =>
      _cachedLoad(_entries, id, () => const DiaryRepository().getEntryById(id));

  Future<_PreviewAnalysis> _analysis(DiaryEntry entry) =>
      _cachedLoad(_analyses, entry.id, () => _loadAnalysis(entry));

  Future<T> _cachedLoad<T>(
    Map<String, Future<T>> cache,
    String id,
    Future<T> Function() load,
  ) {
    return cache.putIfAbsent(id, () {
      final pending = load();
      pending.then<void>((value) {
        // A recreated page can paint cached content on its first frame.
        cache[id] = SynchronousFuture(value);
      }).ignore();
      return pending;
    });
  }

  void _preloadNearby(int page) {
    final first = math.max(1, page - 1);
    final last = math.min(widget.entryIds.length, page + 1);
    for (var nearby = first; nearby <= last; nearby++) {
      _entry(widget.entryIds[nearby - 1]).then<void>((entry) {
        if (mounted && entry != null) _analysis(entry);
      }).ignore();
    }
  }

  Future<_PreviewAnalysis> _loadAnalysis(DiaryEntry entry) async {
    final status = await _insightRepository.getStatus(entry.id);
    final statusLabel = switch (status?.state) {
      DiaryAnalysisState.queued => '等待分析日记',
      DiaryAnalysisState.analyzing => '正在分析日记',
      DiaryAnalysisState.failed => '分析失败',
      DiaryAnalysisState.incomplete => '分析未完成',
      _ => null,
    };
    final message = status?.message?.trim();
    final displayStatus = statusLabel == null
        ? null
        : message?.isNotEmpty == true
            ? message
            : statusLabel;
    final summary = await const EntrySummaryRepository().getSummary(entry.id);
    if (summary?.dayProposal case final proposal?) {
      final archive = const MemoryRepository().threads();
      if (!await const EntrySummaryRepository()
              .verifyDayNarrative(summary, entry) ||
          (await archive.proposalsWithReplacedEvidence([proposal],
                  asOf: DateTime.now()))
              .isNotEmpty) {
        return (text: '', status: displayStatus ?? '原文有变化，分析待复核。');
      }
      return (text: summary!.dayAnalysisText, status: displayStatus);
    }
    if (displayStatus != null) return (text: '', status: displayStatus);
    final legacy = await _insightRepository.getInsight(entry.id);
    return (text: legacy?.reflection.trim() ?? '', status: null);
  }

  @override
  void initState() {
    super.initState();
    _page = widget.initialIndex + 1;
    _settledPage = _page;
    _pageController = PageController(initialPage: _page);
    _focusNode = FocusNode();
    _preloadNearby(_page);
  }

  @override
  void dispose() {
    _pageController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _go(int delta) async {
    if (!_pageController.hasClients || _leaving) return;
    final next = _page + delta;
    if (next < 0 || next > widget.entryIds.length) return;
    final request = ++_navigationRequest;
    if (next > 0) {
      final from = _pageController.page;
      try {
        await _entry(widget.entryIds[next - 1]);
      } catch (_) {
        // Let the destination page show the read error.
      }
      if (!mounted ||
          _leaving ||
          request != _navigationRequest ||
          !_pageController.hasClients ||
          from != _pageController.page) {
        return;
      }
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      _pageController.jumpToPage(next);
      if (next == 0) _close(fromPageEdge: true);
      return;
    }
    _pageController.animateToPage(
      next,
      duration: AppMotion.page,
      curve: AppMotion.settle,
    );
  }

  void _close({bool fromPageEdge = false}) {
    if (_leaving) return;
    _leaving = true;
    if (fromPageEdge) widget._motion?.dismissedByPaging = true;
    Navigator.of(context).pop();
  }

  void _openFullEntry(String id) {
    if (_leaving || widget._animation?.isCompleted == false) return;
    if (widget._motion == null) {
      _close();
    } else {
      _leaving = true;
    }
    widget.onOpenEntry(id);
  }

  Widget _controls(String activeId) {
    final controls = Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        _PreviewArrow(
          icon: Icons.chevron_left,
          enabled: _page > 1,
          onPressed: () => _go(-1),
        ),
        const SizedBox(width: 10),
        Flexible(
          child: FutureBuilder<DiaryEntry?>(
            future: _entry(activeId),
            builder: (context, snapshot) => FilledButton.icon(
              style: FilledButton.styleFrom(elevation: 3),
              onPressed: _page > 0 && snapshot.data?.id == activeId
                  ? () => _openFullEntry(activeId)
                  : null,
              icon: const Icon(Icons.open_in_new),
              label: const Text('打开完整日记'),
            ),
          ),
        ),
        const SizedBox(width: 10),
        _PreviewArrow(
          icon: Icons.chevron_right,
          enabled: _page > 0 && _page < widget.entryIds.length,
          onPressed: () => _go(1),
        ),
      ],
    );
    final animation = widget._animation;
    if (animation == null) return controls;
    return FadeTransition(
      opacity: animation.drive(
          CurveTween(curve: const Interval(0.60, 1, curve: AppMotion.settle))),
      child: controls,
    );
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _close();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      _go(-1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      _go(1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  bool _handlePageScrollEnd(ScrollEndNotification notification) {
    if (notification.depth != 0 || !_pageController.hasClients) return false;
    final page = _pageController.page;
    if (page == null || (page - page.round()).abs() > 0.001) return false;
    final settled = page.round();
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      if (!mounted ||
          !_pageController.hasClients ||
          ((_pageController.page ?? -1) - settled).abs() > 0.001) {
        return;
      }
      if (settled == 0) {
        _close(fromPageEdge: true);
      } else if (_settledPage != settled) {
        setState(() => _settledPage = settled);
      }
    });
    // Releasing at the edge may leave no frame scheduled to dismiss the route.
    binding.ensureVisualUpdate();
    return false;
  }

  Widget _animatePaper(BuildContext context, Widget child) {
    final animation = widget._animation;
    final motion = widget._motion;
    if (animation == null || motion == null) return child;
    final theme = Theme.of(context);
    return DiarySurfaceTransition(
      animation: animation,
      motion: motion,
      paperKey: const ValueKey('diary-preview-expanding-paper'),
      paperColor: theme.colorScheme.surface,
      paperRadius: theme.shinenColors.cardRadius,
      paperInsets:
          const EdgeInsets.symmetric(horizontal: _paperInset, vertical: 12),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final width = math.min(screen.width * 0.92, 680.0);
    final height = math.min(screen.height * 0.82, 680.0);
    final index = math.max(0, _page - 1);
    final activeId = widget.entryIds[index];
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: Focus(
        autofocus: true,
        focusNode: _focusNode,
        onKeyEvent: _handleKey,
        child: SizedBox(
          width: width,
          height: height,
          child: Column(
            children: [
              Expanded(
                child: _animatePaper(
                  context,
                  Stack(
                    alignment: Alignment.center,
                    children: [
                      Positioned.fill(
                        child: IgnorePointer(
                          child: AnimatedBuilder(
                            animation: _pageController,
                            builder: (context, _) {
                              final page = (_pageController.hasClients
                                      ? _pageController.page ?? _page
                                      : _page)
                                  .toDouble();
                              final motion = reduceMotion
                                  ? 0.0
                                  : (page - _settledPage).clamp(-1.0, 1.0);
                              return _PaperLayers(
                                page: page.clamp(
                                    1.0, widget.entryIds.length.toDouble()),
                                pageCount: widget.entryIds.length,
                                motion: motion,
                                inset: _paperInset,
                              );
                            },
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: _paperInset, vertical: 12),
                        child: ClipRRect(
                          key: widget._paperKey,
                          borderRadius: BorderRadius.circular(12),
                          child: NotificationListener<ScrollEndNotification>(
                            onNotification: _handlePageScrollEnd,
                            child: PageView.builder(
                              controller: _pageController,
                              scrollBehavior: diaryPageScrollBehavior(context),
                              itemCount: widget.entryIds.length + 1,
                              onPageChanged: (value) {
                                setState(() => _page = value);
                                _preloadNearby(value);
                              },
                              itemBuilder: (context, page) {
                                if (page == 0) return const SizedBox.expand();
                                final index = page - 1;
                                final id = widget.entryIds[index];
                                return FutureBuilder<DiaryEntry?>(
                                  future: _entry(id),
                                  builder: (context, value) {
                                    final entry = value.data;
                                    if (entry == null) {
                                      return Material(
                                        child: Center(
                                          child: value.connectionState ==
                                                  ConnectionState.done
                                              ? const Text('无法读取日记')
                                              : const CircularProgressIndicator(),
                                        ),
                                      );
                                    }
                                    return _EntryPreviewPage(
                                      entry: entry,
                                      positionLabel:
                                          '${index + 1}/${widget.entryIds.length}',
                                      analysisFuture: _analysis(entry),
                                      onClose: _close,
                                    );
                                  },
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              _controls(activeId),
            ],
          ),
        ),
      ),
    );
  }
}

class _PaperLayers extends StatelessWidget {
  const _PaperLayers({
    required this.page,
    required this.pageCount,
    required this.motion,
    required this.inset,
  });

  final double page;
  final int pageCount;
  final double motion;
  final double inset;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final lift = math.sin(math.pi * motion.abs());
    return Stack(
      children: [
        for (final previous in [true, false])
          for (var depth = 2; depth >= 1; depth--)
            if (previous ? page > depth : pageCount - page > depth - 1)
              _edge(
                previous: previous,
                depth: depth,
                reveal: ((previous ? page - 1 : pageCount - page) - depth + 1)
                    .clamp(0.0, 1.0),
                expansion:
                    (previous ? motion < 0 : motion > 0) ? 6 * lift : -2 * lift,
                colors: colors,
              ),
      ],
    );
  }

  Widget _edge({
    required bool previous,
    required int depth,
    required double reveal,
    required double expansion,
    required ColorScheme colors,
  }) {
    final spread = (4 + (depth - 1) * 5 + expansion) * reveal;
    final offset = inset - spread;
    final verticalInset = 14.0 + depth * 6;
    return Positioned(
      top: verticalInset,
      bottom: verticalInset,
      left: previous ? offset : null,
      right: previous ? null : offset,
      width: spread + 5,
      child: DecoratedBox(
        key: ValueKey('diary-paper-${previous ? 'previous' : 'next'}-$depth'),
        decoration: BoxDecoration(
          color: Color.lerp(
            colors.surfaceContainerHigh,
            colors.surfaceContainerLow,
            (depth - 1) / 3,
          )!
              .withValues(alpha: reveal),
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
              color: colors.outlineVariant.withValues(alpha: 0.42 * reveal)),
        ),
      ),
    );
  }
}

class _PreviewArrow extends StatelessWidget {
  const _PreviewArrow(
      {required this.icon, required this.onPressed, required this.enabled});

  final IconData icon;
  final VoidCallback onPressed;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return IconButton.filledTonal(
      onPressed: enabled ? onPressed : null,
      icon: Icon(icon),
      style: IconButton.styleFrom(
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}

typedef _PreviewAnalysis = ({String text, String? status});

class _EntryPreviewPage extends StatelessWidget {
  const _EntryPreviewPage(
      {required this.entry,
      required this.positionLabel,
      required this.analysisFuture,
      required this.onClose});

  final DiaryEntry entry;
  final String positionLabel;
  final Future<_PreviewAnalysis> analysisFuture;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    final shinen = theme.shinenColors;
    final meta = [
      if (isVisibleDiaryLocation(entry.location)) entry.location,
      if (entry.weather.trim().isNotEmpty && entry.weather != '天气')
        entry.weather,
      if (diaryTemperatureLabel(entry.temperature) != null)
        diaryTemperatureLabel(entry.temperature)!,
    ].join(' · ');

    return FutureBuilder<_PreviewAnalysis>(
      future: analysisFuture,
      builder: (context, snapshot) {
        final analysis = snapshot.data?.text ?? '';
        final loading = snapshot.connectionState == ConnectionState.waiting;
        return Card(
          elevation: shinen.cardStyle == ShinenCardStyle.glass ? 1 : 0,
          shadowColor: Colors.black.withValues(alpha: 0.16),
          clipBehavior: Clip.antiAlias,
          margin: EdgeInsets.zero,
          color: diaryBackground(context, entry.backgroundColor) ?? shinen.cardColor(
              colorScheme.surface, theme.brightness == Brightness.dark),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(shinen.cardRadius),
            side: shinen.cardBorderSide(colorScheme.outlineVariant),
          ),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 8, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _dateLabel(entry.date),
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    Text(
                      positionLabel,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: onClose,
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ScrollConfiguration(
                  behavior: diaryPageScrollBehavior(context),
                  child: ListView(
                    key: PageStorageKey('preview-body-${entry.id}'),
                    primary: false,
                    padding: const EdgeInsets.all(18),
                    children: [
                      if (meta.isNotEmpty) ...[
                        Text(
                          meta,
                          style:
                              Theme.of(context).textTheme.bodySmall?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                        ),
                        const SizedBox(height: 14),
                      ],
                      _EntryMarkdownPreview(text: entry.content),
                      if (loading || analysis.isNotEmpty) ...[
                        const SizedBox(height: 18),
                        if (loading)
                          const LinearProgressIndicator(minHeight: 2)
                        else
                          Card(
                            elevation: 0,
                            margin: EdgeInsets.zero,
                            color: colorScheme.surfaceContainerHighest,
                            child: Padding(
                              padding: const EdgeInsets.all(14),
                              child: SimpleMarkdownText.boldOnly(text: analysis),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
              if (!loading &&
                  (analysis.isEmpty || snapshot.data?.status != null))
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
                  child: Text(
                    snapshot.hasError
                        ? '读取分析失败：${snapshot.error}'
                        : snapshot.data?.status ?? '还没有 AI 分析',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  static String _dateLabel(DateTime date) {
    const weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    return '${date.year}年${date.month}月${date.day}日 ${weekdays[date.weekday - 1]}';
  }
}

class _EntryMarkdownPreview extends StatelessWidget {
  const _EntryMarkdownPreview({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final lines = text.trim().isEmpty ? ['空白日记'] : text.split('\n');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final line in lines) _EntryMarkdownLine(line: line),
      ],
    );
  }
}

class _EntryMarkdownLine extends StatelessWidget {
  const _EntryMarkdownLine({required this.line});

  final String line;

  @override
  Widget build(BuildContext context) {
    final trimmed = line.trimRight();
    if (trimmed.trim().isEmpty) {
      return const SizedBox(height: 8);
    }

    final headingMatch = RegExp(r'^(#{1,3})\s+(.+)$').firstMatch(trimmed);
    if (headingMatch != null) {
      final level = headingMatch.group(1)!.length;
      final value = headingMatch.group(2)!.trim();
      final style = switch (level) {
        1 => Theme.of(context).textTheme.headlineSmall,
        2 => Theme.of(context).textTheme.titleLarge,
        _ => Theme.of(context).textTheme.titleMedium,
      };
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: _MarkdownInlineText(text: value, style: style),
      );
    }

    if (trimmed.startsWith('> ')) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: _MarkdownInlineText(text: trimmed.substring(2)),
          ),
        ),
      );
    }

    final bullet = RegExp(r'^[-*]\s+(.+)$').firstMatch(trimmed);
    if (bullet != null) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('• '),
            Expanded(child: _MarkdownInlineText(text: bullet.group(1)!)),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: _MarkdownInlineText(text: trimmed),
    );
  }
}

class _MarkdownInlineText extends StatelessWidget {
  const _MarkdownInlineText({required this.text, this.style});

  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => DiaryTopicText(
        text,
        style: style ?? Theme.of(context).textTheme.bodyMedium,
        markdown: true,
      );
}
