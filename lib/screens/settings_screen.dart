import 'dart:io' show Platform;

import 'package:flutter/material.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/asset_picker.dart' show currentTarget;
import '../services/device.dart';
import '../services/format.dart';
import '../services/settings.dart';
import '../theme/ui_tokens.dart';
import '../widgets/accounts.dart';
import '../widgets/app_version.dart';
import '../widgets/cleanup_dialog.dart';
import '../widgets/folder_field.dart';
import '../widgets/project_actions.dart' show setDefaultPlatforms;
import '../widgets/setting_rows.dart';
import '../widgets/status.dart';
import 'setup_wizard.dart';

/// From this window width the page list sits beside the open page. Below it
/// the list fills the screen and each page opens on its own.
const settingsPaneFrom = 840.0;

const _listWidth = 200.0;
const _maxWidth = 808.0;

const _concurrent = [1, 2, 3, 4, 5, 6];

enum SettingsPage {
  accounts('Accounts'),
  checking('Checking'),
  maturity('Wait time'),
  downloads('Downloads'),
  notifications('Notifications'),

  /// Android only: Checking, Maturity and the one Downloads row a phone has.
  updates('Updates');

  const SettingsPage(this.label);
  final String label;
}

/// The pages in the list, in order.
List<SettingsPage> get settingsPages => isAndroid
    ? const [
        SettingsPage.accounts,
        SettingsPage.updates,
        SettingsPage.notifications,
      ]
    : const [
        SettingsPage.accounts,
        SettingsPage.checking,
        SettingsPage.maturity,
        SettingsPage.downloads,
        SettingsPage.notifications,
      ];

/// Opens [page] on its own, for windows too narrow for the list beside it.
void openSettingsPage(
  BuildContext context,
  AppState state,
  SettingsPage page,
) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => Scaffold(
      appBar: AppBar(title: Text(page.label)),
      body: SafeArea(
        child: _PageBody(state: state, page: page),
      ),
    ),
  ),
);

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({
    super.key,
    required this.state,
    required this.page,
    required this.onPage,
    this.showVersion = true,
  });

  final AppState state;

  /// The app's version, for windows without the sidebar that shows it.
  final bool showVersion;

  /// The page beside the list. Unused below [settingsPaneFrom].
  final SettingsPage page;
  final ValueChanged<SettingsPage> onPage;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    // One page's entry: a highlighted tile beside the pane, or a row that
    // opens the page where there is no room for one.
    ListTile tile(SettingsPage p, {required bool pane}) => ListTile(
      key: ValueKey('settings-${p.name}'),
      title: Text(p.label),
      trailing: pane
          ? null
          : Icon(Icons.chevron_right, color: t.mutedForeground),
      selected: pane && p == page,
      selectedColor: t.onAccent,
      selectedTileColor: t.success,
      hoverColor: t.hover,
      shape: pane
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(UiRadius.control),
            )
          : null,
      onTap: () => pane ? onPage(p) : openSettingsPage(context, state, p),
    );
    if (MediaQuery.sizeOf(context).width < settingsPaneFrom) {
      return ListView(
        padding: const EdgeInsets.all(UiSpace.lg),
        children: [
          _Theme(state),
          const SizedBox(height: UiSpace.lg),
          SettingsCard(
            children: [for (final p in settingsPages) tile(p, pane: false)],
          ),
          const SizedBox(height: UiSpace.lg),
          SettingsCard(children: [_RunSetup(state)]),
          if (showVersion)
            Padding(
              padding: const EdgeInsets.all(UiSpace.lg),
              child: AppVersion(state),
            ),
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: _listWidth,
          child: ListView(
            padding: const EdgeInsets.all(UiSpace.sm),
            children: [
              // Spaced like the page tiles under it.
              Padding(
                padding: const EdgeInsets.symmetric(vertical: UiSpace.xs),
                child: _Theme(state),
              ),
              Divider(color: t.border),
              for (final p in settingsPages) tile(p, pane: true),
              Divider(color: t.border),
              _RunSetup(state, rounded: true),
              if (showVersion)
                Padding(
                  padding: const EdgeInsets.all(UiSpace.lg),
                  child: AppVersion(state),
                ),
            ],
          ),
        ),
        VerticalDivider(width: 1, color: t.border),
        Expanded(
          child: Align(
            alignment: Alignment.topLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: _maxWidth),
              child: _PageBody(state: state, page: page, showTitle: true),
            ),
          ),
        ),
      ],
    );
  }
}

