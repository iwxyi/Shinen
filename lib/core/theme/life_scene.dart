import 'package:flutter/foundation.dart';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'ambient.dart';
import 'life_options.dart';
import 'record_growth.dart';
import 'theme_engine.dart';

/// Presentation never receives diary text, photos or coordinates.
class LifeHistory {
  LifeHistory(Map<String, String> dates) : index = RecordIndex.snapshot(dates);
  final RecordIndex index;
  Map<String, int> get years => index.years;
  List<int> get weekdays => index.weekdays;
  DateTime? get first => index.first;
  int get seed => index.seed;
  int get stage => index.stage;
  int get days => index.dayCount;
  bool anniversary(DateTime now) => index.anniversary(now);
  static final empty = LifeHistory({});
}

class LifeData extends InheritedWidget {
  const LifeData(
      {required this.history,
      this.open,
      required this.weather,
      required super.child,
      super.key});
  final LifeHistory history;
  final void Function(String, BuildContext)? open;
  final String weather;
  static LifeData? of(BuildContext c) =>
      c.dependOnInheritedWidgetOfExactType<LifeData>();
  static LifeHistory records(BuildContext c) => LifeScope.of(c).growth
      ? of(c)?.history ?? LifeHistory.empty
      : LifeHistory.empty;
  @override
  bool updateShouldNotify(LifeData old) =>
      old.history != history || old.weather != weather || open != old.open;
}

class LifeHost extends StatefulWidget {
  const LifeHost(
      {required this.dates,
      this.open,
      required this.weather,
      required this.child,
      super.key});
  final Future<Map<String, String>>? dates;
  final Future<String>? weather;
  final void Function(String, BuildContext)? open;
  final Widget child;
  @override
  State<LifeHost> createState() => _LifeHostState();
}

class _LifeHostState extends State<LifeHost> {
  Future<LifeHistory>? records;
  @override
  void initState() {
    super.initState();
    load();
  }

  void load() {
    records = widget.dates?.then(LifeHistory.new);
  }

