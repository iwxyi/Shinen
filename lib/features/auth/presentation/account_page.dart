import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../../core/routing/app_routes.dart';
import '../../../data/models/app_auth_session.dart';
import '../../../data/models/app_user_profile.dart';
import '../../../data/repositories/app_auth_repository.dart';
import '../../../data/services/app_account_service.dart';
import '../../../data/services/official_ai_service.dart';
import 'close_account_dialog.dart';
import 'membership_status_row.dart';
import 'official_shop.dart';
import 'reset_account_password_dialog.dart';

final _aiPointsFormat = NumberFormat.decimalPattern('zh_CN')
  ..maximumSignificantDigits = 2;

class AccountPage extends StatefulWidget {
  const AccountPage({super.key});

  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> with WidgetsBindingObserver {
  final _service = const AppAccountService();
  final _authRepository = const AppAuthRepository();
  Future<AppAccountSnapshot>? _loadingFuture;
  Future<num>? _pointsFuture;
  Future<Map<String, OfficialAiSelection>>? _selectionsFuture;
  String? _loadingCatalog;
  final _officialAi = const OfficialAiService();
  bool _savingModel = false;
  String? _pointsToken;
  AppAccountSnapshot _snapshot = const AppAccountSnapshot(
    session: null,
    profile: null,
    memberStatus: null,
  );
  bool _loadingInitial = true;
  bool _loggingOut = false;
  bool _settingPassword = false;
  bool _savingProfile = false;
  bool _openingShop = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshNow();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _snapshot.session != null &&
        ModalRoute.of(context)?.isCurrent == true) {
      _refresh();
    }
  }

  Future<void> _openMembershipShop() async {
    if (_openingShop) return;
    setState(() => _openingShop = true);
    try {
      await OfficialShop.open(
        ScaffoldMessenger.of(context),
        canOpen: () => mounted && ModalRoute.of(context)?.isCurrent == true,
      );
    } finally {
      if (mounted) setState(() => _openingShop = false);
    }
  }

  void _refreshNow() {
    final future = _service.loadSnapshot();
    _loadingFuture = future;
    _loadLocalSession(future);
    if (_snapshot.session == null) {
      setState(() => _loadingInitial = true);
    }
    future.then((snapshot) {
      if (!mounted || _loadingFuture != future) return;
      setState(() {
        _snapshot = snapshot;
        _loadingInitial = false;
      });
    }).catchError((Object error) {
      if (!mounted || _loadingFuture != future) return;
      setState(() {
        _loadingInitial = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('加载账号信息失败：$error')),
      );
    });
  }

  Future<void> _loadLocalSession(Future<AppAccountSnapshot> request) async {
    final session = await _authRepository.loadSession();
    if (!mounted || session == null || !session.isValid) return;
    final cached = await _service.cachedProfile(session);
    if (!mounted ||
        _loadingFuture != request ||
        !_loadingInitial && _snapshot.profile != null) {
      return;
    }
    setState(() {
      _snapshot = AppAccountSnapshot(
        session: session,
        profile: cached,
        memberStatus: _snapshot.memberStatus,
        remoteError: _snapshot.remoteError,
      );
      _loadingInitial = false;
    });
  }

  Future<void> _refresh() async {
    setState(() {
      _pointsToken = null;
      if (_snapshot.session != null) {
        _pointsToken = _snapshot.session!.token;
        _pointsFuture = _service.loadAiPoints(_snapshot.session!);
        _selectionsFuture = _officialAi.loadAccountSelections(refresh: true);
      }
    });
    _refreshNow();
    await _loadingFuture;
  }

  Future<void> _openModelPicker(String type) async {
    if (_loadingCatalog != null || _savingModel) return;
    setState(() => _loadingCatalog = type);
    try {
      final selection = (await _selectionsFuture)?[type];
      final models = await _officialAi.loadModels(type: type, refresh: true);
      if (!mounted) return;
      await _chooseModel(
          models, selection?.model, selection?.followsDefault ?? true,
          type: type);
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('读取模型失败：$error')));
      }
    } finally {
      if (mounted) setState(() => _loadingCatalog = null);
    }
  }

  Widget _modelTile(String type, String title) {
    return FutureBuilder<Map<String, OfficialAiSelection>>(
      future: _selectionsFuture,
      builder: (context, snapshot) {
        final selection = snapshot.data?[type];
        final label = selection?.model?.label;
        final loading = snapshot.connectionState != ConnectionState.done;
        final catalogLoading = _loadingCatalog == type;
        return ListTile(
          leading: Icon(type == 'embedding'
              ? Icons.hub_outlined
              : Icons.smart_toy_outlined),
          title: Text(title),
          subtitle: Text(loading
              ? '正在读取模型偏好'
              : snapshot.hasError
                  ? '无法读取模型偏好，点击重试'
                  : label == null
                      ? '未设置默认模型，点击选择'
                      : selection!.followsDefault
                          ? '后台默认 · $label'
                          : label),
          trailing: catalogLoading
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.chevron_right),
          onTap: loading || _savingModel || _loadingCatalog != null
              ? null
              : snapshot.hasError
                  ? () => setState(() {
                        _selectionsFuture =
                            _officialAi.loadAccountSelections(refresh: true);
                      })
                  : () => _openModelPicker(type),
        );
      },
    );
  }

  Future<void> _chooseModel(List<OfficialAiModel> models,
      OfficialAiModel? current, bool followsDefault,
      {String type = 'chat'}) async {
    var query = '';
    final collapsed = <String>{};
    var positioned = false;
    final selection = await showDialog<(OfficialAiModel?,)>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          final theme = Theme.of(context);
          final groups = <String, List<OfficialAiModel>>{};
          for (final model in models) {
            if ('${model.label} ${model.group}'.toLowerCase().contains(query)) {
              (groups[model.group] ??= []).add(model);
            }
          }
          final names = groups.keys.toList()..sort();
          final rows = <Object>[
            for (final name in names) ...[
              name,
              if (query.isNotEmpty || !collapsed.contains(name))
                ...groups[name]!,
            ],
          ];
          return Dialog(
            child: SizedBox(
              width: 520,
              height: 560,
              child: Column(
                children: [
                  ListTile(
                    title: Text(type == 'embedding' ? '向量模型' : '文字模型'),
                    trailing: IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ),
                  ListTile(
                    dense: true,
                    title: const Text('跟随后台默认'),
                    trailing: followsDefault
                        ? const Icon(Icons.check, size: 18)
                        : null,
                    onTap: () => Navigator.pop(context, (null,)),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: TextField(
                      decoration: const InputDecoration(
                        hintText: '搜索模型或厂商',
                        prefixIcon: Icon(Icons.search),
                        isDense: true,
                      ),
                      onChanged: (value) =>
                          update(() => query = value.trim().toLowerCase()),
                    ),
                  ),
                  Expanded(
                    child: rows.isEmpty
                        ? const Center(child: Text('没有匹配的模型'))
                        : LayoutBuilder(
                            builder: (context, constraints) => ListView(
                              padding: EdgeInsets.zero,
                              children: rows.map((row) {
                                if (row is String) {
                                  final expanded = query.isNotEmpty ||
                                      !collapsed.contains(row);
                                  return Material(
                                    color: theme.colorScheme.surfaceContainer,
                                    child: ListTile(
                                      dense: true,
                                      leading: Icon(expanded
                                          ? Icons.expand_more
                                          : Icons.chevron_right),
                                      title: Text(row,
                                          style: theme.textTheme.titleSmall),
                                      onTap: query.isNotEmpty
                                          ? null
                                          : () => update(() {
                                                if (!collapsed.remove(row)) {
                                                  collapsed.add(row);
                                                }
                                              }),
                                    ),
                                  );
                                }
                                final option = row as OfficialAiModel;
                                final selected = option.key == current?.key;
                                return Builder(builder: (rowContext) {
                                  if (selected && !positioned) {
                                    positioned = true;
                                    WidgetsBinding.instance
                                        .addPostFrameCallback((_) {
                                      if (rowContext.mounted) {
                                        Scrollable.ensureVisible(rowContext,
                                            alignment: 0.5);
                                      }
                                    });
                                  }
                                  return ListTile(
                                    contentPadding:
                                        const EdgeInsetsDirectional.only(
                                            start: 52, end: 16),
                                    dense: true,
                                    visualDensity: VisualDensity.compact,
                                    selected: selected,
                                    title: Text(option.label),
                                    trailing: selected
                                        ? const Icon(Icons.check, size: 18)
                                        : null,
                                    onTap: () =>
                                        Navigator.pop(context, (option,)),
                                  );
                                });
                              }).toList(),
                            ),
                          ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (selection == null || !mounted) return;
    setState(() => _savingModel = true);
    try {
      await _officialAi.saveModel(selection.$1, type: type);
      if (!mounted) return;
      setState(() =>
          _selectionsFuture = _officialAi.loadAccountSelections(refresh: true));
    } on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('保存模型失败：$error')),
      );
    } finally {
      if (mounted) setState(() => _savingModel = false);
    }
  }

  Future<void> _logout() async {
    if (_loggingOut) return;
    setState(() => _loggingOut = true);
    try {
      await _authRepository.clearSession();
      if (!mounted) return;
      _refreshNow();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已退出登录')),
      );
    } finally {
      if (mounted) setState(() => _loggingOut = false);
    }
  }

  Future<void> _openLogin() async {
    final changed = await Navigator.of(context).pushNamed(AppRoutes.login);
    if (changed == true) _refreshNow();
  }

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制')),
    );
  }

  Future<void> _resetPassword() async {
    final profile = _snapshot.profile;
    if (profile == null || !profile.hasPassword) return;
    final changed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => ResetAccountPasswordDialog(mobile: profile.mobile),
    );
    if (!mounted || changed != true) return;
    _refreshNow();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('密码已重置')),
    );
  }

  Future<void> _closeAccount() async {
    final session = _snapshot.session;
    final mobile = _snapshot.profile?.mobile ?? session?.mobile ?? '';
    if (session == null || mobile.isEmpty) return;
    final closed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => CloseAccountDialog(
        mobile: mobile,
        onConfirm: (code) =>
            _service.closeAccount(account: session, code: code),
      ),
    );
    if (!mounted || closed != true) return;
    setState(() {
      _snapshot = const AppAccountSnapshot(
        session: null,
        profile: null,
        memberStatus: null,
      );
      _pointsToken = null;
    });
    _refreshNow();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('账号已注销')),
    );
  }

  Future<void> _setPassword() async {
    if (_settingPassword || _snapshot.session == null) return;
    final password = await _showSetPasswordDialog();
    if (password == null) return;
    setState(() => _settingPassword = true);
    try {
      await _service.setPassword(password);
      if (!mounted) return;
      _refreshNow();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('密码已设置')),
      );
    } on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('设置密码失败：$error')),
      );
    } finally {
      if (mounted) setState(() => _settingPassword = false);
    }
  }

  Future<void> _editNickname() async {
    if (_savingProfile || _snapshot.session == null) return;
    final nickname = await _showNicknameDialog(_snapshot.profile?.nickname);
    if (nickname == null) return;
    setState(() => _savingProfile = true);
    try {
      final profile = await _service.updateProfile(nickname: nickname);
      if (!mounted) return;
      setState(() {
        if (profile != null) {
          _snapshot = AppAccountSnapshot(
            session: _snapshot.session,
            profile: profile,
            memberStatus: _snapshot.memberStatus,
            remoteError: _snapshot.remoteError,
          );
        }
      });
      _refreshNow();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('昵称已保存')),
      );
    } on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('保存昵称失败：$error')),
      );
    } finally {
      if (mounted) setState(() => _savingProfile = false);
    }
  }

  Future<String?> _showNicknameDialog(String? current) async {
    return showDialog<String>(
      context: context,
      builder: (context) => _NicknameDialog(current: current),
    );
  }

  Future<String?> _showSetPasswordDialog() async {
    return showDialog<String>(
      context: context,
      builder: (context) => const _SetPasswordDialog(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = _snapshot.session;
    final profile = _snapshot.profile;
    final memberStatus = _snapshot.memberStatus;
    if (session != null && _pointsToken != session.token) {
      _pointsToken = session.token;
      _pointsFuture = _service.loadAiPoints(session);
      _selectionsFuture = _officialAi.loadAccountSelections(refresh: true);
    }
    return Scaffold(
      appBar: AppBar(title: const Text('账号')),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            _AccountCard(
              session: session,
              profile: profile,
              memberStatus: memberStatus,
              savingProfile: _savingProfile,
              openingShop: _openingShop,
              onCopyUserId: session == null
                  ? null
                  : () => _copy(session.userId.toString()),
              onResetPassword:
                  profile?.hasPassword == true ? _resetPassword : null,
              onCloseAccount: (profile?.mobile ?? session?.mobile ?? '').isEmpty
                  ? null
                  : _closeAccount,
              onLogin: session == null ? _openLogin : null,
              onEditNickname: _editNickname,
              onOpenMembership: _openMembershipShop,
            ),
            if (session != null) ...[
              const SizedBox(height: 16),
              Card(
                child: Column(
                  children: [
                    FutureBuilder<num>(
                      future: _pointsFuture,
                      builder: (context, snapshot) => ListTile(
                        leading: const Icon(Icons.auto_awesome_outlined),
                        title: const Text('AI 点数'),
                        subtitle: Text(snapshot.connectionState !=
                                ConnectionState.done
                            ? '正在读取余额'
                            : snapshot.hasError
                                ? '暂时无法读取余额'
                                : '可用余额 ${_aiPointsFormat.format(snapshot.data!)} 点'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => Navigator.of(context).push<void>(
                          MaterialPageRoute<void>(
                            builder: (_) => _AiPointsHistory(session: session),
                          ),
                        ),
                      ),
                    ),
                    const Divider(height: 1),
                    _modelTile('chat', '文字模型'),
                    const Divider(height: 1),
                    _modelTile('embedding', '向量模型'),
                  ],
                ),
              ),
            ],
            if (_snapshot.remoteError.isNotEmpty) ...[
              const SizedBox(height: 16),
              const _RemoteErrorCard(),
            ],
            const SizedBox(height: 16),
            _AccountActionCard(
              loggedIn: session != null,
              settingPassword: _settingPassword,
              onSetPassword: _setPassword,
            ),
            if (_loadingInitial) ...[
              const SizedBox(height: 20),
              const Center(child: CircularProgressIndicator()),
            ],
            if (session != null) ...[
              const SizedBox(height: 24),
              Center(
                child: TextButton(
                  onPressed: _loggingOut ? null : _logout,
                  child: Text(_loggingOut ? '正在退出…' : '退出登录'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _AiPointsHistory extends StatefulWidget {
  const _AiPointsHistory({required this.session});

  final AppAuthSession session;

  @override
  State<_AiPointsHistory> createState() => _AiPointsHistoryState();
}

class _AiPointsHistoryState extends State<_AiPointsHistory> {
  final _items = <Map<String, dynamic>>[];
  int _page = 0;
  bool _hasMore = true;
  bool _loading = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _loadNext();
  }

  Future<void> _loadNext() async {
    if (_loading || !_hasMore) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final result = await const AppAccountService()
          .loadAiTransactions(widget.session, _page);
      if (!mounted) return;
      setState(() {
        _items.addAll(result.items);
        _hasMore = result.hasMore;
        _page++;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _failed = true;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final localizations = MaterialLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('AI 点数明细')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView.builder(
            padding: const EdgeInsets.all(20),
            itemCount: _items.length + 1,
            itemBuilder: (context, index) {
              if (index == _items.length) {
                if (_loading) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (_hasMore) {
                  return Center(
                    child: TextButton(
                      onPressed: _loadNext,
                      child: Text(_failed ? '加载失败，重试' : '加载更多'),
                    ),
                  );
                }
                return _items.isEmpty
                    ? const Center(child: Text('暂无点数变动'))
                    : const SizedBox.shrink();
              }
              final item = _items[index];
              final feature = item['featureName']?.toString().trim() ?? '';
              final delta = item['deltaPoints'];
              final date =
                  DateTime.tryParse(item['createdAt']?.toString() ?? '')
                      ?.toLocal();
              return ListTile(
                title: Text(feature.isNotEmpty
                    ? feature
                    : item['type'] == 'GRANT'
                        ? '点数入账'
                        : 'AI 使用'),
                subtitle: date == null
                    ? null
                    : Text(localizations.formatMediumDate(date)),
                trailing: delta is num && delta.isFinite
                    ? Text(
                        '${delta > 0 ? '+' : ''}${_aiPointsFormat.format(delta)} 点')
                    : null,
              );
            },
          ),
        ),
      ),
    );
  }
}

class _AccountCard extends StatelessWidget {
  const _AccountCard({
    required this.session,
    required this.profile,
    required this.memberStatus,
    required this.savingProfile,
    required this.openingShop,
    required this.onCopyUserId,
    required this.onResetPassword,
    required this.onCloseAccount,
    required this.onLogin,
    required this.onEditNickname,
    required this.onOpenMembership,
  });

  final AppAuthSession? session;
  final AppUserProfile? profile;
  final AppMemberStatus? memberStatus;
  final bool savingProfile;
  final bool openingShop;
  final VoidCallback? onCopyUserId;
  final VoidCallback? onResetPassword;
  final VoidCallback? onCloseAccount;
  final VoidCallback? onLogin;
  final VoidCallback onEditNickname;
  final VoidCallback onOpenMembership;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final current = session;
    final nickname = profile?.nickname.trim() ?? '';
    final mobile = current?.mobile ?? '';
    final disabled =
        const {'DISABLE', 'DISABLED'}.contains(profile?.status.toUpperCase());
    return Card(
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 18, 8, 18),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 24,
                  backgroundColor: colors.primaryContainer,
                  foregroundColor: colors.onPrimaryContainer,
                  child: const Icon(Icons.person_outline),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        current == null
                            ? '未登录用户'
                            : (nickname.isEmpty ? '设置昵称' : nickname),
                        style: theme.textTheme.titleLarge,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (mobile.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          mobile,
                          style: theme.textTheme.bodyMedium
                              ?.copyWith(color: colors.onSurfaceVariant),
                        ),
                      ],
                      if (disabled)
                        Text('账号已停用', style: TextStyle(color: colors.error)),
                    ],
                  ),
                ),
                if (onLogin != null)
                  FilledButton.tonal(
                    onPressed: onLogin,
                    child: const Text('登录'),
                  )
                else if (savingProfile)
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                else if (current != null)
                  IconButton(
                    tooltip: '编辑昵称',
                    onPressed: onEditNickname,
                    icon: const Icon(Icons.edit_outlined),
                  ),
                if (onCopyUserId != null)
                  PopupMenuButton<VoidCallback>(
                    tooltip: '更多',
                    onSelected: (action) => action(),
                    itemBuilder: (context) => [
                      PopupMenuItem(
                        value: onCopyUserId,
                        child: const Text('复制用户ID'),
                      ),
                      PopupMenuItem(
                        value: onResetPassword,
                        enabled: onResetPassword != null,
                        child: const Text('忘记密码'),
                      ),
                      PopupMenuItem(
                        value: onCloseAccount,
                        enabled: onCloseAccount != null,
                        child: Text('注销账号',
                            style: onCloseAccount == null
                                ? null
                                : TextStyle(color: colors.error)),
                      ),
                    ],
                  ),
              ],
            ),
          ),
          if (current != null) ...[
            const Divider(height: 1, indent: 16, endIndent: 16),
            MembershipStatusRow(
              status: memberStatus,
              openingShop: openingShop,
              onTap: onOpenMembership,
            ),
          ],
        ],
      ),
    );
  }
}

