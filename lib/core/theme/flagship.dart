part of 'today_template.dart';

class _Studio extends StatefulWidget {
  const _Studio(this.data, this.wide);
  final TodayModules data;
  final bool wide;
  @override
  State<_Studio> createState() => _StudioState();
}

class _StudioState extends State<_Studio> {
  int index = 0;
  bool? lamp;
  bool expanded = false;
  @override
  Widget build(BuildContext context) {
    final layout = ThemeLayout.of(context);
    final style = layout.style;
    final data = widget.data;
    final wide = widget.wide;
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final duration =
        style.duration(context, 420, still: layout.motion == MotionStyle.still);
    final environment = LifeEnvironment.of(context);
    final hour = environment.now.hour;
    final light = style.light == SceneLight.clock
        ? (hour < 6 || hour >= 19
            ? SceneLight.night
            : hour >= 16
                ? SceneLight.dusk
                : SceneLight.day)
        : style.light;
    final dim = light == SceneLight.night || dark;
    final on = lamp ?? dim;
    final count = data.stories.length;
    final page = index.clamp(0, math.max(0, count - 1)).toInt();
    final ink = layout.today == TodayLayout.ink;
    final glass = layout.today == TodayLayout.glass;
    final shelf =
        !ink && !glass && data.dates != null && data.openMemory != null
            ? _StudyShelf(data.dates!, data.openMemory!)
            : null;
    final hero = glass
        ? null
        : AspectRatio(
            aspectRatio: ink ? 1.5 : 1,
            child: ClipRRect(
                borderRadius: BorderRadius.circular(style.corner),
                child: Stack(fit: StackFit.expand, children: [
                  ArtPlate(ink ? 'ink' : 'study'),
                  if (!ink && data.stories.firstOrNull?.photo != null)
                    Align(
                        alignment: const Alignment(.52, .82),
                        child: FractionallySizedBox(
                            widthFactor: .19,
                            heightFactor: .17,
                            child: Transform.rotate(
                                angle: .12,
                                child: DecoratedBox(
                                    decoration: const BoxDecoration(
                                        color: Colors.white,
                                        boxShadow: [
                                          BoxShadow(
                                              blurRadius: 3,
                                              color: Colors.black38,
                                              offset: Offset(1, 2))
                                        ]),
                                    child: Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                            2, 2, 2, 5),
                                        child: data.stories.first.photo))))),
                  if (theme.shinenColors.scene !=
                      (ink ? ThemeScene.journal : ThemeScene.film))
                    ColoredBox(
                        color: theme.colorScheme.primary
                            .withValues(alpha: ink ? .19 : .13)),
                  if (ink && dark) const ColoredBox(color: Color(0x66000000)),
                  AmbientPaint((canvas, size, time) {
                    final paint = Paint();
                    if (ink) {
                      if (environment.options.surprises) {
                        paintInkBoat(canvas, size, time,
                            immersive: environment.options.motion ==
                                LifeMotion.immersive);
                      }
                      for (int i = 0; i < 3; i++) {
                        final x = (size.width + 100) * ((time / 29 + .34) % 1) -
                            32 -
                            i * 17;
                        final y = size.height * (.23 + i * .045) +
                            6 * math.sin(time * .63 + i * .5);
                        final flap = 4 * math.sin(time * 3 + i * .7);
                        paint
                          ..color = (dark ? Colors.white : Colors.black)
                              .withValues(alpha: .63)
                          ..strokeWidth = 1.5
                          ..style = PaintingStyle.stroke
                          ..strokeCap = StrokeCap.round;
                        canvas.drawPath(
                            Path()
                              ..moveTo(x - 7, y - flap)
                              ..quadraticBezierTo(x - 3, y - 3, x, y)
                              ..quadraticBezierTo(
                                  x + 3, y - 3, x + 7, y - flap),
                            paint);
                      }
                    } else {
                      for (int i = 0; i < 3; i++) {
                        final f = (time * .31 + i / 3) % 1;
                        final x = size.width * .61 + 5 * math.sin(f * 6 + i),
                            y = size.height * (.35 - .15 * f);
                        canvas.drawPath(
                            Path()
                              ..moveTo(x, y)
                              ..cubicTo(
                                  x - 9, y - 6, x + 11, y - 10, x + 2, y - 17),
                            Paint()
                              ..color = Colors.white.withValues(
                                  alpha: .51 * math.sin(f * math.pi))
                              ..style = PaintingStyle.stroke
                              ..strokeCap = StrokeCap.round
                              ..strokeWidth = 1 + 2 * f);
                      }
                      for (int i = 0; i < 22; i++) {
                        final f = (i * .618 + time * (.03 + i % 3 * .009)) % 1;
                        final p = Offset(
                            size.width * (.48 + (i * .37) % .45) +
                                6 * math.sin(time + i),
                            size.height * (.78 - .59 * f));
                        paint.color = const Color(0xffffe3a1).withValues(
                            alpha: (on ? .8 : .4) * math.sin(math.pi * f));
                        canvas.drawCircle(p, .8 + i % 3 * .36, paint);
                      }
                    }
                  }),
                  if (ink)
                    const WeatherLayer()
                  else
                    const Align(
                        alignment: Alignment.topLeft,
                        child: FractionallySizedBox(
                            widthFactor: .56,
                            heightFactor: .32,
                            child: WeatherLayer())),
                  if (ink) ...[
                    if (environment.records.days > 0)
                      Positioned(
                          left: 14,
                          bottom: 10,
                          child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 112),
                              child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child:
                                      InkSignature(environment.records.days)))),
                    Positioned(
                        left: 14,
                        top: 12,
                        child: Container(
                            color: theme.shinenColors.scene == ThemeScene.garden
                                ? const Color(0xff1e5944)
                                : const Color(0xff9e3426),
                            padding: const EdgeInsets.all(7),
                            child: const Text('今\n日',
                                style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 17,
                                    height: 1.25)))),
                  ] else ...[
                    AnimatedContainer(
                        duration: duration,
                        decoration: BoxDecoration(
                            gradient: RadialGradient(
                                center: const Alignment(.58, -.42),
                                radius: .86,
                                colors: [
                              on ? const Color(0x90fff194) : Colors.transparent,
                              on ? const Color(0x26ffc77d) : Colors.transparent,
                              dim
                                  ? const Color(0xad15102f)
                                  : light == SceneLight.dusk
                                      ? const Color(0x68c04f17)
                                      : Colors.transparent
                            ]))),
                    for (final target
                        in <(String, double, double, VoidCallback)>[
                      ('翻日历', .275, .295, () => SceneActions.go(context, 1)),
                      (
                        on ? '关灯' : '开灯',
                        .815,
                        .23,
                        () => setState(() => lamp = !on)
                      ),
                      ('落笔', .32, .69, () => data.write(context)),
                      ('读信', .81, .67, () => SceneActions.go(context, 2)),
                    ])
                      Align(
                          alignment: FractionalOffset(target.$2, target.$3),
                          child: TextButton(
                              style: TextButton.styleFrom(
                                  minimumSize: const Size(56, 46),
                                  padding:
                                      const EdgeInsets.symmetric(horizontal: 8),
                                  foregroundColor: Colors.white,
                                  backgroundColor: const Color(0xcd422412),
                                  shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(9),
                                      side: const BorderSide(
                                          color: Colors.white70))),
                              onPressed: target.$4,
                              child: FittedBox(child: Text(target.$1)))),
                  ]
                ])));
    void step(int delta) {
      if (page + delta >= 0 && page + delta < count)
        setState(() => index = page + delta);
    }

    final story =
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (count > 1)
        Row(children: [
          IconButton(
              tooltip: '上一篇',
              onPressed: page > 0 ? () => step(-1) : null,
              icon: const Icon(Icons.arrow_back)),
          Expanded(
              child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                      ink
                          ? '第 ${page + 1} 卷   /   共 $count 卷'
                          : '${page + 1}   /   $count',
                      style: theme.textTheme.titleMedium))),
          IconButton(
              tooltip: '下一篇',
              onPressed: page + 1 < count ? () => step(1) : null,
              icon: const Icon(Icons.arrow_forward)),
        ]),
      GestureDetector(
          onHorizontalDragEnd: style.swipe
              ? (e) {
                  if (e.velocity.pixelsPerSecond.dx.abs() > 140)
                    step(e.velocity.pixelsPerSecond.dx < 0 ? 1 : -1);
                }
              : null,
          child: ClipRect(
              child: AnimatedSwitcher(
                  duration: duration,
                  transitionBuilder: (child, a) => FadeTransition(
                      opacity: a,
                      child: SlideTransition(
                          position: Tween(
                                  begin: Offset(ink ? 0.3 : 0, ink ? 0 : .12),
                                  end: Offset.zero)
                              .animate(a),
                          child: child)),
                  child: count == 0
                      ? _BlankPage(data)
                      : _Story(data.stories[page],
                          key: ValueKey(data.stories[page].id), lead: true)))),
    ]);
    if (ink) {
      final rod = Container(
          height: 8,
          decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(3),
              gradient: const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0xff493326),
                    Color(0xffb29365),
                    Color(0xff37281b)
                  ])));
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        data.toolbar,
        const SizedBox(height: 12),
        rod,
        if (wide)
          Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            Expanded(flex: 6, child: hero!),
            Expanded(
                flex: 5,
                child: Padding(padding: const EdgeInsets.all(18), child: story))
          ])
        else ...[
          hero!,
          Padding(
              padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
              child: story)
        ],
        rod,
        const SizedBox(height: 24),
        data.memories,
        data.progress,
        data.queue,
        data.summary
      ]);
    }
    final panel = glass
        ? ClipRRect(
            borderRadius: BorderRadius.circular(style.corner),
            child: BackdropFilter(
                filter: ui.ImageFilter.blur(sigmaX: 7, sigmaY: 7),
                enabled: duration != Duration.zero,
                child: Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(style.corner),
                        border: Border.all(color: Colors.white70, width: 1.5),
                        gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              for (final a in [.81, .59])
                                theme.colorScheme.surface.withValues(alpha: a)
                            ])),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          story,
                          const SizedBox(height: 14),
                          OutlinedButton.icon(
                              onPressed: () =>
                                  setState(() => expanded = !expanded),
                              icon: Icon(expanded
                                  ? Icons.expand_less
                                  : Icons.expand_more),
                              label: Text(expanded ? '收起时光刻度' : '展开时光刻度')),
                          AnimatedSize(
                              duration: duration,
                              child: expanded
                                  ? data.progress
                                  : const SizedBox.shrink())
                        ]))))
        : story;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      data.toolbar,
      const SizedBox(height: 6),
      if (!wide &&
          hero != null &&
          MediaQuery.sizeOf(context).height <= 420 &&
          MediaQuery.sizeOf(context).width >= 520)
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 184, child: hero),
          const SizedBox(width: 16),
          Expanded(child: panel)
        ])
      else if (wide)
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
              flex: glass ? 3 : 5,
              child: shelf == null
                  ? hero ?? panel
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [hero!, shelf])),
          const SizedBox(width: 28),
          Expanded(
              flex: glass ? 2 : 4,
              child: glass
                  ? data.memories
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                          panel,
                          const SizedBox(height: 16),
                          data.progress
                        ]))
        ])
      else ...[
        if (hero != null) ...[
          Center(
              child: ConstrainedBox(
                  constraints: BoxConstraints(
                      maxHeight: (MediaQuery.sizeOf(context).height *
                              (ink ? .20 : .32))
                          .clamp(154, 280)),
                  child: hero)),
          const SizedBox(height: 10)
        ],
        panel
      ],
      if (!wide && shelf != null) shelf,
      const SizedBox(height: 24),
      if (!glass && !wide) data.progress,
      if (!glass || !wide) data.memories,
      data.queue,
      data.summary
    ]);
  }
}

