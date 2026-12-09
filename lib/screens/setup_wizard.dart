import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/device.dart';
import '../services/hosts.dart' show StarList;
import '../services/repo_ref.dart';
import '../theme/ui_tokens.dart';
import '../widgets/accounts.dart' show showConnectDialog;
import '../widgets/folder_field.dart';
import '../widgets/import_progress.dart';
import '../widgets/project_actions.dart' show setDefaultPlatforms;
import '../widgets/setting_rows.dart';
import '../widgets/status.dart';
import 'settings_screen.dart' show changeDownloadLayout;

// Every Downloads setting is a desktop one, so a phone skips that step.
// Notifications come only where the system asks before showing any.
// [had] holds the ids that were in the library when the wizard opened.
// [adding] is the Add projects step's picks, which the main button adds.
List<(String, Widget Function(AppState, Set<String> had, _Adding adding))>
_steps(AppState state) => [
  ('Sign in', (state, _, _) => _SignInStep(state: state)),
  (
    _projectsTitle,
    (state, had, adding) =>
        _ProjectsStep(state: state, had: had, adding: adding),
  ),
  if (!isAndroid) ('Downloads', (state, _, _) => _DownloadsStep(state: state)),
  ('Checking', (state, _, _) => _CheckingStep(state: state)),
  if (state.canAskNotifications)
    ('Notifications', (state, _, _) => _NotificationsStep(state: state)),
];
const _projectsTitle = 'Add projects';
const _width = 520.0;

/// The first-run setup. However it is closed, the library is saved so it
/// isn't shown again.
Future<void> showSetupWizard(BuildContext context, AppState state) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => SetupWizard(state: state),
  );
  await state.finishSetup();
}

class SetupWizard extends StatefulWidget {
  const SetupWizard({super.key, required this.state});

  final AppState state;

  @override
  State<SetupWizard> createState() => _SetupWizardState();
}

class _SetupWizardState extends State<SetupWizard> {
  int _step = 0;

  /// Kept here, not on the step, so Back and Next don't reset it.
  late final Set<String> _had;
  late final _adding = _Adding(widget.state);

  @override
  void initState() {
    super.initState();
    _had = {for (final p in widget.state.projects) p.id};
  }

  @override
  void dispose() {
    _adding.dispose();
    super.dispose();
  }

  bool get _last => _step == _steps(widget.state).length - 1;

  void _finish() {
    final state = widget.state;
    // The switch on the Checking step showed off, so that is the answer.
    if (state.hasTray && state.settings.keepRunning == null) {
      state.updateSettings(state.settings.copyWith(keepRunning: false));
    }
    Navigator.pop(context);
  }

  /// Next, unless the step has something to add first: then it adds that,
  /// and the step stays so what came in can be looked over.
  Widget _mainButton(String step) {
    final waiting = step == _projectsTitle ? _adding.waiting : null;
    if (step == _projectsTitle && _adding.busy) {
      return const FilledButton(onPressed: null, child: Text('Adding...'));
    }
    if (waiting != null) {
      return FilledButton(onPressed: _adding.run, child: Text(waiting));
    }
    return FilledButton(
      onPressed: _last ? _finish : () => setState(() => _step++),
      child: Text(_last ? 'Finish' : 'Next'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final state = widget.state;
    final steps = _steps(state);
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _width),
        child: Padding(
          padding: const EdgeInsets.all(UiSpace.xl),
          child: ListenableBuilder(
            listenable: Listenable.merge([state, _adding]),
            builder: (context, _) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: UiSpace.lg,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text('Set up Repo Updater', style: t.pageTitle),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Step ${_step + 1} of ${steps.length} · '
                        '${steps[_step].$1}',
                        style: TextStyle(color: t.mutedForeground),
                      ),
                    ),
                    _Dots(step: _step, count: steps.length),
                  ],
                ),
                Flexible(
                  child: SingleChildScrollView(
                    child: steps[_step].$2(state, _had, _adding),
                  ),
                ),
                // Stacks the buttons when a phone-width dialog can't fit them.
                OverflowBar(
                  alignment: _last
                      ? MainAxisAlignment.end
                      : MainAxisAlignment.spaceBetween,
                  overflowAlignment: OverflowBarAlignment.end,
                  overflowSpacing: UiSpace.sm,
                  children: [
                    if (!_last)
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Skip setup'),
                      ),
                    Wrap(
                      alignment: WrapAlignment.end,
                      spacing: UiSpace.sm,
                      runSpacing: UiSpace.sm,
                      children: [
                        if (_step > 0)
                          OutlinedButton(
                            // Not mid-add: step 1 could change the account
                            // being imported from.
                            onPressed: _adding.busy
                                ? null
                                : () => setState(() => _step--),
                            child: const Text('Back'),
                          ),
                        _mainButton(steps[_step].$1),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Dots extends StatelessWidget {
  const _Dots({required this.step, required this.count});

  final int step;
  final int count;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return ExcludeSemantics(
      child: Row(
        spacing: UiSpace.xs,
        children: [
          for (var i = 0; i < count; i++)
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: i == step ? t.foreground : t.border,
              ),
            ),
        ],
      ),
    );
  }
}

/// Offers the GitHub CLI's sign-in when there is one, and a token always.
class _SignInStep extends StatefulWidget {
  const _SignInStep({required this.state});