  @override
  void didUpdateWidget(LifeHost old) {
    super.didUpdateWidget(old);
    if (old.dates != widget.dates) load();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<LifeHistory>(
      future: records,
      builder: (_, history) => FutureBuilder<String>(
          future: widget.weather,
          builder: (_, weather) => LifeData(
              history: history.data ?? LifeHistory.empty,
              open: widget.open,
              weather: weather.data ?? '',
              child: widget.child)));
}

enum SurfaceGrain { paper, linen, wood, chrome, pixel, wash, light }

extension LifeDesign on TodayLayout {
  SurfaceGrain get grain => switch (this) {
        TodayLayout.shelf ||
        TodayLayout.board ||
        TodayLayout.study ||
        TodayLayout.rings ||
        TodayLayout.cabinet =>
          SurfaceGrain.wood,
        TodayLayout.mini ||
        TodayLayout.sketch ||
        TodayLayout.book ||
        TodayLayout.loft =>
          SurfaceGrain.linen,
        TodayLayout.retro || TodayLayout.quest => SurfaceGrain.pixel,
        TodayLayout.ink ||
        TodayLayout.garden ||
        TodayLayout.feed =>
          SurfaceGrain.wash,
        TodayLayout.dashboard ||
        TodayLayout.metrics ||
        TodayLayout.reel ||
        TodayLayout.tear =>
          SurfaceGrain.chrome,
        TodayLayout.soft ||
        TodayLayout.galaxy ||
        TodayLayout.glass ||
        TodayLayout.neon =>
          SurfaceGrain.light,
        _ => SurfaceGrain.paper
      };
  (String, String, IconData) get identity => switch (this) {
        TodayLayout.feed => ('拾年寄语', '我的拾年', Icons.landscape_outlined),
        TodayLayout.newspaper => ('读者来信', '报社资料页', Icons.newspaper),
        TodayLayout.book => ('页边批注', '藏书票', Icons.auto_stories),
        TodayLayout.dashboard => ('灵感速记', '我的工作台', Icons.dashboard_outlined),
        TodayLayout.retro => ('即时通讯', '系统控制面板', Icons.computer),
        TodayLayout.galaxy => ('深空通讯', '星际航行档案', Icons.auto_awesome),
        TodayLayout.rings => ('林间回声', '岁月拓片', Icons.fingerprint),
        TodayLayout.garden => ('树下信箱', '园艺手册', Icons.local_florist_outlined),
        TodayLayout.study => ('桌上信笺', '书房抽屉', Icons.light_outlined),
        TodayLayout.ink => ('山水题跋', '行旅印记', Icons.terrain),
        TodayLayout.glass => ('水下回音', '水光倒影', Icons.bubble_chart_outlined),
        TodayLayout.board => ('墙上回信', '收藏夹', Icons.push_pin_outlined),
        TodayLayout.cabinet => ('归档来函', '个人档案', Icons.inventory_2_outlined),
        TodayLayout.reel => ('放映室留言', '电影收藏档案', Icons.movie_outlined),
        TodayLayout.shelf => ('图书馆咨询台', '个人借阅证', Icons.library_books_outlined),
        TodayLayout.tear => ('台历便笺', '岁时纪念册', Icons.today),
        TodayLayout.metrics => ('观察日志', '记录概览', Icons.query_stats),
        TodayLayout.month => ('月末寄语', '手帐扉页', Icons.date_range),
        TodayLayout.soft => ('轻声说', '云端名片', Icons.cloud_outlined),
        TodayLayout.neon => ('电台来电', '私人频道', Icons.graphic_eq),
        TodayLayout.issue => ('人物访谈', '作者专栏', Icons.menu_book_outlined),
        TodayLayout.quest => ('旅途对话', '角色属性', Icons.flag_outlined),
        TodayLayout.mini => ('瓶中信', '窗边珍藏', Icons.spa_outlined),
        TodayLayout.sketch => ('小兔来信', '绘本主人', Icons.pets),
        TodayLayout.loft => ('阁楼私语', '小楼住户', Icons.home_outlined)
      };
}

/// Paths are reusable unit tiles. No bitmap allocations or offscreen layers.
class GrainPainter extends CustomPainter {
  GrainPainter(this.kind, this.color);
  final SurfaceGrain kind;
  final Color color;
  static final _tiles = <SurfaceGrain, Path>{};
  static Path _make(SurfaceGrain kind) {
    final p = Path(), r = math.Random(kind.index + 19);
    switch (kind) {
      case SurfaceGrain.wood:
        for (int i = 0; i < 16; i++) {
          final y = 8.0 * i;
          p
            ..moveTo(0, y)
            ..cubicTo(26, y, 36, y + 9, 66, y + 3)
            ..quadraticBezierTo(92, y, 128, y);
        }
      case SurfaceGrain.linen:
        for (double i = 0; i < 128; i += 4) {
          p
            ..moveTo(i, 0)
            ..lineTo(i, 128)
            ..moveTo(0, i)
            ..lineTo(128, i);
        }
      case SurfaceGrain.chrome:
        for (int i = 0; i < 38; i++) {
          final x = r.nextDouble() * 64, y = r.nextDouble() * 128;
          p
            ..moveTo(x, y)
            ..lineTo(x + 64, y);
        }
      case SurfaceGrain.pixel:
        for (int i = 0; i < 22; i++) {
          p.addRect(Rect.fromLTWH(r.nextInt(30) * 4, r.nextInt(30) * 4, 3, 3));
        }
      case SurfaceGrain.light:
        for (final x in [18.0, 68.0, 104.0]) {
          p.addArc(
              Rect.fromCircle(
                  center: Offset(x, 118 - x * .7), radius: 11 + x * .09),
              3.6,
              1.8);
        }
      case SurfaceGrain.wash:
      case SurfaceGrain.paper:
        for (int i = 0; i < 100; i++) {
          final x = r.nextDouble() * 124, y = r.nextDouble() * 126;
          p
            ..moveTo(x, y)
            ..relativeLineTo(1 + r.nextDouble() * 3, r.nextDouble() * 2 - 1);
        }
    }
    return p;
  }

  @override
  void paint(Canvas c, Size s) {
    final path = _tiles.putIfAbsent(kind, () => _make(kind));
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..color = color
      ..strokeWidth = .7;
    c.save();
    c.clipRect(Offset.zero & s);
    for (double y = 0; y < s.height; y += 128) {
      c.save();
      c.translate(0, y);
      for (double x = 0; x < s.width; x += 128) {
        c.drawPath(path, pen);
        c.translate(128, 0);
      }
      c.restore();
    }
    c.restore();
  }

