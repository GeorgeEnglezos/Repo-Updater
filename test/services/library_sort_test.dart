import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/library_sort.dart';
import 'package:repo_updater/services/links.dart';
import 'package:repo_updater/services/settings.dart';

import '../fixtures.dart';

void main() {
  final projects = [
    fixtureProject('beta', release: rel('v1', const Duration(days: 9))),
    fixtureProject('Gamma', state: ProjectState.updateAvailable),
    fixtureProject('alpha', release: rel('v1', const Duration(days: 1))),
  ];
  List<String> names(LibrarySort sort) => [
    for (final p in sortProjects(projects, sort)) p.name,
  ];

  test('each sort puts the library in its own order', () {
    expect(names(LibrarySort.added), ['beta', 'Gamma', 'alpha']);
    expect(names(LibrarySort.name), ['alpha', 'beta', 'Gamma']);
    // No release goes last.
    expect(names(LibrarySort.release), ['alpha', 'beta', 'Gamma']);
    expect(names(LibrarySort.status), ['Gamma', 'alpha', 'beta']);
  });

  test('the sort is saved', () {
    const s = Settings(sort: LibrarySort.status);
    expect(Settings.fromJson(s.toJson()).sort, LibrarySort.status);
  });

  test('a relative link points into the repository', () {
    const repo = 'https://github.com/acme/app';
    expect(linkTarget(repo, 'docs/guide.md'), '$repo/blob/HEAD/docs/guide.md');
    expect(linkTarget(repo, '#install'), '$repo#install');
    expect(linkTarget(repo, 'https://x.dev/a'), 'https://x.dev/a');
  });
}
