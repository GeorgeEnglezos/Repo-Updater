/// What a project's buttons and menus do, and the dialogs they ask with.
/// Kept apart from the menus so other widgets can use them without one.
library;

import 'package:flutter/material.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/asset_picker.dart';
import '../services/format.dart';
import '../services/installer.dart';
import '../services/links.dart';
import '../services/sideload.dart';
import '../theme/ui_tokens.dart';
import 'file_chooser.dart';
import 'install_dialog.dart';
import 'platforms.dart';

void say(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

Future<void> openFolderOrSay(BuildContext context, String folder) async {
  if (await openFolder(folder) || !context.mounted) return;
  say(context, "Couldn't open that folder.");
}

Future<void> openLink(BuildContext context, String url) async {
  if (await openWebLink(url) || !context.mounted) return;
  say(context, "Couldn't open that link.");
}

/// Downloads what [AppState.hasMissing] reports, asking first when several
/// main files fit equally.
Future<void> downloadLatest(
  BuildContext context,
  AppState state,
  Project p,
) async {
  final release = p.latestRelease!;
  final pick = state.pickFor(p);
  if (!pick.ambiguous || p.downloadedTag == release.tag) {
    return state.downloadMissing(p);
  }
  final asset = await chooseFile(context, p, release, pick);
  if (asset == null) return;
  // A resize can rebuild the row behind the dialog; the choice still stands.
  await state.rememberFile(p, release, asset, thenInstall: false);
}

/// Install or Update: opens the dialog, fetching the file first when Update
/// needs it.
Future<void> installLatest(
  BuildContext context,
  AppState state,
  Project p,
) async {
  if (!state.updateNeedsDownload(p)) {
    return showInstallDialog(context, state, p);
  }
  final release = p.latestRelease!;
  final pick = state.pickFor(p);
  return installFile(context, state, p, release, pick);
}

/// Fetches [release]'s file and opens its install, asking which when several
/// fit equally.
Future<void> installFile(
  BuildContext context,
  AppState state,
  Project p,
  Release release,
  AssetPick pick,
) async {
  if (pick.asset case final asset?) {
    return state.downloadThenInstall(p, release, asset);
  }
  final asset = await chooseFile(context, p, release, pick);
  if (asset == null) return;
  await state.rememberFile(p, release, asset, thenInstall: true);
}

/// The next step a phone card offers, or null. A running download or
/// install shows its own controls on the card instead.
Widget? cardAction(BuildContext context, AppState state, Project p) {
  final install = state.installs.of(p.id);
  if (state.downloads.of(p.id) != null ||
      (install != null && install.status != InstallStatus.done)) {
    return null;
  }
  if (state.errorFor(p.id) != null || p.state == ProjectState.error) {
    return OutlinedButton(
      onPressed: state.isChecking(p.id) ? null : () => state.checkOne(p.id),
      child: const Text('Retry'),
    );
  }
  final label = state.installLabel(p);
  if (label != null) {
    return FilledButton(
      onPressed: () => installLatest(context, state, p),
      child: Text(label),
    );
  }
  if (p.state == ProjectState.updateAvailable && state.hasMissing(p)) {
    return FilledButton(
      onPressed: () => downloadLatest(context, state, p),
      child: const Text('Download'),
    );
  }
  return null;
}

/// Installs each project's APK on the plugged-in phone in turn, then says
/// how each went in one message. Explains how to set adb up when it's missing.
Future<void> sendToPhone(BuildContext context, List<Project> ps) async {
  final messenger = ScaffoldMessenger.of(context)
    ..showSnackBar(
      SnackBar(
        content: Text(
          ps.length == 1
              ? 'Sending to your phone...'
              : 'Sending ${ps.length} apps to your phone...',
        ),
        duration: const Duration(minutes: 5),
      ),
    );
  final lines = <String>[];
  try {
    for (final p in ps) {
      final sent = await sideload(phoneApk(p)!);
      if (sent == null) {
        messenger.hideCurrentSnackBar();
        if (context.mounted) await _adbHelp(context);
        return;
      }
      lines.add(ps.length == 1 ? sent.message : '${p.name}: ${sent.message}');
      // The rest would fail the same way.
      if (!sent.reachedPhone) break;
    }
  } on Object catch (e) {
    // The busy message would otherwise stay for its five minutes.
    lines.add("Couldn't send to your phone: $e");
  }
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(lines.join('\n'))));
}

