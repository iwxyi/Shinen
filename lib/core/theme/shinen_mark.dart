import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Coordinates follow docs/brand/construct.mjs. Only the small-size stroke
/// weights and gaps differ from the 256-unit master.
class ShinenMark extends CustomPainter {
  const ShinenMark(
      {this.rings = 2,
      this.moon = false,
      this.twilight = false,
      this.bend = 0,
      this.strength = .85,
      this.ink = const Color(0xff3c492a),
      this.accent = const Color(0xff387569),
      this.opening = .61,
      this.progress = 1,
      this.small = false,
      this.simple = false})
      : assert(bend >= -4 && bend <= 4),
        assert(rings >= 2 && rings <= 4);

  final int rings, bend;
  final bool moon, small, simple, twilight;
  final double strength, progress, opening;
  final Color ink, accent;
  static const paper = Color(0xfffbf4e8);
  static const _s = Offset(116, 209);
  static const _sky = Offset(189, 75);
  static const _deg = math.pi / 180;
  static final _leaves = [_page(true), _page(false)];
  static final _covers = [_cover(false), _cover(true)];
  // At most 27 sets of curves. Animation frames reuse the same geometry.
  static final _curves = <(int, int), List<_Ring>>{};
  List<_Ring> get _arcs => _curves.putIfAbsent(
      (rings, bend), () => List.generate(rings, (i) => _Ring(rings, i, bend)));
  static final _crescent = Path.combine(
      PathOperation.difference,
      Path()..addOval(Rect.fromCircle(center: Offset.zero, radius: 20)),
      Path()
        ..addOval(Rect.fromCircle(center: const Offset(11, -5), radius: 18)));
  static final _star = Path()
    ..moveTo(14, -13)
    ..quadraticBezierTo(15, -6, 21, -5)
    ..quadraticBezierTo(15, -4, 14, 3)
    ..quadraticBezierTo(13, -4, 7, -5)
    ..quadraticBezierTo(13, -6, 14, -13)
    ..close();

  static Offset _at(Offset p, double degrees, double r) =>
      p + Offset.fromDirection(degrees * _deg, r);

  // Round the lower corner but retain the straight cut of the sheet.
  static Path _page(bool top) {
    final j = top ? const Offset(187, 118) : const Offset(204, 148);
    final start = top ? -22.0 : -10.0, radius = top ? 120.0 : 155.0;
    final h = top ? 23.0 : 24.0;
    final q = _at(j, start, -h);
    final p = _at(_at(j, start, -51), start + 90, 1.5 * h * h / radius);
    final o = _at(j, start + 90, radius);
    final tip = _at(o, start - 90 + (top ? 13 : 9), radius);
    final lower = top ? const Offset(199, 138) : const Offset(215, 169);
    final down = top ? 167.0 : 178.0, side = top ? 112.0 : 115.0;
    const r = 4.0;
    final d = _at(_at(lower, down + 90, r), side - 90, r);
    final length = (tip - d).distance;
    final c = _at(tip, side, length * .38), v = _at(d, side, -length * .5);
    final u = _at(lower, down, top ? 30 : 32);
    return Path()
      ..moveTo(_s.dx, _s.dy)
      ..cubicTo(p.dx, p.dy, q.dx, q.dy, j.dx, j.dy)
      ..arcToPoint(tip, radius: Radius.circular(radius))
      ..cubicTo(c.dx, c.dy, v.dx, v.dy, d.dx, d.dy)
      ..arcToPoint(lower, radius: const Radius.circular(r))
      ..cubicTo(u.dx, u.dy, top ? 143 : 156, top ? 160 : 165, _s.dx, _s.dy)
      ..close();
  }

