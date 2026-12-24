import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../models/project.dart';
import 'device.dart';
import 'installer.dart' show Run;

/// Where Google hands out adb, for the setup hint.
const platformToolsUrl =
    'https://developer.android.com/tools/releases/platform-tools';

/// How adb gets run; tests swap in a fake.
@visibleForTesting
Run runAdb = (executable, arguments, {environment}) =>
    Process.run(executable, arguments, environment: environment);

/// [p]'s downloaded APK, when a desktop could send it to a phone.
String? phoneApk(Project p) {
  if (isAndroid) return null;
  return [
    ?p.extraFiles[Os.android]?.file,
    ?p.downloadedFile,
  ].where((f) => f.toLowerCase().endsWith('.apk')).firstOrNull;
}

/// What a send did. [reachedPhone] is false when no phone could take it, so
/// the next send would fail the same way.
typedef Sent = ({String message, bool reachedPhone});

const _installing = Duration(minutes: 10);

const Sent _silent = (
  message: 'The phone stopped answering. Unplug it, plug it in and try again.',
  reachedPhone: false,
);

/// Installs [apk] on the one phone plugged in, through adb. Null when adb
/// isn't installed.
// Refuses several phones at once; add a phone picker if people
// keep more than one plugged in.
Future<Sent?> sideload(String apk) async {
  final run = runAdb;
  final ProcessResult listed;
  try {
    listed = await run('adb', ['devices', '-l']).timeout(toolTimeout);
  } on ProcessException {
    return null;
  } on TimeoutException {
    return _silent;
  }
  // After the header, one `serial  state  key:value...` line per phone.
  final phones = [
    for (final line in '${listed.stdout}'.split('\n').skip(1))
      if (line.trim().split(RegExp(r'\s+')) case [
        _,
        final state,
        ...final rest,
      ])
        (state, rest),
  ];
  final ready = phones.where((d) => d.$1 == 'device').toList();
  if (ready.isEmpty) {
    return (
      message: phones.any((d) => d.$1 == 'unauthorized')
          ? 'Allow USB debugging on your phone, then try again.'
          : 'No phone found. Plug it in by USB with USB debugging on.',
      reachedPhone: false,
    );
  }
  if (ready.length > 1) {
    return (
      message:
          'More than one phone is plugged in. Leave just one and try again.',
      reachedPhone: false,
    );
  }
  final ProcessResult r;
  try {
    r = await run('adb', ['install', '-r', apk]).timeout(_installing);
  } on ProcessException {
    return null;
  } on TimeoutException {
    return _silent;
  }
  final out = '${r.stdout}\n${r.stderr}';
  if (r.exitCode == 0 && out.contains('Success')) {
    final model = ready.single.$2
        .where((kv) => kv.startsWith('model:'))
        .map((kv) => kv.substring(6).replaceAll('_', ' '))
        .firstOrNull;
    return (
      message: 'Installed on ${model ?? 'your phone'}.',
      reachedPhone: true,
    );
  }
  final reason = RegExp(r'Failure \[([^\]]+)\]').firstMatch(out)?.group(1);
  return (
    message:
        "Couldn't install on your phone${reason == null ? '.' : ': $reason'}",
    reachedPhone: true,
  );
}
