import '../../../core/theme/life_scene.dart';
import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import '../../../core/theme/scene_paper.dart';
import '../../../core/theme/theme_engine.dart';
import 'package:flutter/services.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/routing/app_route_observer.dart';
import '../../../core/routing/app_routes.dart';
import '../../../data/models/ai_analysis_job.dart';
import '../../../data/models/app_auth_session.dart';
import '../../../data/models/app_user_profile.dart';
import '../../../data/repositories/ai_analysis_queue_bus.dart';
import '../../../data/repositories/ai_analysis_queue_repository.dart';
import '../../../data/repositories/developer_settings_repository.dart';
import '../../../data/repositories/diary_change_bus.dart';
import '../../../data/repositories/memory_repository.dart';
import '../../../data/repositories/webdav_config_repository.dart';
import '../../../data/services/ai_analysis_queue_runner.dart';
import '../../../data/services/app_auth_service.dart';
import '../../../data/services/app_account_service.dart';
import '../../../data/services/ai_client_service.dart';
import '../../../data/services/ai_user_profile_service.dart';
import '../../../data/models/memory_entry.dart';
import '../../../data/utils/ai_source_formatter.dart';
import '../../diary/presentation/diary_preview_dialog.dart';
import '../../auth/presentation/membership_status_row.dart';
import '../../auth/presentation/official_shop.dart';
import '../../../data/services/webdav_auto_sync.dart';
import '../../../data/services/webdav_sync_service.dart';
import 'settings_tool_tiles.dart';

class ProfilePage extends StatefulWidget {
  const ProfilePage({super.key, this.active = true, this.activity});

  final bool active;
  final ValueListenable<bool>? activity;

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage>
    with RouteAware, WidgetsBindingObserver {
  final _developerSettings = const DeveloperSettingsRepository();
  final _userProfileService = const AiUserProfileService();
  final _queueRepository = const AiAnalysisQueueRepository();
  final _queueRunner = const AiAnalysisQueueRunner();
  Timer? _refreshDebounce;
  bool _routeSubscribed = false;
  bool _dirty = false;
  bool _routeCurrent = true;
  bool get _visible =>
      (widget.activity?.value ?? widget.active) && _routeCurrent;
  _ProfilePageData _data = const _ProfilePageData();
  Future<_ProfilePageData>? _loadingFuture;
  Future<AppMemberStatus?>? _memberStatus;
  bool _refreshMembership = false;
  bool _openingShop = false;
  bool _loadingInitial = true;
  bool _rebuildingProfile = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.activity?.addListener(_activityChanged);
    AiAnalysisQueueBus.version.addListener(_scheduleDynamicRefresh);
    DiaryChangeBus.version.addListener(_scheduleDynamicRefresh);
    DiaryChangeBus.syncVersion.addListener(_scheduleDynamicRefresh);
    _refreshNow();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _routeCurrent = ModalRoute.isCurrentOf(context) ?? true;
    if (_visible && _dirty) _refreshNow();
    if (_routeSubscribed) return;
    final route = ModalRoute.of(context);
    if (route is PageRoute) {
      appRouteObserver.subscribe(this, route);
      _routeSubscribed = true;
    }
  }

