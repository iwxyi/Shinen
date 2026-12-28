part of 'settings_page.dart';

Future<void> _lifeSettings(BuildContext context, ThemeManifest? item) async {
  var value =
      item == null ? themeController.globalLife : themeController.lifeFor(item);
  final result = await showModalBottomSheet<(bool, LifeOptions)>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, update) {
            Widget choices(String name, List<String> labels, int selected,
                    ValueChanged<int> change) =>
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(name, style: Theme.of(ctx).textTheme.titleSmall),
                  Wrap(spacing: 6, children: [
                    for (final (i, label) in labels.indexed)
                      ChoiceChip(
                          label: Text(label),
                          selected: i == selected,
                          onSelected: (_) => update(() => change(i)))
                  ]),
                  const SizedBox(height: 14)
                ]);
            return SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(item == null ? '全局场景偏好' : '${item.familyName} · 个性化',
                          style: Theme.of(ctx).textTheme.titleLarge),
                      const SizedBox(height: 8),
                      Text(item == null ? '已单独设置的主题保留其偏好。' : '设置适用于这套主题的所有配色。'),
                      if (!themeController.ambient ||
                          MediaQuery.disableAnimationsOf(ctx))
                        const Text('环境动效已关闭或系统已减弱动画。'),
                      const SizedBox(height: 16),
                      choices(
                          '动效强度',
                          const ['静止', '轻柔', '标准', '沉浸'],
                          value.motion.index,
                          (i) => value =
                              value.copyWith(motion: LifeMotion.values[i])),
                      if (item == null || item.hasClock || item.classic)
                        choices(
                            '场景光线',
                            const ['跟随时间', '晨光', '正午', '黄昏', '月夜'],
                            value.time.index,
                            (i) => value =
                                value.copyWith(time: LifeTime.values[i])),
                      if (item == null || item.hasSeason)
                        choices(
                            '季节',
                            const ['自动', '春', '夏', '秋', '冬'],
                            value.season.index,
                            (i) => value =
                                value.copyWith(season: LifeSeason.values[i])),
                      choices(
                          '装饰浓度',
                          const ['清淡', '适中', '丰富'],
                          value.density - 1,
                          (i) => value = value.copyWith(density: i + 1)),
                      if (item == null || item.hasWeather || item.classic)
                        SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('天气联动'),
                            subtitle: const Text('有天气数据时，在支持的场景呈现雨雪'),
                            value: value.weather,
                            onChanged: (v) => update(
                                () => value = value.copyWith(weather: v))),
                      SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('成长装饰与年度足迹'),
                          value: value.growth,
                          onChanged: (v) =>
                              update(() => value = value.copyWith(growth: v))),
                      SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('偶遇小惊喜'),
                          value: value.surprises,
                          onChanged: (v) => update(
                              () => value = value.copyWith(surprises: v))),
                      FilledButton(
                          onPressed: () => Navigator.pop(ctx, (true, value)),
                          child: const Text('保存偏好')),
                      TextButton(
                          onPressed: () => Navigator.pop(ctx, (false, value)),
                          child: Text(item == null ? '恢复默认偏好' : '跟随全局设置'))
                    ]));
          }));
  if (result != null)
    await themeController.saveLife(item, result.$1 ? result.$2 : null);
}

class _LifePreview extends StatefulWidget {
  const _LifePreview(this.item, this.tones, this.onTone);
  final List<ThemeManifest> tones;
  final ValueChanged<ThemeManifest> onTone;
  final ThemeManifest item;
  @override
  State<_LifePreview> createState() => _LifePreviewState();
}

class _LifePreviewState extends State<_LifePreview> {
  late ThemeManifest item = widget.item;
  int page = 0;
  DeskLayout? previewDesk;
  bool? dark;
  String weather = '晴';
  late LifeOptions options =
      themeController.lifeFor(widget.item).copyWith(growth: true);
  late ThemePreviewPlan plan = ThemePreviewPlan.forTheme(item);
  late int step = plan.steps.firstOrNull ?? 0;
  late Map<String, String> dates = plan.dates(step, DateTime.now());

