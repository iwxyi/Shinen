import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'theme_style.dart';
export 'theme_style.dart';

enum TodayLayout {
  feed,
  newspaper,
  book,
  dashboard,
  retro,
  galaxy,
  rings,
  garden,
  study,
  ink,
  glass,
  board,
  cabinet,
  reel,
  shelf,
  tear,
  metrics,
  month,
  soft,
  neon,
  issue,
  quest,
  mini,
  sketch,
  loft
}

enum HomeNavigation {
  standard,
  floating,
  adaptiveRail,
  columns,
  bookmarks,
  taskbar
}

enum HistoryLayout {
  classic,
  archive,
  galaxy,
  rings,
  garden,
  editions,
  chapters,
  files,
  almanac,
  scroll,
  mosaic,
  frames,
  spines,
  heat,
  trail
}

enum ChatLayout { bubbles, letters, terminal }

enum ProfileLayout { cards, columns, controlPanel }

enum PaperStyle { original, plain, cream }

enum MotionStyle { normal, still }

enum DeskModule { entries, progress, memories, queue, summary }

@immutable
class DeskLayout {
  const DeskLayout(
      {this.order = DeskModule.values, this.full = const {DeskModule.entries}});
  final List<DeskModule> order;
  final Set<DeskModule> full;

  DeskLayout move(int from, int to) {
    final next = [...order];
    next.insert(to, next.removeAt(from));
    return DeskLayout(order: List.unmodifiable(next), full: full);
  }

  DeskLayout resize(DeskModule item) {
    final next = {...full};
    if (!next.add(item)) next.remove(item);
    return DeskLayout(order: order, full: Set.unmodifiable(next));
  }
}

/// Discrete choices change together while Material interpolates the palette.
@immutable
class ThemeLayout extends ThemeExtension<ThemeLayout> {
  const ThemeLayout(
      {this.today = TodayLayout.feed,
      this.navigation = HomeNavigation.standard,
      this.history = HistoryLayout.classic,
      this.chat = ChatLayout.bubbles,
      this.profile = ProfileLayout.cards,
      this.editor = PaperStyle.original,
      this.reader = PaperStyle.original,
      this.motion = MotionStyle.normal,
      this.icons,
      this.backdrop,
      this.typography,
      this.desk = const DeskLayout(),
      this.style = const ThemeStyle(),
      this.pattern = const []});
  final TodayLayout today;
  final HomeNavigation navigation;
  final HistoryLayout history;
  final ChatLayout chat;
  final ProfileLayout profile;
  final PaperStyle editor;
  final PaperStyle reader;
  final MotionStyle motion;
  final ThemeScene? icons;
  final ThemeScene? backdrop;
  final ThemeScene? typography;
  final DeskLayout desk;
  final ThemeStyle style;
  final List<int> pattern;

  static ThemeLayout of(BuildContext context) =>
      Theme.of(context).extension<ThemeLayout>() ?? const ThemeLayout();

  @override
  ThemeLayout copyWith(
          {TodayLayout? today,
          HomeNavigation? navigation,
          HistoryLayout? history,
          ChatLayout? chat,
          ProfileLayout? profile,
          PaperStyle? editor,
          PaperStyle? reader,
          MotionStyle? motion,
          ThemeScene? icons,
          ThemeScene? backdrop,
          ThemeScene? typography,
          DeskLayout? desk,
          ThemeStyle? style,
          List<int>? pattern}) =>
      ThemeLayout(
          today: today ?? this.today,
          navigation: navigation ?? this.navigation,
          history: history ?? this.history,
          chat: chat ?? this.chat,
          profile: profile ?? this.profile,
          editor: editor ?? this.editor,
          reader: reader ?? this.reader,
          motion: motion ?? this.motion,
          icons: icons ?? this.icons,
          backdrop: backdrop ?? this.backdrop,
          typography: typography ?? this.typography,
          desk: desk ?? this.desk,
          style: style ?? this.style,
          pattern: pattern ?? this.pattern);

  @override
  ThemeLayout lerp(ThemeExtension<ThemeLayout>? other, double t) =>
      other is ThemeLayout && t >= .5 ? other : this;
}

@immutable
class ThemeManifest {
  const ThemeManifest(
    this.id,
    this.palette, {
    String? name,
    String? description,
    this.layout = const ThemeLayout(),
    this.author = '拾年',
    this.license = '内置',
    this.version = 1,
    this.tone,
  })  : _name = name,
        _description = description;

