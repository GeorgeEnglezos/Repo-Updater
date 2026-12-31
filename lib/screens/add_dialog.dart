import 'dart:async';

import 'package:flutter/material.dart';

import '../services/app_state.dart';
import '../services/format.dart';
import '../services/repo_ref.dart';
import '../theme/ui_tokens.dart';
import '../widgets/import_progress.dart';
import '../widgets/link_adder.dart';
import '../widgets/phone_sheet.dart';
import '../widgets/quick_find_list.dart' show LogoStack;
import '../widgets/status.dart';

/// Names the Add dialog's route, for a share that replaces one already open.
const addRoute = 'add';

/// Add one or many repository links. Each link is
/// checked against its host before it is added; the dialog then says what
/// happened to every line. A phone's width gets a bottom sheet that rides
/// above the keyboard instead. [links] start in the field, for ones another
/// app shared. [onFinds] opens Quick finds; without it that isn't offered.
Future<void> showAddDialog(
  BuildContext context,
  AppState state, {
  String? folderId,
  String? links,
  VoidCallback? onFinds,
}) {
  const route = RouteSettings(name: addRoute);
  final sheet = context.layout == UiLayout.phone;
  final dialog = _AddDialog(
    state: state,
    folderId: folderId,
    links: links,
    onFinds: onFinds,
    sheet: sheet,
  );
  if (sheet) return showPhoneSheet(context, dialog, route: route);
  return showDialog<void>(
    context: context,
    routeSettings: route,
    builder: (_) => dialog,
  );
}

class _AddDialog extends StatefulWidget {
  const _AddDialog({
    required this.state,
    this.folderId,
    this.links,
    this.onFinds,
    this.sheet = false,
  });

  final AppState state;
  final String? folderId;
  final String? links;
  final VoidCallback? onFinds;

  /// Laid out for a bottom sheet rather than a dialog.
  final bool sheet;

  @override
  State<_AddDialog> createState() => _AddDialogState();
}

class _AddDialogState extends State<_AddDialog> {
  late final _adder = LinkAdder(widget.state)
    ..link.text = widget.links ?? ''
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
        if (widget.onFinds case final onFinds?) ...[
          _FindsOffer(
            onBrowse: busy
                ? null
                : () {
                    Navigator.pop(context);
                    onFinds();
                  },
          ),
          const SizedBox(height: UiSpace.md),
        ],
        const Text('Paste links, one per line'),
        const SizedBox(height: UiSpace.xs),
        AddOnCtrlEnter(
          onAdd: _add,
          child: TextField(
            controller: _adder.link,
            // Shared links only need Add, which the keyboard would cover.
            autofocus: widget.links == null,
            minLines: 6,
            maxLines: 8,
            enabled: !busy,
            // Not url: on Android, Enter adds a line only in a multiline field.
            // Links, not prose: phone keyboards must not reshape them.
            keyboardType: TextInputType.multiline,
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
    const title = 'Add repositories';
    if (!widget.sheet) {
      return AlertDialog(
        // Many failed lines plus a phone keyboard must scroll, not overflow.
        scrollable: true,
        title: const Text(title),
        content: SizedBox(width: UiSize.dialog, child: body),
        actions: actions,
      );
    }
    return PhoneSheet(title: title, actions: actions, child: body);
  }
}

/// The way to Quick finds, for someone with no link at hand.
class _FindsOffer extends StatelessWidget {
  const _FindsOffer({required this.onBrowse});

  final VoidCallback? onBrowse;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return MutedNote(
      action: OutlinedButton(onPressed: onBrowse, child: const Text('Browse')),
      child: Row(
        spacing: UiSpace.sm,
        children: [
          LogoStack.samples(3, on: t.muted),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Quick finds',
                  style: t.label.copyWith(fontWeight: FontWeight.w600),
                ),
                Text('Popular apps in groups', style: t.caption),
              ],
            ),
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
