import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../data/repositories/developer_settings_repository.dart';
import '../../../data/services/shinen_mcp_bridge.dart';

class ShinenMcpPage extends StatefulWidget {
  const ShinenMcpPage({super.key});

  @override
  State<ShinenMcpPage> createState() => _ShinenMcpPageState();
}

class _ShinenMcpPageState extends State<ShinenMcpPage> {
  final _bridge = ShinenMcpBridge.instance;
  late final _port =
      TextEditingController(text: (_bridge.port ?? 8765).toString());
  final _token = TextEditingController();
  final _enabled = const DeveloperSettingsRepository().isDeveloperModeEnabled();
  late bool _writable = _bridge.writable;
  bool _changingAccess = false;

  @override
  void dispose() {
    _port.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    try {
      await _bridge.connect(
        port: int.tryParse(_port.text.trim()) ?? 0,
        token: _token.text,
        writable: _writable,
        navigator: Navigator.of(context, rootNavigator: true),
      );
      if (mounted) _token.clear();
    } on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error.toString())));
    }
  }

  Future<void> _changeAccess(bool value) async {
    if (!_bridge.connected) {
      setState(() => _writable = value);
      return;
    }
    setState(() => _changingAccess = true);
    try {
      await _bridge.setWritable(value);
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.toString())));
      }
    } finally {
      if (mounted) {
        setState(() {
          _writable = _bridge.writable;
          _changingAccess = false;
        });
      }
    }
  }

  Future<void> _copyAddress() async {
    final port = _bridge.port ?? int.tryParse(_port.text.trim());
    if (port == null || port < 1 || port > 65535) return;
    await Clipboard.setData(ClipboardData(text: 'http://127.0.0.1:$port/mcp'));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('MCP'),
        actions: [
          FutureBuilder<bool>(
            future: _enabled,
            builder: (context, enabled) {
              if (enabled.data != true) return const SizedBox.shrink();
              return ValueListenableBuilder<String>(
                valueListenable: _bridge,
                builder: (context, status, _) => Padding(
                  padding: const EdgeInsetsDirectional.only(end: 16),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                          maxWidth: MediaQuery.sizeOf(context).width * .58),
                      child: Tooltip(
                        message: status,
                        child: Text(
                          status,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              Theme.of(context).textTheme.bodySmall?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
      body: FutureBuilder<bool>(
        future: _enabled,
        builder: (context, enabled) {
          if (enabled.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (enabled.data != true) {
            return const Center(child: Text('请先开启开发者模式'));
          }
          return ValueListenableBuilder<String>(
            valueListenable: _bridge,
            builder: (context, _, __) => ListView(
              padding: const EdgeInsets.all(20),
              children: [
                if (_bridge.connected)
                  Text('127.0.0.1:${_bridge.port}')
                else ...[
                  const Text('输入本机桥接的配对令牌，之后会自动连接。'),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _port,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: const InputDecoration(labelText: '监听端口'),
                  ),
                  TextField(
                    controller: _token,
                    obscureText: true,
                    enableSuggestions: false,
                    autocorrect: false,
                    decoration: const InputDecoration(labelText: '配对令牌'),
                  ),
                ],
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('允许修改数据'),
                  subtitle: const Text('允许修改或删除指定记录，以及请求重新生成。'),
                  value: _bridge.connected ? _bridge.writable : _writable,
                  onChanged: _changingAccess ||
                          (_bridge.connected && !_bridge.canChangeAccess)
                      ? null
                      : _changeAccess,
                ),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (_bridge.connected)
                      OutlinedButton(
                        onPressed: _bridge.disconnect,
                        child: const Text('断开并忘记配对'),
                      )
                    else
                      FilledButton(
                          onPressed: _connect, child: const Text('连接')),
                    if (_bridge.canReconnectNow)
                      TextButton(
                          onPressed: _bridge.reconnectNow,
                          child: const Text('立即重连')),
                    if (!_bridge.connected && _bridge.hasSavedPairing)
                      TextButton(
                          onPressed: _bridge.disconnect,
                          child: const Text('忘记配对')),
                    IconButton.outlined(
                      tooltip: '复制 MCP 地址',
                      onPressed: _copyAddress,
                      icon: const Icon(Icons.copy_outlined),
                    ),
                  ],
                ),
                if (_bridge.canChangeAccess) _McpCallHistory(bridge: _bridge),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _McpCallHistory extends StatefulWidget {
  const _McpCallHistory({required this.bridge});

  final ShinenMcpBridge bridge;

  @override
  State<_McpCallHistory> createState() => _McpCallHistoryState();
}

class _McpCallHistoryState extends State<_McpCallHistory> {
  late Future<Map<String, dynamic>> _history = widget.bridge.historyPage(1);
  var _requestedPage = 1;

  void _load(int page) {
    final history = widget.bridge.historyPage(page);
    setState(() {
      _requestedPage = page;
      _history = history;
    });
  }

  String _date(Map<String, dynamic> row) {
    final at = DateTime.tryParse(row['startedAt'] as String? ?? '')?.toLocal();
    if (at == null) return '';
    final local = MaterialLocalizations.of(context);
    return '${local.formatCompactDate(at)} ${local.formatTimeOfDay(TimeOfDay.fromDateTime(at))}';
  }

  void _showCall(Map<String, dynamic> row) {
    final arguments = row['arguments'] ?? const {};
    final fields = (row['resultKeys'] as List?)?.join('、') ?? '';
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(row['tool'] as String),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                    '${_date(row)} · ${row['durationMs']} 毫秒 · ${row['status'] == 'ok' ? '成功' : '失败'}'),
                const SizedBox(height: 12),
                const Text('参数摘要'),
                SelectableText(
                    const JsonEncoder.withIndent('  ').convert(arguments)),
                if (fields.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  const Text('返回字段'),
                  SelectableText(fields),
                ],
                if (row['itemCount'] case final int count) Text('返回 $count 项'),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('关闭')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Map<String, dynamic>>(
      future: _history,
      builder: (context, snapshot) {
        final loading = snapshot.connectionState != ConnectionState.done;
        final history = snapshot.data;
        final page = history?['page'] as int? ?? _requestedPage;
        final rows =
            (history?['items'] as List?)?.whereType<Map<String, dynamic>>() ??
                const [];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Divider(height: 24),
            Row(children: [
              Expanded(
                  child: Text('调用记录',
                      style: Theme.of(context).textTheme.titleMedium)),
              IconButton(
                tooltip: '刷新调用记录',
                onPressed: loading ? null : () => _load(page),
                icon: const Icon(Icons.refresh),
              ),
            ]),
            if (loading) const LinearProgressIndicator(),
            if (snapshot.hasError) const Text('调用记录读取失败，请刷新重试'),
            if (!loading && !snapshot.hasError && rows.isEmpty)
              const Text('暂无调用记录'),
            for (final row in rows)
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(row['tool'] as String),
                subtitle: Text('${_date(row)} · ${row['durationMs']} 毫秒'),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(row['status'] == 'ok' ? '成功' : '失败'),
                  const Icon(Icons.chevron_right),
                ]),
                onTap: () => _showCall(row),
              ),
            if (history != null && (page > 1 || history['hasNext'] == true))
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    tooltip: '上一页',
                    onPressed:
                        !loading && page > 1 ? () => _load(page - 1) : null,
                    icon: const Icon(Icons.chevron_left),
                  ),
                  Text('第 $page 页 · 共 ${history['total']} 条'),
                  IconButton(
                    tooltip: '下一页',
                    onPressed: !loading && history['hasNext'] == true
                        ? () => _load(page + 1)
                        : null,
                    icon: const Icon(Icons.chevron_right),
                  ),
                ],
              ),
          ],
        );
      },
    );
  }
}
