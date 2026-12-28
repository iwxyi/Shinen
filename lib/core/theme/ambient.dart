import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'theme_engine.dart';
import 'life_options.dart';
import 'package:flutter/scheduler.dart';

class AmbientScope extends InheritedWidget {
  const AmbientScope({super.key, required this.enabled, required super.child});
  final bool enabled;
  @override
  bool updateShouldNotify(AmbientScope old) => enabled != old.enabled;
}

/// Only the illustration subscribes to the clock. No widget rebuild per frame.
class AmbientPaint extends StatefulWidget {
  const AmbientPaint(this.draw,
      {super.key, this.interval = const Duration(milliseconds: 50)});
  final Duration interval;
  final void Function(Canvas, Size, double) draw;
  @override
  State<AmbientPaint> createState() => _AmbientPaintState();
}

// One timer for all visible decorations. Slow layers keep their own cadence.
class _DecorClock {
  static final active = <_AmbientPaintState>{};
  static Timer? timer;
  static int period = 0;
  static int pressure = 0;
  static void timings(List<FrameTiming> frames) {
    for (final f in frames) {
      final slow = f.rasterDuration.inMilliseconds > 19 ||
          f.buildDuration.inMilliseconds > 19;
      pressure = (pressure + (slow ? 5 : -1)).clamp(0, 60);
    }
  }

  static void watch(_AmbientPaintState state, bool visible) {
    if (visible) {
      active.add(state);
    } else {
      active.remove(state);
    }
    var next = 0;
    for (final layer in active) {
      if (next == 0 || layer.ms < next) next = layer.ms;
    }
    if (next == period) return;
    if (period == 0) SchedulerBinding.instance.addTimingsCallback(timings);
    timer?.cancel();
    period = next;
    if (period == 0) {
      SchedulerBinding.instance.removeTimingsCallback(timings);
      pressure = 0;
      return;
    }
    timer = Timer.periodic(Duration(milliseconds: period), (_) {
      for (final layer in active) {
        layer.advance(period, pressure >= 30);
      }
    });
  }
}

class _AmbientPaintState extends State<AmbientPaint>
    with WidgetsBindingObserver {
  final seconds = ValueNotifier<double>(0);
  bool enabled = false, pending = false;
  double speed = 1;
  int ms = 50, elapsed = 0;
  ScrollPosition? scroll;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(AmbientPaint old) {
    super.didUpdateWidget(old);
    if (old.interval != widget.interval) configure();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = Scrollable.maybeOf(context)?.position;
    if (scroll != next) {
      scroll?.removeListener(checkAfterLayout);
      scroll = next?..addListener(checkAfterLayout);
    }
    configure();
  }

  void configure() {
    final layout = ThemeLayout.of(context);
    final mode = LifeScope.of(context).motion;
    speed = layout.style.speed /
        100 *
        switch (mode) {
          LifeMotion.gentle => .62,
          LifeMotion.immersive => 1.16,
          _ => 1
        };
    ms = math.max(
        mode == LifeMotion.gentle ? 82 : 1, widget.interval.inMilliseconds);
    enabled =
        (context.dependOnInheritedWidgetOfExactType<AmbientScope>()?.enabled ??
                true) &&
            mode != LifeMotion.still &&
            layout.motion != MotionStyle.still &&
            !MediaQuery.disableAnimationsOf(context) &&
            TickerMode.of(context) &&
            (ModalRoute.isCurrentOf(context) ?? true);
    if (!enabled) _DecorClock.watch(this, false);
    checkAfterLayout();
  }

  void checkAfterLayout() {
    if (!enabled || pending) return;
    pending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      pending = false;
      if (mounted) sync(WidgetsBinding.instance.lifecycleState);
    });
  }

  @override
  void didChangeMetrics() => checkAfterLayout();
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => sync(state);
  void sync(AppLifecycleState? state) {
    bool visible =
        enabled && (state == null || state == AppLifecycleState.resumed);
    if (visible) {
      final box = context.findRenderObject() as RenderBox?;
      visible = box != null && box.attached && box.hasSize && !box.size.isEmpty;
      if (visible) {
        final view = View.of(context);
        final bounds = MatrixUtils.transformRect(
            box.getTransformTo(null), Offset.zero & box.size);
        visible = bounds.overlaps(
            Offset.zero & (view.physicalSize / view.devicePixelRatio));
      }
    }
    _DecorClock.watch(this, visible);
  }

  void advance(int step, bool slow) {
    elapsed += step;
    final interval = slow && ms < 100 ? ms * 2 : ms;
    if (elapsed < interval) return;
    elapsed -= interval;
    seconds.value += interval / 1000 * speed;
  }

  @override
  void dispose() {
    _DecorClock.watch(this, false);
    scroll?.removeListener(checkAfterLayout);
    WidgetsBinding.instance.removeObserver(this);
    seconds.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    checkAfterLayout();
    return IgnorePointer(
        child: RepaintBoundary(
            child: CustomPaint(
                size: Size.infinite, painter: _Frame(seconds, widget.draw))));
  }
}

