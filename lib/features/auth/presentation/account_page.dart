import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../../core/routing/app_routes.dart';
import '../../../data/models/app_auth_session.dart';
import '../../../data/models/app_user_profile.dart';
import '../../../data/repositories/app_auth_repository.dart';
import '../../../data/services/app_account_service.dart';
import '../../../data/services/official_ai_service.dart';

final _aiPointsFormat = NumberFormat.decimalPattern('zh_CN')
  ..maximumSignificantDigits = 2;

class AccountPage extends StatefulWidget {
  const AccountPage({super.key});

  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  final _service = const AppAccountService();
  final _authRepository = const AppAuthRepository();
  Future<AppAccountSnapshot>? _loadingFuture;
  Future<num>? _pointsFuture;
  Future<
      (
        List<OfficialAiModel>,
        ({
          OfficialAiModel? model,
          bool followsDefault,
          bool selectionUnavailable
        })
      )>? _modelsFuture;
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

  @override
  void initState() {
    super.initState();
    _refreshNow();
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
        !_loadingInitial && _snapshot.profile != null) return;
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
        _modelsFuture = _loadModels(refresh: true);
      }
    });
    _refreshNow();
    await _loadingFuture;
  }

  Future<
      (
        List<OfficialAiModel>,
        ({
          OfficialAiModel? model,
          bool followsDefault,
          bool selectionUnavailable
        })
      )> _loadModels({bool refresh = false}) async {
    final models = await _officialAi.loadModels(refresh: refresh);
    return (
      models,
      await _officialAi.resolveSelection(models, refresh: refresh)
    );
  }

  Future<void> _chooseModel(List<OfficialAiModel> models,
      OfficialAiModel? current, bool followsDefault) async {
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
                    title: const Text('使用的模型'),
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
                              padding: EdgeInsets.symmetric(
                                vertical: current == null
                                    ? 0
                                    : ((constraints.maxHeight - 44) / 2)
                                        .clamp(0.0, double.infinity),
                              ),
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
      await _officialAi.saveModel(selection.$1);
      if (!mounted) return;
      setState(() => _modelsFuture = _loadModels());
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
      _modelsFuture = _loadModels();
    }
    return Scaffold(
      appBar: AppBar(title: const Text('账号')),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            _AccountHeaderCard(
              session: session,
              profile: profile,
              onCopyUserId:
                  profile == null ? null : () => _copy(profile.id.toString()),
              onLogin: session == null ? _openLogin : null,
            ),
            const SizedBox(height: 16),
            _AccountInfoCard(
              session: session,
              profile: profile,
              memberStatus: memberStatus,
              savingProfile: _savingProfile,
              onEditNickname:
                  session == null || _savingProfile ? null : _editNickname,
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
                        subtitle: Text(
                            snapshot.connectionState != ConnectionState.done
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
                    FutureBuilder<
                        (
                          List<OfficialAiModel>,
                          ({
                            OfficialAiModel? model,
                            bool followsDefault,
                            bool selectionUnavailable
                          })
                        )>(
                      key: ValueKey(session.token),
                      future: _modelsFuture,
                      builder: (context, snapshot) {
                        final data = snapshot.data;
                        final selection = data?.$2;
                        final label = selection?.model?.label;
                        final status = selection?.selectionUnavailable == true
                            ? (label == null
                                ? '原模型已不可用，请重新选择'
                                : '原模型已不可用，使用默认模型 $label')
                            : label != null
                                ? (selection!.followsDefault
                                    ? '后台默认 · $label'
                                    : label)
                                : data?.$1.isEmpty == true
                                    ? '暂无可用的官方 AI 模型'
                                    : '暂无可用的默认模型，请选择';
                        final loading =
                            snapshot.connectionState != ConnectionState.done;
                        return ListTile(
                          leading: const Icon(Icons.smart_toy_outlined),
                          title: const Text('使用的模型'),
                          subtitle: Text(loading
                              ? '正在读取官方 AI 模型'
                              : snapshot.hasError
                                  ? '无法读取模型，点击重试'
                                  : status),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: loading || _savingModel
                              ? null
                              : snapshot.hasError
                                  ? () => setState(() => _modelsFuture =
                                      _loadModels(refresh: true))
                                  : data != null && data.$1.isNotEmpty
                                      ? () => _chooseModel(
                                          data.$1,
                                          data.$2.model,
                                          data.$2.followsDefault &&
                                              !data.$2.selectionUnavailable)
                                      : null,
                        );
                      },
                    ),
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
                    ? Text('${delta > 0 ? '+' : ''}${_aiPointsFormat.format(delta)} 点')
                    : null,
              );
            },
          ),
        ),
      ),
    );
  }
}

