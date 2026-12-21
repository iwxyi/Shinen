import 'package:flutter/material.dart';

import '../../../data/services/app_auth_service.dart';
import 'account_sms_code_field.dart';

class ResetAccountPasswordDialog extends StatefulWidget {
  const ResetAccountPasswordDialog({super.key, required this.mobile});

  final String mobile;

  @override
  State<ResetAccountPasswordDialog> createState() =>
      _ResetAccountPasswordDialogState();
}

class _ResetAccountPasswordDialogState
    extends State<ResetAccountPasswordDialog> {
  final _code = TextEditingController();
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    _password.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving) return;
    final password = _password.text.trim();
    if (password.length < 6 || password != _confirmation.text.trim()) {
      setState(
          () => _error = password.length < 6 ? '密码至少需要 6 位' : '两次输入的密码不一致');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await const AppAuthService().resetPassword(
        mobile: widget.mobile,
        code: _code.text,
        newPassword: password,
      );
      if (mounted) Navigator.of(context).pop(true);
    } on Object catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        scrollable: true,
        title: const Text('忘记密码'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('向绑定手机号 ${widget.mobile} 发送验证码后重置密码。'),
            const SizedBox(height: 12),
            AccountSmsCodeField(
              controller: _code,
              sendCode: () => const AppAuthService().sendCode(widget.mobile),
              enabled: !_saving,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              enabled: !_saving,
              obscureText: true,
              decoration: const InputDecoration(labelText: '新密码'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _confirmation,
              enabled: !_saving,
              obscureText: true,
              decoration: const InputDecoration(labelText: '确认密码'),
            ),
            if (_error case final error?) ...[
              const SizedBox(height: 12),
              Text(error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: _saving ? null : _submit,
            child: Text(_saving ? '正在重置…' : '重置密码'),
          ),
        ],
      ),
    );
  }
}