  final AppState state;

  @override
  State<_SignInStep> createState() => _SignInStepState();
}

class _SignInStepState extends State<_SignInStep> {
  bool _looking = false;

  /// The GitHub CLI is signed in, so that can be offered.
  bool _cliFound = false;

  /// The GitHub CLI has a sign-in, but it couldn't be used.
  String? _cliError;

  @override
  void initState() {
    super.initState();
    if (widget.state.accounts.of(Host.github) == null) {
      _looking = true;
      _lookForCli();
    }
  }

  Future<void> _lookForCli() async {
    final found = await widget.state.hasCliSignIn();
    if (!mounted) return;
    setState(() {
      _looking = false;
      _cliFound = found;
    });
  }

  Future<void> _tryCli() async {
    setState(() => _looking = true);
    final error = await widget.state.connectCli();
    if (!mounted) return;
    setState(() {
      _looking = false;
      _cliError = error == AppState.noCliSignIn ? null : error;
      // An offer that failed is withdrawn.
      if (error != null) _cliFound = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final account = widget.state.accounts.of(Host.github);
    if (_looking) {
      return Row(
        spacing: UiSpace.sm,
        children: [
          const BusySpinner(),
          Text(
            'Looking for a GitHub CLI sign-in...',
            style: TextStyle(color: t.mutedForeground),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: UiSpace.md,
      children: [
        if (account != null)
          Row(
            spacing: UiSpace.sm,
            children: [
              Icon(Icons.check_circle, color: t.success, size: 20),
              Flexible(
                child: Text(
                  'Signed in to GitHub as @${account.login}',
                  style: TextStyle(color: t.foreground),
                ),
              ),
            ],
          )
        else
          Text(
            'Sign in to import your stars and check hundreds of projects '
            'without hitting limits. You can also skip this.',
            style: TextStyle(color: t.mutedForeground),
          ),
        if (account == null && _cliError != null)
          Text(
            'Your GitHub CLI sign-in could not be used. $_cliError',
            style: TextStyle(fontSize: 13, color: t.error),
          ),
        if (account == null && _cliFound) ...[
          Text(
            'The GitHub CLI is signed in on this computer. Repo Updater can '
            'save that sign-in as your account.',
            style: TextStyle(color: t.foreground),
          ),
          FilledButton(
            onPressed: _tryCli,
            child: const Text('Use that sign-in'),
          ),
        ],
        OutlinedButton(
          onPressed: () =>
              showConnectDialog(context, widget.state, Host.github),
          child: Text(
            account != null
                ? 'Use a different account'
                : _cliFound
                ? 'Sign in another way'
                : 'Sign in to GitHub',
          ),
        ),
      ],
    );
  }
}

/// What the Add projects step has ticked or pasted, and adding it. The
/// wizard keeps it, so its main button can offer to add what is waiting and
/// the picks survive Back and Next.
class _Adding extends ChangeNotifier {
  _Adding(this.state) {
    _pickedFor = login;
    link.addListener(notifyListeners);
    state.accounts.addListener(_accountChanged);
  }

  final AppState state;
  final link = TextEditingController();
  final picked = <String>{};
  bool allStars = false;
  bool busy = false;
  bool stopping = false;
  (int, int) progress = (0, 0);

  /// Why pasted links couldn't be added, shown under the field.
  String? error;

  /// What an import of stars or lists did.
  String? summary;
  bool _disposed = false;

  /// The account the ticks were made under.
  String? _pickedFor;

  /// Another account has other stars and lists, so the ticks go.
  void _accountChanged() {
    if (login == _pickedFor) return;
    _pickedFor = login;
    picked.clear();
    allStars = false;
    notifyListeners();
  }

  /// The GitHub account to import from, if it has a working token.
  String? get login => state.accounts.tokenFor(Host.github) == null
      ? null
      : state.accounts.of(Host.github)?.login;

  static List<String> _split(String text) =>
      text.split(RegExp(r'[\s,]+')).where((t) => t.isNotEmpty).toList();

  List<String> get _groups {
    final login = this.login;
    if (login == null) return const [];
    return [
      if (allStars) 'https://github.com/$login?tab=stars',
      for (final slug in picked) 'https://github.com/stars/$login/lists/$slug',
    ];
  }

  /// "Add all stars, 2 lists, 1 link", or null with nothing waiting.
  String? get waiting {
    final login = this.login;
    final lists = login == null ? 0 : picked.length;
    final links = _split(link.text).length;
    final parts = [
      if (allStars && login != null) 'all stars',
      if (lists > 0) '$lists ${lists == 1 ? 'list' : 'lists'}',
      if (links > 0) '$links ${links == 1 ? 'link' : 'links'}',
    ];
    return parts.isEmpty ? null : 'Add ${parts.join(', ')}';
  }

  void changed() => notifyListeners();

  void stop() {
    stopping = true;
    notifyListeners();
  }

  /// Adds everything waiting, in one run with one progress bar.
  Future<void> run() async {
    final groups = _groups;
    final pasted = _split(link.text);
    if (busy || (groups.isEmpty && pasted.isEmpty)) return;
    final had = {for (final p in state.projects) p.id.toLowerCase()};
    busy = true;
    stopping = false;
    progress = (0, 0);
    error = null;
    summary = null;
    notifyListeners();
    try {
      final report = await state.addLinks(
        [...groups, ...pasted].join('\n'),
        onProgress: (done, total) {
          if (_disposed) return;
          progress = (done, total);
          notifyListeners();
        },
        stop: () => stopping,
      );
      if (!_disposed) _show(report, groups, pasted, had);
    } finally {
      if (!_disposed) {
        busy = false;
        notifyListeners();
      }
    }
  }

  /// Ticks a Stop kept back stay; the rest of a group's news goes in
  /// [summary] and pasted links' problems under the field, each once.
  void _show(
    AddReport report,
    List<String> groups,
    List<String> pasted,
    Set<String> had,
  ) {
    final untried = report.untried.toSet();
    final login = this.login;
    allStars =
        allStars && untried.contains('https://github.com/$login?tab=stars');
    picked.retainWhere(
      (slug) => untried.contains('https://github.com/stars/$login/lists/$slug'),
    );
    final mine = pasted.toSet();
    if (groups.isNotEmpty || pasted.any((t) => parseGroupRef(t) != null)) {
      summary = importSummary(
        AddReport(
          added: report.added,
          joined: report.joined,
          untried: report.untried,
          failed: {
            for (final MapEntry(:key, :value) in report.failed.entries)
              if (!mine.contains(key)) key: value,
          },
        ),
      );
    }
    final lines = {
      for (final link in report.invalid)
        if (mine.contains(link)) 'Not a repository link: $link',
      for (final MapEntry(key: link, value: why) in report.failed.entries)
        if (mine.contains(link)) '$link: $why',
      // Only what was there before: a repo this run added is no news.
      for (final link in report.duplicates)
        if (mine.contains(link) &&
            had.contains(parseRepoRef(link)?.id.toLowerCase()))
          'Already in library: $link',
    };
    error = lines.isEmpty ? null : lines.join('\n');
    // Pasted links that went wrong or weren't tried stay, to fix or retry.
    final keep = {...report.invalid, ...report.failed.keys, ...untried};
    link.text = pasted.where(keep.contains).toSet().join('\n');
  }

  @override
  void dispose() {
    _disposed = true;
    // Closing the wizard ends an add; what is in stays in.
    stopping = true;
    state.accounts.removeListener(_accountChanged);
    link.dispose();
    super.dispose();
  }
}

/// Ticks the user's stars and star lists, or takes pasted links. The
/// wizard's main button adds them.
class _ProjectsStep extends StatefulWidget {
  const _ProjectsStep({
    required this.state,
    required this.had,
    required this.adding,
  });

  final AppState state;

  /// Projects from before this run. They are not listed, so can't be removed.
  final Set<String> had;
  final _Adding adding;

  @override
  State<_ProjectsStep> createState() => _ProjectsStepState();
}

class _ProjectsStepState extends State<_ProjectsStep> {
  /// Null while loading, or when they couldn't be read.
  List<StarList>? _lists;
  int? _stars;
  String? _listsError;

  @override
  void initState() {
    super.initState();
    final login = widget.adding.login;
    if (login != null) _loadLists(login);
  }

  Future<void> _loadLists(String login) async {
    final r = await widget.state.starLists(login);
    if (!mounted) return;
    setState(() {
      _lists = r.error == null ? r.lists : null;
      _stars = r.stars;
      _listsError = r.error?.message;
    });
    // A list deleted on GitHub since it was ticked can't be added.
    if (r.error == null) {
      widget.adding.picked.retainWhere(
        (slug) => r.lists.any((l) => l.slug == slug),
      );
      widget.adding.changed();
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final state = widget.state;
    final a = widget.adding;
    final login = a.login;
    final lists = _lists;
    final projects = [
      for (final p in state.projects)
        if (!widget.had.contains(p.id)) p,
    ];
    final muted = TextStyle(fontSize: 13, color: t.mutedForeground);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: UiSpace.md,
      children: [
        if (a.busy)
          ImportProgress(
            done: a.progress.$1,
            total: a.progress.$2,
            onStop: a.stopping ? null : a.stop,
          ),
        if (login == null || a.summary != null)
          Text(
            a.summary ?? 'Sign in to import your stars and star lists.',
            style: muted,
          ),
        if (login != null) ...[
          Text(
            'GitHub stars',
            style: TextStyle(fontWeight: FontWeight.w500, color: t.foreground),
          ),
          CheckTile(
            key: const ValueKey('all-stars'),
            dense: true,
            title: Text(
              _stars == null ? 'All my stars' : 'All my stars ($_stars)',
            ),
            value: a.allStars,
            onChanged: a.busy
                ? null
                : (on) {
                    a.allStars = on ?? false;
                    a.changed();
                  },
          ),
          const Divider(height: 1),
          if (_listsError != null)
            Text("Couldn't load star lists: $_listsError", style: muted)
          else if (lists == null)
            Text('Loading your star lists...', style: muted)
          else if (lists.isEmpty)
            Text('You have no star lists.', style: muted)
          else
            for (final l in lists)
              CheckTile(
                key: ValueKey('list-${l.slug}'),
                dense: true,
                title: Text('${l.name} (${l.count})'),
                value: a.picked.contains(l.slug),
                onChanged: a.busy
                    ? null
                    : (on) {
                        on ?? false
                            ? a.picked.add(l.slug)
                            : a.picked.remove(l.slug);
                        a.changed();
                      },
              ),
        ],
        Text('or', style: TextStyle(color: t.mutedForeground)),
        // Enter starts a new line so a pasted list keeps its line breaks;
        // Ctrl+Enter (Cmd+Enter on macOS) adds, like the main button.
        CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.enter, control: true):
                a.run,
            const SingleActivator(LogicalKeyboardKey.enter, meta: true): a.run,
          },
          child: TextField(
            controller: a.link,
            enabled: !a.busy,
            minLines: 1,
            maxLines: 6,
            keyboardType: TextInputType.multiline,
            autocorrect: false,
            decoration: InputDecoration(
              // 10 + a 24 line + 10 = the 44 of a button, like every other
              // field. The decorator ignores a min height, so padding it is.
              contentPadding: EdgeInsets.symmetric(
                horizontal: UiSpace.md,
                vertical: MediaQuery.textScalerOf(context).scale(10),
              ),
              hintText: 'Paste repo or list links, one per line',
              hintMaxLines: 1,
              errorText: a.error,
              errorMaxLines: 5,
            ),
          ),
        ),
        Text(
          'Added (${projects.length})',
          style: TextStyle(fontWeight: FontWeight.w500, color: t.foreground),
        ),
        if (projects.isEmpty)
          Text('Nothing added yet.', style: TextStyle(color: t.mutedForeground))
        else
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 160),
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: projects.length,
              itemBuilder: (_, i) {
                final p = projects[i];
                return Row(
                  key: ValueKey(p.id),
                  children: [
                    Expanded(
                      child: Text(
                        '${p.owner}/${p.name}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Remove ${p.name}',
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () => state.remove(p.id),
                    ),
                  ],
                );
              },
            ),
          ),
      ],
    );
  }
}

/// Where files go, which platforms, and how portable apps are set up.
class _DownloadsStep extends StatelessWidget {
  const _DownloadsStep({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final s = state.settings;
    return SettingsCard(
      children: [
        SettingRow(
          label: 'Download folder',
          stacked: true,
          control: FolderField(
            value: s.downloadFolder,
            hint: state.defaultDownloadRoot,
            onChanged: (f) async {
              // A library set up before, on this device or another, needs
              // no setup.
              final adopted = await changeDownloadLayout(
                context,
                state,
                s.copyWith(downloadFolder: f),
              );
              if (adopted && context.mounted) Navigator.pop(context);
            },
          ),
        ),
        // Setup can run again later, with files already downloaded.
        SettingSwitch(
          label: 'Group downloads by library folder',
          note: s.groupByFolder
              ? 'Projects save to <library folder>/<project>.'
              : 'Each project gets its own folder.',
          value: s.groupByFolder,
          onChanged: (v) => changeDownloadLayout(
            context,
            state,
            s.copyWith(groupByFolder: v),
          ),
        ),
        SettingRow(
          label: 'Platforms to download',
          stacked: true,
          control: PlatformChecks(
            chosen: state.defaultPlatforms,
            onChanged: (next) => setDefaultPlatforms(context, state, next),
          ),
        ),
        SettingSwitch(
          label: 'Desktop shortcut for portable apps',
          note: 'Adds one when a portable app is installed.',
          value: s.desktopShortcut,
          onChanged: (v) =>
              state.updateSettings(s.copyWith(desktopShortcut: v)),
        ),
      ],
    );
  }
}

/// When checks run, whether the app stays in the background, and how long a
/// release waits before it counts.
class _CheckingStep extends StatelessWidget {
  const _CheckingStep({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) => SettingsCard(
    children: [
      ...scheduleRows(state),
      ...backgroundRows(state),
      ...maturityRows(state),
    ],
  );
}

/// Says what gets sent before the system asks, since a phone that is told
/// no twice stops asking.
class _NotificationsStep extends StatefulWidget {
  const _NotificationsStep({required this.state});

  final AppState state;

  @override
  State<_NotificationsStep> createState() => _NotificationsStepState();
}

class _NotificationsStepState extends State<_NotificationsStep> {
  /// The system's answer has been read, so the step shows what is true.
  bool _read = false;
  bool _asked = false;

  @override
  void initState() {
    super.initState();
    widget.state.refreshNotificationStatus().whenComplete(() {
      if (mounted) setState(() => _read = true);
    });
  }

  Future<void> _ask() async {
    await widget.state.allowNotifications();
    if (mounted) setState(() => _asked = true);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final blocked = widget.state.notificationsBlocked;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: UiSpace.md,
      children: [
        const Text(
          'Repo Updater tells you about new releases, finished downloads '
          'and problems.',
        ),
        if (!_read)
          const SizedBox.shrink()
        else if (!blocked)
          const Text('Notifications are on.')
        else if (!_asked)
          FilledButton(
            onPressed: _ask,
            child: const Text('Allow notifications'),
          )
        else
          Text(
            'Off. You can turn them on in Settings, then Notifications.',
            style: TextStyle(color: t.mutedForeground),
          ),
      ],
    );
  }
}
