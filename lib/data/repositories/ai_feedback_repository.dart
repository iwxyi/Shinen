import 'dart:convert';

import 'package:trace_stone/data/repositories/sync_preferences.dart';

import '../models/ai_feedback.dart';

class AiFeedbackRepository {
  const AiFeedbackRepository();

  static const _prefix = 'ai.feedback.';
  static const _correctionPrefix = 'ai.feedback.correction.';

  Future<void> saveFeedback(AiFeedback feedback) async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode(feedback.toJson());
    if (feedback.value == AiFeedbackValue.inaccurate) {
      await prefs.setString('$_correctionPrefix${feedback.entryId}', encoded);
    }
    await prefs.setString('$_prefix${feedback.entryId}', encoded);
  }

  Future<AiFeedback?> getFeedback(String entryId) async {
    final prefs = await SharedPreferences.getInstance();
    return _readFeedback(prefs, '$_prefix$entryId');
  }

  Future<AiFeedback?> getCorrection(String entryId) async {
    final prefs = await SharedPreferences.getInstance();
    return _readCorrection(prefs, entryId);
  }

  Future<AiFeedback?> _readCorrection(
      SharedPreferences prefs, String entryId) async {
    final correction =
        await _readFeedback(prefs, '$_correctionPrefix$entryId') ??
            await _readFeedback(prefs, '$_prefix$entryId');
    return correction?.value == AiFeedbackValue.inaccurate ? correction : null;
  }

  Future<AiFeedback?> _readFeedback(SharedPreferences prefs, String key) async {
    final raw = _safeGetString(prefs, key);
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        await prefs.remove(key);
        return null;
      }
      return AiFeedback.fromJson(decoded);
    } on Object {
      await prefs.remove(key);
      return null;
    }
  }

  Future<Map<String, AiFeedback>> listCorrections({
    Iterable<String>? entryIds,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final corrections = <String, AiFeedback>{};
    for (final id in entryIds?.toSet() ?? _entryIds(prefs)) {
      final feedback = await _readCorrection(prefs, id);
      if (feedback != null) {
        corrections[id] = feedback;
      }
    }
    return corrections;
  }

  Future<void> deleteFeedback(String entryId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('$_prefix$entryId');
    await prefs.remove('$_correctionPrefix$entryId');
  }

  Future<int> deleteAllFeedback() async {
    final prefs = await SharedPreferences.getInstance();
    final count = _entryIds(prefs).length;
    final keys = prefs
        .getKeys()
        .where((key) => key.startsWith(_prefix))
        .toList(growable: false);
    for (final key in keys) {
      await prefs.remove(key);
    }
    return count;
  }

  Set<String> _entryIds(SharedPreferences prefs) => {
        for (final key in prefs.getKeys())
          if (key.startsWith(_correctionPrefix))
            key.substring(_correctionPrefix.length)
          else if (key.startsWith(_prefix))
            key.substring(_prefix.length),
      };

  String? _safeGetString(SharedPreferences prefs, String key) {
    try {
      final value = prefs.get(key);
      return value is String ? value : null;
    } on Object {
      return null;
    }
  }
}
