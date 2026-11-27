import 'package:shared_preferences/shared_preferences.dart';

enum AiBackendPreference {
  official,
  custom;

  static const key = 'ai.useOfficial';

  static AiBackendPreference read(SharedPreferences prefs) {
    return prefs.get(key) == false ? custom : official;
  }
}
