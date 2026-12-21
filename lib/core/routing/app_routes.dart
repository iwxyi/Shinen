import 'package:flutter/material.dart';

import '../../features/auth/presentation/login_page.dart';
import '../../features/auth/presentation/account_page.dart';
import '../../features/ai_insight/presentation/insight_page.dart';
import '../../features/companion/presentation/companion_page.dart';
import '../../features/diary/presentation/diary_edit_page.dart';
import '../../features/diary/presentation/diary_home_page.dart';
import '../../features/diary/presentation/diary_surface_transition.dart';
import '../../features/relationships/presentation/relationships_page.dart';
import '../../features/review/presentation/review_page.dart';
import '../../features/search/presentation/search_page.dart';
import '../../features/settings/presentation/ai_debug_page.dart';
import '../../features/settings/presentation/ai_task_queue_page.dart';
import '../../features/settings/presentation/calendar_memory_page.dart';
import '../../features/settings/presentation/custom_ai_page.dart';
import '../../features/settings/presentation/diary_lock_page.dart';
import '../../features/settings/presentation/diary_import_export_page.dart';
import '../../features/settings/presentation/memory_management_page.dart';
import '../../features/settings/presentation/recycle_bin_page.dart';
import '../../features/settings/presentation/settings_page.dart';
import '../../features/settings/presentation/shinen_mcp_page.dart';
import '../../features/settings/presentation/profile_page.dart';
import '../../features/settings/presentation/webdav_sync_page.dart';
import '../../features/shaping_stone/presentation/shaping_stone_page.dart';
import '../theme/app_motion.dart';

class DiaryRouteArguments {
  const DiaryRouteArguments({
    required this.motion,
    this.reading,
    this.focusTitle = false,
  });

  final DiarySurfaceMotion motion;
  final DiaryReadingSequence? reading;
  final bool focusTitle;
}

class AppRoutes {
  const AppRoutes._();

  static const home = '/';
  static const diaryEdit = '/diary/edit';

  static String diaryEditPath([String? id]) => id == null
      ? diaryEdit
      : Uri(path: diaryEdit, queryParameters: {'id': id}).toString();
  static const insight = '/insight';
  static const shapingStone = '/shaping-stone';
  static const companion = '/companion';
  static const review = '/review';
  static const search = '/search';
  static const relationships = '/relationships';
  static const settings = '/settings';
  static const mcp = '/settings/mcp';
  static const profile = '/profile';
  static const login = '/login';
  static const account = '/account';
  static const customAi = '/settings/custom-ai';
  static const calendarMemory = '/settings/calendar-memory';
  static const memoryManagement = '/settings/memories';
  static const aiTaskQueue = '/settings/ai-task-queue';
  static const aiDebug = '/settings/ai-debug';
  static const recycleBin = '/settings/recycle-bin';
  static const diaryLock = '/settings/diary-lock';
  static const diaryImportExport = '/settings/diary-import-export';
  static const webDavSync = '/settings/webdav';

  static Route<dynamic>? onGenerateRoute(RouteSettings settings) {
    final name = settings.name ?? '';
    if (name == diaryEdit || name.startsWith('$diaryEdit?')) {
      final arguments = settings.arguments;
      final options = arguments is DiaryRouteArguments ? arguments : null;
      final reading =
          arguments is DiaryReadingSequence ? arguments : options?.reading;
      final motion = options?.motion ??
          DiarySurfaceMotion.fromBounds(null, reduced: false);
      return _DiaryPageRoute(
        settings: settings,
        motion: motion,
        // The paged reader reveals the source when swiped beyond its edge.
        opaque: reading == null,
        builder: (_) => reading == null
            ? DiaryEditPage(
                entryId: arguments is String
                    ? arguments
                    : Uri.tryParse(name)?.queryParameters['id'],
                focusTitle: options?.focusTitle ?? arguments == true,
              )
            : DiaryReader(
                sequence: reading,
                onDismissFromEdge: () => motion.dismissedByPaging = true,
              ),
      );
    }
    final builder = routes[settings.name];
    // A deep link is expanded into path prefixes by Navigator. A prefix like
    // /diary must be skipped so Back can return to the real previous page.
    if (builder == null) return null;
    return MaterialPageRoute(settings: settings, builder: builder);
  }

  static Route<dynamic> onUnknownRoute(RouteSettings settings) =>
      MaterialPageRoute(
        settings: settings,
        builder: (_) => _UnknownRoutePage(routeName: settings.name),
      );

  static Map<String, WidgetBuilder> get routes => {
        home: (_) => const DiaryHomePage(),
        insight: (_) => const InsightPage(),
        shapingStone: (_) => const ShapingStonePage(),
        companion: (_) => const CompanionPage(),
        review: (_) => const ReviewPage(),
        search: (context) {
          final query = ModalRoute.of(context)?.settings.arguments;
          return SearchPage(initialQuery: query is String ? query : '');
        },
        relationships: (_) => const RelationshipsPage(),
        login: (_) => const LoginPage(),
        account: (_) => const AccountPage(),
        settings: (_) => const SettingsPage(),
        mcp: (_) => const ShinenMcpPage(),
        profile: (_) => const Scaffold(body: SafeArea(child: ProfilePage())),
        customAi: (_) => const CustomAiPage(),
        calendarMemory: (_) => const CalendarMemoryPage(),
        memoryManagement: (_) => const MemoryManagementPage(),
        aiTaskQueue: (_) => const AiTaskQueuePage(),
        aiDebug: (_) => const AiDebugPage(),
        recycleBin: (_) => const RecycleBinPage(),
        diaryLock: (_) => const DiaryLockPage(),
        diaryImportExport: (_) => const DiaryImportExportPage(),
        webDavSync: (_) => const WebDavSyncPage(),
      };
}

class _DiaryPageRoute extends PageRouteBuilder<Object?> {
  _DiaryPageRoute({
    required super.settings,
    required super.opaque,
    required DiarySurfaceMotion motion,
    required WidgetBuilder builder,
  }) : super(
          transitionDuration: motion.reduced ? Duration.zero : AppMotion.expand,
          reverseTransitionDuration:
              motion.reduced ? Duration.zero : AppMotion.collapse,
          pageBuilder: (context, _, __) => builder(context),
          transitionsBuilder: (context, animation, _, child) =>
              DiarySurfaceTransition(
            animation: animation,
            motion: motion,
            paperKey: const ValueKey('diary-reader-expanding-paper'),
            paperColor: Theme.of(context).scaffoldBackgroundColor,
            paperRadius: 0,
            child: child,
          ),
        );

  // Keep the source in place while the diary surface expands from it.
  @override
  bool canTransitionFrom(TransitionRoute<dynamic> previousRoute) => false;
}

class _UnknownRoutePage extends StatelessWidget {
  const _UnknownRoutePage({required this.routeName});

  final String? routeName;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('页面不存在')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('没有找到页面：${routeName ?? 'unknown'}'),
        ),
      ),
    );
  }
}
