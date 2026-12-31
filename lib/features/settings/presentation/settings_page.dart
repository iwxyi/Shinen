import 'dart:async';
import '../../../core/theme/life_options.dart';
import '../../../core/theme/preview_plan.dart';
import '../../../core/theme/life_scene.dart';
import '../../../core/theme/memory_atlas.dart';
import '../../../core/theme/conversation_views.dart';
import 'dart:convert';
import 'dart:typed_data';
import '../../../core/theme/theme_bundle.dart';
import 'package:file_picker/file_picker.dart';
import 'package:uuid/uuid.dart';
import '../../../core/theme/theme_pack.dart';
import '../../../data/services/diary_file_exporter.dart';
import 'package:flutter/material.dart';
import '../../../core/theme/memory_cards.dart';

import '../../../app/theme_controller.dart';
import '../../../core/routing/app_routes.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/scene_paper.dart';
import '../../../core/theme/theme_engine.dart';
import '../../../core/theme/theme_guide.dart';
import '../../../core/theme/theme_tabs.dart';
import '../../../core/theme/today_template.dart';
import '../../../data/models/diary_version.dart';
import '../../../data/repositories/app_auth_repository.dart';
import '../../../data/repositories/developer_settings_repository.dart';
import '../../../data/services/local_data_cleanup.dart';
import '../../../data/services/shinen_mcp_bridge.dart';
import 'settings_tool_tiles.dart';

part 'theme_center.dart';
part 'life_preview.dart';

class _CleanupPage extends StatefulWidget {
  const _CleanupPage();

  @override
  State<_CleanupPage> createState() => _CleanupPageState();
}

class _CleanupPageState extends State<_CleanupPage> {
  final _selection = <LocalDataKind>{};
  var _versionCleanup = DiaryVersionCleanup.all;
  late var _counts = loadLocalDataCounts();