  @override
  void didUpdateWidget(covariant ProfilePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activity != widget.activity) {
      oldWidget.activity?.removeListener(_activityChanged);
      widget.activity?.addListener(_activityChanged);
    }
    if (widget.activity == null && !oldWidget.active && widget.active) {
      _refreshNow(refreshMembership: true);
      return;
    }
    if (_visible && _dirty) _refreshNow();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.activity?.removeListener(_activityChanged);
    _refreshDebounce?.cancel();
    AiAnalysisQueueBus.version.removeListener(_scheduleDynamicRefresh);
    DiaryChangeBus.version.removeListener(_scheduleDynamicRefresh);
    DiaryChangeBus.syncVersion.removeListener(_scheduleDynamicRefresh);
    if (_routeSubscribed) appRouteObserver.unsubscribe(this);
    super.dispose();
  }

  @override
  void didPopNext() {
    _scheduleDynamicRefresh();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _visible) {
      _refreshNow(refreshMembership: true);
    }
  }

  void _activityChanged() {
    if (_visible) _refreshNow(refreshMembership: true);
  }

  void _scheduleDynamicRefresh() {
    if (!mounted) return;
    if (!_visible) {
      _dirty = true;
      return;
    }
    _refreshDebounce?.cancel();
    _refreshDebounce = Timer(const Duration(milliseconds: 350), _refreshNow);
  }

  void _refreshNow({bool refreshMembership = false}) {
    if (!mounted) return;
    _refreshMembership = _refreshMembership || refreshMembership;
    if (!_visible) {
      _dirty = true;
      return;
    }
    _refreshDebounce?.cancel();
    _dirty = false;
    final future = _loadData();
    _loadingFuture = future;
    if (_data.isEmpty) setState(() => _loadingInitial = true);
    future.then((data) {
      if (!mounted || _loadingFuture != future) return;
      setState(() {
        final session = data.authSession;
        if (session == null) {
          _memberStatus = null;
        } else if (_refreshMembership ||
            session.userId != _data.authSession?.userId ||
            session.appId != _data.authSession?.appId) {
          _memberStatus = const AppAccountService()
              .loadMemberStatus(session)
              .then<AppMemberStatus?>((status) => status,
                  onError: (Object _) => null);
        }
        _refreshMembership = false;
        _data = data;
        _loadingInitial = false;
      });
    }).catchError((Object _) {
      if (!mounted || _loadingFuture != future) return;
      setState(() => _loadingInitial = false);
    });
  }

  Future<_ProfilePageData> _loadData() async {
    final session = await const AppAuthService().restoreSession();
    return _ProfilePageData(
      authSession: session,
      nickname: session == null
          ? ''
          : (await const AppAccountService().cachedProfile(session))
                  ?.nickname ??
              '',
      profileState: await _userProfileService.currentState(),
      profileJob: await _queueRepository
          .getJob(AiAnalysisQueueRepository.userProfileJobId),
      developerMode: await _developerSettings.isDeveloperModeEnabled(),
      memoryCount: await const MemoryRepository().countMemories(),
      webdavConfigured:
          (await const WebDavConfigRepository().loadConfig()).isConfigured,
    );
  }

  Future<void> _refresh() async {
    _refreshNow(refreshMembership: true);
    await _loadingFuture;
  }

  // Enqueueing finishes long before the runner has saved the new portrait.
  bool get _profileBusy {
    final job = _data.profileJob;
    return _rebuildingProfile ||
        job?.canRun == true ||
        job?.state == AiAnalysisJobState.running;
  }

  Future<void> _rebuildUserProfile() async {
    if (_profileBusy) return;
    setState(() => _rebuildingProfile = true);
    try {
      final profileState =
          await _userProfileService.currentState(includeCorpusChanges: false);
      if (!mounted) return;
      if (profileState.totalEntryCount == 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('暂无日记，无法生成用户画像')),
        );
        return;
      }
      await const AiClientService().loadConfig();
      if (!mounted) return;
      // The queue notification may still be debouncing after an external refresh.
      final current = await _queueRepository.getJob(
        AiAnalysisQueueRepository.userProfileJobId,
      );
      if (!mounted) return;
      if (current?.canRun == true ||
          current?.state == AiAnalysisJobState.running) {
        await _refresh();
        return;
      }
      await _queueRepository.enqueueUserProfile();
      unawaited(_queueRunner.processNext());
      if (!mounted) return;
      await _refresh();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('用户画像已加入 AI 队列')),
      );
    } on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('生成用户画像失败：$error')),
      );
    } finally {
      if (mounted) setState(() => _rebuildingProfile = false);
    }
  }

  Future<void> _reviseObservation(ProfileObservation observation) async {
    final value = await showDialog<String>(
      context: context,
      builder: (context) => _ProfileObservationEditor(text: observation.text),
    );
    if (value == null || !mounted) return;
    final saved =
        await _userProfileService.reviseObservation(observation, value);
    if (!mounted) return;
    await _refresh();
    if (mounted && !saved) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('这条画像已更新，请重新打开后修改')));
    }
  }

  Future<void> _openLogin() async {
    final changed = await Navigator.of(context).pushNamed(AppRoutes.login);
    if (changed == true) _refreshNow();
  }

  Future<void> _openAccount() async {
    await Navigator.of(context).pushNamed(AppRoutes.account);
    _refreshNow(refreshMembership: true);
  }

  Future<void> _openMembershipShop() async {
    if (_openingShop) return;
    setState(() => _openingShop = true);
    try {
      await OfficialShop.open(
        ScaffoldMessenger.of(context),
        canOpen: () => mounted && _visible,
      );
    } finally {
      if (mounted) setState(() => _openingShop = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: AppConstants.diaryPageMaxWidth,
        ),
        child: _buildProfile(context),
      ),
    );
  }

  Widget _buildProfile(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 20,
        actionsPadding: const EdgeInsets.only(right: 12),
        title: const Text('我'),
        actions: [
          IconButton(
            tooltip: '设置',
            onPressed: () =>
                Navigator.of(context).pushNamed(AppRoutes.settings),
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
      ),
      body: ScenePaper(
          child: RefreshIndicator(
        onRefresh: _refresh,
        child: _ProfileContent(
          data: _data,
          loadingInitial: _loadingInitial,
          rebuildingProfile: _profileBusy,
          onRebuildProfile: _rebuildUserProfile,
          onReviseObservation: _reviseObservation,
          header: _ProfileHeader(
            session: _data.authSession,
            nickname: _data.nickname,
            memberStatus: _memberStatus,
            openingShop: _openingShop,
            onLogin: _openLogin,
            onOpenAccount: _openAccount,
            onOpenMembershipShop: _openMembershipShop,
          ),
        ),
      )),
    );
  }
}

