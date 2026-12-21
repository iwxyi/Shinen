import 'dart:convert';
import 'dart:typed_data';

import 'diary_attachment.dart';
import 'diary_entry.dart';

enum DiaryVersionKind { daily, beforeAiRepair }

enum DiaryVersionCleanup {
  all('全部'),
  keepLatest('保留1篇'),
  olderThanWeek('7天前');

  const DiaryVersionCleanup(this.label);

  final String label;
}

class DiaryVersion {
  const DiaryVersion({
    required this.entryId,
    required this.kind,
    required this.recordedAt,
    required this.title,
    required this.content,
    this.attachments,
    this.images = const {},
  });

  factory DiaryVersion.snapshot(DiaryEntry entry, DiaryVersionKind kind,
          {Map<String, String> images = const {}}) =>
      DiaryVersion(
        entryId: entry.id,
        kind: kind,
        recordedAt: entry.updatedAt,
        title: entry.title,
        content: entry.content,
        attachments: entry.attachments,
        images: images,
      );

  final String entryId;
  final DiaryVersionKind kind;
  final DateTime recordedAt;
  final String? title;
  final String content;
  final List<DiaryAttachment>? attachments;
  final Map<String, String> images;

  Uint8List? imageBytes(DiaryAttachment attachment) {
    final encoded = images[attachment.relativePath];
    return encoded == null ? null : base64Decode(encoded);
  }

  Map<String, Object?> toJson() => {
        'entryId': entryId,
        'kind': kind.name,
        'recordedAt': recordedAt.toUtc().toIso8601String(),
        'title': title,
        'content': content,
        if (attachments case final items?)
          'attachments': items.map((item) => item.toJson()).toList(),
        if (images.isNotEmpty) 'images': images,
      };

  factory DiaryVersion.fromJson(Map<String, dynamic> json) => DiaryVersion(
        entryId: json['entryId'] as String,
        kind: DiaryVersionKind.values.byName(json['kind'] as String),
        recordedAt: DateTime.parse(json['recordedAt'] as String),
        title: json['title'] as String?,
        content: json['content'] as String,
        attachments: (json['attachments'] as List?)
            ?.map((item) =>
                DiaryAttachment.fromJson(item as Map<String, dynamic>))
            .toList(growable: false),
        images: Map<String, String>.from(json['images'] as Map? ?? const {}),
      );
}
