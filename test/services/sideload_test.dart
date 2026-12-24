import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/sideload.dart';

import '../fixtures.dart';

/// Makes adb answer `devices -l` with [devices] and `install` with
/// [install]. Returns the commands it was given.
List<List<String>> fakeAdb(
  String devices, {
  String install = 'Success',
  int exitCode = 0,
}) {
  final real = runAdb;
  addTearDown(() => runAdb = real);
  final calls = <List<String>>[];
  runAdb = (exe, args, {environment}) async {
    calls.add([exe, ...args]);
    final listing = args.first == 'devices';
    return ProcessResult(
      0,
      listing ? 0 : exitCode,
      listing ? 'List of devices attached\n$devices\n' : install,
      '',
    );
  };
  return calls;
}

void main() {
  test('missing adb returns null, so the UI shows the setup hint', () async {
    final real = runAdb;
    addTearDown(() => runAdb = real);
    runAdb = (exe, args, {environment}) =>
        throw const ProcessException('adb', [], 'not found');
    expect(await sideload('a.apk'), isNull);
  });

  test('adb that goes missing between its two runs is missing too', () async {
    final real = runAdb;
    addTearDown(() => runAdb = real);
    runAdb = (exe, args, {environment}) async => args.first == 'devices'
        ? ProcessResult(0, 0, 'List of devices attached\nR5CT1 device\n', '')
        : throw const ProcessException('adb', [], 'not found');
    expect(await sideload('a.apk'), isNull);
  });

  test('installs on the one ready phone and names it', () async {
    final calls = fakeAdb('R5CT1 device usb:1-1 model:Pixel_7 device:y');
    expect(await sideload('C:/dl/a.apk'), (
      message: 'Installed on Pixel 7.',
      reachedPhone: true,
    ));
    expect(calls.last, ['adb', 'install', '-r', 'C:/dl/a.apk']);
  });

  test('no phone, unauthorized and several phones never install', () async {
    for (final (devices, says) in [
      ('', 'No phone found'),
      ('R5CT1 unauthorized usb:1-1', 'Allow USB debugging'),
      ('A device model:x\nB device model:y', 'More than one phone'),
    ]) {
      final calls = fakeAdb(devices);
      final sent = await sideload('a.apk');
      expect(sent!.message, startsWith(says));
      expect(sent.reachedPhone, isFalse);
      expect(calls, hasLength(1), reason: devices);
    }
  });

  test("a failed install gives adb's reason", () async {
    fakeAdb(
      'R5CT1 device',
      install: 'Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE: signatures]',
      exitCode: 1,
    );
    expect(
      (await sideload('a.apk'))!.message,
      "Couldn't install on your phone: INSTALL_FAILED_UPDATE_INCOMPATIBLE: "
      'signatures',
    );
  });

  test('phoneApk finds the Android file, main or extra', () {
    final p = fixtureProject('tunebox');
    expect(phoneApk(p), isNull);
    expect(
      phoneApk(
        p.copyWith(extraFiles: {'android': const ExtraFile('x.APK', 'v1')}),
      ),
      'x.APK',
    );
    expect(
      phoneApk(
        p.copyWith(downloadedFile: 'C:/dl/app.apk', downloadedTag: 'v1'),
      ),
      'C:/dl/app.apk',
    );
  });
}
