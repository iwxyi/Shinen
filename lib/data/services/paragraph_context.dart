import '../models/diary_entry.dart';

/// A copy can have a different intervening paragraph on each page. Keep only
/// nearby, verbatim background shared by every occurrence, never the date.
class ParagraphContext {
  /// An entry and quote identify no particular occurrence. Only expand
  /// the quote when every matching paragraph has the same wording.
  static String? uniqueParagraph(String body, String quote) {
    if (quote.trim().isEmpty) return null;
    String? match;
    for (final line in body.split(RegExp(r'[\r\n]+'))) {
      if (!line.contains(quote)) continue;
      final text = line.trim();
      if (match != null && match != text) return null;
      match = text;
    }
    return match;
  }

  // A missing citation can be recovered from an intact clause the writer
  // actually used. Never infer a page from its date, title or shared prose.
  static Set<String> attachedRefs(String answer, Map<String, String> excerpts,
      {Map<String, String>? anchors}) {
    final refs = <String>{};
    final breaks = RegExp(r'[\n，。！？；：、“”「」,.!?;:"]+');
    for (final page in excerpts.entries) {
      final anchor = anchors == null ? page.value : anchors[page.key];
      if (anchor == null) continue;
      // Profile text can span many pages. Require a longer match within the
      // actual archived quote, preserving punctuation between short clauses.
      for (final raw in anchor.split(anchors == null ? breaks : RegExp(r'[\n。！？；：、“”「」.!?;:"]+'))) {
        final clause = raw.trim();
        if (clause.startsWith('#')) continue;
        // The following pronoun can change when writing to the author.
        final part = anchors == null ? clause : String.fromCharCodes(clause.runes.take(11));
        if (part.runes.length >= (anchors == null ? 6 : 11) &&
            answer.contains(part) &&
            excerpts.values.where((s) => s.contains(part)).length == 1) {
          refs.add(page.key);
          break;
        }
      }
    }
    return refs;
  }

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
