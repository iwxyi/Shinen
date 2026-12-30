part of 'today_template.dart';

extension _Blocks on TodayModules {
  Widget get pages => stories.isEmpty
      ? _BlankPage(this)
      : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final story in stories) ...[
            _Story(story, key: ValueKey(story.id)),
            const SizedBox(height: 10),
          ],
        ]);
  Widget get toolbar => Row(children: [
        Expanded(child: markedDate),
        IconButton(
            tooltip: '搜索', onPressed: search, icon: const Icon(Icons.search)),
        Builder(
            builder: (context) => context
                        .dependOnInheritedWidgetOfExactType<_InlineCompose>()
                        ?.enabled ==
                    true
                ? IconButton.filled(
                    tooltip: '写日记',
                    onPressed: () => write(context),
                    icon: const Icon(Icons.edit_outlined))
                : const SizedBox.shrink()),
      ]);
  Widget block(DeskModule id) => switch (id) {
        DeskModule.entries => pages,
        DeskModule.progress => progress,
        DeskModule.memories => memories,
        DeskModule.queue => queue,
        DeskModule.summary => summary,
      };
}

extension _DeskLabel on DeskModule {
  String get label => switch (this) {
        DeskModule.entries => '今日日记',
        DeskModule.progress => '时光刻度',
        DeskModule.memories => '往日回忆',
        DeskModule.queue => '整理进度',
        DeskModule.summary => '阶段总结',
      };
}

class _Dashboard extends StatefulWidget {
  const _Dashboard(this.data, {required this.wide});
  final TodayModules data;
  final bool wide;
  @override
  State<_Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<_Dashboard> {
  DeskLayout? _draft;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final data = widget.data;
    final layout = _draft ?? data.desk;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      data.toolbar,
      const SizedBox(height: 12),
      Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('自由桌面', style: theme.textTheme.headlineSmall),
            if (_draft == null)
              OutlinedButton.icon(
                  icon: const Icon(Icons.tune),
                  label: const Text('排列模块'),
                  onPressed: () => setState(() => _draft = data.desk))
            else
              Wrap(children: [
                TextButton(
                    onPressed: () =>
                        setState(() => _draft = const DeskLayout()),
                    child: const Text('恢复默认')),
                TextButton(
                    onPressed: () => setState(() => _draft = null),
                    child: const Text('取消')),
                FilledButton(
                    onPressed: () {
                      data.saveDesk?.call(_draft ?? layout);
                      setState(() => _draft = null);
                    },
                    child: const Text('完成')),
              ]),
          ]),
      const SizedBox(height: 14),
      if (_draft != null) ...[
        if (LifeData.records(context).days >= 7)
          TextButton.icon(
              icon: const Icon(Icons.auto_awesome_outlined),
              label: Text(LifeData.records(context).years.length > 1
                  ? '将往日回忆置顶'
                  : '将时光刻度置顶'),
              onPressed: () => setState(() {
                    final module = LifeData.records(context).years.length > 1
                        ? DeskModule.memories
                        : DeskModule.progress;
                    _draft = layout.move(layout.order.indexOf(module), 0);
                  })),
        const Text('拖动把手调整顺序。半宽模块在窄屏自动铺满。'),
        ReorderableListView.builder(
            shrinkWrap: true,
            primary: false,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            itemCount: layout.order.length,
            onReorder: (from, to) => setState(
                () => _draft = layout.move(from, to > from ? to - 1 : to)),
            itemBuilder: (ctx, i) {
              final id = layout.order[i];
              return Material(
                  key: ValueKey(id),
                  color: theme.colorScheme.surface,
                  child: Row(children: [
                    ReorderableDragStartListener(
                        index: i,
                        child: const Padding(
                            padding: EdgeInsets.all(12),
                            child: Icon(Icons.drag_handle))),
                    Expanded(child: Text(id.label)),
                    TextButton(
                        onPressed: () =>
                            setState(() => _draft = layout.resize(id)),
                        child: Text(layout.full.contains(id) ? '整行' : '半宽')),
                    PopupMenuButton<int>(
                        tooltip: '移动模块',
                        onSelected: (delta) =>
                            setState(() => _draft = layout.move(i, i + delta)),
                        itemBuilder: (_) => [
                              if (i > 0)
                                const PopupMenuItem(
                                    value: -1, child: Text('上移')),
                              if (i + 1 < layout.order.length)
                                const PopupMenuItem(value: 1, child: Text('下移'))
                            ]),
                  ]));
            }),
        const SizedBox(height: 18),
      ],
      LayoutBuilder(
          builder: (context, box) =>
              Wrap(spacing: 14, runSpacing: 12, children: [
                for (final module in layout.order)
                  SizedBox(
                      key: ValueKey('desk-${module.name}'),
                      width: !widget.wide || layout.full.contains(module)
                          ? box.maxWidth
                          : (box.maxWidth - 14) / 2,
                      child: module == DeskModule.entries
                          ? Card(
                              child: Padding(
                                  padding: const EdgeInsets.all(18),
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        Text('今日日记',
                                            style: theme.textTheme.titleMedium
                                                ?.copyWith(
                                                    color: theme
                                                        .colorScheme.primary)),
                                        const SizedBox(height: 12),
                                        data.pages,
                                      ])))
                          : data.block(module)),
              ])),
    ]);
  }
}

