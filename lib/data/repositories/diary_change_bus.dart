import 'package:flutter/foundation.dart';

class DiaryChangeBus {
  DiaryChangeBus._();

  static final ValueNotifier<int> version = ValueNotifier<int>(0);
  static final ValueNotifier<int> syncVersion = ValueNotifier<int>(0);

  static void bump() {
    refreshPages();
    requestSync();
  }

  static void refreshPages() {
    version.value = version.value + 1;
  }

  static void requestSync() {
    syncVersion.value = syncVersion.value + 1;
  }
}