  final String id;
  final String author, license;
  final int version;
  final ThemePalette palette;
  final ThemeScene? tone;
  ThemeManifest withTone(ThemeScene? color) => color == tone
      ? this
      : ThemeManifest(id, palette,
          name: name,
          description: description,
          author: author,
          license: license,
          version: version,
          layout: layout,
          tone: color);
  bool get classic =>
      layout.today == TodayLayout.feed && !id.startsWith('user-');
  String get familyName => classic ? '经典拾年' : name;
  List<(String, ThemeScene?)> get variants => [
        ('原色', null),
        ...switch (layout.today) {
          TodayLayout.study => [
              ('窗外雨', ThemeScene.rain),
              ('茶花木', ThemeScene.letter)
            ],
          TodayLayout.ink => [
              ('青绿山水', ThemeScene.garden),
              ('朱砂', ThemeScene.letter)
            ],
          TodayLayout.glass => [
              ('薄荷', ThemeScene.dawn),
              ('桃晶', ThemeScene.letter)
            ],
          TodayLayout.retro => [
              ('午夜蓝', ThemeScene.blueprint),
              ('沙漠', ThemeScene.film)
            ],
          TodayLayout.newspaper => [
              ('蓝墨', ThemeScene.blueprint),
              ('松烟', ThemeScene.journal)
            ],
          TodayLayout.book => [
              ('玫瑰笺', ThemeScene.letter),
              ('湖水蓝', ThemeScene.blueprint)
            ],
          TodayLayout.galaxy => [
              ('金星', ThemeScene.frost),
              ('星云粉', ThemeScene.letter)
            ],
          TodayLayout.garden => [
              ('蔷薇', ThemeScene.letter),
              ('初雪', ThemeScene.frost)
            ],
          TodayLayout.dashboard => [
              ('雨夜', ThemeScene.rain),
              ('晨光', ThemeScene.dawn)
            ],
          TodayLayout.board => [
              ('海盐', ThemeScene.blueprint),
              ('香草', ThemeScene.garden)
            ],
          TodayLayout.cabinet => [
              ('深海', ThemeScene.rain),
              ('红木', ThemeScene.letter)
            ],
          TodayLayout.reel => [
              ('蓝调', ThemeScene.blueprint),
              ('暗房', ThemeScene.rain)
            ],
          TodayLayout.shelf => [
              ('松木', ThemeScene.garden),
              ('琥珀', ThemeScene.frost)
            ],
          TodayLayout.tear => [
              ('湖蓝', ThemeScene.blueprint),
              ('朱红', ThemeScene.letter)
            ],
          TodayLayout.metrics => [
              ('墨绿', ThemeScene.garden),
              ('石墨', ThemeScene.rain)
            ],
          TodayLayout.month => [
              ('樱花', ThemeScene.letter),
              ('竹青', ThemeScene.garden)
            ],
          TodayLayout.soft => [
              ('燕麦', ThemeScene.journal),
              ('蔷薇', ThemeScene.letter)
            ],
          TodayLayout.neon => [
              ('琥珀', ThemeScene.frost),
              ('冰蓝', ThemeScene.blueprint)
            ],
          TodayLayout.issue => [
              ('雾蓝', ThemeScene.blueprint),
              ('苔绿', ThemeScene.garden)
            ],
          TodayLayout.quest => [
              ('森林', ThemeScene.garden),
              ('极夜', ThemeScene.rain)
            ],
          TodayLayout.mini => [
              ('焦糖', ThemeScene.film),
              ('薄荷', ThemeScene.garden)
            ],
          TodayLayout.sketch => [
              ('海盐', ThemeScene.blueprint),
              ('奶油', ThemeScene.journal)
            ],
          TodayLayout.loft => [
              ('晚灯', ThemeScene.rain),
              ('松林', ThemeScene.garden)
            ],
          _ => [('晴空', ThemeScene.blueprint), ('茶花', ThemeScene.letter)]
        }
      ];
  String get toneName => classic
      ? name
      : variants.where((e) => e.$2 == tone).firstOrNull?.$1 ??
          tone?.name ??
          '原色';
  ThemePalette get effectivePalette => tone == null
      ? palette
      : AppTheme.palettes.firstWhere((p) => p.scene == tone);

