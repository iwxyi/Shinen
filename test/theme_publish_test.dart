// Run via tool/review_themes.ps1. No network access. The reviewer approves exact bytes.
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:trace_stone/core/theme/theme_bundle.dart';
import 'package:trace_stone/data/services/theme_catalog.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const folder = String.fromEnvironment('THEME_REVIEW');
  const publish = bool.fromEnvironment('THEME_PUBLISH');
  test('validate incoming packages and stage approved releases', () async {
    final dir = Directory(folder);
    final out = Directory('build/theme-review')..createSync(recursive: true);
    final approvals = File('${dir.path}/approved.json');
    final ok = publish
        ? jsonDecode(approvals.readAsStringSync()) as Map<String, dynamic>
        : <String, dynamic>{};
    final report = <Map<String, Object>>[];
    final approved = <String>[];
    final files = dir
        .listSync(followLinks: false)
        .whereType<File>()
        .where((f) => f.path.endsWith('.shinentheme'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    expect(files, isNotEmpty);
    for (final file in files) {
      expect(file.lengthSync(), lessThanOrEqualTo(ThemeBundle.limit));
      final raw = file.readAsBytesSync();
      final item = await ThemeBundle.parse(raw);
      final hash = ThemeBundle.digest(raw);
      final allowed = ok[item.id] == hash && item.license != '个人使用';
      report.add({
        'id': item.id,
        'name': item.name,
        'version': item.version,
        'author': item.author,
        'license': item.license,
        'sha256': hash,
        'bytes': raw.length,
        'slots': item.layout.style.assets.keys.toList(),
        'approved': allowed
      });
      if (allowed) approved.add(base64Encode(raw));
    }
    File('${out.path}/review.json')
        .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(report));
    if (publish) {
      expect(approved.length, ok.length, reason: '批准记录与提交内容不一致，或包含仅供个人使用的包');
      final data = utf8.encode(jsonEncode(approved));
      final parsed = await ThemeCatalog.parseShelf(data);
      expect(parsed.length, approved.length);
      final name =
          'catalog-${ThemeBundle.digest(data).substring(0, 12)}.shinenstore';
      File('${out.path}/$name').writeAsBytesSync(data);
      print('Staged locally: ${out.path}/$name');
    }
  }, skip: folder.isEmpty);
}