class _Frame extends CustomPainter {
  _Frame(this.time, this.draw) : super(repaint: time);
  final ValueNotifier<double> time;
  final void Function(Canvas, Size, double) draw;
  @override
  void paint(Canvas c, Size s) {
    c.save();
    c.clipRect(Offset.zero & s);
    draw(c, s, time.value);
    c.restore();
  }

  @override
  bool shouldRepaint(_Frame old) => draw != old.draw || time != old.time;
}

// Decorative particles only. Interactive dates stay fixed in the atlas.
class AtlasAir extends StatelessWidget {
  const AtlasAir(this.kind, {super.key, this.anniversary = false, this.month});
  final String? month;
  final bool anniversary;
  final HistoryLayout kind;
  static final stars = List.generate(
      112, (i) => Offset.fromDirection(i * 2.39996, math.sqrt((i + .5) / 112)));
  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final prefs = LifeScope.of(context);
    final season = prefs
        .seasonAt(month == null ? DateTime.now() : DateTime.parse('$month-01'));
    return AmbientPaint((c, s, t) {
      final w = s.width, h = s.height;
      if (kind == HistoryLayout.galaxy) {
        // A single intermittent streak, behind the fixed date markers.
        final period = anniversary
            ? 3.0
            : prefs.motion == LifeMotion.immersive
                ? 8.0
                : 13.0;
        final phase = (t + 9) % period;
        if (prefs.surprises && phase < 1.65 && t > 0) {
          final u = phase / 1.65;
          final y0 = .08 + (((t + 9) ~/ period) * .381966 % 1) * .32;
          final head = Offset(w * (1.05 - 1.17 * u), h * (y0 + .47 * u));
          final tail = head + Offset(w * .25, -h * .1);
          final fade = math.pow(math.sin(math.pi * u), 2).toDouble();
          final light = const Color(0xffcdfaff).withValues(alpha: .95 * fade);
          c.drawLine(
              tail,
              head,
              Paint()
                ..strokeWidth = 1.8
                ..shader = LinearGradient(
                        colors: [Colors.transparent, light],
                        begin: Alignment.topRight,
                        end: Alignment.bottomLeft)
                    .createShader(Rect.fromPoints(head, tail)));
          c.drawCircle(
              head, 6, Paint()..color = light.withValues(alpha: .16 * fade));
          c.drawCircle(head, 2, Paint()..color = light);
        }
        c.translate(w / 2, h / 2);
        final radius = s.center(Offset.zero).distance;
        final pen = Paint();
        for (int layer = 0; layer < 2; layer++) {
          c.save();
          c.rotate(t * (layer == 0 ? .016 : .034));
          for (int i = layer; i < stars.length; i += 2) {
            final p = stars[i] * radius;
            final glow = .5 + .5 * math.sin(t * (.7 + i % 3 * .3) + i * 7);
            pen.color = (i % 5 == 0 ? const Color(0xffa5e4ff) : Colors.white)
                .withValues(alpha: .22 + .56 * glow);
            c.drawCircle(p, i % 9 == 0 ? 1.1 + glow * .55 : .65, pen);
            if (i % 9 == 0) {
              c.drawCircle(p, 3 + glow * 2,
                  pen..color = pen.color.withValues(alpha: .12 * glow));
            }
          }
          c.restore();
        }
        return;
      }
      final garden = kind == HistoryLayout.garden;
      final leaf = garden
          ? const [
              Color(0xffa9da83),
              Color(0xff9bcc65),
              Color(0xff62ba76),
              Color(0xffefa54b),
              Color(0xffb2cfd1)
            ][season.index]
          : dark
              ? const Color(0xffefb267)
              : const Color(0xff985129);
      if (kind == HistoryLayout.rings) {
        final center = s.center(Offset.zero);
        final pen = Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round;
        for (int i = 0; i < 3; i++) {
          final radius = s.shortestSide * (.19 + i * .094);
          final angle = t * .32 + i * 2.25;
          pen
            ..color = leaf.withValues(alpha: .28 + .13 * math.sin(t + i))
            ..strokeWidth = 1.7;
          c.drawArc(Rect.fromCircle(center: center, radius: radius), angle, .72,
              false, pen);
        }
      }
      for (final side in [1, -1]) {
        c.save();
        c.translate(side == 1 ? 0 : w, 0);
        c.scale(side * math.min(w / 360, 1.45), 1);
        final gust =
            math.pow(.5 + .5 * math.cos((t - .6) * math.pi * 2 / 17), 6);
        final wind = math.sin(t * 1.32 + side) * (.022 + .058 * gust) +
            math.sin(t * .7) * .02;
        c.rotate(wind);
        c.drawPath(
            Path()
              ..moveTo(-4, 0)
              ..quadraticBezierTo(47, 33, 108, 11),
            Paint()
              ..color = leaf.withValues(alpha: .72)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.4);
        for (int i = 1; i <= 8; i++) {
          final f = i / 9;
          c.save();
          c.translate(-4 + 102 * f + 10 * f * f, 66 * f - 55 * f * f);
          c.rotate((i.isEven ? .88 : -.74) +
              .18 * math.sin(t * 1.65 - i * .65 + side));
          drawLeaf(c, leaf.withValues(alpha: .54 + .09 * (i % 4)));
          c.restore();
        }
        c.restore();
      }

      if (garden && prefs.surprises) {
        final u = (t % 27) / 9;
        if (u < 1) {
          c.save();
          c.translate(-18 + (w + 36) * u,
              h * (.4 + .14 * math.sin(t * 1.3)) + .035 * h * math.sin(t * 4));
          c.rotate(.27 * math.sin(t * 2));
          final span = 3 + 6 * (.5 + .5 * math.sin(t * 13));
          for (final side in [-1, 1]) {
            c.drawOval(
                Rect.fromCenter(
                    center: Offset(side * span * .64, -3),
                    width: span * 1.4,
                    height: 11),
                Paint()..color = const Color(0xffffce77));
            c.drawCircle(Offset(side * span * .58, 4), 3,
                Paint()..color = const Color(0xffe58365));
          }
          c.drawLine(
              const Offset(0, -4),
              const Offset(0, 5),
              Paint()
                ..strokeWidth = 2
                ..color = const Color(0xff603b2c));
          c.restore();
        }
      }
      final k = t % 17;
      if (k < 6) {
        final f = k / 6;
        final x = math.min(w * .22, 82.0) + 30 * f + 18 * math.sin(f * 8);
        c.translate((t ~/ 17).isEven ? x : w - x, 17 + f * h * .82);
        c.rotate(f * 6 + math.sin(f * 13));
        c.scale(.82, .72 * math.cos(f * 9));
        drawLeaf(c, leaf.withValues(alpha: .83 * math.sin(f * math.pi)));
      }
    });
  }
}

