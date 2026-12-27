import 'package:flutter/material.dart';

import '../theme/ui_tokens.dart';

/// A colored outline around [child] with [label] raised into a notch in its
/// top edge, like an outlined text field.
class LabeledFrame extends StatelessWidget {
  const LabeledFrame({
    super.key,
    required this.label,
    required this.color,
    required this.child,
  });

  final String label;
  final Color color;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final outline = OutlineInputBorder(
      borderSide: BorderSide(color: color, width: UiSize.thickLine),
      borderRadius: BorderRadius.circular(UiRadius.control),
    );
    // The top padding keeps the raised label clear of whatever sits above.
    return Padding(
      padding: const EdgeInsets.only(top: UiSpace.sm),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          floatingLabelBehavior: FloatingLabelBehavior.always,
          floatingLabelStyle: TextStyle(
            color: color,
            fontWeight: FontWeight.w600,
          ),
          isDense: true,
          contentPadding: const EdgeInsets.only(left: UiSpace.md),
          border: outline,
          enabledBorder: outline,
        ),
        child: child,
      ),
    );
  }
}
