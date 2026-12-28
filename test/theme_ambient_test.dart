import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace_stone/app/theme_controller.dart';
import 'package:trace_stone/core/theme/ambient.dart';
import 'package:trace_stone/core/theme/daylight.dart';
import 'package:trace_stone/core/theme/theme_engine.dart';
import 'package:trace_stone/core/theme/theme_guide.dart';

void main() {
  test('sun rises, crosses the sky and gives way to the moon at local dusk',
      () {
    const size = Size(390, 208);
    Daylight at(int h) =>
        Daylight.at(DateTime(2026, 1, 1, h), SceneLight.clock);
    expect(at(5).night, isTrue);
    expect(at(6).night, isFalse);
    expect(at(12).body(size).dy, lessThan(at(7).body(size).dy));
    expect(at(12).body(size).dy, lessThan(at(17).body(size).dy));
    expect(at(17).body(size).dx, greaterThan(at(7).body(size).dx));
    expect(at(18).night, isTrue);
    expect(at(12).daylight, 1);
    expect(at(0).daylight, 0);
    expect(
        Daylight.at(DateTime(2026, 1, 1, 12), SceneLight.night).night, isTrue);
  });
  test('all families and classic scenes explain their behavior', () {
    final guides = ThemeRegistry.all.map((m) => m.discovery).toSet();
    expect(guides.length, 32);
    expect(ThemeRegistry.galaxy.discovery, contains('一颗星'));
  });
  test('ambient preference survives startup', () async {
    SharedPreferences.setMockInitialValues({});
    final a = ThemeController();
    await a.setAmbient(false);
    final b = ThemeController();
    await b.initialize();
    expect(b.ambient, isFalse);
  });
  testWidgets(
      'clock respects visibility, system, static theme, user and background',
      (t) async {
    double elapsed = 0;
    int builds = 0;
    Future<void> show(
        {bool system = false,
        bool enabled = true,
        bool visible = true,
        bool still = false}) async {
      await t.pumpWidget(MaterialApp(
          theme: ThemeData(extensions: [
            ThemeLayout(motion: still ? MotionStyle.still : MotionStyle.normal)
          ]),
          home: MediaQuery(
              data: MediaQueryData(disableAnimations: system),
              child: AmbientScope(
                  enabled: enabled,
                  child: TickerMode(
                      enabled: visible,
                      child: Builder(builder: (_) {
                        builds++;
                        return AmbientPaint((c, s, time) {
                          elapsed = time;
                        });
                      }))))));
      await t.pumpAndSettle();
    }

    Future<void> frozen() async {
      final before = elapsed;
      await t.pump(const Duration(seconds: 1));
      expect(elapsed, before);
    }

    await show();
    final count = builds;
    await t.pump(const Duration(seconds: 1));
    expect(elapsed, greaterThan(0));
    expect(builds, count);
    await show(system: true);
    await frozen();
    await show(enabled: false);
    await frozen();
    await show(visible: false);
    await frozen();
    await show(still: true);
    await frozen();
    await show();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await frozen();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final before = elapsed;
    await t.pump(const Duration(milliseconds: 200));
    expect(elapsed, greaterThan(before));
    await t.pumpWidget(const SizedBox());
  });
  testWidgets(
      'liquid glass keeps moving across the viewport after entrance and freezes on request',
      (t) async {
    final key = GlobalKey();
    Future<void> show(bool enabled) async {
      await t.pumpWidget(MaterialApp(
          home: Center(
              child: SizedBox(
                  width: 320,
                  height: 560,
                  child: AmbientScope(
                      enabled: enabled,
                      child: RepaintBoundary(
                          key: key,
                          child: const LiquidSky(
                              dark: false, tint: Colors.blue)))))));
      await t.pumpAndSettle();
    }

    Future<List<int>> frame() async {
      final box =
          key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      return (await t.runAsync(() async {
        final img = await box.toImage();
        final bytes = await img.toByteData();
        img.dispose();
        return bytes!.buffer.asUint8List();
      }))!;
    }

    await show(true);
    await t.pump(const Duration(seconds: 2));
    final a = await frame();
    await t.pump(const Duration(seconds: 3));
    final b = await frame();
    for (final start in [0, 180, 360]) {
      var changed = 0;
      for (int i = start * 320 * 4; i < (start + 180) * 320 * 4; i += 4) {
        if ((a[i] - b[i]).abs() +
                (a[i + 1] - b[i + 1]).abs() +
                (a[i + 2] - b[i + 2]).abs() >
            20) changed++;
      }
      expect(changed, greaterThan(2000), reason: 'motion in band $start');
    }
    await show(false);
    final still = await frame();
    await t.pump(const Duration(seconds: 3));
    expect(await frame(), orderedEquals(still));
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('sky and foliage move without blocking taps or shifting layout',
      (t) async {
    for (final kind in [
      HistoryLayout.galaxy,
      HistoryLayout.garden,
      HistoryLayout.rings
    ]) {
      final key = GlobalKey();
      int taps = 0;
      await t.pumpWidget(MaterialApp(
          home: Center(
              child: SizedBox(
                  width: 340,
                  height: 214,
                  child: Stack(fit: StackFit.expand, children: [
                    GestureDetector(
                        behavior: HitTestBehavior.opaque, onTap: () => taps++),
                    RepaintBoundary(key: key, child: AtlasAir(kind))
                  ])))));
      Future<List<int>> pixels() async {
        final box =
            key.currentContext!.findRenderObject() as RenderRepaintBoundary;
        return (await t.runAsync(() async {
          final img = await box.toImage();
          final bytes = await img.toByteData();
          img.dispose();
          return bytes!.buffer.asUint8List();
        }))!;
      }

      final first = await pixels();
      await t.pump(const Duration(seconds: 3));
      final next = await pixels();
      expect(
          List.generate(first.length ~/ 4, (i) => i * 4 + 3)
              .where((i) => first[i] != next[i])
              .length,
          greaterThan(100),
          reason: kind.name);
      await t.tapAt(t.getCenter(find.byKey(key)));
      expect(taps, 1);
    }
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('header accents keep the toolbar still and interactive',
      (t) async {
    for (final kind in [
      TodayLayout.soft,
      TodayLayout.book,
      TodayLayout.month,
      TodayLayout.dashboard,
      TodayLayout.newspaper,
      TodayLayout.metrics
    ]) {
      int builds = 0, taps = 0;
      final key = GlobalKey();
      await t.pumpWidget(MaterialApp(
          home: Center(
              child: PageAccent(kind, child: Builder(builder: (_) {
        builds++;
        return GestureDetector(
            key: key,
            behavior: HitTestBehavior.opaque,
            onTap: () => taps++,
            child: const SizedBox(width: 280, height: 60));
      })))));
      final bounds = t.getRect(find.byKey(key));
      final initial = builds;
      await t.pump(const Duration(seconds: 3));
      expect(builds, initial, reason: kind.name);
      expect(t.getRect(find.byKey(key)), bounds);
      await t.tapAt(bounds.topRight + const Offset(-74, 18));
      expect(taps, 1);
    }
    await t.pumpWidget(const SizedBox());
  });
}
