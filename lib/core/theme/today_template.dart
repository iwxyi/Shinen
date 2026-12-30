import 'dart:math' as math;
import 'dart:ui' as ui;
import 'theme_tabs.dart';
import 'package:flutter/material.dart';
import 'memory_cards.dart';

import 'app_theme.dart';
import 'scene_paper.dart';
import 'theme_engine.dart';
import 'memory_atlas.dart';
import 'ambient.dart';
import 'life_scene.dart';
import 'ink_river.dart';
import 'life_options.dart';
import 'record_growth.dart';

part 'today_layouts.dart';
part 'flagship.dart';
part 'study_shelf.dart';
part 'collection.dart';
part 'illustrations.dart';

/// Presentation-only values. No repository or diary entity crosses this boundary.
class TodayStory {
  const TodayStory(
      {required this.id,
      this.title,
      required this.excerpt,
      this.color,
      this.photo,
      required this.open});
  final String id;
  final String? title;
  final String excerpt;
  final Widget? photo;
  final Color? color;
  final ValueChanged<BuildContext> open;
}

class TodayModules {
  const TodayModules(
      {required this.date,
      this.mark,
      required this.stories,
      required this.loading,
      required this.write,
      required this.search,
      required this.progress,
      required this.queue,
      required this.summary,
      required this.memories,
      this.dates,
      this.weather,
      this.openMemory,
      this.desk = const DeskLayout(),
      this.saveDesk});
  final Future<Map<String, String>>? dates;
  final Future<String>? weather;
  final OpenMemory? openMemory;
  final DeskLayout desk;
  final ValueChanged<DeskLayout>? saveDesk;
  final Widget date, progress, queue, summary, memories;
  final Widget? mark;

  Widget get markedDate => mark == null ? date : Row(
    mainAxisSize: MainAxisSize.min,
    children: [mark!, const SizedBox(width: 4), Flexible(child: date)],
  );
  final List<TodayStory> stories;
  final bool loading;
  final ValueChanged<BuildContext> write;
  final VoidCallback search;
}

class TodayTemplate extends StatelessWidget {
  const TodayTemplate(this.modules, {super.key});
  final TodayModules modules;

  @override
  Widget build(BuildContext context) {
    return LifeHost(
        dates: modules.dates,
        open: modules.openMemory,
        weather: modules.weather,
        child: Builder(builder: _page));
  }

  Widget _page(BuildContext context) {
    final layout = ThemeLayout.of(context).today;
    if (layout == TodayLayout.feed) return _Feed(modules);
    final book = layout == TodayLayout.book;
    final style = ThemeLayout.of(context).style;
    return LayoutBuilder(builder: (context, constraints) {
      final narrow = constraints.maxWidth < 600;
      final short = MediaQuery.sizeOf(context).height <= 420;
      final inline = (short || !narrow) &&
          !const {TodayLayout.book, TodayLayout.newspaper, TodayLayout.retro}
              .contains(layout);
      final fixedCompose = narrow && MediaQuery.sizeOf(context).height >= 540;
      final compose = Builder(
          builder: (origin) => FilledButton.icon(
              onPressed: () => modules.write(origin),
              icon: const Icon(Icons.edit_outlined),
              label: const Text('写日记')));
      return Scaffold(
        body: _Backdrop(SafeArea(child: LayoutBuilder(builder: (context, box) {
          final wide = box.maxWidth >= 760 &&
              MediaQuery.textScalerOf(context).scale(16) <= 21;
          return _InlineCompose(
              enabled: inline,
              child: SurfaceFinish(
                  strength: .025,
                  child: ListView(
                    key: PageStorageKey('today-${layout.name}'),
                    padding: EdgeInsets.fromLTRB(wide ? 28 : 14, 6,
                        wide ? 28 : 14, inline || fixedCompose ? 20 : 96),
                    children: [
                      PageAccent(layout,
                          child: _Entrance(
                              style,
                              switch (layout) {
                                TodayLayout.ink ||
                                TodayLayout.glass ||
                                TodayLayout.study =>
                                  _Studio(modules, wide),
                                TodayLayout.book => _Book(modules, wide: wide),
                                TodayLayout.newspaper =>
                                  _Newspaper(modules, wide: wide),
                                TodayLayout.dashboard =>
                                  _Dashboard(modules, wide: wide),
                                TodayLayout.retro =>
                                  _Retro(modules, wide: wide),
                                TodayLayout.galaxy ||
                                TodayLayout.rings ||
                                TodayLayout.garden =>
                                  _World(modules, wide: wide, layout: layout),
                                TodayLayout.feed => _Feed(modules),
                                _ => _Collection(modules, layout, wide,
                                    key: ValueKey(layout)),
                              })),
                      if (layout != TodayLayout.retro) const LifeTimeline(),
                    ],
                  )));
        }))),
        bottomNavigationBar: fixedCompose
            ? SafeArea(
                top: false,
                child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 4, 14, 6),
                    child: compose))
            : null,
        floatingActionButton: inline || fixedCompose
            ? null
            : short
                ? Builder(
                    builder: (origin) => FloatingActionButton.small(
                        tooltip: '写日记',
                        onPressed: () => modules.write(origin),
                        child: const Icon(Icons.edit_outlined)))
                : Builder(
                    builder: (origin) => FloatingActionButton.extended(
                        onPressed: () => modules.write(origin),
                        icon: Icon(book ? Icons.edit_outlined : Icons.post_add),
                        label: const Text('写日记'))),
      );
    });
  }
}