  @override
  bool shouldRepaint(GrainPainter old) =>
      kind != old.kind || color != old.color;
}

class SurfaceFinish extends StatelessWidget {
  const SurfaceFinish(
      {required this.child, super.key, this.strength = .055, this.grain});
  final SurfaceGrain? grain;
  final Widget child;
  final double strength;
  @override
  Widget build(BuildContext context) {
    final kind = grain ?? ThemeLayout.of(context).today.grain;
    final color = Theme.of(context).colorScheme.onSurface;
    return Stack(children: [
      child,
      Positioned.fill(
          child: IgnorePointer(
              child: RepaintBoundary(
                  child: CustomPaint(
                      painter: GrainPainter(
                          kind,
                          color.withValues(
                              alpha: strength *
                                  LifeScope.of(context).density /
                                  2))))))
    ]);
  }
}

class LifeEnvironment {
  LifeEnvironment(this.options, this.records, this.weather, DateTime date)
      : now = options.clock(date),
        season = options.seasonAt(date);
  factory LifeEnvironment.of(BuildContext context) => LifeEnvironment(
      LifeScope.of(context),
      LifeData.records(context),
      LifeData.of(context)?.weather ?? '',
      DateTime.now());
  final LifeOptions options;
  final LifeHistory records;
  final String weather;
  final DateTime now;
  final LifeSeason season;
  bool get night => now.hour < 6 || now.hour >= 19;
  bool get rain => options.weather && weather.contains('雨');
  bool get snow => options.weather && weather.contains('雪');
  Color get seasonColor => const [
        Colors.transparent,
        Color(0xffffb3c5),
        Color(0xff70bca2),
        Color(0xffeba253),
        Color(0xff9ecdfb)
      ][season.index];
  double wind(double t) {
    final swell = math.pow(.5 + .5 * math.sin(.46 * t + records.seed % 17), 4);
    return (.18 + .82 * swell) * math.sin(t * 1.8) + .14 * math.sin(t * 3.3);
  }

  double event(double t) => options.surprises
      ? (t + records.seed % 9) %
          (options.motion == LifeMotion.immersive ? 17 : 34) /
          9
      : 2;
}

class WeatherLayer extends StatelessWidget {
  const WeatherLayer({super.key});
  @override
  Widget build(BuildContext context) {
    final e = LifeEnvironment.of(context);
    if (!e.rain && !e.snow) return const SizedBox.shrink();
    return AmbientPaint((c, s, t) {
      final pen = Paint()
        ..color = Colors.white.withValues(alpha: .5)
        ..strokeWidth = 1.3
        ..strokeCap = StrokeCap.round;
      for (int i = 0; i < 10 * e.options.density; i++) {
        final phase = (t * (e.snow ? .085 : .34) + i * .618) % 1;
        final p = Offset((i * .367 % 1) * s.width + e.wind(t + i * .1) * 6,
            phase * (s.height + 24) - 12);
        if (e.snow) {
          c.drawCircle(p, 1 + i % 3 * .55, pen);
        } else {
          c.drawLine(p, p + const Offset(-2, 9), pen);
        }
      }
    }, interval: const Duration(milliseconds: 66));
  }
}

/// Bounded to a dozen months. A long history costs no extra per-frame work.
class LifeTimeline extends StatefulWidget {
  const LifeTimeline({super.key});
  @override
  State<LifeTimeline> createState() => _LifeTimelineState();
}

class _LifeTimelineState extends State<LifeTimeline> {
  String? selected;
  Future<void> browse(String year, int month) async {
    final owner = LifeData.of(context);
    final open = owner?.open;
    if (open == null) return;
    final key = '$year-${month.toString().padLeft(2, "0")}';
    final dates = owner!.history.index.byMonth[key];
    if (dates == null) return;
    final rows = [
      for (final day in (dates.keys.toList()..sort()))
        for (final (i, id) in dates[day]!.indexed) (id, day, i + 1)
    ];
    final symbol = ThemeLayout.of(context).today.identity.$3;
    final id = await showModalBottomSheet<String>(
        context: context,
        showDragHandle: true,
        builder: (ctx) => ListView.builder(
            shrinkWrap: true,
            itemCount: rows.length,
            itemBuilder: (_, i) => ListTile(
                leading: Icon(symbol),
                title: Text('${rows[i].$2} · 第 ${rows[i].$3} 篇'),
                onTap: () => Navigator.pop(ctx, rows[i].$1))));
    if (id != null && mounted) open(id, context);
  }

