import 'package:flutter/material.dart';

class DiaryAnalysisStatusLine extends StatelessWidget {
  const DiaryAnalysisStatusLine(this.text, {super.key, this.running = false});

  final String text;
  final bool running;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    final label =
        Text(text, style: theme.textTheme.bodySmall?.copyWith(color: color));
    if (!running) return label;
    return Row(
      children: [
        SizedBox.square(
          dimension: 14,
          child: CircularProgressIndicator(strokeWidth: 2, color: color),
        ),
        const SizedBox(width: 8),
        Expanded(child: label),
      ],
    );
  }
}
