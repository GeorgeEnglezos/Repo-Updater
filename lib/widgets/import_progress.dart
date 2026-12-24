import 'package:flutter/material.dart';

import '../services/app_state.dart' show AddReport;
import '../services/format.dart';
import '../theme/ui_tokens.dart';

/// How far an add has come, with a way to end it. What is in stays in.
class ImportProgress extends StatelessWidget {
  const ImportProgress({
    super.key,
    required this.done,
    required this.total,
    required this.onStop,
  });

  final int done;
  final int total;

  /// Null once Stop has been pressed.
  final VoidCallback? onStop;

  @override
  Widget build(BuildContext context) => Row(
    spacing: UiSpace.sm,
    children: [
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: UiSpace.xs,
          children: [
            Text(total == 0 ? 'Reading the list...' : 'Adding $done of $total'),
            LinearProgressIndicator(value: total == 0 ? null : done / total),
          ],
        ),
      ),
      OutlinedButton(
        onPressed: onStop,
        child: Text(onStop == null ? 'Stopping...' : 'Stop'),
      ),
    ],
  );
}

/// What an import did, listing what could not be added.
String importSummary(AddReport report) {
  // Projects already in the library still join the new folder.
  final count = report.added.length + report.joined;
  final stopped = report.untried.isEmpty ? '' : ' Stopped before the rest.';
  final added = 'Imported ${plural(count, 'project')}.$stopped';
  if (report.failed.isEmpty) return added;
  return [
    '$added ${report.failed.length} couldn\'t be added:',
    for (final MapEntry(key: link, value: why) in report.failed.entries)
      '$link: $why',
  ].join('\n');
}
