import 'package:flutter/material.dart';

import '../services/device.dart';
import '../theme/ui_tokens.dart';
import 'segments.dart' show controlHeight;

/// A search box with a cross to clear it.
class SearchField extends StatelessWidget {
  const SearchField({
    super.key,
    required this.search,
    required this.focus,
    required this.hint,
    this.maxWidth = 420,
    this.pill = false,
    this.onEnter,
  });

  final TextEditingController search;
  final FocusNode focus;
  final String hint;
  final double maxWidth;

  /// Filled and fully rounded, with no outline.
  final bool pill;

  /// Enter was pressed. The field keeps its focus, except on a phone, where
  /// that would keep the keyboard over the answer.
  final VoidCallback? onEnter;

  @override
  Widget build(BuildContext context) {
    final height = controlHeight(context);
    final iconBox = BoxConstraints.tightFor(
      width: UiSize.iconButton,
      height: height,
    );
    final round = OutlineInputBorder(
      borderRadius: BorderRadius.circular(height / 2),
      borderSide: BorderSide.none,
    );
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Actions(
          // Escape clears the text, and with none does what it does
          // elsewhere.
          actions: {
            if (search.text.isNotEmpty)
              DismissIntent: CallbackAction<DismissIntent>(
                onInvoke: (_) {
                  search.clear();
                  return null;
                },
              ),
          },
          child: TextField(
            controller: search,
            focusNode: focus,
            textInputAction: onEnter == null ? null : TextInputAction.search,
            onEditingComplete: onEnter == null || isAndroid ? null : () {},
            onSubmitted: onEnter == null ? null : (_) => onEnter!(),
            textAlignVertical: TextAlignVertical.center,
            decoration: InputDecoration(
              hintText: hint,
              fillColor: pill ? context.ui.muted : null,
              border: pill ? round : null,
              enabledBorder: pill ? round : null,
              focusedBorder: pill
                  ? round.copyWith(
                      borderSide: BorderSide(
                        color: context.ui.accent,
                        width: UiSize.thickLine,
                      ),
                    )
                  : null,
              constraints: BoxConstraints.tightFor(height: height),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: UiSpace.md,
              ),
              prefixIcon: const Icon(Icons.search, size: UiSize.icon),
              prefixIconConstraints: iconBox,
              suffixIconConstraints: iconBox,
              suffixIcon: search.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear search',
                      padding: EdgeInsets.zero,
                      onPressed: search.clear,
                      icon: const Icon(Icons.close, size: UiSize.icon),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