class _Retro extends StatefulWidget {
  const _Retro(this.data, {required this.wide});
  final TodayModules data;
  final bool wide;
  @override
  State<_Retro> createState() => _RetroState();
}

class _RetroState extends State<_Retro> {
  int? _file = 0;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final data = widget.data;
    final hasArchive = LifeData.records(context).days > 0;
    final files = ['今日日记.txt', '时光刻度', '往日回忆', '整理中心', if (hasArchive) '年度目录'];
    const icons = [
      Icons.description,
      Icons.access_time_filled,
      Icons.photo_library,
      Icons.folder,
      Icons.folder_open
    ];
    final compact =
        !widget.wide && MediaQuery.textScalerOf(context).scale(14) <= 16;
    final tile = compact
        ? ((MediaQuery.sizeOf(context).width - 44) / 3).clamp(72.0, 96.0)
        : 96.0;
    final shortcuts =
        Wrap(spacing: compact ? 6 : 8, runSpacing: compact ? 2 : 12, children: [
      for (int i = 0; i < files.length; i++)
        SizedBox(
            width: tile,
            child: TextButton(
                style: TextButton.styleFrom(
                    foregroundColor: Colors.white,
                    backgroundColor: i == _file
                        ? const Color(0xff183f85)
                        : Colors.transparent,
                    shape: const RoundedRectangleBorder(),
                    padding: const EdgeInsets.symmetric(vertical: 8)),
                onPressed: () => setState(() => _file = i),
                child: Column(children: [
                  ThemeLayout.of(context)
                      .style
                      .icon(context, i == 4 ? 1 : i, icons[i], size: 32),
                  const SizedBox(height: 5),
                  Text(files[i],
                      textAlign: TextAlign.center,
                      style: compact ? const TextStyle(fontSize: 12) : null)
                ]))),
      SizedBox(
          width: tile,
          child: TextButton(
              onPressed: data.search,
              child: const Column(children: [
                Icon(Icons.search, size: 30, color: Colors.white),
                Text('搜索', style: TextStyle(color: Colors.white))
              ]))),
    ]);
    const light = BorderSide(color: Colors.white70, width: 2);
    const shadow = BorderSide(color: Colors.black54, width: 2);
    final window = _file == null
        ? const SizedBox.shrink()
        : Container(
            decoration: BoxDecoration(
                color: theme.colorScheme.surface,
                border: const Border(
                    top: light, left: light, right: shadow, bottom: shadow),
                boxShadow: const [
                  BoxShadow(offset: Offset(4, 5), color: Colors.black26)
                ]),
            padding: const EdgeInsets.all(4),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                      color: const Color(0xff163a83),
                      padding: const EdgeInsets.only(left: 10),
                      child: Row(children: [
                        Expanded(
                            child: Text(
                                files[_file!.clamp(0, files.length - 1)],
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold))),
                        IconButton(
                            tooltip: '关闭窗口',
                            onPressed: () => setState(() => _file = null),
                            color: Colors.white,
                            icon: const Icon(Icons.close)),
                      ])),
                  Padding(
                      padding: EdgeInsets.all(compact ? 5 : 12),
                      child: data.markedDate),
                  const Divider(),
                  Padding(
                      padding: const EdgeInsets.all(12),
                      child: switch (_file) {
                        0 => data.pages,
                        1 => data.progress,
                        2 => data.memories,
                        4 when hasArchive => const LifeTimeline(),
                        _ => Column(children: [data.queue, data.summary]),
                      }),
                ]));
    return widget.wide
        ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 110, child: shortcuts),
            const SizedBox(width: 18),
            Expanded(child: window)
          ])
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [shortcuts, SizedBox(height: compact ? 6 : 18), window]);
  }
}

class _World extends StatelessWidget {
  const _World(this.data, {required this.wide, required this.layout});
  final TodayModules data;
  final bool wide;
  final TodayLayout layout;
  @override
  Widget build(BuildContext context) {
    final art = FutureBuilder<Map<String, String>>(
        future: data.dates,
        builder: (context, snapshot) {
          if (snapshot.hasError) return const Text('暂时无法展示日期，可通过搜索查找日记。');
          return MemoryAtlas(
              kind: switch (layout) {
                TodayLayout.galaxy => HistoryLayout.galaxy,
                TodayLayout.rings => HistoryLayout.rings,
                _ => HistoryLayout.garden,
              },
              dates: snapshot.data ?? const {},
              open: data.openMemory ?? (_, __) {},
              compact: true);
        });
    final entries =
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      data.pages,
      data.queue,
      const SizedBox(height: 12),
      data.summary,
    ]);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      data.toolbar,
      const SizedBox(height: 6),
      if (wide)
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: art),
          const SizedBox(width: 28),
          Expanded(child: entries),
        ])
      else ...[art, const Divider(height: 28), entries],
      const SizedBox(height: 20),
      data.progress,
      data.memories,
    ]);
  }
}
