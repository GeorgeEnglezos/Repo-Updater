import 'package:flutter/material.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/downloads.dart';
import '../services/format.dart';
import '../services/hosts.dart';
import '../services/installer.dart';
import '../services/maturity.dart';
import '../services/settings.dart';
import '../services/status_box.dart' show noReleasesYet;
import '../theme/ui_tokens.dart';

const _ready = 'Ready to install';
const _installed = 'Installed';
const _update = 'Update';

/// Whether a grid card's corner icon already says [status].
bool cornerSays((String, Color) status) =>
    status.$1 == _ready ||
    status.$1 == _installed ||
    status.$1.startsWith(_update);

/// The status of [p] as [state] has it now.
(String, Color) statusFor(
  AppState state,
  Project p,
  UiTokens t,
  DateTime now,
) => displayStatus(
  p,
  state.errorFor(p.id),
  t,
  now: now,
  window: state.settings.window,
  download: state.downloads.of(p.id),
  install: state.installs.of(p.id),
  ready: state.readyToInstall(p),
  missing: state.appMissing(p.id),
);

/// The status to show. A download comes first, then a failed last check:
/// one with no answer from the host keeps the old data but must not look
/// current.
(String, Color) displayStatus(
  Project p,
  HostError? error,
  UiTokens t, {
  required DateTime now,
  required Duration window,
  Download? download,
  InstallJob? install,
  bool ready = false,
  bool missing = false,
}) {
  final busy = downloadStatus(download, t) ?? installStatus(install, t);
  if (busy != null) return busy;
  if (missing) return ('App not found', t.warning);
  if (ready) return (_ready, t.accent);
  return switch (error?.kind) {
    HostErrorKind.network => ('Not checked: offline', t.warning),
    HostErrorKind.outage => ('Not checked: host down', t.warning),
    HostErrorKind.rateLimited => ('Not checked: rate limited', t.warning),
    _ => statusOf(p, t, now: now, window: window),
  };
}

/// A download as a status, or null when there is none.
(String, Color)? downloadStatus(Download? download, UiTokens t) =>
    switch (download?.status) {
      null => null,
      DownloadStatus.queued => ('Queued to download', t.mutedForeground),
      DownloadStatus.running => ('Downloading', t.foreground),
      DownloadStatus.paused => ('Download paused', t.mutedForeground),
      DownloadStatus.failed => ('Download failed', t.error),
    };

/// An install as a status, or null when there is none.
(String, Color)? installStatus(InstallJob? job, UiTokens t) =>
    switch (job?.status) {
      null || InstallStatus.done => null,
      InstallStatus.queued => ('Queued to install', t.mutedForeground),
      InstallStatus.failed => ('Install failed', t.error),
      _ when job!.restoring => ('Restoring', t.foreground),
      _ => ('Installing', t.foreground),
    };

/// One status per project.
(String, Color) statusOf(
  Project p,
  UiTokens t, {
  required DateTime now,
  required Duration window,
}) {
  final release = p.latestRelease;
  return switch (p.state) {
    ProjectState.error => ('Check failed', t.error),
    ProjectState.updateAvailable => (
      p.app != null && release != null ? '$_update ${release.tag}' : _update,
      t.accent,
    ),
    ProjectState.maturing => (
      waitLabel(
        release == null
            ? Duration.zero
            : maturesIn(release, now: now, window: window),
      ),
      t.warning,
    ),
    ProjectState.paused => ('Paused', t.mutedForeground),
    ProjectState.archived => ('Archived', t.mutedForeground),
    ProjectState.noReleases =>
      release?.isPrerelease ?? false
          ? ('Only pre-releases', t.mutedForeground)
          : (noReleasesYet, t.mutedForeground),
    // Turning checks back on asks again about a release already known.
    ProjectState.checking => (
      release == null ? 'Not checked yet' : 'Checking',
      t.mutedForeground,
    ),
    ProjectState.installed => (_installed, t.success),
    ProjectState.upToDate => ('Up to date', t.success),
  };
}

/// The line under a screen title: when the library was last checked.
/// With [of], it speaks for those projects only: the time all of them have
/// been checked since.
String checkedLabel(BuildContext context, AppState state, {List<Project>? of}) {
  final checked = checkedTime(state, of);
  if (checked == null) return 'Not checked yet';
  final report = state.lastReport;
  final errors = of?.where((p) => state.errorFor(p.id) != null).length ?? 0;
  final failed = of != null
      ? switch (errors) {
          0 => '',
          _ => ', ${plural(errors, 'error')}',
        }
      : report == null || report.errors.isEmpty
      ? ''
      : ', ${report.errorCount}';
  // An absolute time never goes stale while idle. Another day is named.
  final time = TimeOfDay.fromDateTime(checked).format(context);
  final today = DateUtils.isSameDay(checked, state.clock());
  final when = today
      ? 'at $time'
      : '${MaterialLocalizations.of(context).formatShortMonthDay(checked)} at $time';
  return 'Checked $when$failed';
}

