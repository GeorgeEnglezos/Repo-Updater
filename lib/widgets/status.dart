import 'package:flutter/material.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/downloads.dart';
import '../services/format.dart';
import '../services/hosts.dart';
import '../services/installer.dart';
import '../services/maturity.dart';
import '../services/settings.dart';
import '../services/status_box.dart' show waitLabel;
import '../theme/ui_tokens.dart';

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
/// offline or rate limited keeps the old data but must not look current.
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
  if (ready) return ('Ready to install', t.success);
  return switch (error?.kind) {
    HostErrorKind.network => ('Not checked: offline', t.warning),
    HostErrorKind.rateLimited => ('Not checked: rate limited', t.warning),
    _ => statusOf(p, t, now: now, window: window),
  };
}

/// A download as a status, or null when there is none.
(String, Color)? downloadStatus(Download? download, UiTokens t) =>
    switch (download?.status) {
      null => null,
      DownloadStatus.queued => ('Queued', t.mutedForeground),
      DownloadStatus.running => ('Downloading', t.success),
      DownloadStatus.paused => ('Download paused', t.mutedForeground),
      DownloadStatus.failed => ('Download failed', t.error),
    };

/// An install as a status, or null when there is none.
(String, Color)? installStatus(InstallJob? job, UiTokens t) =>
    switch (job?.status) {
      null || InstallStatus.done => null,
      InstallStatus.queued => ('Queued', t.mutedForeground),
      InstallStatus.failed => ('Install failed', t.error),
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
      p.app != null && release != null ? 'Update ${release.tag}' : 'Update',
      t.info,
    ),
    ProjectState.maturing => (
      waitLabel(
        release == null
            ? Duration.zero
            : maturesIn(release, now: now, window: window),
        formatShortDuration,
      ),
      t.warning,
    ),
    ProjectState.paused => ('Paused', t.mutedForeground),
    ProjectState.archived => ('Archived', t.mutedForeground),
    ProjectState.noReleases =>
      release?.isPrerelease ?? false
          ? ('Only pre-releases', t.mutedForeground)
          : ('No releases', t.mutedForeground),
    ProjectState.checking => ('Checking', t.mutedForeground),
    // Good news, not an action: the accent is for what you click.
    ProjectState.installed => ('Installed', t.success),
    ProjectState.upToDate => ('Up to date', t.mutedForeground),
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
          1 => ', 1 error',
          _ => ', $errors errors',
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

/// A bordered line of text with one action.
class InfoBanner extends StatelessWidget {
  const InfoBanner({
    super.key,
    required this.text,
    required this.color,
    required this.action,
  });

  final String text;
  final Color color;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: UiSpace.md,
        vertical: UiSpace.xs,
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
          action,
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
            child: Icon(Icons.star, size: 16, color: context.ui.star),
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
  });

  final String label;
  final Color color;
  final int maxLines;

  /// Shown after the label, in its color.
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color.withValues(alpha: chipTint),
        borderRadius: BorderRadius.circular(UiRadius.control),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: UiSpace.sm,
          vertical: 2,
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
                    child: Icon(icon, size: 14, color: color),
                  ),
                ),
            ],
          ),
          maxLines: maxLines,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: color,
          ),
        ),
      ),
    );
  }
}

/// The small spinner that stands in for a button's label or icon while it
/// works.
class BusySpinner extends StatelessWidget {
  const BusySpinner({super.key, this.size = 16});

  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: const CircularProgressIndicator(strokeWidth: 2),
  );
}
