import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:trace_stone/data/services/day_writing_trial.dart';

void main() {
  const original = '杯子原来放在窗边。';
  const draft = '杯子还在窗边。你记住了那个位置。';
  const corrected = '杯子曾在窗边。你记住了那个位置。';
  const issue = {'span': '还在', 'quote': original, 'reason': '未写当前位置'};
  Future<Map<String, Object>> run(List<Object> issues, [String? revision]) {
    var count = 0;
    return runDayWritingTrial(original, (system, input) async {
      expect(jsonDecode(input)['diary'], original);
      return jsonEncode(switch (++count) {
        1 => {'reading': draft},
        2 => {'issues': issues, 'reading': '不允许审查者改稿'},
        3 when revision != null => {'reading': revision},
        _ => throw StateError('unexpected call'),
      });
    });
  }

  test('two reviewers receive an identical blind input and cannot rewrite',
      () async {
    String? audit;
    String? payload;
    var calls = 0;
    final r = await runDayWritingTrial(original, (system, input) async {
      if (++calls == 1) return jsonEncode({'reading': draft});
      audit = system;
      payload = input;
      return jsonEncode({
        'issues': [issue]
      });
    }, secondReviewer: (system, input) async {
      expect(system, audit);
      expect(input, payload);
      expect(jsonDecode(input), {'diary': original, 'draft': draft});
      return jsonEncode({'issues': [], 'reading': '改稿'});
    });
    expect(calls, 2);
    expect(r['ms'], hasLength(3));
    expect(r['issues'], [issue]);
    expect(r['secondIssues'], isEmpty);
    expect(r['final'], draft);
  });

  test('no rewrite for clean drafts or unsupported objections', () async {
    for (final issues in <List<Object>>[
      [],
      [
        {...issue, 'quote': '不存在'}
      ]
    ]) {
      final r = await run(issues);
      expect(r['final'], draft);
      expect(r['ms'], hasLength(2));
    }
  });
  test('only accept a complete author response with unrelated text intact',
      () async {
    final r = await run([issue], corrected);
    expect(r['draft'], draft);
    expect(r['final'], corrected);
    expect(r['ms'], hasLength(3));
    final bad = await run([issue], '杯子曾在窗边。');
    expect(bad['outsideScope'], true);
    expect(bad['final'], draft);
    final copied = await run([
      {...issue, 'span': '杯子还在'}
    ], '$original\n$corrected');
    expect(copied['sourceCopied'], true);
    expect(copied['final'], draft);
  });
}
