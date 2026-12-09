import 'package:flutter/material.dart';

import '../services/app_state.dart';
import '../services/device.dart';
import '../services/repo_ref.dart';
import '../theme/ui_tokens.dart';
import '../widgets/import_progress.dart';

/// Add one or many repository links. Each link is
/// checked against its host before it is added; the dialog then says what
/// happened to every line. A phone gets a bottom sheet that rides above the
/// keyboard instead.
Future<void> showAddDialog(
  BuildContext context,
  AppState state, {
  String? folderId,
}) {
  if (isAndroid) {
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _AddDialog(state: state, folderId: folderId, sheet: true),
    );
  }
  return showDialog<void>(
    context: context,
    builder: (_) => _AddDialog(state: state, folderId: folderId),
  );
}

/// Asks for a name and creates the folder.
Future<void> showNewFolderDialog(BuildContext context, AppState state) async {
  var name = '';
  bool taken() => state.folders.any(
    (f) => f.name.toLowerCase() == name.trim().toLowerCase(),
  );
  bool usable() => name.trim().isNotEmpty && !taken();
  final created = await showDialog<String>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setState) => AlertDialog(
        title: const Text('New folder'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: UiSpace.xs,
          children: [
            const Text('Folder name'),
            TextField(
              autofocus: true,
              decoration: InputDecoration(
                errorText: taken() ? 'A folder already has this name.' : null,
              ),
              onChanged: (v) => setState(() => name = v),
              onSubmitted: (_) {
                if (usable()) Navigator.pop(dialogContext, name);
              },
            ),
          ],
        ),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: usable()
                ? () => Navigator.pop(dialogContext, name)
                : null,
            child: const Text('Create'),
          ),
        ],
      ),
    ),
  );
  if (created != null) await state.createFolder(created);
}

class _AddDialog extends StatefulWidget {
  const _AddDialog({required this.state, this.folderId, this.sheet = false});

  final AppState state;
  final String? folderId;

  /// Laid out for a bottom sheet rather than a dialog.
  final bool sheet;

  @override
  State<_AddDialog> createState() => _AddDialogState();
}