  @override
  Widget build(BuildContext context) {
    final data = LifeData.records(context);
    if (data.days == 0) return const SizedBox.shrink();
    final now = DateTime.now();
    final year =
        data.years.containsKey(selected) ? selected! : data.years.keys.last;
    final days = data.years[year]!;
    final series = <int>[];
    var entries = 0;
    for (int i = 1; i <= 12; i++) {
      final daysInMonth =
          data.index.byMonth['$year-${i.toString().padLeft(2, "0")}'];
      series.add(daysInMonth?.length ?? 0);
      if (daysInMonth != null) {
        for (final ids in daysInMonth.values) {
          entries += ids.length;
        }
      }
    }
    final months = series.where((n) => n > 0).length;
    final kind = ThemeLayout.of(context).today;
    final weekday =
        '一二三四五六日'[data.weekdays.indexOf(data.weekdays.reduce(math.max))];
    final title = switch (kind) {
      TodayLayout.feed => '山海拾光 · ${data.years.length} 年',
      TodayLayout.newspaper => '合订本 · $days 期',
      TodayLayout.book => '年度书页 · $entries 页',
      TodayLayout.dashboard => '常写于周$weekday · $days 天',
      TodayLayout.retro => '$year / $months 个文件夹',
      TodayLayout.galaxy => '星系 · $days 颗星',
      TodayLayout.rings => '年轮 · $days 道刻痕',
      TodayLayout.garden => '花期 · $days 朵花',
      TodayLayout.study => '年度藏书 · $months 册',
      TodayLayout.ink => '山水长卷 · $months 段',
      TodayLayout.glass => '水光 · $days 滴',
      TodayLayout.board => '时光墙 · $entries 张便笺',
      TodayLayout.cabinet => '年度归档 · $months 卷',
      TodayLayout.reel => '年度影集 · $months 卷',
      TodayLayout.shelf => '书架 · $months 册',
      TodayLayout.tear => '撕下的日子 · $days 页',
      TodayLayout.metrics => '最常在周${weekday}记录',
      TodayLayout.month => '手帐 · $days 枚印章',
      TodayLayout.soft => '云迹 · $months 个月',
      TodayLayout.neon => 'FM $year · $entries 次发声',
      TodayLayout.issue => '年度特刊 · $months 期',
      TodayLayout.quest => '足迹 · $days 站',
      TodayLayout.mini => '生长日记 · $days 天',
      TodayLayout.sketch => '小兔的书单 · $months 册',
      TodayLayout.loft => '小楼灯火 · $days 夜'
    };
    final colors = Theme.of(context).colorScheme;
    return Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 8),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                    data.anniversary(now)
                        ? '记录 ${now.year - data.first!.year} 周年 · $title'
                        : title,
                    style: Theme.of(context).textTheme.titleSmall),
                if (data.years.length == 1)
                  Text(year)
                else
                  DropdownButton<String>(
                      value: year,
                      isDense: true,
                      items: [
                        for (final y in data.years.keys)
                          DropdownMenuItem(value: y, child: Text(y))
                      ],
                      onChanged: (y) => setState(() => selected = y))
              ]),
          const SizedBox(height: 10),
          Stack(children: [
            RepaintBoundary(
                child: CustomPaint(
                    size: const Size(double.infinity, 48),
                    painter: _YearFrieze(kind, series, colors.primary,
                        colors.tertiary, data.seed))),
            Positioned.fill(
                child: Row(children: [
              for (final (i, n) in series.indexed)
                Expanded(
                    child: Semantics(
                        label: '${i + 1}月记录$n天',
                        child: n == 0 || LifeData.of(context)?.open == null
                            ? const SizedBox.expand()
                            : InkWell(
                                onTap: () => browse(year, i + 1),
                                child: const SizedBox.expand())))
            ]))
          ]),
          Wrap(alignment: WrapAlignment.spaceBetween, children: [
            for (final m in ['1 月', '累计 ${data.days} 天', '12 月'])
              Text(m, style: Theme.of(context).textTheme.labelSmall)
          ])
        ]));
  }
}

