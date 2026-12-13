import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/routing/app_route_observer.dart';
import '../../../core/routing/app_routes.dart';
import '../../../data/models/app_auth_session.dart';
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
import '../../ai_insight/presentation/narrative_verdict_actions.dart';
import '../../../data/services/webdav_auto_sync.dart';
import '../../../data/services/webdav_sync_service.dart';

class ProfilePage extends StatefulWidget {
  const ProfilePage({super.key, this.active = true, this.activity});

  final bool active;
  final ValueListenable<bool>? activity;

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> with RouteAware {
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
  bool _loadingInitial = true;
  bool _rebuildingProfile = false;

  @override
  void initState() {
    super.initState();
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
    if (_visible && _dirty) _refreshNow();
  }

  @override
  void dispose() {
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

  void _activityChanged() {
    if (_visible && _dirty) _refreshNow();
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

  void _refreshNow() {
    if (!mounted) return;
    if (!_visible) {
      _dirty = true;
      return;
    }
    _dirty = false;
    final future = _loadData();
    _loadingFuture = future;
    if (_data.isEmpty) setState(() => _loadingInitial = true);
    future.then((data) {
      if (!mounted || _loadingFuture != future) return;
      setState(() {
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
      developerMode: await _developerSettings.isDeveloperModeEnabled(),
      memoryCount: await const MemoryRepository().countMemories(),
      webdavConfigured:
          (await const WebDavConfigRepository().loadConfig()).isConfigured,
    );
  }

  Future<void> _refresh() async {
    _refreshNow();
    await _loadingFuture;
  }

  Future<void> _rebuildUserProfile() async {
    if (_rebuildingProfile) return;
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

  Future<void> _confirmObservation(ProfileObservation observation) async {
    final saved = await _userProfileService
        .reviseObservation(observation, observation.text, confirm: true);
    if (!mounted) return;
    await _refresh();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(saved ? '已记下你的确认' : '这条画像已更新，请重新打开')));
    }
  }

  Future<void> _openLogin() async {
    final changed = await Navigator.of(context).pushNamed(AppRoutes.login);
    if (changed == true) _refreshNow();
  }

  Future<void> _openAccount() async {
    await Navigator.of(context).pushNamed(AppRoutes.account);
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
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: _ProfileContent(
          data: _data,
          loadingInitial: _loadingInitial,
          rebuildingProfile: _rebuildingProfile,
          onRebuildProfile: _rebuildUserProfile,
          onReviseObservation: _reviseObservation,
          onConfirmObservation: _confirmObservation,
          onOpenAccount: _openAccount,
          onLogin: _openLogin,
        ),
      ),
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
    required this.onConfirmObservation,
    required this.onOpenAccount,
    required this.onLogin,
  });

  final _ProfilePageData data;
  final bool loadingInitial;
  final bool rebuildingProfile;
  final VoidCallback onRebuildProfile;
  final ValueChanged<ProfileObservation> onReviseObservation;
  final ValueChanged<ProfileObservation> onConfirmObservation;
  final VoidCallback onOpenAccount;
  final VoidCallback onLogin;

  @override
  Widget build(BuildContext context) {
    return ListView(
      key: const PageStorageKey('profile-content'),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(20),
      children: [
        _ProfileHeader(
          session: data.authSession,
          nickname: data.nickname,
          onLogin: onLogin,
          onOpenAccount: onOpenAccount,
        ),
        const SizedBox(height: 16),
        _ProfileAiToolsCard(
            memoryCount: loadingInitial ? null : data.memoryCount,
            webdavConfigured: data.webdavConfigured),
        const SizedBox(height: 24),
        if (loadingInitial)
          const Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: CircularProgressIndicator(),
            ),
          )
        else
          _UserProfileCard(
            profileState: data.profileState,
            developerMode: data.developerMode,
            rebuildingProfile: rebuildingProfile,
            onRebuildProfile: onRebuildProfile,
            onReviseObservation: onReviseObservation,
            onConfirmObservation: onConfirmObservation,
          ),
      ],
    );
  }
}

