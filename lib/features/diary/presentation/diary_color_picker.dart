import 'package:flutter/material.dart';

import '../../../data/models/diary_entry.dart';

const _palette = {
  DiaryColor.rose: ('玫瑰', Color(0xFFFBE3E6), Color(0xFF452B32)),
  DiaryColor.apricot: ('杏橙', Color(0xFFFBE9D7), Color(0xFF473425)),
  DiaryColor.honey: ('蜜黄', Color(0xFFFAF0CB), Color(0xFF403820)),
  DiaryColor.mint: ('薄荷', Color(0xFFE4F2D9), Color(0xFF2C3D27)),
  DiaryColor.teal: ('青绿', Color(0xFFDDF2EC), Color(0xFF233D37)),
  DiaryColor.blue: ('雾蓝', Color(0xFFE0EDF9), Color(0xFF26384A)),
  DiaryColor.lavender: ('薰衣草', Color(0xFFEDE5F8), Color(0xFF382D48)),
  DiaryColor.sand: ('砂岩', Color(0xFFEDE6DD), Color(0xFF3E362F)),
};

Color? diaryBackground(BuildContext context, DiaryColor color) {
  final swatch = _palette[color];
  if (swatch == null) return null;
  return Theme.of(context).brightness == Brightness.dark
      ? swatch.$3
      : swatch.$2;
}

Future<DiaryColor?> showDiaryColorPicker(
  BuildContext context, {
  DiaryColor? selected,
}) =>
    showDialog<DiaryColor>(
      context: context,
      builder: (context) {
        final colors = Theme.of(context).colorScheme;
        return AlertDialog(
          title: const Text('日记颜色'),
          content: SizedBox(
            width: 280,
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final color in DiaryColor.values)
                  IconButton(
                    tooltip: _palette[color]?.$1 ?? '默认颜色',
                    isSelected: color == selected,
                    onPressed: () => Navigator.pop(context, color),
                    icon: color == DiaryColor.none
                        ? const Icon(Icons.format_color_reset_outlined)
                        : const SizedBox.square(dimension: 24),
                    selectedIcon: const Icon(Icons.check),
                    style: IconButton.styleFrom(
                      minimumSize: const Size.square(48),
                      foregroundColor: colors.onSurface,
                      backgroundColor:
                          diaryBackground(context, color) ?? colors.surface,
                      side: BorderSide(
                          color: color == selected
                              ? colors.onSurface
                              : colors.outlineVariant),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