class _ProfileContent extends StatelessWidget {
  const _ProfileContent({
    required this.data,
    required this.loadingInitial,
    required this.rebuildingProfile,
    required this.onRebuildProfile,
    required this.onReviseObservation,
    required this.header,
  });

  final _ProfilePageData data;
  final bool loadingInitial;
  final bool rebuildingProfile;
  final VoidCallback onRebuildProfile;
  final ValueChanged<ProfileObservation> onReviseObservation;
  final Widget header;

  @override
  Widget build(BuildContext context) {
    final layout = ThemeLayout.of(context).profile;
    final tools = _ProfileAiToolsCard(
        memoryCount: loadingInitial ? null : data.memoryCount,
        webdavConfigured: data.webdavConfigured);
    final portrait = loadingInitial
        ? const Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: CircularProgressIndicator(),
            ),
          )
        : _UserProfileCard(
            profileState: data.profileState,
            profileJob: data.profileJob,
            developerMode: data.developerMode,
            rebuildingProfile: rebuildingProfile,
            onRebuildProfile: onRebuildProfile,
            onReviseObservation: onReviseObservation,
          );
    return LayoutBuilder(builder: (context, box) {
      final wide = layout != ProfileLayout.cards && box.maxWidth >= 700;
      final controls =
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        header,
        const SizedBox(height: 16),
        tools,
      ]);
      return ListView(
          key: const PageStorageKey('profile-content'),
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          children: [
            const LifeProfileHeading(),
            if (wide)
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: controls),
                const SizedBox(width: 16),
                Expanded(child: portrait)
              ])
            else ...[controls, const SizedBox(height: 16), portrait],
          ]);
    });
  }
}

class _ProfilePageData {
  const _ProfilePageData({
    this.authSession,
    this.nickname = '',
    this.memoryCount = 0,
    this.webdavConfigured = false,
    this.profileState,
    this.profileJob,
    this.developerMode = false,
  });

  final AppAuthSession? authSession;
  final String nickname;
  final int memoryCount;
  final bool webdavConfigured;
  final AiUserProfileState? profileState;
  final AiAnalysisJob? profileJob;
  final bool developerMode;

  bool get isEmpty => authSession == null && profileState == null;
}

