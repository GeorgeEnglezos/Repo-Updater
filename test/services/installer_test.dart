import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/downloads.dart' show diskFullReason;
import 'package:repo_updater/services/installer.dart';

import '../fixtures.dart' show until;

const _reg = r'''
HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Foo
    DisplayName    REG_SZ    Foo App
    DisplayVersion    REG_SZ    1.2.3
    InstallLocation    REG_SZ    "C:\Program Files\Foo"
    DisplayIcon    REG_SZ    "C:\Program Files\Foo\foo.exe",0
    UninstallString    REG_SZ    "C:\Program Files\Foo\unins000.exe"

HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\KB123
    Comments    REG_SZ    no display name

HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Hidden
    DisplayName    REG_SZ    Hidden Part
    SystemComponent    REG_DWORD    0x1
''';

ProcessResult _result(int code, [String out = '']) =>
    ProcessResult(0, code, out, '');

void main() {
  test('inspecting a file that has gone says so, for every type', () async {
    final dir = Directory.systemTemp.createTempSync('inspect_gone');
    addTearDown(() => dir.deleteSync(recursive: true));
    for (final name in ['a.exe', 'a.msi', 'a.zip']) {
      await expectLater(
        InstallService().inspect('${dir.path}/$name'),
        throwsA(isA<InstallFailure>()),
      );
    }
  });

  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('installer_test'));

  group('recycle', () {
    test(
      'Windows hands every path to the shell and reports what stayed',
      () async {
        final gone = File(p.join(dir.path, 'old.zip'))..writeAsStringSync('x');
        final held = Directory(p.join(dir.path, 'app'))..createSync();
        String? asked;
        final s = InstallService(
          os: 'windows',
          run: (exe, args, {environment}) async {
            asked = environment?['RU_PATHS'];
            gone.deleteSync();
            return ProcessResult(0, 0, '', '');
          },
        );

        expect(await s.recycle([gone.path, held.path]), [held.path]);
        // Paths reach the script as data, one per line, never in its text.
        expect(asked, '${gone.path}\n${held.path}');
      },
    );

    test('a shell that will not start leaves everything, reported', () async {
      final f = File(p.join(dir.path, 'old.zip'))..writeAsStringSync('x');
      final s = InstallService(
        os: 'windows',
        run: (exe, args, {environment}) =>
            throw const ProcessException('powershell', []),
      );

      expect(await s.recycle([f.path]), [f.path]);
    });

    test('nothing to recycle starts nothing', () async {
      final s = InstallService(
        os: 'windows',
        run: (exe, args, {environment}) => throw StateError('ran'),
      );
      expect(await s.recycle([]), isEmpty);
    });

    test('missing paths are skipped, and a long list goes in parts', () async {
      final files = [
        for (var i = 0; i < 300; i++)
          File(p.join(dir.path, '${'x' * 150}-$i.zip'))..writeAsStringSync('x'),
      ];
      final calls = <String>[];
      final s = InstallService(
        os: 'windows',
        run: (exe, args, {environment}) async {
          final paths = environment!['RU_PATHS']!;
          calls.add(paths);
          for (final f in paths.split('\n')) {
            File(f).deleteSync();
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final gone = p.join(dir.path, 'gone.zip');
      expect(await s.recycle([gone, ...files.map((f) => f.path)]), isEmpty);
      expect(calls.length, greaterThan(1));
      expect(calls.every((c) => c.length < 32767), isTrue);
      expect(calls.any((c) => c.contains(gone)), isFalse);
    });
  });
  tearDown(() => dir.deleteSync(recursive: true));

  group('a build for another CPU', () {
    // The smallest headers that say which CPU a program is for.
    List<int> pe(int machine) => [
      0x4d, 0x5a, ...List.filled(0x3a, 0), 0x40, 0, 0, 0, //
      0x50, 0x45, 0, 0, machine & 0xff, machine >> 8, ...List.filled(32, 0),
    ];
    List<int> elf(int machine) => [
      0x7f, 0x45, 0x4c, 0x46, ...List.filled(14, 0), machine, 0, //
      ...List.filled(32, 0),
    ];
    Future<Object?> inspect(
      String name,
      List<int> bytes, {
      String os = 'windows',
      String arch = 'x64',
    }) async {
      final file = File(p.join(dir.path, name))..writeAsBytesSync(bytes);
      try {
        // None of these files start a process to inspect.
        await InstallService(os: os, arch: arch).inspect(file.path);
        return null;
      } on InstallFailure catch (e) {
        return e;
      }
    }

    test('an ARM program on an x64 PC is stopped, with details', () async {
      final e = await inspect('app.exe', pe(0xaa64)) as InstallFailure?;
      expect(e?.reason, contains('ARM'));
      expect(e?.details, contains('app.exe'));
    });

    test(
      'x64 runs on ARM Windows, and 32-bit installers run anywhere',
      () async {
        expect(await inspect('app.exe', pe(0x8664), arch: 'arm64'), isNull);
        expect(await inspect('setup.exe', pe(0x14c)), isNull);
      },
    );

    test('Linux needs the same CPU both ways', () async {
      for (final (machine, arch) in [(0xb7, 'x64'), (0x3e, 'arm64')]) {
        final e = await inspect(
          'a.AppImage',
          elf(machine),
          os: 'linux',
          arch: arch,
        );
        expect(e, isA<InstallFailure>(), reason: arch);
      }
    });

    test('a file name alone only warns, so the install can still go', () async {
      expect(await inspect('app-arm64.msi', [0]), isNull);
      final s = InstallService(os: 'windows', arch: 'x64');
      expect(s.cpuWarning('app-arm64.msi'), contains('ARM'));
      expect(s.cpuWarning('app-x64.msi'), isNull);
      expect(s.cpuWarning('app.msi'), isNull);
    });

    test('a name that names both CPUs, a universal build, passes', () {
      final s = InstallService(os: 'windows', arch: 'x64');
      expect(s.cpuWarning('app-x64-arm64.zip'), isNull);
    });
  });

  /// Packs [files] under one wrapping folder, as most releases do.
  Future<String> archive(String name, Map<String, String> files) async {
    final src = Directory(p.join(dir.path, 'src-$name', 'wrapped'));
    for (final e in files.entries) {
      File(p.join(src.path, e.key))
        ..createSync(recursive: true)
        ..writeAsStringSync(e.value);
    }
    final file = p.join(dir.path, '$name.tar.gz');
    final r = await Process.run(_tar, [
      '-czf',
      file,
      '-C',
      src.parent.path,
      'wrapped',
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    return file;
  }

  /// Runs real tar and answers everything else with [other].
  Run system(
    Future<ProcessResult> Function(String, Map<String, String>?) other,
  ) =>
      (exe, args, {environment}) => exe.toLowerCase().contains('tar')
      ? Process.run(_tar, args)
      : other(exe.endsWith('reg.exe') ? args[1] : args.last, environment);

  Future<void> finished(InstallService s, String id) => until(() {
    final status = s.of(id)?.status;
    return status == InstallStatus.done || status == InstallStatus.failed;
  });

  InstallRequest portable(
    String file, {
    String tag = 'v2',
    InstalledApp? previous,
    String id = 'a',
  }) => InstallRequest(
    projectId: id,
    projectName: 'Foo',
    file: file,
    tag: tag,
    folder: p.join(dir.path, 'project'),
    kind: AppKind.portable,
    executable: 'bin/foo.exe',
    previous: previous,
  );

  test('a copy failure reads its code the way its system means it', () {
    String reason(String os, int code) => copyFailure(
      FileSystemException('copy', 'x', OSError('os text', code)),
      os,
    ).reason;
    const inUse = 'in use';
    const denied = "can't write";
    const readOnly = 'read-only';
    const broken = 'read or write error';
    const other = "Couldn't finish";
    for (final (os, code, expected) in [
      ('windows', 32, inUse),
      ('windows', 33, inUse),
      ('windows', 5, denied),
      ('windows', 19, readOnly),
      ('windows', 13, other), // ERROR_INVALID_DATA, not a permission
      for (final os in ['linux', 'macos']) ...[
        (os, 26, inUse), // ETXTBSY
        (os, 1, denied), // EPERM
        (os, 13, denied), // EACCES
        (os, 30, readOnly), // EROFS
        (os, 5, broken), // EIO
        (os, 32, other), // EPIPE
      ],
    ]) {
      expect(reason(os, code), contains(expected), reason: '$os $code');
    }
    expect(reason('linux', 28), diskFullReason);
  });

  group('reading the system', () {
    test('uninstall keys become programs, without hidden entries', () {
      final found = parseUninstallKeys(_reg.replaceAll('\n', '\r\n'));

      expect(found.map((x) => x.name), ['Foo App']);
      expect(found.single.version, '1.2.3');
      expect(found.single.executable, r'C:\Program Files\Foo\foo.exe');
      expect(found.single.folder, r'C:\Program Files\Foo');
    });

    test('the closest name comes first, and others are left out', () {
      final found = matchPrograms('foo-app', const [
        InstalledProgram(name: 'My Foo App Tools'),
        InstalledProgram(name: 'Foo App'),
        InstalledProgram(name: 'Unrelated'),
      ]);

      expect(found.map((x) => x.name), ['Foo App', 'My Foo App Tools']);
    });
  });

  group('reconcile', () {
    const app = InstalledApp(
      kind: AppKind.installer,
      version: 'v3.0.0',
      systemVersion: '1.0.0',
    );

    test('a string stuck at an old version changes nothing', () {
      final same = reconcile(
        app,
        const InstalledProgram(name: 'x', version: '1.0.0'),
      );
      expect(same.version, 'v3.0.0');
    });

    test('a changed string means something else updated the app', () {
      final moved = reconcile(
        app,
        const InstalledProgram(name: 'x', version: '3.1.0'),
      );
      expect(moved.version, '3.1.0');
      expect(moved.systemVersion, '3.1.0');
    });

    test('an entry with no version changes nothing', () {
      expect(
        reconcile(app, const InstalledProgram(name: 'x')).version,
        'v3.0.0',
      );
    });
  });

  test('the main program beats helpers and deeper files', () {
    expect(
      guessExecutable([
        'unins000.exe',
        'tools/foo.exe',
        'foo.exe',
        'b.exe',
      ], 'foo'),
      'foo.exe',
    );
    expect(guessExecutable(['unins000.exe', 'emu.exe'], 'other'), 'emu.exe');
    expect(guessExecutable([], 'foo'), isNull);
  });

  test('a folder wrapping everything is dropped, and only that', () {
    expect(withoutSharedFolder(['a/', 'a/b.exe', 'a/c/d.exe', '']), [
      'b.exe',
      'c/d.exe',
    ]);
    expect(withoutSharedFolder(['a/b.exe', 'c.exe']), ['a/b.exe', 'c.exe']);
    expect(withoutSharedFolder(['b.exe']), ['b.exe']);
  });

  test('a checksum matches, differs, or is not known', () async {
    final file = File(p.join(dir.path, 'f'))..writeAsStringSync('abc');
    const sum =
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';

    expect(await verifyChecksum(file, sum), Checksum.matches);
    expect(await verifyChecksum(file, sum.toUpperCase()), Checksum.matches);
    expect(await verifyChecksum(file, 'nope'), Checksum.differs);
    expect(await verifyChecksum(file, null), Checksum.unknown);
  });

  group('inspect', () {
    final s = InstallService(
      os: 'windows',
      run: (_, _, {environment}) async {
        return _result(0);
      },
    );

    File exe(String name, String body) =>
        File(p.join(dir.path, name))..writeAsStringSync(body);

    test('finds installers by their markers, then their name', () async {
      final inno = await s.inspect(
        exe('a.exe', 'xx name="JR.Inno.Setup" xx').path,
      );
      final nsis = await s.inspect(
        exe('b.exe', 'xx name="Nullsoft.NSIS.exehead" xx').path,
      );
      final named = await s.inspect(exe('app-setup.exe', 'xx').path);

      expect(inno.type, InstallerType.inno);
      expect(inno.canRunSilently, isTrue);
      expect(nsis.type, InstallerType.nsis);
      expect(named.kind, AppKind.installer);
      expect(named.canRunSilently, isFalse);
    });

    test('an exe with no clues leaves the choice to the user', () async {
      expect((await s.inspect(exe('app.exe', 'xx').path)).kind, isNull);
    });

    test('other types are refused in plain words', () {
      expect(s.inspect('a.iso'), throwsA(isA<InstallFailure>()));
    });

    test('a tool that cannot run is a plain failure, not a crash', () async {
      final broken = InstallService(
        os: 'windows',
        run: (_, _, {environment}) async =>
            throw const ProcessException('tar', []),
      );

      await expectLater(
        broken.inspect(exe('a.zip', 'xx').path),
        throwsA(isA<InstallFailure>()),
      );
    });

    test('archives list their programs without the wrapping folder', () async {
      final file = await archive('a', {'bin/foo.exe': '1', 'readme.txt': '2'});
      final real = InstallService(
        os: 'windows',
        run: system((_, _) async => _result(0)),
      );

      final found = await real.inspect(file);

      expect(found.kind, AppKind.portable);
      expect(found.executables, ['bin/foo.exe']);
    });
  });

  group('portable install', () {
    late InstallService s;
    InstalledApp? installed;
    String app() => p.join(dir.path, 'project', appFolder);

    setUp(() {
      installed = null;
      s = InstallService(os: 'windows', run: system((_, _) async => _result(0)))
        ..onInstalled = (_, a) => installed = a;
    });

    test('unpacks without the wrapping folder and records the app', () async {
      s.start(portable(await archive('a', {'bin/foo.exe': 'one'})));
      await finished(s, 'a');

      expect(s.of('a')!.status, InstallStatus.done);
      expect(File(p.join(app(), 'bin', 'foo.exe')).readAsStringSync(), 'one');
      expect(installed!.version, 'v2');
      expect(installed!.kind, AppKind.portable);
      expect(installed!.executable, p.join(app(), 'bin', 'foo.exe'));
      expect(
        Directory(
          p.join(dir.path, 'project'),
        ).listSync().map((e) => p.basename(e.path)),
        [appFolder],
        reason: 'the staging folder is gone',
      );
    });

    test('an update keeps saves and backs up the old version', () async {
      s.start(portable(await archive('a', {'bin/foo.exe': 'one'}), tag: 'v1'));
      await finished(s, 'a');
      s.dismiss('a');
      final save = File(p.join(app(), 'saves', 'slot1'))
        ..createSync(recursive: true)
        ..writeAsStringSync('mine');

      s.start(
        portable(
          await archive('b', {'bin/foo.exe': 'two'}),
          previous: installed,
        ),
      );
      await finished(s, 'a');

      expect(File(p.join(app(), 'bin', 'foo.exe')).readAsStringSync(), 'two');
      expect(save.readAsStringSync(), 'mine');
      final backup = p.join(dir.path, 'project', backupFolder, 'v1');
      expect(File(p.join(backup, 'bin', 'foo.exe')).readAsStringSync(), 'one');
      expect(File(p.join(backup, 'saves', 'slot1')).existsSync(), isTrue);
    });

    test('only the backup just made stays, even after a downgrade', () async {
      final file = await archive('a', {'bin/foo.exe': 'one'});
      for (final (tag, from) in [('v5', null), ('v6', 'v5'), ('v7', 'v6')]) {
        s.start(
          portable(
            file,
            tag: tag,
            previous: from == null
                ? null
                : InstalledApp(kind: AppKind.portable, version: from),
          ),
        );
        await finished(s, 'a');
        s.dismiss('a');
      }
      s.start(
        portable(
          file,
          tag: 'v2',
          previous: const InstalledApp(kind: AppKind.portable, version: 'v1'),
        ),
      );
      await finished(s, 'a');

      final kept = Directory(
        p.join(dir.path, 'project', backupFolder),
      ).listSync().map((e) => p.basename(e.path)).toSet();
      expect(kept, {'v1'});
    });

    test('a copy that fails half way takes its new files back', () async {
      s.start(portable(await archive('a', {'bin/foo.exe': 'one'}), tag: 'v1'));
      await finished(s, 'a');
      s.dismiss('a');
      // Read-only, so the second file of the update cannot be written.
      final locked = p.join(app(), 'bin', 'foo.exe');
      await Process.run('attrib', ['+R', locked]);
      addTearDown(() => Process.run('attrib', ['-R', locked]));

      s.start(
        portable(
          await archive('b', {'a-new.dll': 'new', 'bin/foo.exe': 'two'}),
          previous: installed,
        ),
      );
      await finished(s, 'a');
      await Process.run('attrib', [
        '-R',
        p.join(dir.path, 'project', backupFolder, 'v1', 'bin', 'foo.exe'),
      ]);

      expect(s.of('a')!.status, InstallStatus.failed);
      expect(File(p.join(app(), 'a-new.dll')).existsSync(), isFalse);
      expect(File(locked).readAsStringSync(), 'one');
    }, testOn: 'windows');

    test('a shortcut that cannot be made is said, not hidden', () async {
      final names = <String?>[];
      final windows = InstallService(
        os: 'windows',
        run: system((_, environment) async {
          if (environment?['RU_NAME'] case final name?) {
            names.add(environment?['RU_ALT']);
            return _result(1, name);
          }
          return _result(0);
        }),
      );
      windows.start(
        portable(
          await archive('a', {'bin/foo.exe': 'one'}),
          id: 'github:acme/foo',
        ),
      );
      await finished(windows, 'github:acme/foo');

      final job = windows.of('github:acme/foo')!;
      expect(job.status, InstallStatus.done);
      expect(job.warning, contains('shortcut'));
      // The name to fall back on when another project owns the plain one.
      expect(names, ['Foo (acme)']);
    });

    test('a broken archive fails and leaves the app alone', () async {
      s.start(portable(await archive('a', {'bin/foo.exe': 'one'})));
      await finished(s, 'a');
      s.dismiss('a');
      final bad = File(p.join(dir.path, 'bad.tar.gz'))
        ..writeAsStringSync('not an archive');

      s.start(portable(bad.path, previous: installed));
      await finished(s, 'a');

      expect(s.of('a')!.failure!.reason, contains('corrupt'));
      expect(File(p.join(app(), 'bin', 'foo.exe')).readAsStringSync(), 'one');
    });

    test('a running app is never touched', () async {
      final file = await archive('a', {'bin/foo.exe': 'one'});
      s.start(portable(file));
      await finished(s, 'a');
      s.dismiss('a');
      final windows = InstallService(
        os: 'windows',
        run: system(
          (_, _) async => _result(0, '${p.join(app(), 'bin', 'foo.exe')}\r\n'),
        ),
      );

      windows.start(portable(await archive('b', {'bin/foo.exe': 'two'})));
      await finished(windows, 'a');

      expect(windows.of('a')!.failure!.reason, 'Close Foo to continue.');
      expect(File(p.join(app(), 'bin', 'foo.exe')).readAsStringSync(), 'one');
    });

    test('another app in a similar folder does not count as running', () async {
      final windows = InstallService(
        os: 'windows',
        run: (_, _, {environment}) async =>
            _result(0, '${dir.path}${p.separator}app-other${p.separator}a.exe'),
      );

      expect(await windows.isRunningFrom(p.join(dir.path, 'app')), isFalse);
    });
  });

  group('links in an archive', () {
    late Directory target;

    setUp(() => target = Directory(p.join(dir.path, 'target'))..createSync());

    /// Unpacks whatever [fill] puts in the staging folder.
    InstallService unpacking(void Function(String root) fill, {String? os}) =>
        InstallService(
          os: os ?? 'linux',
          home: dir.path,
          run: (exe, args, {environment}) async {
            if (args.first == '-xf') fill(args.last);
            return _result(0);
          },
        );

    Future<void> install(InstallService s, String tag) async {
      s.start(portable(p.join(dir.path, 'a.tar.gz'), tag: tag));
      await finished(s, 'a');
      expect(s.of('a')!.failure, isNull);
      expect(s.of('a')!.status, InstallStatus.done);
      s.dismiss('a');
    }

    String installed(String name) =>
        p.join(dir.path, 'project', appFolder, name);

    test('survive the install and an update', () async {
      final s = unpacking((root) {
        Link(p.join(root, 'current')).createSync(target.path);
      });

      await install(s, 'v1');
      await install(s, 'v2');

      expect(Link(installed('current')).targetSync(), target.path);
    });

    test('replace a file or folder of the same name', () async {
      var first = true;
      final s = unpacking((root) {
        if (first) {
          File(p.join(root, 'a')).writeAsStringSync('file');
          File(p.join(root, 'b', 'c')).createSync(recursive: true);
        } else {
          Link(p.join(root, 'a')).createSync(target.path);
          Link(p.join(root, 'b')).createSync(target.path);
        }
      });

      await install(s, 'v1');
      first = false;
      await install(s, 'v2');

      expect(Link(installed('a')).existsSync(), isTrue);
      expect(Link(installed('b')).existsSync(), isTrue);
    });

    test('are not written through when a real file replaces them', () async {
      var first = true;
      final outside = File(p.join(target.path, 'x'))..writeAsStringSync('safe');
      final s = unpacking((root) {
        // A second entry, so `dir` isn't taken for a wrapping folder.
        File(p.join(root, 'keep')).writeAsStringSync('');
        if (first) {
          Link(p.join(root, 'dir')).createSync(target.path);
        } else {
          File(p.join(root, 'dir', 'x'))
            ..createSync(recursive: true)
            ..writeAsStringSync('new');
        }
      });

      await install(s, 'v1');
      first = false;
      await install(s, 'v2');

      expect(outside.readAsStringSync(), 'safe');
      expect(File(p.join(installed('dir'), 'x')).readAsStringSync(), 'new');
    });

    test('are skipped on Windows, as making one needs a privilege', () async {
      final s = unpacking((root) {
        File(p.join(root, 'foo.exe')).writeAsStringSync('one');
        Link(p.join(root, 'current')).createSync(target.path);
      }, os: 'windows');

      await install(s, 'v1');

      expect(File(installed('foo.exe')).existsSync(), isTrue);
      expect(Link(installed('current')).existsSync(), isFalse);
    });
  });

  test(
    'an unattended Windows update drops a shortcut it cannot rewrite',
    () async {
      InstalledApp? installed;
      final links = <String?>[];
      final menu = File(p.join(dir.path, 'Repo Updater', 'Foo.lnk'))
        ..createSync(recursive: true);
      final desktop = File(p.join(dir.path, 'Desktop', 'Foo.lnk'))
        ..createSync(recursive: true);
      final s = InstallService(
        os: 'windows',
        run: (_, _, {environment}) async {
          links.add(environment?['RU_LINK']);
          return _result(environment?['RU_LINK'] == menu.path ? 0 : 1);
        },
      )..onInstalled = (_, a) => installed = a;

      s.start(
        InstallRequest(
          projectId: 'a',
          projectName: 'Foo',
          file: (File(
            p.join(dir.path, 'foo.exe'),
          )..writeAsStringSync('x')).path,
          tag: 'v2',
          folder: p.join(dir.path, 'project'),
          kind: AppKind.portable,
          executable: 'foo.exe',
          desktop: true,
          keepShortcuts: true,
          previous: InstalledApp(
            kind: AppKind.portable,
            version: 'v1',
            shortcuts: [menu.path, desktop.path],
            desktop: true,
          ),
        ),
      );
      await finished(s, 'a');

      expect(links, containsAll([menu.path, desktop.path]));
      expect(installed!.shortcuts, [menu.path]);
      expect(installed!.desktop, isFalse);
    },
  );

  group('Linux', () {
    final calls = <List<String>>[];
    late String home;

    setUp(() {
      calls.clear();
      home = p.join(dir.path, 'home');
    });

    InstallService linux(Future<ProcessResult> Function(List<String>) answer) =>
        InstallService(
          os: 'linux',
          home: home,
          run: (exe, args, {environment}) {
            calls.add([exe, ...args]);
            return answer([exe, ...args]);
          },
        );

    String download(String name) =>
        (File(p.join(dir.path, name))..writeAsStringSync('x')).path;

    InstallRequest package(String file, InstallerType type) => InstallRequest(
      projectId: 'a',
      projectName: 'Foo',
      file: file,
      tag: 'v2',
      folder: dir.path,
      kind: AppKind.installer,
      type: type,
    );

    test('a listing gives its programs, not libraries or links', () {
      expect(
        programsInListing(
          'drwxr-xr-x me/me 0 2026-01-01 10:00 foo/\n'
          '-rwxr-xr-x me/me 9 2026-01-01 10:00 foo/foo app\n'
          '-rw-r--r-- me/me 9 2026-01-01 10:00 foo/readme.txt\n'
          '-rwxr-xr-x me/me 9 2026-01-01 10:00 foo/lib/libx.so.1\n'
          'lrwxrwxrwx me/me 0 2026-01-01 10:00 foo/run -> foo app\n',
        ),
        ['foo app'],
      );
    });

    test('a leading ./ does not hide the wrapping folder', () {
      expect(
        programsInListing(
          'drwxr-xr-x me/me 0 2026-01-01 10:00 ./\n'
          'drwxr-xr-x me/me 0 2026-01-01 10:00 ./foo/\n'
          '-rwxr-xr-x me/me 9 2026-01-01 10:00 ./foo/foo\n',
        ),
        ['foo'],
      );
    });

    test('each type is told apart, and Windows types are refused', () async {
      final s = linux((_) async => _result(0));

      final deb = await s.inspect(download('a.deb'));
      final rpm = await s.inspect(download('a.rpm'));
      final image = await s.inspect(download('Foo-x86_64.AppImage'));

      expect(deb.type, InstallerType.deb);
      expect(deb.canRunSilently, isFalse);
      expect(rpm.type, InstallerType.rpm);
      expect(image.kind, AppKind.portable);
      expect(image.executables, ['Foo-x86_64.AppImage']);
      await expectLater(
        s.inspect(download('a.exe')),
        throwsA(isA<InstallFailure>()),
      );
    });

    test('an AppImage is made executable and joins the menu', () async {
      InstalledApp? installed;
      final s = linux((_) async => _result(0))
        ..onInstalled = (_, a) => installed = a;

      s.start(
        InstallRequest(
          projectId: 'a',
          projectName: 'Foo',
          file: download('Foo.AppImage'),
          tag: 'v2',
          folder: p.join(dir.path, 'project'),
          kind: AppKind.portable,
          executable: 'Foo.AppImage',
          desktop: true,
        ),
      );
      await finished(s, 'a');

      final exe = p.join(dir.path, 'project', appFolder, 'Foo.AppImage');
      expect(s.of('a')!.status, InstallStatus.done);
      expect(calls, anyElement(equals(['chmod', '+x', exe])));
      expect(installed!.shortcuts, hasLength(2));
      expect(installed!.shortcuts.first, contains('applications'));
      expect(
        File(installed!.shortcuts.first).readAsStringSync(),
        contains('Name=Foo\n'),
      );
    });

    InstallRequest image({bool desktop = true}) => InstallRequest(
      projectId: 'a',
      projectName: 'Foo',
      file: download('Foo.AppImage'),
      tag: 'v2',
      folder: p.join(dir.path, 'project'),
      kind: AppKind.portable,
      executable: 'Foo.AppImage',
      desktop: desktop,
    );

    test(
      'the desktop shortcut goes where the system keeps the desktop',
      () async {
        final translated = p.join(home, 'Επιφάνεια εργασίας');
        InstalledApp? installed;
        final s = linux(
          (c) async => c.first == 'xdg-user-dir'
              ? _result(0, '$translated\n')
              : _result(0),
        )..onInstalled = (_, a) => installed = a;

        s.start(image());
        await finished(s, 'a');

        expect(installed!.shortcuts.last, startsWith(translated));
        expect(Directory(p.join(home, 'Desktop')).existsSync(), isFalse);
      },
    );

    test('with no xdg-user-dir the desktop is ~/Desktop', () async {
      InstalledApp? installed;
      final s = linux(
        (c) async => c.first == 'xdg-user-dir'
            ? throw const ProcessException('xdg-user-dir', [])
            : _result(0),
      )..onInstalled = (_, a) => installed = a;

      s.start(image());
      await finished(s, 'a');

      expect(installed!.shortcuts.last, startsWith(p.join(home, 'Desktop')));
    });

    test('with no home folder the app installs without shortcuts', () async {
      InstalledApp? installed;
      final s = InstallService(
        os: 'linux',
        home: '',
        run: (exe, args, {environment}) async => _result(0),
      )..onInstalled = (_, a) => installed = a;

      s.start(image());
      await finished(s, 'a');

      expect(s.of('a')!.status, InstallStatus.done);
      expect(s.of('a')!.warning, contains('shortcut'));
      expect(installed!.shortcuts, isEmpty);
    });

    test('an AppImage with a new name replaces the old one', () async {
      final folder = p.join(dir.path, 'project', appFolder);
      final old = File(p.join(folder, 'Foo-1.1.AppImage'))
        ..createSync(recursive: true);
      final keep = File(p.join(folder, 'notes.txt'))..writeAsStringSync('x');
      InstalledApp? installed;
      final s = linux((_) async => _result(0))
        ..onInstalled = (_, a) => installed = a;

      s.start(
        InstallRequest(
          projectId: 'a',
          projectName: 'Foo',
          file: download('Foo-1.2.AppImage'),
          tag: 'v2',
          folder: p.join(dir.path, 'project'),
          kind: AppKind.portable,
          executable: 'Foo-1.2.AppImage',
          previous: InstalledApp(
            kind: AppKind.portable,
            version: 'v1',
            folder: folder,
            executable: old.path,
          ),
        ),
      );
      await finished(s, 'a');

      expect(installed!.executable, p.join(folder, 'Foo-1.2.AppImage'));
      expect(old.existsSync(), isFalse);
      expect(keep.existsSync(), isTrue);
    });

    test('a name that only changes case keeps the new program', () async {
      final folder = p.join(dir.path, 'project', appFolder);
      final old = File(p.join(folder, 'Foo.AppImage'))
        ..createSync(recursive: true);
      final s = linux((_) async => _result(0));

      s.start(
        InstallRequest(
          projectId: 'a',
          projectName: 'Foo',
          file: download('foo.AppImage'),
          tag: 'v2',
          folder: p.join(dir.path, 'project'),
          kind: AppKind.portable,
          executable: 'foo.AppImage',
          previous: InstalledApp(
            kind: AppKind.portable,
            version: 'v1',
            folder: folder,
            executable: old.path,
          ),
        ),
      );
      await finished(s, 'a');

      // On a drive that ignores case both names are one file.
      expect(File(p.join(folder, 'foo.AppImage')).existsSync(), isTrue);
    });

    test(
      'an unattended update brings back no shortcut the user removed',
      () async {
        InstalledApp? installed;
        final s = linux((_) async => _result(0))
          ..onInstalled = (_, a) => installed = a;
        final menu = File(p.join(home, 'menu', 'applications', 'foo.desktop'))
          ..createSync(recursive: true)
          ..writeAsStringSync('old');
        final desktop = p.join(home, 'Desktop', 'foo.desktop');

        s.start(
          InstallRequest(
            projectId: 'a',
            projectName: 'Foo',
            file: download('Foo.AppImage'),
            tag: 'v2',
            folder: p.join(dir.path, 'project'),
            kind: AppKind.portable,
            executable: 'Foo.AppImage',
            desktop: true,
            keepShortcuts: true,
            previous: InstalledApp(
              kind: AppKind.portable,
              version: 'v1',
              shortcuts: [menu.path, desktop],
              desktop: true,
            ),
          ),
        );
        await finished(s, 'a');

        expect(installed!.shortcuts, [menu.path]);
        expect(installed!.desktop, isFalse);
        expect(File(desktop).existsSync(), isFalse);
        expect(menu.readAsStringSync(), contains('Foo.AppImage'));
      },
    );

    test('an archive with no such program records none', () async {
      InstalledApp? installed;
      final s = linux((_) async => _result(0))
        ..onInstalled = (_, a) => installed = a;

      s.start(
        InstallRequest(
          projectId: 'a',
          projectName: 'Foo',
          file: download('a.tar.gz'),
          tag: 'v2',
          folder: p.join(dir.path, 'project'),
          kind: AppKind.portable,
          executable: 'a.tar.gz',
        ),
      );
      await finished(s, 'a');

      expect(installed!.executable, isNull);
      expect(installed!.shortcuts, isEmpty);
    });

    test('a menu entry quotes what the launcher would expand', () {
      final entry = desktopEntry('Foo', r'/a b/100%/$x".sh');

      expect(entry, contains(r'Exec="/a b/100%%/\\$x\\".sh"'));
    });

    test('a package goes through pkexec with its own tool', () async {
      var ran = false;
      final s = linux((c) async {
        ran = ran || c.first == 'pkexec';
        return _result(
          0,
          ran && c.first == 'dpkg-query' ? 'ii \tfoo\t2\n' : '',
        );
      });
      final file = download('a.deb');

      s.start(package(file, InstallerType.deb));
      await finished(s, 'a');

      expect(s.of('a')!.status, InstallStatus.done);
      expect(
        calls,
        anyElement(
          equals([
            'pkexec',
            'apt',
            'install',
            '-y',
            '--allow-downgrades',
            file,
          ]),
        ),
      );
    });

    test('a package that changed nothing is never recorded', () async {
      InstalledApp? installed;
      final s = linux(
        (c) async => _result(0, c.first == 'dpkg-query' ? 'ii \tfoo\t1\n' : ''),
      )..onInstalled = (_, a) => installed = a;

      s.start(package(download('a.deb'), InstallerType.deb), watched: false);
      await finished(s, 'a');

      expect(s.of('a')!.status, InstallStatus.failed);
      expect(installed, isNull);
    });

    test('dismissing the password prompt reads as cancelled', () async {
      final s = linux(
        (c) async => c.first == 'pkexec' ? _result(126) : _result(0),
      );

      s.start(package(download('a.rpm'), InstallerType.rpm));
      await finished(s, 'a');

      expect(s.of('a')!.failure!.reason, 'The install was cancelled.');
      expect(calls.map((c) => c.first), isNot(contains('xdg-open')));
    });

    test('no way to run it falls back to the software installer', () async {
      for (final code in [127, null]) {
        calls.clear();
        final s = linux((c) async {
          if (c.first != 'pkexec') return _result(0);
          if (code == null) throw const ProcessException('pkexec', []);
          return _result(code);
        });
        final file = download('a.deb');

        s.start(package(file, InstallerType.deb));
        await until(() => s.of('a')!.status == InstallStatus.unsure);

        expect(calls, anyElement(equals(['xdg-open', file])));
        expect(s.of('a')!.status, InstallStatus.unsure);
      }
    });

    test('programs come from dpkg, or rpm where that is missing', () async {
      final dpkg = linux(
        (_) async => _result(0, 'ii \tfoo\t1.2\nrc \tgone\t3\n'),
      );
      final rpm = linux((c) async {
        if (c.first == 'dpkg-query') {
          throw const ProcessException('dpkg-query', []);
        }
        return _result(0, 'baz\t4\n');
      });
      final emptyDpkg = linux(
        (c) async => _result(0, c.first == 'rpm' ? 'baz\t4\n' : ''),
      );
      final neither = linux((_) async => _result(1));

      expect((await dpkg.listPrograms()).single.version, '1.2');
      expect((await rpm.listPrograms()).single.name, 'baz');
      expect((await emptyDpkg.listPrograms()).single.name, 'baz');
      expect(await neither.listPrograms(), isEmpty);
    });

    test('a process inside the folder counts as running', () async {
      final folder = p.join(dir.path, 'app');
      final s = linux(
        (_) async => _result(0, '${p.join(folder, 'foo')} --flag\n'),
      );

      expect(await s.isRunningFrom(folder), isTrue);
      expect(await s.isRunningFrom('${folder}2'), isFalse);
    });

    test('a script counts too, though its interpreter comes first', () async {
      final folder = p.join(dir.path, 'app');
      final s = linux(
        (_) async => _result(0, '/bin/sh ${p.join(folder, 'run.sh')}\n'),
      );

      expect(await s.isRunningFrom(folder), isTrue);
    });
  });

  group('macOS', () {
    final calls = <List<String>>[];
    late String applications;

    setUp(() {
      calls.clear();
      applications = p.join(dir.path, 'Applications');
      Directory(applications).createSync();
    });

    /// Stands in for hdiutil and ditto, which only exist on a Mac.
    InstallService mac({
      String running = '',
      bool hasApp = true,
      int copyCode = 0,
      int detachCode = 0,
      String programs = '',
      String listing = 'Foo.app/\nFoo.app/Contents/Info.plist\n',
    }) => InstallService(
      os: 'macos',
      applications: applications,
      run: (exe, args, {environment}) async {
        calls.add([exe, ...args]);
        switch (exe) {
          case 'ps':
            return _result(0, running);
          case 'tar':
            return _result(0, listing);
          case 'defaults':
            return _result(0, '2.0\n');
          case 'system_profiler':
            return _result(0, programs);
          case 'hdiutil' when args.first == 'detach':
            return _result(detachCode);
          case 'hdiutil' when args.first == 'attach':
            Directory(args.last).createSync(recursive: true);
            for (final app in [
              if (hasApp) ...['Uninstall Foo.app', 'Foo.app'],
            ]) {
              File(
                p.join(args.last, app, 'Contents', 'new'),
              ).createSync(recursive: true);
            }
          case 'ditto' when args.length == 2:
            if (copyCode != 0) return _result(copyCode);
            File(
              p.join(args.last, 'Contents', 'new'),
            ).createSync(recursive: true);
        }
        return _result(0);
      },
    );

    String download(String name) =>
        (File(p.join(dir.path, name))..writeAsStringSync('x')).path;

    InstallRequest request(String file, InstallerType type, {String? folder}) =>
        InstallRequest(
          projectId: 'a',
          projectName: 'Foo',
          file: file,
          tag: 'v2',
          folder: p.join(dir.path, 'project'),
          kind: AppKind.installer,
          type: type,
          previous: folder == null
              ? null
              : InstalledApp(
                  kind: AppKind.installer,
                  version: 'v1',
                  folder: folder,
                ),
        );

    test('each type is told apart, and none run silently', () async {
      final s = mac();

      final pkg = await s.inspect(download('a.pkg'));
      final dmg = await s.inspect(download('a.dmg'));
      final zip = await s.inspect(download('a.zip'));

      expect(pkg.type, InstallerType.pkg);
      expect(dmg.type, InstallerType.macApp);
      expect(zip.type, InstallerType.macApp);
      expect(dmg.canRunSilently, isFalse);
    });

    test('a zip with no app in it is refused', () async {
      await expectLater(
        mac(listing: 'readme.txt\n').inspect(download('a.zip')),
        throwsA(isA<InstallFailure>()),
      );
    });

    test('a pkg opens the system Installer and waits', () async {
      final s = mac();
      final file = download('a.pkg');

      s.start(request(file, InstallerType.pkg));
      await until(() => s.of('a')!.status == InstallStatus.unsure);

      expect(calls, anyElement(equals(['open', '-W', file])));
    });

    test('a cancelled pkg update does not count as updated', () async {
      InstalledApp? installed;
      final s = mac(
        programs:
            '{"SPApplicationsDataType":[{"_name":"Foo","version":"1.0"}]}',
      )..onInstalled = (_, a) => installed = a;

      s.start(request(download('a.pkg'), InstallerType.pkg, folder: 'x'));
      await until(() => s.of('a')!.status == InstallStatus.unsure);

      expect(s.of('a')!.status, InstallStatus.unsure);
      expect(installed, isNull);
    });

    test('a dmg replaces the old app and is always detached', () async {
      InstalledApp? installed;
      final s = mac()..onInstalled = (_, a) => installed = a;
      final target = p.join(applications, 'Foo.app');
      final old = File(p.join(target, 'Contents', 'old'))
        ..createSync(recursive: true);

      s.start(request(download('a.dmg'), InstallerType.macApp, folder: target));
      await finished(s, 'a');

      expect(s.of('a')!.status, InstallStatus.done);
      expect(
        p.basename(calls.firstWhere((c) => c.first == 'ditto')[1]),
        'Foo.app',
        reason: 'the main app, not its uninstaller',
      );
      expect(old.existsSync(), isFalse, reason: 'no stale files in the bundle');
      expect(File(p.join(target, 'Contents', 'new')).existsSync(), isTrue);
      expect(Directory(applications).listSync(), hasLength(1));
      expect(installed!.folder, target);
      expect(installed!.systemName, 'Foo');
      expect(installed!.systemVersion, '2.0');
      expect(installed!.version, 'v2');
      expect(calls.any((c) => c.contains('detach')), isTrue);
    });

    test('a failed copy leaves the current app alone', () async {
      final s = mac(copyCode: 1);
      final target = p.join(applications, 'Foo.app');
      final old = File(p.join(target, 'Contents', 'old'))
        ..createSync(recursive: true);

      s.start(request(download('a.dmg'), InstallerType.macApp, folder: target));
      await finished(s, 'a');

      expect(s.of('a')!.failure!.reason, contains('Applications'));
      expect(old.existsSync(), isTrue);
      expect(calls.any((c) => c.contains('detach')), isTrue);
    });

    test('an app it did not install is left alone', () async {
      final s = mac();
      final other = File(p.join(applications, 'Foo.app', 'Contents', 'old'))
        ..createSync(recursive: true);

      s.start(request(download('a.dmg'), InstallerType.macApp));
      await finished(s, 'a');

      expect(s.of('a')!.failure!.reason, contains('already in Applications'));
      expect(other.existsSync(), isTrue);
      expect(calls.map((c) => c.first), isNot(contains('ditto')));
    });

    test('a copy stranded by a crash is put back first', () async {
      final s = mac(copyCode: 1);
      final target = p.join(applications, 'Foo.app');
      File(
        p.join('$target.old', 'Contents', 'old'),
      ).createSync(recursive: true);

      s.start(request(download('a.dmg'), InstallerType.macApp, folder: target));
      await finished(s, 'a');

      expect(File(p.join(target, 'Contents', 'old')).existsSync(), isTrue);
    });

    test('a volume that stays mounted is not deleted through', () async {
      final s = mac(detachCode: 1);
      final target = p.join(applications, 'Foo.app');

      s.start(request(download('a.dmg'), InstallerType.macApp, folder: target));
      await finished(s, 'a');

      expect(s.of('a')!.status, InstallStatus.done);
      expect(
        Directory(p.join(dir.path, 'project')).listSync(),
        isNotEmpty,
        reason: 'the staging folder holding the mount stays',
      );
    });

    test('a running app is never replaced', () async {
      final target = p.join(applications, 'Foo.app');
      final s = mac(running: '${p.join(target, 'Contents', 'MacOS', 'Foo')}\n');

      s.start(request(download('a.dmg'), InstallerType.macApp));
      await finished(s, 'a');

      expect(s.of('a')!.failure!.reason, 'Close Foo to continue.');
    });

    test('a dmg with no app in it says so', () async {
      final s = mac(hasApp: false);

      s.start(request(download('a.dmg'), InstallerType.macApp));
      await finished(s, 'a');

      expect(s.of('a')!.failure!.reason, contains('no app'));
    });

    test('system_profiler output becomes programs', () {
      final found = parseMacApps(
        '{"SPApplicationsDataType":[{"_name":"Foo","version":"1.2",'
        '"path":"/Applications/Foo.app"},{"_name":"Bar"}]}',
      );

      expect(found.map((x) => x.name), ['Foo', 'Bar']);
      expect(found.first.version, '1.2');
      expect(found.first.folder, '/Applications/Foo.app');
      expect(parseMacApps('not json'), isEmpty);
    });
  });

  group('Android', () {
    final calls = <String>[];

    setUp(calls.clear);

    InstallService android({bool allowed = true, bool blocked = false}) =>
        InstallService(
          os: 'android',
          android: (method, [argument]) async {
            calls.add(method);
            if (blocked) throw PlatformException(code: 'no');
            return method == 'canInstall' ? allowed : null;
          },
        );

    String download(String name) =>
        (File(p.join(dir.path, name))..writeAsStringSync('x')).path;

    InstallRequest apk() => InstallRequest(
      projectId: 'a',
      projectName: 'Foo',
      file: download('a.apk'),
      tag: 'v2',
      folder: dir.path,
      kind: AppKind.installer,
      type: InstallerType.apk,
    );

    Future<void> asked(InstallService s) =>
        until(() => s.of('a')!.status == InstallStatus.unsure);

    test('an apk is an installer; split packages are refused', () async {
      final s = android();

      final found = await s.inspect(download('a.apk'));

      expect(found.type, InstallerType.apk);
      expect(found.canRunSilently, isFalse);
      for (final name in ['a.apks', 'a.xapk']) {
        await expectLater(
          s.inspect(download(name)),
          throwsA(isA<InstallFailure>()),
        );
      }
    });

    test('Android gives no result, so the user is asked', () async {
      InstalledApp? installed;
      final s = android()..onInstalled = (_, a) => installed = a;

      s.start(apk());
      await asked(s);

      expect(calls, ['canInstall', 'install']);
      expect(installed, isNull);
      s.answer('a', installed: true);
      expect(installed!.version, 'v2');
    });

    test('closing the sheet on the question lets others run', () async {
      final s = android();

      s.start(apk());
      await asked(s);
      s.dismiss('a');

      expect(s.of('a'), isNull);
    });

    test('no permission opens its setting and installs nothing', () async {
      final s = android(allowed: false);

      s.start(apk());
      await finished(s, 'a');

      expect(calls, ['canInstall', 'allowInstalls']);
      expect(s.of('a')!.failure!.reason, contains('Allow'));
    });

    test('a refused handoff fails instead of hanging', () async {
      final s = android(blocked: true);

      s.start(apk());
      await finished(s, 'a');

      expect(s.of('a')!.status, InstallStatus.failed);
    });

    test('with no sheet to ask on, nothing is recorded', () async {
      InstalledApp? installed;
      final s = android()..onInstalled = (_, a) => installed = a;

      s.start(apk(), watched: false);
      await finished(s, 'a');

      expect(s.of('a')!.status, InstallStatus.failed);
      expect(installed, isNull);
    });
  });

  group('installers', () {
    InstallRequest installer({String id = 'a', bool silent = false}) =>
        InstallRequest(
          projectId: id,
          projectName: 'Foo',
          file: p.join(dir.path, 'foo-setup.exe'),
          tag: 'v2',
          folder: dir.path,
          kind: AppKind.installer,
          type: InstallerType.inno,
          silent: silent,
        );

    const entry = 'HKEY_LOCAL\n    DisplayName    REG_SZ    ';

    test('links what the installer added, even under another name', () async {
      var ran = false;
      InstalledApp? installed;
      final s = InstallService(
        os: 'windows',
        run: (exe, args, {environment}) async {
          if (exe.endsWith('reg.exe')) {
            final listed = ran && args[1].startsWith('HKCU');
            return _result(0, listed ? '${entry}Totally Different\n' : '');
          }
          ran = true;
          return _result(0);
        },
      )..onInstalled = (_, a) => installed = a;

      s.start(installer());
      await finished(s, 'a');

      expect(installed!.systemName, 'Totally Different');
      expect(installed!.version, 'v2');
    });

    test('silent adds the switches for its type, only when asked', () async {
      final args = <String?>[];
      final s = InstallService(
        os: 'windows',
        run: (exe, _, {environment}) async {
          if (!exe.endsWith('reg.exe')) args.add(environment?['RU_ARGS']);
          return _result(0, exe.endsWith('reg.exe') ? '${entry}Foo\n' : '');
        },
      );

      s.start(installer());
      await finished(s, 'a');
      s.dismiss('a');
      s.start(installer(silent: true));
      await finished(s, 'a');

      expect(args, ['', contains('/VERYSILENT')]);
    });

    test('refusing the prompt reads as cancelled', () async {
      final s = InstallService(
        os: 'windows',
        run: (exe, _, {environment}) async =>
            exe.endsWith('reg.exe') ? _result(0) : _result(1223),
      );

      s.start(installer());
      await finished(s, 'a');

      expect(s.of('a')!.failure!.reason, 'The install was cancelled.');
    });

    test('an error exit keeps the code for Copy details', () async {
      final s = InstallService(
        os: 'windows',
        run: (exe, _, {environment}) async =>
            exe.endsWith('reg.exe') ? _result(0) : _result(4),
      );

      s.start(installer());
      await finished(s, 'a');

      expect(s.of('a')!.failure!.details, contains('4'));
    });

    test('each installer type has its own cancel codes', () async {
      for (final (type, code, reason) in [
        (InstallerType.inno, 2, 'The install was cancelled.'),
        (InstallerType.inno, 5, 'The install was cancelled.'),
        (InstallerType.nsis, 1, 'The install was cancelled.'),
        (InstallerType.msi, 5, 'The installer exited with an error.'),
        (InstallerType.msi, 9001, "The installer couldn't start."),
      ]) {
        final s = InstallService(
          os: 'windows',
          run: (exe, _, {environment}) async =>
              exe.endsWith('reg.exe') ? _result(0) : _result(code),
        );
        s.start(
          InstallRequest(
            projectId: 'a',
            projectName: 'Foo',
            file: p.join(dir.path, 'foo.exe'),
            tag: 'v2',
            folder: dir.path,
            kind: AppKind.installer,
            type: type,
          ),
        );
        await finished(s, 'a');
        expect(s.of('a')!.failure!.reason, reason, reason: '$type $code');
      }
    });

    test('a restart under way counts as installed', () async {
      final s = InstallService(
        os: 'windows',
        run: (exe, _, {environment}) async => exe.endsWith('reg.exe')
            ? _result(0, '${entry}Foo\n')
            : _result(1641),
      );
      s.start(installer());
      await finished(s, 'a');
      expect(s.of('a')!.status, InstallStatus.done);
    });

    test(
      'a shared install folder does not block the update',
      () async {
        var checkedRunning = false;
        final s = InstallService(
          os: 'windows',
          run: (exe, args, {environment}) async {
            if (exe.endsWith('reg.exe')) {
              return _result(
                0,
                args[1].startsWith('HKCU')
                    ? '${entry}Foo\n    InstallLocation    REG_SZ    C:\\Apps\n'
                          '\n${entry}Bar\n    InstallLocation    REG_SZ    C:\\Apps\\Bar\n'
                    : '',
              );
            }
            if (args.last.contains('Win32_Process')) checkedRunning = true;
            return _result(0);
          },
        );
        s.start(
          InstallRequest(
            projectId: 'a',
            projectName: 'Foo',
            file: p.join(dir.path, 'foo-setup.exe'),
            tag: 'v2',
            folder: dir.path,
            kind: AppKind.installer,
            type: InstallerType.inno,
            previous: const InstalledApp(
              kind: AppKind.installer,
              version: 'v1',
              systemName: 'Foo',
              folder: r'C:\Apps',
            ),
          ),
        );
        await finished(s, 'a');
        expect(s.of('a')!.status, InstallStatus.done);
        expect(checkedRunning, isFalse);
        // Registry folders like C:\Apps only nest under Windows path rules.
      },
      skip: Platform.isWindows ? null : 'compares Windows registry paths',
    );

    test('a tool that stops answering fails instead of hanging', () async {
      final s = InstallService(
        os: 'windows',
        timeout: (_, _) => const Duration(milliseconds: 20),
        run: (exe, _, {environment}) => exe.endsWith('reg.exe')
            ? Future.value(_result(0))
            : Completer<ProcessResult>().future,
      );
      s.start(installer());
      await finished(s, 'a');
      expect(s.of('a')!.failure!.reason, contains('stopped answering'));
    });

    test('nothing in the system list means asking the user', () async {
      InstalledApp? installed;
      final s = InstallService(
        os: 'windows',
        run: (_, _, {environment}) async => _result(0),
      )..onInstalled = (_, a) => installed = a;

      s.start(installer());
      await until(() => s.of('a')!.status == InstallStatus.unsure);
      expect(s.of('a')!.status, InstallStatus.unsure);

      s.answer('a', installed: true);
      expect(installed!.version, 'v2');
    });

    // A job left running would hold up every installer after it.
    test('an unexpected error fails the job, it does not hang it', () async {
      final s = InstallService(
        os: 'windows',
        run: (_, _, {environment}) async => throw StateError('boom'),
      );

      s.start(installer());
      await finished(s, 'a');

      expect(s.of('a')!.status, InstallStatus.failed);
      expect(s.of('a')!.failure!.details, contains('boom'));
    });

    test("a project's own name is never counted as a helper", () {
      expect(
        guessExecutable(['bin/updater.exe', 'tool.exe'], 'updater'),
        'bin/updater.exe',
      );
    });

    test('a lone AppImage takes over from the last whatever its name', () {
      expect(renamedAppImage(['Foo-1.2.AppImage'], 'Foo-1.1.AppImage'), isTrue);
      expect(renamedAppImage(['Foo-1.2.AppImage'], 'foo.appimage'), isTrue);
      expect(
        renamedAppImage(['a.AppImage', 'b.AppImage'], 'a.AppImage'),
        isFalse,
      );
      expect(renamedAppImage(['bin/foo'], 'Foo-1.1.AppImage'), isFalse);
      expect(renamedAppImage(['Foo-1.2.AppImage'], 'bin/foo'), isFalse);
      expect(renamedAppImage(['Foo-1.2.AppImage'], null), isFalse);
    });

    test('a program is named after a project by whole words only', () {
      expect(namedAfter('Foo Desktop', 'foo'), isTrue);
      expect(namedAfter('FooApp', 'foo-app'), isTrue);
      expect(namedAfter('Foo App Tools', 'foo-app'), isTrue);
      expect(namedAfter('Google Chrome', 'go'), isFalse);
      expect(namedAfter('My Foo Tools', 'foo'), isFalse);
      expect(namedAfter('Foo', ''), isFalse);
    });

    test('a reinstall that changes nothing keeps the linked program', () async {
      InstalledApp? installed;
      final s = InstallService(
        os: 'windows',
        run: (exe, args, {environment}) async => _result(
          0,
          exe.endsWith('reg.exe') && args[1].startsWith('HKCU')
              ? '${entry}Microsoft Foo\n'
              : '',
        ),
      )..onInstalled = (_, a) => installed = a;

      s.start(
        InstallRequest(
          projectId: 'a',
          projectName: 'Foo',
          file: p.join(dir.path, 'foo-setup.exe'),
          tag: 'v2',
          folder: dir.path,
          kind: AppKind.installer,
          type: InstallerType.inno,
          previous: const InstalledApp(
            kind: AppKind.installer,
            version: 'v1',
            systemName: 'Microsoft Foo',
          ),
        ),
      );
      await finished(s, 'a');

      expect(installed?.systemName, 'Microsoft Foo');
    });

    test(
      'an unchanged list links only a program named like the project',
      () async {
        for (final (listed, linked) in [
          ('Foo Desktop', true),
          ('My Foo Tools', false),
        ]) {
          InstalledApp? installed;
          final s = InstallService(
            os: 'windows',
            run: (exe, args, {environment}) async => _result(
              0,
              exe.endsWith('reg.exe') && args[1].startsWith('HKCU')
                  ? '$entry$listed\n'
                  : '',
            ),
          )..onInstalled = (_, a) => installed = a;

          s.start(installer());
          await until(() {
            final status = s.of('a')!.status;
            return status == InstallStatus.done ||
                status == InstallStatus.unsure;
          });

          expect(
            s.of('a')!.status,
            linked ? InstallStatus.done : InstallStatus.unsure,
            reason: listed,
          );
          expect(installed?.systemName, linked ? listed : null, reason: listed);
        }
      },
    );

    test('installers wait their turn; portable apps do not', () async {
      final release = Completer<void>();
      final started = <String>[];
      final s = InstallService(
        os: 'windows',
        run: system((_, environment) async {
          final file = environment?['RU_FILE'];
          if (file != null) {
            started.add(file);
            await release.future;
          }
          return _result(0, '');
        }),
      );

      s.start(installer());
      s.start(installer(id: 'b'));
      s.start(portable(await archive('a', {'bin/foo.exe': 'one'}), id: 'c'));
      await finished(s, 'c');

      expect(s.of('c')!.status, InstallStatus.done);
      expect(s.of('b')!.status, InstallStatus.queued);
      expect(started, hasLength(1));
      release.complete();
    });
  });
}

/// Windows' own tar: Git's on the PATH reads `C:` in a path as a remote host.
String get _tar => Platform.isWindows
    ? p.join(Platform.environment['SystemRoot']!, 'System32', 'tar.exe')
    : 'tar';
