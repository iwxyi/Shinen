import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:trace_stone/core/theme/mark_button.dart';
import 'package:trace_stone/core/theme/shinen_mark.dart';
import 'package:trace_stone/core/theme/theme_engine.dart';

void main() => runApp(const MarkLab());

class MarkLab extends StatefulWidget {
  const MarkLab({super.key});
  @override
  State<MarkLab> createState() => _LabState();
}

class _LabState extends State<MarkLab> with SingleTickerProviderStateMixin {
  static const presets = {
    '初次记录': [1, 1, 1, 1, 1, 0],
    '截图示例': [2, 14, 127, 1, 5, 1],
    '昼夜均衡': [3, 26, 365, 15, 60, 30],
    '深夜书写': [5, 60, 1250, 30, 100, 86],
    '十年拾光': [10, 120, 3650, 24, 128, 79],
  };
  static const skies = ['圆日', '浮光', '弦月', '星月'];
  final families = [
    ThemeRegistry.baseline,
    ...ThemeRegistry.all.where((m) => !m.classic)
  ];
  final classic = ThemeRegistry.all.where((m) => m.classic).toList();
  late final motion = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1500), value: 1);
  var stats = [...presets['截图示例']!];
  var shape = <int>[];
  bool dark = false, slow = false, direct = false;
  int family = 0, tone = 0;
  ThemeData? resolved;
  ThemeManifest get manifest => family == 0
      ? classic[tone]
      : families[family].withTone(families[family].variants[tone].$2);
  ThemeData get palette => resolved ??= manifest.resolve(dark: dark);
  MarkGrowth get growth => MarkGrowth(
      years: stats[0],
      months: stats[1],
      days: stats[2],
      recentEntries: stats[3],
      samples: stats[4],
      nights: stats[5]);
  @override
  void dispose() {
    motion.dispose();
    super.dispose();
  }

  void apply(VoidCallback change) {
    motion.stop();
    motion.value = 1;
    setState(change);
  }

  void change(int index, int next) {
    apply(() {
      if (direct) {
        shape[index] = next;
        return;
      }
      stats[index] = next;
      if (index == 4) stats[5] = math.min(stats[5], next);
    });
  }

  void play() {
    if (motion.isAnimating) {
      motion.stop();
      setState(() {});
      return;
    }
    motion.forward(from: motion.value == 1 ? 0 : motion.value);
  }

  void switchMode(bool manual) {
    if (manual == direct) return;
    apply(() {
      final g = growth;
      if (manual) {
        shape = [
          g.rings,
          g.bend,
          (100 * g.opening).round(),
          (100 * g.strength).round(),
          skies.indexOf(g.skyName)
        ];
      }
      direct = manual;
    });
  }

  ShinenMark painter(double t, bool small) {
    final p = growth.painter(palette, small: small, progress: t);
    if (!direct) return p;
    return ShinenMark(
        ink: p.ink,
        accent: p.accent,
        small: small,
        progress: t,
        rings: shape[0],
        bend: shape[1],
        opening: shape[2] / 100,
        strength: shape[3] / 100,
        moon: shape[4] >= 2,
        twilight: shape[4] == 1 || shape[4] == 2);
  }

  Widget choice(
      String label, List<String> names, int value, ValueChanged<int> onChange) {
    return DropdownButtonFormField<int>(
        key: ValueKey((label, family, tone, value)),
        initialValue: value,
        isExpanded: true,
        menuMaxHeight: 380,
        decoration: InputDecoration(
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
            labelText: label,
            isDense: true,
            border:
                OutlineInputBorder(borderRadius: BorderRadius.circular(12))),
        items: [
          for (int i = 0; i < names.length; i++)
            DropdownMenuItem(
                value: i,
                child: Text(names[i], overflow: TextOverflow.ellipsis))
        ],
        onChanged: (i) {
          if (i != null) onChange(i);
        });
  }

  Widget knob(
      BuildContext c, int index, String label, int min, int max, String suffix,
      {bool quadratic = false}) {
    final n = (direct ? shape : stats)[index];
    final enabled = max > min;
    final fraction = enabled ? (n - min) / (max - min) : 0.0;
    final color = Theme.of(c).colorScheme;
    Future<void> edit() async {
      String input = '$n';
      final result = await showDialog<int>(
          context: c,
          builder: (d) => AlertDialog(
                  title: Text(label),
                  content: TextFormField(
                      autofocus: true,
                      initialValue: input,
                      keyboardType:
                          TextInputType.numberWithOptions(signed: min < 0),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'^-?[0-9]*'))
                      ],
                      decoration: InputDecoration(
                          helperText: '$min – $max', suffixText: suffix),
                      onChanged: (s) => input = s,
                      onFieldSubmitted: (s) =>
                          Navigator.pop(d, int.tryParse(s))),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(d),
                        child: const Text('取消')),
                    FilledButton(
                        onPressed: () => Navigator.pop(d, int.tryParse(input)),
                        child: const Text('确定'))
                  ]));
      if (mounted && result != null) change(index, result.clamp(min, max));
    }

    return SizedBox(
        height: 56,
        child: Row(children: [
          SizedBox(
              width: 86,
              child: Text(label,
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w500))),
          Expanded(
              child: Slider(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                  key: ValueKey((direct, index)),
                  semanticFormatterCallback: (v) => '$n$suffix',
                  value: quadratic ? math.sqrt(fraction) : fraction,
                  onChanged: enabled
                      ? (v) => change(index,
                          min + ((max - min) * (quadratic ? v * v : v)).round())
                      : null)),
          SizedBox(
              width: 72,
              child: TextButton(
                  style: TextButton.styleFrom(
                      backgroundColor: color.primary.withValues(alpha: .07),
                      padding: EdgeInsets.zero,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10))),
                  onPressed: enabled ? edit : null,
                  child: Text('$n$suffix',
                      style: const TextStyle(
                          fontFeatures: [FontFeature.tabularFigures()]))))
        ]));
  }

  Widget controls(BuildContext c) {
    final theme = Theme.of(c);
    final m = families[family];
    final colors = family == 0
        ? classic.map((p) => p.name).toList()
        : m.variants.map((v) => v.$1).toList();
    final years = stats[0], months = stats[1], days = stats[2];
    final unusual = months < years ||
        months > years * 12 ||
        days < months ||
        days > months * 31 ||
        days > years * 366 ||
        days == 0 && stats[3] > 0;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
            flex: 6,
            child: choice(
                '主题',
                families.map((p) => p.familyName).toList(),
                family,
                (i) => apply(() {
                      family = i;
                      tone = 0;
                      resolved = null;
                    }))),
        const SizedBox(width: 10),
        Expanded(
            flex: 5,
            child: choice(
                '配色',
                colors,
                tone,
                (i) => apply(() {
                      tone = i;
                      resolved = null;
                    }))),
      ]),
      const SizedBox(height: 18),
      SegmentedButton<bool>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: false, label: Text('模拟统计')),
            ButtonSegment(value: true, label: Text('直接调形'))
          ],
          selected: {direct},
          onSelectionChanged: (v) => switchMode(v.first)),
      const SizedBox(height: 12),
      if (!direct) ...[
        Wrap(spacing: 6, runSpacing: 4, children: [
          for (final e in presets.entries)
            ChoiceChip(
                selected: stats.join(',') == e.value.join(','),
                showCheckmark: false,
                visualDensity: VisualDensity.compact,
                labelPadding: EdgeInsets.zero,
                label: Text(e.key, style: const TextStyle(fontSize: 12)),
                onSelected: (_) => apply(() => stats = [...e.value]))
        ]),
        knob(c, 0, '记录年份', 0, 20, ' 年'),
        knob(c, 1, '有记录的月份', 0, 240, ' 月', quadratic: true),
        knob(c, 2, '累计记录日', 0, 7300, ' 天', quadratic: true),
        knob(c, 3, '近 30 天篇数', 0, 60, ' 篇'),
        knob(c, 4, '动笔样本', 0, 128, ' 天'),
        knob(c, 5, '其中夜间', 0, stats[4], ' 天'),
        Text(unusual ? '这组年月和天数无法同时出现，当前仅用于单项对照。' : '统计量可独立调整，点右侧数字可精确输入。',
            style: theme.textTheme.bodySmall?.copyWith(
                color: unusual
                    ? theme.colorScheme.error
                    : theme.colorScheme.onSurfaceVariant)),
      ] else ...[
        knob(c, 0, '年轮数量', 2, 4, ' 条'),
        knob(c, 1, '弧度档位', -4, 4, ''),
        knob(c, 2, '书页开度', 0, 100, '%'),
        knob(c, 3, '渐变强度', 0, 100, '%'),
        const SizedBox(height: 14),
        choice('日月形态', skies, shape[4], (v) => change(4, v)),
        const SizedBox(height: 20),
        const Text('直接调形只改变预览。切回模拟统计时，恢复按记录计算的结果。'),
      ],
    ]);
  }

  Widget preview(BuildContext c, double maxHeight) {
    final p = painter(1, false);
    final g = growth;
    final scheme = palette.colorScheme;
    final tiny = maxHeight < 330;
    final size =
        math.min(300.0, math.max(88.0, maxHeight - (tiny ? 123 : 218)));
    String percent(double f) => '${(100 * f).toStringAsFixed(1)}%';
    Widget readout(String name, String value) => Expanded(
            child: Column(children: [
          Text(name, style: Theme.of(c).textTheme.labelSmall),
          const SizedBox(height: 3),
          FittedBox(
              child: Text(value,
                  style: TextStyle(
                      fontSize: tiny ? 14 : 17,
                      fontWeight: FontWeight.w600,
                      color: scheme.primary)))
        ]));
    String hex(Color v) =>
        '#${v.toARGB32().toRadixString(16).substring(2).toUpperCase()}';
    Widget swatch(Color v) => Row(mainAxisSize: MainAxisSize.min, children: [
          CircleAvatar(radius: 6, backgroundColor: v),
          const SizedBox(width: 5),
          Text(hex(v), style: const TextStyle(fontSize: 12))
        ]);
    return DecoratedBox(
        decoration: BoxDecoration(
            color: scheme.surface, borderRadius: BorderRadius.circular(24)),
        child: Padding(
            padding: EdgeInsets.all(tiny ? 10 : 20),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (!tiny)
                Row(children: [
                  Text('实时预览', style: Theme.of(c).textTheme.titleSmall),
                  const Spacer(),
                  swatch(p.ink),
                  const SizedBox(width: 12),
                  swatch(p.accent),
                ]),
              AnimatedBuilder(
                  animation: motion,
                  builder: (c, _) => Column(children: [
                        GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: play,
                            child: RepaintBoundary(
                                child: CustomPaint(
                                    size: Size.square(size),
                                    painter: painter(motion.value, false)))),
                        Row(children: [
                          IconButton(
                              tooltip: motion.isAnimating ? '暂停' : '播放',
                              onPressed: play,
                              icon: Icon(motion.isAnimating
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded)),
                          Expanded(
                              child: Slider(
                                  value: motion.value,
                                  onChanged: (v) {
                                    motion.stop();
                                    motion.value = v;
                                  })),
                          Text('${(motion.value * 1.5).toStringAsFixed(2)} s',
                              style: const TextStyle(fontFeatures: [
                                FontFeature.tabularFigures()
                              ])),
                          IconButton(
                              tooltip: '切换速度',
                              onPressed: () {
                                final playing = motion.isAnimating;
                                setState(() {
                                  slow = !slow;
                                  motion.duration = Duration(
                                      milliseconds: slow ? 3000 : 1500);
                                });
                                if (playing) motion.forward();
                              },
                              icon: Text(slow ? '½×' : '1×')),
                        ]),
                      ])),
              const Divider(height: 14),
              Row(children: [
                readout('年轮', '${p.rings} 条'),
                readout('弧度', '${p.bend > 0 ? "+" : ""}${p.bend * 2}°'),
                readout('书页', percent(p.opening)),
                readout('渐变', percent(p.strength)),
                readout('日月', direct ? skies[shape[4]] : g.skyName),
              ]),
              if (!tiny) ...[
                const SizedBox(height: 14),
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  CustomPaint(
                      size: const Size.square(37), painter: painter(1, true)),
                  const SizedBox(width: 10),
                  Flexible(
                      child: Text(direct ? '标题栏预览' : g.skySummary,
                          style: Theme.of(c).textTheme.bodyMedium))
                ])
              ]
            ])));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = palette.colorScheme;
    return MaterialApp(
        debugShowCheckedModeBanner: false,
        themeAnimationDuration: Duration.zero,
        theme: ThemeData(
            useMaterial3: true,
            colorScheme: scheme,
            fontFamilyFallback: const ['ShinenUICJK'],
            sliderTheme: const SliderThemeData(
                trackHeight: 4,
                thumbShape: RoundSliderThumbShape(enabledThumbRadius: 7))),
        home: Scaffold(
            backgroundColor: Color.alphaBlend(
                scheme.primary.withValues(alpha: .065), scheme.surface),
            body: SafeArea(child: LayoutBuilder(builder: (c, box) {
              final wide = box.maxWidth >= 800 && box.maxHeight >= 490;
              final height = box.maxHeight - 66;
              final panel = SingleChildScrollView(
                  padding: EdgeInsets.all(wide ? 22 : 14), child: controls(c));
              return Center(
                  child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1100),
                      child: Padding(
                          padding:
                              EdgeInsets.symmetric(horizontal: wide ? 24 : 10),
                          child: Column(children: [
                            SizedBox(
                                height: 60,
                                child: Row(children: [
                                  Text('印记实验室',
                                      style: Theme.of(c)
                                          .textTheme
                                          .titleLarge
                                          ?.copyWith(
                                              fontWeight: FontWeight.w700)),
                                  if (wide) ...[
                                    const SizedBox(width: 18),
                                    const Text('仅模拟，不读取或修改日记')
                                  ],
                                  const Spacer(),
                                  IconButton(
                                      tooltip: dark ? '日间模式' : '夜间模式',
                                      onPressed: () => apply(() {
                                            dark = !dark;
                                            resolved = null;
                                          }),
                                      icon: Icon(dark
                                          ? Icons.light_mode_outlined
                                          : Icons.dark_mode_outlined)),
                                  IconButton(
                                      tooltip: '恢复示例',
                                      onPressed: () => apply(() {
                                            family = 0;
                                            tone = 0;
                                            resolved = null;
                                            dark = false;
                                            direct = false;
                                            stats = [...presets['截图示例']!];
                                            slow = false;
                                            motion.duration = const Duration(
                                                milliseconds: 1500);
                                          }),
                                      icon: const Icon(Icons.restart_alt)),
                                ])),
                            Expanded(
                                child: wide
                                    ? Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                            Expanded(child: preview(c, height)),
                                            const SizedBox(width: 24),
                                            Expanded(
                                                child: Material(
                                                    color: scheme.surface,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            24),
                                                    clipBehavior:
                                                        Clip.antiAlias,
                                                    child: panel))
                                          ])
                                    : height < 390
                                        ? SingleChildScrollView(
                                            child: Column(children: [
                                            preview(c, 240),
                                            Padding(
                                                padding:
                                                    const EdgeInsets.all(12),
                                                child: controls(c))
                                          ]))
                                        : Column(children: [
                                            preview(
                                                c, math.min(320, height * .44)),
                                            Expanded(child: panel)
                                          ])),
                            const SizedBox(height: 6),
                          ]))));
            }))));
  }
}
