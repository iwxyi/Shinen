import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:crypto/crypto.dart';

enum Finish {
  original,
  press,
  linen,
  orbit,
  pixel,
  bloom,
  walnut,
  wash,
  crystal
}

enum GestureMode { natural, buttons }

enum Entrance { automatic, unfold, rise, dissolve }

enum SceneLight { clock, day, dusk, night }

enum ChartMode { picture, list }

@immutable
class ThemeStyle {
  const ThemeStyle(
      {this.finish = Finish.original,
      this.speed = 100,
      this.spacing = 100,
      this.radius,
      this.light = SceneLight.clock,
      this.gesture = GestureMode.natural,
      this.entrance = Entrance.automatic,
      this.chart = ChartMode.picture,
      this.sound = false,
      this.assets = const {}});
  final Finish finish;
  final int speed, spacing;
  final int? radius;
  final SceneLight light;
  final GestureMode gesture;
  final Entrance entrance;
  final ChartMode chart;
  final bool sound;
  final Map<String, Uint8List> assets;

  static final _faces = Expando<String>();
  String? get family {
    final bytes = assets['title.ttf'] ?? assets['title.otf'];
    return bytes == null
        ? null
        : (_faces[bytes] ??= 'Shinen${sha256.convert(bytes)}');
  }

  Duration duration(BuildContext c, int ms, {bool still = false}) =>
      still || MediaQuery.disableAnimationsOf(c)
          ? Duration.zero
          : Duration(milliseconds: (ms * 100 / speed).round());
  bool get swipe => gesture == GestureMode.natural;
  double get corner =>
      radius?.toDouble() ??
      switch (finish) {
        Finish.pixel || Finish.press => 0,
        Finish.wash => 3,
        Finish.crystal => 30,
        Finish.orbit => 24,
        Finish.bloom => 20,
        _ => 10
      };
  ThemeData apply(ThemeData base, bool dark, {bool custom = false}) {
    if (finish == Finish.original &&
        radius == null &&
        spacing == 100 &&
        family == null) return base;
    final colors = custom
        ? null
        : switch (finish) {
            Finish.press => (0xff87281e, 0xfff8f5ea, 0xff211e1a),
            Finish.linen => (0xff69412c, 0xfff6e9cf, 0xff27201b),
            Finish.walnut => (0xff75431c, 0xfff7ecd9, 0xff211911),
            Finish.bloom => (0xff365e39, 0xfff1f5df, 0xff16281e),
            Finish.orbit => (0xff544ebb, 0xffe9edff, 0xff0d1331),
            Finish.wash => (0xff953727, 0xfff6f4eb, 0xff192424),
            Finish.crystal => (0xff3155a2, 0xffe2f0ff, 0xff111d36),
            Finish.pixel => (0xff123783, 0xffe3e3df, 0xff192332),
            _ => null
          };
    final surface = colors == null
        ? base.colorScheme.surface
        : Color(dark ? colors.$3 : colors.$2);
    final scheme = colors == null
        ? base.colorScheme
        : ColorScheme.fromSeed(
                seedColor: Color(colors.$1), brightness: base.brightness)
            .copyWith(surface: surface);
    final shape =
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(corner));
    final face = family ??
        switch (finish) {
          Finish.press ||
          Finish.linen ||
          Finish.wash ||
          Finish.walnut =>
            'SimSun',
          Finish.pixel || Finish.orbit => 'Consolas',
          _ => null
        };
    TextStyle? heading(TextStyle? source) => source?.copyWith(
        fontFamily: face,
        fontFamilyFallback: const ['ShinenUICJK', 'Roboto'],
        letterSpacing: finish == Finish.wash ? 4 : null);
    final text = base.textTheme;
    final action = ButtonStyle(
        shape: WidgetStatePropertyAll(shape),
        padding: WidgetStatePropertyAll(EdgeInsets.symmetric(
            horizontal: 14 * spacing / 100, vertical: 10 * spacing / 100)),
        backgroundColor: WidgetStatePropertyAll(scheme.primary),
        foregroundColor: WidgetStatePropertyAll(scheme.onPrimary));
    return base.copyWith(
        colorScheme: scheme,
        scaffoldBackgroundColor:
            custom ? base.scaffoldBackgroundColor : surface,
        textTheme: text.copyWith(
            titleLarge: heading(text.titleLarge),
            headlineSmall: heading(text.headlineSmall),
            headlineMedium: heading(text.headlineMedium),
            displaySmall: heading(text.displaySmall)),
        appBarTheme: base.appBarTheme.copyWith(
            backgroundColor: surface, foregroundColor: scheme.onSurface),
        cardTheme: base.cardTheme
            .copyWith(shape: shape, margin: EdgeInsets.all(5 * spacing / 100)),
        dialogTheme: base.dialogTheme.copyWith(shape: shape),
        chipTheme: base.chipTheme.copyWith(shape: shape),
        popupMenuTheme: base.popupMenuTheme.copyWith(shape: shape),
        bottomSheetTheme: base.bottomSheetTheme.copyWith(
            shape: RoundedRectangleBorder(
                borderRadius:
                    BorderRadius.vertical(top: Radius.circular(corner)))),
        snackBarTheme: base.snackBarTheme
            .copyWith(shape: shape, behavior: SnackBarBehavior.floating),
        outlinedButtonTheme: OutlinedButtonThemeData(
            style: ButtonStyle(shape: WidgetStatePropertyAll(shape))),
        iconButtonTheme: IconButtonThemeData(
            style: ButtonStyle(shape: WidgetStatePropertyAll(shape))),
        inputDecorationTheme: base.inputDecorationTheme.copyWith(
            border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(corner))),
        filledButtonTheme: FilledButtonThemeData(style: action),
        floatingActionButtonTheme: base.floatingActionButtonTheme.copyWith(
            shape: shape,
            backgroundColor: scheme.primary,
            foregroundColor: scheme.onPrimary));
  }

  Widget icon(BuildContext context, int i, IconData fallback,
      {double size = 24}) {
    final key = ['today', 'history', 'chat', 'profile'][i];
    final vector = assets['$key.svg'];
    final color =
        IconTheme.of(context).color ?? Theme.of(context).colorScheme.onSurface;
    if (vector != null)
      return SvgPicture.memory(vector,
          width: size,
          height: size,
          colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
          placeholderBuilder: (_) => Icon(fallback, size: size));
    if (finish == Finish.pixel)
      return CustomPaint(size: Size.square(size), painter: _PixelIcon(i));
    return Icon(fallback, size: size);
  }

  Future<void> feedback() async {
    final bytes = assets['tap.wav'];
    if (!sound || bytes == null) return;
    try {
      final player = AudioPlayer();
      try {
        await player.play(BytesSource(bytes, mimeType: 'audio/wav'),
            volume: .25);
        await Future<void>.delayed(const Duration(seconds: 2));
      } finally {
        await player.dispose();
      }
    } catch (_) {/* Sound is optional on unsupported hosts. */}
  }
}