class _NicknameDialog extends StatefulWidget {
  const _NicknameDialog({required this.current});

  final String? current;

  @override
  State<_NicknameDialog> createState() => _NicknameDialogState();
}

class _NicknameDialogState extends State<_NicknameDialog> {
  late final _controller =
      TextEditingController(text: widget.current?.trim() ?? '');

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.of(context).pop(_controller.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('编辑昵称'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: 24,
        textInputAction: TextInputAction.done,
        decoration: const InputDecoration(
          labelText: '昵称',
          border: OutlineInputBorder(),
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _SetPasswordDialog extends StatefulWidget {
  const _SetPasswordDialog();

  @override
  State<_SetPasswordDialog> createState() => _SetPasswordDialogState();
}

class _SetPasswordDialogState extends State<_SetPasswordDialog> {
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();
  String _error = '';

  @override
  void dispose() {
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  void _submit() {
    final password = _passwordController.text.trim();
    final confirm = _confirmController.text.trim();
    if (password.length < 6) {
      setState(() => _error = '密码至少需要 6 位');
      return;
    }
    if (password != confirm) {
      setState(() => _error = '两次输入的密码不一致');
      return;
    }
    Navigator.of(context).pop(password);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('设置密码'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _passwordController,
            obscureText: true,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: '新密码',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _confirmController,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: '确认密码',
              border: OutlineInputBorder(),
            ),
            onSubmitted: (_) => _submit(),
          ),
          if (_error.isNotEmpty) ...[
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                _error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _RemoteErrorCard extends StatelessWidget {
  const _RemoteErrorCard();

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 0,
      child: ListTile(
        leading: const Icon(Icons.cloud_off_outlined),
        title: const Text('远端信息未更新'),
        subtitle: const Text('暂时无法获取完整的账号信息，请稍后下拉刷新。'),
      ),
    );
  }
}

class _AccountActionCard extends StatelessWidget {
  const _AccountActionCard({
    required this.loggedIn,
    required this.settingPassword,
    required this.onSetPassword,
  });

  final bool loggedIn;
  final bool settingPassword;
  final VoidCallback onSetPassword;

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 0,
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.lock_reset_outlined),
            title: const Text('设置密码'),
            subtitle: Text(loggedIn ? '用于密码登录' : '请先登录'),
            trailing: settingPassword
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.chevron_right),
            enabled: loggedIn && !settingPassword,
            onTap: loggedIn && !settingPassword ? onSetPassword : null,
          ),
        ],
      ),
    );
  }
}
