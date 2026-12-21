import 'dart:convert';

// Mirror the editor contract using a literal shared by the draft and source.
String checkedDraft(String input) {
  final data = jsonDecode(input) as Map;
  final fields = data['fields'] as Map;
  final scenes = data['scenes'] as List;
  return jsonEncode({
    'checks': fields.map((key, value) {
      final draft = value['draft'] as String;
      final allowed = value['allowed'] as List;
      final facts = <List<Object>>[];
      for (final id in allowed.cast<int>()) {
        final scene = scenes[id]['text'] as String;
        for (final length in [4, 3, 2, 1]) {
          final token = RegExp('[一-鿿]{$length}')
              .allMatches(scene)
              .map((m) => m[0]!)
              .where(draft.contains)
              .firstOrNull;
          if (token == null) continue;
          facts.add([id, token]);
          break;
        }
      }
      return MapEntry(key,
          {'text': draft, 'refs': allowed, 'facts': facts, 'contrasts': []});
    })
  });
}
