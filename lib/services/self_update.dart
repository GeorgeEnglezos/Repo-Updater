import '../models/project.dart';
import 'asset_picker.dart';
import 'repo_ref.dart';

/// Where Repo Updater's own releases are published.
const selfRepo = RepoRef(Host.github, 'GeorgeEnglezos', 'Repo-Updater');

String releasePage(Release r) =>
    'https://github.com/${selfRepo.owner}/${selfRepo.name}/releases/tag/${r.tag}';

/// The newest release above [current] that already has a file for [target],
/// or null. Pre-releases and tags that aren't a version like v1.2.0 never
/// count. CI uploads each platform's file as it finishes, so a release
/// without one yet waits until it has.
Release? newerRelease(String current, List<Release> releases, Target target) {
  var best = _version(current);
  if (best == null) return null;
  Release? found;
  for (final r in releases) {
    final v = _version(r.tag);
    if (r.isPrerelease || v == null || _compare(v, best!) <= 0) continue;
    if (pickAsset(r.assets, target).candidates.isEmpty) continue;
    best = v;
    found = r;
  }
  return found;
}

/// The same tag format CI accepts.
List<int>? _version(String s) {
  final m = RegExp(r'^v?(\d+)\.(\d+)\.(\d+)$').firstMatch(s.trim());
  return m == null ? null : [for (var i = 1; i <= 3; i++) int.parse(m[i]!)];
}

int _compare(List<int> a, List<int> b) {
  for (var i = 0; i < 3; i++) {
    if (a[i] != b[i]) return a[i] - b[i];
  }
  return 0;
}
