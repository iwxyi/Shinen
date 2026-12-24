part of 'today_template.dart';

/// Normalized drawing space shared with the scene's accessible buttons.
class _Illustration extends CustomPainter {
  const _Illustration(this.kind, this.ink, this.dark, this.active, this.time);
  final double time;
  final TodayLayout kind;
  final Color ink;
  final bool dark, active;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final scale = math.min(size.width / 360, size.height / 248);
    if (kind == TodayLayout.neon || kind == TodayLayout.issue) {
      canvas.scale(size.width / 360, size.height / 248);
    } else {
      canvas.translate(
          (size.width - scale * 360) / 2, (size.height - scale * 248) / 2);
      canvas.scale(scale);
    }
    const cream = Color(0xfffff2cf),
        red = Color(0xffd16b4b),
        gold = Color(0xffffc05a),
        leaf = Color(0xff518271),
        brown = Color(0xff613d36),
        night = Color(0xff222944),
        white = Color(0xfffffcf3);
    final accent = Color.lerp(ink, gold, .35)!;
    Paint paint(Color c) => Paint()
      ..color = c
      ..isAntiAlias = true;
    void rect(double x, double y, double w, double h, Color c,
            [double r = 0]) =>
        canvas.drawRRect(
            RRect.fromRectAndRadius(
                Rect.fromLTWH(x, y, w, h), Radius.circular(r)),
            paint(c));
    void oval(double x, double y, double rx, double ry, Color c) =>
        canvas.drawOval(
            Rect.fromCenter(
                center: Offset(x, y), width: rx * 2, height: ry * 2),
            paint(c));
    void line(double x, double y, double a, double b, Color c,
            [double w = 3]) =>
        canvas.drawLine(
            Offset(x, y),
            Offset(a, b),
            paint(c)
              ..strokeWidth = w
              ..strokeCap = StrokeCap.round);
    void poly(List<double> xy, Color c) => canvas.drawPath(
        Path()
          ..addPolygon(
              [for (int i = 0; i < xy.length; i += 2) Offset(xy[i], xy[i + 1])],
              true),
        paint(c));
    void cloud(double x, double y) {
      oval(x, y, 31, 9, white);
      oval(x - 10, y - 6, 13, 12, white);
      oval(x + 7, y - 9, 14, 16, white);
    }

