import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../repositories/webdav_config_repository.dart';
import 'webdav_sync_service.dart';

class WebDavAutoSync {
  static const _key = 'webdav.autoSync';
  static final enabled = ValueNotifier(false);
  static final status = ValueNotifier('');
  static Timer? _timer;
  static bool _running = false;

  static Future<void> initialize() async {
    enabled.value =
        (await SharedPreferences.getInstance()).getBool(_key) ?? false;
    schedule();
  }

  static Future<void> setEnabled(bool value) async {
    await (await SharedPreferences.getInstance()).setBool(_key, value);
    enabled.value = value;
    if (value) {
      schedule();
    } else {
      cancel();
      status.value = '';
    }
  }

  static void cancel() => _timer?.cancel();

  static void schedule() {
    if (!enabled.value || _running) return;
    cancel();
    _timer = Timer(const Duration(seconds: 3), _run);
  }

  static Future<void> _run() async {
    if (_running || !enabled.value) return;
    _running = true;
    try {
      if (!(await const WebDavConfigRepository().loadConfig()).isConfigured)
        return;
      status.value = '正在自动同步';
      final conflicts = await const WebDavSyncService().synchronize();
      status.value =
          conflicts.isEmpty ? '自动同步完成' : '有 ${conflicts.length} 篇待解决，点击立即同步';
    } on Exception catch (error) {
      status.value = '自动同步暂停：$error';
    } finally {
      _running = false;
    }
  }
}
