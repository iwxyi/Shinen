enum WebDavConflictChoice { local, remote, both }

class WebDavDiaryConflict<T extends Object> {
  const WebDavDiaryConflict(this.id, this.local, this.remote);

  final String id;
  final T? local;
  final T? remote;
}

class WebDavDiaryMerge<T extends Object> {
  const WebDavDiaryMerge(this.entries, this.conflicts);

  final Map<String, T> entries;
  final List<WebDavDiaryConflict<T>> conflicts;
}

WebDavDiaryMerge<T> planWebDavDiaryMerge<T extends Object>({
  required Map<String, String> baseline,
  required Map<String, T> local,
  required Map<String, T> remote,
  required String Function(T) revision,
}) {
  final entries = <String, T>{};
  final conflicts = <WebDavDiaryConflict<T>>[];
  for (final id in {...baseline.keys, ...local.keys, ...remote.keys}) {
    final localEntry = local[id];
    final remoteEntry = remote[id];
    final localRevision = localEntry == null ? null : revision(localEntry);
    final remoteRevision = remoteEntry == null ? null : revision(remoteEntry);
    final commonRevision = baseline[id] == '' ? null : baseline[id];
    final T? selected;
    if (localRevision == remoteRevision || remoteRevision == commonRevision) {
      selected = localEntry;
    } else if (localRevision == commonRevision) {
      selected = remoteEntry;
    } else {
      conflicts.add(WebDavDiaryConflict(id, localEntry, remoteEntry));
      continue;
    }
    if (selected != null) entries[id] = selected;
  }
  return WebDavDiaryMerge(
      Map.unmodifiable(entries), List.unmodifiable(conflicts));
}
