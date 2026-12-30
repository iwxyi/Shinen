import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'life_options.dart';
import 'record_growth.dart';
import 'shinen_mark.dart';
import 'theme_engine.dart';

/// Only aggregates are exposed to the drawing and the detail sheet.
class MarkGrowth {
  const MarkGrowth(
      {this.entries = 0,
      this.days = 0,
      this.years = 0,
      this.months = 0,
      this.recentEntries = 0,
      this.samples = 0,
      this.nights = 0});
  final int entries, days, years, months, recentEntries, samples, nights;
  // Damp the ring sweep while there is little monthly history.
  double get _confidence => days / (days + 12);
  int get bend => months == 0
      ? 0
      : (((days / months - 10) / 10).clamp(-1.0, 1.0) * _confidence * 4)
          .round();
  bool get twilight =>
      samples >= 5 && nights * 4 > samples && nights * 4 < samples * 3;
  String get skyName =>
      moon ? (twilight ? '弦月' : '星月') : (twilight ? '浮光' : '圆日');
  String get skySummary {
    if (samples < 5) return '还在了解你的书写习惯';
    if (nights * 2 == samples) return '白天和夜间动笔一样多';
    if (twilight) return moon ? '夜间动笔稍多' : '白天动笔稍多';
    return moon ? '多在夜间动笔' : '多在白天动笔';
  }

  int get rings => (years + 1).clamp(2, 4);
  bool get moon => samples >= 5 && nights * 2 > samples;
  double get strength => math.min(1, math.log(1 + days) / math.log(3651));
  double get opening {
    final x = recentEntries.clamp(0, 30) / 30;
    // Half linear, half quadratic ease-out. Even entry 30 still moves the tip.
    return x * (1.5 - .5 * x);
  }

  factory MarkGrowth.from(RecordIndex index, Iterable<DateTime> creationTimes,
      {DateTime? today}) {
    final now = today ?? DateTime.now();
    var recent = 0;
    // Construct civil dates, avoiding DST shifts when crossing midnight.
    for (var i = 0; i < 30; i++) {
      final day = DateTime.utc(now.year, now.month, now.day - i)
          .toIso8601String()
          .substring(0, 10);
      recent += index.byMonth[day.substring(0, 7)]?[day]?.length ?? 0;
    }
    final first = <int, int>{};
    for (final stamp in creationTimes) {
      final t = stamp.toLocal(), day = t.year * 10000 + t.month * 100 + t.day;
      final minutes = t.hour * 60 + t.minute;
      if (minutes < (first[day] ?? 1440)) first[day] = minutes;
    }
    return MarkGrowth(
        entries: index.entryCount,
        days: index.dayCount,
        years: index.years.length,
        months: index.months.length,
        recentEntries: recent,
        samples: first.length,
        nights: first.values.where((m) => m < 360 || m >= 1080).length);
  }

  // Theme-dependent colour calculations stay outside the animation loop.
  static final _palette = Expando<(Color, Color)>();
  static (Color, Color) _resolve(ThemeData theme) {
    final colors = theme.colorScheme;
    final surface = colors.surface.computeLuminance() + .05;
    Color legible(Color source) {
      final hsl = HSLColor.fromColor(source);
      var candidate = source;
      for (int i = 0; i <= 50; i++) {
        final l = candidate.computeLuminance() + .05;
        if (math.max(l, surface) / math.min(l, surface) >= 3) break;
        final delta = (surface > .23 ? -.02 : .02) * (i + 1);
        candidate =
            hsl.withLightness((hsl.lightness + delta).clamp(0, 1)).toColor();
      }
      return candidate;
    }

    // Custom finishes can regenerate Material secondary from a single seed.
    // Keep the actual palette accent even when that happens.
    final accent =
        theme.extension<TraceStoneColors>()?.accent ?? colors.secondary;
    return (legible(colors.primary), legible(accent));
  }

  ShinenMark painter(ThemeData theme,
      {bool small = false, double progress = 1}) {
    final (ink, accent) = _palette[theme] ??= _resolve(theme);
    return ShinenMark(
        rings: rings,
        moon: moon,
        twilight: twilight,
        bend: bend,
        strength: strength,
        opening: opening,
        ink: ink,
        accent: accent,
        small: small,
        progress: progress);
  }
}

/// Owned by Today, outside the theme-specific widget trees.
class MarkSession {
  bool played = false;
}

class MarkVisibility extends InheritedWidget {
  const MarkVisibility(
      {super.key, required this.visible, required super.child});
  final bool visible;
  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MarkVisibility>()?.visible ??
      true;
  @override
  bool updateShouldNotify(MarkVisibility oldWidget) =>
      oldWidget.visible != visible;
}

class MarkButton extends StatefulWidget {
  const MarkButton({super.key, required this.session, required this.growth});
  final MarkSession session;
  final Future<MarkGrowth> growth;
  @override
  State<MarkButton> createState() => _MarkButtonState();
}

