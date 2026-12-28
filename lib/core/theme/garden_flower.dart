part of 'memory_atlas.dart';

/// Seeded by calendar date, never by list position or paint time.
class _GardenFlower {
  _GardenFlower(String day, int season, Color tint) {
    final seed = int.parse(day.replaceAll('-', ''));
    final rng = math.Random(seed * 31);
    final d = seed % 100;
    type = (d + seed ~/ 100 + d ~/ 5) % 4;
    final palette = _palettes[season];
    final color = palette[(d * 3 + seed ~/ 100 + d ~/ 4) % palette.length];
    petal = Color.lerp(Color(color), tint, .035 + rng.nextDouble() * .045)!;
    turn = rng.nextDouble() * math.pi;
    bend = rng.nextDouble() * 14 - 7;
    openness = .78 + .22 * rng.nextDouble();
    radius = 10.5 + 3.4 * rng.nextDouble();
    length = .125 + rng.nextDouble() * .05;
    petals = const [5, 10, 6, 8][type] + (type.isOdd ? rng.nextInt(3) : 0);
  }
  static const _palettes = [
    [0xfffafaff, 0xffb7dbff, 0xffffdbef, 0xffdcd2ff, 0xfffff2bc],
    [0xffffa4bb, 0xffffdac7, 0xfffef8f2, 0xffe7adf6, 0xfffa89ac],
    [0xffffde68, 0xffffac69, 0xfffff8dd, 0xffff8991, 0xffbfcbff],
    [0xffff9748, 0xffffdc78, 0xfffac3a3, 0xfff67968, 0xffffedc3],
  ];
  late final int type, petals;
  late final double bend, turn, openness, radius, length;
  late final Color petal;

  void paint(Canvas c, Size size, Offset p, double t) {
    if (t <= 0) return;
    final r = math.min(radius, size.width / 22) * t;
    final height = size.height * length;
    final leaf = Paint()..color = const Color(0xff96bf66);
    c.save();
    c.translate(p.dx, p.dy);
    final stem = Path()
      ..moveTo(bend, height)
      ..quadraticBezierTo(-bend * .48, height * .48, 0, 0);
    c.drawPath(
        stem,
        Paint()
          ..color = const Color(0xff416334).withValues(alpha: t)
          ..strokeWidth = 2
          ..style = PaintingStyle.stroke);
    for (int i = 0; i < 2; i++) {
      final side = (bend > 0 ? 1 : -1) * (i == 0 ? 1 : -1);
      final v = .48 + i * .23;
      c.save();
      c.translate(bend * (v * v - .96 * v * (1 - v)), height * v);
      c.rotate(side * (.82 + .22 * math.sin(turn + i)));
      c.scale(t * (i == 0 ? 1 : .72));
      leaf.color = i == 0 ? const Color(0xffc2d887) : const Color(0xff78a85b);
      c.drawPath(
          Path()
            ..quadraticBezierTo(-6, -6, 0, -13)
            ..quadraticBezierTo(5, -6, 0, 0),
          leaf);
      c.restore();
    }
    c.drawCircle(
        Offset.zero,
        r * 1.65,
        Paint()
          ..shader = const RadialGradient(colors: [
            Color(0xcc192d18),
            Color(0x88192d18),
            Colors.transparent
          ], stops: [
            0,
            .55,
            1
          ]).createShader(
              Rect.fromCircle(center: Offset.zero, radius: r * 1.65)));
    c.rotate(bend * .04);
    c.scale(r, r * openness);
    c.rotate(turn);
    final width = const [.47, .16, .36, .27][type];
    final blade = Path()
      ..moveTo(0, 0)
      ..cubicTo(-width * .64, -.2, -width * 1.45, -.95, -width * .33, -1)
      ..quadraticBezierTo(0, type == 0 ? -.78 : -1.07, width * .33, -1)
      ..cubicTo(width * 1.27, -.96, width * .85, -.28, 0, 0);
    final tip = Color.lerp(petal, Colors.white, .37)!;
    final base = Color.lerp(petal, const Color(0xffd56a49), .52)!;
    final paint = Paint()
      ..shader = LinearGradient(
              begin: Alignment.bottomCenter,
              end: Alignment.topCenter,
              colors: [base, petal, tip],
              stops: const [0, .6, 1])
          .createShader(const Rect.fromLTWH(-.5, -1, 1, 1));
    for (int i = 0; i < petals; i++) {
      c.rotate(math.pi * 2 / petals);
      c.save();
      c.scale(1, .94 + .065 * math.sin(i * 4 + turn));
      c.drawPath(blade, paint);
      c.restore();
    }
    if (type == 3) {
      c.rotate(math.pi / petals);
      c.save();
      c.scale(.67);
      for (int i = 0; i < petals; i++) {
        c.rotate(math.pi * 2 / petals);
        c.drawPath(blade, paint);
      }
      c.restore();
    }
    final core = type == 1 ? .32 : .23;
    c.drawCircle(
        Offset.zero,
        core,
        Paint()
          ..color =
              type == 2 ? const Color(0xff834124) : const Color(0xffdf8b28));
    final pollen = Paint()..color = const Color(0xffffe588);
    for (int i = 0; i < 6; i++) {
      c.drawCircle(
          Offset.fromDirection(i * math.pi / 3, core * .67), .05, pollen);
    }
    c.restore();
  }
}