/// Sits under the page list and opens the first-run wizard again.
class _RunSetup extends StatelessWidget {
  const _RunSetup(this.state, {this.rounded = false});

  final AppState state;

  /// Matches the rounded page tiles beside it in the wide layout.
  final bool rounded;

  @override
  Widget build(BuildContext context) => ListTile(
    key: const ValueKey('settings-setup'),
    leading: Icon(Icons.refresh, color: context.ui.mutedForeground),
    title: const Text('Run setup again'),
    shape: rounded
        ? RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(UiRadius.control),
          )
        : null,
    onTap: () => showSetupWizard(context, state),
  );
}

class _PageBody extends StatelessWidget {
  const _PageBody({
    required this.state,
    required this.page,
    this.showTitle = false,
  });

  final AppState state;
  final SettingsPage page;

  /// Off under an app bar, which already says it.
  final bool showTitle;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) => ListView(
        // A new page starts at its top, not at the last page's scroll.
        key: ValueKey(page),
        padding: const EdgeInsets.all(UiSpace.xl),
        children: [
          if (showTitle)
            Padding(
              padding: const EdgeInsets.only(bottom: UiSpace.lg),
              child: Text(page.label, style: t.pageTitle),
            ),
          switch (page) {
            SettingsPage.accounts => _Accounts(state),
            SettingsPage.checking => _Checking(state),
            SettingsPage.maturity => _Maturity(state),
            SettingsPage.downloads => _Downloads(state),
            SettingsPage.notifications => _Notifications(state),
            SettingsPage.updates => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: UiSpace.lg,
              children: [_Checking(state), _Maturity(state), _Downloads(state)],
            ),
          },
        ],
      ),
    );
  }
}

/// Light or dark, above the page list, so it needs no page of its own.
class _Theme extends StatelessWidget {
  const _Theme(this.state);

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final s = state.settings;
    return ThemeSwitch(
      dark: s.darkTheme,
      onChanged: (dark) => state.updateSettings(s.copyWith(darkTheme: dark)),
    );
  }
}

class _Accounts extends StatelessWidget {
  const _Accounts(this.state);

  final AppState state;

  String _sourceHelp(GitHubSource source) {
    final connected = state.accounts.tokenFor(Host.github) != null;
    if (source != GitHubSource.api && state.cliReady == false) {
      return connected
          ? 'GitHub CLI is not installed or not signed in, so requests use '
                'your connected account.'
          : 'GitHub CLI is not installed or not signed in, so requests stay '
                'anonymous. Install it and run gh auth login.';
    }
    return switch (source) {
      GitHubSource.api when connected =>
        'Your connected account, 5,000 an hour.',
      GitHubSource.api =>
        'Anonymous requests, limited to 60 an hour. Star lists need an '
            'account or the GitHub CLI.',
      GitHubSource.cliBackup =>
        '${connected ? 'Your connected account' : 'Anonymous'} until the '
            'limit is hit, then your GitHub CLI sign-in.',
      GitHubSource.cli => 'Always your GitHub CLI sign-in, 5,000 an hour.',
    };
  }

  @override
  Widget build(BuildContext context) {
    final s = state.settings;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: UiSpace.lg,
      children: [
        AccountsSection(state: state),
        // GitHub CLI can't run on a phone.
        if (!isAndroid)
          SettingsCard(
            children: [
              SettingRow(
                label: 'GitHub requests',
                note: _sourceHelp(s.githubSource),
                control: SettingChoice<GitHubSource>(
                  options: const {
                    GitHubSource.api: 'GitHub API',
                    GitHubSource.cliBackup: 'API, GitHub CLI as backup',
                    GitHubSource.cli: 'GitHub CLI',
                  },
                  value: s.githubSource,
                  onChanged: (v) =>
                      state.updateSettings(s.copyWith(githubSource: v)),
                ),
              ),
            ],
          ),
      ],
    );
  }
}

class _Checking extends StatelessWidget {
  const _Checking(this.state);

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final s = state.settings;
    return SettingsCard(
      children: [
        ...scheduleRows(state),
        // Desktop systems don't say when a connection is metered.
        if (isAndroid)
          SettingSwitch(
            label: 'Only on Wi-Fi',
            note:
                'Automatic checks wait for Wi-Fi or a cable. Check now always '
                'runs.',
            value: s.unmeteredOnly,
            onChanged: (v) =>
                state.updateSettings(s.copyWith(unmeteredOnly: v)),
          ),
        ...backgroundRows(state),
        SettingRow(
          label: 'Pause checks',
          note: state.paused
              ? pausedLabel(context, s.pausedUntil)
              : 'Also holds auto-download and auto-install. Check now still '
                    'works.',
          control: SettingChoice<CheckPause>(
            options: {for (final c in CheckPause.values) c: c.label},
            value: pauseChoice(s.pausedUntil, state.clock()),
            onChanged: state.pause,
          ),
        ),
      ],
    );
  }
}

