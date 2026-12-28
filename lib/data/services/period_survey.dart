import 'dart:convert';

import '../models/diary_entry.dart';
import '../models/narrative_thread.dart';
import '../models/period_summary.dart';
import 'narrative_voice.dart';
import 'period_editor.dart';

/// Survey originals independently of the archive ranking. A one-off decision
/// should be discoverable even if no thread or daily insight was created.
class PeriodSurvey {
  PeriodSurvey(this.editor);
  final PeriodEditor editor;
  final picks = <String, ({DiaryEntry entry, String text, String why})>{};
  final priorities = <String>{};
  final _fragments = <(String, String), bool>{};
  final _headings = <(String, String), String>{};
  static final _heading = RegExp(r'^#{1,6}[ \t]+\S');
  int unique = 0, batches = 0, failures = 0;
  bool get yearly => editor.yearly;
  bool _direct = false;
  static const batchUnits = 14000;
  static const batchRows = 100;

  // Bound individual calls by material, not number of diaries. Long paragraphs
  // are split on Unicode scalar boundaries; every excerpt is still verbatim.
  Future<void> collect(List<DiaryEntry> entries, {bool directIfSmall = false}) async {
    final ordered = [...entries]..sort((a, b) => a.date.compareTo(b.date));
    final seen = <String>{};
    final windows =
        <int, List<({DiaryEntry entry, String text, bool repeated})>>{};
    for (final e in ordered) {
      final lines = e.content.split('\n').map((s) => s.trim())
          .where((s) => s.isNotEmpty).toList();
      // A title can orient the reader but isn't an independent event.
      // A note made up solely of headings is still a note in its own right.
      final hasBody = lines.any((line) => !_heading.hasMatch(line));
      String? heading;
      for (final line in lines) {
        if (hasBody && _heading.hasMatch(line)) {
          heading = line;
          continue;
        }
        final title = heading;
        heading = null;
        final key = PeriodEditor.identity(line);
        if (key.isEmpty || !seen.add(key)) continue;
        final repeated = editor.paragraphs.copied(line) ||
            (editor.dates[key]?.length ?? 0) > 1;
        final window = yearly ? (e.date.month - 1) ~/ 3 : 0;
        final rows = windows.putIfAbsent(window, () => []);
        final chars = line.runes.toList();
        for (var i = 0; i < chars.length; i += 3600) {
          final fragment = String.fromCharCodes(
              chars, i, (i + 3600).clamp(0, chars.length));
          if (i == 0 && title != null && !repeated && title.length <= 180) {
            _headings[(e.id, fragment)] = title;
          }
          if (chars.length > 3600) {
            _fragments[(e.id, fragment)] = repeated;
          }
          rows.add((entry: e, text: fragment, repeated: repeated));
        }
      }
    }
    unique = seen.length;
    // If the scenes fit the planner, let it select once. Unlike
    // model picks these candidates have no rank and must not trigger fill.
    if ((yearly ? unique < 5 : directIfSmall) && windows.isNotEmpty) {
      final rows = windows.values.expand((window) => window).toList();
      if (rows.length <= batchRows &&
          rows.fold<int>(0, (n, row) => n + row.text.length) <= batchUnits) {
        _direct = true;
        for (final row in rows) {
          picks['D${picks.length + 1}'] =
              (entry: row.entry, text: row.text, why: '');
        }
        editor.notes.add('本${editor.period}去重后 $unique 段，直接交给构思选材');
        return;
      }
    }
    if (!yearly && unique < 5) return;
    final byWindow =
        <int, List<({DiaryEntry entry, String text, String why, int rank})>>{};
    for (final window in windows.entries) {
      final rows = window.value;
      for (var i = 0; i < rows.length;) {
        final start = i;
        var size = 0;
        while (i < rows.length &&
            size + rows[i].text.length <= batchUnits &&
            i - start < batchRows) {
          size += rows[i++].text.length;
        }
        batches++;
        final input = [
          for (var j = start; j < i; j++)
            {
              'id': j,
              'text': rows[j].text,
              if (_headings[(rows[j].entry.id, rows[j].text)] case final title?)
                'heading': title,
              if (rows[j].repeated)
                'repeated_text': true
              else
                'recorded': rows[j].entry.dayKey
            }
        ];
        try {
          final result = jsonDecode(await editor.client.completeJson(
              systemPrompt:
                  '拾年分批选材。$narrativeUnderstanding ${PeriodEditor.rules} 读完这一批，挑出值得带入${editor.period}回顾的经历，按重要性排序。'
                  '看事件、关系、投入和选择，也留意不为解决问题而写的片刻。别因篇幅短、没有后果或没有明确转折就排除。'
                  '只出现一次也可能比高频琐事重要。别只挑容易解释的心理模式。标题、日志、重复日常不单独成篇。heading 是该段所在日记的标题，只作背景。'
                  '仅返回 JSON {"picks":[{"id":原文整数编号,"why":"对本人有何分量或与什么形成对照"}]}，最多12项，允许空数组。不要写正文。',
              userPrompt: jsonEncode(input),
              maxTokens: 1400,
              retryTransientFailures: false));
          if (result is! Map || result['picks'] is! List)
            throw const FormatException();
          final used = <int>{};
          for (final item
              in (result['picks'] as List).whereType<Map>().take(12)) {
            final id = item['id'], why = item['why'];
            if (id is! int ||
                id < start ||
                id >= i ||
                !used.add(id) ||
                why is! String ||
                why.trim().isEmpty) continue;
            byWindow.putIfAbsent(window.key, () => []).add((
              entry: rows[id].entry,
              text: rows[id].text,
              why: String.fromCharCodes(why.runes.take(120)),
              rank: used.length
            ));
          }
        } on Exception {
          failures++;
        }
      }
    }
    // Interleave quarters and batches, so January cannot exhaust the budget.
    for (final rows in byWindow.values) {
      rows.sort((a, b) => a.rank.compareTo(b.rank));
    }
    var remaining = yearly ? 26000 : 14000;
    for (var i = 0; byWindow.values.any((r) => r.length > i); i++) {
      for (final rows in byWindow.values) {
        if (i >= rows.length || picks.length >= (yearly ? 48 : 20)) continue;
        final row = rows[i];
        if (row.text.length > remaining) continue;
        remaining -= row.text.length;
        picks['D${picks.length + 1}'] =
            (entry: row.entry, text: row.text, why: row.why);
        priorities.add(PeriodEditor.identity(row.text));
      }
    }
    editor.notes.add(
        '原文初筛 ${entries.length} 篇，去重后 $unique 段，$batches 批，失败 $failures 批，保留 ${picks.length} 个重点候选');
  }

