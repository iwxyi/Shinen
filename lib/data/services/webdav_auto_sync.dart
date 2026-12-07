import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:trace_stone/data/repositories/sync_preferences.dart';

import '../repositories/webdav_config_repository.dart';
import 'webdav_sync_service.dart';

class WebDavAutoSync {
  static const _key = 'webdav.autoSync';
  static final enabled = ValueNotifier(false);
  static final status = WebDavSyncService.synchronizationStatus;
  static Timer? _timer;
  static bool _running = false;
  static bool _pending = false;
  static bool _waitingForBackup = false;
  static DateTime? _lastAttempt;
  static int _failures = 0;
  static Timer? _maximumDelay;
  static const _minimumInterval = Duration(minutes: 1);

  static Future<void> initialize() async {
    enabled.value =
        (await SharedPreferences.getInstance()).getBool(_key) ?? false;
    await SharedPreferences.initializeJournal();
    schedule();
  }

  static Future<void> setEnabled(bool value) async {
    await (await SharedPreferences.getInstance()).setBool(_key, value);
    enabled.value = value;
    if (value) {
      _timer?.cancel();
      await _run();
    } else {
      cancel();
      status.value = '';
    }
  }

  static void cancel() {
    _timer?.cancel();
    _maximumDelay?.cancel();
    _maximumDelay = null;
    _pending = false;
  }

  static void pauseForBackup() {
    _waitingForBackup = true;
    _timer?.cancel();
    _maximumDelay?.cancel();
    _maximumDelay = null;
    if (enabled.value) status.value = '等待手动备份完成';
  }

  static void resumeAfterBackup() {
    _waitingForBackup = false;
    if (!enabled.value) return;
    _pending = true;
    status.value = '等待同步';
    if (!_running) {
      _pending = false;
      unawaited(_run());
    }
  }

  static void schedule() {
    if (!enabled.value) return;
    if (_waitingForBackup || WebDavSyncService.isBackingUp) {
      _pending = true;
      status.value = '等待手动备份完成';
      return;
    }
    if (_running) {
      _pending = true;
      return;
    }
    _timer?.cancel();
    const debounce = Duration(seconds: 30);
    _maximumDelay ??= Timer(const Duration(minutes: 2), () {
      _maximumDelay = null;
      _run();
    });
    final lastAttempt = _lastAttempt;
    final remaining = lastAttempt == null
        ? Duration.zero
        : _minimumInterval - DateTime.now().difference(lastAttempt);
    if (!WebDavSyncService.isSyncing) status.value = '等待同步';
    _timer = Timer(remaining > debounce ? remaining : debounce, _run);
  }

  static Future<void> _run() async {
    if (_running || !enabled.value) return;
    if (_waitingForBackup || WebDavSyncService.isBackingUp) {
      _pending = true;
      status.value = '等待手动备份完成';
      return;
    }
    if (WebDavSyncService.isSyncing) {
      schedule();
      return;
    }
    _timer?.cancel();
    _maximumDelay?.cancel();
    _maximumDelay = null;
    _running = true;
    try {
      if (!(await const WebDavConfigRepository().loadConfig()).isConfigured)
        return;
      if (_waitingForBackup || WebDavSyncService.isBackingUp) {
        _pending = true;
        status.value = '等待手动备份完成';
        return;
      }
      _lastAttempt = DateTime.now();
      status.value = '正在自动同步';
      await const WebDavSyncService().synchronize(automatic: true);
      _failures = 0;
    } on Object catch (error) {
      status.value = '同步失败：$error';
      _failures++;
      if (enabled.value && !_waitingForBackup && _failures <= 5) {
        _timer = Timer(Duration(seconds: 30 * (1 << _failures)), _run);
      }
    } finally {
      _running = false;
      if (_pending && !_waitingForBackup) {
        _pending = false;
        schedule();
      }
    }
  }
}