Future<void> _adbHelp(BuildContext context) => showDialog<void>(
  context: context,
  builder: (dialogContext) => AlertDialog(
    title: const Text('Set up sending to a phone'),
    content: const Text(
      "Repo Updater uses Android's adb tool to install on your phone.\n\n"
      '1. Install Android platform-tools and add its folder to your PATH, '
      'then restart Repo Updater.\n'
      '2. On the phone, turn on Developer options, then USB debugging.\n'
      '3. Plug the phone in by USB and allow this computer.',
    ),
    actions: [
      // Leaves the steps on screen, so it is not the button that finishes.
      OutlinedButton(
        onPressed: () => openWebLink(platformToolsUrl),
        child: const Text('Get platform-tools'),
      ),
      FilledButton(
        autofocus: true,
        onPressed: () => Navigator.pop(dialogContext),
        child: const Text('Close'),
      ),
    ],
  ),
);

/// What to delete along with projects leaving the library.
typedef RemoveChoice = ({bool files, bool app});

const RemoveChoice keepAll = (files: false, app: false);

/// Starts a sentence about [n] of the [all] projects a dialog is about.
String someOf(int n, int all) => all == 1
    ? 'It is'
    : n == 1
    ? '1 of them is'
    : '$n of them are';

/// How many of [ps] have a portable app that can be deleted with them.
int _appsToDelete(AppState state, List<Project> ps) =>
    ps.where((p) => !state.isInstalling(p) && state.ownApp(p) != null).length;

/// What to know and choose before [projects] leave the library, in every
/// dialog that removes some: installs that go on, then the offers to delete
/// their downloads and their portable apps.
class RemoveExtras extends StatelessWidget {
  const RemoveExtras({
    super.key,
    required this.state,
    required this.projects,
    required this.choice,
    required this.onChanged,
  });

  final AppState state;
  final List<Project> projects;
  final RemoveChoice choice;
  final ValueChanged<RemoveChoice> onChanged;

  @override
  Widget build(BuildContext context) {
    final one = projects.length == 1;
    final installing = projects.where(state.isInstalling).length;
    final withFiles = projects.any(
      (p) => !state.isInstalling(p) && state.hasFiles(p),
    );
    final apps = _appsToDelete(state, projects);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (installing > 0)
          Padding(
            padding: const EdgeInsets.only(top: UiSpace.sm),
            child: Text(
              '${someOf(installing, projects.length)} still being installed. '
              'That goes on, and '
              '${installing == 1 ? 'its files and app' : 'their files and apps'} '
              'stay.',
            ),
          ),
        if (withFiles)
          CheckboxListTile(
            key: const ValueKey('remove-files'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: choice.files,
            onChanged: (v) => onChanged((files: v ?? false, app: choice.app)),
            title: Text(
              one
                  ? 'Also delete its downloaded files'
                  : 'Also delete their downloaded files',
            ),
          ),
        if (apps > 0)
          CheckboxListTile(
            key: const ValueKey('remove-app'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: choice.app,
            onChanged: (v) => onChanged((files: choice.files, app: v ?? false)),
            title: Text(
              one
                  ? 'Also delete its installed app'
                  : apps == 1
                  ? 'Also delete the installed app'
                  : 'Also delete the $apps installed apps',
            ),
            subtitle: Text(
              apps == 1
                  ? 'With its shortcuts and backups. Saves inside the app '
                        'folder go too. It goes to the '
                        '${state.installs.binName}.'
                  : 'With their shortcuts and backups. Saves inside the app '
                        'folders go too. They go to the '
                        '${state.installs.binName}.',
            ),
          ),
      ],
    );
  }
}

/// Asks before [ps] leave the library, offering to delete their downloads
/// and their portable apps too. Null when cancelled.
Future<RemoveChoice?> confirmRemove(
  BuildContext context,
  AppState state,
  List<Project> ps,
) {
  final t = context.ui;
  final one = ps.length == 1;
  var choice = keepAll;
  return showDialog<RemoveChoice>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setState) => AlertDialog(
        scrollable: true,
        title: Text(
          one ? 'Remove ${ps.first.name}?' : 'Remove ${ps.length} projects?',
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${one ? 'It leaves' : 'They leave'} your library. Installed '
              'apps stay${_appsToDelete(state, ps) > 0 ? ' unless you delete them' : ''}.',
            ),
            RemoveExtras(
              state: state,
              projects: ps,
              choice: choice,
              onChanged: (c) => setState(() => choice = c),
            ),
          ],
        ),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          OutlinedButton(
            style: t.destructiveButton,
            onPressed: () => Navigator.pop(dialogContext, choice),
            child: const Text('Remove'),
          ),
        ],
      ),
    ),
  );
}

