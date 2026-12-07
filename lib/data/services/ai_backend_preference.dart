import 'package:trace_stone/data/repositories/sync_preferences.dart';

enum AiBackendPreference {
  official,
  custom;

  static const key = 'ai.useOfficial';

  static AiBackendPreference read(SharedPreferences prefs) {
    return prefs.get(key) == false ? custom : official;
  }
}