class _ProfileHeader extends StatelessWidget {
  const _ProfileHeader({
    required this.session,
    required this.nickname,
    required this.memberStatus,
    required this.openingShop,
    required this.onLogin,
    required this.onOpenAccount,
    required this.onOpenMembershipShop,
  });

  final AppAuthSession? session;
  final String nickname;
  final Future<AppMemberStatus?>? memberStatus;
  final bool openingShop;
  final VoidCallback onLogin;
  final VoidCallback onOpenAccount;
  final VoidCallback onOpenMembershipShop;

  @override
  Widget build(BuildContext context) {
    final current = session;
    final loggedIn = current != null && current.isValid;
    final name = loggedIn ? nickname.trim() : '';
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      child: SurfaceFinish(
          child: Column(
        children: [
          InkWell(
            onTap: loggedIn ? onOpenAccount : onLogin,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 22,
                    backgroundColor: colors.primaryContainer,
                    foregroundColor: colors.onPrimaryContainer,
                    child: const Icon(Icons.person_outline),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      loggedIn ? (name.isEmpty ? '账号' : name) : '未登录用户',
                      style: theme.textTheme.titleMedium,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (loggedIn)
                    Icon(Icons.chevron_right, color: colors.onSurfaceVariant)
                  else
                    TextButton(onPressed: onLogin, child: const Text('登录')),
                ],
              ),
            ),
          ),
          if (loggedIn) ...[
            const Divider(height: 1, indent: 16, endIndent: 16),
            FutureBuilder<AppMemberStatus?>(
              key: ValueKey((current.appId, current.userId)),
              future: memberStatus,
              builder: (context, snapshot) => MembershipStatusRow(
                status: snapshot.data,
                openingShop: openingShop,
                onTap: onOpenMembershipShop,
              ),
            ),
          ],
        ],
      )),
    );
  }
}

class _ProfileAiToolsCard extends StatelessWidget {
  const _ProfileAiToolsCard({this.memoryCount, this.webdavConfigured = false});

  final bool webdavConfigured;

  final int? memoryCount;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      child: Column(
        children: [
          const DiaryQueueTile(),
          const Divider(height: 1, indent: 56, endIndent: 16),
          ListTile(
            leading: const Icon(Icons.psychology_alt_outlined),
            title: const Text('线索档案'),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              if (memoryCount != null) ...[
                Text('$memoryCount 条',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant)),
                const SizedBox(width: 8),
              ],
              const Icon(Icons.chevron_right),
            ]),
            onTap: () =>
                Navigator.of(context).pushNamed(AppRoutes.memoryManagement),
          ),
          ValueListenableBuilder<bool>(
            valueListenable: WebDavAutoSync.enabled,
            builder: (context, enabled, _) => !enabled && !webdavConfigured
                ? const SizedBox.shrink()
                : Column(children: [
                    const Divider(height: 1, indent: 56, endIndent: 16),
                    ListenableBuilder(
                      listenable: Listenable.merge([
                        WebDavAutoSync.status,
                        WebDavSyncService.backupStatus,
                      ]),
                      builder: (context, _) {
                        final status = WebDavSyncService.isBackingUp ||
                                WebDavAutoSync.status.value.isEmpty
                            ? WebDavSyncService.backupStatus.value
                            : WebDavAutoSync.status.value;
                        return SettingsStatusTile(
                          icon: Icons.cloud_sync_outlined,
                          title: 'WebDAV 云同步',
                          status: status.contains('失败')
                              ? '备份或同步失败，点击查看详情'
                              : status.isEmpty
                                  ? (enabled ? '等待同步' : '自动同步已关闭')
                                  : status,
                          route: AppRoutes.webDavSync,
                          adaptive: true,
                        );
                      },
                    ),
                  ]),
          ),
          const McpStatusTile(onlyWhenEnabled: true),
        ],
      ),
    );
  }
}

class _UserProfileCard extends StatefulWidget {
  const _UserProfileCard({
    required this.profileState,
    required this.profileJob,
    required this.developerMode,
    required this.rebuildingProfile,
    required this.onRebuildProfile,
    required this.onReviseObservation,
  });

