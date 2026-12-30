import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'app_theme.dart';
import 'theme_engine.dart';
import 'ambient.dart';
import 'daylight.dart';
import 'life_options.dart';
import 'life_scene.dart';

extension SceneNavigation on ThemeScene {
  List<IconData> get icons => switch (this) {
        ThemeScene.journal => const [
            Icons.today_outlined,
            Icons.history_outlined,
            Icons.auto_awesome_outlined,
            Icons.person_outline
          ],
        ThemeScene.dawn => const [
            Icons.wb_sunny_rounded,
            Icons.timelapse_rounded,
            Icons.cloud_rounded,
            Icons.face_rounded
          ],
        ThemeScene.film => const [
            Icons.camera_alt_outlined,
            Icons.photo_library_outlined,
            Icons.forum_outlined,
            Icons.badge_outlined
          ],
        ThemeScene.rain => const [
            Icons.nights_stay_outlined,
            Icons.access_time,
            Icons.bubble_chart_outlined,
            Icons.account_circle_outlined
          ],
        ThemeScene.blueprint => const [
            Icons.dashboard_outlined,
            Icons.view_timeline_outlined,
            Icons.terminal,
            Icons.manage_accounts_outlined
          ],
        ThemeScene.garden => const [
            Icons.local_florist_outlined,
            Icons.park_outlined,
            Icons.spa_outlined,
            Icons.cottage_outlined
          ],
        ThemeScene.letter => const [
            Icons.edit_note,
            Icons.markunread_mailbox_outlined,
            Icons.favorite_border,
            Icons.contact_mail_outlined
          ],
        ThemeScene.frost => const [
            Icons.ac_unit,
            Icons.calendar_month_outlined,
            Icons.air,
            Icons.person_2_outlined
          ],
      };

  double get inset => switch (this) {
        ThemeScene.blueprint => 12,
        ThemeScene.film => 28,
        ThemeScene.letter => 24,
        _ => 20,
      };
}

/// One continuous canvas behind both the transparent toolbar and the feed.
class LivingPaper extends StatelessWidget {
  const LivingPaper({super.key, required this.scene, required this.child});
  final ThemeScene scene;
  final Widget child;
  static bool supports(ThemeScene s) =>
      s == ThemeScene.dawn || s == ThemeScene.garden || s == ThemeScene.frost;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ink = theme.colorScheme.primary;
    final accent = theme.shinenColors.accent;
    final light = ThemeLayout.of(context).style.light;
    final prefs = LifeScope.of(context);
    final years = LifeData.records(context).years.length;
    final dark = theme.brightness == Brightness.dark;
    final dawn = scene == ThemeScene.dawn;
    return ColoredBox(
        color: theme.scaffoldBackgroundColor,
        child: Stack(fit: StackFit.expand, children: [
          Positioned(
              top: MediaQuery.paddingOf(context).top,
              left: 0,
              right: 0,
              height: dawn ? 208 : 168,
              child: dawn
                  ? Stack(fit: StackFit.expand, children: [
                      AmbientPaint(
                          (c, s, _) =>
                              Daylight.at(prefs.clock(DateTime.now()), light)
                                  .draw(c, s, ink, dark, years: years),
                          interval: const Duration(minutes: 1)),
                      const WeatherLayer(),
                      AmbientPaint((c, s, t) {
                        for (int i = 0; i < 3; i++) {
                          final x = s.width * (.27 + .24 * i) +
                              24 * math.sin(t * .12 + i);
                          final y = 47.0 + i * 13 + 3 * math.sin(t * .31 + i);
                          c.save();
                          c.translate(x, y);
                          c.scale(10, 1);
                          const bounds = Rect.fromLTRB(-7, -7, 7, 7);
                          c.drawOval(
                              bounds,
                              Paint()
                                ..shader = const RadialGradient(colors: [
                                  Color(0x42ffffff),
                                  Color(0x00ffffff)
                                ]).createShader(bounds));
                          c.restore();
                        }
                      })
                    ])
                  : AmbientPaint((c, s, t) {
                      _ScenePainter(scene, ink, accent,
                              theme.scaffoldBackgroundColor, true, const [], t)
                          .paint(c, s);
                    })),
          child
        ]));
  }
}

