@TestOn('windows')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:repo_updater/services/installer.dart';

import '../fixtures.dart';

/// Runs the real launch script on [file], cmd.exe standing in for an
/// installer, and gives its exit code. The stand-in runs under a headless
/// console host, so running the tests opens no window.
Future<int> _launch(String args, {String? file}) async {
  final r = await Process.run(
    'powershell',
    ['-NoProfile', '-NonInteractive', '-Command', elevatedScript],
    environment: {
      'RU_FILE': file ?? 'conhost.exe',
      'RU_ARGS': file == null ? '--headless cmd $args' : args,
    },
  );
  return r.exitCode;
}

void main() {
  // Some installers start their app and exit. Waiting for that too
  // held up every install after it.
  test('ends with the installer, not with what it starts', () async {
    final dir = Directory.systemTemp.createTempSync('elevated');
    addTearDown(() => deleteWhenFree(dir));
    final started = File(p.join(dir.path, 'pid'));
    bool endApp() =>
        Process.killPid(int.parse(started.readAsStringSync().trim()));
    var ended = false;
    addTearDown(() {
      if (!ended && started.existsSync()) endApp();
    });
    // Moved into place, so the file is never seen half written.
    final app =
        "Set-Content '${started.path}.new' \$PID; "
        "Move-Item '${started.path}.new' '${started.path}'; Start-Sleep 60";

    // Started hidden and in a console of its own, so it outlives cmd.
    final code = await _launch(
      '/c powershell -NoProfile -Command "Start-Process powershell '
      "-WindowStyle Hidden -ArgumentList '-NoProfile -Command "
      "${app.replaceAll("'", "''")}'\"",
    );
    expect(code, 0);
    await until(started.existsSync);
    // False once the app has ended, which is what waiting for it would take.
    ended = endApp();
    expect(ended, isTrue);
  });

  test('a file that cannot start is not read as a refused prompt', () async {
    expect(
      await _launch('', file: r'C:\no\such\installer.exe'),
      installerNotStarted,
    );
  });

  // wscript, because it has no window and the headless host above gives 0
  // whatever its command ends with.
  test("passes on the installer's exit code", () async {
    final dir = Directory.systemTemp.createTempSync('elevated');
    addTearDown(() => deleteWhenFree(dir));
    final js = File(p.join(dir.path, 'exit.js'))
      ..writeAsStringSync('WScript.Quit(3)');
    expect(await _launch('//B "${js.path}"', file: 'wscript.exe'), 3);
  });
}
