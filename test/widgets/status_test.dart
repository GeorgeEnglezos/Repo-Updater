import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/hosts.dart';
import 'package:repo_updater/services/status_box.dart';
import 'package:repo_updater/theme/ui_tokens.dart';
import 'package:repo_updater/widgets/status.dart';

import '../fixtures.dart';

String label(Project p, {HostError? error}) => displayStatus(
  p,
  error,
  UiTokens.oled,
  now: fixedNow,
  window: const Duration(hours: 24),
).$1;

Release pre(String tag, Duration age) =>
    Release(tag: tag, publishedAt: fixedNow.subtract(age), isPrerelease: true);

void main() {
  test('a pre-release update reads as a plain Update', () {
    final p = fixtureProject(
      'a',
      state: ProjectState.updateAvailable,
      release: pre('b163', const Duration(days: 2)),
    );
    expect(label(p), 'Update');
  });

  test('a stable update carries no flag', () {
    final p = fixtureProject(
      'a',
      state: ProjectState.updateAvailable,
      release: rel('v2', const Duration(days: 2)),
    );
    expect(label(p), 'Update');
  });

  test(
    'a repo with only pre-releases says so instead of "No releases yet"',
    () {
      final only = fixtureProject(
        'a',
        state: ProjectState.noReleases,
        release: pre('b1', const Duration(days: 1)),
      );
      expect(label(only), 'Only pre-releases');
      expect(
        label(fixtureProject('b', state: ProjectState.noReleases)),
        noReleasesYet,
      );
    },
  );

  test('only a project never checked says it was not', () {
    const state = ProjectState.checking;
    expect(label(fixtureProject('a', state: state)), 'Not checked yet');
    final known = rel('v1', const Duration(days: 9));
    expect(
      label(fixtureProject('a', state: state, release: known)),
      'Checking',
    );
  });

  test('a failed check that kept old data says it was not checked', () {
    final p = fixtureProject(
      'a',
      state: ProjectState.updateAvailable,
      release: rel('v2', const Duration(days: 2)),
    );
    expect(
      label(p, error: const HostError(HostErrorKind.network, 'x')),
      'Not checked: offline',
    );
    expect(
      label(p, error: const HostError(HostErrorKind.outage, 'x')),
      'Not checked: host down',
    );
    expect(
      label(p, error: const HostError(HostErrorKind.rateLimited, 'x')),
      'Not checked: rate limited',
    );
  });

  test('a status to wait on is neither the accent nor green', () {
    const t = UiTokens.oled;
    Color of(ProjectState state) => displayStatus(
      fixtureProject(
        'a',
        state: state,
        release: rel('v2', const Duration(days: 2)),
      ),
      null,
      t,
      now: fixedNow,
      window: const Duration(hours: 24),
    ).$2;
    for (final waiting in [ProjectState.maturing, ProjectState.checking]) {
      expect(of(waiting), isNot(anyOf(t.accent, t.success)));
    }
  });
}
