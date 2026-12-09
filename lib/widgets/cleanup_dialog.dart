import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;

import '../services/app_state.dart';
import '../services/cleanup.dart';
import '../services/format.dart';
import '../theme/ui_tokens.dart';
import 'project_actions.dart' show destructiveStyle;

/// Lists [AppState.leftovers] grouped by folder and returns the ones picked.
/// Old downloads start ticked; folders, which may hold an app's saves, never
/// do. Null when cancelled, empty when there was nothing to clean.
Future<List<Leftover>?> pickLeftovers(BuildContext context, AppState state) =>
    showDialog<List<Leftover>>(
      context: context,
      builder: (_) => _CleanupDialog(state),
    );

class _CleanupDialog extends StatefulWidget {
  const _CleanupDialog(this.state);

  final AppState state;

  @override
  State<_CleanupDialog> createState() => _CleanupDialogState();
}

class _CleanupDialogState extends State<_CleanupDialog> {
  List<Leftover>? _found;
  final _picked = <String>{};

  @override
  void initState() {
    super.initState();
    widget.state.leftovers().then((found) {
      if (!mounted) return;
      found.sort(
        (a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()),
      );
      setState(() {
        _found = found;
        _picked.addAll([
          for (final l in found)
            if (!l.folder) l.path,
        ]);
      });
    });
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
    if (found != null && found.isEmpty) {
      return AlertDialog(
        title: const Text('Nothing to clean up'),
        content: const Text(
          'Everything in the download folder belongs to a project.',
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context, const <Leftover>[]),
            child: const Text('OK'),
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
              style: TextStyle(fontSize: 14, color: t.mutedForeground),
            ),
        ],
      ),
      content: SizedBox(
        width: 600,
        height: 420,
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
          style: destructiveStyle(t),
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
    required this.bytes,
    this.bold = false,
    this.indent = false,
  });

  final bool? value;
  final ValueChanged<bool> onChanged;
  final String label;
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
    title: Text(
      label,
      overflow: TextOverflow.ellipsis,
      style: bold ? const TextStyle(fontWeight: FontWeight.w600) : null,
    ),
    secondary: Text(formatSize(bytes)),
  );
}
