import 'dart:convert';

import 'package:flutter/services.dart';

/// Checks the shared JSON Schema vocabulary used by the generation contract.
/// Domain checks such as fresh revisions and implied causality run separately.
class NarrativeSchema {
  NarrativeSchema.fromJson(Map<String, dynamic> contract)
      : _definitions = contract[r'$defs'] as Map<String, dynamic>;

  final Map<String, dynamic> _definitions;
  static Future<NarrativeSchema>? _loading;

  static Future<NarrativeSchema> load() => _loading ??= rootBundle
      .loadString('assets/schemas/narrative_v2.json')
      .then((text) =>
          NarrativeSchema.fromJson(jsonDecode(text) as Map<String, dynamic>));

  bool accepts(String kind, Object? data) => firstViolation(kind, data) == null;

  /// Send the same constraints the validator applies, with references expanded
  /// so the model can see the complete expected structure for this response.
  String promptContract(String kind,
      {Set<String> omitOptional = const {},
      Map<String, List<String>> optionFields = const {},
      Map<String, List<String>> derivedFields = const {},
      Map<String, List<String>> requiredFields = const {},
      Map<String, List<String>> requiredOptions = const {}}) {
    final schema = _expand(_definition(kind)) as Map;
    for (final key in omitOptional) {
      if (!(schema['required'] as List).contains(key)) {
        (schema['properties'] as Map).remove(key);
      }
    }
    Map nodeAt(String path) {
      var node = schema;
      if (path.isNotEmpty) {
        for (final part in path.split('.')) {
          node = node[part] as Map;
        }
      }
      return node;
    }

    for (final row in derivedFields.entries) {
      final node = nodeAt(row.key);
      node['required'] = (node['required'] as List)
          .where((field) => !row.value.contains(field))
          .toList();
    }
    for (final row in requiredFields.entries) {
      final node = nodeAt(row.key);
      node['required'] = {...node['required'] as List, ...row.value}.toList();
    }
    for (final row in optionFields.entries) {
      final node = nodeAt(row.key);
      final fields = node['required'] as List;
      node['required'] =
          fields.where((field) => !row.value.contains(field)).toList();
      final properties = node['properties'] as Map;
      if (requiredOptions[row.key] case final choices?) {
        (node['required'] as List).add('source_option');
        for (final field in row.value) {
          properties.remove(field);
        }
        properties['source_option'] = {'type': 'string', 'enum': choices};
        node['additionalProperties'] = false;
        continue;
      }
      node['anyOf'] = [
        {
          'required': ['source_option']
        },
        {'required': row.value},
      ];
      properties['source_option'] = {'type': 'string', 'minLength': 1};
    }
    return jsonEncode(schema);
  }

  String? firstViolation(String kind, Object? data) =>
      _violation(data, _definition(kind), r'$');

  Map<String, dynamic> _definition(String kind) =>
      _definitions[kind] as Map<String, dynamic>;

  Object? _expand(Object? node) {
    if (node is Map) {
      if (node[r'$ref'] case final String ref) {
        return _expand(_definition(ref.split('/').last));
      }
      return {
        for (final field in node.entries) field.key: _expand(field.value)
      };
    }
    if (node is List) return node.map(_expand).toList();
    return node;
  }

  String? _violation(Object? value, Map<String, dynamic> schema, String path) {
    if (schema[r'$ref'] case final String ref) {
      return _violation(value, _definition(ref.split('/').last), path);
    }
    if (schema['type'] case final type?) {
      final types = type is List ? type : [type];
      if (!types.any((type) => switch (type) {
            'object' => value is Map,
            'array' => value is List,
            'string' => value is String,
            'null' => value == null,
            'number' => value is num,
            'integer' => value is int,
            'boolean' => value is bool,
            _ => false,
          })) return '$path 应为 ${types.join(' 或 ')}';
    }
    if (schema['enum'] case final List values when !values.contains(value)) {
      return '$path 只能取 ${values.join('、')}';
    }
    if (value is Map) {
      final requiredKeys = schema['required'] as List? ?? [];
      for (final key in requiredKeys) {
        if (!value.containsKey(key)) return '$path.$key 缺失';
      }
      final properties = schema['properties'] as Map? ?? {};
      for (final field in properties.entries) {
        if (!value.containsKey(field.key)) continue;
        final issue = _violation(value[field.key],
            field.value as Map<String, dynamic>, '$path.${field.key}');
        if (issue != null) return issue;
      }
    }
    if (value is List) {
      final issue = _lengthIssue(
          value.length, schema['minItems'], schema['maxItems'], '项');
      if (issue != null) return '$path $issue';
      final child = schema['items'] as Map<String, dynamic>?;
      if (child != null) {
        for (final (index, item) in value.indexed) {
          final issue = _violation(item, child, '$path[$index]');
          if (issue != null) return issue;
        }
      }
    }
    if (value is String) {
      final pattern = schema['pattern'] as String?;
      final issue = _lengthIssue(
          value.runes.length, schema['minLength'], schema['maxLength'], '字');
      if (issue != null) return '$path $issue';
      if (pattern != null && !RegExp(pattern).hasMatch(value)) {
        return '$path 须符合 $pattern';
      }
    }
    return null;
  }

  String? _lengthIssue(int length, Object? min, Object? max, String unit) {
    if (min is int && length < min) return '至少需要 $min $unit';
    if (max is int && length > max) return '最多允许 $max $unit';
    return null;
  }
}
