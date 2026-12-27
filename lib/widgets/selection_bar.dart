import 'package:flutter/material.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/format.dart';
import '../theme/ui_tokens.dart';
import 'menu_button.dart';
import 'project_actions.dart' show say;
import 'project_menu.dart';
import 'segments.dart' show controlHeight, toggleButtonStyle;

/// What the Library's toolbar turns into while projects are being picked: how
/// many, and what to do with them. Two lines, as tall as the toolbar's two;
/// the buttons wrap should they still not fit. A phone gets [SelectionTitle]
/// at the top and [SelectionActions] at the bottom instead.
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
        SelectionTitle(count: picked.length, onAll: onAll, onClose: onClose),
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

/// How many are picked, with the ways to pick all and to stop.
class SelectionTitle extends StatelessWidget {
  const SelectionTitle({
    super.key,
    required this.count,
    required this.onAll,
    required this.onClose,
  });

  final int count;

  /// Picks every project shown; null when they all are.
  final VoidCallback? onAll;

  /// Leaves select mode.
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final phone = context.layout == UiLayout.phone;
    return Row(
      spacing: UiSpace.sm,
      children: [
        IconButton(
          tooltip: 'Stop selecting',
          icon: const Icon(Icons.close, size: UiSize.icon),
          style: toggleButtonStyle(context, on: false),
          onPressed: onClose,
        ),
        Flexible(
          fit: phone ? FlexFit.tight : FlexFit.loose,
          child: Semantics(
            liveRegion: true,
            child: Text(
              '$count selected',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: phone ? context.ui.pageTitle : context.ui.label,
            ),
          ),
        ),
        SizedBox(
          height: controlHeight(context),
          child: TextButton(onPressed: onAll, child: const Text('Select all')),
        ),
      ],
    );
  }
}

/// What a phone can do with the [picked] projects, in place of its tabs.
class SelectionActions extends StatelessWidget {
  const SelectionActions({
    super.key,
    required this.state,
    required this.picked,
    required this.onClose,
  });

  final AppState state;
  final List<Project> picked;

  /// Leaves select mode.
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    // Outlives the bar, for dialogs shown after it has gone.
    final dialogs = Navigator.of(context).context;
    final auto = autoDownloadAction(state, picked);
    final folders = foldersAction(state, picked);
    void toggleAuto() {
      auto.run!();
      say(
        context,
        'Auto-download ${auto.ticked == true ? 'off' : 'on'} for '
        '${plural(picked.length, 'project')}.',
      );
    }

    return Material(
      color: t.background,
      shape: Border(top: BorderSide(color: t.border)),
      child: SafeArea(
        top: false,
        // Like the tabs it stands in for, its words grow only a little.
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.3,
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _TabAction.of(
                  downloadAction(dialogs, state, picked),
                  'Download',
                ),
                _TabAction(
                  auto.label,
                  auto.icon!,
                  auto.run == null ? null : toggleAuto,
                  ticked: auto.ticked == true,
                ),
                _TabAction(
                  folders.label,
                  folders.icon!,
                  picked.isEmpty
                      ? null
                      : () => showOptionsSheet(dialogs, state, folders),
                ),
                _TabAction.of(checkAction(state, picked), 'Check'),
                _TabAction.of(
                  removeAction(dialogs, state, picked, onRemoved: onClose),
                  'Remove',
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One of [SelectionActions]: an icon over its name. A null [onTap] greys it
/// out.
class _TabAction extends StatelessWidget {
  const _TabAction(
    this.label,
    this.icon,
    this.onTap, {
    this.ticked,
    this.destructive = false,
  });

  _TabAction.of(MenuAction action, String label)
    : this(label, action.icon!, action.run, destructive: action.destructive);

  final String label;
  final IconData icon;
  final VoidCallback? onTap;

  /// Whether a switch is on; null for a plain button.
  final bool? ticked;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final color = onTap == null
        ? Theme.of(context).disabledColor
        : destructive
        ? t.error
        : t.foreground;
    return Expanded(
      child: Semantics(
        button: true,
        enabled: onTap != null,
        toggled: ticked,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: UiSpace.md),
            child: Column(
              spacing: UiSpace.xs,
              children: [
                DecoratedBox(
                  decoration: ShapeDecoration(
                    shape: const StadiumBorder(),
                    color: ticked == true ? t.selection : null,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: UiSpace.lg,
                      vertical: UiSpace.xxs,
                    ),
                    child: Icon(icon, color: color),
                  ),
                ),
                // Shrinks rather than break a word on the narrowest phones.
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label.replaceFirst('-', '-\n'),
                    textAlign: TextAlign.center,
                    style: t.caption.copyWith(color: color),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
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
    // Slimmer than a lone button, so that all four fit a narrow window.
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
