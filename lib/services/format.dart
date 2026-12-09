import '../models/project.dart';

String formatCount(int n) => n < 1000
    ? '$n'
    : n < 999950
    ? '${(n / 1000).toStringAsFixed(1)}k'
    : '${(n / 1e6).toStringAsFixed(1)}M';

String formatAge(Duration d) {
  // A date ahead of this clock reads as just now, not as a negative age.
  if (d.isNegative) return '0 min';
  if (d.inDays >= 1) return '${d.inDays} ${d.inDays == 1 ? 'day' : 'days'}';
  if (d.inHours >= 1) return '${d.inHours} h';
  return '${d.inMinutes} min';
}

String formatAgo(Duration d) => '${formatAge(d)} ago';

/// Whole hours only, for tight spots like card chips ("in 5h").
String formatShortDuration(Duration d) =>
    d.inHours >= 1 ? '${d.inHours}h' : '${d.inMinutes}m';

String formatDuration(Duration d) => d.inHours >= 1
    ? '${d.inHours}h ${d.inMinutes.remainder(60)}m'
    : '${d.inMinutes}m';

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
    '${formatCount(a.downloads)} ${a.downloads == 1 ? 'download' : 'downloads'}',
].join(' · ');