    switch (kind) {
      case TodayLayout.loft:
        void block(double x, double y, double a, double b, double h, Color top,
            Color side, Color front) {
          poly([
            x,
            y,
            x + a,
            y + a / 2,
            x + a - b,
            y + (a + b) / 2,
            x - b,
            y + b / 2
          ], top);
          poly([
            x - b,
            y + b / 2,
            x + a - b,
            y + (a + b) / 2,
            x + a - b,
            y + (a + b) / 2 + h,
            x - b,
            y + b / 2 + h
          ], front);
          poly([
            x + a,
            y + a / 2,
            x + a - b,
            y + (a + b) / 2,
            x + a - b,
            y + (a + b) / 2 + h,
            x + a,
            y + a / 2 + h
          ], side);
        }
        oval(180, 178, 163, 54, Colors.black12);
        block(171, 51, 168, 151, 16, cream, accent, brown);
        block(171, -1, 168, 6, 55, white, red, Color.lerp(accent, cream, .5)!);
        block(171, -1, 6, 151, 55, white, Color.lerp(ink, cream, .72)!, brown);
        for (int i = 0; i < 8; i++)
          line(37 + i * 17, 135 - i * 8.5, 199 + i * 17, 216 - i * 8.5,
              brown.withValues(alpha: .14), 1);
        poly([70, 60, 136, 27, 136, 62, 70, 95], white);
        poly([75, 62, 131, 34, 131, 60, 75, 88],
            dark ? night : const Color(0xff82c6da));
        line(102, 49, 102, 74, white);
        line(75, 75, 131, 47, white);
        block(123, 69, 58, 44, 27, gold, red, brown);
        block(130, 65, 25, 19, 4, white, cream, cream);
        oval(102, 65, 26 + 3 * math.sin(time * 1.6), 22,
            gold.withValues(alpha: .26 + .1 * math.sin(time * 1.6)));
        line(102, 87, 102, 57, brown);
        oval(102, 59, 12, 8, red);
        block(155, 110, 23, 22, 16, leaf, night, ink);
        block(225, 49, 76, 26, 61, brown, night, red);
        for (int row = 0; row < 2; row++) {
          for (int i = 0; i < 9; i++) {
            block(
                210 + i * 8,
                61 + i * 4 + row * 27,
                6,
                9,
                17.0 + i % 3 * 2,
                [cream, leaf, gold][i % 3],
                brown,
                [gold, leaf, white, night][i % 4]);
          }
        }
        block(105, 127, 66, 33, 22, red, brown, accent);
        block(105, 107, 9, 33, 20, gold, red, brown);
        block(161, 147, 10, 33, 20, gold, red, brown);
        block(209, 143, 27, 27, 12, cream, red, brown);
        oval(209, 151, 5, 5, leaf);
        for (final p in [const Offset(302, 156), const Offset(59, 133)]) {
          oval(p.dx, p.dy, 13, 10, red);
          for (int i = -1; i <= 1; i++) {
            line(p.dx, p.dy - 6, p.dx + i * 9, p.dy - 26, leaf);
            oval(p.dx + i * 9, p.dy - 26, 6, 12, leaf);
          }
        }
      case TodayLayout.mini:
        oval(180, 200, 166, 23, ink.withValues(alpha: .10));
        rect(22, 195, 316, 7, accent, 3);
        for (int i = -2; i <= 2; i++) {
          final x = 180.0 + 22 * i + 5 * math.sin(time * 1.6 + i * .5),
              y = 43.0 + 13 * i.abs();
          line(180, 143, x, y, leaf, 3);
          oval(x, y, 12, 20, i.isEven ? leaf : accent);
        }
        poly([143, 126, 216, 126, 206, 195, 155, 195], red);
        rect(139, 119, 81, 14, gold, 5);
        oval(179, 155, 9, 9, cream);
        rect(42, 115, 69, 80, ink.withValues(alpha: .25), 17);
        rect(48, 105, 56, 13, brown, 5);
        rect(53, 126, 44, 56, cream, 6);
        for (int i = 0; i < 4; i++)
          line(60, 139 + 8.0 * i, 88, 139 + 8.0 * i, accent, 2);
        line(46, 139, 46, 164, white, 4);
        rect(247, 92, 89, 105, brown, 3);
        rect(252, 97, 79, 95, white);
        rect(258, 104, 67, 66, active ? leaf : accent);
        oval(304, 120, 9, 9, gold);
        poly([258, 170, 282, 134, 306, 170], cream);
        poly([284, 170, 310, 142, 325, 170], ink);
      case TodayLayout.sketch:
        oval(180, 120, 150, 102, ink.withValues(alpha: .12));
        cloud(83 + 8 * math.sin(time * .65), 80);
        cloud(272 - 6 * math.sin(time * .57), 55);
        oval(182, 217, 118, 15, accent.withValues(alpha: .35));
        for (final x in [149.0, 208.0]) {
          oval(x, 77, 19, 54, brown);
          oval(x, 77, 16, 51, white);
          oval(x, 70, 8, 32, const Color(0xfff6b3ad));
        }
        oval(178, 173, 56, 52, brown);
        oval(178, 173, 53, 49, white);
        oval(178, 122, 79, 58, brown);
        oval(178, 122, 76, 55, white);
        for (final x in [149.0, 207.0]) {
          if (active || time % 5.3 > 5.12) {
            line(x - 4, 121, x + 4, 121, brown);
          } else {
            oval(x, 120, 4, 6, brown);
          }
          oval(x + (x < 178 ? -16 : 16), 134, 9, 5, const Color(0xfff6b3ad));
        }
        line(173, 134, 178, 138, brown);
        line(178, 138, 183, 134, brown);
        poly([108, 159, 178, 179, 248, 159, 248, 211, 178, 229, 108, 211], ink);
        line(178, 180, 178, 228, gold, 3);
        for (final x in [110.0, 246.0]) {
          oval(x, 186, 15, 15, brown);
          oval(x, 186, 12, 12, white);
        }
        for (final x in [66.0, 292.0]) {
          line(x, 140, x, 166, red);
          line(x - 10, 153, x + 10, 153, red);
        }
      case TodayLayout.quest:
        rect(0, 0, 360, 248, night);
        for (int i = 0; i < 41; i++)
          rect(
              (i * 73 % 358).toDouble(),
              (i * i * 11 % 128).toDouble(),
              3,
              3,
              cream.withValues(
                  alpha: .68 + .31 * math.sin(time * 1.4 + i * 7)));
        rect(268, 24, 46, 46, gold);
        rect(259, 15, 42, 40, night);
        for (int i = 0; i < 36; i++) {
          final h = (55 + 40 * math.sin(i * .31)).roundToDouble();
          rect(i * 10, 207 - h, 10, h, accent);
        }
        rect(0, 200, 360, 48, leaf);
        for (int i = 0; i < 18; i++)
          rect(i * 20, 202 + 8.0 * (i % 2), 12, 5, cream);
        const hero = [
          '   rrr   ',
          '  rrrrr  ',
          ' rrrrrrrr',
          '  bwwbw  ',
          '  bwwww  ',
          '  gggg   ',
          ' ggyygg  ',
          ' ggyygg  ',
          '  bbbb   ',
          '  b  b   '
        ];
        for (final (j, row) in hero.indexed)
          for (int i = 0; i < row.length; i++) {
            final color =
                {'b': night, 'w': cream, 'g': ink, 'y': gold, 'r': red}[row[i]];
            if (color != null) rect(132 + i * 10, 100 + j * 10, 10, 10, color);
          }
        line(239, 107, 239, 198, cream, 5);
        poly([242, 107, 288, 123 + 6 * math.sin(time * 2.6), 242, 140],
            active ? gold : red);
      case TodayLayout.issue:
        rect(0, 0, 360, 248, Color.lerp(ink, cream, .65)!);
        oval(252, 85 + 5 * math.sin(time * .7), 50, 50, cream);
        poly([0, 184, 145, 54, 305, 222, 360, 155, 360, 248, 0, 248], ink);
        poly([0, 248, 0, 180, 107, 136, 223, 225, 360, 108, 360, 248], leaf);
        poly([
          94,
          248,
          211,
          202,
          183,
          187,
          244,
          155,
          198,
          187,
          241,
          205,
          168,
          248
        ], gold);
        for (int i = 0; i < 7; i++)
          line(16, 209 + 5.0 * i, 74 - i * 6, 209 + 5.0 * i, white, 2);
      case TodayLayout.neon:
        for (int i = 0; i < 60; i++) {
          final h = 14 +
              85 *
                  (math.cos(i * (active ? .32 : .17)) *
                          math.sin(i * .37 + time * 1.2))
                      .abs();
          rect(6.0 * i, 124 - h, 3, h * 2,
              Color.lerp(Colors.cyanAccent, Colors.pinkAccent, i / 60)!, 1);
        }
      default:
        break;
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_Illustration old) =>
      kind != old.kind ||
      ink != old.ink ||
      dark != old.dark ||
      time != old.time ||
      active != old.active;
}
