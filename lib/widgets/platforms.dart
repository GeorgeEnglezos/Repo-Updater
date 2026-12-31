import 'package:flutter/widgets.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../models/project.dart';
import '../services/asset_picker.dart';
import '../theme/ui_tokens.dart';

/// Display names of the OS ids from `releaseOses`, in the same order.
const osLabels = {
  Os.windows: 'Windows',
  Os.linux: 'Linux',
  Os.macos: 'macOS',
  Os.android: 'Android',
  Os.ios: 'iOS',
};

/// [chosen] with [os] ticked or not, in [osLabels] order.
List<String> withPlatform(List<String> chosen, String os, bool on) => [
  for (final o in osLabels.keys)
    if (o == os ? on : chosen.contains(o)) o,
];

/// The platforms [p]'s latest release has files for, a file that names none
/// counting for each one it could be for. Empty when the release doesn't say.
List<String> _platformsOf(Project p) {
  final named = releaseOses(p.latestRelease);
  if (named.isEmpty) return const [];
  final assets = p.latestRelease!.assets;
  return [
    for (final os in osLabels.keys)
      if (named.contains(os) ||
          pickAsset(assets, targetFor(os)).candidates.isNotEmpty)
        os,
  ];
}

/// The platforms to choose from for [ps]: those they have files for, and any
/// already ticked by hand. All of them while a project doesn't say.
List<String> offeredPlatforms(List<Project> ps) {
  final found = [...ps.map(_platformsOf)];
  if (found.any((oses) => oses.isEmpty)) return [...osLabels.keys];
  final offered = {
    for (final oses in found) ...oses,
    for (final p in ps) ...?p.platforms,
  };
  return [...osLabels.keys.where(offered.contains)];
}

/// What is ticked when [p] stops following the default, which downloads for
/// [now]: only platforms it has files for, when it is known to have any.
List<String> startingPlatforms(Project p, List<String> now) {
  final has = _platformsOf(p);
  if (has.isEmpty) return now;
  final both = [...has.where(now.contains)];
  return both.isEmpty ? has : both;
}

/// Brand icons for the same OS ids. Material has no Linux icon.
const osIcons = {
  Os.windows: FontAwesomeIcons.windows,
  Os.linux: FontAwesomeIcons.linux,
  Os.macos: FontAwesomeIcons.apple,
  Os.android: FontAwesomeIcons.android,
  Os.ios: FontAwesomeIcons.appStoreIos,
};

/// A brand icon per host. Codeberg has none of its own there, and runs Forgejo.
const hostIcons = {
  Host.github: FontAwesomeIcons.github,
  Host.gitlab: FontAwesomeIcons.gitlab,
  Host.codeberg: FontAwesomeIcons.forgejo,
  Host.forgejo: FontAwesomeIcons.forgejo,
};

/// An icon for each of [oses], as large as the text around it.
class OsIcons extends StatelessWidget {
  const OsIcons(this.oses, {super.key, this.color});

  final Iterable<String> oses;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.textScalerOf(context).scale(UiSize.iconSmall);
    return Wrap(
      spacing: UiSpace.xs,
      runSpacing: UiSpace.xs,
      children: [
        for (final os in oses)
          FaIcon(
            osIcons[os],
            key: ValueKey('os-$os'),
            size: size,
            color: color ?? context.ui.foreground,
          ),
      ],
    );
  }
}

/// Whether [os] is the only one ticked. One always stays ticked, so that
/// one can't be unticked.
bool isLastPlatform(List<String> chosen, String os) =>
    chosen.contains(os) && chosen.length == 1;