/// The header and the page share a motif, with quieter marks behind text.
class ScenePaper extends StatelessWidget {
  const ScenePaper({super.key, this.header = false, required this.child});
  final bool header;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = ThemeLayout.of(context).style;
    final backdrop = style.assets['wallpaper.webp'] ??
        style.assets['wallpaper.png'] ??
        style.assets['wallpaper.jpg'];
    if (header) {
      final scene =
          ThemeLayout.of(context).backdrop ?? theme.shinenColors.scene;
      final pattern = ThemeLayout.of(context).pattern;
      return Stack(fit: StackFit.passthrough, children: [
        Positioned.fill(
            child: AmbientPaint((canvas, size, time) => _ScenePainter(
                    scene,
                    theme.colorScheme.primary,
                    theme.shinenColors.accent,
                    theme.scaffoldBackgroundColor,
                    true,
                    pattern,
                    time)
                .paint(canvas, size))),
        child
      ]);
    }
    final inner = CustomPaint(
      painter: _ScenePainter(
          ThemeLayout.of(context).backdrop ?? theme.shinenColors.scene,
          theme.colorScheme.primary,
          theme.shinenColors.accent,
          theme.scaffoldBackgroundColor,
          header,
          ThemeLayout.of(context).pattern),
      child: child,
    );
    if (header ||
        backdrop == null &&
            style.finish != Finish.wash &&
            style.finish != Finish.bloom &&
            style.finish != Finish.walnut) return inner;
    return Stack(children: [
      Positioned.fill(
          child: IgnorePointer(
              child: Opacity(
                  opacity: .11,
                  child: backdrop != null
                      ? Image.memory(backdrop,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => const SizedBox.shrink())
                      : ArtPlate(style.finish == Finish.wash
                          ? 'ink'
                          : style.finish == Finish.bloom
                              ? 'garden'
                              : 'study')))),
      inner
    ]);
  }
}

class ArtPlate extends StatelessWidget {
  const ArtPlate(this.art, {super.key});
  final String art;
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (_, box) {
        final tier = box.maxWidth * MediaQuery.devicePixelRatioOf(context) > 480
            ? 1024
            : 420;
        return Image.asset('assets/themes/$art-$tier.jpg',
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, __, ___) => ColoredBox(
                color: Theme.of(context).colorScheme.surfaceContainerHighest));
      });
}

