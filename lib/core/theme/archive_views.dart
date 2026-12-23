part of 'memory_atlas.dart';

/// Alternate month projections. No content or storage handles enter this layer.
class _Volume extends StatefulWidget {
  const _Volume(this.kind, this.days, this.records, this.choose, {super.key});
  final HistoryLayout kind;
  final List<String> days;
  final Map<String, List<String>> records;
  final void Function(String, BuildContext) choose;
  @override
  State<_Volume> createState() => _VolumeState();
}

class _VolumeState extends State<_Volume> {
  String? focus;
  bool tiles = true;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context),
        c = theme.colorScheme,
        text = theme.textTheme;
    final days = widget.days.reversed.toList();
    final current = days.contains(focus) ? focus! : days.first;
    final index = days.indexOf(current);
    final month = DateTime.parse(current);
    final layout = ThemeLayout.of(context);
    final duration = layout.style
        .duration(context, 350, still: layout.motion == MotionStyle.still);
    String count(String day) => '${widget.records[day]!.length} 篇';
    String date(String day) => day.substring(8);
    Widget link(String day, Widget child, {bool select = false}) => Builder(
        builder: (origin) => Semantics(
            label: '$day · ${count(day)}',
            button: true,
            selected: select ? current == day : null,
            child: Material(
                color: Colors.transparent,
                child: InkWell(
                    key: ValueKey('date-$day'),
                    onTap: () => select
                        ? setState(() => focus = day)
                        : widget.choose(day, origin),
                    child: child))));
    Widget tabs() => Wrap(spacing: 6, runSpacing: 4, children: [
          for (final day in days)
            ChoiceChip(
                key: ValueKey('pick-$day'),
                label: Text('${date(day)} 日', style: text.labelLarge),
                selected: current == day,
                onSelected: (_) => setState(() => focus = day))
        ]);
    Widget browse() => Row(children: [
          IconButton(
              tooltip: '更早一天',
              onPressed: index + 1 < days.length
                  ? () => setState(() => focus = days[index + 1])
                  : null,
              icon: const Icon(Icons.west)),
          Expanded(
              child: FilledButton.tonal(
                  onPressed: () => widget.choose(current, context),
                  child: Text('打开 ${date(current)} 日 · ${count(current)}',
                      textAlign: TextAlign.center))),
          IconButton(
              tooltip: '更晚一天',
              onPressed: index > 0
                  ? () => setState(() => focus = days[index - 1])
                  : null,
              icon: const Icon(Icons.east)),
        ]);
    switch (widget.kind) {
      case HistoryLayout.frames:
      case HistoryLayout.spines:
        final reels = widget.kind == HistoryLayout.frames;
        return Column(children: [
          Container(
              color: reels ? const Color(0xff272621) : c.surfaceContainer,
              padding: const EdgeInsets.symmetric(vertical: 10),
              height: 216,
              child: ListView(scrollDirection: Axis.horizontal, children: [
                for (final (i, d) in days.indexed)
                  link(
                      d,
                      Container(
                          width: reels ? 120 : 76,
                          margin: EdgeInsets.fromLTRB(
                              4, reels ? 4 : 12.0 * (i % 3), 4, 2),
                          color: i.isEven
                              ? c.primaryContainer
                              : c.tertiaryContainer,
                          child: Center(
                              child: FittedBox(
                                  child: Column(children: [
                            Text(reels ? '▪ ▪ ▪ ▪ ▪' : '━━'),
                            Text(date(d), style: text.displaySmall),
                            Text(count(d)),
                            Text(reels ? '▪ ▪ ▪ ▪ ▪' : '━━')
                          ])))))
              ])),
          Container(color: c.outline, height: 8)
        ]);
      case HistoryLayout.mosaic:
        return Wrap(spacing: 12, runSpacing: 16, children: [
          for (final (i, d) in days.indexed)
            Transform.rotate(
                angle: i.isEven ? .035 : -.028,
                child: link(
                    d,
                    Container(
                        padding: const EdgeInsets.all(13),
                        color:
                            i.isEven ? c.primaryContainer : c.tertiaryContainer,
                        child:
                            Column(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.push_pin, color: c.primary),
                          Text('${date(d)} 日', style: text.titleLarge),
                          Text(count(d))
                        ]))))
        ]);
      case HistoryLayout.heat:
        final start = DateTime(month.year, month.month);
        final end = DateTime(month.year, month.month + 1, 0).day;
        return Table(children: [
          for (int r = 1 - start.weekday; r < end; r += 7)
            TableRow(children: [
              for (int j = r + 1; j <= r + 7; j++)
                if (j < 1 || j > end)
                  const SizedBox.shrink()
                else
                  Builder(builder: (_) {
                    final d =
                        '${current.substring(0, 8)}${j.toString().padLeft(2, '0')}';
                    final n = widget.records[d]?.length ?? 0;
                    final cell = Container(
                        height: 48,
                        margin: const EdgeInsets.all(1),
                        color: n == 0
                            ? c.surfaceContainer
                            : n == 1
                                ? c.primaryContainer
                                : c.primary,
                        child: Center(
                            child: FittedBox(
                                child: Text('$j',
                                    style: TextStyle(
                                        color: n > 1
                                            ? c.onPrimary
                                            : c.onSurface)))));
                    return n > 0 ? link(d, cell) : cell;
                  })
            ])
        ]);
      case HistoryLayout.trail:
        return Column(children: [
          for (final (i, d) in days.indexed) ...[
            if (i > 0) Icon(Icons.more_vert, color: c.outline),
            Align(
                alignment:
                    i.isEven ? const Alignment(-.5, 0) : const Alignment(.5, 0),
                child: link(
                    d,
                    Chip(
                        avatar: Icon(i == 0 ? Icons.flag : Icons.place),
                        label: Text('${date(d)} 日 · ${count(d)}'))))
          ]
        ]);
      case HistoryLayout.editions:
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Divider(color: c.onSurface, thickness: 3, height: 5),
              Divider(color: c.onSurface, height: 4),
              LayoutBuilder(builder: (_, box) {
                final cols =
                    (box.maxWidth / MediaQuery.textScalerOf(context).scale(136))
                        .floor()
                        .clamp(1, 5);
                return Wrap(children: [
                  for (final d in days)
                    SizedBox(
                        width: box.maxWidth / cols,
                        child: link(
                            d,
                            Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                    border: Border(
                                        bottom: BorderSide(color: c.outline),
                                        right: BorderSide(
                                            color: c.outlineVariant))),
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text('第 ${date(d)} 期',
                                          style: text.labelMedium?.copyWith(
                                              color: c.primary,
                                              letterSpacing: 2)),
                                      Text('${month.month}.${date(d)}',
                                          style: text.headlineMedium?.copyWith(
                                              fontWeight: FontWeight.w800)),
                                      Divider(color: c.onSurface),
                                      Text('${count(d)}  /  阅报',
                                          style: text.bodySmall),
                                      const SizedBox(height: 6),
                                      for (int j = 0; j < 3; j++)
                                        FractionallySizedBox(
                                            widthFactor: j == 2 ? .56 : 1,
                                            child: Divider(
                                                height: 4,
                                                color: c.outlineVariant,
                                                thickness: 2))
                                    ]))))
                ]);
              })
            ]);
      case HistoryLayout.files:
        return Container(
            decoration: BoxDecoration(
                color: c.surface,
                border: Border.all(color: c.outline, width: 2)),
            child: Column(children: [
              ColoredBox(
                  color: const Color(0xff163a83),
                  child: Row(children: [
                    const SizedBox(width: 8),
                    const Icon(Icons.folder_open, color: Colors.amber),
                    Expanded(
                        child: Text('  D:/${month.year}/${month.month}',
                            style: const TextStyle(
                                fontFamily: 'Consolas', color: Colors.white))),
                    IconButton(
                        tooltip: tiles ? '详细信息' : '大图标',
                        onPressed: () => setState(() => tiles = !tiles),
                        icon: Icon(tiles ? Icons.list : Icons.grid_view,
                            color: Colors.white))
                  ])),
              if (tiles)
                Padding(
                    padding: const EdgeInsets.all(8),
                    child: Wrap(spacing: 6, runSpacing: 8, children: [
                      for (final d in days)
                        link(
                            d,
                            SizedBox(
                                width: 100,
                                child: Column(children: [
                                  layout.style.icon(
                                      context, 0, Icons.description,
                                      size: 32),
                                  Text('${date(d)}.txt',
                                      textAlign: TextAlign.center),
                                  Text(count(d), style: text.labelSmall)
                                ])))
                    ]))
              else
                for (final d in days)
                  link(
                      d,
                      Padding(
                          padding: const EdgeInsets.all(12),
                          child: Row(children: [
                            const Icon(Icons.article_outlined),
                            Expanded(child: Text(' ${date(d)}.txt')),
                            Text(count(d))
                          ])))
            ]));
      case HistoryLayout.almanac:
        final offset = DateTime(month.year, month.month).weekday - 1;
        final total = DateTime(month.year, month.month + 1, 0).day;
        return Column(children: [
          Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: const [
                    BoxShadow(
                        color: Colors.black12,
                        blurRadius: 6,
                        offset: Offset(0, 4))
                  ]),
              child: Column(children: [
                Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      for (int i = 0; i < 7; i++)
                        Icon(Icons.more_vert, color: c.outline)
                    ]),
                Row(children: [
                  for (final w in '一二三四五六日'.split(''))
                    Expanded(
                        child: Center(child: Text(w, style: text.labelMedium)))
                ]),
                for (int week = 0; week * 7 < total + offset; week++)
                  Row(children: [
                    for (int col = 0; col < 7; col++)
                      Expanded(child: Builder(builder: (_) {
                        final n = week * 7 + col - offset + 1;
                        final day =
                            '${current.substring(0, 8)}${n.toString().padLeft(2, '0')}';
                        if (n < 1 || n > total) return const SizedBox.shrink();
                        if (!widget.records.containsKey(day))
                          return Center(
                              child: Text('$n',
                                  style: text.bodySmall
                                      ?.copyWith(color: c.outline)));
                        return link(
                            day,
                            AnimatedContainer(
                                duration: duration,
                                alignment: Alignment.center,
                                constraints:
                                    const BoxConstraints(minHeight: 48),
                                margin: const EdgeInsets.all(1),
                                decoration: BoxDecoration(
                                    color: day == current
                                        ? c.primary
                                        : c.primaryContainer,
                                    borderRadius: BorderRadius.circular(7)),
                                child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text('$n',
                                        style: text.titleMedium?.copyWith(
                                            color: day == current
                                                ? c.onPrimary
                                                : c.onPrimaryContainer)))),
                            select: true);
                      }))
                  ])
              ])),
          const SizedBox(height: 14),
          browse()
        ]);
      case HistoryLayout.scroll:
        return Column(children: [
          GestureDetector(
              onHorizontalDragEnd: !layout.style.swipe
                  ? null
                  : (e) {
                      final v = e.primaryVelocity ?? 0;
                      if (v.abs() > 130)
                        setState(() => focus = days[(index + (v < 0 ? 1 : -1))
                            .clamp(0, days.length - 1)
                            .toInt()]);
                    },
              child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: SizedBox(
                      height: 220,
                      child: Stack(fit: StackFit.expand, children: [
                        AnimatedScale(
                            scale: 1.35,
                            alignment: Alignment(
                                1 - 2 * index / math.max(1, days.length - 1),
                                0),
                            duration: duration,
                            child: const ArtPlate('ink')),
                        Align(
                            alignment: Alignment.topRight,
                            child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: ColoredBox(
                                    color: const Color(0xff952f20),
                                    child: Padding(
                                        padding: const EdgeInsets.all(9),
                                        child: Text('${date(current)}\n日',
                                            style: const TextStyle(
                                                color: Colors.white,
                                                fontSize: 19,
                                                height: 1.25))))))
                      ])))),
          const SizedBox(height: 8),
          browse(),
          const SizedBox(height: 6),
          tabs()
        ]);
      case HistoryLayout.chapters:
        return Container(
            padding: const EdgeInsets.fromLTRB(18, 12, 12, 12),
            decoration: BoxDecoration(
                color: c.surface,
                border: Border(left: BorderSide(color: c.primary, width: 7)),
                boxShadow: const [
                  BoxShadow(
                      color: Colors.black12,
                      offset: Offset(2, 4),
                      blurRadius: 4)
                ]),
            child: Column(children: [
              Text('第 ${month.month} 章', style: text.headlineMedium),
              const Divider(),
              for (final (i, d) in days.indexed)
                link(
                    d,
                    Padding(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        child: Row(children: [
                          Text('${date(d)} 日', style: text.titleMedium),
                          Expanded(
                              child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10),
                                  child: Divider(color: c.outlineVariant))),
                          Text(count(d)),
                          const SizedBox(width: 10),
                          Icon(Icons.bookmark,
                              color: i == 0 ? c.primary : c.outlineVariant,
                              size: 18)
                        ])))
            ]));
      default:
        return const SizedBox.shrink();
    }
  }
}
