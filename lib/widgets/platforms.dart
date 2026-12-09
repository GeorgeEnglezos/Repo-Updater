import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../models/project.dart';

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

/// Brand icons for the same OS ids. Material has no Linux icon.
const osIcons = {
  Os.windows: FontAwesomeIcons.windows,
  Os.linux: FontAwesomeIcons.linux,
  Os.macos: FontAwesomeIcons.apple,
  Os.android: FontAwesomeIcons.android,
  Os.ios: FontAwesomeIcons.appStoreIos,
};

/// Whether [os] is the only one ticked. One always stays ticked, so that
/// one can't be unticked.
bool isLastPlatform(List<String> chosen, String os) =>
    chosen.contains(os) && chosen.length == 1;