class _ScenePainter extends CustomPainter {
  const _ScenePainter(
      this.scene, this.ink, this.accent, this.paper, this.header, this.pattern,
      [this.time = 0]);
  final double time;
  final List<int> pattern;
  final ThemeScene scene;
  final Color ink, accent, paper;
  final bool header;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    if (size.isEmpty) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    Paint tint(Color c, double opacity) =>
        Paint()..color = c.withValues(alpha: opacity);
    void line(double x, double y, double u, double v, Paint paint) =>
        canvas.drawLine(Offset(x, y), Offset(u, v), paint);
    if (pattern.length == 16) {
      final pen = tint(ink, .065);
      for (double y = 0; y < h; y += 72) {
        for (double x = 0; x < w; x += 72) {
          for (int row = 0; row < 16; row++) {
            for (int bit = 0; bit < 16; bit++) {
              if ((pattern[row] & (1 << bit)) != 0)
                canvas.drawRect(
                    Rect.fromLTWH(x + bit * 2, y + row * 2, 2, 2), pen);
            }
          }
        }
      }
    }
    final faint = tint(ink, header ? .15 : .065);
    final x = w - 100;
    switch (scene) {
      case ThemeScene.journal:
        if (header) {
          line(18, h - 6, w - 18, h - 6, tint(ink, .5));
          line(18, h - 3, w - 18, h - 3, faint);
          canvas.drawRRect(
              RRect.fromRectAndCorners(
                  Rect.fromLTWH(x, 0, 18, h * .64 + 2 * math.sin(time * 1.3)),
                  bottomLeft: const Radius.circular(9),
                  bottomRight: const Radius.circular(9)),
              tint(accent, .78));
          final gem = Offset(x + 9, h * .64 - 10 + 2 * math.sin(time * 1.3));
          canvas.drawCircle(
              gem, 5, tint(paper, .82)..style = PaintingStyle.stroke);
          canvas.drawCircle(gem, 2, tint(paper, .9));
        } else {
          for (double y = 28; y < h; y += 28) {
            line(0, y, w, y, faint);
          }
          line(13, 0, 13, h, tint(accent, .21));
        }
      case ThemeScene.dawn:
        final bounds = Offset.zero & size;
        canvas.drawRect(
            bounds,
            Paint()
              ..shader = LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    ink.withValues(alpha: header ? 0.18 : .09),
                    accent.withValues(alpha: .025)
                  ]).createShader(bounds));
        final base = header ? h : h + 1;
        if (header)
          canvas.drawCircle(Offset(x, h * .47 + 2 * math.sin(time * .72)), 22,
              tint(accent, .85));
        for (int i = 0; i < 3; i++) {
          final y = base - 20 + i * 7;
          canvas.drawPath(
              Path()
                ..moveTo(0, y)
                ..quadraticBezierTo(w * .24, y - 30 + i * 16, w * .52, y)
                ..cubicTo(w * .72, y + 20, w * .78, y - 60 + i * 18, w, y - 8)
                ..lineTo(w, h)
                ..lineTo(0, h)
                ..close(),
              tint(ink, header ? 0.16 : .07));
        }
      case ThemeScene.film:
        for (final left in [0.0, w - 16]) {
          canvas.drawRect(Rect.fromLTWH(left, 0, 16, h), tint(ink, .22));
          for (double y = header ? -11 + (time * 3) % 16 : 5; y < h; y += 16) {
            canvas.drawRRect(
                RRect.fromRectAndRadius(Rect.fromLTWH(left + 4, y, 8, 6),
                    const Radius.circular(1.5)),
                Paint()..color = paper);
          }
        }
        if (header) line(16, h - 1, w - 16, h - 1, tint(accent, .7));
      case ThemeScene.rain:
        canvas.drawRect(
            Offset.zero & size,
            Paint()
              ..shader = RadialGradient(
                  center: header ? const Alignment(.5, 0) : Alignment.topRight,
                  radius: 1.2,
                  colors: [
                    accent.withValues(alpha: header ? 0.22 : .09),
                    ink.withValues(alpha: .1),
                    Colors.transparent
                  ]).createShader(Offset.zero & size));
        if (header) {
          for (int i = 0; i < 5; i++) {
            final f = (time * .55 + i * .381) % 1;
            canvas.drawOval(
                Rect.fromCenter(
                    center: Offset(w * (i + .45) / 5, h - 6 - i % 2 * 6),
                    width: 4 + 36 * f,
                    height: 2 + 6 * f),
                tint(accent, .45 * (1 - f))..style = PaintingStyle.stroke);
          }
          canvas.drawCircle(Offset(x, h * .5), 21, tint(accent, .95));
          canvas.drawCircle(
              Offset(x + 8, h * .5 - 6),
              18,
              Paint()
                ..color = Color.alphaBlend(ink.withValues(alpha: .14), paper));
        }
        for (double u = 0; u < w + 10; u += 19) {
          for (double y = (u * 7 + time * 24) % 49 - (header ? 15 : 0);
              y < h;
              y += 49) {
            line(u, y, u - 5, y + 13, faint);
          }
        }
      case ThemeScene.blueprint:
        for (double u = 0; u < w; u += 20) {
          line(u, 0, u, h, faint);
        }
        for (double v = 0; v < h; v += 20) {
          line(0, v, w, v, faint);
        }
        if (header) {
          final stroke = tint(ink, .65)..style = PaintingStyle.stroke;
          final radar = Offset(x, h / 2);
          canvas.drawArc(Rect.fromCircle(center: radar, radius: 19),
              time * .62 - 1, 1, true, tint(ink, .16));
          canvas.drawCircle(radar, 10, stroke);
          for (int i = 0; i < 3; i++) {
            final phase = (time * .62 - 2.1 * i) % (2 * math.pi);
            canvas.drawCircle(
                radar + Offset.fromDirection(i * 2.1, 7.0 + 4 * i),
                1.8,
                tint(accent, .9 * math.exp(-phase)));
          }
          canvas.drawCircle(Offset(x, h / 2), 19, stroke);
          canvas.drawLine(Offset(x, h / 2),
              Offset(x, h / 2) + Offset.fromDirection(time * .62, 19), stroke);
          line(x - 27, h / 2, x + 27, h / 2, stroke);
          line(x, h / 2 - 27, x, h / 2 + 27, stroke);
          line(0, h - 1, w, h - 1, stroke);
        }
      case ThemeScene.letter:
        final stroke = tint(ink, header ? 0.38 : .12);
        if (header) {
          line(0, h - 22, w / 2, h - 2, stroke);
          line(w / 2, h - 2, w, h - 22, stroke);
          for (final r in [15.0, 19.0]) {
            canvas.drawCircle(
                Offset(34, h * .46), r, stroke..style = PaintingStyle.stroke);
          }
          final center = Offset(34, h * .46);
          for (int i = 0; i < 6; i++) {
            canvas.drawCircle(
                center +
                    Offset.fromDirection(
                        i * math.pi / 3, 6 + .6 * math.sin(time * 1.5)),
                3.8,
                tint(accent, .82));
          }
          canvas.drawCircle(center, 2, tint(ink, .75));
        } else {
          for (double y = 0; y < h; y += 20) {
            for (final left in [0.0, w - 6]) {
              line(left, y + 6, left + 6, y, tint(ink, .42)..strokeWidth = 4);
              line(left, y + 16, left + 6, y + 10,
                  tint(accent, .42)..strokeWidth = 4);
            }
          }
        }
      case ThemeScene.garden:
      case ThemeScene.frost:
        final garden = scene == ThemeScene.garden;
        canvas.translate(header ? w - 46 : w, header ? -4 : h);
        if (header) {
          final gust =
              .055 * math.sin(time * 1.12) + .026 * math.sin(time * 1.83 + .7);
          canvas.rotate(-.08 + gust);
          canvas.scale(math.min(1.12, w / 370), 1.19);
        }
        if (!header) canvas.scale(1, -1);
        canvas.scale(header ? 1 : 1.9);
        final stem = tint(ink, header ? 0.65 : .13)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4;
        canvas.drawPath(
            Path()
              ..moveTo(0, 0)
              ..quadraticBezierTo(-36, 46, -116, 55),
            stem);
        for (int i = 0; i < 6; i++) {
          canvas.save();
          final t = (i + 1) / 7;
          canvas.translate(-72 * t - 44 * t * t, 92 * t - 37 * t * t);
          canvas.rotate((i.isEven ? -.95 : .38) +
              .15 * math.sin(time * 1.55) * math.cos(i * .6 + time * .38));
          final leaf = tint(garden ? ink : accent, header ? 0.5 : .1);
          if (garden) {
            canvas.drawPath(
                Path()
                  ..moveTo(0, 0)
                  ..quadraticBezierTo(-14, -16, -31, 0)
                  ..quadraticBezierTo(-16, 12, 0, 0),
                leaf);
            for (int j = 0; j < 5; j++) {
              final a = j * math.pi * 2 / 5;
              canvas.drawCircle(Offset(5 * math.cos(a), 5 * math.sin(a)), 3.5,
                  tint(accent, header ? 0.95 : .2));
            }
          } else {
            line(0, 0, -10, 0, stem);
            canvas.drawArc(
                Rect.fromCircle(center: const Offset(-10, 0), radius: 19),
                2.19,
                1.9,
                true,
                leaf);
          }
          canvas.restore();
        }
        if (header && time % 14 < 4) {
          final f = time % 14 / 4;
          canvas.translate(
              -42 - 45 * f + 12 * math.sin(f * 8), 28 + (h * .68) * f);
          canvas.rotate(f * 6);
          drawLeaf(
              canvas,
              (garden ? ink : accent)
                  .withValues(alpha: .62 * math.sin(f * math.pi)));
        }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ScenePainter old) =>
      time != old.time ||
      pattern != old.pattern ||
      scene != old.scene ||
      ink != old.ink ||
      accent != old.accent ||
      paper != old.paper ||
      header != old.header;
}

