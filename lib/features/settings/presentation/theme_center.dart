part of 'settings_page.dart';

class _ThemeSettingsPage extends StatefulWidget {
  const _ThemeSettingsPage();
  @override
  State<_ThemeSettingsPage> createState() => _ThemeSettingsPageState();
}

class _ThemeSettingsPageState extends State<_ThemeSettingsPage> {
  int _section = 0;
  bool _busy = false;

  void _notice(String text) {
    if (mounted)
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    _busy = true;
    try {
      await action();
    } on FormatException catch (e) {
      _notice(e.message);
    } on Object {
      _notice('操作未完成，请检查文件或存储空间。');
    } finally {
      _busy = false;
    }
  }

  Future<void> _colors(ThemeManifest source) async {
    var chosen = source;
    final options = source.classic
        ? ThemeRegistry.all.where((m) => m.classic).toList()
        : [for (final v in source.variants) source.withTone(v.$2)];
    final result = await showModalBottomSheet<ThemeManifest>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (ctx) => StatefulBuilder(builder: (ctx, update) {
              final compact = MediaQuery.sizeOf(ctx).height < 600;
              final sample = ThemeSample(
                  manifest: chosen,
                  selected: false,
                  onTap: () => Navigator.push(
                      ctx,
                      MaterialPageRoute<void>(
                          builder: (_) => _SizeLab(initial: chosen))));
              return Align(
                  alignment: Alignment.bottomCenter,
                  heightFactor: 1,
                  child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 540),
                      child: Padding(
                          padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
                          child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Flexible(
                                    child: SingleChildScrollView(
                                        child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.stretch,
                                            children: [
                                      Wrap(
                                        alignment: WrapAlignment.spaceBetween,
                                        crossAxisAlignment:
                                            WrapCrossAlignment.center,
                                        children: [
                                          Text(source.familyName,
                                              style: Theme.of(ctx)
                                                  .textTheme
                                                  .titleLarge),
                                          Wrap(children: [
                                            TextButton.icon(
                                                icon: const Icon(
                                                    Icons.play_circle_outline),
                                                label: const Text('动态体验'),
                                                onPressed: () => Navigator.push(
                                                    ctx,
                                                    MaterialPageRoute<void>(
                                                        builder: (_) =>
                                                            _LifePreview(
                                                                chosen, options,
                                                                (value) {
                                                              if (ctx.mounted)
                                                                update(() =>
                                                                    chosen =
                                                                        value);
                                                            })))),
                                            TextButton.icon(
                                                icon: const Icon(Icons.tune),
                                                label: const Text('个性化'),
                                                onPressed: () =>
                                                    _lifeSettings(ctx, chosen)),
                                          ]),
                                        ],
                                      ),
                                      const SizedBox(height: 12),
                                      if (!compact) ...[
                                        sample,
                                        const SizedBox(height: 12)
                                      ],
                                      if (!chosen.id.startsWith('user-')) ...[
                                        Text(chosen.discovery,
                                            style: Theme.of(ctx)
                                                .textTheme
                                                .bodyMedium),
                                        const SizedBox(height: 8)
                                      ],
                                      Wrap(
                                          spacing: 8,
                                          runSpacing: 4,
                                          children: [
                                            for (final m in options)
                                              ChoiceChip(
                                                  avatar: CircleAvatar(
                                                      backgroundColor: m
                                                          .resolve(
                                                              dark: Theme.of(
                                                                          ctx)
                                                                      .brightness ==
                                                                  Brightness
                                                                      .dark)
                                                          .colorScheme
                                                          .primary),
                                                  label: Text(m.toneName,
                                                      style: Theme.of(ctx)
                                                          .textTheme
                                                          .labelLarge),
                                                  selected: chosen.id == m.id &&
                                                      chosen.tone == m.tone,
                                                  onSelected: (_) =>
                                                      update(() => chosen = m))
                                          ]),
                                      if (compact) ...[
                                        const SizedBox(height: 8),
                                        sample
                                      ],
                                    ]))),
                                const SizedBox(height: 12),
                                FilledButton(
                                    onPressed: () => Navigator.pop(ctx, chosen),
                                    child: const Text('应用配色'))
                              ]))));
            }));
    if (result != null) await themeController.select(result);
  }

  Future<void> _install(ThemeManifest item) async {
    final old = themeController.installedById(item.id);
    final yes = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                title: Text(old == null
                    ? '检查主题包'
                    : themeController.canRepair(item)
                        ? '恢复本机素材'
                        : '确认更新'),
                content: SingleChildScrollView(
                    child: SizedBox(
                        width: 380,
                        child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              ThemeSample(
                                  manifest: item,
                                  selected: false,
                                  onTap: () {}),
                              Text(
                                  '${item.author} · ${item.license} · v${item.version}'),
                              if (item.layout.style.assets.isNotEmpty)
                                Text(
                                    '已核验素材 · ${item.layout.style.assets.keys.join("、")}'),
                              const Text('格式、模块与纹样已检查。作者和授权由提供者声明，请确认来源可信。'),
                              if (old != null &&
                                  !themeController.canRepair(item))
                                Text('将替换「${old.name}」v${old.version}，可回退一次。'),
                            ]))),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('取消')),
                  FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('安装并应用'))
                ]));
    if (yes != true) return;
    await themeController.install(item);
    await themeController.select(themeController.installedById(item.id)!);
    if (mounted) setState(() => _section = 1);
  }

  Future<void> _import() async {
    final file = (await FilePicker.platform.pickFiles(
            type: FileType.custom,
            allowedExtensions: const ['json', 'shinentheme'],
            withReadStream: true,
            withData: false))
        ?.files
        .single;
    if (file == null) return;
    if (file.size > ThemeBundle.limit)
      throw const FormatException('主题包超过 4 MiB');
    final bytes = <int>[];
    if (file.readStream case final stream?) {
      await for (final chunk in stream) {
        if (bytes.length + chunk.length > ThemeBundle.limit)
          throw const FormatException('主题包过大');
        bytes.addAll(chunk);
      }
    } else {
      bytes.addAll(file.bytes ?? []);
    }
    final item = file.name.toLowerCase().endsWith('.shinentheme')
        ? await ThemeBundle.parse(bytes)
        : ThemePack.parse(bytes);
    if (mounted) await _install(item);
  }

  Future<void> _export(ThemeManifest item) async {
    final map =
        _editable(item, copy: themeController.installedById(item.id) == null);
    final pack = ThemePack.decode(map, assets: item.layout.style.assets);
    final bytes = ThemeBundle.encode(pack);
    if (await createDiaryFileExporter().save(
        fileName: '${pack.id}.shinentheme',
        extension: 'shinentheme',
        bytes: bytes)) {
      _notice('主题包已导出，包含样式、布局及已添加的素材。');
    }
  }

  Map<String, Object> _editable(ThemeManifest item, {required bool copy}) {
    final desk = themeController.deskFor(item);
    return {
      ...ThemePack.encode(item),
      'order': desk.order.map((v) => v.name).toList(),
      'full': desk.full.map((v) => v.name).toList(),
      if (copy) ...{
        'id': 'user-${const Uuid().v4()}',
        'version': 1,
        'author': '本地用户',
        'license': '个人使用'
      },
    };
  }

  Future<void> _workshop(ThemeManifest source, {bool copy = true}) async {
    final values = _editable(source, copy: copy);
    if (copy) {
      values['name'] = '我的组合';
      values['description'] = '自定义布局与配色';
    } else {
      values['version'] = source.version + 1;
    }
    final item = await Navigator.push<ThemeManifest>(
        context,
        MaterialPageRoute(
            builder: (_) => _Workshop(values, source.layout.style.assets)));
    if (item == null) return;
    await themeController.install(item);
    await themeController.select(themeController.installedById(item.id)!);
    if (mounted) setState(() => _section = 1);
  }

  Future<void> _manage(ThemeManifest item, String action) async {
    switch (action) {
      case 'export':
        await _export(item);
      case 'copy':
        await _workshop(item);
      case 'edit':
        await _workshop(item, copy: false);
      case 'rollback':
        await themeController.rollback(item.id);
      case 'remove':
        final ok = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
                    title: Text('卸载「${item.name}」？'),
                    content: Text(themeController.current.id == item.id
                        ? '卸载后将切换到经典拾年 · 十年纸页。日记不受影响。'
                        : '将移除这套主题和本机素材。日记不受影响。'),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: const Text('取消')),
                      FilledButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: const Text('卸载'))
                    ]));
        if (ok == true) await themeController.uninstall(item.id);
    }
  }

  Widget _tile(ThemeManifest item, ThemeManifest current) => Column(children: [
        ThemeSample(
            key: ValueKey('sample-${item.id}'),
            manifest: item,
            grouped: _section == 0,
            selected: item.id == current.id && item.version == current.version,
            onColors: _section == 1 ? null : () => _run(() => _colors(item)),
            onAction: (action) => _run(() => _manage(item, action)),
            onTap: () => _run(() =>
                _section == 0 ? _colors(item) : themeController.select(item))),
        if (_section == 1 && themeController.mediaMissing(item))
          TextButton.icon(
              icon: const Icon(Icons.warning_amber),
              label: const Text('缺少本机素材 · 重新导入原包'),
              onPressed: () => _run(_import)),
      ]);

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
      animation: themeController,
      builder: (context, _) {
        final current = themeController.current;
        final items = switch (_section) {
          1 => themeController.installed.toList(),
          _ => [
              themeController.classic,
              ...ThemeRegistry.all.where((m) => !m.classic)
            ],
        };
        const labels = ['内置', '我的主题'];
        return Scaffold(
            appBar: AppBar(title: const Text('主题中心'), actions: [
              PopupMenuButton<String>(
                  tooltip: '更多',
                  position: PopupMenuPosition.under,
                  color: Theme.of(context).colorScheme.surfaceContainerLow,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                          ThemeLayout.of(context).style.corner),
                      side: BorderSide(
                          color: Theme.of(context).colorScheme.outlineVariant)),
                  icon: const Icon(Icons.more_vert),
                  onSelected: (action) {
                    switch (action) {
                      case 'size':
                        _run(() async {
                          await themeController.ensureLibrary();
                          if (context.mounted)
                            await Navigator.push(
                                context,
                                MaterialPageRoute<void>(
                                    builder: (_) =>
                                        _SizeLab(initial: current)));
                        });
                      case 'mix':
                        _run(() => _workshop(current));
                      case 'import':
                        _run(_import);
                      case 'life':
                        _lifeSettings(context, null);
                      case 'ambient':
                        _run(() => themeController
                            .setAmbient(!themeController.ambient));
                      case 'undo':
                        _run(themeController.undo);
                    }
                  },
                  itemBuilder: (_) => [
                        const PopupMenuItem(value: 'size', child: Text('尺寸预览')),
                        const PopupMenuItem(value: 'mix', child: Text('混搭工坊')),
                        const PopupMenuItem(
                            value: 'import', child: Text('导入主题包')),
                        CheckedPopupMenuItem(
                            value: 'ambient',
                            checked: themeController.ambient,
                            child: const Text('环境动效')),
                        const PopupMenuItem(
                            value: 'life', child: Text('全局场景偏好')),
                        const PopupMenuDivider(),
                        PopupMenuItem(
                            value: 'undo',
                            enabled: themeController.canUndo,
                            child: const Text('撤销切换')),
                      ]),
            ]),
            body: SafeArea(
                child: Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1100),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  padding:
                                      const EdgeInsets.fromLTRB(16, 0, 8, 8),
                                  child: Row(children: [
                                    for (final (i, label) in labels.indexed)
                                      Padding(
                                          padding:
                                              const EdgeInsets.only(right: 8),
                                          child: ChoiceChip(
                                              label: Text(label,
                                                  style: Theme.of(context)
                                                      .textTheme
                                                      .labelLarge),
                                              showCheckmark: false,
                                              selected: _section == i,
                                              onSelected: (_) => _run(() async {
                                                    if (i == 1)
                                                      await themeController
                                                          .ensureLibrary();
                                                    if (mounted)
                                                      setState(
                                                          () => _section = i);
                                                  })))
                                  ])),
                              if (items.isEmpty)
                                Padding(
                                    padding: const EdgeInsets.all(24),
                                    child: Text('从右上角「更多」打开混搭工坊，或导入主题包。'))
                              else
                                Expanded(child:
                                    LayoutBuilder(builder: (context, box) {
                                  final columns = ((box.maxWidth - 16) / 326)
                                      .floor()
                                      .clamp(1, 3);
                                  return ListView.builder(
                                      key: ValueKey(_section),
                                      padding: const EdgeInsets.fromLTRB(
                                          16, 4, 16, 28),
                                      itemCount:
                                          (items.length / columns).ceil(),
                                      itemBuilder: (_, row) => Padding(
                                          padding:
                                              const EdgeInsets.only(bottom: 16),
                                          child: Row(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                for (int col = 0;
                                                    col < columns;
                                                    col++) ...[
                                                  if (col > 0)
                                                    const SizedBox(width: 16),
                                                  Expanded(
                                                      child: row * columns +
                                                                  col <
                                                              items.length
                                                          ? _tile(
                                                              themeController
                                                                  .preferred(items[
                                                                      row * columns +
                                                                          col]),
                                                              current)
                                                          : const SizedBox
                                                              .shrink())
                                                ]
                                              ])));
                                })),
                            ])))));
      });
}

