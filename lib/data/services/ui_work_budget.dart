import 'package:flutter/foundation.dart' show kIsWeb;
import 'diary_background.dart' show yieldDiaryWork;

// A completed Future only yields to microtasks. Browser input/paint requires an
// event-loop turn. Apply one shared budget to repository work across services.
class UiWorkBudget {
  static final _slice = Stopwatch()..start();
  static Future<void> checkpoint() async {
    if (kIsWeb && _slice.elapsedMicroseconds >= 4000) {
      await yieldDiaryWork();
      _slice.reset();
    }
  }
}
