import 'dart:io';

Future<void> main() async {
  Directory('assets/workers').createSync(recursive: true);
  final result = await Process.run(Platform.resolvedExecutable, [
    'compile',
    'js',
    '-O2',
    'lib/data/services/ai_cpu_worker.dart',
    '-o',
    'assets/workers/ai_cpu_worker.js',
    '--no-source-maps',
  ]);
  stdout.write(result.stdout);
  stderr.write(result.stderr);
  if (result.exitCode != 0) exit(result.exitCode);
}
