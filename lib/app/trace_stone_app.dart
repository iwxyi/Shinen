import '../core/theme/life_options.dart';
import 'dart:async';
import '../core/theme/ambient.dart';

import '../data/repositories/diary_change_bus.dart';
import '../data/services/webdav_auto_sync.dart';

import 'package:flutter/material.dart';

import '../core/constants/app_constants.dart';
import '../core/routing/app_route_observer.dart';
import '../core/routing/app_routes.dart';
import '../core/widgets/app_error_overlay.dart';
import '../data/repositories/app_lock_repository.dart';
import '../data/repositories/app_auth_repository.dart';
import '../data/models/app_user_profile.dart';
import '../data/services/app_account_service.dart';
import '../data/services/app_backend_client.dart';
import '../features/auth/presentation/official_shop.dart';
import '../data/services/app_lock_authenticator.dart';
import '../data/services/app_startup_service.dart';
import '../data/services/shinen_mcp_bridge.dart';
import 'app_lock_gate.dart';
import 'theme_controller.dart';

class TraceStoneApp extends StatefulWidget {
  const TraceStoneApp({
    super.key,
    this.startupService = const AppStartupService(),
    this.appLockRepository = const AppLockRepository(),
    this.appLockAuthenticator = const LocalAppLockAuthenticator(),
  });

  final AppStartupService startupService;
  final AppLockRepository appLockRepository;
  final AppLockAuthenticator appLockAuthenticator;

  @override
  State<TraceStoneApp> createState() => _TraceStoneAppState();
}

class _TraceStoneAppState extends State<TraceStoneApp>
    with WidgetsBindingObserver {
  final _lockGateKey = GlobalKey<AppLockGateState>();
  final _navigatorKey = GlobalKey<NavigatorState>();
  final _messengerKey = GlobalKey<ScaffoldMessengerState>();
  late final StreamSubscription<OfficialAiBalanceWarning> _balanceSubscription;
  bool _showingBalanceWarning = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _balanceSubscription = AppBackendClient.balanceWarnings.listen(
      (warning) => unawaited(_showBalanceWarning(warning)),
    );
    ShinenMcpBridge.instance.canAccess =
        () => _lockGateKey.currentState?.allowsLocalBridge == true;
    DiaryChangeBus.syncVersion.addListener(WebDavAutoSync.schedule);
    unawaited(WebDavAutoSync.initialize());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_balanceSubscription.cancel());
    DiaryChangeBus.syncVersion.removeListener(WebDavAutoSync.schedule);
    WebDavAutoSync.cancel();
    ShinenMcpBridge.instance.canAccess = null;
    unawaited(ShinenMcpBridge.instance.disconnect(forget: false));
    super.dispose();
  }

  Future<void> _showBalanceWarning(OfficialAiBalanceWarning warning) async {
    if (_showingBalanceWarning) return;
    _showingBalanceWarning = true;
    try {
      const repository = AppAuthRepository();
      final current = await repository.loadSession();
      final baseUrl = await repository.loadBaseUrl();
      final messenger = _messengerKey.currentState;
      if (!mounted ||
          _lockGateKey.currentState?.allowsLocalBridge != true ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
          current == null ||
          current.userId != warning.session.userId ||
          current.appId != warning.session.appId ||
          baseUrl != warning.baseUrl ||
          messenger == null) {
        return;
      }
      final status = const AppAccountService()
          .loadMemberStatus(current)
          .then<AppMemberStatus?>((value) => value,
              onError: (Object _) => null);
      await messenger
          .showSnackBar(
            SnackBar(
              duration: const Duration(seconds: 12),
              content: FutureBuilder<AppMemberStatus?>(
                future: status,
                builder: (context, snapshot) {
                  final member = snapshot.data;
                  return Text(member == null
                      ? '官方 AI 点数不足'
                      : '官方 AI 点数不足 · ${member.active ? '会员' : '免费用户'}');
                },
              ),
              action: SnackBarAction(
                label: '前往商城',
                onPressed: () => unawaited(OfficialShop.open(
                  messenger,
                  canOpen: () =>
                      _lockGateKey.currentState?.allowsLocalBridge == true,
                )),
              ),
            ),
          )
          .closed;
    } finally {
      _showingBalanceWarning = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _lockGateKey.currentState?.markBackgrounded(DateTime.now());
      WebDavAutoSync.cancel();
      return;
    }
    if (state != AppLifecycleState.resumed) return;
    WebDavAutoSync.schedule();
    unawaited(widget.startupService.resumeAiQueue(recoverAiFailures: false));
    unawaited(_lockGateKey.currentState?.handleResumed(DateTime.now()));
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: themeController,
      builder: (context, _) {
        final locale = Localizations.maybeLocaleOf(context) ??
            WidgetsBinding.instance.platformDispatcher.locale;
        return MaterialApp(
          title: AppConstants.displayNameFor(locale.languageCode),
          debugShowCheckedModeBanner: false,
          theme: themeController.lightTheme,
          darkTheme: themeController.darkTheme,
          themeMode: themeController.themeMode,
          routes: AppRoutes.routes,
          onGenerateRoute: AppRoutes.onGenerateRoute,
          onUnknownRoute: AppRoutes.onUnknownRoute,
          navigatorObservers: [appRouteObserver],
          navigatorKey: _navigatorKey,
          scaffoldMessengerKey: _messengerKey,
          initialRoute: AppRoutes.home,
          builder: (context, child) {
            return AppLockGate(
              key: _lockGateKey,
              repository: widget.appLockRepository,
              authenticator: widget.appLockAuthenticator,
              onUnlocked: () => unawaited(
                  ShinenMcpBridge.instance.restore(_navigatorKey.currentState)),
              child: AppErrorOverlay(
                child: LifeScope(
                    options: themeController.lifeFor(themeController.current),
                    child: AmbientScope(
                        enabled: themeController.ambient,
                        child: child ?? const SizedBox.shrink())),
              ),
            );
          },
        );
      },
    );
  }
}
