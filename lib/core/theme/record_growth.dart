import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Dates and opaque IDs only. Shared by the study shelf and the memory atlas.
class RecordIndex {
  // Repository snapshots are immutable and replaced on refresh. Share only
  // by identity so removals, restores and edits cannot reuse a stale index.
  static final _cache = Expando<RecordIndex>();
  static RecordIndex snapshot(Map<String, String> dates) =>
      _cache[dates] ??= RecordIndex(dates);

  RecordIndex(Map<String, String> dates) {
    for (final e in dates.entries) {
      final day = e.value;
      if (day.length != 10 || day[4] != '-' || day[7] != '-') continue;
      final year = _digits(day, 0, 4),
          month = _digits(day, 5, 7),
          d = _digits(day, 8, 10);
      if (year < 0 ||
          month < 1 ||
          month > 12 ||
          d < 1 ||
          d > DateUtils.getDaysInMonth(year, month)) continue;
      final ids = (byMonth[day.substring(0, 7)] ??= {})[day] ??= [];
      if (ids.isEmpty) {
        dayCount++;
        seed = (seed + (year * 373 + month * 31 + d) * d) % 65521;
      }
      ids.add(e.key);
      entryCount++;
    }
    months = byMonth.keys.toList()..sort();
    for (final key in months) {
      final year = key.substring(0, 4), days = byMonth[key]!;
      years[year] = (years[year] ?? 0) + days.length;
      final y = _digits(key, 0, 4), m = _digits(key, 5, 7);
      final start = DateTime.utc(y, m).weekday - 1;
      int earliest = 32;
      for (final day in days.keys) {
        final d = _digits(day, 8, 10);
        weekdays[(start + d - 1) % 7]++;
        if (d < earliest) earliest = d;
      }
      first ??= DateTime.utc(y, m, earliest);
    }
  }
  static int _digits(String value, int start, int end) {
    int n = 0;
    for (int i = start; i < end; i++) {
      final d = value.codeUnitAt(i) - 48;
      if (d < 0 || d > 9) return -1;
      n = n * 10 + d;
    }
    return n;
  }

  int entryCount = 0, seed = 0;
  final years = <String, int>{};
  final weekdays = List.filled(7, 0);
  final byMonth = <String, Map<String, List<String>>>{};
  late final List<String> months;
  DateTime? first;
  bool anniversary(DateTime now) =>
      first != null &&
      now.year > first!.year &&
      now.month == first!.month &&
      now.day == first!.day;
  int dayCount = 0;
  // Frequent early changes, then milestones up to ten years of writing.
  static const thresholds = [
    3,
    7,
    14,
    30,
    60,
    100,
    180,
    270,
    365,
    540,
    730,
    1095,
    1460,
    1825,
    2555,
    3650
  ];
  int get stage => thresholds.takeWhile((n) => n <= dayCount).length;
  int? get next => stage == thresholds.length ? null : thresholds[stage];
  String caption(bool sky) {
    final goal = next;
    final progress = sky ? '$stage 组星座' : '$stage 簇藤花';
    final reward = sky ? '星座' : '藤花';
    return '累计 $dayCount 天 · $progress${goal == null ? '' : ' · $goal 天添新$reward'}';
  }
}

/// Small gold patterns are permanent background landmarks, independent of
/// the month and visually distinct from the large blue date targets.
void paintConstellations(Canvas c, Size size, int stage, double opacity) {
  const order = [6, 8, 1, 15, 3, 12, 5, 10, 0, 14, 7, 9, 2, 13, 4, 11];
  const shapes = [
    [Offset(-2, -1), Offset(-1, 1), Offset(0, 0), Offset(1, 1), Offset(2, -1)],
    [
      Offset(-2, 1),
      Offset(-1, 0),
      Offset(0, .1),
      Offset(.5, -1),
      Offset(2, -.6),
      Offset(1.6, .6),
      Offset(0, .1)
    ],
    [
      Offset(-2, 0),
      Offset(-.3, -1),
      Offset(1, .6),
      Offset(2, -.2),
      Offset(-2, 0)
    ],
    [
      Offset(-1.6, -1),
      Offset(0, -.3),
      Offset(1.3, -1),
      Offset(-1.1, 1),
      Offset(0, .6),
      Offset(1.5, 1)
    ],
  ];
  final unit = math.min(size.width / 24, size.height / 17);
  final ink = Paint()
    ..color = const Color(0xffffcf77).withValues(alpha: .49 * opacity)
    ..strokeWidth = .9;
  final dot = Paint()
    ..color = const Color(0xffffe6ae).withValues(alpha: .88 * opacity);
  for (int i = 0; i < stage; i++) {
    final cell = order[i];
    c.save();
    c.translate(
        (cell % 4 + .5) * size.width / 4, (cell ~/ 4 + .5) * size.height / 4);
    c.rotate(.5 * math.sin(i * 2.7));
    Offset? prev;
    for (final p in shapes[i % 4]) {
      final point = p * unit;
      if (prev != null) c.drawLine(prev, point, ink);
      c.drawCircle(point, 1.6, dot);
      prev = point;
    }
    c.restore();
  }
}

/// Keep the vines above the first row of day markers.
void paintVines(Canvas c, Size size, int stage, int season, double opacity) {
  if (stage == 0) return;
  final petal = [
    const Color(0xfffff6de),
    const Color(0xffffa7bd),
    const Color(0xffb9cfff),
    const Color(0xffffbd54)
  ][season];
  final stem = Paint()
    ..color = const Color(0xff87b85e).withValues(alpha: opacity)
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2;
  final leaf = Paint()
    ..color = const Color(0xffc5e782).withValues(alpha: .86 * opacity);
  final bloom = Paint()..color = petal.withValues(alpha: .96 * opacity);
  final center = Paint()
    ..color = const Color(0xffb15b24).withValues(alpha: opacity);
  final step = math.min(33.0, size.width / 16);
  for (int side = 0; side < 2; side++) {
    c.save();
    if (side == 1) {
      c.translate(size.width, 0);
      c.scale(-1, 1);
    }
    final path = Path()..moveTo(0, 22);
    for (int i = side; i < stage; i += 2) {
      final x = (i ~/ 2 + .5) * step, y = 34 + math.sin(i * 1.8) * 7;
      path.quadraticBezierTo(x - step * .5, y + 9, x, y);
    }
    c.drawPath(path, stem);
    for (int i = side; i < stage; i += 2) {
      final x = (i ~/ 2 + .5) * step, y = 34 + math.sin(i * 1.8) * 7;
      c.save();
      c.translate(x, y);
      c.rotate(.8 * math.cos(i));
      c.scale(.82 + .19 * math.sin(i * 2.2), .83 + .17 * math.cos(i * 2.6));
      c.drawOval(
          Rect.fromCenter(center: const Offset(7, 4), width: 14, height: 6),
          leaf);
      final count = 4 + (i * 7 + season) % 3;
      bloom.color =
          Color.lerp(petal, const Color(0xfffff7db), .2 + .2 * math.sin(i))!
              .withValues(alpha: .96 * opacity);
      for (int j = 0; j < count; j++) {
        c.drawCircle(
            Offset.fromDirection(j * math.pi * 2 / count, 4), 3.5, bloom);
      }
      c.drawCircle(Offset.zero, 2.5, center);
      c.restore();
    }
    c.restore();
  }
}