class _Backdrop extends StatelessWidget {
  const _Backdrop(this.child);
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final l = ThemeLayout.of(context);
    final style = l.style;
    final glass = l.today == TodayLayout.glass;
    final env = LifeEnvironment.of(context);
    final photo = style.assets['wallpaper.webp'] ??
        style.assets['wallpaper.png'] ??
        style.assets['wallpaper.jpg'];
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (!glass && photo == null && l.today != TodayLayout.retro) return child;
    return Stack(fit: StackFit.expand, children: [
      if (l.today == TodayLayout.retro)
        ColoredBox(
            color: switch (Theme.of(context).shinenColors.scene) {
          ThemeScene.blueprint => const Color(0xff1b3c72),
          ThemeScene.film => const Color(0xff715134),
          _ => const Color(0xff147572)
        }),
      if (l.today == TodayLayout.retro && photo == null)
        Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 142,
            child: AmbientPaint(
                (canvas, size, t) =>
                    _pixelCoast(canvas, size, t, dark || env.night, env),
                interval: const Duration(milliseconds: 180))),
      if (glass)
        LiquidSky(
            dark: dark,
            tint: Color.lerp(Theme.of(context).colorScheme.primary,
                env.seasonColor, .18 + (env.records.seed % 13) / 100)!),
      if (photo != null)
        Image.memory(photo,
            fit: BoxFit.cover,
            opacity: AlwaysStoppedAnimation(glass ? 0.55 : .14),
            errorBuilder: (_, __, ___) => const SizedBox.shrink()),
      child
    ]);
  }
}

