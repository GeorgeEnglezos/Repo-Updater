import 'package:flutter/material.dart';

import '../theme/ui_tokens.dart';

/// The rounded border around a list. Clips its rows to the corners.
class ListFrame extends StatelessWidget {
  const ListFrame({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return Material(
      color: t.card,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(UiRadius.card),
        side: BorderSide(color: t.border),
      ),
      child: child,
    );
  }
}
