import 'package:path/path.dart' as path;

import '../models/project.dart';
import 'app_state.dart';
import 'asset_picker.dart';
import 'format.dart';
import 'maturity.dart';

const noReleasesYet = 'No releases yet';

/// A release still inside its wait: how long is left, or that the next check
/// will offer it.
String waitLabel(Duration left, String Function(Duration) format) =>
    left > Duration.zero ? 'Ready in ${format(left)}' : 'Ready at next check';

/// What a project's status box says and offers. Worked out here, apart from
/// the widget, so each case can be tested without building one.
class StatusBox {
  const StatusBox({
    required this.line,
    this.pick,
    this.early,
    this.earlyReady = false,
    this.extrasOnly = false,
    this.install,
    this.folder,
  });

  /// The version line in pieces: the text, and whether it stands out.
  final List<(String, bool)> line;

  /// The latest release's files, when they are on offer: for an update, or
  /// an app this one didn't install.
  final AssetPick? pick;

  /// A newer release still inside the wait time that can be installed now.
  final Release? early;

  /// [early]'s file is already in: install it, don't fetch it again.
  final bool earlyReady;

  /// The main file is in or has no file; other platforms' still aren't.
  final bool extrasOnly;

  /// The Install or Update button's label, when there is one.
  final String? install;

  /// Where the up to date app or download lives, to offer opening it.
  final String? folder;
}

StatusBox statusBox(AppState state, Project p, DateTime now) {
  final app = p.app;
  final installed = p.installedVersion;
  final release = p.latestRelease;
  final window = state.settings.window;
  // A newer release still inside the wait time, if there is one.
  final waiting = p.state == ProjectState.maturing
      ? release
      : state.waitingFor(p.id)?.release;
  final updating = app != null && p.state == ProjectState.updateAvailable;
  final have = app == null ? p.downloadedTag : null;
  final mainHave =
      have != null && release != null && !p.isNewer(release.tag, have);
  final missing = state.hasMissing(p);
  final haveLatest = mainHave && !missing;
  final early =
      app != null &&
          !updating &&
          !p.downloadOnly &&
          waiting != null &&
          p.isNewer(waiting.tag, installed)
      ? waiting
      : null;
  // Only a clean check says up to date; error, paused and the rest don't.
  final upToDate =
      app != null &&
      early == null &&
      const {ProjectState.installed, ProjectState.upToDate}.contains(p.state);
  String arrives(Release r) =>
      formatDuration(maturesIn(r, now: now, window: window));
  final line = switch (release) {
    final r? when updating => [
      ('$installed', false),
      ('  →  ', false),
      (r.tag, true),
    ],
    _ when early != null => [
      ('$installed installed. ', false),
      (early.tag, true),
      (' arrives in ${arrives(early)}', false),
    ],
    _ when upToDate => [('Installed · Up to date · $installed', false)],
    null => [
      (
        p.state == ProjectState.checking ? 'Not checked yet' : noReleasesYet,
        false,
      ),
    ],
    final r when haveLatest => [('Downloaded · Up to date · ${r.tag}', false)],
    final r when mainHave => [
      ('Downloaded ${r.tag} · other platforms missing', false),
    ],
    final r => [
      (
        app != null
            ? '$installed installed · latest '
            : have == null
            ? 'Not downloaded · latest '
            : 'Downloaded $have  →  ',
        false,
      ),
      (r.tag, true),
      if (waiting == r)
        (', offered in ${arrives(r)}', false)
      else if (waiting != null)
        ('. ${waiting.tag} arrives in ${arrives(waiting)}', false),
    ],
  };
  // Files are offered only for an update or an app this one didn't install.
  final pick = release != null && (updating || (app == null && !mainHave))
      ? state.pickFor(p)
      : null;
  final folder =
      app?.folder ??
      (p.downloadedFile == null ? null : path.dirname(p.downloadedFile!));
  return StatusBox(
    line: line,
    pick: pick,
    early: early,
    earlyReady: early != null && state.readyToInstall(p),
    extrasOnly: missing && pick?.asset == null && !(pick?.ambiguous ?? false),
    install: early == null ? state.installLabel(p) : null,
    folder: (upToDate || haveLatest) && folder != null && folder.isNotEmpty
        ? folder
        : null,
  );
}
