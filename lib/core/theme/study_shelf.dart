part of 'today_template.dart';

class _StudyShelf extends StatefulWidget {
  const _StudyShelf(this.dates, this.open);
  final Future<Map<String, String>> dates;
  final OpenMemory open;
  @override
  State<_StudyShelf> createState() => _StudyShelfState();
}

class _StudyShelfState extends State<_StudyShelf> {
  late Future<RecordIndex> books;
  @override
  void initState() {
    super.initState();
    books = widget.dates.then(RecordIndex.snapshot);
  }

  @override
  void didUpdateWidget(_StudyShelf old) {
    super.didUpdateWidget(old);
    if (old.dates != widget.dates)
      books = widget.dates.then(RecordIndex.snapshot);
  }

  Future<void> browse(String month, Map<String, List<String>> entries,
      BuildContext origin) async {
    final days = entries.keys.toList()..sort();
    final rows = [
      for (final day in days.reversed)
        for (final (i, id) in entries[day]!.indexed)
          (id, entries[day]!.length == 1 ? day : '$day · 第 ${i + 1} 篇')
    ];
    final source = widget.dates;
    final id = await showModalBottomSheet<String>(
        context: context,
        showDragHandle: true,
        useSafeArea: true,
        builder: (ctx) => SafeArea(
            child: ListView.builder(
                shrinkWrap: true,
                itemCount: rows.length + 1,
                itemBuilder: (ctx, i) {
                  if (i == 0)
                    return Padding(
                        padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
                        child: Text(
                            '$month · ${days.length} 天 · ${rows.length} 篇',
                            style: Theme.of(ctx).textTheme.titleLarge));
                  final row = rows[i - 1];
                  return ListTile(
                      title: Text(row.$2),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.pop(ctx, row.$1));
                })));
    if (id != null && mounted && origin.mounted && source == widget.dates)
      widget.open(id, origin);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<RecordIndex>(
      future: books,
      builder: (context, snap) {
        final index = snap.data;
        if (index == null) return const SizedBox.shrink();
        final n = index.months.length;
        final theme = Theme.of(context);
        final scale = MediaQuery.textScalerOf(context).scale(13) / 13;
        final unit = scale.clamp(1.0, 2.0);
        return Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(n == 0 ? '写下第一篇日记，书架上就会多一本书。' : '书房藏书 · $n 册',
                      style: theme.textTheme.titleSmall),
                  if (n > 0) ...[
                    SizedBox(
                        height: 88 * unit,
                        child: ListView.builder(
                            key: const PageStorageKey('study-volumes'),
                            scrollDirection: Axis.horizontal,
                            itemCount: n,
                            itemBuilder: (ctx, i) {
                              final month = index.months[n - 1 - i];
                              final days = index.byMonth[month]!;
                              final m = int.parse(month.substring(5));
                              final color = const [
                                Color(0xff345754),
                                Color(0xff854533),
                                Color(0xff51455f),
                                Color(0xff725129),
                                Color(0xff344761)
                              ][(int.parse(month.substring(0, 4)) * 12 + m) %
                                  5];
                              const gold = Color(0xffffdfa7);
                              return Align(
                                  alignment: Alignment.bottomCenter,
                                  child: Padding(
                                      padding: const EdgeInsets.only(right: 3),
                                      child: Semantics(
                                          button: true,
                                          label: '翻阅 $month，${days.length} 天',
                                          excludeSemantics: true,
                                          child: Material(
                                              clipBehavior: Clip.antiAlias,
                                              color: color,
                                              borderRadius:
                                                  const BorderRadius.vertical(
                                                      top: Radius.circular(4)),
                                              child: InkWell(
                                                  onTap: () =>
                                                      browse(month, days, ctx),
                                                  child: Ink(
                                                      width: (48 +
                                                              days.length *
                                                                  .55) *
                                                          unit,
                                                      height: (74 + m % 4 * 3) *
                                                          unit,
                                                      decoration: BoxDecoration(
                                                          gradient:
                                                              LinearGradient(
                                                                  colors: [
                                                            Colors.black26,
                                                            Colors.white12,
                                                            Colors.transparent,
                                                            Colors.black26
                                                          ],
                                                                  stops: const [
                                                            0,
                                                            .12,
                                                            .75,
                                                            1
                                                          ])),
                                                      child: Column(
                                                          mainAxisAlignment:
                                                              MainAxisAlignment
                                                                  .spaceEvenly,
                                                          children: [
                                                            const Divider(
                                                                color: gold,
                                                                height: 2,
                                                                indent: 4,
                                                                endIndent: 4),
                                                            FittedBox(
                                                                child: Text(
                                                                    month
                                                                        .substring(
                                                                            0,
                                                                            4),
                                                                    style: TextStyle(
                                                                        fontSize:
                                                                            12 *
                                                                                unit,
                                                                        color:
                                                                            gold),
                                                                    textScaler:
                                                                        TextScaler
                                                                            .noScaling)),
                                                            FittedBox(
                                                                child: Text(
                                                                    '$m 月',
                                                                    style: TextStyle(
                                                                        fontSize:
                                                                            14 *
                                                                                unit,
                                                                        fontWeight:
                                                                            FontWeight
                                                                                .bold,
                                                                        color: Colors
                                                                            .white),
                                                                    textScaler:
                                                                        TextScaler
                                                                            .noScaling)),
                                                            const Divider(
                                                                color: gold,
                                                                height: 2,
                                                                indent: 4,
                                                                endIndent: 4),
                                                          ])))))));
                            })),
                    Container(
                        height: 7,
                        decoration: const BoxDecoration(
                            gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                              Color(0xffbf925c),
                              Color(0xff68442f)
                            ]))),
                  ]
                ]));
      });
}
