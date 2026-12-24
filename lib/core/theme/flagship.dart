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
    final hour = DateTime.now().hour;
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
                  if (theme.shinenColors.scene !=
                      (ink ? ThemeScene.journal : ThemeScene.film))
                    ColoredBox(
                        color: theme.colorScheme.primary
                            .withValues(alpha: ink ? .19 : .13)),
                  if (ink && dark) const ColoredBox(color: Color(0x66000000)),
                  AmbientPaint((canvas, size, time) {
                    final paint = Paint();
                    if (ink) {
                      for (int i = 0; i < 3; i++) {
                        final x = size.width * (.22 + i * .1) +
                            18 * math.sin(time * .26 + i);
                        final y = size.height * (.28 + i * .035) +
                            4 * math.sin(time * .63 + i);
                        final flap = 3 * math.sin(time * 2.6 + i * .7);
                        paint
                          ..color =
                              theme.colorScheme.onSurface.withValues(alpha: .55)
                          ..strokeWidth = 1.4;
                        canvas.drawLine(
                            Offset(x - 6, y - flap), Offset(x, y), paint);
                        canvas.drawLine(
                            Offset(x, y), Offset(x + 6, y - flap), paint);
                      }
                    } else {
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
                  if (ink) ...[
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
      if (count > 0)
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
                filter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16),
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
                              for (final a in [.93, .72])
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
          Expanded(flex: glass ? 2 : 4, child: glass ? data.memories : panel)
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
      if (!glass) data.progress,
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
      if (glass)
        TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: style.duration(context, 950,
                still: l.motion == MotionStyle.still),
            builder: (_, t, __) => CustomPaint(
                painter:
                    _Prism(t, dark, Theme.of(context).colorScheme.primary))),
      if (photo != null)
        Image.memory(photo,
            fit: BoxFit.cover,
            opacity: AlwaysStoppedAnimation(glass ? 0.55 : .14),
            errorBuilder: (_, __, ___) => const SizedBox.shrink()),
      child
    ]);
  }
}

class _Prism extends CustomPainter {
  const _Prism(this.t, this.dark, this.tint);
  final Color tint;
  final double t;
  final bool dark;
  @override
  void paint(Canvas c, Size s) {
    final bg = Offset.zero & s;
    c.drawRect(
        bg,
        Paint()
          ..shader = LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: dark
                      ? const [Color(0xff121a3c), Color(0xff204161)]
                      : const [Color(0xffe6f8ff), Color(0xffb8cef9)])
              .createShader(bg));
    for (final (i, color)
        in [tint, const Color(0xff19cdbd), const Color(0xffff95ae)].indexed) {
      final center = Offset(s.width * [.82, .18, .72][i],
          s.height * ([.24, .56, .83][i] + .12 * (1 - t)));
      final r = s.shortestSide * (.28 + i * .04);
      final rect = Rect.fromCircle(center: center, radius: r);
      c.drawCircle(
          center,
          r,
          Paint()
            ..shader = RadialGradient(
                center: const Alignment(-.38, -.52),
                radius: .83,
                colors: [
                  Colors.white70,
                  color.withValues(alpha: .44),
                  color.withValues(alpha: .14),
                  Colors.white60,
                  color.withValues(alpha: .65)
                ],
                stops: const [
                  0,
                  .43,
                  .74,
                  .88,
                  1
                ]).createShader(rect));
    }
  }

  @override
  bool shouldRepaint(_Prism old) =>
      old.t != t || old.dark != dark || old.tint != tint;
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
