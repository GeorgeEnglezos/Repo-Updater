import 'dart:async';

import 'package:flutter/material.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/device.dart';
import '../services/format.dart';
import '../services/hosts.dart' show StarList;
import '../services/quick_finds.dart';
import '../services/repo_ref.dart';
import '../theme/ui_tokens.dart';
import '../widgets/accounts.dart' show showConnectDialog;
import '../widgets/import_progress.dart';
import '../widgets/link_adder.dart';
import '../widgets/quick_find_list.dart';
import '../widgets/setting_rows.dart';
import '../widgets/status.dart';
import 'add_dialog.dart';
import 'settings_screen.dart';

// Every Downloads setting is a desktop one, so a phone skips that step.
// Notifications come only where the system asks before showing any.
// [had] holds the ids that were in the library when the wizard opened.
// [adding] is the Add projects step's picks, which the main button adds.
List<(String, Widget Function(AppState, Set<String> had, _Adding adding))>
_steps(AppState state) => [
  (_connectTitle, (state, _, _) => _ConnectStep(state: state)),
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
const _connectTitle = 'Connect';
const _projectsTitle = 'Add projects';

/// Names the wizard's route, for code that closes the dialogs above the shell.
const setupWizardRoute = 'setup';

/// The first-run setup: a dialog, or the whole screen on a phone. However it
/// is closed, the library is saved so it isn't shown again.
Future<void> showSetupWizard(BuildContext context, AppState state) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    // A phone's fills the screen, behind the status bar too.
    useSafeArea: context.layout != UiLayout.phone,
    routeSettings: const RouteSettings(name: setupWizardRoute),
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
    // Read ahead, so the groups are there when their step opens.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => widget.state.quickFinds.load(),
    );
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
      unawaited(
        state.updateSettings(state.settings.copyWith(keepRunning: false)),
      );
    }
    Navigator.pop(context);
  }

  /// Next, unless the step has something to add first: then it adds that,
  /// and the step stays so what came in can be looked over.
  Widget _mainButton(String step) {
    final waiting = step == _projectsTitle ? _adding.waiting : null;
    if (step == _projectsTitle && _adding.running) {
      return const FilledButton(onPressed: null, child: Text('Adding...'));
    }
    if (waiting != null) {
      return FilledButton(
        autofocus: true,
        onPressed: _adding.run,
        child: Text(waiting),
      );
    }
    return FilledButton(
      autofocus: true,
      onPressed: _last ? _finish : () => setState(() => _step++),
      child: Text(_last ? 'Finish' : 'Next'),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (context.layout == UiLayout.phone) return _phone(context);
    final t = context.ui;
    final state = widget.state;
    final steps = _steps(state);
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: UiSize.dialogWide),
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
                // Stacks the buttons when large text leaves them no room.
                OverflowBar(
                  alignment: _last
                      ? MainAxisAlignment.end
                      : MainAxisAlignment.spaceBetween,
                  overflowAlignment: OverflowBarAlignment.end,
                  overflowSpacing: UiSpace.sm,
                  children: [
                    if (!_last)
                      OutlinedButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Skip setup'),
                      ),
                    Wrap(
                      alignment: WrapAlignment.end,
                      spacing: UiSpace.sm,
                      runSpacing: UiSpace.sm,
                      children: [
                        if (_step > 0) _backButton(),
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

  Widget _phone(BuildContext context) {
    final state = widget.state;
    final steps = _steps(state);
    final (title, step) = steps[_step];
    return Dialog.fullscreen(
      child: Scaffold(
        body: SafeArea(
          child: ListenableBuilder(
            listenable: Listenable.merge([state, _adding]),
            builder: (context, _) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    UiSpace.lg,
                    UiSpace.lg,
                    UiSpace.lg,
                    UiSpace.md,
                  ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minHeight: kMinInteractiveDimension,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            title == _connectTitle ? 'Connect GitHub' : title,
                            style: context.ui.headline,
                          ),
                        ),
                        if (title == _projectsTitle)
                          IconButton.filled(
                            tooltip: 'Add repositories',
                            icon: const Icon(Icons.add),
                            onPressed: _adding.running
                                ? null
                                : () => showAddDialog(context, state),
                          ),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: UiSpace.lg),
                  child: _Bars(step: _step, count: steps.length),
                ),
                Expanded(
                  // Add projects scrolls by itself, for a long list.
                  child: title == _projectsTitle
                      ? step(state, _had, _adding)
                      : SingleChildScrollView(
                          key: ValueKey(title),
                          padding: const EdgeInsets.all(UiSpace.lg),
                          child: step(state, _had, _adding),
                        ),
                ),
                const Divider(),
                Padding(
                  padding: const EdgeInsets.all(UiSpace.lg),
                  child: Row(
                    spacing: UiSpace.sm,
                    children: [
                      Expanded(
                        child: _step == 0
                            ? OutlinedButton(
                                onPressed: () => Navigator.pop(context),
                                child: const Text('Skip setup'),
                              )
                            : _backButton(),
                      ),
                      Expanded(child: _mainButton(title)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _backButton() => OutlinedButton(
    // Not mid-add: step 1 could change the account being imported from.
    onPressed: _adding.running ? null : () => setState(() => _step--),
    child: const Text('Back'),
  );
}

/// How far a phone's setup is.
class _Bars extends StatelessWidget {
  const _Bars({required this.step, required this.count});

  final int step;
  final int count;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return Semantics(
      container: true,
      label: 'Step ${step + 1} of $count',
      child: Row(
        spacing: UiSpace.xs,
        children: [
          for (var i = 0; i < count; i++)
            Container(
              width: UiSpace.xl,
              height: UiSpace.xs,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(UiSpace.xxs),
                color: i <= step ? t.accent : t.border,
              ),
            ),
        ],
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
class _ConnectStep extends StatefulWidget {
  const _ConnectStep({required this.state});

  final AppState state;

  @override
  State<_ConnectStep> createState() => _ConnectStepState();
}

class _ConnectStepState extends State<_ConnectStep> {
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
      unawaited(_lookForCli());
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
              Icon(Icons.check_circle, color: t.success, size: UiSize.icon),
              Flexible(
                child: Text(
                  'Connected to GitHub as @${account.login}',
                  style: TextStyle(color: t.foreground),
                ),
              ),
            ],
          )
        else
          Text(
            'Connect GitHub to import your stars and check hundreds of projects '
            'without hitting limits. You can also skip this.',
            style: TextStyle(color: t.mutedForeground),
          ),
        if (account == null && _cliError != null)
          Text(
            'Your GitHub CLI sign-in could not be used. $_cliError',
            style: t.caption.copyWith(color: t.error),
          ),
        if (account == null && _cliFound) ...[
          Text(
            'The GitHub CLI is signed in on this computer. Repo Updater can '
            'save that sign-in as your account.',
            style: TextStyle(color: t.foreground),
          ),
          FilledButton(
            onPressed: _tryCli,
            child: const Text('Connect with GitHub CLI'),
          ),
        ],
        OutlinedButton(
          onPressed: () =>
              showConnectDialog(context, widget.state, Host.github),
          child: Text(
            account != null
                ? 'Use a different account'
                : _cliFound
                ? 'Connect another way'
                : 'Connect GitHub',
          ),
        ),
      ],
    );
  }
}

/// What the Add projects step has ticked or pasted, and adding it. The
/// wizard keeps it, so its main button can offer to add what is waiting and
/// the picks survive Back and Next.
class _Adding extends LinkAdder {
  _Adding(super.state) {
    _pickedFor = login;
    state.accounts.addListener(_accountChanged);
    finds.addListener(notifyListeners);
  }

  /// Quick finds, whose picks the main button adds with the rest.
  QuickFinds get finds => state.quickFinds;

  bool get running => busy || finds.busy;

  (int, int) get runProgress => finds.busy ? finds.progress : progress;

  bool _closed = false;

  /// The add that runs in Quick finds was started here, not on its page.
  bool _addingFinds = false;

  @override
  void stop() {
    if (finds.busy) finds.stop();
    super.stop();
  }

  final picked = <String>{};
  bool allStars = false;

  /// Why pasted links couldn't be added, shown under the field.
  String? error;

  /// What an import of stars or lists did.
  String? summary;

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

  List<String> get _groups {
    final login = this.login;
    if (login == null) return const [];
    return [
      if (allStars) 'https://github.com/$login?tab=stars',
      for (final slug in picked) 'https://github.com/stars/$login/lists/$slug',
    ];
  }

  /// "Add all stars, 2 lists, 5 apps, 1 link", or null with nothing waiting.
  String? get waiting {
    final login = this.login;
    final lists = login == null ? 0 : picked.length;
    final links = this.links.length;
    final parts = [
      if (allStars && login != null) 'all stars',
      if (lists > 0) plural(lists, 'list'),
      if (finds.count case final apps when apps > 0) plural(apps, 'app'),
      if (links > 0) plural(links, 'link'),
    ];
    return parts.isEmpty ? null : 'Add ${parts.join(', ')}';
  }

  void changed() => notifyListeners();

  /// Adds everything waiting.
  Future<void> run() async {
    if (running || waiting == null) return;
    stopping = false;
    final groups = _groups;
    final pasted = links;
    final had = {for (final p in state.projects) p.id.toLowerCase()};
    error = null;
    summary = null;
    final report = await add(groups: groups);
    if (report != null) _show(report, groups, pasted, had);
    if (stopping || _closed || finds.count == 0) return;
    _addingFinds = true;
    await finds.add();
    _addingFinds = false;
    if (_closed) return;
    final said = [
      ?summary,
      ?finds.summary,
      for (final MapEntry(key: link, value: why)
          in finds.report?.failed.entries ?? const <MapEntry<String, String>>[])
        '$link: $why',
    ];
    summary = said.isEmpty ? null : said.join('\n');
    // Said here, so the Quick finds page need not say it again.
    finds.dismiss();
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
        if (mine.contains(link)) '${LinkAdder.invalid}: $link',
      for (final MapEntry(key: link, value: why) in report.failed.entries)
        if (mine.contains(link)) '$link: $why',
      // Only what was there before: a repo this run added is no news.
      for (final link in report.duplicates)
        if (mine.contains(link) &&
            had.contains(parseRepoRef(link)?.id.toLowerCase()))
          '${LinkAdder.duplicate}: $link',
    };
    error = lines.isEmpty ? null : lines.join('\n');
    notifyListeners();
  }

  @override
  void dispose() {
    // Closing the wizard ends an add; what is in stays in.
    _closed = true;
    stopping = true;
    finds.removeListener(notifyListeners);
    finds.openId = null;
    if (_addingFinds) finds.stop();
    state.accounts.removeListener(_accountChanged);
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

  /// Whose lists are shown or on their way.
  String? _login;

  @override
  void initState() {
    super.initState();
    _followLogin();
    widget.adding.addListener(_followLogin);
  }

  @override
  void dispose() {
    widget.adding.removeListener(_followLogin);
    super.dispose();
  }

  /// A phone can connect GitHub from this step.
  void _followLogin() {
    final login = widget.adding.login;
    if (login == _login) return;
    _login = login;
    _lists = null;
    _stars = null;
    _listsError = null;
    if (login != null) unawaited(_loadLists(login));
  }

  Future<void> _loadLists(String login) async {
    final r = await widget.state.starLists(login);
    if (!mounted || login != _login) return;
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
    final muted = t.caption;
    final phone = context.layout == UiLayout.phone;
    final progress = a.running
        ? Padding(
            padding: const EdgeInsets.only(bottom: UiSpace.md),
            child: ImportProgress(
              done: a.runProgress.$1,
              total: a.runProgress.$2,
              onStop: a.stopping ? null : a.stop,
            ),
          )
        : null;
    // Left out until the lists are in: setup works without them.
    final finds = a.finds.groups?.isEmpty ?? true
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Back closes an open group before it closes setup.
              PopScope(
                canPop: a.finds.open == null,
                onPopInvokedWithResult: (didPop, _) {
                  if (!didPop) a.finds.show(null);
                },
                child: IgnorePointer(
                  ignoring: a.running,
                  // Enter would still press what has the focus.
                  child: ExcludeFocus(
                    excluding: a.running,
                    child: FindsInSetup(a.finds),
                  ),
                ),
              ),
              const Divider(height: UiSpace.xl),
            ],
          );
    final top = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: UiSpace.md,
      children: [
        if (phone && login == null)
          Row(
            spacing: UiSpace.sm,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('GitHub stars and lists', style: t.label),
                    Text('Connect GitHub to import them', style: muted),
                  ],
                ),
              ),
              OutlinedButton(
                onPressed: () => showConnectDialog(context, state, Host.github),
                child: const Text('Connect'),
              ),
            ],
          )
        else if (login == null || a.summary != null)
          Text(
            a.summary ?? 'Connect GitHub to import your stars and star lists.',
            style: muted,
          ),
        if (login != null) ...[
          Text('GitHub stars', style: t.label),
          CheckTile(
            key: const ValueKey('all-stars'),
            dense: true,
            title: Text(
              _stars == null ? 'All my stars' : 'All my stars ($_stars)',
            ),
            value: a.allStars,
            onChanged: a.running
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
                onChanged: a.running
                    ? null
                    : (on) {
                        on ?? false
                            ? a.picked.add(l.slug)
                            : a.picked.remove(l.slug);
                        a.changed();
                      },
              ),
        ],
        // A phone pastes links in the + button's sheet, but keeps the field for
        // links pasted before it was turned upright.
        if (phone && a.link.text.isEmpty)
          const Divider()
        else ...[
          Text('or', style: TextStyle(color: t.mutedForeground)),
          AddOnCtrlEnter(
            onAdd: a.run,
            child: TextField(
              controller: a.link,
              enabled: !a.running,
              minLines: 1,
              maxLines: 6,
              keyboardType: TextInputType.multiline,
              autocorrect: false,
              decoration: InputDecoration(
                // 10 + a 24 line + 10 = [UiSize.control], like every other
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
        ],
        Text('Added (${projects.length})', style: t.label),
        if (projects.isEmpty)
          Text(
            'Nothing added yet.',
            style: TextStyle(color: t.mutedForeground),
          ),
      ],
    );
    Widget row(BuildContext context, int i) =>
        _AddedRow(projects[i], state: state, key: ValueKey(projects[i].id));
    if (phone) {
      // One scroll for the whole page, however many projects came in.
      return CustomScrollView(
        slivers: [
          const SliverToBoxAdapter(child: SizedBox(height: UiSpace.lg)),
          for (final part in [
            if (progress != null) SliverToBoxAdapter(child: progress),
            if (finds != null) SliverToBoxAdapter(child: finds),
            SliverToBoxAdapter(child: top),
          ])
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: UiSpace.lg),
              sliver: part,
            ),
          const SliverToBoxAdapter(child: SizedBox(height: UiSpace.sm)),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: UiSpace.lg),
            sliver: SliverList.builder(
              itemCount: projects.length,
              itemBuilder: row,
            ),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: UiSpace.md,
      children: [
        ?progress,
        ?finds,
        top,
        if (projects.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 160),
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: projects.length,
              itemBuilder: row,
            ),
          ),
      ],
    );
  }
}