class _Workshop extends StatefulWidget {
  const _Workshop(this.values, this.assets);
  final Map<String, Uint8List> assets;
  final Map<String, Object> values;
  @override
  State<_Workshop> createState() => _WorkshopState();
}

class _WorkshopState extends State<_Workshop> {
  late final v = Map<String, Object>.of(widget.values);
  late final media = Map<String, Uint8List>.of(widget.assets);
  Future<void> _attach(String slot) async {
    try {
      final extensions = slot == 'wallpaper'
          ? ['png', 'jpg', 'webp']
          : slot == 'title'
              ? ['ttf', 'otf']
              : [slot.split('.').last];
      final file = (await FilePicker.platform.pickFiles(
              type: FileType.custom,
              allowedExtensions: extensions,
              withReadStream: true,
              withData: false))
          ?.files
          .single;
      if (file == null) return;
      final key =
          slot.contains('.') ? slot : '$slot.${file.extension?.toLowerCase()}';
      if (file.size > ThemeBundle.limit)
        throw const FormatException('文件超过 4 MiB');
      final bytes = BytesBuilder();
      if (file.readStream case final stream?) {
        await for (final part in stream) {
          if (part.length + bytes.length > ThemeBundle.limit)
            throw const FormatException('文件过大');
          bytes.add(part);
        }
      } else {
        bytes.add(file.bytes ?? []);
      }
      final data = bytes.takeBytes();
      await ThemeBundle.validate(key, data);
      final next = {...media}
        ..removeWhere((k, _) => k.split('.').first == key.split('.').first);
      next[key] = data;
      final preview = await ThemeBundle.compose(v, next);
      await ThemeBundle.activate(preview);
      if (!mounted) return;
      setState(() {
        if (key == 'motion.json')
          v.addAll(Map<String, Object>.from(jsonDecode(utf8.decode(data))));
        media
          ..clear()
          ..addAll(next);
      });
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(e is FormatException ? e.message : '素材加载失败')));
    }
  }

  late String name = v['name'] as String,
      author = v['author'] as String,
      description = v['description'] as String;
  Widget _pick(
          String title, String key, List<String> keys, List<String> labels) =>
      Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: DropdownButtonFormField<String>(
              key: ValueKey('$key-${v[key]}'),
              initialValue: v[key] as String,
              isExpanded: true,
              decoration: InputDecoration(labelText: title),
              items: [
                for (final (i, k) in keys.indexed)
                  DropdownMenuItem(value: k, child: Text(labels[i]))
              ],
              onChanged: (value) {
                if (value != null)
                  setState(() {
                    v[key] = value;
                    if (key == 'palette') v.remove('tone');
                    if (key == 'entrance') media.remove('motion.json');
                  });
              }));
  Widget _enum(String label, String key, List<Enum> items, String labels) =>
      _pick(label, key, items.map((i) => i.name).toList(), labels.split('|'));
  void _save() {
    try {
      Navigator.pop(
          context,
          ThemePack.decode({
            ...v,
            'name': name,
            'author': author,
            'description': description
          }, assets: Map.unmodifiable(media)));
    } on FormatException catch (e) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = ThemePack.decode(v, assets: media);
    final scenes = ThemeScene.values.map((s) => s.name).toList();
    final names = ThemeScene.values
        .map((s) => AppTheme.palettes.firstWhere((p) => p.scene == s).name)
        .toList();
    return Scaffold(
        appBar: AppBar(title: const Text('混搭工坊'), actions: [
          TextButton(onPressed: _save, child: const Text('保存并应用'))
        ]),
        body: SafeArea(
            child: Center(
                child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 600),
                    child:
                        ListView(padding: const EdgeInsets.all(18), children: [
                      ThemeSample(
                          manifest: item,
                          selected: false,
                          onTap: () => Navigator.push(
                              context,
                              MaterialPageRoute<void>(
                                  builder: (_) => _SizeLab(initial: item)))),
                      TextButton.icon(
                          onPressed: () => Navigator.push(
                              context,
                              MaterialPageRoute<void>(
                                  builder: (_) => _SizeLab(initial: item))),
                          icon: const Icon(Icons.aspect_ratio),
                          label: const Text('尺寸预览')),
                      const SizedBox(height: 16),
                      TextFormField(
                          initialValue: name,
                          maxLength: 30,
                          decoration: const InputDecoration(labelText: '主题名称'),
                          onChanged: (x) => name = x),
                      TextFormField(
                          initialValue: description,
                          maxLength: 100,
                          decoration: const InputDecoration(labelText: '简介'),
                          onChanged: (x) => description = x),
                      TextFormField(
                          initialValue: author,
                          maxLength: 40,
                          readOnly: item.version > 1,
                          decoration: const InputDecoration(labelText: '署名'),
                          onChanged: (x) => author = x),
                      _pick('授权', 'license', ThemePack.licenses,
                          ThemePack.licenses),
                      _enum('今日布局', 'today', TodayLayout.values,
                          '信息流|人生日报|拾年纸书|自由桌面|拾年 98|记忆星系|人生年轮|四季庭院|午后书房|水墨长卷|液态玻璃|便签墙|时光档案柜|流金胶片|时光书架|翻页台历|数字简报|月历手帐|云朵浮雕|霓虹电台|生活月刊|旅人手记|窗边小物|云朵绘本|时光小楼'),
                      _enum('时光', 'history', HistoryLayout.values,
                          '时间线|合订本|记忆星系|人生年轮|四季庭院|往期报刊|章节目录|日记文件夹|书房月历|山水纪行|便签索引|胶片索引|书脊索引|记录热图|旅途地图'),
                      _enum('树洞', 'chat', ChatLayout.values, '气泡|往来书信|终端'),
                      _enum('我', 'profile', ProfileLayout.values, '卡片|双栏|控制面板'),
                      _enum('导航', 'navigation', HomeNavigation.values,
                          '底栏|悬浮|宽屏侧栏|栏目|书签|任务栏'),
                      _pick('配色与组件', 'palette', scenes, names),
                      if (v.containsKey('tone'))
                        ListTile(
                            title: Text('已选配色 · ${item.toneName}'),
                            trailing: TextButton(
                                onPressed: () =>
                                    setState(() => v.remove('tone')),
                                child: const Text('恢复原色'))),
                      _pick('标题排版', 'type', scenes, names),
                      _pick('图标', 'icons', scenes, names),
                      _pick('背景', 'backdrop', scenes, names),
                      if (item.layout.today != TodayLayout.feed)
                        const Padding(
                            padding: EdgeInsets.only(bottom: 14),
                            child: Text('这个首页自带版面，背景纹样会用在时光、树洞和个人页。')),
                      if (item.layout.navigation == HomeNavigation.bookmarks ||
                          item.layout.navigation == HomeNavigation.columns)
                        const Text('文字导航会隐藏图标，换回底栏后图标设置仍然有效。'),
                      _enum('编辑器纸面', 'editor', PaperStyle.values, '跟随主题|素色|米纸'),
                      _enum('阅读器纸面', 'reader', PaperStyle.values, '跟随主题|素色|米纸'),
                      _enum('主题动效', 'motion', MotionStyle.values, '跟随系统|静态'),
                      _enum('材质与控件', 'finish', Finish.values,
                          '原样|铅印|布面装订|星轨|像素|花境|胡桃木|宣纸|晶体'),
                      _enum(
                          '场景光照', 'light', SceneLight.values, '当地时间|白天|黄昏|夜晚'),
                      _enum('书页与图景手势', 'gesture', GestureMode.values,
                          '手势与按钮|仅按钮'),
                      _enum(
                          '入场方式', 'entrance', Entrance.values, '跟随模板|展开|浮起|淡入'),
                      _enum('时光初始视图', 'chart', ChartMode.values, '图景|日期列表'),
                      for (final spec in [
                        ('spacing', '控件间距 %', 75, 125),
                        ('speed', '动效速度 %', 50, 200),
                        ('radius', '圆角', 0, 40)
                      ])
                        ListTile(
                            title: Text(
                                '${spec.$2} · ${v[spec.$1] ?? item.layout.style.corner.round()}'),
                            subtitle: Slider(
                                min: spec.$3.toDouble(),
                                max: spec.$4.toDouble(),
                                value: (v[spec.$1] as int?)?.toDouble() ??
                                    item.layout.style.corner,
                                onChanged: (x) => setState(() {
                                      v[spec.$1] = x.round();
                                      if (spec.$1 == 'speed')
                                        media.remove('motion.json');
                                    }))),
                      const Divider(),
                      Text('随包素材',
                          style: Theme.of(context).textTheme.titleLarge),
                      const Text(
                          '导出时会包含以下文件。只添加你有权分发的素材，图片请先移除私人信息。标题字体在本次运行期间保留。'),
                      Wrap(spacing: 8, children: [
                        for (final e in const {
                          'wallpaper': '壁纸',
                          'title': '标题字体',
                          'today.svg': '今日图标',
                          'history.svg': '时光图标',
                          'chat.svg': '树洞图标',
                          'profile.svg': '个人图标',
                          'tap.wav': '切换音效',
                          'motion.json': '动效参数'
                        }.entries)
                          ActionChip(
                              label: Text('+ ${e.value}',
                                  style:
                                      Theme.of(context).textTheme.labelLarge),
                              onPressed: () => _attach(e.key))
                      ]),
                      for (final k in media.keys)
                        ListTile(
                            title: Text(k),
                            subtitle: Text('${media[k]!.length} 字节'),
                            trailing: IconButton(
                                tooltip: '移除素材',
                                icon: const Icon(Icons.close),
                                onPressed: () =>
                                    setState(() => media.remove(k)))),
                      if (media.containsKey('tap.wav'))
                        SwitchListTile(
                            title: const Text('导航音效'),
                            value: v['sound'] == true,
                            onChanged: (x) => setState(() => v['sound'] = x)),
                      const Text('背景纹样 · 点击方格绘制'),
                      Center(
                          child: SizedBox.square(
                              dimension: 240,
                              child: GridView.count(
                                  physics: const NeverScrollableScrollPhysics(),
                                  crossAxisCount: 16,
                                  children: [
                                    for (int i = 0; i < 256; i++)
                                      InkWell(
                                          onTap: () {
                                            final pixels =
                                                item.layout.pattern.isEmpty
                                                    ? List.filled(16, 0)
                                                    : [...item.layout.pattern];
                                            pixels[i ~/ 16] ^= 1 << (i % 16);
                                            setState(
                                                () => v['pattern'] = pixels);
                                          },
                                          child: Container(
                                              margin: const EdgeInsets.all(.5),
                                              color: item.layout.pattern
                                                          .isNotEmpty &&
                                                      (item.layout.pattern[
                                                                  i ~/ 16] &
                                                              (1 <<
                                                                  (i % 16))) !=
                                                          0
                                                  ? Theme.of(context)
                                                      .colorScheme
                                                      .primary
                                                  : Theme.of(context)
                                                      .colorScheme
                                                      .surfaceContainerHighest)),
                                  ]))),
                      TextButton(
                          onPressed: () =>
                              setState(() => v['pattern'] = <int>[]),
                          child: const Text('清除纹样')),
                      FilledButton(
                          onPressed: _save, child: const Text('保存并应用')),
                    ])))));
  }
}

