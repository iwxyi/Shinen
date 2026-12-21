import 'package:flutter/material.dart';

import '../../../data/services/app_auth_service.dart';
import 'account_sms_code_field.dart';

class CloseAccountDialog extends StatefulWidget {
  const CloseAccountDialog({
    super.key,
    required this.mobile,
    required this.onConfirm,
  });

  final String mobile;
  final Future<void> Function(String code) onConfirm;

  @override
  State<CloseAccountDialog> createState() => _CloseAccountDialogState();
}

class _CloseAccountDialogState extends State<CloseAccountDialog> {
  final _code = TextEditingController();
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.onConfirm(_code.text);
      if (mounted) Navigator.of(context).pop(true);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _submitting = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_submitting,
      child: AlertDialog(
        scrollable: true,
        title: const Text('注销账号'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('注销后将无法继续使用当前账号，应用会退出登录。'),
            const SizedBox(height: 8),
            Text('请使用绑定手机号 ${widget.mobile} 接收短信验证码。'),
            const SizedBox(height: 12),
            AccountSmsCodeField(
              controller: _code,
              sendCode: () => const AppAuthService().sendCode(widget.mobile),
              enabled: !_submitting,
            ),
            if (_error case final error?) ...[
              const SizedBox(height: 12),
              Text(error, style: TextStyle(color: colors.error)),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: _submitting ? null : () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _code,
            builder: (context, code, _) => FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: colors.error,
                foregroundColor: colors.onError,
              ),
              onPressed: _submitting || code.text.length != 6 ? null : _submit,
              child: Text(_submitting ? '正在注销…' : '确认注销'),
            ),
          ),
        ],
      ),
    );
  }
}
