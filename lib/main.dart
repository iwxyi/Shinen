import 'dart:async';

import 'package:flutter/material.dart';

import 'app/trace_stone_app.dart';
import 'app/theme_controller.dart';
import 'core/errors/app_error_reporter.dart';
import 'data/services/app_startup_service.dart';
import 'data/services/shinen_mcp_bridge.dart';

void main() {
  AppRuntimeInfo.markStarted();
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    AppErrorReporter.install();
    const startupService = AppStartupService();
    await Future.wait(
        [startupService.runBeforeApp(), themeController.initialize()]);
    runApp(const TraceStoneApp());
    startupService.runAfterAppStart();
  }, (error, stackTrace) {
    AppErrorReporter.report(error, stackTrace, source: 'Dart zone');
  });
}