  void chooseStep(int value) {
    step = value;
    if (plan.unit == PreviewUnit.light) {
      options = options.copyWith(
          time: switch (step) {
        8 => LifeTime.morning,
        12 => LifeTime.noon,
        17 => LifeTime.dusk,
        _ => LifeTime.night,
      });
      dark = step == 22;
    } else {
      dates = plan.dates(value, DateTime.now());
      options = options.copyWith(growth: true);
    }
  }

  @override
  void initState() {
    super.initState();
    if (plan.unit == PreviewUnit.light) chooseStep(step);
  }

  void changeTone(ThemeManifest tone) {
    final next = ThemePreviewPlan.forTheme(tone);
    if (next.unit != plan.unit) {
      plan = next;
      options = themeController.lifeFor(tone).copyWith(growth: true);
      weather = '晴';
      step = plan.steps.firstOrNull ?? 0;
      dates = plan.dates(step, DateTime.now());
      if (plan.unit == PreviewUnit.light) chooseStep(step);
    }
    item = tone;
  }

  @override
  Widget build(BuildContext context) {
    final night = dark ?? Theme.of(context).brightness == Brightness.dark;
    final compact = MediaQuery.sizeOf(context).width < 420;
    final showSeason = item.hasSeason &&
        (page == 0 || page == 1 && item.layout.history == HistoryLayout.garden);
    final showSteps = plan.steps.isNotEmpty &&
        page != 2 &&
        (page == 0 || plan.unit != PreviewUnit.light) &&
        !(page == 3 && plan.unit == PreviewUnit.entries);

    return Theme(
        data: item.resolve(dark: night, desk: themeController.deskFor(item)),
        child: LifeScope(
            options: options,
            child: ScaffoldMessenger(
                child: Scaffold(
                    appBar: AppBar(
                        titleSpacing: 4,
                        title: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                  compact
                                      ? item.familyName
                                      : '${item.familyName} · ${item.toneName}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 16,
                                      height: 1.35,
                                      fontFamily: "Roboto",
                                      fontFamilyFallback: ["ShinenUICJK"])),
                              if (showSteps)
                                Text(
                                    page == 0
                                        ? plan.hint
                                        : '模拟记录 · ${plan.label(step)}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        fontSize: 12,
                                        height: 1.35,
                                        fontFamily: "Roboto",
                                        fontFamilyFallback: ["ShinenUICJK"])),
                            ]),
                        actions: [
                          PopupMenuButton<ThemeManifest>(
                              tooltip: '切换配色',
                              icon: const Icon(Icons.palette_outlined),
                              onSelected: (tone) {
                                setState(() => changeTone(tone));
                                widget.onTone(tone);
                              },
                              itemBuilder: (_) => [
                                    for (final tone in widget.tones)
                                      CheckedPopupMenuItem(
                                        value: tone,
                                        checked: tone.id == item.id &&
                                            tone.tone == item.tone,
                                        child: Text(tone.toneName),
                                      )
                                  ]),
                          if (item.hasWeather && page == 0)
                            PopupMenuButton<String>(
                                tooltip: '模拟天气',
                                icon: Icon(weather == '晴'
                                    ? Icons.cloud_outlined
                                    : weather == '雨'
                                        ? Icons.water_drop_outlined
                                        : Icons.ac_unit),
                                onSelected: (v) => setState(() {
                                      weather = v;
                                      options = options.copyWith(weather: true);
                                    }),
                                itemBuilder: (_) => [
                                      for (final v in ['晴', '雨', '雪'])
                                        PopupMenuItem(value: v, child: Text(v))
                                    ]),
                          IconButton(
                              tooltip: '模拟日夜',
                              icon: Icon(
                                  night ? Icons.dark_mode : Icons.light_mode),
                              onPressed: () => setState(() {
                                    if (plan.unit == PreviewUnit.light) {
                                      chooseStep(night ? 12 : 22);
                                      return;
                                    }
                                    dark = !night;
                                    options = options.copyWith(
                                        time: night
                                            ? LifeTime.noon
                                            : LifeTime.night);
                                  }))
                        ]),
                    body: SafeArea(
                        child: Column(children: [
                      if (showSteps || showSeason)
                        Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              if (showSteps)
                                Flexible(child:
                                    LayoutBuilder(builder: (ctx, bounds) {
                                  final extent = MediaQuery.textScalerOf(ctx)
                                      .scale(plan.unit == PreviewUnit.months
                                          ? 84
                                          : 74);
                                  final all = bounds.maxWidth >=
                                      plan.steps.length * extent + 12;
                                  final visible = all
                                      ? plan.steps.length
                                      : ((bounds.maxWidth - 86) /
                                              (compact &&
                                                      plan.steps.last < 1000 &&
                                                      plan.unit ==
                                                          PreviewUnit.days
                                                  ? 55
                                                  : extent))
                                          .floor()
                                          .clamp(0, plan.steps.length);
                                  final extra = plan.steps.skip(visible);
                                  return SingleChildScrollView(
                                      scrollDirection: Axis.horizontal,
                                      child: Row(children: [
                                        for (final value
                                            in plan.steps.take(visible))
                                          Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 3),
                                              child: ChoiceChip(
                                                  padding: compact
                                                      ? const EdgeInsets
                                                          .symmetric(
                                                          horizontal: 2)
                                                      : null,
                                                  labelPadding: compact
                                                      ? const EdgeInsets
                                                          .symmetric(
                                                          horizontal: 6)
                                                      : null,
                                                  tooltip: plan.hint,
                                                  showCheckmark: false,
                                                  label:
                                                      Text(plan.label(value)),
                                                  selected: step == value,
                                                  onSelected: (_) => setState(
                                                      () =>
                                                          chooseStep(value)))),
                                        if (extra.isNotEmpty)
                                          PopupMenuButton<int>(
                                              tooltip: '更多阶段',
                                              onSelected: (v) =>
                                                  setState(() => chooseStep(v)),
                                              itemBuilder: (_) => [
                                                    for (final v in extra)
                                                      CheckedPopupMenuItem(
                                                          value: v,
                                                          checked: v == step,
                                                          child: Text(
                                                              plan.label(v)))
                                                  ],
                                              child: Padding(
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                      horizontal: 6,
                                                      vertical: 12),
                                                  child: Row(children: [
                                                    Text(extra.contains(step)
                                                        ? plan.label(step)
                                                        : '更多'),
                                                    const Icon(
                                                        Icons.arrow_drop_down)
                                                  ]))),
                                      ]));
                                })),
                              if (showSeason)
                                Padding(
                                    padding: const EdgeInsets.only(right: 12),
                                    child: DropdownButtonHideUnderline(
                                        child: DropdownButton<LifeSeason>(
                                            value: options.season,
                                            selectedItemBuilder: compact
                                                ? (context) => [
                                                      for (final v
                                                          in LifeSeason.values)
                                                        Center(
                                                            child: Text(const [
                                                          '四季',
                                                          '春',
                                                          '夏',
                                                          '秋',
                                                          '冬'
                                                        ][v.index]))
                                                    ]
                                                : null,
                                            items: [
                                              for (final v in LifeSeason.values)
                                                DropdownMenuItem(
                                                    value: v,
                                                    child: Text(const [
                                                      '自动季节',
                                                      '春季',
                                                      '夏季',
                                                      '秋季',
                                                      '冬季'
                                                    ][v.index]))
                                            ],
                                            onChanged: (v) => setState(() =>
                                                options = options.copyWith(
                                                    season: v)))))
                            ]),
                      Expanded(
                          child: LayoutBuilder(
                              builder: (ctx, box) => _LayoutPreview(
                                  manifest: item,
                                  size: box.biggest,
                                  live: true,
                                  interactive: true,
                                  demo: dates,
                                  desk: previewDesk,
                                  onDeskChanged: (v) =>
                                      setState(() => previewDesk = v),
                                  weather: weather,
                                  page: page,
                                  select: (n) => setState(() => page = n),
                                  notice: (message) {
                                    ScaffoldMessenger.of(ctx)
                                      ..clearSnackBars()
                                      ..showSnackBar(SnackBar(
                                          content: Text(message),
                                          duration:
                                              const Duration(seconds: 1)));
                                  })))
                    ]))))));
  }
}
