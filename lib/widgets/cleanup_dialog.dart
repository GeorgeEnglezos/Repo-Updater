import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;

import '../services/app_state.dart';
import '../services/cleanup.dart';
import '../services/format.dart';
import '../theme/ui_tokens.dart';
import 'status.dart';

/// Lists [AppState.leftovers] grouped by folder and returns the ones picked.
/// Those that are [pickedAtFirst] start ticked. Null when cancelled, empty when there was nothing to clean.
Future<List<Leftover>?> pickLeftovers(BuildContext context, AppState state) =>
    showDialog<List<Leftover>>(
      context: context,
      builder: (_) => _CleanupDialog(state),
    );

/// Fixed, so the dialog keeps its size once the scan ends.
const _listHeight = 420.0;

class _CleanupDialog extends StatefulWidget {
  const _CleanupDialog(this.state);

  final AppState state;

  @override
  State<_CleanupDialog> createState() => _CleanupDialogState();
}

class _CleanupDialogState extends State<_CleanupDialog> {
  List<Leftover>? _found;
  bool _failed = false;
  final _picked = <String>{};

  @override
  void initState() {
    super.initState();
    unawaited(_scan());
  }

  Future<void> _scan() async {
    final List<Leftover> found;
    try {
      found = await widget.state.leftovers();
    } on Object {
      if (mounted) setState(() => _failed = true);
      return;
    }
    if (!mounted) return;
    found.sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));
    setState(() {
      _found = found;
      _picked.addAll([
        for (final l in found)
          if (pickedAtFirst(l)) l.path,
      ]);
    });
  }

  void _retry() {
    setState(() => _failed = false);
    unawaited(_scan());
  }

  String get _root => widget.state.rootOf(widget.state.settings.downloadFolder);

  void _toggle(Iterable<Leftover> ls, bool on) => setState(() {
    for (final l in ls) {
      on ? _picked.add(l.path) : _picked.remove(l.path);
    }
  });

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final found = _found;
    final bin = widget.state.installs.binName;
    if (_failed) {
      return AlertDialog(
        title: const Text('Clean up downloads'),
        // Without the library there is nothing to retry until a restart.
        content: switch (widget.state.savingHeld) {
          final held? => Text(held),
          null => LoadFailed(
            "Couldn't look through the download folder.",
            onRetry: _retry,
          ),
        },
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      );
    }
    if (found != null && found.isEmpty) {
      return AlertDialog(
        title: const Text('Nothing to clean up'),
        content: const Text(
          'Everything in the download folder belongs to a project.',
        ),
        actions: [
          FilledButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, const <Leftover>[]),
            child: const Text('Close'),
          ),
        ],
      );
    }
    final groups = <String, List<Leftover>>{};
    for (final l in found ?? const <Leftover>[]) {
      final dir = path.relative(path.dirname(l.path), from: _root);
      groups.putIfAbsent(dir == '.' ? 'Download folder' : dir, () => []).add(l);
    }
    final rows = <Widget>[
      for (final MapEntry(key: name, value: ls) in groups.entries) ...[
        _Row(
          key: ValueKey('group:$name'),
          value: switch (ls.where((l) => _picked.contains(l.path)).length) {
            0 => false,
            final n when n == ls.length => true,
            _ => null,
          },
          onChanged: (on) => _toggle(ls, on),
          label: name,
          fullPath: path.dirname(ls.first.path),
          bytes: ls.fold(0, (s, l) => s + l.bytes),
          bold: true,
        ),
        for (final l in ls)
          _Row(
            key: ValueKey(l.path),
            value: _picked.contains(l.path),
            onChanged: (on) => _toggle([l], on),
            label: l.folder
                ? '${path.basename(l.path)} (folder)'
                : path.basename(l.path),
            note: !isHalfFinished(l)
                ? null
                : pickedAtFirst(l)
                ? 'Half-finished file'
                : 'Half-finished file, possibly from another program',
            fullPath: l.path,
            bytes: l.bytes,
            indent: true,
          ),
      ],
    ];
    final total = found?.fold(0, (s, l) => s + l.bytes) ?? 0;
    final picked = [
      for (final l in found ?? const <Leftover>[])
        if (_picked.contains(l.path)) l,
    ];
    return AlertDialog(
      title: Row(
        children: [
          const Expanded(child: Text('Clean up downloads')),
          if (found != null)
            Text(
              '${formatSize(total)} found',
              style: t.body.copyWith(color: t.mutedForeground),
            ),
        ],
      ),
      content: SizedBox(
        width: UiSize.dialogWide,
        height: _listHeight,
        child: found == null
            ? const Center(child: CircularProgressIndicator())
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Files and folders no project uses, like old versions. '
                    "Folders start unticked: they can hold an app's saves.",
                    style: TextStyle(color: t.mutedForeground),
                  ),
                  const SizedBox(height: UiSpace.sm),
                  Expanded(
                    child: ListView.builder(
                      itemCount: rows.length,
                      itemBuilder: (_, i) => rows[i],
                    ),
                  ),
                  const Divider(height: UiSpace.lg),
                  Text(
                    'Selected: ${formatSize(picked.fold(0, (s, l) => s + l.bytes))}',
                  ),
                ],
              ),
      ),
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        OutlinedButton(
          style: t.destructiveButton,
          onPressed: picked.isEmpty
              ? null
              : () => Navigator.pop(context, picked),
          child: Text('Move to $bin'),
        ),
      ],
    );
  }
}

/// One line of the list: a folder group, or a file or folder in it.
class _Row extends StatelessWidget {
  const _Row({
    super.key,
    required this.value,
    required this.onChanged,
    required this.label,
    this.note,
    required this.fullPath,
    required this.bytes,
    this.bold = false,
    this.indent = false,
  });

  final bool? value;
  final ValueChanged<bool> onChanged;
  final String label;
  final String? note;

  /// The label is cut on a narrow line, so the tooltip has all of it.
  final String fullPath;
  final int bytes;
  final bool bold;
  final bool indent;

  @override
  Widget build(BuildContext context) => CheckboxListTile(
    dense: true,
    tristate: value == null,
    value: value,
    onChanged: (v) => onChanged(v ?? false),
    controlAffinity: ListTileControlAffinity.leading,
    contentPadding: EdgeInsets.only(left: indent ? UiSpace.xl : 0),
    title: Tooltip(
      message: fullPath,
      child: Text(
        label,
        overflow: TextOverflow.ellipsis,
        style: bold ? const TextStyle(fontWeight: FontWeight.w600) : null,
      ),
    ),
    subtitle: note == null ? null : Text(note!),
    secondary: Text(formatSize(bytes)),
  );
}
