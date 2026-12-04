Future<List<String>?> indexedDiaryIds(
  String start,
  String end,
  Future<Map<String, String>> Function() loadDates,
) async =>
    null;

void invalidateDiaryDateIndex() {}

Future<Map<String, int>?> indexedDiaryDayCounts(
  String start,
  String end,
  Future<Map<String, String>> Function() loadDates,
) async =>
    null;

Future<void> updateDiaryDates(Map<String, String?> changes) async {}