  static Path _cover(bool right, [double flat = 0]) {
    // Mirror both covers around the binding, independent of page lift.
    final end = Offset(_s.dx + (right ? 106 : -106), 183);
    const middle = Offset(116, 212);
    final d = end - middle, r = -d.distanceSquared / (2 * d.dy);
    final center = end + Offset(0, r),
        angle = (middle - center).direction + math.pi / 2;
    Offset edge(int i, int sign) {
      final t = i / 48;
      final arc = center +
          Offset.fromDirection(
              angle * (1 - t) - math.pi / 2, r + sign * (3.8 - 1.7 * t * t));
      if (flat == 0) return arc;
      // A closed cover lies flat along the desk. Its curvature returns
      // during the turn, without ever projecting the cover edge-on.
      final line = Offset(
          _s.dx + (right ? 116 : -116) * t, 212 - sign * (3.8 - 1.7 * t * t));
      return Offset.lerp(arc, line, flat)!;
    }

    final path = Path()..moveTo(116, 207);
    for (int i = 1; i <= 48; i++) {
      final p = edge(i, 1);
      path.lineTo(p.dx, p.dy);
    }
    path.arcToPoint(edge(48, -1),
        radius: const Radius.circular(2.1), clockwise: right);
    for (int i = 47; i > 0; i--) {
      final p = edge(i, -1);
      path.lineTo(p.dx, p.dy);
    }
    return path
      ..lineTo(116, 216)
      ..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(size.shortestSide / 256);
    canvas.translate(-128, -128);
    final paint = Paint()..color = ink;
    double phase(double start, double end, Curve curve) =>
        curve.transform(((progress - start) / (end - start)).clamp(0.0, 1.0));

    // Resolve a sheet into its chord and camber. Compress only the camber
    // while stacked, then rotate the chord up around the shared binding.
    void leaf(Path path, double angle,
        {double lift = 0,
        double flat = 0,
        double chord = 0,
        double width = 1}) {
      canvas.save();
      canvas.translate(_s.dx, _s.dy - lift);
      canvas.rotate((angle * (1 - flat) + chord * flat) * _deg);
      if (flat > 0) {
        canvas.rotate(-chord * _deg);
        canvas.scale(1 + (width - 1) * flat, 1 - .84 * flat);
        canvas.rotate(chord * _deg);
      }
      canvas.translate(-_s.dx, -_s.dy);
      canvas.drawPath(path, paint);
      if (small) {
        canvas.drawPath(
            path,
            Paint()
              ..color = ink
              ..style = PaintingStyle.stroke
              ..strokeWidth = simple ? 4 : 1.25
              ..strokeJoin = StrokeJoin.round);
      }
      canvas.restore();
    }

    final left = phase(.035, .46, Curves.easeInOutCubic);
    // Stagger the starts while the preceding sheet is still accelerating.
    // Each sheet moves for 675 ms, with 150 ms between starts.
    double sheet(double start) => phase(start, start + .45, Curves.easeInOut);
    final top = sheet(.17);
    final middle = sheet(.27);
    final base = sheet(.37);
    final angle = 2.5 - 6 * opening;
    if (left == 1) leaf(_covers[0], 0);
    leaf(base == 1 ? _covers[1] : _cover(true, 1 - base), 0);
    leaf(_leaves[1], angle,
        lift: 4 * (1 - middle), flat: 1 - middle, chord: 26, width: .89);
    leaf(_leaves[0], 6 - 11 * opening,
        lift: 10 * (1 - top), flat: 1 - top, chord: 44, width: .77);
    if (middle < 1) {
      final height = math.max(10 * (1 - top), 4 * (1 - middle));
      canvas.drawLine(
          _s - Offset(0, height),
          _s,
          Paint()
            ..color = ink
            ..strokeWidth = 4
            ..strokeCap = StrokeCap.round);
    }
    if (left < 1) {
      // Connect the hinged edge to the stack, including at a vertical turn.
      final turn = 180 * (1 - left), lift = 13 * (1 - left);
      final hinge = _s - Offset(0, lift);
      final seam = Path()
        ..moveTo(116, 212)
        ..quadraticBezierTo(113, hinge.dy, hinge.dx, hinge.dy)
        ..lineTo(hinge.dx - 2 * math.sin(turn * _deg),
            hinge.dy + 2 * math.cos(turn * _deg));
      canvas.drawPath(
          seam,
          Paint()
            ..color = ink
            ..style = PaintingStyle.stroke
            ..strokeWidth = 7 - 4 * left
            ..strokeCap = StrokeCap.round);
      leaf(_cover(false, 1 - left), turn, lift: lift);
    }
    // Each new shoot starts early in the preceding shoot's growth.
    // Normalise the span so the last tip settles at 99% for 2–4 rings.
    const stagger = .28;
    final span = .67 / (1 + stagger * (rings - 1));
    // Map colour to each ring's full height, never to its animated bounds.
    // The root matches the solid cover as the tips take on the accent.
    final gradient = LinearGradient(
      begin: Alignment.bottomCenter,
      end: Alignment.topCenter,
      colors: [ink, Color.lerp(ink, accent, (strength / .32).clamp(0, 1))!],
      stops: [.80 - .51 * strength, 1 - .34 * strength],
    );
    final arcs = _arcs;
    for (int i = 0; i < rings; i++) {
      final start = .32 + i * stagger * span;
      final t = phase(start, start + span, Curves.easeInOut);
      if (t <= 0) continue;
      paint
        ..shader = gradient
            .createShader(Rect.fromLTRB(0, arcs[i].points.last.dy, 256, _s.dy))
        ..color = Colors.white.withValues(alpha: math.min(t * 8, 1.0));
      canvas.drawPath(
          arcs[i].path(
              t,
              simple
                  ? 2
                  : small
                      ? 1
                      : 0),
          paint);
    }
    final light = phase(.51, 1, Curves.easeInOutCubic);
    if (light > 0) {
      canvas.save();
      canvas.translate(_sky.dx, _sky.dy + (moon ? -39 : 34) * (1 - light));
      canvas.scale((simple ? 1.16 : 1.0) * (.55 + .45 * light));
      final gold = Paint()
        ..color = (moon ? const Color(0xffdfa954) : const Color(0xffea9950))
            .withValues(alpha: light);
      if (moon) {
        canvas.rotate(-.35 * (1 - light));
        canvas.drawPath(_crescent, gold);
        if (!simple && !twilight) {
          final sparkle = phase(.72, 1, Curves.easeOutBack);
          canvas.translate(14, -5);
          canvas.scale(sparkle);
          canvas.translate(-14, 5);
          canvas.drawPath(_star, gold);
        }
      } else if (twilight && !simple) {
        canvas.save();
        canvas.clipRect(const Rect.fromLTRB(-20, -20, 20, 7));
        canvas.drawCircle(Offset.zero, 19, gold);
        canvas.restore();
        canvas.drawRRect(
            RRect.fromLTRBR(-15, 12, 15, 17, const Radius.circular(2.5)), gold);
      } else {
        canvas.drawCircle(Offset.zero, 19, gold);
      }
      canvas.restore();
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(ShinenMark old) =>
      old.progress != progress ||
      old.rings != rings ||
      old.strength != strength ||
      old.ink != ink ||
      old.accent != accent ||
      old.moon != moon ||
      old.twilight != twilight ||
      old.bend != bend ||
      old.opening != opening ||
      old.small != small ||
      old.simple != simple;
}

class _Ring {
  _Ring(int count, int i, int bend) {
    final span = const [.52, .79, 1.0][count - 2];
    final v = .41 * (1 - span) + span * i / (count - 1);
    final e = Offset(116 + 65 * v - 28 * v * v, 38 + 64 * v);
    final j = Offset(39 + 52 * v, 114 + 28 * v),
        p = Offset(75 + 34 * v, 165 - 6 * v);
    final d = e - j, r = d.distanceSquared / (2 * d.dx);
    final q = j + Offset(0, math.sqrt(2 * r * (p.dx - j.dx) / 3));
    final center = j + Offset(r, 0),
        turn = math.atan2(-d.dy, r - d.dx) + bend * 2 * ShinenMark._deg;
    for (int n = 0; n <= 100; n++) {
      final t = n / 50, u = 1 - t;
      final point = n <= 50
          ? ShinenMark._s * (u * u * u) +
              p * (3 * u * u * t) +
              q * (3 * u * t * t) +
              j * (t * t * t)
          : center + Offset.fromDirection(math.pi + turn * (t - 1), r);
      length.add(n == 0 ? 0 : length.last + (point - points.last).distance);
      points.add(point);
    }
    for (int n = 0; n < points.length; n++) {
      final d = points[math.min(100, n + 1)] - points[math.max(0, n - 1)];
      normals.add(Offset(-d.dy, d.dx) / d.distance);
    }
  }
  final points = <Offset>[], normals = <Offset>[];
  final length = <double>[];
  final _rest = <int, Path>{};
  Path path(double t, int weight) {
    if (t == 1) return _rest.putIfAbsent(weight, () => _build(t, weight));
    return _build(t, weight);
  }

  Path _build(double t, int weight) {
    final limit = length.last * t;
    final outer = <Offset>[], inner = <Offset>[];
    for (int i = 0; i < length.length; i++) {
      final f = math.min(length[i] / limit, 1.0);
      final end = f >= 1;
      var p = points[i];
      if (end && i > 0) {
        p = Offset.lerp(points[i - 1], p,
            (limit - length[i - 1]) / (length[i] - length[i - 1]))!;
      }
      // The shoot starts upright. Each segment bends outwards only
      // as it matures, keeping the root anchored to the spine.
      if (t < 1) {
        final young = (1 - t) * (1 - t);
        p = Offset(p.dx + (ShinenMark._s.dx - p.dx) * young * .78, p.dy);
      }
      final h =
          (3.7 * math.pow(math.sin(math.pi * f), .85) + 1.65 * f * f * f) *
              (1 + weight * .17) *
              math.min(1.0, t * 1.6);
      outer.add(p + normals[i] * h);
      inner.add(p - normals[i] * h);
      if (end) break;
    }
    final path = Path()
      ..addPolygon(outer, false)
      ..arcToPoint(inner.last,
          radius: Radius.circular((outer.last - inner.last).distance / 2),
          clockwise: false);
    for (final p in inner.reversed.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    return path..close();
  }
}
