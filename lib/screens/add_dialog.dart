import 'dart:async';

import 'package:flutter/material.dart';

import '../services/app_state.dart';
import '../services/format.dart';
import '../services/repo_ref.dart';
import '../theme/ui_tokens.dart';
import '../widgets/import_progress.dart';
import '../widgets/link_adder.dart';

/// Add one or many repository links. Each link is
/// checked against its host before it is added; the dialog then says what
/// happened to every line. A phone's width gets a bottom sheet that rides
/// above the keyboard instead.
Future<void> showAddDialog(
  BuildContext context,
  AppState state, {
  String? folderId,
}) {
  if (context.layout == UiLayout.phone) {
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
  late final _adder = LinkAdder(widget.state)
    ..addListener(() => setState(() {}));
  late String? _folderId = widget.folderId;
  AddReport? _report;
  final _resultKey = GlobalKey();

  @override
  void dispose() {
    _adder.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final report = await _adder.add(folderId: _folderId);
    if (report == null || !mounted) return;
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
    setState(() => _report = report);
    // On a short screen, or with the keyboard up, bring the result into view.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final result = _resultKey.currentContext;
      if (result != null) unawaited(Scrollable.ensureVisible(result));
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final report = _report;
    final folder = widget.state.folderById(_folderId ?? '');
    final busy = _adder.busy;
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Paste links, one per line'),
        const SizedBox(height: UiSpace.xs),
        AddOnCtrlEnter(
          onAdd: _add,
          child: TextField(
            controller: _adder.link,
            autofocus: true,
            minLines: 6,
            maxLines: 8,
            enabled: !busy,
            // Links, not prose: phone keyboards must not reshape them.
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.newline,
            autocorrect: false,
            enableSuggestions: false,
            textCapitalization: TextCapitalization.none,
            style: t.mono.copyWith(
              color: busy ? Theme.of(context).disabledColor : null,
            ),
            decoration: const InputDecoration(
              hintText:
                  'github.com/owner/repo\ngitlab.com/group/repo\ncodeberg.org/owner/repo',
            ),
          ),
        ),
        if (busy)
          Padding(
            padding: const EdgeInsets.only(top: UiSpace.sm),
            child: ImportProgress(
              done: _adder.progress.$1,
              total: _adder.progress.$2,
              onStop: _adder.stopping ? null : _adder.stop,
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
                    'Stopped. ${plural(n, 'link was', 'links were')} not '
                    'tried.',
                    style: t.caption.copyWith(color: t.warning),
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
                    LinkAdder.duplicate,
                    Icons.info_outline,
                    t.mutedForeground,
                  ),
                for (final line in report.invalid)
                  _ResultRow(
                    line,
                    LinkAdder.invalid,
                    Icons.warning_amber_outlined,
                    t.warning,
                  ),
                for (final e in report.failed.entries)
                  _ResultRow(e.key, e.value, Icons.error_outline, t.error),
                // Empty when only repositories of a pasted group failed.
                if (_adder.links.isNotEmpty &&
                    (report.invalid.isNotEmpty || report.failed.isNotEmpty))
                  Text(
                    'The lines that were not added are left above to fix.',
                    style: t.caption,
                  ),
              ],
            ),
          ),
        const SizedBox(height: UiSpace.xs),
        Text(
          'A star list, user, org or group link becomes a folder: github.com/stars/you/lists/tools, github.com/acme',
          style: t.caption,
        ),
        if (folder != null &&
            !widget.state.isUnlinked(folder) &&
            _adder.links.any((t) => parseGroupRef(t) != null))
          Text(
            'A list, user or group link makes its own folder, not the one '
            'picked below.',
            style: t.caption.copyWith(color: t.warning),
          ),
        const SizedBox(height: UiSpace.md),
        if (widget.state.folders.isNotEmpty) const Text('Folder'),
        if (widget.state.folders.isNotEmpty)
          DropdownButtonFormField<String?>(
            initialValue: _folderId,
            style: t.body,
            isExpanded: true,
            items: [
              const DropdownMenuItem(value: null, child: Text('No folder')),
              for (final f in widget.state.folders)
                DropdownMenuItem(value: f.id, child: Text(f.name)),
            ],
            onChanged: busy ? null : (v) => setState(() => _folderId = v),
          ),
      ],
    );
    final actions = [
      OutlinedButton(
        onPressed: busy ? null : () => Navigator.pop(context),
        child: const Text('Close'),
      ),
      FilledButton(
        onPressed: busy || _adder.links.isEmpty ? null : _add,
        child: const Text('Add'),
      ),
    ];
    const title = Text('Add repositories');
    if (!widget.sheet) {
      return AlertDialog(
        // Many failed lines plus a phone keyboard must scroll, not overflow.
        scrollable: true,
        title: title,
        content: SizedBox(width: UiSize.dialog, child: body),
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
      padding: const EdgeInsets.symmetric(vertical: UiSpace.xxs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: UiSpace.xs,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: UiSpace.xxs),
            child: Icon(icon, size: UiSize.iconSmall, color: color),
          ),
          Expanded(
            child: Wrap(
              spacing: UiSpace.xs,
              children: [
                Text(line, style: context.ui.monoSmall),
                Text(outcome, style: context.ui.caption.copyWith(color: color)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