class _ProfilePageData {
  const _ProfilePageData({
    this.authSession,
    this.nickname = '',
    this.memoryCount = 0,
    this.webdavConfigured = false,
    this.profileState,
    this.developerMode = false,
  });

  final AppAuthSession? authSession;
  final String nickname;
  final int memoryCount;
  final bool webdavConfigured;
  final AiUserProfileState? profileState;
  final bool developerMode;

  bool get isEmpty => authSession == null && profileState == null;
}

class _ProfileHeader extends StatelessWidget {
  const _ProfileHeader({
    required this.session,
    required this.nickname,
    required this.onLogin,
    required this.onOpenAccount,
  });

  final AppAuthSession? session;
  final String nickname;
  final VoidCallback onLogin;
  final VoidCallback onOpenAccount;

  @override
  Widget build(BuildContext context) {
    final loggedIn = session?.isValid ?? false;
    final mobile = loggedIn ? _maskMobile(session!.mobile) : '未登录用户';
    final name = loggedIn ? nickname.trim() : '';
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: loggedIn ? onOpenAccount : onLogin,
      child: Card(
        elevation: 0,
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Row(
            children: [
              const CircleAvatar(radius: 24, child: Icon(Icons.person_outline)),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name.isEmpty ? mobile : name,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (name.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(mobile,
                          style: Theme.of(context).textTheme.bodySmall),
                    ],
                  ],
                ),
              ),
              if (loggedIn)
                const Icon(Icons.chevron_right)
              else
                TextButton(onPressed: onLogin, child: const Text('登录')),
            ],
          ),
        ),
      ),
    );
  }

  String _maskMobile(String mobile) {
    if (mobile.length < 7) return mobile.isEmpty ? '已登录' : mobile;
    return '${mobile.substring(0, 3)}****${mobile.substring(mobile.length - 4)}';
  }
}

class _ProfileAiToolsCard extends StatelessWidget {
  const _ProfileAiToolsCard({this.memoryCount, this.webdavConfigured = false});

  final bool webdavConfigured;

  final int? memoryCount;

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 0,
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.auto_awesome_motion_outlined),
            title: const Text('AI 整理进度'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).pushNamed(AppRoutes.aiTaskQueue),
          ),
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
                        return ListTile(
                          leading: const Icon(Icons.cloud_sync_outlined),
                          title: const Text('WebDAV 云同步'),
                          subtitle: Text(
                              status.contains('失败')
                                  ? '备份或同步失败，点击查看详情'
                                  : status.isEmpty
                                      ? (enabled ? '等待同步' : '自动同步已关闭')
                                      : status,
                              style: TextStyle(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant)),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => Navigator.of(context)
                              .pushNamed(AppRoutes.webDavSync),
                        );
                      },
                    ),
                  ]),
          ),
        ],
      ),
    );
  }
}

class _UserProfileCard extends StatelessWidget {
  const _UserProfileCard({
    required this.profileState,
    required this.developerMode,
    required this.rebuildingProfile,
    required this.onRebuildProfile,
    required this.onReviseObservation,
    required this.onConfirmObservation,
  });

  final AiUserProfileState? profileState;
  final bool developerMode;
  final bool rebuildingProfile;
  final VoidCallback onRebuildProfile;
  final ValueChanged<ProfileObservation> onReviseObservation;
  final ValueChanged<ProfileObservation> onConfirmObservation;

