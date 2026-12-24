import '../models/diary_entry.dart';

/// A copy can have a different intervening paragraph on each page. Keep only
/// nearby, verbatim background shared by every occurrence, never the date.
class ParagraphContext {
  final _pages = <String, Set<String>>{};
  final _before = <String, Set<String>>{};

  ParagraphContext(Iterable<DiaryEntry> entries) {
    for (final entry in entries) {
      final previous = <String>[];
      for (final raw in entry.content.split('\n')) {
        final line = raw.trim();
        if (line.isEmpty) continue;
        (_pages[line] ??= {}).add(entry.id);
        if (_before[line] case final prior?) {
          prior.retainAll(previous);
        } else {
          _before[line] = previous.reversed.toSet();
        }
        previous.add(line);
        if (previous.length > 2) previous.removeAt(0);
      }
    }
  }

  bool copied(String text) => (_pages[text.trim()]?.length ?? 0) > 1;

  String? sharedBefore(String text) {
    final line = text.trim();
    if (!copied(line)) return null;
    for (final prior in _before[line]!) {
      // The intersection above already guarantees containment. Require the
      // converse too, so common boilerplate on unrelated pages can't match.
      if (prior != line && prior.length <= 420 &&
          _pages[prior]!.length == _pages[line]!.length) return prior;
    }
    return null;
  }
}
