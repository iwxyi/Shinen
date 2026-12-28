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
                      choices(
                          '场景光线',
                          const ['跟随时间', '晨光', '正午', '黄昏', '月夜'],
                          value.time.index,
                          (i) =>
                              value = value.copyWith(time: LifeTime.values[i])),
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
                      SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('天气联动'),
                          subtitle: const Text('有天气数据时，在支持的场景呈现雨雪'),
                          value: value.weather,
                          onChanged: (v) =>
                              update(() => value = value.copyWith(weather: v))),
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
  const _LifePreview(this.item);
  final ThemeManifest item;
  @override
  State<_LifePreview> createState() => _LifePreviewState();
}

class _LifePreviewState extends State<_LifePreview> {
  int page = 0, days = 1;
  bool? dark;
  String weather = '晴';
  late LifeOptions options = themeController.lifeFor(widget.item);
  late Map<String, String> dates = _dates();
  Map<String, String> _dates() {
    final today = DateTime.now();
    return {
      for (int i = 0; i < days; i++)
        'sample-$i': DateTime(today.year, today.month, today.day - i)
            .toIso8601String()
            .substring(0, 10)
    };
  }

  @override
  Widget build(BuildContext context) {
    final night = dark ?? Theme.of(context).brightness == Brightness.dark;
    final item = widget.item;
    return Theme(
        data: item.resolve(dark: night, desk: themeController.deskFor(item)),
        child: LifeScope(
            options: options,
            child: ScaffoldMessenger(
                child: Scaffold(
                    appBar: AppBar(
                        title: Text('${item.familyName} · 体验',
                            style: const TextStyle(fontSize: 16)),
                        actions: [
                          if (const {
                            TodayLayout.feed,
                            TodayLayout.garden,
                            TodayLayout.rings,
                            TodayLayout.study,
                            TodayLayout.ink
                          }.contains(item.layout.today))
                            PopupMenuButton<String>(
                                tooltip: '模拟天气',
                                icon: Icon(weather == '晴'
                                    ? Icons.wb_sunny_outlined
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
                                    dark = !night;
                                    options = options.copyWith(
                                        time: night
                                            ? LifeTime.noon
                                            : LifeTime.night);
                                  }))
                        ]),
                    body: SafeArea(
                        child: Column(children: [
                      SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Row(children: [
                            for (final entry in const {
                              1: '第 1 天',
                              365: '1 年',
                              1825: '5 年',
                              3650: '10 年'
                            }.entries)
                              Padding(
                                  padding: const EdgeInsets.only(right: 6),
                                  child: ChoiceChip(
                                      label: Text(entry.value),
                                      selected: entry.key == days,
                                      onSelected: (_) => setState(() {
                                            days = entry.key;
                                            dates = _dates();
                                            options =
                                                options.copyWith(growth: true);
                                          }))),
                            DropdownButton<LifeSeason>(
                                value: options.season,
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
                                    options = options.copyWith(season: v)))
                          ])),
                      Expanded(
                          child: LayoutBuilder(
                              builder: (ctx, box) => _LayoutPreview(
                                  manifest: item,
                                  size: box.biggest,
                                  live: true,
                                  interactive: true,
                                  demo: dates,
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