class _Entrance extends StatelessWidget {
  const _Entrance(this.style, this.child);
  final ThemeStyle style;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final l = ThemeLayout.of(context);
    final e = style.entrance == Entrance.automatic
        ? switch (l.today) {
            TodayLayout.ink => Entrance.unfold,
            TodayLayout.glass => Entrance.rise,
            _ => Entrance.automatic
          }
        : style.entrance;
    if (e == Entrance.automatic) return child;
    return TweenAnimationBuilder<double>(
        key: ValueKey((e, l.today)),
        tween: Tween(begin: 0, end: 1),
        duration:
            style.duration(context, 520, still: l.motion == MotionStyle.still),
        curve: Curves.easeOutCubic,
        child: child,
        builder: (_, t, body) => e == Entrance.unfold
            ? ClipRect(clipper: _Reveal(t), child: body)
            : Opacity(
                opacity: t,
                child: Transform.translate(
                    offset: Offset(0, e == Entrance.rise ? 36 * (1 - t) : 0),
                    child: body)));
  }
}

class _Reveal extends CustomClipper<Rect> {
  const _Reveal(this.t);
  final double t;
  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(size.width * (1 - t), 0, size.width * t, size.height);
  @override
  bool shouldReclip(_Reveal old) => t != old.t;
}

