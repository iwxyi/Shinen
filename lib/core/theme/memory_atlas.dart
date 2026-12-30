import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'memory_cards.dart';
import 'theme_engine.dart';
import 'scene_paper.dart';
import 'ambient.dart';
import 'life_options.dart';
import 'life_scene.dart';
import 'record_growth.dart';

part 'archive_views.dart';
part 'garden_flower.dart';

typedef OpenMemory = void Function(String id, BuildContext origin);

/// The projection needs dates and opaque IDs only. Paint at most 31 days at a time.
class MemoryAtlas extends StatefulWidget {
  const MemoryAtlas(
      {super.key,
      required this.kind,
      required this.dates,
      required this.open,
      this.onTimeline,
      this.compact = false});
  final HistoryLayout kind;
  final Map<String, String> dates;
  final OpenMemory open;
  final VoidCallback? onTimeline;
  final bool compact;
  @override
  State<MemoryAtlas> createState() => _MemoryAtlasState();
}

class _MemoryAtlasState extends State<MemoryAtlas> {
  late RecordIndex _records;
  Map<String, Map<String, List<String>>> get _byMonth => _records.byMonth;
  List<String> get _months => _records.months;
  String? _month, _selectedDay;
  bool? _list;

  @override
  void initState() {
    super.initState();
    if (widget.onTimeline != null) {
      final saved = PageStorage.maybeOf(context)
          ?.readState(context, identifier: ('review-atlas', widget.kind));
      if (saved is (String?, bool?, String?)) {
        _month = saved.$1;
        _list = saved.$2;
        _selectedDay = saved.$3;
      }
    }
    _index();
  }

  @override
  void didUpdateWidget(MemoryAtlas old) {
    super.didUpdateWidget(old);
    if (!identical(old.dates, widget.dates)) _index();
  }

  void _index() {
    _records = RecordIndex.snapshot(widget.dates);
    if (!_byMonth.containsKey(_month)) _month = _months.lastOrNull;
    if (_byMonth[_month]?.containsKey(_selectedDay) != true)
      _selectedDay = null;
  }

  void _change({String? month, bool? list, String? day}) {
    setState(() {
      if (month != null && month != _month) _selectedDay = null;
      _month = day?.substring(0, 7) ?? month ?? _month;
      _selectedDay = day ?? _selectedDay;
      _list = list ?? _list;
    });
    if (widget.onTimeline != null) {
      PageStorage.maybeOf(context)?.writeState(
          context, (_month, _list, _selectedDay),
          identifier: ('review-atlas', widget.kind));
    }
  }

