import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/services.dart';

import '../../../core/routing/app_routes.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/simple_markdown_text.dart';
import '../../../data/models/diary_analysis_status.dart';
import '../../../data/models/diary_entry.dart';
import '../../../data/repositories/diary_repository.dart';
import '../../../data/repositories/entry_summary_repository.dart';
import '../../../data/repositories/insight_repository.dart';
import '../../../data/repositories/memory_repository.dart';
import 'diary_edit_page.dart';

String? diaryTemperatureLabel(String? value) {
  final trimmed = value?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  final normalized = trimmed
      .replaceFirst(RegExp(r'\s*(℃|°C|C|°)$', caseSensitive: false), '')
      .trim();
  return normalized.isEmpty ? null : '$normalized℃';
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

  final countsByDay = <String, int>{};
  for (final day in dates.values) {
    countsByDay.update(day, (count) => count + 1, ifAbsent: () => 1);
  }
  final sameDayIds = dates.keys.where((id) => countsByDay[dates[id]]! > 1);
  final sameDayEntries = sameDayIds.isEmpty
      ? const <DiaryEntry>[]
      : await repository.getEntriesByIds(sameDayIds);
  final rank = {
    for (final (index, entry) in sameDayEntries.indexed) entry.id: index,
  };
  final previewIds = dates.keys.toList()
    ..sort((a, b) {
      final day = dates[a]!.compareTo(dates[b]!);
      if (day != 0) return day;
      // The repository returns same-day entries newest first.
      final order = (rank[b] ?? -1).compareTo(rank[a] ?? -1);
      return order == 0 ? a.compareTo(b) : order;
    });
  if (!navigator.mounted || source?.isCurrent == false) return;
  await showDiaryPreview(
    context: navigator.context,
    entryIds: previewIds,
    initialIndex: previewIds.indexOf(entryId),
    origin: origin,
    onOpenEntry: (id) {
      if (source?.isCurrent == false) return;
      final readerIds = dates.keys.toList()
        ..sort((a, b) {
          final day = dates[b]!.compareTo(dates[a]!);
          return day == 0 ? a.compareTo(b) : day;
        });
      navigator.pushNamed(
        AppRoutes.diaryEditPath(id),
        arguments: DiaryReadingSequence(id, readerIds),
      );
    },
  );
}

/// Shows [entryIds] from left to right, with the oldest entry first.
Future<void> showDiaryPreview({
  required BuildContext context,
  required List<String> entryIds,
  required ValueChanged<String> onOpenEntry,
  required BuildContext? Function() origin,
  int initialIndex = 0,
}) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final presentation = _PreviewPresentation(origin);
  final route = _DiaryPreviewRoute(
    reduced: MediaQuery.disableAnimationsOf(context),
    label: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    pageBuilder: (dialogContext, animation, _) => SafeArea(
      child: DiaryPreviewDialog._animated(
        entryIds: entryIds,
        initialIndex: initialIndex,
        animation: animation,
        presentation: presentation,
        onOpenEntry: (id) {
          presentation.openingReader = true;
          Navigator.of(dialogContext).pop(id);
        },
      ),
    ),
  );
  final selected = await navigator.push(route);
  await route.completed;
  if (selected != null && navigator.mounted) onOpenEntry(selected);
}

class _DiaryPreviewRoute extends RawDialogRoute<String> {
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

class _PreviewPresentation {
  _PreviewPresentation(this.origin) : openedFrom = _visibleOrigin(origin());

  final BuildContext? Function() origin;
  final Rect? openedFrom;
  bool openingReader = false;
  bool _hasReturnTarget = false;
  Rect? _returnTarget;

  Rect? anchor(AnimationStatus status) {
    if (openingReader) return null;
    if (status != AnimationStatus.reverse) return openedFrom;
    if (!_hasReturnTarget) {
      _returnTarget = _visibleOrigin(origin());
      _hasReturnTarget = true;
    }
    return _returnTarget;
  }

  static Rect? _visibleOrigin(BuildContext? context) {
    if (context == null || !context.mounted) return null;
    final box = context.findRenderObject();
    final bounds = _globalBounds(box);
    if (bounds == null) return null;
    final viewport = _globalBounds(RenderAbstractViewport.maybeOf(box));
    var visible = bounds.intersect(Offset.zero & MediaQuery.sizeOf(context));
    if (viewport != null) visible = visible.intersect(viewport);
    return visible.width >= 8 && visible.height >= 8 ? visible : null;
  }
}

Rect? _globalBounds(RenderObject? object) {
  if (object is! RenderBox || !object.attached || !object.hasSize) return null;
  final bounds = MatrixUtils.transformRect(
      object.getTransformTo(null), Offset.zero & object.size);
  return bounds.isFinite && !bounds.isEmpty ? bounds : null;
}

class DiaryPreviewDialog extends StatefulWidget {
  const DiaryPreviewDialog({
    super.key,
    required this.entryIds,
    required this.onOpenEntry,
    this.initialIndex = 0,
  })  : _animation = null,
        _presentation = null;

