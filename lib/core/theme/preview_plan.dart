import 'app_theme.dart';
import 'theme_engine.dart';

enum PreviewUnit { entries, days, months, years, light, none }

enum _Sample { standard, shelf, weekly, pages }

/// Match the sample to the data consumed by the actual layout. No storage.
class ThemePreviewPlan {
  const ThemePreviewPlan(this.unit, this.steps, this.hint,
      [this._sample = _Sample.standard]);
  final _Sample _sample;
  final PreviewUnit unit;
  final List<int> steps;
  final String hint;

  static const entries =
      ThemePreviewPlan(PreviewUnit.entries, [1, 3, 10], '同一天写下的日记');
  static const light =
      ThemePreviewPlan(PreviewUnit.light, [8, 12, 17, 22], '模拟一天中的光线');
  static const none = ThemePreviewPlan(PreviewUnit.none, [], '');

  static ThemePreviewPlan forTheme(ThemeManifest item) {
    const d = PreviewUnit.days;
    const m = PreviewUnit.months;
    switch (item.layout.today) {
      case TodayLayout.feed:
        return item.effectivePalette.scene == ThemeScene.dawn ? light : entries;
      case TodayLayout.newspaper:
        return const ThemePreviewPlan(d, [1, 3, 10, 100, 3650], '报头期号按记录日累加');
      case TodayLayout.garden:
        return const ThemePreviewPlan(
            d, [1, 3, 7, 14, 30, 100, 365], '3 天开出首簇藤花');
      case TodayLayout.galaxy:
        return const ThemePreviewPlan(
            d, [1, 3, 7, 14, 30, 100, 365], '3 天连成首组星座');
      case TodayLayout.rings:
        return const ThemePreviewPlan(
            PreviewUnit.years, [1, 2, 3, 5, 10], '每年添一圈');
      case TodayLayout.study:
      case TodayLayout.shelf:
        return const ThemePreviewPlan(
            m, [1, 3, 6, 12, 24], '每月添一册', _Sample.shelf);
      case TodayLayout.ink:
        return const ThemePreviewPlan(
            d, [1, 365, 730, 1825, 3650], '满 365 天添一印');
      case TodayLayout.quest:
        return const ThemePreviewPlan(d, [1, 6, 7, 14, 30, 100], '累计记录 7 天升一级');
      case TodayLayout.mini:
        return const ThemePreviewPlan(d, [1, 3, 7, 14, 30, 60, 270], '第 3 天开花');
      case TodayLayout.sketch:
        return const ThemePreviewPlan(
            d, [1, 3, 7], '3 天围巾，7 天帽子', _Sample.pages);
      case TodayLayout.loft:
        return const ThemePreviewPlan(d, [1, 3, 7, 14, 30, 270], '记录为阁楼添物件');
      case TodayLayout.dashboard:
        return const ThemePreviewPlan(d, [1, 7, 30, 366], '点排列模块看建议');
      case TodayLayout.metrics:
        return const ThemePreviewPlan(
            d, [1, 3, 7, 30, 365], '柱高对应当天篇数', _Sample.weekly);
      case TodayLayout.reel:
        return const ThemePreviewPlan(
            d, [1, 3, 7, 14, 30], '一日一格，格内看篇数', _Sample.weekly);
      case TodayLayout.month:
        return const ThemePreviewPlan(d, [1, 3, 7, 14, 30], '每个记录日对应一格');
      case TodayLayout.retro:
        return const ThemePreviewPlan(PreviewUnit.light, [12, 22], '观察昼夜海岸');
      case TodayLayout.issue:
        return none;
      case TodayLayout.book:
      case TodayLayout.glass:
      case TodayLayout.board:
      case TodayLayout.cabinet:
      case TodayLayout.tear:
      case TodayLayout.neon:
      case TodayLayout.soft:
        return entries;
    }
  }

  String label(int n) => switch (unit) {
        PreviewUnit.entries => '$n 篇',
        PreviewUnit.days => '$n 天',
        PreviewUnit.months => '$n 个月',
        PreviewUnit.years => '$n 年',
        PreviewUnit.light => const {8: '晨光', 12: '正午', 17: '黄昏', 22: '夜晚'}[n]!,
        PreviewUnit.none => '',
      };

  Map<String, String> dates(int n, DateTime now) {
    final count = unit == PreviewUnit.light || unit == PreviewUnit.none ? 7 : n;
    final dates = <String, String>{};
    void add(DateTime date) {
      dates['sample-${dates.length}'] = date.toIso8601String().substring(0, 10);
    }

    for (int i = 0; i < count; i++) {
      final date = switch (unit) {
        PreviewUnit.entries => now,
        PreviewUnit.years =>
          i == 0 ? now : DateTime(now.year - i, now.month, 1),
        PreviewUnit.months =>
          i == 0 ? now : DateTime(now.year, now.month - i, 1),
        _ => DateTime(now.year, now.month, now.day - i),
      };
      add(date);
      if (_sample == _Sample.shelf) {
        // Include today, but never generate dates after today or spill into the next month.
        final days =
            i == 0 ? now.day.clamp(1, 14) : const [9, 3, 28, 7, 18, 24][i % 6];
        for (int j = 1; j < days; j++) {
          add(DateTime(date.year, date.month, i == 0 ? date.day - j : j + 1));
        }
      } else if (_sample == _Sample.pages && i == 0) {
        add(date);
      } else if (_sample == _Sample.weekly) {
        for (int j = 1; j < const [2, 1, 4, 2, 3, 1, 5][i % 7]; j++) {
          add(date);
        }
      }
    }
    return dates;
  }
}

extension PreviewCapabilities on ThemeManifest {
  bool get hasSeason => const {
        TodayLayout.garden,
        TodayLayout.mini,
        TodayLayout.issue,
        TodayLayout.glass
      }.contains(layout.today);
  bool get hasWeather =>
      const {
        TodayLayout.garden,
        TodayLayout.rings,
        TodayLayout.galaxy,
        TodayLayout.study,
        TodayLayout.ink
      }.contains(layout.today) ||
      layout.today == TodayLayout.feed &&
          effectivePalette.scene == ThemeScene.dawn;
  bool get hasClock =>
      const {
        TodayLayout.study,
        TodayLayout.retro,
        TodayLayout.loft,
        TodayLayout.sketch
      }.contains(layout.today) ||
      layout.today == TodayLayout.feed &&
          effectivePalette.scene == ThemeScene.dawn;
}