class _MarkButtonState extends State<MarkButton>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _motion = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1500), value: 1);
  Timer? _delay;
  bool _active = true, _visible = false, _still = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _active = state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.valuesOf(context).enabled &&
        MarkVisibility.of(context) &&
        (ModalRoute.isCurrentOf(context) ?? true);
    _still = MediaQuery.disableAnimationsOf(context) ||
        ThemeLayout.of(context).motion == MotionStyle.still ||
        LifeScope.of(context).motion == LifeMotion.still;
    _schedule();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    _schedule();
  }

  void _schedule() {
    if (!_visible || !_active || _still) {
      _delay?.cancel();
      _delay = null;
      if (_motion.isAnimating) _motion.value = 1;
      if (_still && _visible && _active) widget.session.played = true;
      return;
    }
    if (widget.session.played || _delay != null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_active ||
          !_visible ||
          _still ||
          widget.session.played) {
        return;
      }
      _delay ??= Timer(const Duration(seconds: 1), () {
        _delay = null;
        if (!widget.session.played) _play();
      });
    });
  }

  void _play() {
    _delay?.cancel();
    _delay = null;
    if (!_active || !_visible || _still) return;
    widget.session.played = true;
    _motion.forward(from: 0);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _delay?.cancel();
    _motion.dispose();
    super.dispose();
  }

  void _details(MarkGrowth value) {
    var replay = 0;
    // The dialog route can sit above the page's motion preferences.
    final pageStill = _still;
    showDialog<void>(
        context: context,
        builder: (c) => StatefulBuilder(builder: (c, refresh) {
              final still = pageStill ||
                  MediaQuery.disableAnimationsOf(c) ||
                  ThemeLayout.of(c).motion == MotionStyle.still ||
                  LifeScope.of(c).motion == LifeMotion.still;
              void play() => refresh(() => replay++);
              final theme = Theme.of(c);
              final compact = MediaQuery.sizeOf(c).width < 400 ||
                  MediaQuery.textScalerOf(c).scale(14) > 17;
              final side = compact ? 108.0 : 128.0;
              final detail = theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant, height: 1.45);
              Widget stat(String label, String reason, String result) {
                final note = Text(reason, style: detail);
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Text(label, style: theme.textTheme.titleSmall),
                          const SizedBox(width: 18),
                          if (compact)
                            const Spacer()
                          else
                            Expanded(child: note),
                          const SizedBox(width: 8),
                          Text(result,
                              style: theme.textTheme.titleSmall?.copyWith(
                                  color: theme.colorScheme.primary,
                                  fontWeight: FontWeight.w700)),
                        ]),
                        if (compact) ...[const SizedBox(height: 3), note],
                      ]),
                );
              }

              final divider =
                  Divider(height: 1, color: theme.colorScheme.outlineVariant);
              return AlertDialog(
                insetPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
                titlePadding: const EdgeInsets.fromLTRB(22, 20, 22, 0),
                contentPadding: const EdgeInsets.fromLTRB(22, 4, 22, 0),
                title: const Text('我的拾年印记'),
                scrollable: true,
                content: SizedBox(
                    width: 390,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      if (still)
                        _picture(c, value, side, 1)
                      else
                        GestureDetector(
                            onTap: play,
                            behavior: HitTestBehavior.opaque,
                            child: RepaintBoundary(
                                child: TweenAnimationBuilder<double>(
                              key: ValueKey(replay),
                              duration: const Duration(milliseconds: 1500),
                              tween: Tween(
                                  begin: replay == 0 ? 1.0 : 0.0, end: 1.0),
                              builder: (context, t, _) =>
                                  _picture(context, value, side, t),
                            ))),
                      Wrap(
                          alignment: WrapAlignment.center,
                          spacing: 18,
                          children: [
                            Text('共 ${value.entries} 篇',
                                style: theme.textTheme.titleMedium),
                            Text('记录 ${value.days} 天',
                                style: theme.textTheme.titleMedium),
                          ]),
                      const SizedBox(height: 16),
                      divider,
                      stat(
                          '年轮',
                          switch (value.years) {
                            0 => '等待第一篇日记',
                            1 => '记录的第一年',
                            2 => '两个年份都留下了记录',
                            _ => '已留下多年的记录',
                          },
                          '${value.rings} 条'),
                      divider,
                      stat(
                          '书页',
                          '近一个月写得越多，书页越舒展',
                          value.recentEntries == 0
                              ? '初始开度'
                              : value.recentEntries >= 30
                                  ? '完全展开'
                                  : '展开 ${(100 * value.opening).round()}%'),
                      divider,
                      stat('渐变', '记录的日子越多，渐变越明显',
                          '${(100 * value.strength).round()}%'),
                      divider,
                      stat('日月', value.skySummary, value.skyName),
                      divider,
                    ])),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: const Text('知道了'))
                ],
              );
            }));
  }

  Widget _picture(
      BuildContext c, MarkGrowth value, double side, double progress) {
    return CustomPaint(
      size: Size.square(side),
      painter: value.painter(Theme.of(c), small: side < 64, progress: progress),
    );
  }

  @override
  Widget build(BuildContext context) {
    final layout = ThemeLayout.of(context).today;
    final side = layout == TodayLayout.newspaper
        ? 42.0
        : layout == TodayLayout.retro
            ? 32.0
            : 37.0;
    return FutureBuilder<MarkGrowth>(
        future: widget.growth,
        builder: (context, snapshot) {
          final growth = LifeScope.of(context).growth;
          final value =
              growth ? snapshot.data ?? const MarkGrowth() : const MarkGrowth();
          void details() {
            if (growth && snapshot.hasData) {
              _details(value);
              return;
            }
            ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
                content: Text(!growth
                    ? '主题成长已关闭'
                    : snapshot.hasError
                        ? '暂时无法读取印记'
                        : '正在读取印记')));
          }

          return Tooltip(
              triggerMode: TooltipTriggerMode.manual,
              message: _still ? '我的拾年印记' : '点击重播 · 长按或右键查看拾年印记',
              child: GestureDetector(
                  onSecondaryTap: details,
                  onLongPress: details,
                  child: IconButton(
                    padding: EdgeInsets.zero,
                    onPressed: _still ? details : _play,
                    icon: RepaintBoundary(
                        child: AnimatedBuilder(
                            animation: _motion,
                            builder: (c, _) =>
                                _picture(c, value, side, _motion.value))),
                  )));
        });
  }
}
