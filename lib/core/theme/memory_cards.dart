import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

typedef MemorySummary = ({String? title, String excerpt});
typedef MemoryLoader = Future<Map<String, MemorySummary>> Function(
    List<String> ids);
typedef MemoryRow = ({String id, String label});

/// The date index stays content-free. Only visible batches request short excerpts.
class MemorySource extends InheritedWidget {
  const MemorySource(
      {super.key,
      required this.load,
      required this.snapshot,
      required super.child});
  final MemoryLoader load;
  final Object? snapshot;
  static MemorySource? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MemorySource>();
  @override
  bool updateShouldNotify(MemorySource old) =>
      !identical(snapshot, old.snapshot) || load != old.load;
}

List<MemoryRow> dayRows(String day, List<String> ids) => [
      for (final (i, id) in ids.indexed)
        (id: id, label: ids.length == 1 ? day : '$day · 第 ${i + 1} 篇')
    ];

List<MemoryRow> sheetRows(String day, List<String> ids) =>
    [for (final id in ids) (id: id, label: day)];

Future<String?> showMemoryList(BuildContext context, List<MemoryRow> rows,
    {String? heading}) {
  final source = MemorySource.of(context);
  const batch = 6;
  return showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
          child: ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(ctx).height * .75),
              child: ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  shrinkWrap: true,
                  itemCount: 1 + (rows.length / batch).ceil(),
                  itemBuilder: (_, i) {
                    if (i == 0)
                      return heading == null
                          ? const SizedBox.shrink()
                          : Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: Text(heading,
                                  style: Theme.of(ctx).textTheme.titleLarge));
                    return MemoryCards(
                        source: source,
                        compact: true,
                        rows: rows.skip((i - 1) * batch).take(batch).toList(),
                        open: (id, _) => Navigator.pop(ctx, id));
                  }))));
}

class MemoryCards extends StatefulWidget {
  const MemoryCards(
      {super.key,
      required this.rows,
      required this.open,
      this.directory,
      this.compact = false,
      required this.source});
  final Widget Function(Map<String, MemorySummary>)? directory;
  final List<MemoryRow> rows;
  final void Function(String, BuildContext) open;
  final MemorySource? source;
  final bool compact;
  @override
  State<MemoryCards> createState() => _MemoryCardsState();
}

class _MemoryCardsState extends State<MemoryCards> {
  Future<Map<String, MemorySummary>>? result;
  void load() {
    result = widget.source?.load([for (final row in widget.rows) row.id]);
  }

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void didUpdateWidget(MemoryCards old) {
    super.didUpdateWidget(old);
    if (!listEquals(old.rows, widget.rows) ||
        !identical(old.source?.snapshot, widget.source?.snapshot) ||
        old.source?.load != widget.source?.load) load();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<
          Map<String, MemorySummary>>(
      key: ObjectKey(result),
      future: result,
      builder: (_, state) =>
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (state.hasError)
              TextButton.icon(
                  onPressed: () => setState(load),
                  icon: const Icon(Icons.refresh),
                  label: const Text('摘录加载失败，点此重试')),
            if (widget.directory != null)
              widget.directory!(state.data ?? const {})
            else
              for (final row in widget.rows)
                Builder(builder: (origin) {
                  final item = state.data?[row.id];
                  final title = item?.title?.trim() ?? '';
                  final excerpt = item?.excerpt.trim() ?? '';
                  final theme = Theme.of(origin);
                  if (widget.compact) {
                    return InkWell(
                        key: ValueKey('memory-${row.id}'),
                        onTap: () => widget.open(row.id, origin),
                        child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(children: [
                                    Text(row.label,
                                        style: theme.textTheme.labelMedium
                                            ?.copyWith(
                                                color:
                                                    theme.colorScheme.primary)),
                                    const SizedBox(width: 12),
                                    Expanded(
                                        child: state.connectionState ==
                                                ConnectionState.waiting
                                            ? const LinearProgressIndicator(
                                                minHeight: 2)
                                            : Text(
                                                title.isEmpty ? '无标题' : title,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: theme
                                                    .textTheme.bodyMedium
                                                    ?.copyWith(
                                                        fontWeight: FontWeight
                                                            .normal))),
                                    const Icon(Icons.chevron_right, size: 18)
                                  ]),
                                  if (excerpt.isNotEmpty &&
                                      excerpt != title) ...[
                                    const SizedBox(height: 4),
                                    Text(excerpt,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.bodyMedium
                                            ?.copyWith(
                                                color: theme.colorScheme
                                                    .onSurfaceVariant
                                                    .withValues(alpha: 0.76)))
                                  ]
                                ])));
                  }
                  return Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                          key: ValueKey('memory-${row.id}'),
                          onTap: () => widget.open(row.id, origin),
                          child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 16, vertical: 12),
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(children: [
                                      Expanded(
                                          child: Text(row.label,
                                              style: theme.textTheme.labelMedium
                                                  ?.copyWith(
                                                      color: theme.colorScheme
                                                          .primary))),
                                      const Icon(Icons.chevron_right, size: 18)
                                    ]),
                                    if (title.isNotEmpty) ...[
                                      const SizedBox(height: 5),
                                      Text(title,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.titleMedium)
                                    ],
                                    if (excerpt.isNotEmpty &&
                                        excerpt != title) ...[
                                      const SizedBox(height: 4),
                                      Text(excerpt,
                                          maxLines: title.isEmpty ? 3 : 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.bodyMedium
                                              ?.copyWith(height: 1.5))
                                    ],
                                    if (state.connectionState ==
                                        ConnectionState.waiting)
                                      const LinearProgressIndicator(
                                          minHeight: 2),
                                    if (state.hasData && item == null)
                                      const Text('暂无摘录'),
                                  ]))));
                })
          ]));
}
