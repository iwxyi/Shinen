import 'package:flutter/material.dart';

enum LifeMotion { still, gentle, standard, immersive }

enum LifeTime { local, morning, noon, dusk, night }

enum LifeSeason { local, spring, summer, autumn, winter }

@immutable
class LifeOptions {
  const LifeOptions(
      {this.motion = LifeMotion.standard,
      this.time = LifeTime.local,
      this.season = LifeSeason.local,
      this.weather = true,
      this.growth = true,
      this.surprises = true,
      this.density = 2});
  final LifeMotion motion;
  final LifeTime time;
  final LifeSeason season;
  final bool weather, growth, surprises;
  final int density;
  LifeOptions copyWith(
          {LifeMotion? motion,
          LifeTime? time,
          LifeSeason? season,
          bool? weather,
          bool? growth,
          bool? surprises,
          int? density}) =>
      LifeOptions(
          motion: motion ?? this.motion,
          time: time ?? this.time,
          season: season ?? this.season,
          weather: weather ?? this.weather,
          growth: growth ?? this.growth,
          surprises: surprises ?? this.surprises,
          density: density ?? this.density);
  Map<String, Object> toJson() => {
        'motion': motion.name,
        'time': time.name,
        'season': season.name,
        'weather': weather,
        'growth': growth,
        'surprises': surprises,
        'density': density
      };
  factory LifeOptions.from(Map data) {
    T choice<T extends Enum>(String key, List<T> values, T fallback) =>
        values.firstWhere((v) => v.name == data[key], orElse: () => fallback);
    return LifeOptions(
        motion: choice('motion', LifeMotion.values, LifeMotion.standard),
        time: choice('time', LifeTime.values, LifeTime.local),
        season: choice('season', LifeSeason.values, LifeSeason.local),
        weather: data['weather'] != false,
        growth: data['growth'] != false,
        surprises: data['surprises'] != false,
        density:
            data['density'] is int ? (data['density'] as int).clamp(1, 3) : 2);
  }
  DateTime clock(DateTime now) => time == LifeTime.local
      ? now
      : DateTime(now.year, now.month, now.day, [0, 8, 12, 17, 22][time.index]);
  LifeSeason seasonAt(DateTime now) => season == LifeSeason.local
      ? LifeSeason.values[1 + (now.month + 9) % 12 ~/ 3]
      : season;
}

class LifeScope extends InheritedWidget {
  const LifeScope({super.key, required this.options, required super.child});
  final LifeOptions options;
  static LifeOptions of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<LifeScope>()?.options ??
      const LifeOptions();
  @override
  bool updateShouldNotify(LifeScope old) => options != old.options;
}