/// Gives each project in [changes] its new platforms (null: the default),
/// asking first when saved files would stop being tracked.
Future<void> setPlatformsOf(
  BuildContext context,
  AppState state,
  Map<Project, List<String>?> changes,
) => _changePlatforms(
  context,
  state,
  dropped: [
    for (final MapEntry(key: p, value: next) in changes.entries)
      ...state.droppedFiles(p, next),
  ],
  lost: {
    for (final MapEntry(key: p, value: next) in changes.entries)
      ...state
          .platformsFor(p)
          .where((os) => !(next ?? state.defaultPlatforms).contains(os)),
  },
  apply: (delete) async => [
    for (final MapEntry(key: p, value: next) in changes.entries)
      ...await state.setProjectPlatforms(p.id, next, deleteDropped: delete),
  ],
);

/// [setPlatformsOf] for the default platforms.
Future<void> setDefaultPlatforms(
  BuildContext context,
  AppState state,
  List<String> next,
) => _changePlatforms(
  context,
  state,
  dropped: state.droppedByDefault(next),
  lost: {...state.defaultPlatforms.where((os) => !next.contains(os))},
  apply: (delete) => state.setPlatforms(next, deleteDropped: delete),
);

Future<void> _changePlatforms(
  BuildContext context,
  AppState state, {
  required List<String> dropped,
  required Set<String> lost,
  required Future<List<String>> Function(bool delete) apply,
}) async {
  if (dropped.isEmpty) {
    await apply(false);
    return;
  }
  final n = dropped.length;
  final files = n == 1 ? 'file' : '$n files';
  var delete = false;
  final go = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setState) => AlertDialog(
        title: Text(
          'Stop downloading ${lost.map((os) => osLabels[os] ?? os).join(' and ')} '
          'files?',
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              n == 1
                  ? 'The saved file stays on disk unless you delete it.'
                  : 'The $n saved files stay on disk unless you delete them.',
            ),
            CheckboxListTile(
              key: const ValueKey('drop-files'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: delete,
              onChanged: (v) => setState(() => delete = v ?? false),
              title: Text('Also delete the saved $files'),
              subtitle: Text(
                '${n == 1 ? 'It goes' : 'They go'} to the '
                '${state.installs.binName}.',
              ),
            ),
          ],
        ),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Stop downloading'),
          ),
        ],
      ),
    ),
  );
  if (go != true) return;
  final failed = await apply(delete);
  if (failed.isNotEmpty && context.mounted) {
    say(context, _notDeleted(failed.length));
  }
}

String _notDeleted(int n) =>
    "${n == 1 ? "A file couldn't" : "$n files couldn't"} be deleted. "
    'A program may have ${n == 1 ? 'it' : 'them'} open.';

/// Removes [ps] as [choice] says, then tells [messenger] if anything stayed.
Future<void> removeAs(
  ScaffoldMessengerState messenger,
  AppState state,
  List<Project> ps,
  RemoveChoice choice,
) async {
  var failed = 0;
  for (final p in ps) {
    failed += (await state.remove(
      p.id,
      deleteFiles: choice.files,
      deleteApp: choice.app,
    )).length;
  }
  if (failed > 0) {
    messenger.showSnackBar(SnackBar(content: Text(_notDeleted(failed))));
  }
}

/// Offers to move the [AppState.misplaced] projects' files and apps into
/// the current layout, then says what stayed and how to retry.
Future<void> offerMove(BuildContext context, AppState state) async {
  final count = state.misplaced.length;
  if (count == 0) return;
  final where = state.settings.groupByFolder
      ? '<download folder>/<library folder>/<project>'
      : '<download folder>/<project>';
  final move = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Move downloaded files?'),
      content: Text(
        '${plural(count, 'project has', 'projects have')} files or '
        'apps in the old layout. Move them to $where?\n\n'
        "Installed portable apps move too. One that's running stays.",
      ),
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Leave them'),
        ),
        FilledButton(
          autofocus: true,
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('Move files'),
        ),
      ],
    ),
  );
  if (move != true) return;
  final (:held, :blocked) = await state.moveDownloads();
  if ((held == 0 && blocked == 0) || !context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text("Some things didn't move"),
      content: Text(
        [
          if (held > 0)
            '${plural(held, 'project')} kept files where they were, likely '
                'because a program has them open. Close it, then open Clean '
                'up to try again.',
          if (blocked > 0)
            '${plural(blocked, 'app')} stayed because '
                'an older copy is already in the new place. Clean up can '
                'clear it and then offers this move again.',
        ].join('\n\n'),
      ),
      actions: [
        FilledButton(
          autofocus: true,
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('Close'),
        ),
      ],
    ),
  );
}

/// Asks before something that can't be undone. [action] names the red button.
Future<bool> confirmDestructive(
  BuildContext context, {
  required String title,
  required String body,
  required String action,
}) async {
  final t = context.ui;
  final ok = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Cancel'),
        ),
        OutlinedButton(
          style: t.destructiveButton,
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(action),
        ),
      ],
    ),
  );
  return ok ?? false;
}