  void _chooseDay(String day, BuildContext origin) {
    final ids = _byMonth[_month]![day]!;
    if (ids.length == 1) {
      widget.open(ids.first, origin);
      return;
    }
    showMemoryList(context, sheetRows(day, ids)).then((id) {
      if (id != null && mounted && origin.mounted && widget.dates[id] == day)
        widget.open(id, origin);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final kind = widget.kind;
    final month = _month ?? DateTime.now().toIso8601String().substring(0, 7);
    final records = _byMonth[month] ?? const <String, List<String>>{};
    final days = records.keys.toList()..sort();
    final index = _months.indexOf(month);
    final current = _selectedDay ?? days.lastOrNull;
    final selectedIndex = current == null ? -1 : days.indexOf(current);
    String? neighbor(int delta) {
      if (selectedIndex < 0) return null;
      final next = selectedIndex + delta;
      if (next >= 0 && next < days.length) return days[next];
      final adjacent = index + delta;
      if (adjacent < 0 || adjacent >= _months.length) return null;
      final other = _byMonth[_months[adjacent]]!.keys.toList()..sort();
      return delta < 0 ? other.last : other.first;
    }

    final archive = kind == HistoryLayout.archive;
    final volume = const {
      HistoryLayout.editions,
      HistoryLayout.chapters,
      HistoryLayout.files,
      HistoryLayout.almanac,
      HistoryLayout.mosaic,
      HistoryLayout.frames,
      HistoryLayout.spines,
      HistoryLayout.heat,
      HistoryLayout.trail,
      HistoryLayout.scroll
    }.contains(kind);
    final years = _months.map((m) => m.substring(0, 4)).toSet().toList();
    final selectedYear = years.indexOf(month.substring(0, 4));
    final today = ThemeLayout.of(context).today;
    final title = switch (kind) {
      HistoryLayout.galaxy => '记忆星系',
      HistoryLayout.garden => '四季庭院',
      HistoryLayout.rings => '人生年轮',
      HistoryLayout.editions => '往期报刊',
      HistoryLayout.chapters => '章节目录',
      HistoryLayout.files => today == TodayLayout.cabinet ? '月份档案' : '日记文件夹',
      HistoryLayout.almanac => switch (today) {
          TodayLayout.study => '书房月历',
          TodayLayout.soft => '云端月历',
          TodayLayout.tear => '台历回放',
          _ => '记录月历',
        },
      HistoryLayout.scroll => '山水纪行',
      HistoryLayout.mosaic => today == TodayLayout.mini ? '回忆收纳盒' : '回忆墙',
      HistoryLayout.frames => today == TodayLayout.neon ? '信号记录' : '底片目录',
      HistoryLayout.spines => '本月藏书',
      HistoryLayout.heat => '记录热图',
      HistoryLayout.trail => today == TodayLayout.sketch ? '绘本目录' : '旅程足迹',
      _ => '时光合订本'
    };
    final reduced = MediaQuery.disableAnimationsOf(context) ||
        ThemeLayout.of(context).motion == MotionStyle.still;
    final style = ThemeLayout.of(context).style;
    final list = _list ?? (style.chart == ChartMode.list);
    final source = MemorySource.of(context);
    final paged = kind == HistoryLayout.almanac || kind == HistoryLayout.scroll;
    final directory = const {
      HistoryLayout.editions,
      HistoryLayout.chapters,
      HistoryLayout.files,
      HistoryLayout.mosaic,
      HistoryLayout.trail
    }.contains(kind);
    final showList =
        archive || list || MediaQuery.accessibleNavigationOf(context);
    List<MemoryRow> monthRows() =>
        [for (final day in days.reversed) ...dayRows(day, records[day]!)];
    Widget projection([Map<String, MemorySummary> summaries = const {}]) =>
        _Volume(kind, days, records, _chooseDay, widget.open,
            current: current!,
            earlier: neighbor(-1),
            later: neighbor(1),
            select: (day) => _change(day: day),
            summaries: summaries,
            key: ValueKey((kind, paged ? null : month)));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(const bool.fromEnvironment('THEME_BLIND') ? '记录足迹' : title,
                style: theme.textTheme.titleLarge),
            Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
              if (!archive && !MediaQuery.accessibleNavigationOf(context))
                TextButton.icon(
                    onPressed: () => _change(list: !list),
                    icon: Icon(list ? Icons.landscape_outlined : Icons.list),
                    label: Text(list ? '图景' : '日期列表')),
              if (widget.onTimeline != null)
                IconButton(
                    tooltip: '时间线',
                    onPressed: widget.onTimeline,
                    icon: const Icon(Icons.view_timeline_outlined)),
            ]),
          ]),
      Row(children: [
        IconButton(
            tooltip: '上一个有记录的月',
            onPressed:
                index > 0 ? () => _change(month: _months[index - 1]) : null,
            icon: const Icon(Icons.chevron_left)),
        Expanded(
            child: Center(
                child: _months.isEmpty
                    ? Text(month)
                    : DropdownButton<String>(
                        value: month,
                        isExpanded: true,
                        alignment: Alignment.center,
                        items: [
                          for (final m in _months)
                            DropdownMenuItem(
                                value: m,
                                alignment: Alignment.center,
                                child: Text(m))
                        ],
                        onChanged: (v) => _change(month: v)))),
        IconButton(
            tooltip: '下一个有记录的月',
            onPressed: index >= 0 && index + 1 < _months.length
                ? () => _change(month: _months[index + 1])
                : null,
            icon: const Icon(Icons.chevron_right)),
      ]),
      if (!showList && !volume) ...[
        ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: SizedBox(
                height: widget.compact ? 214 : 320,
                child: TweenAnimationBuilder<double>(
                    key: ValueKey((kind, month)),
                    tween: Tween(begin: reduced ? 1.0 : 0.0, end: 1),
                    duration:
                        reduced ? Duration.zero : style.duration(context, 480),
                    curve: Curves.easeOutCubic,
                    builder: (context, t, _) => InteractiveViewer(
                        key: ValueKey(month),
                        minScale: 1,
                        maxScale: 4,
                        panEnabled: style.swipe && !widget.compact,
                        scaleEnabled: style.swipe && !widget.compact,
                        child: LayoutBuilder(builder: (context, box) {
                          final size = box.biggest;
                          final art = _AtlasPainter(
                              kind,
                              days,
                              month,
                              t,
                              theme.brightness == Brightness.dark,
                              years.length,
                              selectedYear,
                              theme.colorScheme.primary,
                              LifeScope.of(context).growth ? _records.stage : 0,
                              LifeScope.of(context).season);
                          return GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTapUp: (details) {
                                String? nearest;
                                double best = 22;
                                for (final day in days) {
                                  final distance = (art.point(size, day) -
                                          details.localPosition)
                                      .distance;
                                  if (distance < best) {
                                    nearest = day;
                                    best = distance;
                                  }
                                }
                                if (nearest != null)
                                  _chooseDay(nearest, context);
                              },
                              child: RepaintBoundary(
                                  child: Stack(fit: StackFit.expand, children: [
                                if (kind == HistoryLayout.garden)
                                  const ArtPlate('garden'),
                                RepaintBoundary(
                                    child:
                                        CustomPaint(size: size, painter: art)),
                                const WeatherLayer(),
                                AtlasAir(kind,
                                    month: month,
                                    anniversary: LifeScope.of(context).growth &&
                                        _records.anniversary(DateTime.now()))
                              ])));
                        }))))),
        const SizedBox(height: 8),
      ],
      if (LifeScope.of(context).growth &&
          (kind == HistoryLayout.galaxy || kind == HistoryLayout.garden))
        Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(_records.caption(kind == HistoryLayout.galaxy),
                style: theme.textTheme.labelLarge
                    ?.copyWith(color: theme.colorScheme.primary))),
      if (kind == HistoryLayout.rings && years.length > 1)
        SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (final (i, year) in years.indexed.toList().reversed)
                Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                        label: Text(year, style: theme.textTheme.labelLarge),
                        selected: i == selectedYear,
                        onSelected: (_) {
                          _change(
                              month:
                                  _months.lastWhere((m) => m.startsWith(year)));
                        })),
            ])),
      if (days.isEmpty)
        const Padding(
            padding: EdgeInsets.all(12), child: Text('写下第一篇日记，记忆就会出现在这里。'))
      else ...[
        Text(
            '${days.length} 天 · ${records.values.fold<int>(0, (a, b) => a + b.length)} 篇',
            style: theme.textTheme.labelLarge),
        const SizedBox(height: 8),
        if (volume && !showList)
          if (directory && source != null)
            MemoryCards(
                source: source,
                rows: monthRows(),
                open: widget.open,
                directory: projection)
          else
            projection(),
        if (source != null &&
            (showList || (!widget.compact && !directory && !paged))) ...[
          if (!showList) const SizedBox(height: 12),
          MemoryCards(source: source, rows: monthRows(), open: widget.open)
        ] else if (showList)
          for (final day in days.reversed)
            Builder(
                builder: (origin) => ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(archive ? Icons.menu_book : Icons.today),
                    title: Text(day),
                    trailing: Text('${records[day]!.length} 篇'),
                    onTap: () => _chooseDay(day, origin)))
        else if (!volume)
          SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                for (final day in days.reversed)
                  Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Builder(
                          builder: (origin) => ActionChip(
                              label: Text('${day.substring(8)} 日',
                                  style: theme.textTheme.labelLarge),
                              tooltip: day,
                              onPressed: () => _chooseDay(day, origin)))),
              ])),
      ],
    ]);
  }
}

