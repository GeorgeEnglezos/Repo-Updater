import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/installer.dart';

/// A dialog's button that copies all of [failure], and then says so.
class CopyDetails extends StatefulWidget {
  const CopyDetails(this.failure, {super.key});

  final InstallFailure failure;

  @override
  State<CopyDetails> createState() => _CopyDetailsState();
}

class _CopyDetailsState extends State<CopyDetails> {
  bool _copied = false;

  @override
  Widget build(BuildContext context) => OutlinedButton(
    onPressed: () async {
      await Clipboard.setData(ClipboardData(text: '${widget.failure}'));
      if (mounted) setState(() => _copied = true);
    },
    child: Text(_copied ? 'Copied' : 'Copy details'),
  );
}