class _SizeLab extends StatefulWidget {
  const _SizeLab({required this.initial});
  final ThemeManifest initial;
  @override
  State<_SizeLab> createState() => _SizeLabState();
}

class _SizeLabState extends State<_SizeLab> {
  late ThemeManifest manifest = widget.initial;
  double width = 390, height = 844, scale = 1;
  bool? dark;
  Widget _slider(String label, double value, double low, double high,
          ValueChanged<double> change) =>
      Row(children: [
        SizedBox(width: 84, child: Text('$label ${value.round()}')),
        Expanded(
            child: Slider(
                value: value,
                min: low,
                max: high,
                divisions: ((high - low) / 10).round(),
                onChanged: change)),
      ]);
  @override
  Widget build(BuildContext context) {
    final night = dark ?? Theme.of(context).brightness == Brightness.dark;
    final items = {
      for (final m in [
        themeController.classic,
        ...ThemeRegistry.all
            .where((m) => !m.classic)
            .map(themeController.preferred),
        ...themeController.installed,
        widget.initial,
        manifest
      ])
        (m.classic ? 'classic' : m.id): m
    };
    final theme =
        manifest.resolve(dark: night, desk: themeController.deskFor(manifest));
    final preview = ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: Padding(
            padding: const EdgeInsets.all(10),
            child: Center(
                child: Theme(
                    data: theme,
                    child: _LayoutPreview(
                        manifest: manifest,
                        size: Size(width, height),
                        scale: scale,
                        fit: BoxFit.contain)))));
    final controls = ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: [
          Row(children: [
            Expanded(
                child: DropdownButton<String>(
                    isExpanded: true,
                    value: manifest.classic ? 'classic' : manifest.id,
                    items: [
                      for (final m in items.values)
                        DropdownMenuItem(
                            value: m.classic ? 'classic' : m.id,
                            child: Text(m.familyName,
                                maxLines: 1, overflow: TextOverflow.ellipsis))
                    ],
                    onChanged: (id) => setState(() => manifest = items[id]!))),
            IconButton(
                tooltip: '切换明暗',
                onPressed: () => setState(() => dark = !night),
                icon: Icon(night ? Icons.dark_mode : Icons.light_mode)),
            IconButton(
                tooltip: '旋转',
                onPressed: () => setState(() {
                      final oldWidth = width;
                      width = height;
                      height = oldWidth;
                    }),
                icon: const Icon(Icons.screen_rotation)),
          ]),
          Wrap(spacing: 6, children: [
            for (final size in const [
              Size(320, 700),
              Size(390, 844),
              Size(840, 780),
              Size(1440, 900)
            ])
              ActionChip(
                  label: Text('${size.width.toInt()}×${size.height.toInt()}'),
                  onPressed: () => setState(() {
                        width = size.width;
                        height = size.height;
                      }))
          ]),
          if (!manifest.id.startsWith('user-'))
            DropdownButton<String>(
                isExpanded: true,
                value: manifest.classic ? manifest.id : manifest.toneName,
                items: [
                  for (final choice in manifest.classic
                      ? ThemeRegistry.all.where((m) => m.classic)
                      : manifest.variants.map((v) => manifest.withTone(v.$2)))
                    DropdownMenuItem(
                        value: choice.classic ? choice.id : choice.toneName,
                        child: Text(choice.toneName))
                ],
                onChanged: (value) => setState(() => manifest = manifest.classic
                    ? ThemeRegistry.lookup(value)
                    : manifest.withTone(manifest.variants
                        .firstWhere((v) => v.$1 == value)
                        .$2))),
          _slider('宽', width, 320, 1920, (v) => setState(() => width = v)),
          _slider('高', height, 320, 1920, (v) => setState(() => height = v)),
          _slider('字号 %', scale * 100, 80, 200,
              (v) => setState(() => scale = v / 100)),
          const Text('使用示例记录，按比例缩放。这里的调整不会更改正在使用的主题。'),
        ]);
    return Scaffold(
        appBar: AppBar(title: const Text('尺寸预览')),
        body: SafeArea(
            child: LayoutBuilder(
                builder: (_, box) => box.maxWidth >= 760
                    ? Row(children: [
                        SizedBox(width: 320, child: controls),
                        Expanded(child: preview)
                      ])
                    : Column(children: [
                        Expanded(flex: 3, child: preview),
                        Expanded(flex: 2, child: controls)
                      ]))));
  }
}