  final String? _name, _description;
  final ThemeLayout layout;
  String get name => _name ?? palette.name;
  String get description => _description ?? palette.description;

  ThemeData resolve({required bool dark, DeskLayout? desk}) {
    final base = AppTheme.themeFrom(effectivePalette,
        dark: dark, typography: layout.typography ?? palette.scene);
    return layout.style
        .apply(base, dark, custom: tone != null)
        .copyWith(extensions: [
      ...base.extensions.values,
      layout.copyWith(
          desk: desk,
          icons: layout.icons ?? palette.scene,
          backdrop: layout.backdrop ?? palette.scene)
    ]);
  }
}

abstract final class ThemeRegistry {
  static const baseline = ThemeManifest('journal', AppTheme.decadePaper);
  static const newspaper = ThemeManifest('daily', AppTheme.oldAlbum,
      name: '人生日报',
      description: '头条、分栏与往事，读一份自己的日报',
      layout: ThemeLayout(
          style: ThemeStyle(finish: Finish.press),
          backdrop: ThemeScene.journal,
          today: TodayLayout.newspaper,
          history: HistoryLayout.editions,
          chat: ChatLayout.letters,
          profile: ProfileLayout.columns,
          navigation: HomeNavigation.columns));
  static const book = ThemeManifest('book', AppTheme.decadePaper,
      name: '拾年纸书',
      description: '书签导航，逐页翻阅今天的记录',
      layout: ThemeLayout(
          style: ThemeStyle(finish: Finish.linen),
          today: TodayLayout.book,
          history: HistoryLayout.chapters,
          chat: ChatLayout.letters,
          editor: PaperStyle.cream,
          reader: PaperStyle.cream,
          navigation: HomeNavigation.bookmarks));

  static const dashboard = ThemeManifest('desk', AppTheme.seaSalt,
      name: '自由桌面',
      description: '拖动模块、调整栏宽，安排自己的首页',
      layout: ThemeLayout(
          today: TodayLayout.dashboard,
          navigation: HomeNavigation.adaptiveRail,
          profile: ProfileLayout.columns));
  static const retro = ThemeManifest('retro98', AppTheme.frostGinkgo,
      name: '拾年 98',
      description: '桌面文件、窗口和任务栏，回到旧时光',
      layout: ThemeLayout(
          style: ThemeStyle(finish: Finish.pixel),
          today: TodayLayout.retro,
          navigation: HomeNavigation.taskbar,
          history: HistoryLayout.files,
          chat: ChatLayout.terminal,
          profile: ProfileLayout.controlPanel,
          typography: ThemeScene.blueprint));
  static const galaxy = ThemeManifest('galaxy', AppTheme.rainyNight,
      name: '记忆星系',
      description: '按月探索星图，点亮有记忆的日子',
      layout: ThemeLayout(
          style: ThemeStyle(finish: Finish.orbit),
          today: TodayLayout.galaxy,
          navigation: HomeNavigation.floating,
          history: HistoryLayout.galaxy));
  static const rings = ThemeManifest('rings', AppTheme.oldAlbum,
      name: '人生年轮',
      description: '一圈一年，沿着年轮找回某一天',
      layout: ThemeLayout(
          today: TodayLayout.rings,
          navigation: HomeNavigation.columns,
          history: HistoryLayout.rings));
  static const garden = ThemeManifest('courtyard', AppTheme.osmanthusYard,
      name: '四季庭院',
      description: '一天一枝花，四季留住写过的日子',
      layout: ThemeLayout(
          style: ThemeStyle(finish: Finish.bloom),
          today: TodayLayout.garden,
          navigation: HomeNavigation.floating,
          history: HistoryLayout.garden,
          chat: ChatLayout.letters));