class _AccountHeaderCard extends StatelessWidget {
  const _AccountHeaderCard({
    required this.session,
    required this.profile,
    required this.onCopyUserId,
    required this.onLogin,
  });

  final AppAuthSession? session;
  final AppUserProfile? profile;
  final VoidCallback? onCopyUserId;
  final VoidCallback? onLogin;

  @override
  Widget build(BuildContext context) {
    final loggedIn = session?.isValid ?? false;
    final mobile = loggedIn ? _maskMobile(session!.mobile) : '未登录用户';
    final nickname = loggedIn ? (profile?.nickname.trim() ?? '') : '';
    return Card(
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Row(
          children: [
            const CircleAvatar(radius: 28, child: Icon(Icons.person_outline)),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    nickname.isEmpty ? mobile : nickname,
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (nickname.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      mobile,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ],
              ),
            ),
            if (onLogin != null)
              FilledButton(
                onPressed: onLogin,
                child: const Text('登录'),
              )
            else if (onCopyUserId != null)
              PopupMenuButton<String>(
                tooltip: '更多',
                onSelected: (_) => onCopyUserId?.call(),
                itemBuilder: (context) => const [
                  PopupMenuItem(
                    value: 'copy',
                    child: Text('复制用户ID'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  String _maskMobile(String mobile) {
    if (mobile.length < 7) return mobile;
    return '${mobile.substring(0, 3)}****${mobile.substring(mobile.length - 4)}';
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

class _AccountInfoCard extends StatelessWidget {
  const _AccountInfoCard({
    required this.session,
    required this.profile,
    required this.memberStatus,
    required this.savingProfile,
    required this.onEditNickname,
  });

  final AppAuthSession? session;
  final AppUserProfile? profile;
  final AppMemberStatus? memberStatus;
  final bool savingProfile;
  final VoidCallback? onEditNickname;

  @override
  Widget build(BuildContext context) {
    final member = memberStatus;
    final items = <Widget>[
      if (const {'DISABLE', 'DISABLED'}.contains(profile?.status.toUpperCase()))
        const _InfoRow(label: '账号状态', value: '已停用'),
      _InfoRow(
        label: '昵称',
        value: profile?.nickname.trim().isNotEmpty == true
            ? profile!.nickname.trim()
            : '未设置',
        action: savingProfile
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : IconButton(
                tooltip: '编辑昵称',
                onPressed: onEditNickname,
                icon: const Icon(Icons.edit_outlined),
              ),
      ),
      _InfoRow(label: '登录手机号', value: session?.mobile ?? '未登录'),
      _InfoRow(
        label: '会员',
        value: member == null
            ? (session == null ? '登录后查看' : '暂不可用')
            : member.active
                ? '会员有效'
                : member.expireAt?.isBefore(DateTime.now()) == true
                    ? '会员已到期'
                    : '未开通会员',
      ),
      if (member?.active == true && member?.expireAt != null)
        _InfoRow(label: '到期时间', value: _formatDate(member!.expireAt)!),
    ];
    return Card(
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '账号信息',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 12),
            for (final item in items) ...[
              item,
              const Divider(height: 20),
            ],
          ],
        ),
      ),
    );
  }

  String? _formatDate(DateTime? value) {
    if (value == null) return null;
    return '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value, this.action});

  final String label;
  final String value;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 88,
          child: Text(label, style: Theme.of(context).textTheme.bodySmall),
        ),
        Expanded(
          child: Text(
            value,
            style: const TextStyle(fontWeight: FontWeight.w500),
          ),
        ),
        if (action != null) ...[
          const SizedBox(width: 8),
          SizedBox(width: 40, height: 40, child: Center(child: action)),
        ],
      ],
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