  Future<void> _confirmCleanup(BuildContext context) async {
    final selected = Set.of(_selection);
    final versionCleanup = _versionCleanup;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('确认永久删除？'),
        scrollable: true,
        content: Text([
          '将永久删除以下选中的数据。',
          for (final kind in LocalDataKind.values)
            if (selected.contains(kind))
              kind == LocalDataKind.versions
                  ? '• ${kind.label} · ${versionCleanup.label}'
                  : '• ${kind.label}',
          if (selected.contains(LocalDataKind.versions)) '版本记录的删除会随 WebDAV 同步。',
        ].join('\n')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认清空'),
          ),
        ],
      ),
    );
    if (!context.mounted || confirmed != true) return;
    final navigator = Navigator.of(context, rootNavigator: true);
    final progress = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(
        canPop: false,
        child: AlertDialog(content: Text('正在清空数据…')),
      ),
    );
    navigator.push(progress);
    var message = '已清理选中的数据';
    try {
      final queued =
          await clearLocalData(selected, versionCleanup: versionCleanup);
      if (queued > 0) {
        message = '已清空选中的资料，$queued 篇日记已加入队列。继续后开始整理。';
      }
      if (selected.contains(LocalDataKind.settings)) {
        await themeController.reload();
      }
    } catch (_) {
      message = '未能完成清空，请检查后台任务后重试。';
    } finally {
      if (progress.isActive) navigator.removeRoute(progress);
    }
    if (context.mounted) {
      setState(() {
        _selection.clear();
        _counts = loadLocalDataCounts();
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('清空数据')),
      body: FutureBuilder<Map<LocalDataKind, String>>(
        future: _counts,
        builder: (context, snapshot) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            for (final kind in LocalDataKind.values)
              ListTile(
                leading: Checkbox(
                  semanticLabel: kind.label,
                  value: _selection.contains(kind),
                  onChanged: (checked) => setState(() {
                    if (checked == true) {
                      _selection.add(kind);
                    } else {
                      _selection.remove(kind);
                    }
                  }),
                ),
                title: Text(
                  kind.label,
                  style: kind == LocalDataKind.diaries
                      ? TextStyle(color: Theme.of(context).colorScheme.error)
                      : null,
                ),
                subtitle: Text(snapshot.data?[kind] ??
                    (snapshot.hasError ? '数量读取失败' : '正在统计…')),
                trailing: kind == LocalDataKind.versions
                    ? DropdownButton<DiaryVersionCleanup>(
                        value: _versionCleanup,
                        items: [
                          for (final mode in DiaryVersionCleanup.values)
                            DropdownMenuItem(
                                value: mode, child: Text(mode.label)),
                        ],
                        onChanged: (mode) {
                          if (mode == null) return;
                          setState(() {
                            _versionCleanup = mode;
                            _selection.add(kind);
                          });
                        },
                      )
                    : null,
                onTap: () => setState(() {
                  if (!_selection.remove(kind)) _selection.add(kind);
                }),
                onLongPress: kind == LocalDataKind.versions
                    ? null
                    : () => _showPreview(kind),
              ),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: FilledButton(
            onPressed:
                _selection.isEmpty ? null : () => _confirmCleanup(context),
            child: const Text('下一步'),
          ),
        ),
      ),
    );
  }

  void _showPreview(LocalDataKind kind) {
    final preview = loadLocalDataPreview(kind);
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(kind.label),
        content: SizedBox(
          width: 420,
          height: 280,
          child: FutureBuilder<List<String>>(
            future: preview,
            builder: (context, snapshot) {
              if (snapshot.hasError) return const Center(child: Text('明细读取失败'));
              final items = snapshot.data;
              if (items == null)
                return const Center(child: CircularProgressIndicator());
              if (items.isEmpty) return const Center(child: Text('暂无数据'));
              return ListView.builder(
                itemCount: items.length,
                itemBuilder: (context, index) => ListTile(
                  dense: true,
                  title: Text(items[index],
                      maxLines: 2, overflow: TextOverflow.ellipsis),
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('关闭')),
        ],
      ),
    );
  }
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Card(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                _ThemeModeSection(),
                Divider(height: 1),
                _PaletteSection(),
              ])),
          const SizedBox(height: 18),
          Card(
            child: ListTile(
              leading: const Icon(Icons.auto_awesome_outlined),
              title: const Text('自定义 AI'),
              subtitle: const Text('官方或 OpenAI 兼容接口'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).pushNamed(AppRoutes.customAi),
            ),
          ),
          const SizedBox(height: 18),
          const _DeveloperModeSection(),
          const SizedBox(height: 18),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.cloud_sync_outlined),
                  title: const Text('WebDAV 云同步'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).pushNamed(AppRoutes.webDavSync),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.lock_outline),
                  title: const Text('日记锁'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () =>
                      Navigator.of(context).pushNamed(AppRoutes.diaryLock),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.import_export_outlined),
                  title: const Text('导入导出'),
                  subtitle: const Text('TXT 导入，文本或 JSON 导出'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context)
                      .pushNamed(AppRoutes.diaryImportExport),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.delete_outline),
                  title: const Text('回收站'),
                  subtitle: const Text('保留 90 天'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () =>
                      Navigator.of(context).pushNamed(AppRoutes.recycleBin),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.delete_sweep_outlined),
                  title: const Text('清空数据'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                        builder: (_) => const _CleanupPage()),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DeveloperModeSection extends StatefulWidget {
  const _DeveloperModeSection();

  @override
  State<_DeveloperModeSection> createState() => _DeveloperModeSectionState();
}

class _DeveloperModeSectionState extends State<_DeveloperModeSection> {
  final _repository = const DeveloperSettingsRepository();
  final _authRepository = const AppAuthRepository();
  late Future<bool> _enabledFuture = _repository.isDeveloperModeEnabled();
  late Future<String> _backendBaseUrlFuture = _authRepository.loadBaseUrl();

  Future<void> _setEnabled(bool value) async {
    await _repository.setDeveloperModeEnabled(value);
    if (!value) await ShinenMcpBridge.instance.disconnect();
    if (!mounted) return;
    setState(() {
      _enabledFuture = Future.value(value);
    });
  }

