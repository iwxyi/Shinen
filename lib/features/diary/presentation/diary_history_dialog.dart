import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../data/models/diary_version.dart';

class DiaryHistoryDialog extends StatelessWidget {
  const DiaryHistoryDialog({
    super.key,
    required this.versions,
    required this.latestBody,
    required this.selected,
    required this.onSelected,
  });

  final Future<List<DiaryVersion>> versions;
  final String latestBody;
  final DiaryVersion? selected;
  final ValueChanged<DiaryVersion?> onSelected;

  Widget _row(BuildContext context, DiaryVersion? version) {
    final date = version == null
        ? '最新版本'
        : DateFormat(version.kind == DiaryVersionKind.daily
                ? 'yyyy-MM-dd'
                : 'yyyy-MM-dd HH:mm')
            .format(version.recordedAt.toLocal());
    final body = version?.content ?? latestBody;
    final length = body.replaceAll(RegExp(r'\s+'), '').characters.length;
    final isSelected = version == null
        ? selected == null
        : selected?.kind == version.kind &&
            selected?.recordedAt.isAtSameMomentAs(version.recordedAt) == true;
    return CheckboxListTile(
      controlAffinity: ListTileControlAffinity.leading,
      value: isSelected,
      title: Text('$date  $length字'),
      subtitle: version?.kind == DiaryVersionKind.beforeAiRepair
          ? const Text('AI 修复前')
          : null,
      onChanged: (_) {
        onSelected(version);
        Navigator.of(context).pop();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('历史版本'),
      content: SizedBox(
        width: 400,
        child: FutureBuilder<List<DiaryVersion>>(
          future: versions,
          builder: (context, snapshot) {
            if (snapshot.hasError) return const Text('读取历史版本失败，请重试。');
            if (!snapshot.hasData) {
              return const Center(
                heightFactor: 2,
                child: CircularProgressIndicator(),
              );
            }
            return ListView(
              shrinkWrap: true,
              children: [
                for (final version in snapshot.data!) _row(context, version),
                if (snapshot.data!.isNotEmpty) const Divider(height: 1),
                _row(context, null),
              ],
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