class _Maturity extends StatelessWidget {
  const _Maturity(this.state);

  final AppState state;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: UiSpace.sm,
      children: [
        SettingsCard(children: [...maturityRows(state)]),
        Text(
          'Changes apply from the next check.',
          style: TextStyle(color: context.ui.mutedForeground),
        ),
      ],
    );
  }
}

/// Saves [next], then offers to move files the new layout puts elsewhere.
/// A download folder with a library in it, as one synced from another
/// device, first asks which library to keep. True when the app switched to
/// the folder's library.
Future<bool> changeDownloadLayout(
  BuildContext context,
  AppState state,
  Settings next,
) async {
  final theirs = await state.libraryIn(next.downloadFolder);
  if (theirs != null) {
    if (!context.mounted) return false;
    final mine = state.projects.length;
    final use = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Use the library in this folder?'),
        content: Text(
          'This folder already has a Repo Updater library with '
          '${_projectCount(theirs)}. Yours has ${_projectCount(mine)}.\n\n'
          'Keeping yours replaces the folder\'s library, which is backed up '
          'next to it first.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Keep mine'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text("Use this folder's"),
          ),
        ],
      ),
    );
    if (use == null) return false;
    if (use) {
      await state.useLibraryIn(next.downloadFolder);
      return true;
    }
  }
  await state.updateSettings(next);
  if (context.mounted) await offerMove(context, state);
  return false;
}

/// Lets the user pick leftovers to recycle, says how it went, then offers
/// any move that was waiting on them.
Future<void> cleanUp(BuildContext context, AppState state) async {
  final picked = await pickLeftovers(context, state);
  if (picked == null || !context.mounted) return;
  // Empty when there was nothing to clean: a blocked move may still go.
  if (picked.isNotEmpty) {
    final failed = (await state.deleteLeftovers([
      for (final l in picked) l.path,
    ])).toSet();
    if (!context.mounted) return;
    final bin = state.installs.binName;
    final n = failed.length;
    final open = 'a program may have ${n == 1 ? 'it' : 'them'} open.';
    final freed = picked
        .where((l) => !failed.contains(l.path))
        .fold(0, (s, l) => s + l.bytes);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(switch (picked.length - n) {
          0 => "${n == 1 ? 'It' : 'They'} couldn't move to the $bin; $open",
          _ => [
            'Moved ${formatSize(freed)} to the $bin.',
            if (n > 0) "$n couldn't move; $open",
          ].join(' '),
        }),
      ),
    );
  }
  await offerMove(context, state);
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
        '$count ${count == 1 ? 'project has' : 'projects have'} files or '
        'apps in the old layout. Move them to $where?\n\n'
        "Installed portable apps move too. One that's running stays.",
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Leave them'),
        ),
        FilledButton(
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
            '${_projectCount(held)} kept files where they were, likely '
                'because a program has them open. Close it, then open Clean '
                'up to try again.',
          if (blocked > 0)
            '$blocked ${blocked == 1 ? 'app stayed' : 'apps stayed'} because '
                'an older copy is already in the new place. Clean up can '
                'clear it and then offers this move again.',
        ].join('\n\n'),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}

String _projectCount(int n) => '$n ${n == 1 ? 'project' : 'projects'}';