class _Newspaper extends StatelessWidget {
  const _Newspaper(this.data, {required this.wide});
  final TodayModules data;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ink = theme.colorScheme.onSurface;
    final main =
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (data.stories.isEmpty)
        _BlankPage(data)
      else ...[
        Row(children: [
          Text('今日头条',
              style: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.bold, letterSpacing: 3, color: ink)),
          const SizedBox(width: 12),
          Expanded(
              child: Divider(color: theme.shinenColors.accent, thickness: 2)),
        ]),
        const SizedBox(height: 8),
        for (final (i, story) in data.stories.indexed) ...[
          if (i > 0) Divider(height: 28, color: ink.withValues(alpha: .35)),
          _Story(story, key: ValueKey(story.id), lead: i == 0),
        ],
      ],
    ]);
    final side =
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      data.progress,
      data.memories,
      data.queue,
      const SizedBox(height: 12),
      data.summary,
    ]);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        if (data.mark != null) ...[data.mark!, const SizedBox(width: 6)],
        Expanded(
            child: Align(
                alignment: Alignment.centerLeft,
                child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                        const bool.fromEnvironment('THEME_BLIND')
                            ? '本日头版'
                            : '人生日报',
                        style: theme.textTheme.titleLarge?.copyWith(
                            fontSize: wide ? 52 : 36,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 8))))),
        if (wide) Flexible(child: data.date),
        IconButton(
            tooltip: '搜索',
            icon: const Icon(Icons.search),
            onPressed: data.search),
      ]),
      if (!wide)
        Padding(padding: const EdgeInsets.only(top: 8), child: data.date),
      const SizedBox(height: 12),
      Divider(thickness: 3, height: 4, color: ink),
      Divider(height: 5, color: ink),
      const SizedBox(height: 16),
      Wrap(alignment: WrapAlignment.spaceBetween, children: [
        Text('本日刊  ·  ${data.stories.length} 篇',
            style: theme.textTheme.labelMedium),
        Text(
            LifeData.records(context).anniversary(DateTime.now())
                ? '周年特刊'
                : LifeData.records(context).days > 0
                    ? 'NO.  ${LifeData.records(context).days.toString().padLeft(4, "0")}'
                    : 'LIFE   /   DAILY',
            style: theme.textTheme.labelSmall?.copyWith(letterSpacing: 2))
      ]),
      Divider(color: ink),
      const SizedBox(height: 10),
      if (wide)
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
              flex: 3,
              child: Padding(
                  padding: const EdgeInsets.only(right: 24), child: main)),
          Expanded(
              flex: 2,
              child: Container(
                  padding: const EdgeInsets.only(left: 18),
                  decoration: BoxDecoration(
                      border: Border(
                          left: BorderSide(color: ink.withValues(alpha: .4)))),
                  child: side)),
        ])
      else ...[main, Divider(height: 32, color: ink), side],
    ]);
  }
}