  Future<void> _editBackendBaseUrl() async {
    final current = await _authRepository.loadBaseUrl();
    if (!mounted) return;
    final controller = TextEditingController(text: current);
    try {
      final value = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('后端地址'),
          content: TextField(
            controller: controller,
            autofocus: true,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(
              hintText: AppAuthRepository.defaultBaseUrl,
              border: OutlineInputBorder(),
            ),
            onSubmitted: (_) => Navigator.of(context).pop(controller.text),
          ),
          actions: [
            TextButton(
              onPressed: () =>
                  Navigator.of(context).pop(AppAuthRepository.defaultBaseUrl),
              child: const Text('恢复默认'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(controller.text),
              child: const Text('保存'),
            ),
          ],
        ),
      );
      if (value == null) return;
      await _authRepository.saveBaseUrl(value);
      if (!mounted) return;
      setState(() {
        _backendBaseUrlFuture = _authRepository.loadBaseUrl();
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('后端地址已保存')),
      );
    } finally {
      controller.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<bool>(
      future: _enabledFuture,
      builder: (context, snapshot) {
        final enabled = snapshot.data ?? false;
        return Card(
          child: Column(
            children: [
              SwitchListTile(
                secondary: const Icon(Icons.bug_report_outlined),
                title: const Text('开发者模式'),
                subtitle: const Text('显示 AI 后台进度、来源、错误和调试信息'),
                value: enabled,
                onChanged: _setEnabled,
              ),
              if (enabled) ...[
                const Divider(height: 1),
                const McpStatusTile(),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.auto_awesome_motion_outlined),
                  title: const Text('AI 调试'),
                  subtitle: const Text('查看后台进度、阶段日志和失败原因'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () =>
                      Navigator.of(context).pushNamed(AppRoutes.aiDebug),
                ),
                const Divider(height: 1),
                FutureBuilder<String>(
                  future: _backendBaseUrlFuture,
                  builder: (context, snapshot) {
                    return ListTile(
                      leading: const Icon(Icons.dns_outlined),
                      title: const Text('后端地址'),
                      subtitle: Text(
                        snapshot.data ?? AppAuthRepository.defaultBaseUrl,
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: _editBackendBaseUrl,
                    );
                  },
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _ThemeModeSection extends StatelessWidget {
  const _ThemeModeSection();

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: themeController,
      builder: (context, _) {
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: [
                Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.brightness_6_outlined),
                  const SizedBox(width: 16),
                  Text('日夜间', style: Theme.of(context).textTheme.titleMedium),
                ]),
                SegmentedButton<ThemeMode>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: ThemeMode.system, label: Text('跟随')),
                    ButtonSegment(value: ThemeMode.light, label: Text('日间')),
                    ButtonSegment(value: ThemeMode.dark, label: Text('夜间')),
                  ],
                  selected: {themeController.themeMode},
                  onSelectionChanged: (v) =>
                      themeController.setThemeMode(v.first),
                ),
              ]),
        );
      },
    );
  }
}

class _PaletteSection extends StatelessWidget {
  const _PaletteSection();

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
        animation: themeController,
        builder: (context, _) {
          final palette = themeController.current;
          return ListTile(
            leading: const Icon(Icons.palette_outlined),
            title: const Text('主题设置'),
            subtitle: Text('${palette.familyName} · ${palette.toneName}'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => const _ThemeSettingsPage())),
          );
        });
  }
}

class ThemeSample extends StatelessWidget {
  const ThemeSample(
      {super.key,
      required this.manifest,
      this.grouped = false,
      this.onColors,
      this.onAction,
      required this.selected,
      required this.onTap});
  final ThemeManifest manifest;
  final bool selected;
  final bool grouped;
  final VoidCallback? onColors;
  final ValueChanged<String>? onAction;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme =
        manifest.resolve(dark: Theme.of(context).brightness == Brightness.dark);
    final colors = theme.colorScheme;
    return Theme(
        data: theme,
        child: Semantics(
          selected: selected,
          button: true,
          child: Material(
            color: colors.surface,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(
                    color: selected ? colors.primary : colors.outline,
                    width: selected ? 2 : 1)),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
                onTap: onTap,
                child: Padding(
                  padding: const EdgeInsets.all(3),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (onAction != null)
                          _PreviewMenu(
                              item: manifest,
                              onAction: onAction!,
                              child: _LayoutPreview(manifest: manifest))
                        else
                          _LayoutPreview(manifest: manifest),
                        Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 4),
                            child: Row(children: [
                              Expanded(
                                  child: Text(
                                      grouped
                                          ? manifest.familyName
                                          : manifest.name,
                                      style: theme.textTheme.titleMedium)),
                              if (onColors != null)
                                Flexible(
                                    child: TextButton.icon(
                                        key: ValueKey('colors-${manifest.id}'),
                                        onPressed: onColors,
                                        style: TextButton.styleFrom(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 4)),
                                        icon: const Icon(Icons.palette_outlined,
                                            size: 17),
                                        label: Text(manifest.toneName))),
                              if (selected)
                                Icon(Icons.check_circle, color: colors.primary),
                            ])),
                      ]),
                )),
          ),
        ));
  }
}

class _PreviewMenu extends StatefulWidget {
  const _PreviewMenu(
      {required this.item, required this.onAction, required this.child});
  final ThemeManifest item;
  final ValueChanged<String> onAction;
  final Widget child;
  @override
  State<_PreviewMenu> createState() => _PreviewMenuState();
}

