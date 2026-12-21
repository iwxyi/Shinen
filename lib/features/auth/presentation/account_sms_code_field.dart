import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../data/services/app_auth_service.dart';

class AccountSmsCodeField extends StatefulWidget {
  const AccountSmsCodeField({
    super.key,
    required this.controller,
    required this.sendCode,
    this.enabled = true,
  });

  final TextEditingController controller;
  final Future<SendCodeResult> Function() sendCode;
  final bool enabled;

  @override
  State<AccountSmsCodeField> createState() => _AccountSmsCodeFieldState();
}

class _AccountSmsCodeFieldState extends State<AccountSmsCodeField> {
  Timer? _timer;
  int _seconds = 0;
  bool _sending = false;
  String? _message;
  bool _hasError = false;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _send() async {
    if (_sending || _seconds > 0) return;
    setState(() {
      _sending = true;
      _message = null;
      _hasError = false;
    });
    try {
      final result = await widget.sendCode();
      if (!mounted) return;
      setState(() {
        _message = result.sent ? '验证码已发送' : '验证码发送已受理';
        _seconds = result.expireSeconds > 0 ? result.expireSeconds : 60;
      });
      _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
        setState(() => _seconds--);
        if (_seconds == 0) timer.cancel();
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _message = error.toString();
        _hasError = true;
      });
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: widget.controller,
      enabled: widget.enabled,
      keyboardType: TextInputType.number,
      autofillHints: const [AutofillHints.oneTimeCode],
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      decoration: InputDecoration(
        labelText: '短信验证码',
        helperText: _hasError ? null : _message,
        errorText: _hasError ? _message : null,
        errorMaxLines: 3,
        suffixIcon: TextButton(
          onPressed: !widget.enabled || _sending || _seconds > 0 ? null : _send,
          child: Text(
              _sending ? '发送中' : (_seconds > 0 ? '${_seconds}s 后重发' : '获取验证码')),
        ),
      ),
    );
  }
}