  List<String> _profileStatus(AiUserProfileState state) => [
        state.label,
        '引用 ${state.sourceEntryCount} 篇 · 日记共 ${state.totalEntryCount} 篇',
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
        if (observation.lastSupportingDate case final date?)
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
      '更新 ${_dateLabel(profile.updatedAt)} · 可信度 ${profile.confidence.toStringAsFixed(2)}',
      'memoryId: ${profile.id}',
      if (profile.tags.isNotEmpty) '标签 ${profile.tags.join('、')}',
      for (final observation in _visiblePortraits(profile, state))
        [
          '侧面像 · ${_isCurrentPhase(observation) ? '最近的处境' : '较长期的线索'}',
          ..._portraitParagraphs(observation.portrait!),
          '反例原文 “${observation.portrait!.counterQuote}”',
          if (observation.portrait!.stage.isNotEmpty)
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
          'observations':
              profile.profileObservations.map((item) => item.toJson()).toList(),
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
              observation.portrait != null &&
              state?.needsReview(observation) != true)
          .take(5)
          .toList();

  bool _isCurrentPhase(ProfileObservation observation) =>
      observation.kind == ProfileObservationKind.recentNeed ||
      observation.portrait?.currentPhase == true;

  List<String> _portraitParagraphs(ProfilePortrait portrait) => [
        portrait.scene,
        '“${portrait.quote}”',
        portrait.possibleProtection.isEmpty
            ? portrait.meaning
            : portrait.possibleProtection,
        portrait.possibleCost.isEmpty
            ? portrait.tension
            : portrait.possibleCost,
        portrait.counterpoint,
        if (portrait.counterCondition.isNotEmpty &&
            portrait.counterCondition != portrait.counterpoint)
          portrait.counterCondition,
        portrait.question,
      ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = profileState;
    final profile = state?.profile;
    final portraits = profile == null
        ? const <ProfileObservation>[]
        : _visiblePortraits(profile, state);
    return Card(
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.psychology_alt_outlined, size: 22),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('用户画像', style: theme.textTheme.titleLarge),
                ),
                if (developerMode && profile != null && state != null)
                  IconButton(
                    tooltip: '复制画像',
                    icon: const Icon(Icons.copy_outlined),
                    onPressed: () => _copyProfile(context, state, profile),
                  ),
                FilledButton.tonalIcon(
                  onPressed: rebuildingProfile ? null : onRebuildProfile,
                  icon: rebuildingProfile
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.auto_awesome_outlined),
                  label: Text(rebuildingProfile ? '生成中' : '重新生成'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (state != null) ...[
              Text(
                _profileStatus(state).join(' · '),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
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
                  for (final observation in profile.profileObservations)
                    if (state?.needsReview(observation) != true)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Text(observation.text),
                      ),
                for (final current in [false, true])
                  if (portraits
                      .any((item) => _isCurrentPhase(item) == current)) ...[
                    Text(current ? '最近的处境' : '较长期的线索',
                        style: theme.textTheme.titleSmall),
                    for (final observation in portraits
                        .where((item) => _isCurrentPhase(item) == current))
                      Padding(
                        padding: const EdgeInsets.only(top: 10, bottom: 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (final paragraph
                                in _portraitParagraphs(observation.portrait!))
                              Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: Text(paragraph),
                              ),
                            if (state?.needsRecentEvidence(observation) == true)
                              const Text('这条最近没有新的证据'),
                            if (observation.proposal case final proposal?)
                              NarrativeVerdictActions(proposal: proposal)
                            else
                              PopupMenuButton<String>(
                                tooltip: '回应这段侧面像',
                                onSelected: (choice) {
                                  if (choice == 'confirm') {
                                    onConfirmObservation(observation);
                                  } else {
                                    onReviseObservation(observation);
                                  }
                                },
                                itemBuilder: (_) => const [
                                  PopupMenuItem(
                                      value: 'confirm', child: Text('说得对')),
                                  PopupMenuItem(
                                      value: 'disagree', child: Text('不太对')),
                                  PopupMenuItem(
                                      value: 'add', child: Text('补充')),
                                ],
                              ),
                          ],
                        ),
                      ),
                  ],
                if (profile.profileAffirmation case final source?
                    when state?.affirmationNeedsReview != true)
                  DiaryPreviewLink(
                    title: '你曾写下「${source.quote}」',
                    entryId: source.entryId,
                  ),
                ExpansionTile(
                  title: const Text('查看观察依据与原文'),
                  tilePadding: EdgeInsets.zero,
                  children: [
                    for (final observation in profile.profileObservations)
                      ExpansionTile(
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
