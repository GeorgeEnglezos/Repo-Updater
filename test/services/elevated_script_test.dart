@TestOn('windows')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/services/installer.dart';

/// Runs the real launch script with cmd.exe standing in for an installer.
Future<(int, Duration)> _launch(String args) async {
  final watch = Stopwatch()..start();
  final r = await Process.run(
    'powershell',
    ['-NoProfile', '-NonInteractive', '-Command', elevatedScript],
    environment: {'RU_FILE': 'cmd.exe', 'RU_ARGS': args},
  );
  return (r.exitCode, watch.elapsed);
}

void main() {
  // Some installers start their app and exit. Waiting for that too
  // held up every install after it.
  test('ends with the installer, not with what it starts', () async {
    // What it starts runs for 90 seconds; the script alone ends long before,
    // even with PowerShell's slow first start on a CI runner.
    final (code, took) = await _launch('/c start "" /min ping -n 90 127.0.0.1');
    expect(code, 0);
    expect(took, lessThan(const Duration(seconds: 45)));
  });

  test('a file that cannot start is not read as a refused prompt', () async {
    final r = await Process.run(
      'powershell',
      ['-NoProfile', '-NonInteractive', '-Command', elevatedScript],
      environment: {'RU_FILE': r'C:\no\such\installer.exe', 'RU_ARGS': ''},
    );
    expect(r.exitCode, installerNotStarted);
  });

  test("passes on the installer's exit code", () async {
    final (code, _) = await _launch('/c exit 3');
    expect(code, 3);
  });
}