class _YearFrieze extends CustomPainter {
  _YearFrieze(this.kind, this.days, this.a, this.b, this.seed);
  final TodayLayout kind;
  final List<int> days;
  final Color a, b;
  final int seed;
  @override
  void paint(Canvas c, Size s) {
    final p = Paint()..strokeCap = StrokeCap.round;
    final step = s.width / 12;
    final r = math.min(step * .39, 17.0);
    Offset? previous;
    for (final (i, n) in days.indexed) {
      final x = (i + .5) * step, h = 9 + n.toDouble(), y = 44 - h;
      final color = Color.lerp(a, b, ((seed + i * 37) % 100) / 100)!;
      p
        ..color = color
        ..strokeWidth = 1.6
        ..style = PaintingStyle.fill;
      if (n == 0) {
        c.drawCircle(Offset(x, 42), 1.75, p..color = a.withValues(alpha: .26));
        continue;
      }
      switch (kind) {
        case TodayLayout.ink:
        case TodayLayout.feed:
          final path = Path()
            ..moveTo(x - step, 44)
            ..quadraticBezierTo(x - 3, y - 5, x + 3, y + 1)
            ..lineTo(x + step, 44)
            ..close();
          c.drawPath(path, p..color = color.withValues(alpha: .65));
        case TodayLayout.quest:
        case TodayLayout.galaxy:
        case TodayLayout.metrics:
          final point = Offset(x, y + 4);
          if (previous != null)
            c.drawLine(
                previous, point, p..color = color.withValues(alpha: .48));
          c.drawCircle(point, 3 + n * .065, p..color = color);
          if (kind == TodayLayout.quest) {
            c.drawLine(point, point + const Offset(0, -7), p);
          }
          previous = point;
        case TodayLayout.rings:
        case TodayLayout.glass:
        case TodayLayout.soft:
          final center = Offset(x, 41 - r);
          for (int j = 0; j < 1 + n ~/ 10; j++) {
            c.drawCircle(
                center, r * (1 - j * .23), p..style = PaintingStyle.stroke);
          }
        case TodayLayout.garden:
        case TodayLayout.mini:
          c.drawLine(Offset(x, 44), Offset(x, y + 5), p);
          for (int k = 0; k < 5; k++) {
            c.drawCircle(
                Offset(x, y + 5) + Offset.fromDirection(i + k * 1.257, 4),
                3,
                p);
          }
          c.drawCircle(Offset(x, y + 5), 2, p..color = const Color(0xffffcd68));
        case TodayLayout.neon:
        case TodayLayout.dashboard:
          for (int k = 0; k < 3; k++) {
            final dx = x + (k - 1) * r * .6;
            c.drawLine(Offset(dx, 43), Offset(dx, y + (k - 1).abs() * 6),
                p..strokeWidth = 3);
          }
        case TodayLayout.loft:
        case TodayLayout.retro:
        case TodayLayout.cabinet:
          c.drawRect(Rect.fromLTWH(x - r, y, 2 * r, h), p);
          for (int j = 0; j < h ~/ 8; j++) {
            c.drawRect(Rect.fromLTWH(x - 3, 38 - j * 8, 6, 3),
                p..color = const Color(0xffffdf91));
          }
        default:
          c.drawRRect(
              RRect.fromRectAndRadius(
                  Rect.fromLTWH(x - r, y, r * 2, h), const Radius.circular(2)),
              p);
          c.drawLine(Offset(x - r * .72, y + 4), Offset(x + r * .72, y + 4),
              p..color = const Color(0xbbfff0bb));
          if (kind == TodayLayout.reel || kind == TodayLayout.board) {
            c.drawRect(Rect.fromLTWH(x - r * .6, y + 6, r * 1.2, h - 8), p);
          }
      }
    }
  }

  @override
  bool shouldRepaint(_YearFrieze old) =>
      kind != old.kind ||
      old.a != a ||
      old.b != b ||
      seed != old.seed ||
      !listEquals(days, old.days);
}

class LifeProfileHeading extends StatelessWidget {
  const LifeProfileHeading({super.key});
  @override
  Widget build(BuildContext context) {
    final layout = ThemeLayout.of(context);
    final identity = layout.today.identity;
    final theme = Theme.of(context);
    return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: LayoutBuilder(builder: (context, constraints) {
          return Row(children: [
            Icon(identity.$3, size: 20, color: theme.colorScheme.primary),
            const SizedBox(width: 10),
            ConstrainedBox(
                constraints:
                    BoxConstraints(maxWidth: constraints.maxWidth * .7),
                child: Text(identity.$2, style: theme.textTheme.titleMedium)),
            const SizedBox(width: 12),
            const Expanded(child: Divider())
          ]);
        }));
  }
}

enum LifeAction { saved, restored, removed, analysis }