class _PreviewMenuState extends State<_PreviewMenu> {
  final menu = MenuController();
  bool hovered = false, focused = false, playing = false;
  Timer? hoverDelay;
  @override
  void dispose() {
    hoverDelay?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final custom = themeController.installedById(item.id) != null;
    final visible = hovered || focused;
    Widget action(String key, String label, IconData icon) => MenuItemButton(
        leadingIcon: Icon(icon),
        onPressed: () => widget.onAction(key),
        child: Text(label));
    return MouseRegion(
        onEnter: (_) {
          setState(() => hovered = true);
          hoverDelay?.cancel();
          if (!themeController.ambient ||
              MediaQuery.disableAnimationsOf(context) ||
              themeController.lifeFor(item).motion == LifeMotion.still) return;
          hoverDelay = Timer(const Duration(seconds: 1), () {
            if (mounted &&
                hovered &&
                ModalRoute.of(context)?.isCurrent == true) {
              setState(() => playing = true);
            }
          });
        },
        onExit: (_) {
          hoverDelay?.cancel();
          setState(() {
            hovered = false;
            playing = false;
          });
        },
        child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onLongPress: () => menu.open(),
            child: Stack(children: [
              playing &&
                      themeController.ambient &&
                      !MediaQuery.disableAnimationsOf(context) &&
                      themeController.lifeFor(item).motion !=
                          LifeMotion.still &&
                      ModalRoute.isCurrentOf(context) == true
                  ? LifeScope(
                      options: themeController.lifeFor(item),
                      child: _LayoutPreview(manifest: item, live: true))
                  : widget.child,
              Positioned(
                  top: 6,
                  right: 6,
                  child: MenuAnchor(
                      controller: menu,
                      consumeOutsideTap: true,
                      menuChildren: [
                        action('export', '导出主题包', Icons.file_download_outlined),
                        action('copy', '混搭副本', Icons.copy_outlined),
                        if (custom) ...[
                          action('edit', '编辑并更新', Icons.edit_outlined),
                          if (themeController.canRollback(item.id))
                            action('rollback', '回退上一版', Icons.undo),
                          action('remove', '卸载', Icons.delete_outline)
                        ]
                      ],
                      builder: (ctx, controller, _) => Focus(
                          onFocusChange: (v) => setState(() => focused = v),
                          child: IgnorePointer(
                              ignoring: !visible,
                              child: Opacity(
                                  opacity: visible ? 1 : 0,
                                  child: IconButton.filledTonal(
                                      tooltip: '管理主题',
                                      onPressed: () => controller.isOpen
                                          ? controller.close()
                                          : controller.open(),
                                      icon: const Icon(Icons.more_horiz)))))))
            ])));
  }
}

