import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';

Future<List<Map<String, dynamic>>> decodeDiaryRecords(List<String> records) =>
    compute(_decodeRecords, records);

List<Map<String, dynamic>> _decodeRecords(List<String> records) =>
    records.map((raw) => jsonDecode(raw) as Map<String, dynamic>).toList()
      ..sort((a, b) {
        final date = DateTime.parse(b['date'] as String)
            .compareTo(DateTime.parse(a['date'] as String));
        return date == 0
            ? (DateTime.tryParse(b['createdAt'] as String? ?? '') ??
                    DateTime(1970))
                .compareTo(DateTime.tryParse(a['createdAt'] as String? ?? '') ??
                    DateTime(1970))
            : date;
      });

Future<String> encodeDiaryExport(
        List<String> records, String format, String exportedAt) =>
    compute(_encodeExport, (records, format, exportedAt));

String _encodeExport((List<String>, String, String) request) {
  final entries = _decodeRecords(request.$1)
    ..sort((a, b) {
      final date = (a['date'] as String).compareTo(b['date'] as String);
      return date == 0
          ? (a['createdAt'] as String).compareTo(b['createdAt'] as String)
          : date;
    });
  if (request.$2 == 'json') {
    return const JsonEncoder.withIndent('  ').convert({
      'app': 'Shinen',
      'exportedAt': request.$3,
      'entries': entries,
    });
  }
  return entries.map((entry) {
    final date =
        (entry['date'] as String).substring(0, 10).replaceAll('-', '.');
    final title = entry['title'] as String?;
    return '【$date】${title == null || title.isEmpty ? '' : ' $title'}\n\n${(entry['content'] as String).trim()}';
  }).join('\n\n---\n\n');
}

Future<Object?> decodeJsonInBackground(String source) =>
    compute(jsonDecode, source);
Future<List<double>> scoreVectorsInBackground(
        List<double> query, List<List<double>> vectors) =>
    compute(_scoreVectors, (query, vectors));
List<double> _scoreVectors((List<double>, List<List<double>>) request) => [
      for (final vector in request.$2) _cosine(request.$1, vector),
    ];
double _cosine(List<double> a, List<double> b) {
  var dot = 0.0, an = 0.0, bn = 0.0;
  for (var i = 0; i < math.min(a.length, b.length); i++) {
    dot += a[i] * b[i];
    an += a[i] * a[i];
    bn += b[i] * b[i];
  }
  return an == 0 || bn == 0 ? 0 : dot / (math.sqrt(an) * math.sqrt(bn));
}

Future<List<List<String>>> tokenizeInBackground(List<String> texts) =>
    compute(_tokenize, texts);
List<List<String>> _tokenize(List<String> texts) =>
    texts.map((text) => _tokens(text).toList()).toList();
Set<String> _tokens(String text) {
  final cleaned = text
      .replaceAll(
          RegExp(r'[\s\n\r\t，。！？；：、“”‘’（）《》【】,.!?;:#>*_`\[\](){}/\\-]+'), ' ')
      .trim();
  final tokens = <String>{};
  for (final part in cleaned.split(' ')) {
    final value = part.trim();
    if (value.length >= 2) tokens.add(value);
    if (value.length >= 4) {
      for (var i = 0; i <= value.length - 2; i++) {
        tokens.add(value.substring(i, i + 2));
      }
    }
  }
  return tokens;
}

Future<List<List<String>>> parseCsvInBackground(
        String source, String delimiter) =>
    compute(_parseCsvTask, (source, delimiter));
List<List<String>> _parseCsvTask((String, String) request) {
  final source = request.$1, delimiter = request.$2;
  final rows = <List<String>>[];
  final row = <String>[];
  final cell = StringBuffer();
  var quoted = false;
  final text = source.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  for (var index = 0; index < text.length; index++) {
    final character = text[index];
    if (character == '"') {
      if (quoted && index + 1 < text.length && text[index + 1] == '"') {
        cell.write('"');
        index++;
      } else {
        quoted = !quoted;
      }
    } else if (character == delimiter && !quoted) {
      row.add(cell.toString());
      cell.clear();
    } else if (character == '\n' && !quoted) {
      row.add(cell.toString());
      cell.clear();
      if (row.any((value) => value.trim().isNotEmpty)) {
        rows.add(List<String>.from(row));
      }
      row.clear();
    } else {
      cell.write(character);
    }
  }
  row.add(cell.toString());
  if (row.any((value) => value.trim().isNotEmpty)) {
    rows.add(List<String>.from(row));
  }
  return rows;
}

Future<List<Map<String, dynamic>>> splitTextInBackground(
        String source, String pattern, int? startYear, int skipLines) =>
    compute(_splitText, (source, pattern, startYear, skipLines));
List<Map<String, dynamic>> _splitText((String, String, int?, int) request) {
  final regex = RegExp(request.$2);
  final records = <Map<String, dynamic>>[];
  Map<String, dynamic>? current;
  var year = request.$3;
  int? previousMonth;
  final body = <String>[];
  void flush() {
    if (current != null) {
      current!['body'] = body.join('\n').trim();
      records.add(current!);
    }
    body.clear();
  }

  for (final line
      in const LineSplitter().convert(request.$1).skip(request.$4)) {
    final match = regex.firstMatch(line);
    if (match == null) {
      if (line.trim() != '---' && current != null) body.add(line);
      continue;
    }
    String? group(String name) {
      try {
        return match.namedGroup(name);
      } catch (_) {
        return null;
      }
    }

    final month = int.tryParse(group('month') ?? '');
    final day = int.tryParse(group('day') ?? '');
    if (month == null || day == null)
      throw const FormatException('正则缺少 month 或 day 分组');
    final explicit = int.tryParse(group('year') ?? '');
    if (explicit == null && year == null)
      throw const FormatException('当前格式没有年份，需要填写起始年份');
    if (explicit == null && previousMonth != null && month < previousMonth)
      year = year! + 1;
    previousMonth = month;
    flush();
    current = {
      'year': explicit ?? year,
      'month': month,
      'day': day,
      'title': group('title')?.trim() ?? ''
    };
  }
  flush();
  return records;
}

// Return only matching IDs; vector arrays stay off the UI isolate.
Future<List<String>> findEmbeddingIdsInBackground(
        List<String> records, String entryId) =>
    compute(_findEmbeddingIds, (records, entryId));
List<String> _findEmbeddingIds((List<String>, String) request) {
  final ids = <String>[];
  for (final raw in request.$1) {
    try {
      final value = jsonDecode(raw);
      if (value is Map &&
          value['entryId'] == request.$2 &&
          value['id'] is String) {
        ids.add(value['id'] as String);
      }
    } on FormatException {
      // Legacy corrupt records must not prevent rebuilding healthy entries.
    }
  }
  return ids;
}