class _Downloads extends StatelessWidget {
  const _Downloads(this.state);

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final s = state.settings;
    final files = SettingsCard(
      children: [
        // Android's picker gives no file path to save to, and an APK needs
        // none of the desktop file handling below.
        if (!isAndroid) ...[
          SettingRow(
            label: 'Download folder',
            note: s.groupByFolder
                ? 'Projects save to <library folder>/<project> inside this '
                      'one.'
                : 'Each project gets its own folder inside this one.',
            stacked: true,
            control: FolderField(
              value: s.downloadFolder,
              hint: state.defaultDownloadRoot,
              onChanged: (f) => changeDownloadLayout(
                context,
                state,
                s.copyWith(downloadFolder: f),
              ),
            ),
          ),
          SettingSwitch(
            label: 'Group downloads by library folder',
            note: 'Files already downloaded can move to match.',
            value: s.groupByFolder,
            onChanged: (v) => changeDownloadLayout(
              context,
              state,
              s.copyWith(groupByFolder: v),
            ),
          ),
          SettingRow(
            label: 'Downloads at once',
            control: SettingChoice<int>(
              options: {for (final n in _concurrent) n: '$n'},
              value: s.maxDownloads,
              onChanged: (n) =>
                  state.updateSettings(s.copyWith(maxDownloads: n)),
            ),
          ),
          SettingRow(
            label: 'Platforms to download',
            note:
                'Saves the best file for each one, for example an APK to copy '
                'to a phone. Only files for this device can be installed.',
            stacked: true,
            control: PlatformChecks(
              chosen: state.defaultPlatforms,
              onChanged: (next) => setDefaultPlatforms(context, state, next),
            ),
          ),
          SettingRow(
            label: 'Clean up',
            note:
                'Finds files no project uses, like old versions, and moves '
                'the ones you pick to the ${state.installs.binName}.',
            control: OutlinedButton(
              onPressed: () => cleanUp(context, state),
              child: const Text('Clean up'),
            ),
          ),
        ],
        SettingSwitch(
          label: isAndroid
              ? 'Delete the APK after installing'
              : 'Delete archives after installing',
          note: isAndroid
              ? 'Frees the space once the app is installed.'
              : "Removes a portable app's zip once it is unpacked.",
          value: s.deleteAfterInstall,
          onChanged: (v) =>
              state.updateSettings(s.copyWith(deleteAfterInstall: v)),
        ),
        if (!isAndroid)
          SettingSwitch(
            label: 'Desktop shortcut for portable apps',
            note:
                'Used for new installs. The install window can still change '
                'it for one app.',
            value: s.desktopShortcut,
            onChanged: (v) =>
                state.updateSettings(s.copyWith(desktopShortcut: v)),
          ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: UiSpace.lg,
      children: [
        files,
        SettingsCard(
          children: [
            SettingSwitch(
              label: 'Install updates automatically',
              note: s.autoInstall
                  ? 'Runs for projects with Auto-install on in their menu.'
                  : 'Every update waits for you to press Install.',
              value: s.autoInstall,
              onChanged: (v) =>
                  state.updateSettings(s.copyWith(autoInstall: v)),
            ),
            for (final m in AutoMethod.on(
              isAndroid ? 'android' : currentTarget().os,
            ))
              SettingSwitch(
                label: m.label,
                note: m.note,
                indent: true,
                value: s.autoInstalls(m),
                onChanged: s.autoInstall
                    ? (on) => state.updateSettings(
                        s.copyWith(
                          autoInstallOff: [
                            for (final o in s.autoInstallOff)
                              if (o != m) o,
                            if (!on) m,
                          ],
                        ),
                      )
                    : null,
              ),
          ],
        ),
      ],
    );
  }
}

class _Notifications extends StatelessWidget {
  const _Notifications(this.state);

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final s = state.settings;
    final on = s.notificationsOn;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: UiSpace.sm,
      children: [
        if (state.notificationsBlocked) _BlockedBanner(state: state),
        SettingsCard(
          children: [
            SettingSwitch(
              label: 'Show notifications',
              note: isAndroid
                  ? 'Sent after background checks too. Releases still waiting '
                        'never notify.'
                  : 'Sent while Repo Updater is open. Releases still waiting '
                        'never notify.',
              value: on,
              onChanged: (v) =>
                  state.updateSettings(s.copyWith(notificationsOn: v)),
            ),
          ],
        ),
      ],
    );
  }
}

/// Says the system blocks notifications, and how to allow them.
class _BlockedBanner extends StatelessWidget {
  const _BlockedBanner({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    return InfoBanner(
      text: 'Notifications are off for Repo Updater.',
      color: context.ui.warning,
      action: Wrap(
        spacing: UiSpace.xs,
        children: [
          // Setup asks, but it can be skipped or closed early.
          if (state.canAskNotifications)
            TextButton(
              onPressed: state.allowNotifications,
              child: const Text('Allow notifications'),
            ),
          TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (context) => AlertDialog(
                title: const Text('Turn on notifications'),
                content: Text(
                  Platform.isMacOS
                      ? 'Open System Settings, then Notifications, then Repo '
                            'Updater, and turn on Allow notifications.'
                      : Platform.isWindows
                      ? 'Open Settings, then System, then Notifications. Turn '
                            'on Notifications, and Repo Updater in the list.'
                      : 'Open Settings, then Apps, then Repo Updater, then '
                            'Notifications, and turn them on.',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Close'),
                  ),
                ],
              ),
            ),
            child: const Text('How to enable'),
          ),
        ],
      ),
    );
  }
}