class _AtlasPainter extends CustomPainter {
  const _AtlasPainter(
      this.kind,
      this.days,
      this.month,
      this.t,
      this.dark,
      this.yearCount,
      this.selectedYear,
      this.tint,
      this.stage,
      this.seasonChoice);
  final LifeSeason seasonChoice;
  final int stage;
  final Color tint;
  final int yearCount, selectedYear;
  final HistoryLayout kind;
  final List<String> days;
  final String month;
  final double t;
  final bool dark;
  int get season => seasonChoice == LifeSeason.local
      ? int.parse(month.substring(5)) % 12 ~/ 3
      : seasonChoice.index % 4;
  double _radius(int i) => .21 + .24 * (i + 1) / math.max(yearCount, 1);
  Offset point(Size size, String day) {
    final i = int.parse(day.substring(8)) - 1;
    final w = size.width, h = size.height;
    final a = i * math.pi * 2 / 31 - math.pi / 2;
    if (kind == HistoryLayout.rings) {
      return Offset(w / 2, h / 2) +
          Offset.fromDirection(a, math.min(w, h) * _radius(selectedYear));
    }
    final col = i % 8, row = i ~/ 8;
    final rand = math.Random(i + int.parse(month.replaceAll('-', '')));
    final x = w * (col + .5 + (rand.nextDouble() - .5) * .48) / 8;
    return Offset(
        kind == HistoryLayout.garden && w >= 36 ? x.clamp(16.0, w - 16) : x,
        h *
            (kind == HistoryLayout.garden
                ? .34 + row * .146 + rand.nextDouble() * .065
                : (row + .5 + (rand.nextDouble() - .5) * .45) / 4));
  }

