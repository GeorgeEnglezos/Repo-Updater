import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../services/downloads.dart';
import '../theme/ui_tokens.dart';
import 'segments.dart' show controlHeight;

/// A download folder: typed or browsed, checked before it is kept. Empty
/// means the default, shown as [hint]. A bad folder shows why under the field
/// and is not saved.
class FolderField extends StatefulWidget {
  const FolderField({
    super.key,
    required this.value,
    required this.hint,
    required this.onChanged,
  });

  final String value;
  final String hint;
  final ValueChanged<String> onChanged;

  @override
  State<FolderField> createState() => _FolderFieldState();
}

class _FolderFieldState extends State<FolderField> {
  late final _controller = TextEditingController(text: widget.value);
  String? _error;

  @override
  void didUpdateWidget(FolderField old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value) {
      _controller.text = widget.value;
      _error = null;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _commit() async {
    final folder = _controller.text.trim();
    final error = folder.isEmpty ? null : await folderProblem(folder);
    // Saved even if the page closed during the check, so a path typed just
    // before switching page is kept.
    if (error == null && folder != widget.value) widget.onChanged(folder);
    if (mounted) setState(() => _error = error);
  }

  Future<void> _browse() async {
    final folder = await getDirectoryPath();
    if (folder == null || !mounted) return;
    _controller.text = folder;
    await _commit();
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: UiSpace.sm,
      children: [
        Expanded(
          child: Focus(
            onFocusChange: (focused) {
              if (!focused) unawaited(_commit());
            },
            child: TextField(
              controller: _controller,
              onSubmitted: (_) => _commit(),
              textAlignVertical: TextAlignVertical.center,
              decoration: InputDecoration(
                hintText: widget.hint,
                errorText: _error,
                errorMaxLines: 3,
                // As tall as Browse; an error needs the room under it.
                constraints: _error == null
                    ? BoxConstraints.tightFor(height: controlHeight(context))
                    : null,
              ),
            ),
          ),
        ),
        OutlinedButton(onPressed: _browse, child: const Text('Browse')),
      ],
    );
  }
}
