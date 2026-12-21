import 'package:flutter/foundation.dart';
import 'diary_sample_scope.dart';

class DiaryChangeBus {
  DiaryChangeBus._();

  static final ValueNotifier<int> version = ValueNotifier<int>(0);
  static final ValueNotifier<int> syncVersion = ValueNotifier<int>(0);

  static void bump() {
    refreshPages();
    requestSync();
  }

  static void refreshPages() {
    if (DiarySampleScope.current != null) return;
    version.value = version.value + 1;
  }

  static void requestSync() {
    if (DiarySampleScope.current != null) return;
    syncVersion.value = syncVersion.value + 1;
  }
}