  final AiUserProfileState? profileState;
  final AiAnalysisJob? profileJob;
  final bool developerMode;
  final bool rebuildingProfile;
  final VoidCallback onRebuildProfile;
  final ValueChanged<ProfileObservation> onReviseObservation;

  @override
  State<_UserProfileCard> createState() => _UserProfileCardState();
}

class _UserProfileCardState extends State<_UserProfileCard> {
  int _firstPortrait = 0;

  String? get _generationIssue {
    final job = widget.profileJob;
    final reason = job?.unresolvedError;
    if (reason == null) return null;
    return job!.state == AiAnalysisJobState.failed
        ? '本次画像未更新\n$reason'
        : '本次画像暂未更新，等待重试\n$reason';
  }

  List<String> _profileStatus(AiUserProfileState state) => [
        state.label,
        '引用 ${state.sourceEntryCount} 篇',
        '日记共 ${state.totalEntryCount} 篇',
        if (state.changedEntryCount > 0) '变化 ${state.changedEntryCount} 篇',
      ];

  List<String> _observationDetails(
          ProfileObservation observation, AiUserProfileState? state) =>
      [
        switch (observation.kind) {
          ProfileObservationKind.stablePreference => '持续偏好',
          ProfileObservationKind.recentNeed => '近期需要',
          ProfileObservationKind.contextChoice => '特定处境',
          ProfileObservationKind.hypothesis => '待验证的解释',
        },
        _dateLabel(observation.from),
        if (observation.from != observation.through)
          _dateLabel(observation.through),
        if (state?.evidenceWindow(observation) case final window?)
          '线索最近证据 ${_dateLabel(window.lastSeen)} · ${window.entryCount} 篇'
        else if (observation.lastSupportingDate case final date?)
          '最后印证 ${_dateLabel(date)}',
        if (state?.replacedProposalIds.contains(observation.proposal?.id) ==
            true)
          '后来的日记纠正了这条证据，待复核'
        else if (state?.needsReview(observation) == true)
          '来源有变化，待复核'
        else if (state?.needsRecentEvidence(observation) == true)
          '缺少近期印证',
        if (observation.userRevised) '已由你改写',
        if (observation.userConfirmed) '已由你确认',
      ];

