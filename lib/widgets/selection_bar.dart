import 'package:flutter/material.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../theme/ui_tokens.dart';
import 'menu_button.dart';
import 'project_menu.dart';
import 'segments.dart' show controlHeight, toggleButtonStyle;

/// What the Library's toolbar turns into while projects are being picked: how
/// many, and what to do with them. Two lines, as tall as the toolbar's two;
/// the buttons wrap should they still not fit.
class SelectionBar extends StatelessWidget {
  const SelectionBar({
    super.key,
    required this.state,
    required this.picked,
    required this.onAll,
    required this.onClose,
  });

  final AppState state;
  final List<Project> picked;

  /// Picks every project shown; null when they all are.
  final VoidCallback? onAll;

  /// Leaves select mode.
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final textScale = MediaQuery.textScalerOf(context).scale(1);
      return _bar(
        context,
        short: box.maxWidth < UiBreak.shortActions * textScale,
      );
    },
  );

  Widget _bar(BuildContext context, {required bool short}) {
    // Outlives the bar, for dialogs shown after it has gone.
    final dialogs = Navigator.of(context).context;
    final check = checkAction(state, picked);
    final download = downloadAction(dialogs, state, picked);
    final folders = foldersAction(state, picked);
    final remove = removeAction(dialogs, state, picked, onRemoved: onClose);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: UiSpace.lg,
      children: [
        Row(
          spacing: UiSpace.sm,
          children: [
            IconButton(
              tooltip: 'Stop selecting',
              icon: const Icon(Icons.close, size: UiSize.icon),
              style: toggleButtonStyle(context, on: false),
              onPressed: onClose,
            ),
            Flexible(
              child: Semantics(
                liveRegion: true,
                child: Text(
                  '${picked.length} selected',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.ui.label,
                ),
              ),
            ),
            SizedBox(
              height: controlHeight(context),
              child: TextButton(
                onPressed: onAll,
                child: const Text('Select all'),
              ),
            ),
          ],
        ),
        SizedBox(
          width: double.infinity,
          child: Wrap(
            alignment: WrapAlignment.end,
            spacing: UiSpace.sm,
            runSpacing: UiSpace.sm,
            children: [
              _BarButton('Check', check.icon!, check.run, short: short),
              _BarButton(
                'Download',
                download.icon!,
                download.run,
                short: short,
              ),
              MenuAnchor(
                consumeOutsideTap: true,
                menuChildren: [
                  const MenuFocus(),
                  ...optionItems(context, folders),
                ],
                builder: (context, menu, _) => _BarButton(
                  'Move to',
                  folders.icon!,
                  picked.isEmpty
                      ? null
                      : () => menu.isOpen ? menu.close() : menu.open(),
                  short: short,
                ),
              ),
              _BarButton(
                'Remove',
                remove.icon!,
                remove.run,
                short: short,
                destructive: true,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// One action of the bar: its [label], or when [short] its [icon] with the
/// label as the tooltip. A null [onPressed] greys it out.
class _BarButton extends StatelessWidget {
  const _BarButton(
    this.label,
    this.icon,
    this.onPressed, {
    required this.short,
    this.destructive = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool short;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final red = destructive && onPressed != null
        ? context.ui.destructiveButton
        : null;
    if (short) {
      final plain = toggleButtonStyle(context, on: false);
      return IconButton(
        tooltip: label,
        icon: Icon(icon, size: UiSize.icon),
        style: red?.merge(plain) ?? plain,
        onPressed: onPressed,
      );
    }
    // Slimmer than a lone button, so that all four fit across a phone.
    final slim = OutlinedButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: UiSpace.md),
    );
    return SizedBox(
      height: controlHeight(context),
      child: OutlinedButton(
        style: red?.merge(slim) ?? slim,
        onPressed: onPressed,
        child: Text(label),
      ),
    );
  }
}
