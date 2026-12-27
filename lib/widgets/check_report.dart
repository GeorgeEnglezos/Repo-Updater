import 'package:flutter/material.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/update_checker.dart';
import '../theme/ui_tokens.dart';
import 'status.dart';

/// The Check report: how the last round went, with the
/// reason for each error.
Future<void> showCheckReport(BuildContext context, CheckReport report) =>
    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final t = dialogContext.ui;
        return AlertDialog(
          title: const Text('Check report'),
          content: SizedBox(
            width: UiSize.dialog,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(report.summary),
                if (report.errors.isNotEmpty)
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      padding: const EdgeInsets.only(top: UiSpace.md),
                      itemCount: report.errors.length,
                      itemBuilder: (_, i) {
                        final (name, reason) = report.errors[i];
                        return Padding(
                          padding: const EdgeInsets.only(bottom: UiSpace.sm),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(name),
                              Text(
                                reason,
                                style: TextStyle(color: t.mutedForeground),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            FilledButton(
              autofocus: true,
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
          ],
        );
      },
    );

/// The line under a screen title. Once a round has finished it opens that
/// round's report, because the popup that offered it fades.
class CheckedLine extends StatelessWidget {
  const CheckedLine(this.state, {super.key, this.of});

  final AppState state;

  /// A folder's projects, or null for the whole library.
  final List<Project>? of;

  @override
  Widget build(BuildContext context) {
    // The report is about the last full check, so a folder showing another
    // time doesn't offer it.
    final report = checkedTime(state, of) == state.lastChecked
        ? state.lastReport
        : null;
    final color = context.ui.mutedForeground;
    final text = Text(
      checkedLabel(context, state, of: of),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: color,
        decoration: report == null ? null : TextDecoration.underline,
        decorationColor: color,
      ),
    );
    if (report == null) return text;
    return Tooltip(
      message: 'Open the check report',
      child: Semantics(
        button: true,
        child: InkWell(
          onTap: () => showCheckReport(context, report),
          // A line of text is too small a target on its own.
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: UiSize.control),
            child: Align(widthFactor: 1, heightFactor: 1, child: text),
          ),
        ),
      ),
    );
  }
}
