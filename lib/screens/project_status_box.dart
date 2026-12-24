part of 'project_detail_screen.dart';

/// Where the project stands and what to do about it.
class _StatusBox extends StatelessWidget {
  const _StatusBox({required this.state, required this.p});

  final AppState state;
  final Project p;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final now = state.clock();
    final error = state.errorFor(p.id);
    final status = statusFor(state, p, t, now);
    final checked = state.checkedAt(p.id) ?? state.lastChecked;
    final job = state.downloads.of(p.id);
    final checking = state.isChecking(p.id);
    final box = statusBox(state, p, now);
    final release = p.latestRelease;
    final early = box.early;
    // The version line already covers these; the chip stays for what it
    // doesn't say (downloading, failed check, paused, app missing...).
    final showChip =
        error != null ||
        state.appMissing(p.id) ||
        (downloadStatus(job, t) ?? installStatus(state.installs.of(p.id), t)) !=
            null ||
        !const {
          ProjectState.updateAvailable,
          ProjectState.maturing,
          ProjectState.installed,
          ProjectState.upToDate,
        }.contains(p.state);
    // One still inside its wait time is news, not something to act on yet.
    final version = TextStyle(
      color: p.state == ProjectState.updateAvailable ? t.accent : null,
      fontWeight: FontWeight.w600,
    );
    final versions = [
      for (final (text, strong) in box.line)
        TextSpan(text: text, style: strong ? version : null),
    ];
    final pick = box.pick;
    final best = pick?.asset;
    final install = box.install;
    final muted = t.caption;
    final failed = state.installFailed(p.id);
    // One filled button: Install or Update when it is there, else the next
    // step toward it.
    Widget step(String label, VoidCallback? onPressed) =>
        _StepButton(label, onPressed, main: install == null);
    return Container(
      padding: const EdgeInsets.all(UiSpace.md),
      decoration: BoxDecoration(
        color: t.muted,
        borderRadius: BorderRadius.circular(UiRadius.control),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: UiSpace.sm,
        children: [
          Wrap(
            spacing: UiSpace.sm,
            runSpacing: UiSpace.xs,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (showChip) StatusChip(status.$1, status.$2, on: t.muted),
              Text(
                checked == null
                    ? 'Not checked yet'
                    : 'Last checked ${formatAgo(now.difference(checked))}',
                style: t.caption,
              ),
            ],
          ),
          if (error != null)
            Text(error.plain, style: t.caption.copyWith(color: t.error)),
          if (error != null)
            TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: error.message));
                if (context.mounted) say(context, 'Copied.');
              },
              child: const Text('Copy details'),
            ),
          Text.rich(TextSpan(children: versions), style: t.mono),
          if (state.canChooseProgram(p))
            _WhichProgram(
              key: ValueKey('which-program-${p.id}'),
              name: p.name,
              candidates: p.app!.candidates,
              unlinked: p.app!.unlinked,
              onAnswer: (chosen) => state.linkProgram(p.id, chosen),
              main: install == null,
            ),
          if (pick != null && best == null && !pick.ambiguous)
            Text(
              release!.assets.isEmpty ? _noFiles : 'No file for your platforms',
              style: muted,
            ),
          if (job != null) DownloadPanel(state: state, job: job),
          if (failed != null)
            Text(failed.reason, style: t.caption.copyWith(color: t.error)),
          // A phone's card has no install control, so here it spans the box
          // and names the version it installs.
          if (install != null && isAndroid)
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const ValueKey('phone-install'),
                icon: const Icon(Icons.install_mobile),
                onPressed: () => installLatest(context, state, p),
                label: Text(
                  '$install ${state.updateNeedsDownload(p) ? release?.tag : p.downloadedTag}',
                ),
              ),
            ),
          Wrap(
            spacing: UiSpace.sm,
            runSpacing: UiSpace.sm,
            children: [
              if (install != null && !isAndroid)
                FilledButton(
                  onPressed: () => installLatest(context, state, p),
                  child: Text(install),
                ),
              // A phone installs the APK straight from Install or Update.
              if (job == null &&
                  best != null &&
                  (install == null || !isAndroid))
                step('Download', _downloader(state, p, release!, best)),
              if (job == null && box.extrasOnly)
                step('Download', () => state.downloadMissing(p)),
              if (job == null && pick != null && pick.ambiguous)
                step('Choose file', () async {
                  final asset = await chooseFile(context, p, release!, pick);
                  if (asset == null) return;
                  await state.rememberFile(
                    p,
                    release,
                    asset,
                    thenInstall: false,
                  );
                }),
              if (box.earlyReady)
                step('Update', () => installLatest(context, state, p))
              else if (job == null && early != null)
                step(
                  'Update now anyway',
                  () => _installEarly(context, state, p, early),
                ),
              if (failed != null) ...[
                OutlinedButton(
                  onPressed: () => showInstallDialog(context, state, p),
                  child: const Text('Show details'),
                ),
                OutlinedButton(
                  onPressed: () => state.installs.dismiss(p.id),
                  child: const Text('Dismiss'),
                ),
              ],
              if (box.folder case final folder?)
                OutlinedButton(
                  onPressed: () => openFolderOrSay(context, folder),
                  child: const Text('Open folder'),
                ),
              if (phoneApk(p) != null)
                OutlinedButton(
                  onPressed: () => sendToPhone(context, [p]),
                  child: const Text('Send to phone'),
                ),
              if (p.state == ProjectState.updateAvailable ||
                  p.state == ProjectState.maturing)
                OutlinedButton(
                  onPressed: () => state.markSeen(p.id),
                  child: const Text('Skip this release'),
                ),
              if (error != null || p.state == ProjectState.error)
                OutlinedButton(
                  onPressed: checking ? null : () => state.checkOne(p.id),
                  child: const Text('Retry'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A next step in the box: filled when it is the [main] one there.
class _StepButton extends StatelessWidget {
  const _StepButton(this.label, this.onPressed, {required this.main});

  final String label;
  final VoidCallback? onPressed;
  final bool main;

  @override
  Widget build(BuildContext context) => main
      ? FilledButton(onPressed: onPressed, child: Text(label))
      : OutlinedButton(onPressed: onPressed, child: Text(label));
}

/// Asks which of the programs that changed during its install a project is.
/// Once the answer was none of them, only says so, with a way to choose one
/// after all.
class _WhichProgram extends StatefulWidget {
  const _WhichProgram({
    super.key,
    required this.name,
    required this.candidates,
    required this.unlinked,
    required this.onAnswer,
    required this.main,
  });

  final String name;
  final List<InstalledProgram> candidates;
  final bool unlinked;

  /// Gets null for none of them.
  final ValueChanged<InstalledProgram?> onAnswer;

  /// Whether Confirm is the box's main button.
  final bool main;

  @override
  State<_WhichProgram> createState() => _WhichProgramState();
}

class _WhichProgramState extends State<_WhichProgram> {
  static const _none = InstalledProgram(name: '');
  InstalledProgram? _picked;

  /// Asked again after an answer of none.
  bool _again = false;

  void _confirm() {
    final picked = _picked;
    setState(() {
      _picked = null;
      _again = false;
    });
    widget.onAnswer(picked == _none ? null : picked);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.unlinked && !_again) {
      return Wrap(
        spacing: UiSpace.sm,
        runSpacing: UiSpace.xs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            'Not linked to an installed program.',
            style: context.ui.caption,
          ),
          OutlinedButton(
            onPressed: () => setState(() => _again = true),
            child: const Text('Choose program'),
          ),
        ],
      );
    }
    final candidates = widget.candidates;
    final single = candidates.length == 1;
    // A check can drop the picked one, once it is no longer installed.
    final ready = _picked == _none || candidates.contains(_picked);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(programsChanged(candidates.length)),
        Text(single ? 'Is it ${widget.name}?' : 'Which one is ${widget.name}?'),
        const SizedBox(height: UiSpace.sm),
        // The box's fill would hide the ink of anything behind it.
        Material(
          type: MaterialType.transparency,
          child: RadioGroup<InstalledProgram>(
            groupValue: _picked,
            onChanged: (v) => setState(() => _picked = v),
            child: Column(
              children: [
                // A package can bring along dozens of others.
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 240),
                  child: ListView.builder(
                    shrinkWrap: true,
                    padding: EdgeInsets.zero,
                    itemCount: candidates.length,
                    itemBuilder: (_, i) => _ProgramOption(
                      candidates[i],
                      single
                          ? 'Yes, it is ${candidates[i].label}'
                          : candidates[i].label,
                    ),
                  ),
                ),
                _ProgramOption(_none, switch (candidates.length) {
                  1 => 'No',
                  2 => 'Neither',
                  _ => 'None of these',
                }),
              ],
            ),
          ),
        ),
        const SizedBox(height: UiSpace.sm),
        Align(
          alignment: Alignment.centerRight,
          child: _StepButton(
            'Confirm',
            ready ? _confirm : null,
            main: widget.main,
          ),
        ),
      ],
    );
  }
}

class _ProgramOption extends StatelessWidget {
  const _ProgramOption(this.value, this.label);

  final InstalledProgram value;
  final String label;

  @override
  Widget build(BuildContext context) => RadioListTile<InstalledProgram>(
    contentPadding: EdgeInsets.zero,
    dense: true,
    value: value,
    title: Text(label, style: context.ui.body),
  );
}

/// Fetches a release still inside the wait time, then opens the install.
Future<void> _installEarly(
  BuildContext context,
  AppState state,
  Project p,
  Release release,
) async {
  final pick = pickAsset(
    release.assets,
    currentTarget(),
    pattern: p.assetPattern,
  );
  return installFile(context, state, p, release, pick);
}
