import 'package:flutter/foundation.dart';
import 'ai_cpu_tasks.dart';

Future<Object?> runAiCpuTask(Map<String, dynamic> request) =>
    compute(executeAiCpuTask, request);