  const DiaryPreviewDialog._animated({
    required this.entryIds,
    required this.initialIndex,
    required this.onOpenEntry,
    required Animation<double> animation,
    required _PreviewPresentation presentation,
  })  : _animation = animation,
        _presentation = presentation;

  final List<String> entryIds;
  final int initialIndex;
  final ValueChanged<String> onOpenEntry;
  final Animation<double>? _animation;
  final _PreviewPresentation? _presentation;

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
  bool _leaving = false;
  final _entries = <String, Future<DiaryEntry?>>{};
  final _analyses = <String, Future<_PreviewAnalysis>>{};

  Future<_PreviewAnalysis> _loadAnalysis(DiaryEntry entry) async {
    final status = await _insightRepository.getStatus(entry.id);
    final statusLabel = switch (status?.state) {
      DiaryAnalysisState.queued => '等待分析日记',
      DiaryAnalysisState.analyzing => '正在分析日记',
      DiaryAnalysisState.failed => '分析失败',
      DiaryAnalysisState.incomplete => '分析未完成',
      _ => null,
    };
    if (statusLabel != null) {
      final message = status?.message?.trim();
      return (text: '', status: message?.isNotEmpty == true ? message : statusLabel);
    }
    final summary = await const EntrySummaryRepository().getSummary(entry.id);
    if (summary?.dayProposal case final proposal?) {
      final archive = const MemoryRepository().threads();
      if (!summary!.hasVerifiedDayNarrative(entry) ||
          (await archive.proposalsWithReplacedEvidence([proposal],
                  asOf: DateTime.now()))
              .isNotEmpty) {
        return (text: '', status: '原文有变化，分析待复核。');
      }
      return (text: summary.dayAnalysisText, status: null);
    }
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
  }

  @override
  void dispose() {
    _pageController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _go(int delta) {
    if (!_pageController.hasClients || _leaving) return;
    final next = _page + delta;
    if (next < 0 || next > widget.entryIds.length) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _pageController.jumpToPage(next);
      if (next == 0) _close();
      return;
    }
    _pageController.animateToPage(
      next,
      duration: AppMotion.page,
      curve: AppMotion.settle,
    );
  }

  void _close() {
    if (_leaving) return;
    _leaving = true;
    Navigator.of(context).pop();
  }

