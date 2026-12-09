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
        (downloadStatus(state.downloads.of(p.id), t) ??
                installStatus(state.installs.of(p.id), t)) !=
            null ||
        !const {
          ProjectState.updateAvailable,
          ProjectState.maturing,
          ProjectState.installed,
          ProjectState.upToDate,
        }.contains(p.state);
    // Green: a version waiting is state, not something to press.
    final accent = TextStyle(color: t.success, fontWeight: FontWeight.w600);
    final versions = [
      for (final (text, strong) in box.line)
        TextSpan(text: text, style: strong ? accent : null),
    ];
    final pick = box.pick;
    final best = pick?.asset;
    final install = box.install;
    final muted = TextStyle(fontSize: 13, color: t.mutedForeground);
    final failed = state.installFailed(p.id);
    // One filled button: Install or Update when it is there, else the next
    // step toward it.
    Widget step(String label, VoidCallback? onPressed) => install == null
        ? FilledButton(onPressed: onPressed, child: Text(label))
        : OutlinedButton(onPressed: onPressed, child: Text(label));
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
              if (showChip) StatusChip(status.$1, status.$2),
              Text(
                checked == null
                    ? 'Not checked yet'
                    : 'Last checked ${formatAgo(now.difference(checked))}',
                style: TextStyle(fontSize: 13, color: t.mutedForeground),
              ),
            ],
          ),
          if (error != null)
            Text(error.plain, style: TextStyle(color: t.error, fontSize: 13)),
          if (error != null)
            TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: error.message));
                if (context.mounted) say(context, 'Copied.');
              },
              child: const Text('Copy details'),
            ),
          Text.rich(
            TextSpan(children: versions),
            style: const TextStyle(fontFamily: UiFont.mono, fontSize: 15),
          ),
          if (pick != null && best == null && !pick.ambiguous)
            Text(
              release!.assets.isEmpty
                  ? _noFiles
                  : pick.reason.isEmpty
                  ? 'No file for your platforms'
                  : pick.reason,
              style: muted,
            ),
          if (job != null) DownloadPanel(state: state, job: job),
          if (failed != null)
            Text(failed.reason, style: TextStyle(color: t.error, fontSize: 13)),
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
                  if (asset == null || !context.mounted) return;
                  _downloader(state, p, release, asset)?.call();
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
                  onPressed: () => showInstallSheet(context, state, p),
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
  final asset = pick.asset ?? await chooseFile(context, p, release, pick);
  if (asset != null) state.downloadThenInstall(p, release, asset);
}
