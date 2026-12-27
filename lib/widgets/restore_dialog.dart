import 'dart:async';

import 'package:flutter/material.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/installer.dart';
import '../theme/ui_tokens.dart';
import 'copy_details.dart';
import 'project_actions.dart' show say;

/// Asks, then puts [to] back in place of [p]'s installed version. [released]
/// is when it came out, where known.
Future<void> showRestoreDialog(
  BuildContext context,
  AppState state,
  Project p,
  KeptVersion to, {
  DateTime? released,
}) async {
  final done = await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (_) =>
        _RestoreDialog(state: state, project: p, to: to, released: released),
  );
  if (done != null && context.mounted) say(context, done);
}

class _RestoreDialog extends StatefulWidget {
  const _RestoreDialog({
    required this.state,
    required this.project,
    required this.to,
    required this.released,
  });

  final AppState state;
  final Project project;
  final KeptVersion to;
  final DateTime? released;

  @override
  State<_RestoreDialog> createState() => _RestoreDialogState();
}

class _RestoreDialogState extends State<_RestoreDialog> {
  bool _busy = false;
  InstallFailure? _failure;

  String get _to => widget.to.version;

  Future<void> _restore() async {
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      final warning = await widget.state.restore(
        widget.project.id,
        widget.to,
        released: widget.released,
      );
      if (!mounted) return;
      Navigator.pop(context, ['Restored $_to.', ?warning].join(' '));
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failure = e is InstallFailure
            ? e
            : InstallFailure(
                'The restore stopped unexpectedly.',
                'Try again. If that does not help, quit Repo Updater and open '
                    'it again.',
                details: '$e',
              );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final failure = _failure;
    return PopScope(
      // Closed half way, there would be nowhere to say how it went.
      canPop: !_busy,
      child: AlertDialog(
        title: Text('Restore $_to?'),
        content: SizedBox(
          width: UiSize.dialog,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: UiSpace.sm,
              children: [
                if (_busy) ...[
                  Text('Restoring $_to...'),
                  const LinearProgressIndicator(),
                ] else if (failure != null) ...[
                  Text(
                    failure.reason,
                    style: TextStyle(color: context.ui.error),
                  ),
                  Text(failure.tryThis),
                ] else
                  _Question(widget.project, _to),
              ],
            ),
          ),
        ),
        actions: [
          if (failure != null && failure.details.isNotEmpty)
            CopyDetails(failure),
          OutlinedButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: Text(failure == null ? 'Cancel' : 'Close'),
          ),
          FilledButton(
            onPressed: _busy ? null : () => unawaited(_restore()),
            child: Text(failure == null ? 'Restore' : 'Retry'),
          ),
        ],
      ),
    );
  }
}

/// What restoring version [to] of [project] changes.
class _Question extends StatelessWidget {
  const _Question(this.project, this.to);

  final Project project;
  final String to;

  @override
  Widget build(BuildContext context) {
    final from = project.installedVersion;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: UiSpace.sm,
      children: [
        Text('$from is replaced.'),
        Text(
          'Saves and settings in the app folder go back to when you last used '
          '$to. $from is kept with its own, so you can switch back until you '
          'update to another version.',
        ),
        if (project.autoInstall && project.isNewer(from, to))
          Text('Auto-install waits for a release newer than $from.'),
      ],
    );
  }
}