class _InlineCompose extends InheritedWidget {
  const _InlineCompose({required this.enabled, required super.child});
  final bool enabled;
  @override
  bool updateShouldNotify(_InlineCompose old) => enabled != old.enabled;
}

class _BlankPage extends StatelessWidget {
  const _BlankPage(this.data);
  final TodayModules data;

  @override
  Widget build(BuildContext context) {
    if (data.loading) return const LinearProgressIndicator();
    return InkWell(
        onTap: () => data.write(context),
        child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 36),
            child: Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Icon(ThemeLayout.of(context).today.identity.$3,
                      color: Theme.of(context).colorScheme.primary, size: 28),
                  Text('写下今天的第一篇',
                      style: Theme.of(context).textTheme.titleLarge)
                ])));
  }
}

class _Story extends StatelessWidget {
  const _Story(this.story, {super.key, this.lead = false, this.book = false});
  final TodayStory story;
  final bool lead, book;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final compact = ThemeLayout.of(context).today == TodayLayout.retro &&
        MediaQuery.sizeOf(context).width < 360;
    final hasTitle = story.title?.trim().isNotEmpty == true;
    final headline = theme.textTheme.titleLarge?.copyWith(
        fontSize: lead ? 30 : 22, height: 1.35, fontWeight: FontWeight.w700);
    return Material(
        color: story.color ?? Colors.transparent,
        child: InkWell(
            onTap: () => story.open(context),
            child: Padding(
              padding: EdgeInsets.all(story.color == null ? 4 : 12),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (story.photo != null &&
                        ThemeLayout.of(context).today == TodayLayout.board)
                      story.photo!,
                    if (hasTitle) ...[
                      Text(story.title!,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: headline),
                      const SizedBox(height: 12),
                    ],
                    Text(
                        story.excerpt.trim().isEmpty && !hasTitle
                            ? '查看日记'
                            : story.excerpt,
                        maxLines: compact
                            ? 2
                            : book
                                ? 12
                                : lead
                                    ? 9
                                    : 4,
                        overflow: TextOverflow.ellipsis,
                        style: lead && !hasTitle
                            ? headline
                            : theme.textTheme.bodyLarge
                                ?.copyWith(height: book ? 2 : 1.75)),
                  ]),
            )));
  }
}

class _Book extends StatefulWidget {
  const _Book(this.data, {required this.wide});
  final TodayModules data;
  final bool wide;

  @override
  State<_Book> createState() => _BookState();
}

class _BookState extends State<_Book> {
  String? _selected;
  int _direction = 1;

