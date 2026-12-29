part of 'today_template.dart';

class _Collection extends StatefulWidget {
  const _Collection(this.data, this.kind, this.wide, {super.key});
  final TodayModules data;
  final TodayLayout kind;
  final bool wide;
  @override
  State<_Collection> createState() => _CollectionState();
}

class _CollectionState extends State<_Collection> {
  int panel = 0;
  String? focus, volume;

  final offsets = <String, Offset>{};
  void change(int i) {
    if (panel != i) ThemeLayout.of(context).style.feedback();
    setState(() => panel = i);
  }

  TodayModules get m => widget.data;
  Map<String, String>? _source;
  String? _indexedDay;
  final _dates = <String, List<String>>{};
  final _volumes = <String, List<String>>{};
  List<String> _days = [];
  int _entries = 0;

  // Repository snapshots are replaced on refresh. A tab tap or a resize
  // should not parse, sort or group the entire diary again.
  void _index(Map<String, String>? source, String today) {
    if (identical(_source, source) && _indexedDay == today) return;
    _source = source;
    _indexedDay = today;
    _dates.clear();
    _volumes.clear();
    _entries = 0;
    if (source != null) {
      final index = RecordIndex.snapshot(source);
      _entries = index.entryCount;
      for (final month in index.byMonth.values) {
        _dates.addAll(month);
      }
    }
    if (widget.kind == TodayLayout.reel ||
        widget.kind == TodayLayout.shelf ||
        widget.kind == TodayLayout.tear) {
      _days = ({..._dates.keys, today}.toList()..sort()).reversed.toList();
      for (final d in _days) {
        (_volumes[d.substring(0, 7)] ??= []).add(d);
      }
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Map<String, String>>(
      future: const {
        TodayLayout.reel,
        TodayLayout.shelf,
        TodayLayout.tear,
        TodayLayout.month,
        TodayLayout.metrics,
        TodayLayout.quest,
        TodayLayout.mini
      }.contains(widget.kind)
          ? m.dates
          : null,
      builder: (context, snap) => render(snap.data));

  Widget render(Map<String, String>? source) {
    final kind = widget.kind,
        theme = Theme.of(context),
        l = ThemeLayout.of(context);
    final c = theme.colorScheme, t = theme.textTheme;
    final duration =
        l.style.duration(context, 320, still: l.motion == MotionStyle.still);
    final env = LifeEnvironment.of(context);
    final now = env.now;
    String day(DateTime d) => d.toIso8601String().substring(0, 10);
    final today = day(now);
    String delta(int offset) =>
        day(DateTime(now.year, now.month, now.day + offset));
    _index(source, today);
    final dates = _dates, days = _days;
    final selection = focus;
    final current = selection != null &&
            (kind == TodayLayout.month ||
                kind == TodayLayout.metrics ||
                _days.contains(selection))
        ? selection
        : today;
    final months = _volumes.keys.toList();
    final selected =
        _volumes.containsKey(volume) ? volume! : today.substring(0, 7);
    final wide = widget.wide;
    Widget col(List<Widget> children) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
    Widget pad(Widget child, [double n = 14]) =>
        Padding(padding: EdgeInsets.all(n), child: child);
    Widget label(String s) => Text(s,
        style: t.labelLarge?.copyWith(
            color: c.primary, letterSpacing: 1.6, fontWeight: FontWeight.w700));
    Widget big(String s, [double size = 32]) => Text(s,
        style: t.headlineMedium?.copyWith(
            fontSize: size, height: 1.15, fontWeight: FontWeight.w800));
    Widget box(Widget child,
            {Color? color,
            double radius = 16,
            Border? border,
            List<BoxShadow>? shadows}) =>
        Container(
            decoration: BoxDecoration(
                color: color ?? c.surface,
                borderRadius: BorderRadius.circular(radius),
                border: border,
                boxShadow: shadows),
            child: pad(child));
    Widget art(double height, {bool active = false}) => SizedBox(
        height: height,
        width: double.infinity,
        child: RepaintBoundary(
            child: AmbientPaint((canvas, size, time) => _Illustration(
                    kind,
                    c.primary,
                    theme.brightness == Brightness.dark,
                    active,
                    time,
                    env)
                .paint(canvas, size))));
    Widget split(Widget a, Widget b) => wide ||
            (MediaQuery.sizeOf(context).height <= 420 &&
                MediaQuery.sizeOf(context).width >= 520 &&
                kind != TodayLayout.month &&
                kind != TodayLayout.board)
        ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: a),
            const SizedBox(width: 24),
            Expanded(child: b)
          ])
        : col([a, const SizedBox(height: 14), b]);
    Widget action(String text, IconData icon, VoidCallback fn) =>
        TextButton.icon(onPressed: fn, icon: Icon(icon), label: Text(text));
    Widget selectDay(String d, {String? text}) => ChoiceChip(
        label: Text(text ?? d),
        selected: current == d,
        onSelected: (_) => setState(() => focus = d));
    Widget entries(String d) {
      if (d == today) return m.pages;
      final ids = dates[d] ?? const <String>[];
      if (ids.isEmpty) return const Text('这一天没有记录');
      return MemoryCards(
          source: MemorySource.of(context),
          rows: dayRows(d, ids),
          open: (id, origin) => m.openMemory?.call(id, origin));
    }