/// A project this setup added, with a way to take it out again. A phone has
/// the room for the owner on a line of its own.
class _AddedRow extends StatelessWidget {
  const _AddedRow(this.project, {super.key, required this.state});

  final Project project;
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final p = project;
    final phone = context.layout == UiLayout.phone;
    final row = Row(
      children: [
        Expanded(
          child: phone
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(p.name, style: t.cardTitle),
                    Text(p.owner, style: t.caption),
                  ],
                )
              : Text('${p.owner}/${p.name}', overflow: TextOverflow.ellipsis),
        ),
        IconButton(
          tooltip: 'Remove ${p.name}',
          icon: const Icon(Icons.close, size: UiSize.icon),
          onPressed: () => state.remove(p.id),
        ),
      ],
    );
    if (!phone) return row;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: t.border)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: UiSpace.sm),
        child: row,
      ),
    );
  }
}

/// Where files go, which platforms, and how portable apps are set up.
class _DownloadsStep extends StatelessWidget {
  const _DownloadsStep({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    return SettingsCard(
      children: [
        downloadFolderRow(
          context,
          state,
          // A library set up before, on this device or another, needs no
          // setup.
          onAdopted: () {
            if (context.mounted) Navigator.pop(context);
          },
        ),
        groupDownloadsRow(context, state),
        platformsRow(context, state),
        desktopShortcutRow(state),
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
    unawaited(_readStatus());
  }

  Future<void> _readStatus() async {
    await widget.state.refreshNotificationStatus();
    if (mounted) setState(() => _read = true);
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
