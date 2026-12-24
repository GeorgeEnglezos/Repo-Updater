import '../models/project.dart';
import 'format.dart';

/// A button on a notification, or the tap on its body.
enum NoteAction {
  open('Open'),
  download('Download'),
  skip('Skip this release'),
  install('Install'),
  openFolder('Open folder'),
  openUpdates('Open Updates'),
  updateInstalled('Update installed'),
  retry('Retry'),
  details('Details'),
  fixSettings('Fix in Settings'),
  openSettings('Settings');

  const NoteAction(this.label);
  final String label;
}

/// Android's notification channels.
enum NoteChannel {
  updates('Updates'),
  downloads('Downloads and installs'),
  problems('Problems');

  const NoteChannel(this.label);
  final String label;
}

/// One system notification.
class Note {
  const Note(
    this.title,
    this.body,
    this.channel,
    this.actions, {
    this.projectId,
    this.tag,
  });

  final String title;
  final String body;
  final NoteChannel channel;
  final List<NoteAction> actions;
  final String? projectId;

  /// The release this announces, which may be superseded by the time it's
  /// tapped.
  final String? tag;
}

Note updateNote(
  Project p, {
  required DateTime now,
  required bool canDownload,
  String? newer,
}) {
  final release = p.latestRelease!;
  final current = p.installedVersion ?? p.seenVersion;
  return Note(
    '${p.name} ${release.tag} is ready',
    [
      'Out for ${formatDuration(now.difference(release.publishedAt))}.',
      if (current != null) 'You have $current.',
      ?newer,
    ].join(' '),
    NoteChannel.updates,
    [if (canDownload) NoteAction.download, NoteAction.skip, NoteAction.open],
    projectId: p.id,
    tag: release.tag,
  );
}

/// [installed] is how many projects the Update installed button would touch.
Note digestNote(List<Project> ready, {required int installed}) {
  final names = ready.take(3).map((p) => p.name);
  final more = ready.length - names.length;
  return Note(
    '${ready.length} updates ready',
    switch (installed) {
      0 => [...names, if (more > 0) '+$more'].join(', '),
      1 => 'Do you want to update the installed one?',
      _ => 'Do you want to update the $installed installed ones?',
    },
    NoteChannel.updates,
    [NoteAction.openUpdates, if (installed > 0) NoteAction.updateInstalled],
  );
}

Note downloadedNote(
  Project p,
  String tag, {
  required int sizeBytes,
  required String folder,
  required bool canInstall,
}) => Note(
  '${p.name} $tag downloaded',
  '${formatSize(sizeBytes)} saved to $folder.',
  NoteChannel.downloads,
  [if (canInstall) NoteAction.install, NoteAction.openFolder],
  projectId: p.id,
);

Note installedNote(
  String name,
  String tag,
  String id, {
  required bool update,
}) => Note(
  update ? '$name updated to $tag' : '$name $tag installed',
  "Open it to see what's new.",
  NoteChannel.downloads,
  const [NoteAction.open],
  projectId: id,
);

Note problemNote(String title, String body, String id, {bool retry = false}) =>
    Note(title, body, NoteChannel.problems, [
      if (retry) NoteAction.retry,
      NoteAction.details,
    ], projectId: id);

/// What signing out, or a token that stopped working, means for checks.
const signedOutNote = 'Checks continue signed out, with a lower rate limit.';

Note accountNote(Host host) => Note(
  '${hostName(host)} token expired',
  signedOutNote,
  NoteChannel.problems,
  const [NoteAction.fixSettings],
);