  @override
  void didUpdateWidget(_Book oldWidget) {
    super.didUpdateWidget(oldWidget);
    final items = widget.data.stories;
    if (items.isEmpty ||
        oldWidget.data.stories.firstOrNull?.id != items.first.id ||
        !items.any((item) => item.id == _selected)) {
      _selected = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final items = data.stories;
    final index =
        items.indexWhere((s) => s.id == _selected).clamp(0, items.length);
    final theme = Theme.of(context);
    final ink = theme.colorScheme.primary;
    final wide = widget.wide;
    void turn(int delta) {
      final next = index + delta;
      if (next < 0 || next >= items.length) return;
      setState(() {
        _direction = delta;
        _selected = items[next].id;
      });
    }

    final header = Row(children: [
      Expanded(child: data.markedDate),
      IconButton(
          tooltip: '搜索',
          onPressed: data.search,
          icon: const Icon(Icons.search)),
    ]);
    final notes =
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (wide) ...[header, const SizedBox(height: 26)],
      data.progress,
      data.memories,
      data.summary,
    ]);
    final page =
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (!wide) ...[header, const SizedBox(height: 12)],
      if (items.isEmpty)
        _BlankPage(data)
      else ...[
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          IconButton(
              tooltip: '上一页',
              onPressed: index > 0 ? () => turn(-1) : null,
              icon: const Icon(Icons.chevron_left)),
          Flexible(
              child: Text('${index + 1} / ${items.length}',
                  style: theme.textTheme.titleMedium?.copyWith(color: ink))),
          IconButton(
              tooltip: '下一页',
              onPressed: index + 1 < items.length ? () => turn(1) : null,
              icon: const Icon(Icons.chevron_right)),
        ]),
        const SizedBox(height: 10),
        GestureDetector(
          onHorizontalDragEnd: !ThemeLayout.of(context).style.swipe
              ? null
              : (details) {
                  final velocity = details.primaryVelocity ?? 0;
                  if (velocity.abs() > 160) turn(velocity < 0 ? 1 : -1);
                },
          child: ClipRect(
              child: AnimatedSwitcher(
            duration: ThemeLayout.of(context).motion == MotionStyle.still
                ? Duration.zero
                : ThemeLayout.of(context).style.duration(context, 500),
            transitionBuilder: (child, animation) => AnimatedBuilder(
                animation: animation,
                child: child,
                builder: (_, sheet) {
                  final t = 1 - animation.value;
                  final leaving = animation.status == AnimationStatus.reverse;
                  final yaw = leaving ? _direction : -_direction;
                  return Transform(
                      alignment: yaw > 0
                          ? Alignment.centerLeft
                          : Alignment.centerRight,
                      transform: Matrix4.identity()
                        ..setEntry(3, 2, .0008)
                        ..rotateY(yaw * t * 1.52),
                      child: Opacity(
                          opacity: (animation.value * 3).clamp(0, 1).toDouble(),
                          child: DecoratedBox(
                              position: DecorationPosition.foreground,
                              decoration: BoxDecoration(
                                  gradient: LinearGradient(colors: [
                                Colors.black.withValues(alpha: t * .25),
                                Colors.transparent
                              ])),
                              child: ColoredBox(
                                  color: theme.colorScheme.surface,
                                  child: sheet!))));
                }),
            child: _Story(items[index],
                key: ValueKey(items[index].id), book: true),
          )),
        ),
      ],
      const SizedBox(height: 24),
      data.queue,
    ]);
    final spine = theme.colorScheme.onSurface.withValues(alpha: .12);
    return Container(
      key: ValueKey(wide ? 'book-spread' : 'book-single'),
      constraints: BoxConstraints(minHeight: wide ? 342 : 0),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: theme.colorScheme.outline),
        boxShadow: [
          BoxShadow(
              color: ink,
              offset: Offset(0, 6 + LifeData.records(context).stage * .4),
              spreadRadius: 2),
          BoxShadow(
              color: theme.colorScheme.outline, offset: const Offset(0, 6)),
          BoxShadow(
              color: theme.colorScheme.surface, offset: const Offset(0, 4)),
          BoxShadow(
              color: theme.colorScheme.outline, offset: const Offset(0, 2)),
        ],
      ),
      child: Stack(children: [
        Positioned.fill(
            child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: CustomPaint(
                    painter: _RuledPaper(ink.withValues(alpha: .075))))),
        Positioned.fill(
            child: IgnorePointer(
                child: Align(
                    alignment: wide ? Alignment.center : Alignment.centerLeft,
                    child: Container(
                        width: wide ? 26 : 10,
                        decoration: BoxDecoration(
                            gradient: LinearGradient(colors: [
                          Colors.transparent,
                          spine,
                          Colors.transparent
                        ])))))),
        Padding(
            padding: wide
                ? const EdgeInsets.all(26)
                : const EdgeInsets.fromLTRB(18, 18, 12, 18),
            child: wide
                ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(child: notes),
                    const SizedBox(width: 52),
                    Expanded(child: page),
                  ])
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                        page,
                        const Divider(height: 36),
                        notes,
                      ])),
      ]),
    );
  }
}