class _AddDialogState extends State<_AddDialog> {
  final _text = TextEditingController();
  late String? _folderId = widget.folderId;
  bool _busy = false;
  bool _stopping = false;
  (int, int) _progress = (0, 0);
  AddReport? _report;
  final _resultKey = GlobalKey();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    setState(() {
      _busy = true;
      _stopping = false;
      _progress = (0, 0);
    });
    final report = await widget.state.addLinks(
      _text.text,
      folderId: _folderId,
      onProgress: (done, total) {
        if (mounted) setState(() => _progress = (done, total));
      },
      stop: () => _stopping,
    );
    if (!mounted) return;
    final clean =
        report.duplicates.isEmpty &&
        report.invalid.isEmpty &&
        report.failed.isEmpty &&
        report.untried.isEmpty;
    if (clean && report.added.isNotEmpty) {
      Navigator.pop(context);
      final names = report.added.length > 3
          ? '${report.added.length} projects'
          : report.added.join(', ');
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Added $names')));
      return;
    }
    setState(() {
      _busy = false;
      _report = report;
      _text.text = [
        ...report.invalid,
        ...report.failed.keys,
        ...report.untried,
      ].join('\n');
    });
    // On a short screen, or with the keyboard up, bring the result into view.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final result = _resultKey.currentContext;
      if (result != null) Scrollable.ensureVisible(result);
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final report = _report;
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Paste links, one per line'),
        const SizedBox(height: UiSpace.xs),
        TextField(
          controller: _text,
          autofocus: true,
          minLines: 6,
          maxLines: 8,
          enabled: !_busy,
          // Links, not prose: phone keyboards must not reshape them.
          keyboardType: TextInputType.url,
          textInputAction: TextInputAction.newline,
          autocorrect: false,
          enableSuggestions: false,
          textCapitalization: TextCapitalization.none,
          onChanged: (_) => setState(() {}),
          style: const TextStyle(fontFamily: UiFont.mono, fontSize: 14),
          decoration: const InputDecoration(
            hintText:
                'github.com/owner/repo\ngitlab.com/group/repo\ncodeberg.org/owner/repo',
          ),
        ),
        if (_busy)
          Padding(
            padding: const EdgeInsets.only(top: UiSpace.sm),
            child: ImportProgress(
              done: _progress.$1,
              total: _progress.$2,
              onStop: _stopping ? null : () => setState(() => _stopping = true),
            ),
          ),
        if (report != null)
          Padding(
            key: _resultKey,
            padding: const EdgeInsets.only(top: UiSpace.xs),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (report.untried.length case final n when n > 0)
                  Text(
                    n == 1
                        ? 'Stopped. 1 link was not tried.'
                        : 'Stopped. $n links were not tried.',
                    style: TextStyle(fontSize: 13, color: t.warning),
                  ),
                for (final name in report.added)
                  _ResultRow(
                    name,
                    'Added',
                    Icons.check_circle_outline,
                    t.success,
                  ),
                for (final line in report.duplicates)
                  _ResultRow(
                    line,
                    'Already in library',
                    Icons.info_outline,
                    t.mutedForeground,
                  ),
                for (final line in report.invalid)
                  _ResultRow(
                    line,
                    'Not a repository link',
                    Icons.warning_amber_outlined,
                    t.warning,
                  ),
                for (final e in report.failed.entries)
                  _ResultRow(e.key, e.value, Icons.error_outline, t.error),
                if (report.invalid.isNotEmpty || report.failed.isNotEmpty)
                  Text(
                    'The lines that were not added are left above to fix.',
                    style: TextStyle(fontSize: 12, color: t.mutedForeground),
                  ),
              ],
            ),
          ),
        const SizedBox(height: UiSpace.xs),
        Text(
          'A star list, user, org or group link becomes a folder: github.com/stars/you/lists/tools, github.com/acme',
          style: TextStyle(fontSize: 13, color: t.mutedForeground),
        ),
        if (_folderId != null &&
            _text.text
                .split(RegExp(r'[\s,]+'))
                .any((t) => parseGroupRef(t) != null))
          Text(
            'A list, user or group link makes its own folder, not the one '
            'picked below.',
            style: TextStyle(fontSize: 13, color: t.warning),
          ),
        const SizedBox(height: UiSpace.md),
        if (widget.state.folders.isNotEmpty) const Text('Folder'),
        if (widget.state.folders.isNotEmpty)
          DropdownButtonFormField<String?>(
            initialValue: _folderId,
            style: TextStyle(
              fontFamily: UiFont.sans,
              fontSize: 14,
              color: t.foreground,
            ),
            isExpanded: true,
            items: [
              const DropdownMenuItem(value: null, child: Text('No folder')),
              for (final f in widget.state.folders)
                DropdownMenuItem(value: f.id, child: Text(f.name)),
            ],
            onChanged: _busy ? null : (v) => setState(() => _folderId = v),
          ),
      ],
    );
    final actions = [
      OutlinedButton(
        onPressed: _busy ? null : () => Navigator.pop(context),
        child: const Text('Close'),
      ),
      FilledButton(
        onPressed: _busy || _text.text.trim().isEmpty ? null : _add,
        child: const Text('Add'),
      ),
    ];
    const title = Text('Add repositories');
    if (!widget.sheet) {
      return AlertDialog(
        // Many failed lines plus a phone keyboard must scroll, not overflow.
        scrollable: true,
        title: title,
        content: SizedBox(width: 480, child: body),
        actions: actions,
      );
    }
    // Title and buttons stay put, as in the dialog; only the body scrolls.
    return Padding(
      padding: EdgeInsets.fromLTRB(
        UiSpace.lg,
        0,
        UiSpace.lg,
        UiSpace.lg + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DefaultTextStyle(
            style: DialogTheme.of(context).titleTextStyle!,
            child: title,
          ),
          const SizedBox(height: UiSpace.md),
          Flexible(child: SingleChildScrollView(child: body)),
          const SizedBox(height: UiSpace.lg),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            spacing: UiSpace.sm,
            children: actions,
          ),
        ],
      ),
    );
  }
}

/// One submitted line and what happened to it.
class _ResultRow extends StatelessWidget {
  const _ResultRow(this.line, this.outcome, this.icon, this.color);

  final String line;
  final String outcome;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: UiSpace.xs,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(icon, size: 16, color: color),
          ),
          Expanded(
            child: Wrap(
              spacing: UiSpace.xs,
              children: [
                Text(
                  line,
                  style: const TextStyle(fontFamily: UiFont.mono, fontSize: 13),
                ),
                Text(outcome, style: TextStyle(fontSize: 13, color: color)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
