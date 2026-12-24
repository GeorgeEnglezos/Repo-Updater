import 'package:flutter/material.dart';

import '../models/project.dart';
import '../services/asset_picker.dart';
import '../services/format.dart';
import '../theme/ui_tokens.dart';
import 'platforms.dart';
import 'status.dart';

/// Asks which file to download when several fit this device equally. Lists
/// what the release offers per OS, this device first, with the recommended
/// file already selected. Null means the user cancelled.
Future<Asset?> chooseFile(
  BuildContext context,
  Project project,
  Release release,
  AssetPick pick, {
  String? note,
}) => showDialog<Asset>(
  context: context,
  builder: (_) => _FileChooser(project, release, pick, note),
);

class _FileChooser extends StatefulWidget {
  const _FileChooser(this.project, this.release, this.pick, this.note);

  final Project project;
  final Release release;
  final AssetPick pick;
  final String? note;

  @override
  State<_FileChooser> createState() => _FileChooserState();
}

class _FileChooserState extends State<_FileChooser> {
  late Asset? _selected = widget.pick.recommended;

  Widget _row(Asset asset) {
    final t = context.ui;
    return RadioListTile<Asset>(
      dense: true,
      contentPadding: EdgeInsets.zero,
      value: asset,
      enabled: asset.url.isNotEmpty,
      title: Text(
        asset.fileName,
        style: t.monoSmall.copyWith(
          color: asset.url.isEmpty ? Theme.of(context).disabledColor : null,
        ),
      ),
      subtitle: assetFacts(asset).isEmpty ? null : Text(assetFacts(asset)),
      secondary: identical(asset, widget.pick.recommended)
          ? StatusChip('Recommended', t.foreground)
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final device = currentTarget().os;
    // The files asked about may be for another OS than this device.
    final os = widget.pick.os ?? device;
    final label = osLabels[os] ?? os;
    // With a note the answer is remembered, and a saved choice only ever
    // matches this OS's files.
    final others = widget.note == null
        ? (assetsByOs(widget.release.assets)..remove(os))
        : const <String, List<Asset>>{};
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.only(top: UiSpace.md),
      child: Text(
        text,
        style: TextStyle(fontWeight: FontWeight.w600, color: t.foreground),
      ),
    );
    return AlertDialog(
      title: Text('Choose a file for ${widget.project.name}'),
      content: SizedBox(
        width: UiSize.dialogWide,
        child: SingleChildScrollView(
          child: RadioGroup<Asset>(
            groupValue: _selected,
            onChanged: (a) => setState(() => _selected = a),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.note case final note?)
                  Padding(
                    padding: const EdgeInsets.only(bottom: UiSpace.sm),
                    child: Text(note, style: TextStyle(color: t.accent)),
                  ),
                Text(
                  '${os == device ? 'Several files fit this device.' : 'Several $label files fit.'} '
                  'The recommended one has the most downloads, or the plainest '
                  'name if counts tie.',
                  style: TextStyle(color: t.mutedForeground),
                ),
                heading(os == device ? 'This device ($label)' : label),
                ...widget.pick.candidates.map(_row),
                for (final MapEntry(key: os, value: assets)
                    in others.entries) ...[
                  heading(osLabels[os] ?? os),
                  ...assets.map(_row),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          // One the app opened by itself must not take a stray Enter.
          autofocus: widget.note == null,
          onPressed: _selected == null || _selected!.url.isEmpty
              ? null
              : () => Navigator.pop(context, _selected),
          child: const Text('Download'),
        ),
      ],
    );
  }
}
