class DiaryTopic {
  static const _word = r'\p{L}\p{N}\p{M}_';
  static final _tokens = RegExp(
    r'\x60[^\x60\n]+\x60|https?://[^\s]+|(?<![A-Za-z0-9_#＃])[#＃]([' +
        _word +
        r']+)',
    unicode: true,
  );
  static final _separator = RegExp('[^$_word]+', unicode: true);

  static Iterable<RegExpMatch> matches(String text) =>
      _tokens.allMatches(text).where((match) => match.group(1) != null);

  static bool contains(String text, String topic) {
    final key = topic.toLowerCase();
    return matches(text).any((match) => match.group(1)!.toLowerCase() == key);
  }

  static String normalizeQuery(String value) =>
      value.trim().replaceFirst(RegExp(r'^[#＃]+'), '').trim();

  static String migrateLegacy(String content, Object? topics) {
    if (topics is! List || topics.isEmpty) return content;
    final seen =
        matches(content).map((match) => match.group(1)!.toLowerCase()).toSet();
    final missing = <String>[];
    for (final topic in topics.whereType<String>()) {
      final name = normalizeQuery(topic)
          .split(_separator)
          .where((word) => word.isNotEmpty)
          .join('_');
      if (name.isNotEmpty && seen.add(name.toLowerCase()))
        missing.add('#$name');
    }
    if (missing.isEmpty) return content;
    return [if (content.isNotEmpty) content, missing.join(' ')].join('\n\n');
  }
}