class SceneDate extends StatelessWidget {
  static double toolbarHeight(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    return math.max(56, scaler.scale(19) * 1.18 + scaler.scale(12) * 1.25 + 12);
  }

  const SceneDate({super.key, required this.date, this.subtitle});
  final DateTime date;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scene = theme.shinenColors.scene;
    const weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    final day = weekdays[date.weekday - 1];
    final mm = date.month.toString().padLeft(2, '0');
    final dd = date.day.toString().padLeft(2, '0');
    final title = switch (scene) {
      ThemeScene.blueprint => '${date.year} / $mm / $dd',
      ThemeScene.film => '${date.year}.$mm.$dd',
      ThemeScene.letter => '${date.month}月${date.day}日',
      _ => '${date.month}月${date.day}日 $day',
    };
    final split = scene == ThemeScene.dawn ||
        scene == ThemeScene.frost ||
        scene == ThemeScene.garden;
    final centered = scene == ThemeScene.letter;
    final base =
        theme.appBarTheme.titleTextStyle ?? theme.textTheme.titleLarge!;
    final style = scene == ThemeScene.dawn || scene == ThemeScene.frost || scene == ThemeScene.rain
        ? base.copyWith(fontFamily: 'Roboto')
        : base;
    final meta = subtitle ?? (switch (scene) {
      ThemeScene.blueprint || ThemeScene.film || ThemeScene.letter => day,
      _ => null,
    });
    final detail = Text(meta ?? '',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(height: 1.2));
    return Row(mainAxisSize: MainAxisSize.min, children: [
      if (split) ...[
        Text(dd,
            style: style.copyWith(
                fontSize: 34, height: 1, color: theme.colorScheme.primary)),
        const SizedBox(width: 10),
      ],
      Flexible(
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: centered
                  ? CrossAxisAlignment.center
                  : CrossAxisAlignment.start,
              children: [
            FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(split ? '${date.month}月 · $day' : title,
                    style: style.copyWith(
                        height: 1.15, fontSize: split ? 16 : 19))),
            if (meta != null) ...[const SizedBox(height: 2), detail],
          ])),
    ]);
  }
}