  Future<void> _copyProfile(BuildContext context, AiUserProfileState state,
      MemoryEntry profile) async {
    String sourceIds(Iterable<String> ids) =>
        ids.map((id) => formatAiSourceId('entry', id)).join('、');

    final text = [
      '用户画像',
      _profileStatus(state).join(' · '),
      if (_generationIssue case final reason?) reason,
      '更新 ${_dateLabel(profile.updatedAt)} · 可信度 ${profile.confidence.toStringAsFixed(2)}',
      'memoryId: ${profile.id}',
      if (profile.tags.isNotEmpty) '标签 ${profile.tags.join('、')}',
      for (final observation in _visiblePortraits(profile, state))
        [
          '侧面像 · ${_isCurrentPhase(observation) ? '最近的处境' : '较长期的线索'}',
          _portraitText(observation),
          if (observation.portrait != null)
            '反例原文 “${observation.portrait!.counterQuote}”',
          if (observation.portrait?.stage.isNotEmpty == true)
            '线索阶段 ${observation.portrait!.stage}',
        ].join('\n\n'),
      if (profile.profileObservations.isEmpty) ...[
        profile.summary.trim(),
        if (profile.allSourceEntryIds.isNotEmpty)
          '来源日记 ${sourceIds(profile.allSourceEntryIds)}',
      ] else
        for (final observation in profile.profileObservations)
          '${observation.text}\n'
              '${_observationDetails(observation, state).join(' · ')}\n'
              '来源日记 ${sourceIds(observation.sourceIds)}',
      narrativeEvidenceCopyBlock({
        'profile': {
          'created_at': profile.createdAt.toIso8601String(),
          'updated_at': profile.updatedAt.toIso8601String(),
          'observations': [
            for (final item in profile.profileObservations)
              {
                ...item.toJson(),
                if (state.evidenceWindow(item) case final window?)
                  'evidence_window': {
                    'first_seen': _dateLabel(window.firstSeen),
                    'last_seen': _dateLabel(window.lastSeen),
                    'entry_count': window.entryCount,
                    'silent_months': window.silentMonths,
                  },
              },
          ],
          if (profile.profileAffirmation case final value?)
            'affirmation': value.toJson(),
        },
      }),
    ].where((line) => line.isNotEmpty).join('\n\n');

    var status = '已复制用户画像';
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } on PlatformException {
      status = '复制失败，请重试';
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(status)));
    }
  }

  List<ProfileObservation> _visiblePortraits(
          MemoryEntry profile, AiUserProfileState? state) =>
      profile.profileObservations
          .where((observation) =>
              (observation.portrait != null || observation.proposal != null) &&
              state?.needsReview(observation) != true)
          .toList();

  bool _isCurrentPhase(ProfileObservation observation) =>
      observation.kind == ProfileObservationKind.recentNeed ||
      observation.portrait?.currentPhase == true;

  String _portraitText(ProfileObservation observation) {
    final portrait = observation.portrait;
    if (portrait == null) return observation.text;
    // Older profiles stored a short index label in text and prose in separate fields.
    if (observation.userRevised || portrait.question.isEmpty) {
      return observation.text;
    }
    return {
      portrait.scene,
      portrait.possibleProtection.isEmpty
          ? portrait.meaning
          : portrait.possibleProtection,
      portrait.possibleCost.isEmpty ? portrait.tension : portrait.possibleCost,
      portrait.counterpoint,
      portrait.counterCondition,
    }.where((part) => part.isNotEmpty).join(' ');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = widget.profileState;
    final developerMode = widget.developerMode;
    final rebuildingProfile = widget.rebuildingProfile;
    final onRebuildProfile = widget.onRebuildProfile;
    final onReviseObservation = widget.onReviseObservation;
    final profile = state?.profile;
    final portraits = profile == null
        ? const <ProfileObservation>[]
        : _visiblePortraits(profile, state);
    final readings = portraits.isNotEmpty
        ? portraits
        : (profile?.profileObservations ?? const <ProfileObservation>[])
            .where((item) => state?.needsReview(item) != true)
            .toList();
    final page = readings.isEmpty ? 0 : _firstPortrait % readings.length;
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
                width: double.infinity,
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.psychology_alt_outlined, size: 22),
                      const SizedBox(width: 8),
                      Flexible(
                          child:
                              Text('用户画像', style: theme.textTheme.titleLarge)),
                    ]),
                    Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (developerMode && profile != null && state != null)
                            IconButton(
                              tooltip: '复制画像',
                              icon: const Icon(Icons.copy_outlined),
                              onPressed: () =>
                                  _copyProfile(context, state, profile),
                            ),
                          FilledButton.tonalIcon(
                            onPressed:
                                rebuildingProfile ? null : onRebuildProfile,
                            icon: rebuildingProfile
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2),
                                  )
                                : const Icon(Icons.auto_awesome_outlined),
                            label: Text(rebuildingProfile ? '正在生成' : '重新生成'),
                          ),
                        ]),
                  ],
                )),
            const SizedBox(height: 12),
            if (_generationIssue case final reason?)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(reason, style: theme.textTheme.bodySmall),
              ),
            if (state != null) ...[
              Wrap(
                spacing: 12,
                runSpacing: 4,
                children: [
                  for (final part in _profileStatus(state))
                    Text(part, style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    )),
                ],
              ),
              const SizedBox(height: 12),
            ],
            if (profile == null)
              Text(
                '暂无画像',
                style: theme.textTheme.bodyMedium,
              )
            else ...[
              if (profile.profileObservations.isEmpty)
                for (final paragraph in profile.summary
                    .split(RegExp(r'\n\s*\n'))
                    .map((item) => item.trim())
                    .where((item) => item.isNotEmpty)) ...[
                  Text(paragraph),
                  const SizedBox(height: 10),
                ]
              else ...[
                if (portraits.isEmpty)
                  for (final observation in readings.skip(page).take(2))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Text(observation.text),
                    ),
                if (portraits.isNotEmpty) ...[
                  for (final observation in readings.skip(page).take(2)) ...[
                    Text(
                      _portraitText(observation),
                      style: theme.textTheme.bodyMedium?.copyWith(height: 1.55),
                    ),
                    DiaryEvidenceDisclosure(
                      note: [
                        if (state?.evidenceWindow(observation)
                            case final window?)
                          '线索最近证据 ${_dateLabel(window.lastSeen)} · ${window.entryCount} 篇',
                        if (state?.needsRecentEvidence(observation) == true)
                          '这条最近没有新的证据',
                      ].join('\n'),
                      sources: [
                        for (final anchor
                            in observation.proposal?.sources ?? [])
                          (
                            entryId: anchor.entryId,
                            label: _dateLabel(anchor.date),
                            excerpt: anchor.quote,
                          ),
                        if (observation.proposal == null)
                          for (final (index, id)
                              in observation.sourceIds.indexed)
                            (
                              entryId: id,
                              label: '来源日记 ${index + 1}',
                              excerpt: null
                            ),
                      ],
                    ),
                  ],
                ],
                if (readings.length > 2)
                  TextButton(
                    onPressed: () => setState(() {
                      _firstPortrait =
                          page + 2 < readings.length ? page + 2 : 0;
                    }),
                    child: const Text('看看别的'),
                  ),
                if (profile.profileAffirmation case final source?
                    when developerMode && state?.affirmationNeedsReview != true)
                  DiaryPreviewLink(
                    title: '你曾写下「${source.quote}」',
                    entryId: source.entryId,
                  ),
                if (developerMode)
                  ExpansionTile(
                    key: const PageStorageKey('profile-evidence-details'),
                    title: const Text('查看观察依据与原文'),
                    tilePadding: EdgeInsets.zero,
                    children: [
                      for (final observation in profile.profileObservations)
                        ExpansionTile(
                          key: PageStorageKey((
                            'profile-observation',
                            observation.proposal?.id ?? observation.text
                          )),
                          tilePadding: EdgeInsets.zero,
                          title: Text(observation.text),
                          subtitle: Text(_observationDetails(observation, state)
                              .join(' · ')),
                          children: [
                            for (final (index, id)
                                in observation.sourceIds.indexed)
                              DiaryPreviewLink(
                                  entryId: id, title: '查看来源日记 ${index + 1}'),
                            TextButton(
                              onPressed: () => onReviseObservation(observation),
                              child: const Text('改写这条画像'),
                            ),
                          ],
                        ),
                    ],
                  ),
              ],
              if (developerMode) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    Chip(
                        label:
                            Text('来源 ${profile.allSourceEntryIds.length} 条')),
                    Chip(
                        label: Text(
                            '可信度 ${profile.confidence.toStringAsFixed(2)}')),
                    Chip(label: Text('更新 ${_dateLabel(profile.updatedAt)}')),
                  ],
                ),
                Text('memoryId: ${profile.id}',
                    style: theme.textTheme.bodySmall),
                Text('tags: ${profile.tags.join(', ')}',
                    style: theme.textTheme.bodySmall),
              ],
            ],
          ],
        ),
      ),
    );
  }

  static String _dateLabel(DateTime date) =>
      '${date.year}年${date.month}月${date.day}日';
}

class _ProfileObservationEditor extends StatefulWidget {
  const _ProfileObservationEditor({required this.text});
  final String text;

  @override
  State<_ProfileObservationEditor> createState() =>
      _ProfileObservationEditorState();
}

class _ProfileObservationEditorState extends State<_ProfileObservationEditor> {
  late final _controller = TextEditingController(text: widget.text);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('改写这条画像'),
        content: TextField(
          controller: _controller,
          maxLines: 4,
          autofocus: true,
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消')),
          FilledButton(
            onPressed: () {
              final value = _controller.text.trim();
              if (value.isNotEmpty) Navigator.of(context).pop(value);
            },
            child: const Text('保存'),
          ),
        ],
      );
}