  static const _floating = ThemeLayout(navigation: HomeNavigation.floating);
  static const study = ThemeManifest('study', AppTheme.oldAlbum,
      name: '午后书房',
      description: '点开桌上的台历、信封与手帐',
      layout: ThemeLayout(
          today: TodayLayout.study,
          style: ThemeStyle(finish: Finish.walnut),
          backdrop: ThemeScene.dawn,
          history: HistoryLayout.almanac,
          chat: ChatLayout.letters,
          profile: ProfileLayout.columns,
          reader: PaperStyle.cream));
  static const ink = ThemeManifest('ink', AppTheme.decadePaper,
      name: '水墨长卷',
      description: '山水入卷，横向展读今日',
      layout: ThemeLayout(
          today: TodayLayout.ink,
          style: ThemeStyle(finish: Finish.wash),
          navigation: HomeNavigation.columns,
          history: HistoryLayout.scroll,
          chat: ChatLayout.letters,
          editor: PaperStyle.cream));
  static const glass = ThemeManifest('glass', AppTheme.seaSalt,
      name: '液态玻璃',
      description: '在流光与玻璃之间切换记录',
      layout: ThemeLayout(
          today: TodayLayout.glass,
          style: ThemeStyle(finish: Finish.crystal),
          navigation: HomeNavigation.floating,
          profile: ProfileLayout.columns));
  static const all = [
    newspaper,
    book,
    study,
    ink,
    glass,
    dashboard,
    retro,
    galaxy,
    rings,
    garden,
    ThemeManifest('board', AppTheme.morningWindow,
        name: '便签墙',
        description: '斜贴纸笺，移动图钉调整位置',
        layout: ThemeLayout(
            today: TodayLayout.board,
            history: HistoryLayout.mosaic,
            chat: ChatLayout.letters,
            profile: ProfileLayout.columns,
            navigation: HomeNavigation.floating,
            style: ThemeStyle(finish: Finish.linen, entrance: Entrance.rise))),
    ThemeManifest('cabinet', AppTheme.osmanthusYard,
        name: '时光档案柜',
        description: '拉开抽屉，按分类查找今天的内容',
        layout: ThemeLayout(
            today: TodayLayout.cabinet,
            history: HistoryLayout.files,
            chat: ChatLayout.letters,
            profile: ProfileLayout.controlPanel,
            navigation: HomeNavigation.adaptiveRail,
            style:
                ThemeStyle(finish: Finish.walnut, entrance: Entrance.unfold))),
    ThemeManifest('reel', AppTheme.oldAlbum,
        name: '流金胶片',
        description: '横向拖动底片，选取一天放映',
        layout: ThemeLayout(
            today: TodayLayout.reel,
            history: HistoryLayout.frames,
            chat: ChatLayout.terminal,
            profile: ProfileLayout.columns,
            navigation: HomeNavigation.columns,
            style:
                ThemeStyle(finish: Finish.press, entrance: Entrance.dissolve))),
    ThemeManifest('shelf', AppTheme.camelliaLetter,
        name: '时光书架',
        description: '按月抽出书册，翻阅其中的记录',
        layout: ThemeLayout(
            today: TodayLayout.shelf,
            history: HistoryLayout.spines,
            chat: ChatLayout.letters,
            profile: ProfileLayout.columns,
            navigation: HomeNavigation.bookmarks,
            style: ThemeStyle(finish: Finish.linen, entrance: Entrance.rise))),
    ThemeManifest('tear', AppTheme.decadePaper,
        name: '翻页台历',
        description: '翻动日期纸页，回到记录的那一天',
        layout: ThemeLayout(
            today: TodayLayout.tear,
            history: HistoryLayout.almanac,
            chat: ChatLayout.letters,
            profile: ProfileLayout.cards,
            navigation: HomeNavigation.standard,
            style:
                ThemeStyle(finish: Finish.press, entrance: Entrance.unfold))),
    ThemeManifest('metrics', AppTheme.seaSalt,
        name: '数字简报',
        description: '从记录天数和近七天柱图进入日记',
        layout: ThemeLayout(
            today: TodayLayout.metrics,
            history: HistoryLayout.heat,
            chat: ChatLayout.terminal,
            profile: ProfileLayout.columns,
            navigation: HomeNavigation.adaptiveRail,
            style: ThemeStyle(
                finish: Finish.crystal, entrance: Entrance.dissolve))),
    ThemeManifest('month', AppTheme.morningWindow,
        name: '月历手帐',
        description: '在月历中选日，直接展开当天的记录',
        layout: ThemeLayout(
            today: TodayLayout.month,
            history: HistoryLayout.almanac,
            chat: ChatLayout.bubbles,
            profile: ProfileLayout.columns,
            navigation: HomeNavigation.columns,
            style: ThemeStyle(finish: Finish.linen, entrance: Entrance.rise))),
    ThemeManifest('soft', AppTheme.seaSalt,
        name: '云朵浮雕',
        description: '按下浮雕开关切换内容面板',
        layout: ThemeLayout(
            today: TodayLayout.soft,
            history: HistoryLayout.almanac,
            chat: ChatLayout.bubbles,
            profile: ProfileLayout.cards,
            navigation: HomeNavigation.floating,
            style:
                ThemeStyle(finish: Finish.crystal, entrance: Entrance.unfold))),
    ThemeManifest('neon', AppTheme.rainyNight,
        name: '霓虹电台',
        description: '调频切换日记、回声和进度频道',
        layout: ThemeLayout(
            today: TodayLayout.neon,
            history: HistoryLayout.frames,
            chat: ChatLayout.terminal,
            profile: ProfileLayout.controlPanel,
            navigation: HomeNavigation.floating,
            style:
                ThemeStyle(finish: Finish.orbit, entrance: Entrance.dissolve))),
    ThemeManifest('issue', AppTheme.camelliaLetter,
        name: '生活月刊',
        description: '从封面导读跳到本期文章与专栏',
        layout: ThemeLayout(
            today: TodayLayout.issue,
            history: HistoryLayout.chapters,
            chat: ChatLayout.letters,
            profile: ProfileLayout.columns,
            navigation: HomeNavigation.columns,
            style: ThemeStyle(finish: Finish.press, entrance: Entrance.rise))),
    ThemeManifest('quest', AppTheme.frostGinkgo,
        name: '旅人手记',
        description: '用真实记录点亮冒险地图与每日任务',
        layout: ThemeLayout(
            today: TodayLayout.quest,
            history: HistoryLayout.trail,
            chat: ChatLayout.terminal,
            profile: ProfileLayout.controlPanel,
            navigation: HomeNavigation.taskbar,
            style:
                ThemeStyle(finish: Finish.pixel, entrance: Entrance.unfold))),
    ThemeManifest('mini', AppTheme.morningWindow,
        name: '窗边小物',
        description: '轻触玻璃瓶、叶片与相框回顾生活',
        layout: ThemeLayout(
            today: TodayLayout.mini,
            history: HistoryLayout.mosaic,
            chat: ChatLayout.letters,
            profile: ProfileLayout.cards,
            navigation: HomeNavigation.floating,
            style:
                ThemeStyle(finish: Finish.wash, entrance: Entrance.dissolve))),
    ThemeManifest('sketch', AppTheme.camelliaLetter,
        name: '云朵绘本',
        description: '与小兔一起翻阅手绘故事页',
        layout: ThemeLayout(
            today: TodayLayout.sketch,
            history: HistoryLayout.trail,
            chat: ChatLayout.letters,
            profile: ProfileLayout.cards,
            navigation: HomeNavigation.bookmarks,
            style: ThemeStyle(finish: Finish.bloom, entrance: Entrance.rise))),
    ThemeManifest('loft', AppTheme.oldAlbum,
        name: '时光小楼',
        description: '走进等距书房、档案室和谈心阁',
        layout: ThemeLayout(
            today: TodayLayout.loft,
            history: HistoryLayout.spines,
            chat: ChatLayout.letters,
            profile: ProfileLayout.columns,
            navigation: HomeNavigation.adaptiveRail,
            style:
                ThemeStyle(finish: Finish.walnut, entrance: Entrance.unfold))),
    baseline,
    ThemeManifest('dawn', AppTheme.morningWindow, layout: _floating),
    ThemeManifest('film', AppTheme.oldAlbum),
    ThemeManifest('rain', AppTheme.rainyNight, layout: _floating),
    ThemeManifest('blueprint', AppTheme.seaSalt,
        layout: ThemeLayout(navigation: HomeNavigation.adaptiveRail)),
    ThemeManifest('garden', AppTheme.osmanthusYard),
    ThemeManifest('letter', AppTheme.camelliaLetter),
    ThemeManifest('frost', AppTheme.frostGinkgo),
  ];

  static ThemeManifest lookup(String? key) {
    const aliases = {'溪石': 'journal', '墨砚': 'rain', '晨雾': 'dawn'};
    final id = aliases[key] ?? key;
    return all.firstWhere((item) => item.id == id || item.name == id,
        orElse: () => baseline);
  }
}
