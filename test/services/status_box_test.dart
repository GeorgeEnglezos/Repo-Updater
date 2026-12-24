import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/status_box.dart';

import '../fixtures.dart';

StatusBox boxFor(Project p) => statusBox(
  AppState(
    initial: LibraryData(projects: [p]),
    checkerFor: (_) => throw StateError('not used'),
  ),
  p,
  fixedNow,
);

const _asking = InstalledApp(
  kind: AppKind.installer,
  version: 'v2',
  candidates: [
    InstalledProgram(name: 'App'),
    InstalledProgram(name: 'Runtime'),
  ],
);

String text(StatusBox box) => box.line.map((piece) => piece.$1).join();

void main() {
  final old = rel('v2', const Duration(days: 9));

  test('an update shows both versions and offers the new files', () {
    final box = boxFor(
      fixtureProject(
        'app',
        state: ProjectState.updateAvailable,
        release: old,
        installed: 'v1',
      ),
    );
    expect(text(box), 'v1  →  v2');
    expect(box.line.last, ('v2', true), reason: 'the new version stands out');
    expect(box.pick, isNotNull);
    expect(box.early, isNull);
  });

  test('an installed app on the latest release offers its folder only', () {
    final box = boxFor(fixtureProject('app', release: old, installed: 'v2'));
    expect(text(box), 'Installed · Up to date · v2');
    expect(box.pick, isNull);
  });

  test('an app waiting to be linked is only called installed', () {
    final p = fixtureProject('app', release: old);
    final box = boxFor(p.copyWith(app: _asking));
    expect(text(box), 'Installed v2');
  });

  test('a release still waiting can be installed early', () {
    final fresh = rel('v2', const Duration(hours: 1));
    final box = boxFor(
      fixtureProject(
        'app',
        state: ProjectState.maturing,
        release: fresh,
        installed: 'v1',
      ),
    );
    expect(box.early, fresh);
    expect(box.install, isNull, reason: 'the early button replaces Install');
    expect(text(box), startsWith('v1 installed. v2 ready in '));
  });

  test('a download-only project is never offered an early install', () {
    final box = boxFor(
      fixtureProject(
        'app',
        state: ProjectState.maturing,
        release: rel('v2', const Duration(hours: 1)),
        installed: 'v1',
      ).copyWith(downloadOnly: true),
    );
    expect(box.early, isNull);
  });

  test('nothing downloaded yet offers the latest files', () {
    final box = boxFor(fixtureProject('app', release: old));
    expect(text(box), 'Not downloaded · latest v2');
    expect(box.pick, isNotNull);
  });

  test('no release says so and offers nothing', () {
    final box = boxFor(fixtureProject('app'));
    expect(text(box), 'No releases yet');
    expect(box.pick, isNull);
    expect(box.folder, isNull);
  });
}