  @override
  void paint(Canvas c, Size s) {
    final w = s.width, h = s.height;
    final rect = Offset.zero & s;
    final sky = kind == HistoryLayout.galaxy;
    final garden = kind == HistoryLayout.garden;
    final rand = math.Random(701);
    Paint fill(Color color) => Paint()..color = color;
    Paint line(Color color, double width) => fill(color)
      ..style = PaintingStyle.stroke
      ..strokeWidth = width;
    final colors = sky
        ? [
            const Color(0xff091331),
            Color.lerp(const Color(0xff34336b), tint, .46)!,
            Color.lerp(const Color(0xff145878), tint, .48)!
          ]
        : garden
            ? (dark
                ? const [
                    Color(0xff182b39),
                    Color(0xff344740),
                    Color(0xff23382f)
                  ]
                : const [
                    Color(0xffdaeae4),
                    Color(0xfffff1c7),
                    Color(0xff8bb28c)
                  ])
            : (dark
                ? const [Color(0xff241a17), Color(0xff553c30)]
                : const [Color(0xffffeccc), Color(0xffdfb888)]);
    if (!garden)
      c.drawRect(
          rect,
          Paint()
            ..shader = LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: colors)
                .createShader(rect));
    if (sky) {
      for (int i = 0; i < 5; i++) {
        final p =
            Offset(w * (.17 * i + .1), h * (.24 + .42 * math.sin(i + .7)));
        final r = h * (.38 + i * .04);
        c.drawCircle(
            p,
            r,
            Paint()
              ..shader = RadialGradient(colors: [
                (i.isEven ? const Color(0xff955dff) : const Color(0xff0097cc))
                    .withValues(alpha: .38 * t),
                Colors.transparent
              ]).createShader(Rect.fromCircle(center: p, radius: r)));
      }
      for (int i = 0; i < 80; i++) {
        c.drawCircle(
            Offset(rand.nextDouble() * w, rand.nextDouble() * h),
            rand.nextDouble() * 1.15,
            fill(Colors.white.withValues(alpha: rand.nextDouble() * .55)));
      }
      paintConstellations(c, s, stage, t);
      final path = Path();
      for (final (i, d) in days.indexed) {
        final p = point(s, d);
        if (i == 0) {
          path.moveTo(p.dx, p.dy);
        } else {
          path.lineTo(p.dx, p.dy);
        }
      }
      c.drawPath(path, line(Colors.white.withValues(alpha: .27 * t), 1));
    } else if (garden) {
      c.drawRect(rect, fill(Colors.black.withValues(alpha: dark ? 0.52 : .19)));
      paintVines(c, s, stage, season, t);
    } else {
      final center = s.center(Offset.zero);
      final wood = dark ? const Color(0xffe3bd90) : const Color(0xff804a2f);
      for (int i = 1; i <= 12; i++) {
        final path = Path();
        for (int j = 0; j <= 144; j++) {
          final a = j * math.pi / 72;
          final r = math.min(w, h) *
              i *
              .052 *
              (1 + .035 * math.sin(5 * a + i * .14) + .024 * math.sin(8 * a));
          final p = center + Offset.fromDirection(a, r);
          if (j == 0) {
            path.moveTo(p.dx, p.dy);
          } else {
            path.lineTo(p.dx, p.dy);
          }
        }
        c.drawPath(path, line(wood.withValues(alpha: .15), .8));
      }
      // One data ring per recorded year; wood grain above is decorative.
      for (int i = 0; i < yearCount; i++) {
        c.drawCircle(
            center,
            math.min(w, h) * _radius(i),
            line(wood.withValues(alpha: i == selectedYear ? .95 : .55),
                i == selectedYear ? 2.5 : 1.3));
      }
      final text = TextPainter(
          text: TextSpan(
              text: month.substring(0, 4),
              style: TextStyle(
                  fontFamily: "Roboto",
                  color: wood,
                  fontSize: 23,
                  fontWeight: FontWeight.w600)),
          textDirection: TextDirection.ltr)
        ..layout();
      text.paint(c, center - Offset(text.width / 2, text.height / 2));
      text.dispose();
    }
    for (final day in days) {
      final p = point(s, day);
      if (sky) {
        c.drawCircle(p, 14 * t, fill(const Color(0x244cdfff)));
        c.drawCircle(p, 7 * t, fill(const Color(0x447cdfff)));
        c.drawCircle(p, 3.2 * t, fill(const Color(0xfffff6d1)));
        for (int i = 0; i < 4; i++) {
          c.drawLine(p, p + Offset.fromDirection(i * math.pi / 2, 9 * t),
              line(Colors.white70, 1));
        }
      } else if (garden) {
        _GardenFlower(day, season, tint).paint(c, s, p, t);
      } else {
        c.drawCircle(p, 6 * t,
            fill(dark ? const Color(0xffffd391) : const Color(0xff913f2d)));
        c.drawCircle(p, 2 * t, fill(const Color(0xfffff2ce)));
      }
    }
  }

  @override
  bool shouldRepaint(_AtlasPainter old) =>
      seasonChoice != old.seasonChoice ||
      stage != old.stage ||
      tint != old.tint ||
      yearCount != old.yearCount ||
      selectedYear != old.selectedYear ||
      kind != old.kind ||
      month != old.month ||
      t != old.t ||
      dark != old.dark ||
      days != old.days;
}
