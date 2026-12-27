import '../models/project.dart';

String formatCount(int n) => n < 1000
    ? '$n'
    : n < 999950
    ? '${(n / 1000).toStringAsFixed(1)}k'
    : '${(n / 1e6).toStringAsFixed(1)}M';

/// The largest unit only, as it has to fit a card's chip.
String formatDuration(Duration d) {
  if (d.inDays >= 1) return plural(d.inDays, 'day');
  if (d.inHours >= 1) return '${d.inHours} h';
  if (d.inMinutes >= 1) return '${d.inMinutes} min';
  return 'under a minute';
}

/// [formatDuration] of what is still to come, rounded up: over by then.
String formatWait(Duration d) {
  final unit = d.inDays >= 1
      ? const Duration(days: 1)
      : d.inHours >= 1
      ? const Duration(hours: 1)
      : const Duration(minutes: 1);
  return formatDuration(
    d < unit ? d : unit * (d.inMicroseconds / unit.inMicroseconds).ceil(),
  );
}

/// How long ago something was. A date ahead of this clock counts as now.
String formatAgo(Duration d) =>
    d.inMinutes < 1 ? 'just now' : '${formatDuration(d)} ago';

/// When a release still inside its wait counts, inside a sentence.
String readyIn(Duration left) => 'ready ${_when(left)}';

/// [readyIn] on its own, as on a chip.
String waitLabel(Duration left) => 'Ready ${_when(left)}';

/// Only a check offers a release, so one whose wait is over needs the next.
String _when(Duration left) =>
    left > Duration.zero ? 'in ${formatWait(left)}' : 'at next check';

/// The unit steps up before a smaller one would round to 1000.
String formatSize(int bytes) => bytes >= 999950000
    ? '${(bytes / 1e9).toStringAsFixed(1)} GB'
    : bytes > 999000
    ? '${(bytes / 1e6).toStringAsFixed(1)} MB'
    : '${(bytes / 1e3).ceil()} KB';

/// Size and download count, leaving out what the host didn't report.
String assetFacts(Asset a) => [
  if (a.sizeBytes > 0) formatSize(a.sizeBytes),
  if (a.downloads > 0)
    '${formatCount(a.downloads)} ${noun(a.downloads, 'download')}',
].join(' · ');

/// Why the app asks which of [n] programs a project is.
String programsChanged(int n) {
  const words = ['One', 'Two', 'Three', 'Four', 'Five', 'Six', 'Seven'];
  final count = n <= words.length ? words[n - 1] : '$n';
  return '$count ${noun(n, 'program')} changed during the install.';
}

/// "1 project", "2 projects". [many] is for more than an added s.
String plural(int n, String one, [String? many]) => '$n ${noun(n, one, many)}';

/// [plural] without its number, for one written another way.
String noun(int n, String one, [String? many]) =>
    n == 1 ? one : many ?? '${one}s';
