import 'dart:math' as math;
import 'package:flutter/material.dart';

/// The two ink plates share the same 3:2 crop. Coordinates follow the
/// open channel between the left spit and the pine on the right bank.
Offset inkBoatPosition(Size size, double phase) {
  final t = phase.clamp(0.0, 1.0);
  final w = math.max(size.width, size.height * 1.5);
  final h = w / 1.5;
  return Offset((size.width - w) / 2 + w * (.38 + .26 * t),
      (size.height - h) / 2 + h * (.754 - .095 * t - .082 * t * t));
}

/// The foreground sail is already painted into the illustration. A second,
/// smaller boat recedes into the mist, independent of the diary history.
void paintInkBoat(Canvas canvas, Size size, double time,
    {required bool immersive}) {
  final phase = time % (immersive ? 25 : 42) / 19;
  if (phase >= 1 || phase <= 0 || size.isEmpty) return;
  final p = inkBoatPosition(size, phase);
  final scale = size.width / 1024 * (1 - .56 * phase);
  final alpha = math.min(1.0, math.min(phase * 7, (1 - phase) * 4));
  final ink = Paint()
    ..color = const Color(0xff493734).withValues(alpha: alpha * .83);
  canvas.save();
  canvas.translate(p.dx, p.dy);
  canvas.scale(scale);
  canvas.translate(0, math.sin(time * 1.7) * 1.1);
  canvas.drawPath(
      Path()
        ..moveTo(-17, -4)
        ..quadraticBezierTo(0, 0, 16, -5)
        ..lineTo(10, 1)
        ..lineTo(-10, 1)
        ..close(),
      ink);
  canvas.drawLine(
      const Offset(-3, -3), const Offset(-3, -30), ink..strokeWidth = 1.4);
  canvas.drawPath(
      Path()
        ..moveTo(-2, -5)
        ..lineTo(-2, -29)
        ..quadraticBezierTo(11, -21, 10, -8)
        ..close(),
      ink..color = const Color(0xff9b4633).withValues(alpha: alpha * .85));
  for (int i = 0; i < 4; i++) {
    final x = math.sin(time * 2 + i) * 2;
    canvas.drawLine(
        Offset(x - 14 + i * 3, 4 + i * 3),
        Offset(x + 10 - i, 4 + i * 3),
        ink
          ..color = const Color(0xff713e30)
              .withValues(alpha: alpha * (.35 - i * .07)));
  }
  canvas.restore();
}

class InkSignature extends StatelessWidget {
  const InkSignature(this.days, {super.key});
  final int days;
  @override
  Widget build(BuildContext context) {
    final seals = (days ~/ 365).clamp(0, 10);
    return Tooltip(
        message: '累计记录 $days 天，每满 365 天添一枚印记，最多十枚',
        child: DecoratedBox(
            decoration: BoxDecoration(
                color: const Color(0xe8fff4da),
                borderRadius: BorderRadius.circular(2)),
            child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('积墨 $days 日',
                          style: const TextStyle(
                              fontSize: 12,
                              height: 1.3,
                              color: Color(0xff51392d),
                              fontFamily: 'SimSun',
                              fontFamilyFallback: ['ShinenUICJK', 'Roboto'])),
                      if (seals > 0) ...[
                        const SizedBox(height: 3),
                        Row(mainAxisSize: MainAxisSize.min, children: [
                          for (int i = 0; i < seals; i++)
                            Container(
                                key: ValueKey('ink-seal-$i'),
                                margin: const EdgeInsets.only(right: 2),
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                    color: i.isEven
                                        ? const Color(0xff9e3426)
                                        : null,
                                    border: Border.all(
                                        color: const Color(0xff9e3426)),
                                    borderRadius: BorderRadius.circular(1)))
                        ])
                      ]
                    ]))));
  }
}
