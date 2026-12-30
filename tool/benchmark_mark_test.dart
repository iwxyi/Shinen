import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trace_stone/data/repositories/diary_storage_io.dart';
import 'package:trace_stone/data/repositories/diary_repository.dart';
import 'package:trace_stone/core/theme/mark_button.dart';
import 'package:trace_stone/core/theme/record_growth.dart';
import 'package:trace_stone/core/theme/theme_engine.dart';

void main() {
  test('synthetic growth cost, no user storage', () async {
    String median(List<int> us) {
      us.sort();
      return (us[us.length ~/ 2] / 1000).toStringAsFixed(3);
    }

    final now = DateTime.utc(2026, 12, 30);
    final times = List.generate(128, (i) => now.subtract(Duration(days: i)));
    for (final size in [100, 1000, 10000, 50000]) {
      final days = List.generate(
          3650,
          (i) => now
              .subtract(Duration(days: i))
              .toIso8601String()
              .substring(0, 10));
      final entries = {
        for (int i = 0; i < size; i++) '$i': days[i % days.length]
      };
      final cold = <int>[], hot = <int>[], calc = <int>[];
      for (var i = 0; i < 13; i++) {
        final data = Map<String, String>.of(entries);
        final sw = Stopwatch()..start();
        final idx = RecordIndex.snapshot(data);
        cold.add(sw.elapsedMicroseconds);
        sw.reset();
        for (int j = 0; j < 100; j++) {
          RecordIndex.snapshot(data);
        }
        hot.add(sw.elapsedMicroseconds ~/ 100);
        sw.reset();
        final ids = idx.months.reversed
            .expand((m) {
              final dates = idx.byMonth[m]!;
              return (dates.keys.toList()..sort())
                  .reversed
                  .expand((d) => dates[d]!);
            })
            .take(128)
            .toList();
        final stats = MarkGrowth.from(idx, times.take(ids.length), today: now);
        calc.add(sw.elapsedMicroseconds);
        expect(stats.entries, size);
      }
      print(
          'n=$size indexMs=${median(cold)} cacheMs=${median(hot)} statsMs=${median(calc)}');
    }
    sqfliteFfiInit();
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await db.execute(
        'CREATE TABLE records (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
    final batch = db.batch();
    final ids = List.generate(128, (i) => '$i');
    for (final id in ids) {
      batch.insert('records', {
        'key': 'diary.entries.$id',
        'value': '{"createdAt":"2026-01-01T20:00:00","body":"${"x" * 4096}"}'
      });
    }
    await batch.commit(noResult: true);
    final repo = DiaryRepository(storage: SqliteDiaryStorage(db));
    final reads = <int>[];
    for (var i = 0; i < 21; i++) {
      final sw = Stopwatch()..start();
      final stamps = await repo.recentCreationTimes(ids);
      reads.add(sw.elapsedMicroseconds);
      expect(stamps, hasLength(128));
    }
    print('sqlite128x4KiB medianMs=${median(reads)}');
    const profile = MarkGrowth(
        days: 3650,
        years: 10,
        months: 120,
        recentEntries: 30,
        nights: 99,
        samples: 128);
    final theme = ThemeRegistry.baseline.resolve(dark: false);
    final frames = <int>[];
    for (int i = 0; i < 450; i++) {
      final sw = Stopwatch()..start();
      final rec = ui.PictureRecorder();
      profile
          .painter(theme, small: true, progress: (i % 90) / 89)
          .paint(ui.Canvas(rec), const Size.square(37));
      rec.endRecording().dispose();
      frames.add(sw.elapsedMicroseconds);
    }
    print(
        'paintRecording medianMs=${median(frames)} p95Ms=${frames[427] / 1000}');
  });
}
