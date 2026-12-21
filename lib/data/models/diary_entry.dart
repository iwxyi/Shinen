import 'diary_attachment.dart';
import 'diary_topic.dart';

enum DiaryColor { none, rose, apricot, honey, mint, teal, blue, lavender, sand }

class DiaryEntry {
  const DiaryEntry({
    required this.id,
    required this.date,
    required this.createdAt,
    this.firstSavedAt,
    required this.content,
    this.title,
    required this.location,
    required this.weather,
    required this.temperature,
    required this.updatedAt,
    this.locationDetails = const {},
    this.attachments = const [],
    this.backgroundColor = DiaryColor.none,
    this.colorUpdatedAt,
  });

  final String id;
  final DateTime date;
  final DateTime createdAt;

  /// The first save from the diary editor. Imports and older records may lack it.
  final DateTime? firstSavedAt;
  final String content;
  final String? title;
  final String location;
  final String weather;
  final String? temperature;
  final DateTime updatedAt;
  final Map<String, dynamic> locationDetails;
  final List<DiaryAttachment> attachments;
  final DiaryColor backgroundColor;
  final DateTime? colorUpdatedAt;
  String get dayKey => dateKey(date);

  List<String> get _nonEmptyLines => content
      .split('\n')
      .map((line) => line.trimRight())
      .where((line) => line.trim().isNotEmpty)
      .toList();

  String get bodyPreview {
    final lines = _nonEmptyLines;
    final plain = lines
        .map(_plainText)
        .where((line) => line.trim().isNotEmpty)
        .join('\n')
        .trim();
    return plain.isEmpty ? '空白日记' : plain;
  }

  String _plainText(String text) =>
      text.replaceAll(RegExp(r'[#>*_`\[\]\(\)!-]'), '');

  String get excerpt {
    final plain = bodyPreview.replaceAll('\n', ' ').trim();
    return plain.length > 80 ? '${plain.substring(0, 80)}…' : plain;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'date': date.toIso8601String(),
        'createdAt': createdAt.toIso8601String(),
        if (firstSavedAt case final saved?)
          'firstSavedAt': saved.toIso8601String(),
        'content': content,
        'title': title,
        'location': location,
        'weather': weather,
        'temperature': temperature,
        'updatedAt': updatedAt.toIso8601String(),
        if (backgroundColor != DiaryColor.none)
          'backgroundColor': backgroundColor.name,
        if (colorUpdatedAt case final time?)
          'colorUpdatedAt': time.toIso8601String(),
        'locationDetails': locationDetails,
        'attachments':
            attachments.map((attachment) => attachment.toJson()).toList(),
      };

  static DiaryEntry fromJson(Map<String, dynamic> json) {
    final date = DateTime.parse(json['date'] as String);
    final updatedAt =
        DateTime.tryParse(json['updatedAt'] as String? ?? '') ?? DateTime.now();
    return DiaryEntry(
      id: json['id'] as String? ??
          '${dateKey(date)}-${updatedAt.microsecondsSinceEpoch}',
      date: date,
      createdAt:
          DateTime.tryParse(json['createdAt'] as String? ?? '') ?? updatedAt,
      firstSavedAt: DateTime.tryParse(json['firstSavedAt'] as String? ?? ''),
      content: DiaryTopic.migrateLegacy(
          json['content'] as String? ?? '', json['topics']),
      title: (json['title'] as String?)?.trim().isNotEmpty == true
          ? (json['title'] as String).trim()
          : null,
      location: json['location'] as String? ?? '未选择地点',
      weather: json['weather'] as String? ?? '天气',
      temperature: json['temperature'] as String?,
      updatedAt: updatedAt,
      backgroundColor: DiaryColor.values
              .where((color) => color.name == json['backgroundColor'])
              .firstOrNull ??
          DiaryColor.none,
      colorUpdatedAt:
          DateTime.tryParse(json['colorUpdatedAt']?.toString() ?? ''),
      locationDetails: json['locationDetails'] is Map
          ? Map<String, dynamic>.from(json['locationDetails'] as Map)
          : const {},
      attachments: (json['attachments'] as List? ?? const [])
          .whereType<Map>()
          .map((item) => DiaryAttachment.fromJson(
              item.map((key, value) => MapEntry(key.toString(), value))))
          .where((attachment) =>
              attachment.id.isNotEmpty && attachment.relativePath.isNotEmpty)
          .toList(growable: false),
    );
  }

  static String dateKey(DateTime date) {
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '${date.year}-$month-$day';
  }
}
