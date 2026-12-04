import 'package:flutter/material.dart';

import '../../../core/routing/app_routes.dart';
import '../../companion/presentation/companion_page.dart';
import '../../review/presentation/review_page.dart';
import '../../settings/presentation/profile_page.dart';
import 'today_page.dart';
import '../../../data/models/diary_entry.dart';

class DiaryHomePage extends StatefulWidget {
  const DiaryHomePage({super.key});

  @override
  State<DiaryHomePage> createState() => _DiaryHomePageState();
}

class _DiaryHomePageState extends State<DiaryHomePage> {
  int _currentIndex = 0;
  final _tabOverlayKey = GlobalKey<OverlayState>();
  late final List<OverlayEntry?> _tabEntries = List.filled(4, null);

  OverlayEntry _entry(int index) => _tabEntries[index] ??= OverlayEntry(
        opaque: true,
        maintainState: true,
        builder: (_) => RepaintBoundary(child: _page(index)),
      );
  final _activity = List.generate(4, (index) => ValueNotifier(index == 0));
  late final List<Widget?> _pages = [
    TodayPage(activity: _activity[0], onDiarySaved: _handleDiarySaved),
    null,
    null,
    null,
  ];

  Widget _page(int index) => _pages[index] ??= switch (index) {
        1 => ReviewPage(activity: _activity[1]),
        2 => const CompanionPage(),
        3 => ProfilePage(activity: _activity[3]),
        _ => throw RangeError.index(index, _pages),
      };

  @override
  void dispose() {
    for (final entry in _tabEntries) {
      entry?.remove();
      entry?.dispose();
    }
    for (final activity in _activity) {
      activity.dispose();
    }
    super.dispose();
  }

  void _selectTab(int index) {
    if (_currentIndex == index) return;
    _activity[_currentIndex].value = false;
    final isNew = _tabEntries[index] == null;
    final entry = _entry(index);
    final overlay = _tabOverlayKey.currentState!;
    if (isNew) {
      overlay.insert(entry);
    } else {
      overlay.rearrange([
        for (var i = 0; i < _tabEntries.length; i++)
          if (i != index && _tabEntries[i] != null) _tabEntries[i]!,
        entry,
      ]);
    }
    setState(() => _currentIndex = index);
    // Show the cached page and selected navigation item before refreshing it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _currentIndex == index) _activity[index].value = true;
    });
  }

  void _handleDiarySaved(DiaryEntry entry) {
    final now = DateTime.now();
    final isToday = entry.date.year == now.year &&
        entry.date.month == now.month &&
        entry.date.day == now.day;
    if (!isToday) _selectTab(1);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // Opaque overlay entries preserve tab state without laying out hidden
      // pages. IndexedStack still measures every child when switching tabs.
      body: Overlay(key: _tabOverlayKey, initialEntries: [_entry(0)]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentIndex,
        onDestinationSelected: _selectTab,
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.today_outlined),
            selectedIcon: Icon(Icons.today),
            label: '今日',
          ),
          NavigationDestination(
            icon: Icon(Icons.history_outlined),
            selectedIcon: Icon(Icons.history),
            label: '时光',
          ),
          NavigationDestination(
            icon: Icon(Icons.auto_awesome_outlined),
            selectedIcon: Icon(Icons.auto_awesome),
            label: '树洞',
          ),
          NavigationDestination(
            icon: Icon(Icons.person_outline),
            selectedIcon: Icon(Icons.person),
            label: '我',
          ),
        ],
      ),
    );
  }
}

void openSearch(BuildContext context) {
  Navigator.of(context).pushNamed(AppRoutes.search);
}