// Keep the landscape below the desktop icons. Only the water and stars change.
void _pixelCoast(
    Canvas canvas, Size size, double t, bool dark, LifeEnvironment env) {
  final w = size.width;
  final p = Paint()..isAntiAlias = false;
  final sun = 4 * (w * .74 / 4).roundToDouble();
  const sky = Rect.fromLTWH(0, 0, 1, 96);
  canvas.drawRect(
      Rect.fromLTWH(0, 0, w, 96),
      Paint()
        ..shader = LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: dark
                    ? const [
                        Color(0x00212652),
                        Color(0xff212652),
                        Color(0xff96638a)
                      ]
                    : const [
                        Color(0x00765685),
                        Color(0xff986c97),
                        Color(0xffffac75)
                      ])
            .createShader(sky));
  for (int i = 0; i < 17; i++) {
    final x = 4 * (i * 37 % ((w / 4).ceil().clamp(1, 10000))).toDouble(),
        y = 8.0 + i * i % 13 * 4;
    canvas.drawRect(
        Rect.fromLTWH(x, y, 3, 3),
        p
          ..color =
              Colors.white.withValues(alpha: .5 + .4 * math.sin(t * 1.8 + i)));
  }
  final light = dark ? const Color(0xffe7eaff) : const Color(0xffffe29b);
  for (int i = -7; i <= 7; i++) {
    final r = 4 * math.sqrt(56 - i * i).roundToDouble();
    canvas.drawRect(Rect.fromLTWH(sun - r, 64 + 4.0 * i, r * 2, i > 2 ? 2 : 4),
        p..color = light);
  }
  for (int layer = 0; layer < 2; layer++) {
    final path = Path()..moveTo(0, 96);
    for (double x = 0; x < w; x += 8) {
      final y = 88 -
          4 *
              ((5 + 3 * math.sin(x * .037 + layer * 4) + math.sin(x * .17)) *
                      math.min(1, (x - sun).abs() / 80))
                  .roundToDouble() +
          layer * 6;
      path
        ..lineTo(x, y)
        ..lineTo(x + 8, y);
    }
    canvas.drawPath(
        path
          ..lineTo(w + 8, 96)
          ..close(),
        p
          ..color =
              layer == 0 ? const Color(0xff644d78) : const Color(0xff303659));
  }
  canvas.drawRect(
      Rect.fromLTWH(0, 96, w, 46), p..color = const Color(0xff254161));
  for (int i = 0; i < 11; i++) {
    final r = 31.0 - i * 2;
    canvas.drawRect(
        Rect.fromLTWH(
            sun - r + 3 * (3 * math.sin(t * 2 + i * 1.7)).roundToDouble(),
            96 + i * 4.0,
            r * 2,
            2),
        p..color = light.withValues(alpha: .87 - .065 * i));
  }
  // A wooden pier under the paws, above the water and its reflection.
  const deck = 126.0;
  canvas.drawRect(
      Rect.fromLTWH(0, deck, w, 16), p..color = const Color(0xff211e38));
  for (double left = 0; left < w; left += 30) {
    canvas.drawRect(Rect.fromLTWH(left, deck, 28, 4),
        p..color = dark ? const Color(0xff857798) : const Color(0xffb37967));
    canvas.drawRect(Rect.fromLTWH(left + 4, deck + 5, 21, 2),
        p..color = const Color(0xff584362));
  }
  final phase = env.event(t);
  if (phase < 1) {
    final x = ((w + 64) * phase / 3).floor() * 3.0 - 32;
    const y = deck - 18;
    final stride = (t * 5).floor().isOdd;
    const cat = [
      '       b  b',
      'b      bbbb',
      ' b     byby',
      ' bbbbbbbbbb',
      '  bbbbbbbb ',
      '  b b  b b '
    ];
    for (final (j, row) in cat.indexed) {
      for (int i = 0; i < row.length; i++) {
        if (row[i] == ' ') continue;
        final paw = j == cat.length - 1;
        final lift = paw && ((i == 2 || i == 8) == stride);
        canvas.drawRect(
            Rect.fromLTWH(
                x + 3 * i + (lift ? 2 : 0), y + 3 * j - (lift ? 2 : 0), 3, 3),
            p..color = row[i] == 'y' ? light : const Color(0xff131827));
      }
    }
  }
}