void drawLeaf(Canvas c, Color color) {
  c.drawPath(
      Path()
        ..moveTo(0, 0)
        ..quadraticBezierTo(8, -10, 20, 0)
        ..quadraticBezierTo(8, 9, 0, 0),
      Paint()..color = color);
  c.drawLine(Offset.zero, const Offset(14, 0),
      Paint()..color = Colors.black.withValues(alpha: .17 * color.a));
}

/// A small marginal detail on text-led layouts. Scrolls with the heading.
class PageAccent extends StatelessWidget {
  const PageAccent(this.kind, {required this.child, super.key});
  final TodayLayout kind;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    final accent = Theme.of(context).colorScheme.tertiary;
    final draw = switch (kind) {
      TodayLayout.newspaper ||
      TodayLayout.book ||
      TodayLayout.dashboard ||
      TodayLayout.metrics ||
      TodayLayout.month ||
      TodayLayout.soft =>
        true,
      _ => false,
    };
    if (!draw) return child;
    final soft = kind == TodayLayout.soft;
    final book = kind == TodayLayout.book;
    // Leave the toolbar to the date and controls at large text sizes.
    final media = MediaQuery.of(context);
    if (media.size.width < 310 ||
        media.textScaler.scale(16) > 20 ||
        media.size.height < 420) return child;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Stack(children: [
      if (book) child,
      Positioned(
          right: (soft ? 38.0 : 52.0) +
              (media.size.width >= 600 && !book && kind != TodayLayout.newspaper
                  ? 48
                  : 0),
          top: 0,
          width: soft ? 148 : 86,
          height: soft ? 54 : 39,
          child: AmbientPaint((c, s, t) {
            final p = Paint()..color = color.withValues(alpha: .36);
            switch (kind) {
              case TodayLayout.soft:
                if (media.size.width < 360) {
                  c.translate(32, 6);
                  c.scale(.78);
                }
                final sun = Offset(74 + 8 * math.sin(t * .26), 16);
                c.drawCircle(sun, 19, p..color = const Color(0x33ffba57));
                c.drawCircle(
                    sun,
                    13,
                    p
                      ..color = dark
                          ? const Color(0xffd5ddff)
                          : const Color(0xffffcc78));
                if (dark)
                  c.drawCircle(sun + const Offset(-4, -4), 11,
                      p..color = const Color(0xff263249));
                for (int i = 0; i < 3; i++) {
                  final x = const [39.0, 111.0, 69.0][i] +
                      const [9.0, -7.0, 8.0][i] * math.sin(t * .4 + i);
                  c.save();
                  c.translate(x, 32.0 + i * 7);
                  c.scale(const [.85, 1.02, .68][i]);
                  final path = Path()
                    ..moveTo(-31, 0)
                    ..quadraticBezierTo(-34, -12, -18, -11)
                    ..cubicTo(-13, -30, 9, -25, 11, -13)
                    ..quadraticBezierTo(25, -15, 26, -6)
                    ..quadraticBezierTo(39, 2, 21, 3)
                    ..lineTo(-24, 3)
                    ..close();
                  c.drawPath(path, p..color = color.withValues(alpha: .21));
                  c.translate(0, -3);
                  c.drawPath(
                      path,
                      p
                        ..color = Color.lerp(
                            dark ? const Color(0xff505b7a) : Colors.white,
                            color,
                            .07 * i)!);
                  c.restore();
                }
              case TodayLayout.dashboard:
                for (int i = 0; i < 9; i++) {
                  final v = .5 + .5 * math.cos(t * 1.9 - i % 3 - i ~/ 3);
                  c.drawRRect(
                      RRect.fromRectAndRadius(
                          Rect.fromCenter(
                              center:
                                  Offset(51.0 + i % 3 * 11, 8.0 + i ~/ 3 * 11),
                              width: 5 + 4 * v,
                              height: 5 + 4 * v),
                          const Radius.circular(2)),
                      p
                        ..color = Color.lerp(color, accent, v)!
                            .withValues(alpha: .18 + .48 * v));
                }
              case TodayLayout.metrics:
                final path = Path();
                for (int i = 0; i <= 34; i++) {
                  final x = 12 + i * 2.0,
                      y = 20 +
                          math.sin(i * .41 - t * 2) *
                              (3 + 8 * math.pow(math.sin(i * .092), 2));
                  if (i == 0) {
                    path.moveTo(x, y);
                  } else {
                    path.lineTo(x, y);
                  }
                }
                c.drawPath(
                    path,
                    p
                      ..style = PaintingStyle.stroke
                      ..strokeWidth = 2);
              case TodayLayout.book:
                c.translate(58, 0);
                c.rotate(.095 * math.sin(t * 1.12));
                final ribbon = Path()
                  ..lineTo(19, 0)
                  ..lineTo(19, 37)
                  ..lineTo(9.5, 29)
                  ..lineTo(0, 37)
                  ..close();
                c.drawPath(ribbon.shift(const Offset(2, 2)),
                    p..color = Colors.black12);
                c.drawPath(ribbon, p..color = accent.withValues(alpha: .85));
                for (final x in [3.0, 16.0]) {
                  c.drawLine(
                      Offset(x, 0),
                      Offset(x, 29),
                      p
                        ..color = const Color(0xaaffdf98)
                        ..strokeWidth = 1);
                }
              case TodayLayout.month:
                for (int i = 0; i < 15; i++) {
                  final active = (t / 1.112).round() % 15 == i;
                  c.drawRRect(
                      RRect.fromRectAndRadius(
                          Rect.fromLTWH(
                              31.0 + i % 5 * 10, 5.0 + i ~/ 5 * 10, 7, 7),
                          Radius.circular(active ? 4 : 1.5)),
                      p
                        ..color = (active ? accent : color)
                            .withValues(alpha: active ? .78 : .18));
                }
              case TodayLayout.newspaper:
                c.translate(50, 24);
                if (media.size.width < 360) c.scale(.72);
                p
                  ..style = PaintingStyle.stroke
                  ..strokeWidth = 1.25
                  ..color =
                      color.withValues(alpha: .55 + .16 * math.sin(t * 1.3));
                for (int i = 0; i < 9; i++) {
                  final angle = math.pi * i / 8;
                  c.drawLine(Offset.fromDirection(-angle, 13),
                      Offset.fromDirection(-angle, i.isEven ? 21 : 17), p);
                }
                c.drawArc(const Rect.fromLTWH(-10, -10, 20, 20), math.pi,
                    math.pi, false, p);
                for (int i = 0; i < 3; i++) {
                  final w = 32.0 - i * 8;
                  c.drawLine(Offset(-w, 3.0 * i), Offset(w, 3.0 * i), p);
                }
              default:
                break;
            }
          },
              key: ValueKey(kind),
              interval: Duration(
                  milliseconds: kind == TodayLayout.month ? 1112 : 66))),
      if (!book) child
    ]);
  }
}

