import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/repo_ref.dart';

void main() {
  test('shared text gives up its links and drops the words around them', () {
    expect(
      sharedLinks(
        'Check out acme/pixelforge and/or this: '
        '(https://github.com/acme/pixelforge/releases/tag/v1). '
        'Also gitlab.com/tern/quickgrep, README.md https://github.com/acme',
      ),
      [
        'https://github.com/acme/pixelforge/releases/tag/v1',
        'gitlab.com/tern/quickgrep',
        'https://github.com/acme',
      ],
    );
    expect(
      sharedLinks(
        '[forge](https://github.com/acme/pixelforge) '
        'Title:https://github.com/acme/pixelforge “https://codeberg.org/a/b”',
      ),
      ['https://github.com/acme/pixelforge', 'https://codeberg.org/a/b'],
    );
    expect(sharedLinks('just words, e.g. and/or https://github.com'), isEmpty);
  });

  test('full links, extra paths and shorthand', () {
    const pf = RepoRef(Host.github, 'nova-labs', 'pixelforge');
    for (final link in [
      'https://github.com/nova-labs/pixelforge',
      'github.com/nova-labs/pixelforge/releases/tag/v1',
      'https://github.com/nova-labs/pixelforge/pull/5',
      'https://github.com/nova-labs/pixelforge/discussions',
      'https://www.github.com/nova-labs/pixelforge/',
      'nova-labs/pixelforge',
    ]) {
      expect(parseRepoRef(link), pf, reason: link);
    }
    expect(
      parseRepoRef('https://codeberg.org/fern/droidshelf.git'),
      const RepoRef(Host.codeberg, 'fern', 'droidshelf'),
    );
  });

  test('an owner named like a page is still a repo', () {
    expect(
      parseRepoRef('https://github.com/acme/checkout'),
      const RepoRef(Host.github, 'acme', 'checkout'),
    );
  });

  test('GitLab keeps subgroups and stops at /-/ or an old page name', () {
    const qg = RepoRef(Host.gitlab, 'tern/tools', 'quickgrep');
    expect(
      parseRepoRef('https://gitlab.com/tern/tools/quickgrep/-/releases'),
      qg,
    );
    expect(parseRepoRef('https://gitlab.com/tern/tools/quickgrep/tags'), qg);
  });

  test('an unknown domain is a self-hosted Forgejo repo, never a group', () {
    const orchard = RepoRef(
      Host.forgejo,
      'fern-lab',
      'orchard',
      server: 'git.fern-lab.dev',
    );
    expect(
      parseRepoRef('https://git.fern-lab.dev/fern-lab/orchard/releases'),
      orchard,
    );
    // Saved project ids: changing this format orphans saved projects.
    expect(orchard.id, 'forgejo:git.fern-lab.dev/fern-lab/orchard');
    expect(
      orchard,
      isNot(
        const RepoRef(Host.forgejo, 'fern-lab', 'orchard', server: 'x.dev'),
      ),
    );
    expect(
      parseRepoRef('https://git.example.org:3000/a/b')?.server,
      'git.example.org:3000',
    );
    expect(
      parseRepoRef('https://www.git.fern-lab.dev/fern-lab/orchard'),
      orchard,
    );
    // Only a leading www. goes.
    expect(
      parseRepoRef('https://mywww.example.dev/a/b')?.server,
      'mywww.example.dev',
    );
    // Without `://` an unknown domain is prose, not a link.
    expect(parseRepoRef('git.fern-lab.dev/fern-lab/orchard'), isNull);
    expect(parseGroupRef('https://git.fern-lab.dev/fern-lab'), isNull);
  });

  test('non-repository input is rejected', () {
    for (final bad in [
      '',
      'notalink',
      'https://github.com/only-owner',
      'github.com/nova-labs',
      'gitlab.com/group',
    ]) {
      expect(parseRepoRef(bad), isNull, reason: bad);
    }
  });

  test('group links, and repo links are not groups', () {
    void group(String link, Host host, String name, {bool stars = false}) {
      final g = parseGroupRef(link);
      expect(g?.host, host, reason: link);
      expect(g?.name, name, reason: link);
      expect(g?.stars, stars, reason: link);
    }

    group('https://github.com/acme', Host.github, 'acme');
    group('github.com/acme/', Host.github, 'acme');
    group('https://github.com/orgs/acme/repositories', Host.github, 'acme');
    group(
      'https://github.com/acme?tab=stars',
      Host.github,
      'acme',
      stars: true,
    );
    group('https://codeberg.org/fern', Host.codeberg, 'fern');
    group('https://gitlab.com/acme', Host.gitlab, 'acme');
    group('https://gitlab.com/groups/acme/tools', Host.gitlab, 'acme/tools');
    group(
      'https://gitlab.com/groups/acme/tools/-/shared',
      Host.gitlab,
      'acme/tools',
    );

    for (final notGroup in [
      'https://github.com/acme/repo',
      'https://gitlab.com/acme/repo',
      'acme/repo',
      'acme',
      'https://example.com/acme',
      'https://github.com/',
    ]) {
      expect(parseGroupRef(notGroup), isNull, reason: notGroup);
    }
  });

  test('a star list link is a group, never the repo stars/owner', () {
    final g = parseGroupRef('https://github.com/stars/fern/lists/emu-android');
    expect(g?.host, Host.github);
    expect(g?.name, 'fern');
    expect(g?.list, 'emu-android');
    // Someone's stars, not a repo called stars/acme.
    final stars = parseGroupRef('https://github.com/stars/acme');
    expect((stars?.name, stars?.stars), ('acme', true));
  });

  test('a link with characters no repo name has is not a repo', () {
    expect(parseRepoRef('https://github.com/a%20b/app'), isNull);
    expect(parseRepoRef('https://gitlab.com/group/<x>'), isNull);
    expect(parseRepoRef('https://codeberg.org/a/b%2Fc'), isNull);
  });

  test('a project link parses back to the same repository', () {
    for (final ref in const [
      RepoRef(Host.github, 'nova-labs', 'pixelforge'),
      RepoRef(Host.gitlab, 'group/subgroup', 'app'),
      RepoRef(Host.codeberg, 'fern', 'droidshelf'),
      RepoRef(Host.forgejo, 'fern-lab', 'orchard', server: 'git.fern-lab.dev'),
    ]) {
      final p = Project(
        id: ref.id,
        host: ref.host,
        server: ref.server,
        owner: ref.owner,
        name: ref.name,
        stars: 0,
        state: ProjectState.upToDate,
      );
      expect(parseRepoRef(repoUrl(p)), ref);
    }
  });
}
