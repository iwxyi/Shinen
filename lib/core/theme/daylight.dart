import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'theme_engine.dart';

/// Local civil time only. Fixed dawn and dusk avoid requesting location.
class Daylight {
  Daylight(this.hour);
  factory Daylight.at(DateTime now, SceneLight light) =>
      Daylight(switch (light) {
        SceneLight.day => 12.0,
        SceneLight.dusk => 17.5,
        SceneLight.night => 23.0,
        SceneLight.clock => now.hour + now.minute / 60 + now.second / 3600
      });
  final double hour;
  bool get night => hour < 6 || hour >= 18;
  double get phase => ((hour - 6 + 24) % 12) / 12;
  double get altitude => math.sin(math.pi * phase);
  double get daylight =>
      ((math.sin((hour - 6) * math.pi / 12) * 3 + 1) / 2).clamp(0, 1);
  Offset body(Size s) {
    // Keep the moving disc clear of the date, including its leading mark.
    final right = math.min(s.width * .79, math.max(0.0, s.width - 84));
    final left =
        math.max(0.0, math.min(right - 24, math.max(216.0, s.width * .33)));
    return Offset(left + (right - left) * phase, 64 - altitude * 38);
  }

  void draw(Canvas c, Size s, Color ink, bool dark, {int years = 0}) {
    final w = s.width, h = s.height;
    final center = body(s);
    final glow = 1 - (daylight * 2 - 1).abs();
    final day =
        Color.lerp(const Color(0xffffb067), const Color(0xff8fcbef), altitude)!;
    final sky = Color.lerp(Color.lerp(const Color(0xff394583), day, daylight),
        hour < 12 ? const Color(0xffffba82) : const Color(0xffec836b), glow)!;
    final bounds = Offset.zero & s;
    c.drawRect(
        bounds,
        Paint()
          ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                sky.withValues(alpha: dark ? .29 : .34),
                sky.withValues(alpha: .10),
                sky.withValues(alpha: 0)
              ],
              stops: const [
                0,
                .46,
                1
              ]).createShader(bounds));
    final orb = night
        ? const Color(0xfff9f2c9)
        : Color.lerp(
            const Color(0xffff8742), const Color(0xffffce54), altitude)!;
    final halo = Rect.fromCircle(center: center, radius: 82);
    c.drawCircle(
        center,
        82,
        Paint()
          ..shader = RadialGradient(colors: [
            orb.withValues(alpha: night ? .22 : .46),
            orb.withValues(alpha: 0)
          ]).createShader(halo));
    final disk = Paint()
      ..color = orb.withValues(alpha: (altitude * 9).clamp(0, 1) * .86);
    if (night) {
      for (int i = 0; i < 24; i++) {
        c.drawCircle(
            Offset((.32 + i * .618 % .62) * w, 6 + i * 17 % 47),
            i % 4 == 0 ? 1.3 : .75,
            Paint()
              ..color = (dark ? Colors.white : ink)
                  .withValues(alpha: .42 * (1 - daylight)));
      }
      final moon = Path.combine(
          PathOperation.difference,
          Path()..addOval(Rect.fromCircle(center: center, radius: 15)),
          Path()
            ..addOval(Rect.fromCircle(
                center: center + const Offset(6, -5), radius: 13)));
      c.drawPath(moon, disk);
    } else {
      c.drawCircle(center, 16, disk);
    }
    for (int i = 0; i < 3 + math.min(3, years); i++) {
      final y = 58.0 + i * 15;
      final ridge = Path()..moveTo(0, y);
      for (int j = 1; j <= 88; j++) {
        final f = j / 88;
        final wave = math.sin(12 * f + 2 * i) +
            .48 * math.sin(23 * f + i) +
            .12 * math.sin(61 * f + i);
        ridge.lineTo(f * w, y - wave * (8 + i * 2));
      }
      ridge
        ..lineTo(w, h)
        ..lineTo(0, h)
        ..close();
      final tone = Color.lerp(ink, sky, .36)!;
      c.drawPath(
          ridge,
          Paint()
            ..shader = LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  tone.withValues(alpha: .15 + i * .055),
                  tone.withValues(alpha: 0)
                ]).createShader(Rect.fromLTRB(0, y - 18, w, h)));
    }
  }
}