class _PixelIcon extends CustomPainter {
  const _PixelIcon(this.index);
  final int index;
  static const tiles = [
    [
      '..####..',
      '.#wwww#.',
      '.#wbbww#',
      '.#wwwww#',
      '.#wbbww#',
      '.#wwwww#',
      '.######.',
      '........'
    ],
    [
      '.##.....',
      '#yy####.',
      '#yyyyyy#',
      '########',
      '#yyyyyy#',
      '#yyyyyy#',
      '########',
      '........'
    ],
    [
      '.######.',
      '#wwwwww#',
      '#wbbbbw#',
      '#wwwwww#',
      '.##w###.',
      '..##....',
      '..#.....',
      '........'
    ],
    [
      '..####..',
      '.#yyyy#.',
      '.#yyyy#.',
      '..####..',
      '.######.',
      '#bbbbbb#',
      '#bbbbbb#',
      '########'
    ]
  ];
  @override
  void paint(Canvas c, Size s) {
    final u = s.width / 8;
    for (int i = 0; i < 64; i++) {
      final char = tiles[index][i ~/ 8][i % 8];
      if (char == '.' || char == ' ') continue;
      c.drawRect(
          Rect.fromLTWH(i % 8 * u, i ~/ 8 * u, u, u),
          Paint()
            ..isAntiAlias = false
            ..color = switch (char) {
              'w' => Colors.white,
              'y' => const Color(0xffffce58),
              'b' => const Color(0xff548eef),
              _ => const Color(0xff172341)
            });
    }
  }

  @override
  bool shouldRepaint(_PixelIcon old) => old.index != index;
}