    BoxDecoration hardware(double radius, {bool vertical = false}) =>
        BoxDecoration(
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(color: Colors.black26),
            gradient: LinearGradient(
                begin: vertical ? Alignment.centerLeft : Alignment.topCenter,
                end: vertical ? Alignment.centerRight : Alignment.bottomCenter,
                colors: [
                  c.outline,
                  Color.lerp(c.surface, Colors.white, .8)!,
                  Color.lerp(c.outline, c.tertiary, .34)!,
                  Color.lerp(c.outline, Colors.black, .48)!
                ],
                stops: const [
                  0,
                  .3,
                  .64,
                  1
                ]),
            boxShadow: const [
              BoxShadow(
                  color: Colors.black26, offset: Offset(1, 2), blurRadius: 2)
            ]);
    Widget flip(String d) {
      final at = DateTime.parse(d);
      final position = days.indexOf(d);
      void turn(int n) {
        final next = position - n;
        if (next >= 0 && next < days.length) setState(() => focus = days[next]);
      }

      return GestureDetector(
          onVerticalDragEnd: l.style.swipe
              ? (e) {
                  if ((e.primaryVelocity ?? 0).abs() > 150)
                    turn(e.primaryVelocity! < 0 ? 1 : -1);
                }
              : null,
          child: box(
              col([
                Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      for (int i = 0; i < 5; i++)
                        Container(
                            width: 10,
                            height: 25,
                            decoration: hardware(6, vertical: true),
                            child: _Glint(index: i, vertical: true))
                    ]),
                const Divider(thickness: 3),
                Row(children: [
                  IconButton(
                      tooltip: '更早一天',
                      onPressed:
                          position + 1 < days.length ? () => turn(-1) : null,
                      icon: const Icon(Icons.chevron_left)),
                  Expanded(
                      child: Center(
                          child: Text(d.substring(0, 7), style: t.titleLarge))),
                  IconButton(
                      tooltip: '更晚一天',
                      onPressed: position > 0 ? () => turn(1) : null,
                      icon: const Icon(Icons.chevron_right))
                ]),
                TweenAnimationBuilder<double>(
                    key: ValueKey(d),
                    tween: Tween(begin: -1.25, end: 0),
                    duration: duration,
                    builder: (_, v, child) => Transform(
                        alignment: Alignment.topCenter,
                        transform: Matrix4.identity()
                          ..setEntry(3, 2, .001)
                          ..rotateX(v),
                        child: child),
                    child: Center(
                        child: FittedBox(
                            child: Text(d.substring(8),
                                style: TextStyle(
                                    fontSize: 116,
                                    fontWeight: FontWeight.w900,
                                    color: c.primary,
                                    height: 1.1))))),
                Center(
                    child: label(
                        '星期${"一二三四五六日"[at.weekday - 1]}   ·   ${dates[d]?.length ?? 0} 篇')),
                if (env.records.anniversary(at))
                  Center(
                      child: Chip(
                          avatar: const Icon(Icons.auto_awesome, size: 16),
                          label: Text(
                              '记录 ${at.year - env.records.first!.year} 周年'))),
                if (d != today)
                  TextButton(
                      onPressed: () => setState(() => focus = null),
                      child: const Text('回到今天')),
              ]),
              radius: 5,
              shadows: [
                BoxShadow(
                    offset: Offset(0, 5 + env.records.stage * .19),
                    color: c.outlineVariant),
                BoxShadow(
                    offset: const Offset(0, 10),
                    color: c.outline.withValues(alpha: .4))
              ]));
    }

    Widget pages = m.pages;
    final tail = [m.queue, m.summary, m.progress, m.memories];
    late Widget main;
    switch (kind) {
      case TodayLayout.board:
        Widget note(String id, Widget child, int i) {
          final offset = offsets[id] ?? Offset.zero;
          return Padding(
              padding: const EdgeInsets.fromLTRB(12, 17, 12, 14),
              child: Transform.translate(
                  offset: offset,
                  child: Transform.rotate(
                      angle: i.isEven ? -.027 : .029,
                      child: box(
                          col([
                            Stack(alignment: Alignment.center, children: [
                              Transform.rotate(
                                  angle: i.isEven ? -.06 : .075,
                                  child: Container(
                                      width: 86,
                                      height: 22,
                                      decoration: BoxDecoration(
                                          color: (i.isEven
                                                  ? c.tertiary
                                                  : c.primary)
                                              .withValues(alpha: .19),
                                          border: Border.symmetric(
                                              vertical: BorderSide(
                                                  color: c.outlineVariant,
                                                  width: 2))))),
                              Center(
                                  child: GestureDetector(
                                      onPanUpdate: l.style.swipe
                                          ? (e) => setState(() {
                                                final p = (offsets[id] ??
                                                        Offset.zero) +
                                                    e.delta;
                                                offsets[id] = Offset(
                                                    p.dx.clamp(-12, 12),
                                                    p.dy.clamp(-14, 14));
                                              })
                                          : null,
                                      child: Tooltip(
                                          message: '拖动图钉',
                                          child: SizedBox(
                                              width: 58,
                                              height: 32,
                                              child: Center(
                                                  child: Container(
                                                      width: 19,
                                                      height: 19,
                                                      child: i == 0
                                                          ? const _Glint(
                                                              pin: true)
                                                          : null,
                                                      decoration: BoxDecoration(
                                                          shape:
                                                              BoxShape.circle,
                                                          gradient:
                                                              RadialGradient(
                                                                  center:
                                                                      const Alignment(
                                                                          -.38,
                                                                          -.45),
                                                                  radius: .87,
                                                                  colors: [
                                                                Colors.white,
                                                                i.isEven
                                                                    ? c.primary
                                                                    : c.tertiary,
                                                                Colors.black87
                                                              ],
                                                                  stops: const [
                                                                0,
                                                                .39,
                                                                1
                                                              ]),
                                                          boxShadow: const [
                                                            BoxShadow(
                                                                color: Colors
                                                                    .black26,
                                                                offset: Offset(
                                                                    3, 4),
                                                                blurRadius: 3)
                                                          ])))))))
                            ]),
                            child
                          ]),
                          radius: 2,
                          color: i.isEven
                              ? c.secondaryContainer
                              : c.tertiaryContainer,
                          shadows: [
                            const BoxShadow(
                                color: Color(0x33000000),
                                blurRadius: 8,
                                offset: Offset(2, 6))
                          ]))));
        }
        final notes = [
          if (m.stories.isEmpty) note('empty', pages, 0),
          for (final (i, s) in m.stories.indexed) note(s.id, _Story(s), i),
          note('memory', m.memories, 1)
        ];
        tail.remove(m.memories);
        main = Container(
            decoration: BoxDecoration(
                color: c.primary.withValues(alpha: .09),
                border: Border.all(width: 6, color: c.outlineVariant)),
            child: col([
              Wrap(alignment: WrapAlignment.spaceBetween, children: [
                pad(label('PIN  /  ${m.stories.length}')),
                action('整理', Icons.grid_view, () => setState(offsets.clear))
              ]),
              for (int i = 0; i < notes.length; i += wide ? 2 : 1)
                if (wide && i + 1 < notes.length)
                  split(notes[i], notes[i + 1])
                else
                  notes[i]
            ]));
      case TodayLayout.cabinet:
        tail.clear();
        main = Container(
            color: c.outlineVariant,
            padding: const EdgeInsets.all(6),
            child: col([
              for (final (i, v) in DeskModule.values.indexed) ...[
                if (panel == i)
                  Container(
                      height: 4,
                      decoration: BoxDecoration(
                          gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Colors.black26, c.outlineVariant]))),
                Material(
                    color: panel == i ? c.primaryContainer : c.surface,
                    child: InkWell(
                        onTap: () => change(panel == i ? -1 : i),
                        child: pad(col([
                          Center(
                              child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 16, vertical: 5),
                                  decoration: BoxDecoration(
                                      border: Border.all(
                                          color: c.outline, width: 2)),
                                  child: Text('0${i + 1}   ${v.label}',
                                      style: t.titleMedium))),
                          Center(
                              child: Container(
                                  margin: const EdgeInsets.only(top: 12),
                                  width: 78,
                                  height: 8,
                                  decoration: hardware(5),
                                  child: panel == i || panel < 0 && i == 0
                                      ? const _Glint()
                                      : null))
                        ])))),
                if (duration == Duration.zero)
                  (panel == i
                      ? box(m.block(v), radius: 0)
                      : const SizedBox.shrink())
                else
                  AnimatedSize(
                      duration: duration,
                      alignment: Alignment.topCenter,
                      child: panel == i
                          ? box(m.block(v), radius: 0)
                          : const SizedBox.shrink()),
                const SizedBox(height: 5)
              ]
            ]));
      case TodayLayout.reel:
        Widget holes() => SizedBox(
            height: 8,
            width: double.infinity,
            child: CustomPaint(
                painter:
                    _Sprockets(Color.lerp(c.surface, Colors.white, .55)!)));
        main = col([
          Container(
              color: const Color(0xff211f1b),
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Stack(children: [
                col([
                  holes(),
                  SizedBox(
                      height: 144,
                      child: ListView.builder(
                          scrollDirection: Axis.horizontal,
                          itemCount: days.length,
                          itemBuilder: (_, i) {
                            final d = days[i];
                            return InkWell(
                                onTap: () => setState(() => focus = d),
                                child: Container(
                                    width: 152,
                                    margin: const EdgeInsets.all(6),
                                    decoration: BoxDecoration(
                                        color: current == d
                                            ? c.primaryContainer
                                            : c.surfaceContainerHighest,
                                        border: Border.all(
                                            color: current == d
                                                ? const Color(0xffefa44b)
                                                : Colors.transparent,
                                            width: 3)),
                                    child: Center(
                                        child: FittedBox(
                                            child: Column(children: [
                                      label('▶  ${d.substring(0, 7)}'),
                                      big(d.substring(8), 46),
                                      Text('${dates[d]?.length ?? 0} EXP')
                                    ])))));
                          })),
                  holes()
                ]),
                Positioned.fill(
                    child: AmbientPaint((canvas, size, t) {
                  final x = (size.width + 260) * ((t * .095 + .22) % 1) - 130;
                  final beam = Rect.fromLTWH(x - 126, 0, 252, size.height);
                  canvas.drawRect(
                      beam,
                      Paint()
                        ..shader = const LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              Colors.transparent,
                              Color(0x32ff8723),
                              Color(0x45fff3bd),
                              Colors.transparent
                            ],
                            stops: [
                              .2,
                              .48,
                              .53,
                              .78
                            ]).createShader(beam));
                }, interval: const Duration(milliseconds: 66)))
              ])),
          const SizedBox(height: 18),
          label('FRAME   /   $current    ·    ${days.length} 格'),
          const Divider(),
          entries(current)
        ]);
      case TodayLayout.shelf:
        final batch = _volumes[selected]!;
        main = col([
          SizedBox(
              height: 164,
              child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  itemCount: months.length,
                  itemBuilder: (_, i) {
                    final mo = months[i];
                    final number = int.parse(mo.substring(5)) +
                        int.parse(mo.substring(0, 4)) * 7;
                    final cloth = selected == mo
                        ? c.primary
                        : [
                            c.secondaryContainer,
                            c.tertiaryContainer,
                            c.primaryContainer
                          ][number % 3];
                    final count = _volumes[mo]!.length -
                        ((mo == today.substring(0, 7) &&
                                !dates.containsKey(today))
                            ? 1
                            : 0);
                    return InkWell(
                        onTap: () => setState(() {
                              volume = mo;
                              focus = _volumes[mo]!.first;
                            }),
                        child: AnimatedContainer(
                            duration: duration,
                            width: 68 + math.min(28, count).toDouble(),
                            margin: EdgeInsets.fromLTRB(
                                1,
                                selected == mo ? 2 : 14.0 + (number * 11) % 23,
                                1,
                                0),
                            decoration: BoxDecoration(
                                border: Border.symmetric(
                                    horizontal: BorderSide(
                                        width: 2,
                                        color: Color.lerp(cloth,
                                            const Color(0xffdca857), .54)!)),
                                gradient: LinearGradient(colors: [
                                  Color.lerp(cloth, Colors.black, .33)!,
                                  Color.lerp(cloth, Colors.white, .26)!,
                                  cloth,
                                  cloth,
                                  Color.lerp(cloth, Colors.black, .29)!
                                ], stops: const [
                                  0,
                                  .1,
                                  .23,
                                  .84,
                                  1
                                ]),
                                borderRadius: const BorderRadius.vertical(
                                    top: Radius.circular(7))),
                            child: SurfaceFinish(
                                strength: .08,
                                grain: const [
                                  SurfaceGrain.linen,
                                  SurfaceGrain.paper,
                                  SurfaceGrain.wash
                                ][number % 3],
                                child: Center(
                                    child: FittedBox(
                                        child: Text(
                                            '${const [
                                              "✦",
                                              "━━",
                                              "◆"
                                            ][number % 3]}\n${mo.substring(0, 4)}\n\n${mo.substring(5)} 月\n$count 天\n━━',
                                            textAlign: TextAlign.center,
                                            style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                color: selected == mo
                                                    ? c.onPrimary
                                                    : [
                                                        c.onSecondaryContainer,
                                                        c.onTertiaryContainer,
                                                        c.onPrimaryContainer
                                                      ][number % 3])))))));
                  })),
          Container(height: 12, decoration: hardware(2), child: const _Glint()),
          const SizedBox(height: 16),
          SingleChildScrollView(
              key: ValueKey(selected),
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                for (final d in batch)
                  Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: selectDay(d, text: '${d.substring(8)} 日'))
              ])),
          box(entries(current),
              radius: 2,
              border: Border(left: BorderSide(color: c.primary, width: 5)))
        ]);
      case TodayLayout.tear:
        main = split(flip(current), pad(entries(current)));
      case TodayLayout.month:
        final at = DateTime.parse(current), first = DateTime(at.year, at.month);
        void turn(int n) {
          final start = day(DateTime(at.year, at.month + n));
          final month = start.substring(0, 7);
          final recorded = source == null
              ? null
              : RecordIndex.snapshot(source).byMonth[month];
          final targets = recorded?.keys.toList()?..sort();
          final selected = targets == null || targets.isEmpty
              ? start
              : n < 0
                  ? targets.last
                  : targets.first;
          setState(() => focus = selected);
        }
        final last = DateTime(at.year, at.month + 1, 0).day;
        main = split(
            box(
                col([
                  Row(children: [
                    IconButton(
                        tooltip: '上个月',
                        onPressed: () => turn(-1),
                        icon: const Icon(Icons.west)),
                    Expanded(
                        child: Center(
                            child: Text(current.substring(0, 7),
                                style: t.titleMedium))),
                    IconButton(
                        tooltip: '下个月',
                        onPressed: () => turn(1),
                        icon: const Icon(Icons.east))
                  ]),
                  Table(children: [
                    TableRow(children: [
                      for (final w in '一二三四五六日'.split(''))
                        Center(child: label(w))
                    ]),
                    for (int r = 1 - first.weekday; r < last; r += 7)
                      TableRow(children: [
                        for (int i = r + 1; i <= r + 7; i++)
                          if (i < 1 || i > last)
                            const SizedBox.shrink()
                          else
                            Builder(builder: (_) {
                              final d = day(DateTime(at.year, at.month, i));
                              return Semantics(
                                  label: '$d · ${dates[d]?.length ?? 0} 篇',
                                  selected: d == current,
                                  child: InkWell(
                                      onTap: () => setState(() => focus = d),
                                      child: Container(
                                          height: 48,
                                          decoration: BoxDecoration(
                                              border: dates.containsKey(d) &&
                                                      current != d
                                                  ? Border.all(
                                                      color: c.tertiary
                                                          .withValues(
                                                              alpha: .36))
                                                  : null,
                                              color: current == d
                                                  ? c.primary
                                                  : null,
                                              borderRadius:
                                                  BorderRadius.circular(12)),
                                          child: Center(
                                              child: FittedBox(
                                                  child: Column(children: [
                                            Text('$i',
                                                style: TextStyle(
                                                    color: current == d
                                                        ? c.onPrimary
                                                        : c.onSurface)),
                                            if (dates.containsKey(d))
                                              Icon(Icons.circle,
                                                  size: 6,
                                                  color: current == d
                                                      ? c.onPrimary
                                                      : c.primary)
                                          ]))))));
                            })
                      ])
                  ]),
                  if (current != today)
                    TextButton(
                        onPressed: () => setState(() => focus = null),
                        child: const Text('回到今天'))
                ]),
                color: c.surfaceContainerLow),
            col([label('$current   /   当日记录'), entries(current)]));
      case TodayLayout.metrics:
        final week = [for (int i = -6; i <= 0; i++) delta(i)];
        final peak =
            week.fold<int>(1, (n, d) => math.max(n, dates[d]?.length ?? 0));
        Widget metric(String a, int n) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [big('$n', 40), label(a)]);
        main = col([
          label('WEEKLY   /   07'),
          const Divider(thickness: 2),
          Wrap(alignment: WrapAlignment.spaceBetween, spacing: 16, children: [
            metric('记录日', dates.length),
            metric('总篇数', _entries),
            metric('近七天', week.where(dates.containsKey).length)
          ]),
          const SizedBox(height: 24),
          Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            for (final d in week)
              Expanded(
                  child: InkWell(
                      onTap: () => setState(() => focus = d),
                      child: Column(children: [
                        FittedBox(child: Text('${dates[d]?.length ?? 0}')),
                        AnimatedContainer(
                            duration: duration,
                            height: 5 + 105 * (dates[d]?.length ?? 0) / peak,
                            margin: const EdgeInsets.symmetric(
                                horizontal: 4, vertical: 6),
                            color: d == current ? c.primary : c.outlineVariant),
                        FittedBox(child: Text(d.substring(8)))
                      ])))
          ]),
          const Divider(),
          label('$current   /   记录'),
          entries(current)
        ]);
      case TodayLayout.neon:
      case TodayLayout.soft:
        final neon = kind == TodayLayout.neon;
        final accent = Color.lerp(c.primary, Colors.cyanAccent, .62)!;
        final bg = neon ? const Color(0xff0b1021) : c.surfaceContainer;
        final modules = [pages, m.memories, m.progress];
        tail
          ..remove(m.memories)
          ..remove(m.progress);
        main = box(
            col([
              if (neon) ...[
                Text('FM   /   0${panel + 1}',
                    style: TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 34,
                        fontWeight: FontWeight.w900,
                        color: accent)),
                art(86, active: panel == 1)
              ] else ...[
                pad(label('轻触切换')),
                const SizedBox(height: 10)
              ],
              Wrap(
                  alignment: WrapAlignment.spaceEvenly,
                  spacing: 10,
                  runSpacing: 12,
                  children: [
                    for (int i = 0; i < 3; i++)
                      Semantics(
                          button: true,
                          selected: panel == i,
                          child: InkWell(
                              onTap: () => change(i),
                              child: AnimatedContainer(
                                  duration: duration,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 14, vertical: 12),
                                  decoration: BoxDecoration(
                                      color: neon
                                          ? bg
                                          : panel == i
                                              ? c.secondaryContainer
                                              : bg,
                                      borderRadius:
                                          BorderRadius.circular(neon ? 2 : 22),
                                      border: Border.all(
                                          color: neon
                                              ? panel == i
                                                  ? accent
                                                  : Colors.white38
                                              : panel == i
                                                  ? c.primary
                                                  : Colors.transparent),
                                      boxShadow: neon
                                          ? [
                                              if (panel == i)
                                                BoxShadow(
                                                    color: accent.withValues(
                                                        alpha: .35),
                                                    blurRadius: 14)
                                            ]
                                          : panel == i
                                              ? []
                                              : [
                                                  BoxShadow(
                                                      color: Colors.white.withValues(
                                                          alpha:
                                                              theme.brightness ==
                                                                      Brightness
                                                                          .dark
                                                                  ? .09
                                                                  : .85),
                                                      offset:
                                                          const Offset(-5, -5),
                                                      blurRadius: 10),
                                                  const BoxShadow(
                                                      color: Color(0x38000000),
                                                      offset: Offset(5, 6),
                                                      blurRadius: 10)
                                                ]),
                                  child: Text(
                                      (neon
                                          ? ['手记', '回声', '频谱']
                                          : ['日记', '回忆', '进度'])[i],
                                      style: TextStyle(
                                          color: neon
                                              ? panel == i
                                                  ? accent
                                                  : Colors.white
                                              : c.onSurface)))))
                  ]),
              const SizedBox(height: 28),
              box(modules[panel], radius: neon ? 0 : 24)
            ]),
            color: bg,
            radius: neon ? 4 : 32);
      case TodayLayout.issue:
        main = col([
          label(
              'ISSUE   ${now.month.toString().padLeft(2, "0")}     /     ${now.year}'),
          big(now.month == 12 && now.day == 31 ? '年度特刊' : '日常誌',
              wide ? 52 : 36),
          const Divider(thickness: 3),
          split(
              Stack(children: [
                art(wide ? 218 : 132),
                if (m.stories.firstOrNull?.photo != null)
                  Positioned.fill(child: m.stories.first.photo!)
              ]),
              col([
                label('FEATURE   /   今日专题'),
                if (m.stories.isEmpty)
                  _BlankPage(m)
                else
                  _Story(m.stories.first, lead: true)
              ])),
          const Divider(),
          Wrap(spacing: 16, children: [
            for (final (i, s) in ['目录', '往期', '专栏'].indexed)
              ChoiceChip(
                  label: Text(s),
                  selected: panel == i,
                  onSelected: (_) => change(i))
          ]),
          const SizedBox(height: 12),
          if (panel == 0)
            for (final (i, s) in m.stories.indexed)
              ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: label('0${i + 1}'),
                  title: Text(s.title ?? s.excerpt,
                      maxLines: 2, overflow: TextOverflow.ellipsis),
                  onTap: () => s.open(context))
          else
            panel == 1 ? m.memories : m.progress
        ]);
        tail
          ..remove(m.memories)
          ..remove(m.progress);
      case TodayLayout.quest:
        final level = dates.length ~/ 7 + 1;
        main = split(
            col([
              box(
                  col([
                    label('LV. $level   /   旅行者'),
                    art(wide ? 160 : 116, active: m.stories.isNotEmpty),
                    LinearProgressIndicator(value: dates.length % 7 / 7),
                    const SizedBox(height: 10),
                    Text(
                        '累计 ${dates.length} 天 · 距升级还差 ${7 - dates.length % 7} 天')
                  ]),
                  radius: 0,
                  border: Border.all(width: 3, color: c.primary)),
              action('探索地图', Icons.map_outlined,
                  () => SceneActions.go(context, 1)),
              action('与旅伴交谈', Icons.forum_outlined,
                  () => SceneActions.go(context, 2))
            ]),
            col([
              label(m.stories.isEmpty ? '◇  今日任务 · 留下一篇记录' : '◆  任务完成 · 已记录今天'),
              const Divider(),
              pages
            ]));
      case TodayLayout.mini:
      case TodayLayout.loft:
        final loft = kind == TodayLayout.loft;
        final targets = loft ? ['书房', '档案室', '谈心阁'] : ['玻璃瓶', '成长叶', '相框'];
        final points = loft
            ? const [Offset(.34, .33), Offset(.72, .48), Offset(.4, .76)]
            : const [Offset(.21, .65), Offset(.50, .42), Offset(.81, .65)];
        void hit(int i) {
          if (loft) {
            if (i == 0) {
              m.write(context);
            } else {
              SceneActions.go(context, i);
            }
          } else {
            change(i);
          }
        }
        final plate = Center(
            child: ConstrainedBox(
                constraints: BoxConstraints(
                    maxWidth: wide
                        ? 520
                        : (MediaQuery.sizeOf(context).height * .38)
                            .clamp(202, 360)),
                child: AspectRatio(
                    aspectRatio: 1.45,
                    child: LayoutBuilder(
                        builder: (_, b) => Stack(children: [
                              Positioned.fill(
                                  child: art(b.maxHeight,
                                      active: dates.isNotEmpty)),
                              for (final (i, p) in points.indexed)
                                Positioned(
                                    left: b.maxWidth * p.dx - 32,
                                    top: b.maxHeight * p.dy - 30,
                                    width: 64,
                                    height: 60,
                                    child: Tooltip(
                                        message: targets[i],
                                        child: InkWell(onTap: () => hit(i))))
                            ])))));
        main = split(
            col([
              plate,
              Wrap(alignment: WrapAlignment.center, spacing: 6, children: [
                for (int i = 0; i < 3; i++)
                  if (loft)
                    TextButton(onPressed: () => hit(i), child: Text(targets[i]))
                  else
                    ChoiceChip(
                        label: Text(targets[i]),
                        selected: panel == i,
                        onSelected: (_) => hit(i))
              ])
            ]),
            loft
                ? pages
                : panel == 0
                    ? pages
                    : panel == 1
                        ? col([big('${dates.length} 天'), m.progress])
                        : m.memories);
        if (!loft)
          tail
            ..remove(m.progress)
            ..remove(m.memories);
      case TodayLayout.sketch:
        final index = math.min(panel, math.max(0, m.stories.length - 1));
        main = split(
            col([
              art(wide ? 208 : 136, active: index.isOdd),
              action('给小兔留句话', Icons.chat_bubble_outline,
                  () => SceneActions.go(context, 2))
            ]),
            box(
                col([
                  Row(children: [
                    IconButton(
                        tooltip: '上一篇',
                        onPressed: index > 0 ? () => change(index - 1) : null,
                        icon: const Icon(Icons.arrow_back)),
                    Expanded(child: Center(child: label('第 ${index + 1} 页'))),
                    IconButton(
                        tooltip: '下一篇',
                        onPressed: index + 1 < m.stories.length
                            ? () => change(index + 1)
                            : null,
                        icon: const Icon(Icons.arrow_forward))
                  ]),
                  if (m.stories.isEmpty)
                    pages
                  else
                    AnimatedSwitcher(
                        duration: duration,
                        child: _Story(m.stories[index],
                            key: ValueKey(m.stories[index].id), book: true))
                ]),
                radius: 30,
                border: Border.all(color: c.primary, width: 2)));
      default:
        throw StateError('Missing layout: $kind');
    }
    return col([
      m.toolbar,
      const SizedBox(height: 6),
      main,
      const SizedBox(height: 18),
      ...tail
    ]);
  }
}