/// Use the live templates with fixed examples, isolated from app state and scroll.
class _LayoutPreview extends StatelessWidget {
  static final _dates = Future.value({
    for (int i = 1; i < 23; i += 2)
      'demo-$i': '2026-12-${i.toString().padLeft(2, '0')}'
  });
  const _LayoutPreview(
      {required this.manifest,
      this.size = const Size(840, 510),
      this.scale = 1,
      this.fit = BoxFit.fitWidth,
      this.weather = "晴",
      this.live = false,
      this.demo,
      this.desk,
      this.onDeskChanged,
      this.select,
      this.page = 0,
      this.notice,
      this.interactive = false});
  final bool live, interactive;
  final String weather;
  final Map<String, String>? demo;
  final DeskLayout? desk;
  final ValueChanged<DeskLayout>? onDeskChanged;
  final ValueChanged<int>? select;
  final ValueChanged<String>? notice;
  final int page;
  final ThemeManifest manifest;
  final Size size;
  final double scale;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final layout = ThemeLayout.of(context);
    final sample = demo;
    final history = sample == null ? null : LifeHistory(sample);
    final now = DateTime.now();
    final day = now.toIso8601String().substring(0, 10);
    final ids = history?.index.byMonth[day.substring(0, 7)]?[day];
    final entryCount = sample == null ? 2 : ids?.length ?? 0;
    void read(String id, BuildContext _) =>
        notice?.call('示例日记 · ${sample?[id] ?? id}');
    final data = TodayModules(
      dates: sample == null ? _dates : Future.value(sample),
      openMemory: read,
      weather: Future.value(weather),
      desk: desk ?? ThemeLayout.of(context).desk,
      saveDesk: onDeskChanged,
      date: SceneDate(
          date: DateTime.now(),
          subtitle: weather == '晴'
              ? '晴 · 23°C'
              : weather == '雨'
                  ? '雨 · 16°C'
                  : '雪 · -2°C'),
      stories: [
        for (final (i, (title, excerpt)) in [
          (
            '写在扉页',
            manifest.id.startsWith('user-')
                ? manifest.description
                : manifest.discovery
          ),
          if (entryCount >= 2) ('翻阅提示', manifest.description),
          for (int i = 3; i <= entryCount; i++)
            (
              '第 $i 篇 · ${const [
                '午后的风',
                '窗边的光',
                '回家的路',
                '晚霞',
                '翻开旧书',
                '热茶',
                '日落',
                '夜色'
              ][i - 3]}',
              const [
                '风吹动了窗帘。',
                '一小片阳光落在书角。',
                '路过那家熟悉的花店。',
                '天边的云渐渐变红。',
                '书里还夹着去年的车票。',
                '刚泡好的茶冒着热气。',
                '沿河散步，看太阳落下。',
                '街灯一盏盏亮了。'
              ][i - 3]
            ),
        ].take(entryCount).indexed)
          TodayStory(
              id: ids?[i] ?? title,
              title: title,
              excerpt: excerpt,
              open: (ctx) => read(ids?[i] ?? title, ctx))
      ],
      loading: false,
      write: (_) => notice?.call('预览中不会写入日记'),
      search: () => notice?.call('这里仅展示示例数据'),
      progress: Card(
          child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('时光刻度', style: theme.textTheme.titleLarge),
                    const SizedBox(height: 18),
                    if (history != null)
                      Text(
                          '累计 ${history.days} 天 · ${history.index.entryCount} 篇'),
                    LinearProgressIndicator(
                        value: now.day /
                            DateUtils.getDaysInMonth(now.year, now.month)),
                  ]))),
      memories: Padding(
          padding: const EdgeInsets.all(20),
          child: Text(history == null
              ? '往日回忆'
              : history.days > 1
                  ? '往日回忆  ·  ${history.first!.toIso8601String().substring(0, 10)}'
                  : '记录更多日子后，在这里重温往事')),
      queue: const SizedBox.shrink(),
      summary: const SizedBox.shrink(),
    );
    final body = switch (page) {
      1 => ListView(padding: const EdgeInsets.all(16), children: [
          MemoryAtlas(
              kind: layout.history == HistoryLayout.classic
                  ? HistoryLayout.archive
                  : layout.history,
              dates: sample ?? const {},
              open: read),
          if (history != null)
            LifeData(history: history, weather: '', child: const LifeTimeline())
        ]),
      2 => ListView(padding: const EdgeInsets.all(16), children: [
          ConversationCover(starters: const [
            (Icons.wb_sunny_outlined, '今天的心情', '聊聊今天发生的事', '今天的心情'),
            (Icons.menu_book, '回看往事', '翻开一段旧日记', '回看往事')
          ], onChoose: (v) => notice?.call('模拟对话 · $v'))
        ]),
      3 => ListView(padding: const EdgeInsets.all(16), children: [
          const Card(
              child: ListTile(
                  leading: CircleAvatar(child: Icon(Icons.person_outline)),
                  title: Text('示例用户'))),
          if (history != null)
            LifeData(history: history, weather: '', child: const LifeTimeline())
        ]),
      _ => TodayTemplate(data, key: sample == null ? null : ObjectKey(sample))
    };
    final examples = {
      for (final story in data.stories)
        story.id: (title: story.title, excerpt: story.excerpt)
    };
    final viewport = MediaQuery(
      data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(scale),
          disableAnimations: !live ||
              MediaQuery.disableAnimationsOf(context) ||
              !themeController.ambient),
      child: PrimaryScrollController.none(
          child: ThemeShell(
              selectedIndex: page,
              onSelect: select ?? (_) {},
              child: MemorySource(
                  snapshot: sample,
                  load: (keys) async => {
                        for (final id in keys)
                          id: examples[id] ??
                              (
                                title: '示例日记 · ${sample?[id] ?? "往日"}',
                                excerpt: manifest.discovery
                              )
                      },
                  child: body))),
    );
    if (interactive) return HeroMode(enabled: false, child: viewport);
    return ExcludeSemantics(
        child: ExcludeFocus(
            child: IgnorePointer(
                child: HeroMode(
      enabled: false,
      child: FittedBox(
          fit: fit, child: SizedBox.fromSize(size: size, child: viewport)),
    ))));
  }
}