  Map<String, Object> sourceScene(DiaryEntry entry, String text, {bool repeatedPage = false}) {
    if (_fragments[(entry.id, text)] case final bool copied) {
      return {
        'text': text, 'excerpt': true,
        if (copied || repeatedPage) 'repeated_text': true else 'recorded': entry.dayKey,
      };
    }
    return editor.scene(text, entry.dayKey, repeatedPage: repeatedPage);
  }

  List<Map<String, Object>> get material => [
        for (final row in picks.entries)
          {
            ...sourceScene(row.value.entry, row.value.text),
            'ref': row.key,
            if (row.value.why.isNotEmpty) 'why': row.value.why
          }
      ];

  /// Ask the author to assess actual prose, not the number of attached
  /// references. A cited diary may contain several unrelated scenes.
  Future<void> fill(List<PeriodPassage> parts) async {
    if (_direct || picks.isEmpty || parts.isEmpty) return;
    // A monthly outline has already made the selection. Reopening every
    // discarded scene here turned a finished piece back into a diary list.
    final arc = editor.outline?['arc'];
    final candidates = material;
    if (!yearly && arc is List && arc.isNotEmpty) {
      final selected = {
        for (final group in arc.whereType<Map>())
          if (group['refs'] case final List refs) ...refs.whereType<String>(),
      };
      candidates.removeWhere((row) => !selected.contains(row['ref']));
      if (candidates.isEmpty) return;
    }
    final allowed = candidates.map((row) => row['ref']).toSet();
    final body = parts.map((p) => p.text).join('\n\n');
    if (body.runes.length >= editor.ceiling) return;
    try {
      final response = jsonDecode(await editor.client.completeJson(
          systemPrompt: '拾年重要经历复查。$narrativeVoice ${PeriodEditor.rules} ${editor.lengthGuide} '
              '先把草稿当成已经写完的信。缺哪一处原文会令读者误解它，或错过足以改变整篇理解的经历？没有就返回空数组。即使提纲选过，也不必把它写进去。'
              '每个补段只讲一个发现。独立影响这一时期的经历即使和主线无关也可以另写，不要硬找联系。只为真正缺失的发现写完整自然段。相似材料合并，正文已有的不要改写。小事仅在能改变理解时带入，宁缺毋滥。不用每条都提。'
              '第二人称，写出这件事的分量和前后呼应。可写有据可查的具体场景，也可引用「原文短句」。直引须逐字准确。只用本段 refs 的原文，why 和提纲不能作证。'
              '返回 JSON {"additions":[{"after":草稿段落整数索引,"refs":["D1"],"text":"完整段落"}]}。没有遗漏返回空数组。',
          userPrompt: jsonEncode({
            'outline': editor.outline,
            'candidates': yearly ? [for (final row in candidates) {...row}..remove('why')] : candidates,
            'draft': [
              for (final (i, p) in parts.indexed) {'index': i, 'text': p.text}
            ]
          }),
          maxTokens: yearly ? 4500 : 2400,
          retryTransientFailures: false));
      if (response is! Map || response['additions'] is! List)
        throw const FormatException();
      final added = <int, List<PeriodPassage>>{};
      final used = <String>{};
      for (final row in (response['additions'] as List).whereType<Map>()) {
        final index = row['after'], text = row['text'], refs = row['refs'];
        if (index is! int ||
            index < 0 ||
            index >= parts.length ||
            text is! String ||
            text.trim().isEmpty ||
            refs is! List ||
            refs.isEmpty ||
            refs.any((id) => !allowed.contains(id) || used.contains(id)))
          continue;
        final sources = [for (final id in refs.toSet()) picks[id]!];
        final quotes = RegExp('「([^」]+)」|“([^”]+)”')
            .allMatches(text)
            .map((m) => m[1] ?? m[2]!)
            .toList();
        // The validated refs anchor a paraphrase even without inline quotes.
        if (quotes.any((q) => !sources.any((s) => s.text.contains(q))))
          continue;
        used.addAll(refs.cast<String>());
        added.putIfAbsent(index, () => []).add(PeriodPassage(
                text: text.trim(),
                entryIds: sources.map((s) => s.entry.id).toSet().toList(),
                direction: 'observing',
                evidenceLevel: 'inferred',
                directSources: [
                  for (final s in sources)
                    ThreadEvidence.anchor(s.entry, s.text, ThreadIncrement.none,
                        '分批选材原文', DateTime.now(),
                        role: yearly
                            ? EvidenceRole.historicalComparison
                            : EvidenceRole.dayObservation)
                ]));
      }
      for (final i in added.keys.toList()..sort((a, b) => b.compareTo(a))) {
        parts.insertAll(i + 1, added[i]!);
      }
      editor.notes.add('整篇查漏补写 ${added.values.expand((e) => e).length} 段');
    } on Exception {
      editor.notes.add('查漏未完成，保留已写段落');
    }
  }
}
