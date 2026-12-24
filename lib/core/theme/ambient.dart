import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'theme_engine.dart';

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

class _AmbientPaintState extends State<AmbientPaint>
    with WidgetsBindingObserver {
  final seconds = ValueNotifier<double>(0);
  Timer? timer;
  bool enabled = false;
  double speed = 1;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final layout = ThemeLayout.of(context);
    speed = layout.style.speed / 100;
    enabled =
        (context.dependOnInheritedWidgetOfExactType<AmbientScope>()?.enabled ??
                true) &&
            layout.motion != MotionStyle.still &&
            !MediaQuery.disableAnimationsOf(context) &&
            TickerMode.of(context) &&
            (ModalRoute.isCurrentOf(context) ?? true);
    sync(WidgetsBinding.instance.lifecycleState);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => sync(state);

  void sync(AppLifecycleState? state) {
    if (!enabled || state != null && state != AppLifecycleState.resumed) {
      timer?.cancel();
      timer = null;
      return;
    }
    timer ??= Timer.periodic(widget.interval, (_) {
      final box = context.findRenderObject() as RenderBox?;
      if (box == null || !box.attached || !box.hasSize || box.size.isEmpty) {
        return;
      }
      final y = box.localToGlobal(Offset.zero).dy;
      final view = View.of(context);
      if (y + box.size.height <= 0 ||
          y >= view.physicalSize.height / view.devicePixelRatio) {
        return;
      }
      seconds.value += widget.interval.inMilliseconds / 1000 * speed;
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    seconds.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
      child: RepaintBoundary(
          child: CustomPaint(
              size: Size.infinite, painter: _Frame(seconds, widget.draw))));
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
  const AtlasAir(this.kind, {super.key});
  final HistoryLayout kind;
  static final stars = List.generate(
      112, (i) => Offset.fromDirection(i * 2.39996, math.sqrt((i + .5) / 112)));
  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return AmbientPaint((c, s, t) {
      final w = s.width, h = s.height;
      if (kind == HistoryLayout.galaxy) {
        c.translate(w / 2, h / 2);
        final radius = s.center(Offset.zero).distance;
        final pen = Paint();
        for (int layer = 0; layer < 2; layer++) {
          c.save();
          c.rotate(t * (layer == 0 ? .008 : .014));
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
          ? const Color(0xffa9da83)
          : dark
              ? const Color(0xffefb267)
              : const Color(0xff985129);
      for (final side in [1, -1]) {
        c.save();
        c.translate(side == 1 ? 0 : w, 0);
        c.scale(side * math.min(w / 360, 1.45), 1);
        final wind = math.sin(t * 1.32 + side) * .045 + math.sin(t * .7) * .02;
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
      TodayLayout.retro ||
      TodayLayout.glass ||
      TodayLayout.board ||
      TodayLayout.cabinet ||
      TodayLayout.reel ||
      TodayLayout.shelf ||
      TodayLayout.tear ||
      TodayLayout.metrics ||
      TodayLayout.month ||
      TodayLayout.soft =>
        true,
      _ => false,
    };
    if (!draw) return child;
    final retroDesktop = kind == TodayLayout.retro;
    final stepped = retroDesktop || kind == TodayLayout.month;
    return Stack(children: [
      if (!retroDesktop) child,
      Positioned(
          right: retroDesktop ? 0 : 52,
          top: 0,
          width: 100,
          height: 35,
          child: AmbientPaint((c, s, t) {
            final p = Paint()..color = color.withValues(alpha: .24);
            final wave = math.sin(t * 1.12);
            switch (kind) {
              case TodayLayout.soft:
                for (int i = 0; i < 2; i++) {
                  final x = 30 + i * 38 + wave * (i == 0 ? 7 : -4),
                      y = 14.0 + i * 10;
                  p.color = color.withValues(alpha: .14);
                  c.drawPath(
                      Path()
                        ..moveTo(x - 21, y)
                        ..quadraticBezierTo(x - 18, y - 10, x - 10, y - 6)
                        ..cubicTo(x - 6, y - 21, x + 9, y - 14, x + 9, y - 7)
                        ..quadraticBezierTo(x + 19, y - 9, x + 21, y)
                        ..close(),
                      p);
                }
              case TodayLayout.glass:
                for (int i = 0; i < 3; i++) {
                  final x = 22.0 + i * 28;
                  final y = 18 + 6 * math.sin(t * .9 + i);
                  final r = 7.0 + i * 2;
                  c.drawCircle(
                      Offset(x, y), r, p..color = accent.withValues(alpha: .1));
                  c.drawArc(
                      Rect.fromCircle(center: Offset(x, y), radius: r),
                      3.5 + wave,
                      1.6,
                      false,
                      Paint()
                        ..color = Colors.white70
                        ..style = PaintingStyle.stroke
                        ..strokeWidth = 1.6);
                }
              case TodayLayout.dashboard:
              case TodayLayout.metrics:
                for (int i = 0; i < 9; i++) {
                  final h = 5 + 10 * (1 + math.sin(i * .77 + t * 1.25));
                  c.drawRRect(
                      RRect.fromRectAndRadius(
                          Rect.fromLTWH(28 + i * 7, 31 - h, 4, h),
                          const Radius.circular(2)),
                      p);
                }
              case TodayLayout.board:
              case TodayLayout.tear:
              case TodayLayout.book:
                c.translate(72, 0);
                c.rotate(.1 * wave);
                c.drawPath(
                    Path()
                      ..lineTo(15, 0)
                      ..lineTo(15, 28)
                      ..lineTo(7.5, 22)
                      ..lineTo(0, 28)
                      ..close(),
                    p..color = accent.withValues(alpha: .35));
              case TodayLayout.retro:
              case TodayLayout.month:
                final retro = kind == TodayLayout.retro;
                for (int i = 0; i < 15; i++) {
                  final active = (t / 1.112).round() % 15 == i;
                  p.color = (retro ? Colors.white : color)
                      .withValues(alpha: active ? .55 : .11);
                  c.drawRect(
                      Rect.fromLTWH(46.0 + i % 5 * 9, 4.0 + i ~/ 5 * 9, 6, 6),
                      p);
                }
              case TodayLayout.shelf:
              case TodayLayout.cabinet:
                for (int i = 0; i < 6; i++) {
                  final top = 9 + 3 * math.sin(i + t);
                  c.drawRect(
                      Rect.fromLTWH(36 + i * 9, top, 6, 29 - top),
                      p
                        ..color =
                            (i.isEven ? color : accent).withValues(alpha: .21));
                }
              case TodayLayout.newspaper:
              case TodayLayout.reel:
                final film = kind == TodayLayout.reel;
                for (int i = 0; i < 10; i++) {
                  final a = (1 + math.sin(i * .6 - t * 1.4)) * .14;
                  c.drawRect(
                      Rect.fromLTWH(6.0 + i * 9, film ? 10 : 3, film ? 5 : 8,
                          film ? 7 : 2),
                      p..color = color.withValues(alpha: a));
                }
              default:
                break;
            }
          },
              key: ValueKey(kind),
              interval: Duration(milliseconds: stepped ? 1112 : 50))),
      if (retroDesktop) child,
    ]);
  }
}
