import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../../core/routing/app_routes.dart';
import '../../../data/models/diary_topic.dart';

class DiaryTopicText extends StatefulWidget {
  const DiaryTopicText(this.text,
      {super.key, this.style, this.markdown = false});

  final String text;
  final TextStyle? style;
  final bool markdown;

  @override
  State<DiaryTopicText> createState() => _DiaryTopicTextState();
}

class _DiaryTopicTextState extends State<DiaryTopicText> {
  static final _inline = RegExp(r'(\*\*[^*]+\*\*|\x60[^\x60]+\x60)');
  final _links = <String, TapGestureRecognizer>{};

  void _disposeLinks() {
    for (final recognizer in _links.values) {
      recognizer.dispose();
    }
    _links.clear();
  }

  @override
  void didUpdateWidget(covariant DiaryTopicText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        oldWidget.markdown != widget.markdown) {
      _disposeLinks();
    }
  }

  @override
  void dispose() {
    _disposeLinks();
    super.dispose();
  }

  Iterable<TextSpan> _topics(String text) sync* {
    var cursor = 0;
    for (final match in DiaryTopic.matches(text)) {
      if (match.start > cursor) {
        yield TextSpan(text: text.substring(cursor, match.start));
      }
      final topic = match.group(1)!;
      final link = _links.putIfAbsent(
        topic,
        () => TapGestureRecognizer()
          ..onTap = () => Navigator.of(context)
              .pushNamed(AppRoutes.search, arguments: '#$topic'),
      );
      yield TextSpan(
        text: match.group(0),
        style: TextStyle(color: Theme.of(context).colorScheme.primary),
        recognizer: link,
        mouseCursor: SystemMouseCursors.click,
      );
      cursor = match.end;
    }
    if (cursor < text.length) yield TextSpan(text: text.substring(cursor));
  }

  Iterable<TextSpan> _markdownSpans() sync* {
    final text = widget.text;
    var cursor = 0;
    for (final match in _inline.allMatches(text)) {
      yield* _topics(text.substring(cursor, match.start));
      final token = match.group(0)!;
      if (token.startsWith('**')) {
        yield TextSpan(
          style: const TextStyle(fontWeight: FontWeight.w700),
          children: _topics(token.substring(2, token.length - 2)).toList(),
        );
      } else {
        yield TextSpan(
          text: token.substring(1, token.length - 1),
          style: TextStyle(
            fontFamily: 'monospace',
            backgroundColor:
                Theme.of(context).colorScheme.surfaceContainerHighest,
          ),
        );
      }
      cursor = match.end;
    }
    yield* _topics(text.substring(cursor));
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.markdown && DiaryTopic.matches(widget.text).isEmpty) {
      return Text(widget.text, style: widget.style);
    }
    return Text.rich(
      TextSpan(
          children: (widget.markdown ? _markdownSpans() : _topics(widget.text))
              .toList()),
      style: widget.style,
    );
  }
}