class _Sprockets extends CustomPainter {
  const _Sprockets(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final n = math.max(1, size.width ~/ 18);
    final p = Paint()..color = color;
    for (int i = 0; i < n; i++) {
      canvas.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromLTWH(size.width * (i + .5) / n - 5, 0, 10, 8),
              const Radius.circular(1.5)),
          p);
    }
  }

  @override
  bool shouldRepaint(_Sprockets old) => old.color != color;
}

/// The light travels across the hardware only, never the content.
class _Glint extends StatelessWidget {
  const _Glint({this.pin = false, this.vertical = false, this.index = 0});
  final bool pin, vertical;
  final int index;
  @override
  Widget build(BuildContext context) => AmbientPaint((canvas, size, t) {
        final phase = t * .91 - index * .47;
        if (pin) {
          final p = Offset(8 + 4 * math.sin(phase), 6 + 2 * math.cos(phase));
          final light = Paint()
            ..color =
                Colors.white.withValues(alpha: .62 + .31 * math.sin(phase));
          canvas.drawCircle(p, 1.7, light);
          canvas.drawCircle(p, 3.3, light..color = Colors.white24);
          return;
        }
        final w = vertical ? size.height : size.width;
        final r = math.min(w * .32, 46.0);
        final v = .5 + .49 * math.sin(phase);
        final glimmer = vertical
            ? Rect.fromLTWH(0, v * w - r, size.width, 2 * r)
            : Rect.fromLTWH(v * w - r, 0, 2 * r, size.height);
        canvas.drawRect(
            glimmer,
            Paint()
              ..shader = LinearGradient(
                  begin: vertical ? Alignment.topCenter : Alignment.centerLeft,
                  end:
                      vertical ? Alignment.bottomCenter : Alignment.centerRight,
                  colors: const [
                    Colors.transparent,
                    Color(0x99fff5d6),
                    Colors.transparent
                  ]).createShader(glimmer));
      }, interval: const Duration(milliseconds: 80));
}