  void _openFullEntry(String id) {
    if (_leaving) return;
    if (widget._presentation == null) {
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
            future: _entries.putIfAbsent(
                activeId, () => const DiaryRepository().getEntryById(activeId)),
            builder: (context, snapshot) => FilledButton.icon(
              style: FilledButton.styleFrom(elevation: 3),
              onPressed: _page > 0 && snapshot.hasData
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
        _close();
      } else if (_settledPage != settled) {
        setState(() => _settledPage = settled);
      }
    });
    // Releasing at the edge may leave no frame scheduled to dismiss the route.
    binding.ensureVisualUpdate();
    return false;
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
                child: _PreviewExpansion(
                  animation: widget._animation,
                  presentation: widget._presentation,
                  paperInsets: const EdgeInsets.symmetric(
                      horizontal: _paperInset, vertical: 12),
                  child: Stack(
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
                          borderRadius: BorderRadius.circular(12),
                          child: NotificationListener<ScrollEndNotification>(
                            onNotification: _handlePageScrollEnd,
                            child: PageView.builder(
                              controller: _pageController,
                              scrollBehavior: diaryPageScrollBehavior(context),
                              itemCount: widget.entryIds.length + 1,
                              onPageChanged: (value) =>
                                  setState(() => _page = value),
                              itemBuilder: (context, page) {
                                if (page == 0) return const SizedBox.expand();
                                final index = page - 1;
                                final id = widget.entryIds[index];
                                return FutureBuilder<DiaryEntry?>(
                                  future: _entries.putIfAbsent(
                                      id,
                                      () => const DiaryRepository()
                                          .getEntryById(id)),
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
                                      analysisFuture: _analyses.putIfAbsent(
                                          id, () => _loadAnalysis(entry)),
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

class _PreviewExpansion extends StatefulWidget {
  const _PreviewExpansion({
    required this.animation,
    required this.presentation,
    required this.paperInsets,
    required this.child,
  });

  final Animation<double>? animation;
  final _PreviewPresentation? presentation;
  final EdgeInsets paperInsets;
  final Widget child;

  @override
  State<_PreviewExpansion> createState() => _PreviewExpansionState();
}

class _PreviewExpansionState extends State<_PreviewExpansion> {
  final _frameKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final animation = widget.animation;
    final presentation = widget.presentation;
    if (animation == null || presentation == null) return widget.child;
    final theme = Theme.of(context);
    return SizedBox.expand(
      key: _frameKey,
      child: AnimatedBuilder(
        animation: animation,
        child: widget.child,
        builder: (context, child) {
          final time = animation.value;
          var contentOpacity = time;
          var offset = Offset.zero;
          Rect? clip;
          Rect? movingPaper;
          var paperOpacity = 0.0;
          var radius = theme.shinenColors.cardRadius;
          if (!animation.isCompleted) {
            final frame =
                _globalBounds(_frameKey.currentContext?.findRenderObject());
            final source = presentation.anchor(animation.status);
            if (frame != null && source != null) {
              final viewport = Offset.zero & frame.size;
              final paper = widget.paperInsets.deflateRect(viewport);
              final progress = AppMotion.transform.transform(time);
              final current =
                  Rect.lerp(source.shift(-frame.topLeft), paper, progress)!;
              final reveal = Rect.fromCenter(
                center: paper.center,
                width: current.width,
                height: current.height,
              );
              clip = Rect.lerp(
                reveal,
                viewport,
                const Interval(0.72, 1).transform(time),
              );
              movingPaper = current;
              paperOpacity = const Interval(0, 0.12).transform(time) *
                  (1 - const Interval(0.72, 1).transform(time));
              radius = 6 + (radius - 6) * progress;
              offset = current.center - paper.center;
              contentOpacity = const Interval(0.32, 0.84).transform(time);
            }
          }

          return IgnorePointer(
            ignoring: !animation.isCompleted,
            child: Stack(
              clipBehavior: Clip.none,
              fit: StackFit.expand,
              children: [
                if (movingPaper != null && paperOpacity > 0)
                  Positioned.fromRect(
                    rect: movingPaper,
                    child: Opacity(
                      opacity: paperOpacity,
                      child: DecoratedBox(
                        key: const ValueKey('diary-preview-expanding-paper'),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surface,
                          borderRadius: BorderRadius.circular(radius),
                          border: Border.all(
                              color: theme.colorScheme.outlineVariant),
                        ),
                      ),
                    ),
                  ),
                Positioned.fill(
                  key: const ValueKey('diary-preview-content'),
                  child: Transform.translate(
                    offset: offset,
                    child: ClipRect(
                      clipper: clip == null ? null : _PreviewClip(clip),
                      child: Opacity(opacity: contentOpacity, child: child),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _PreviewClip extends CustomClipper<Rect> {
  const _PreviewClip(this.bounds);

  final Rect bounds;

  @override
  Rect getClip(Size size) => bounds;

  @override
  bool shouldReclip(_PreviewClip oldClipper) => bounds != oldClipper.bounds;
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
          color: shinen.cardColor(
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
                              child: SimpleMarkdownText(text: analysis),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
              if (!loading && analysis.isEmpty)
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
  Widget build(BuildContext context) {
    final baseStyle = style ?? Theme.of(context).textTheme.bodyMedium;
    return RichText(
      text: TextSpan(
        style: baseStyle?.copyWith(
          color: baseStyle.color ?? Theme.of(context).colorScheme.onSurface,
        ),
        children: _spans(context, text),
      ),
    );
  }

  List<TextSpan> _spans(BuildContext context, String value) {
    final spans = <TextSpan>[];
    final pattern = RegExp(r'(\*\*[^*]+\*\*|`[^`]+`)');
    var cursor = 0;
    for (final match in pattern.allMatches(value)) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: value.substring(cursor, match.start)));
      }
      final token = match.group(0)!;
      if (token.startsWith('**')) {
        spans.add(TextSpan(
          text: token.substring(2, token.length - 2),
          style: const TextStyle(fontWeight: FontWeight.w700),
        ));
      } else if (token.startsWith('`')) {
        spans.add(TextSpan(
          text: token.substring(1, token.length - 1),
          style: TextStyle(
            fontFamily: 'monospace',
            backgroundColor:
                Theme.of(context).colorScheme.surfaceContainerHighest,
          ),
        ));
      }
      cursor = match.end;
    }
    if (cursor < value.length) {
      spans.add(TextSpan(text: value.substring(cursor)));
    }
    return spans;
  }
}