/// When the library, or every project in [of], was last checked.
DateTime? checkedTime(AppState state, [List<Project>? of]) {
  if (of == null) return state.lastChecked;
  DateTime? oldest;
  for (final p in of) {
    final at = state.askedAt(p.id) ?? state.lastChecked;
    if (at == null) return null;
    if (oldest == null || at.isBefore(oldest)) oldest = at;
  }
  return oldest;
}

/// What a pause says, for the banner and Settings.
String pausedLabel(BuildContext context, DateTime? until) {
  if (until == null || isForever(until)) {
    return 'Automatic checks and updates are paused until you resume them.';
  }
  final midnight = DateTime(until.year, until.month, until.day);
  final time = until == midnight
      ? 'tomorrow'
      : TimeOfDay.fromDateTime(until).format(context);
  return 'Automatic checks and updates are paused until $time.';
}

/// A bordered line of text, with one action where there is one to offer.
class InfoBanner extends StatelessWidget {
  const InfoBanner({
    super.key,
    required this.text,
    required this.color,
    this.action,
  });

  final String text;
  final Color color;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: UiSpace.md,
        // Enough for text alone on a line, when the action wraps under it.
        vertical: UiSpace.sm,
      ),
      decoration: BoxDecoration(
        border: Border.all(color: color),
        borderRadius: BorderRadius.circular(UiRadius.control),
      ),
      child: Wrap(
        spacing: UiSpace.sm,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(text, style: TextStyle(color: t.foreground)),
          ?action,
        ],
      ),
    );
  }
}

/// The project's star count and a yellow star. Screen readers hear "n stars".
class StarCount extends StatelessWidget {
  const StarCount(this.stars, {super.key, this.style});

  final int stars;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final count = formatCount(stars);
    return Semantics(
      label: '$count stars',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: UiSpace.xs,
        children: [
          Flexible(
            child: Text(
              count,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
          // Digits sit above the middle of their line, so lift the star to match.
          Transform.translate(
            offset: const Offset(0, -1),
            child: Icon(
              Icons.star,
              size: UiSize.iconSmall,
              color: context.ui.star,
            ),
          ),
        ],
      ),
    );
  }
}

/// Tinted label: the text carries the meaning, color is never the only signal.
class StatusChip extends StatelessWidget {
  const StatusChip(
    this.label,
    this.color, {
    super.key,
    this.maxLines = 1,
    this.icon,
    this.on,
  });

  final String label;
  final Color color;

  /// The surface it sits on, when that is not a card.
  final Color? on;
  final int maxLines;

  /// Shown after the label, in its color.
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return DecoratedBox(
      decoration: BoxDecoration(
        // Over the surface's own color, so a picked row doesn't show through and
        // take contrast from the label.
        color: Color.alphaBlend(
          color.withValues(alpha: chipTint),
          on ?? t.card,
        ),
        borderRadius: BorderRadius.circular(UiRadius.control),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: UiSpace.sm,
          vertical: UiSpace.xxs,
        ),
        child: Text.rich(
          TextSpan(
            text: label,
            children: [
              if (icon case final icon?)
                WidgetSpan(
                  alignment: PlaceholderAlignment.middle,
                  child: Padding(
                    padding: const EdgeInsets.only(left: UiSpace.xs),
                    child: Icon(icon, size: UiSize.iconSmall, color: color),
                  ),
                ),
            ],
          ),
          maxLines: maxLines,
          overflow: TextOverflow.ellipsis,
          style: t.caption.copyWith(fontWeight: FontWeight.w500, color: color),
        ),
      ),
    );
  }
}

/// Shown where content could not be loaded.
class LoadFailed extends StatelessWidget {
  const LoadFailed(this.message, {super.key, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: UiSpace.md,
    children: [
      Text(message, style: TextStyle(color: context.ui.error)),
      OutlinedButton(onPressed: onRetry, child: const Text('Retry')),
    ],
  );
}

/// The small spinner that stands in for a button's label or icon while it
/// works.
class BusySpinner extends StatelessWidget {
  const BusySpinner({super.key});

  @override
  Widget build(BuildContext context) => const SizedBox.square(
    dimension: UiSize.icon,
    child: CircularProgressIndicator(strokeWidth: 2),
  );
}

/// A quiet box for a side remark with a button, where [InfoBanner] would shout.
class MutedNote extends StatelessWidget {
  const MutedNote({super.key, required this.child, required this.action});

  final Widget child;
  final Widget action;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: context.ui.muted,
      borderRadius: BorderRadius.circular(UiRadius.control),
    ),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(
        UiSpace.md,
        UiSpace.sm,
        UiSpace.sm,
        UiSpace.sm,
      ),
      child: Row(
        spacing: UiSpace.sm,
        children: [
          Expanded(child: child),
          action,
        ],
      ),
    ),
  );
}