/// The sky and the moving film are separate layers. Large lenses never reset;
/// the rising bubbles wrap only when entirely outside the viewport.
class LiquidSky extends StatelessWidget {
  const LiquidSky({super.key, required this.dark, required this.tint});
  final bool dark;
  final Color tint;

  @override
  Widget build(BuildContext context) => Stack(fit: StackFit.expand, children: [
        DecoratedBox(
            decoration: BoxDecoration(
                gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: dark
                        ? const [
                            Color(0xff0c1732),
                            Color(0xff173256),
                            Color(0xff27204a)
                          ]
                        : const [
                            Color(0xffe1f6ff),
                            Color(0xffb6dcfa),
                            Color(0xffd5c7ff)
                          ]))),
        Builder(builder: (context) {
          final prefs = LifeScope.of(context);
          final count = prefs.density * 6 +
              (prefs.motion == LifeMotion.immersive ? 5 : 0);
          return AmbientPaint((c, s, t) => _draw(c, s, t, count),
              interval: const Duration(milliseconds: 33));
        }),
      ]);

  void _draw(Canvas c, Size size, double time, int count) {
    final w = size.width,
        h = size.height,
        unit = math.min(size.shortestSide, 560.0);
    final colors = [
      Color.lerp(tint, const Color(0xff8175ff), .55)!,
      const Color(0xff16cbbb),
      const Color(0xffff88bc)
    ];
    for (int i = 0; i < 3; i++) {
      final a = time * (.34 - i * .045) + i * 2.25;
      final x = w * ((i == 1 ? .16 : .82) + .17 * math.sin(a));
      final y = h * (.15 + .33 * i + .145 * math.sin(.87 * a + i));
      final r = unit * (.30 + .035 * i + .022 * math.sin(a * 2));
      c.save();
      c.translate(x, y);
      c.rotate(.22 * math.cos(a));
      c.scale(1 + .09 * math.sin(a), 1 - .075 * math.sin(a));
      _lens(c, r, colors[i], a, true);
      c.restore();
    }
    for (int i = 0; i < count; i++) {
      final radius = unit * (.019 + .049 * ((i * 37) % 13) / 12);
      final progress = (time / (10 + i % 5 * 2.6) + .07 + i * .618034) % 1;
      final y = h + radius + 2 - (h + 2 * radius + 4) * progress;
      final edge = i.isEven ? .055 : .945;
      final x = w * (i % 3 == 0 ? .22 + .56 * ((i * .31) % 1) : edge) +
          unit * .065 * math.sin(time * .83 + i * 2.4);
      c.save();
      c.translate(x, y);
      _lens(c, radius, colors[i % 3], i + time * .42, false);
      c.restore();
    }
    // A soft veil behind the date keeps the title legible in both modes.
    final top = Rect.fromLTWH(0, 0, w, 88);
    final veil = dark ? const Color(0xff0c1732) : const Color(0xffe1f6ff);
    c.drawRect(
        top,
        Paint()
          ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                veil.withValues(alpha: .53),
                veil.withValues(alpha: 0)
              ]).createShader(top));
  }

  void _lens(Canvas c, double r, Color color, double phase, bool large) {
    final bounds = Rect.fromCircle(center: Offset.zero, radius: r);
    final light = dark ? .55 : .95;
    final hue = Color.lerp(color, dark ? const Color(0xff162a50) : Colors.white,
        dark ? .42 : .08)!;
    final rim = Colors.white.withValues(alpha: light);
    c.drawCircle(
        Offset.zero,
        r,
        Paint()
          ..shader = RadialGradient(colors: [
            hue.withValues(alpha: .08),
            hue.withValues(alpha: .28),
            hue.withValues(alpha: .60),
            Colors.white.withValues(alpha: large ? .38 : .56),
            hue.withValues(alpha: .53)
          ], stops: const [
            0,
            .61,
            .86,
            .965,
            1
          ]).createShader(bounds));
    c.drawCircle(
        Offset.zero,
        r,
        Paint()
          ..shader = LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                rim,
                Colors.white.withValues(alpha: 0),
                hue.withValues(alpha: .16),
                rim
              ],
              stops: const [
                0,
                .28,
                .69,
                1
              ]).createShader(bounds));
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..color = rim;
    final angle = 3.75 + .28 * math.sin(phase);
    c.drawArc(bounds.deflate(r * .105), angle - .33, .57, false,
        stroke..strokeWidth = large ? 2.5 : 1.5);
    c.drawArc(bounds.deflate(r * .11), angle + .33, .075, false, stroke);
    c.drawArc(bounds.deflate(r * .028), angle + 2.45, 1.05, false,
        stroke..strokeWidth = large ? 1.6 : .8);
  }
}