class _RuledPaper extends CustomPainter {
  const _RuledPaper(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()..color = color;
    for (double y = 32; y < size.height; y += 32) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), pen);
    }
  }

  @override
  bool shouldRepaint(_RuledPaper old) => old.color != color;
}

class _Feed extends StatelessWidget {
  const _Feed(this.data);
  final TodayModules data;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scene = ThemeLayout.of(context).backdrop ?? theme.shinenColors.scene;
    final living = LivingPaper.supports(scene);
    final page = Scaffold(
      backgroundColor: living ? Colors.transparent : null,
      appBar: AppBar(
        backgroundColor: living ? Colors.transparent : null,
        scrolledUnderElevation: living ? 0 : null,
        toolbarHeight: SceneDate.toolbarHeight(context),
        flexibleSpace: living
            ? null
            : const ScenePaper(header: true, child: SizedBox.expand()),
        titleSpacing: Theme.of(context).shinenColors.scene.inset,
        actionsPadding: const EdgeInsets.only(right: 12),
        centerTitle: false,
        title: Padding(
          // Reserve the right-hand illustration without increasing bar height.
          padding: EdgeInsets.only(right: switch (scene) {
            ThemeScene.rain || ThemeScene.blueprint || ThemeScene.garden ||
            ThemeScene.frost => 46,
            _ => 0,
          }),
          child: data.markedDate,
        ),
        actions: [
          IconButton(
            tooltip: '搜索',
            onPressed: data.search,
            icon: const Icon(Icons.search),
          ),
        ],
      ),
      floatingActionButton: Builder(
        builder: (button) => FloatingActionButton(
          onPressed: () => data.write(button),
          child: const Icon(Icons.add),
        ),
      ),
      body: ScenePaper(
          child: ListView(
        key: const PageStorageKey('today-feed'),
        padding: EdgeInsets.all(Theme.of(context).shinenColors.scene.inset),
        children: [
          if (data.stories.isEmpty && !data.loading)
            TodayCard(
              onTap: data.write,
              child: Row(
                children: [
                  const Icon(Icons.edit_outlined),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '写日记',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                ],
              ),
            )
          else
            for (final entry in data.stories) ...[
              _DiaryPreviewCard(
                key: ValueKey(entry.id),
                entry: entry,
              ),
              const SizedBox(height: 10),
            ],
          const SizedBox(height: 12),
          data.queue,
          const SizedBox(height: 12),
          data.progress,
          data.summary,
          data.memories,
          const LifeTimeline(),
          const SizedBox(height: 64),
        ],
      )),
    );
    return living ? LivingPaper(scene: scene, child: page) : page;
  }
}

class _DiaryPreviewCard extends StatelessWidget {
  const _DiaryPreviewCard({super.key, required this.entry});

  final TodayStory entry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = entry.title;
    return TodayCard(
      color: entry.color,
      onTap: entry.open,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null) ...[
            Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 8),
          ],
          Text(
            entry.excerpt,
            maxLines: 5,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: title == null
                  ? theme.colorScheme.onSurface
                  : theme.colorScheme.onSurfaceVariant,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}

class TodayCard extends StatelessWidget {
  const TodayCard({super.key, required this.child, this.onTap, this.color});

  final Widget child;
  final ValueChanged<BuildContext>? onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final shinen = theme.shinenColors;
    return Card(
      elevation: theme.cardTheme.elevation ?? 0,
      color: color ??
          (LivingPaper.supports(shinen.scene)
              ? (theme.cardTheme.color ?? theme.colorScheme.surface)
                  .withValues(alpha: .91)
              : theme.cardTheme.color),
      clipBehavior: Clip.antiAlias,
      shape: theme.cardTheme.shape ??
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(shinen.cardRadius),
            side: shinen.cardBorderSide(theme.colorScheme.outline),
          ),
      child: InkWell(
        borderRadius: BorderRadius.circular(shinen.cardRadius),
        onTap: onTap == null ? null : () => onTap!(context),
        child: Padding(
            padding:
                EdgeInsets.all(shinen.scene == ThemeScene.blueprint ? 12 : 18),
            child: child),
      ),
    );
  }
}