/// A single non-modal signal. It can outlive an editor route but never receives taps.
class LifePulse {
  static final _entries = Expando<OverlayEntry>();
  static void show(BuildContext context, LifeAction action) {
    if (!context.mounted ||
        MediaQuery.disableAnimationsOf(context) ||
        LifeScope.of(context).motion == LifeMotion.still ||
        !(context.getInheritedWidgetOfExactType<AmbientScope>()?.enabled ??
            true)) return;
    final layout = ThemeLayout.of(context);
    final overlay = Overlay.maybeOf(context);
    if (overlay == null || layout.motion == MotionStyle.still) return;
    final kind = layout.today;
    final icon = switch (action) {
      LifeAction.analysis => Icons.mark_email_unread_outlined,
      LifeAction.removed => Icons.inventory_2_outlined,
      _ => kind.identity.$3
    };
    final color = Theme.of(context).colorScheme;
    final stamp =
        kind.grain == SurfaceGrain.paper || kind.grain == SurfaceGrain.linen;
    _entries[overlay]?.remove();
    _entries[overlay]?.dispose();
    late OverlayEntry entry;
    entry = OverlayEntry(
        builder: (ctx) => Positioned(
            top: MediaQuery.paddingOf(ctx).top + 18,
            left: 0,
            right: 0,
            child: IgnorePointer(
                child: Center(
                    child: TweenAnimationBuilder<double>(
                        tween: Tween(begin: 0, end: 1),
                        duration: const Duration(milliseconds: 680),
                        onEnd: () {
                          if (_entries[overlay] == entry) {
                            _entries[overlay] = null;
                            entry.remove();
                            entry.dispose();
                          }
                        },
                        builder: (_, v, child) => Opacity(
                            opacity: math.min(1, math.min(v * 8, (1 - v) * 4)),
                            child: Transform.translate(
                                offset: Offset(
                                    0,
                                    action == LifeAction.removed
                                        ? v * 27
                                        : -12 * v),
                                child: Transform.rotate(
                                    angle: stamp ? -.17 : (v - 1) * .48,
                                    child: Transform.scale(
                                        scale: stamp
                                            ? 1 + .45 * math.exp(-10 * v)
                                            : .55 +
                                                Curves.easeOutBack.transform(v) *
                                                    .5,
                                        child: child)))),
                        child: DecoratedBox(
                            decoration: BoxDecoration(
                                color: color.primary,
                                shape: BoxShape.circle,
                                border: Border.all(color: color.onPrimary, width: 2),
                                boxShadow: const [
                                  BoxShadow(
                                      color: Colors.black26, blurRadius: 7)
                                ]),
                            child: Padding(
                                padding: const EdgeInsets.all(11),
                                child: Icon(icon,
                                    color: color.onPrimary, size: 27))))))));
    _entries[overlay] = entry;
    overlay.insert(entry);
  }
}

/// The first visit of the local day brings a brief wash of light. Keep the
/// child at the same element position when changing motion preferences.
class LifeArrival extends StatelessWidget {
  const LifeArrival({required this.day, required this.child, super.key});
  final DateTime? day;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final date = day;
    final options = LifeScope.of(context);
    final enabled = date != null &&
        options.motion != LifeMotion.still &&
        !MediaQuery.disableAnimationsOf(context) &&
        ThemeLayout.of(context).motion != MotionStyle.still &&
        (context.dependOnInheritedWidgetOfExactType<AmbientScope>()?.enabled ??
            true);
    final tint = Theme.of(context).colorScheme.primary;
    return Stack(fit: StackFit.expand, children: [
      child,
      if (enabled)
        Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 94,
            child: IgnorePointer(
                child: RepaintBoundary(
                    child: TweenAnimationBuilder<double>(
                        key: ValueKey(date),
                        duration: const Duration(milliseconds: 1250),
                        tween: Tween(begin: 0, end: 1),
                        builder: (_, v, __) {
                          if (v == 1) return const SizedBox.shrink();
                          final hour = options.clock(date).hour;
                          final hue = hour < 6 || hour >= 19
                              ? const Color(0xff96cfff)
                              : const Color(0xffffcb76);
                          return DecoratedBox(
                              decoration: BoxDecoration(
                                  gradient: RadialGradient(
                                      center: Alignment(-1.3 + v * 2.6, -.15),
                                      radius: 1.35,
                                      colors: [
                                Color.lerp(tint, hue, .72)!.withValues(
                                    alpha: .18 * math.sin(v * math.pi)),
                                Colors.transparent
                              ])));
                        }))))
    ]);
  }
}
