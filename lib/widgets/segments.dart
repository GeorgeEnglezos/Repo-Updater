import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';

import '../services/app_state.dart';
import '../services/settings.dart';
import '../theme/ui_tokens.dart';
import 'menu_button.dart';

/// The height of a button here: [UiSize.control], less on desktop's denser
/// layout. Scales with the user's text size so nothing clips. [base] is for a
/// control of another height.
double controlHeight(BuildContext context, [double base = UiSize.control]) =>
    MediaQuery.textScalerOf(
      context,
    ).scale(base + Theme.of(context).visualDensity.baseSizeAdjustment.dy);

/// A chip's label, which makes the chip as tall as a button.
Widget _buttonTall(BuildContext context, Widget label) => SizedBox(
  // The chip adds its 1 px border above and below.
  height: controlHeight(context) - 2,
  child: Center(widthFactor: 1, child: label),
);

/// An on/off filter as tall as a button, so it lines up with the search field.
class FilterToggle extends StatelessWidget {
  const FilterToggle({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelected,
    this.tooltip,
  });

  final Widget label;
  final bool selected;
  final ValueChanged<bool> onSelected;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    return FilterChip(
      tooltip: tooltip,
      padding: EdgeInsets.zero,
      labelPadding: const EdgeInsets.symmetric(horizontal: UiSpace.sm),
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      // Density is already in controlHeight; a chip would apply it twice.
      visualDensity: VisualDensity.standard,
      label: _buttonTall(context, label),
      selected: selected,
      onSelected: onSelected,
    );
  }
}

/// A filter that is on, with a cross to take it off, as tall as a button.
class FilterTag extends StatelessWidget {
  const FilterTag({super.key, required this.label, required this.onRemoved});

  final Widget label;
  final VoidCallback onRemoved;

  @override
  Widget build(BuildContext context) => InputChip(
    padding: EdgeInsets.zero,
    // As for [FilterToggle].
    visualDensity: VisualDensity.standard,
    label: _buttonTall(context, label),
    onDeleted: onRemoved,
  );
}

/// Pick one of a few options, all visible at once.
class Segments<T> extends StatelessWidget {
  const Segments({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
  });

  final Map<T, String> options;

  /// Null while nothing is picked yet, which shows no option as selected.
  final T? value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: UiSpace.xs,
      runSpacing: UiSpace.xs,
      children: [
        for (final MapEntry(:key, value: label) in options.entries)
          ChoiceChip(
            label: Text(label),
            selected: key == value,
            onSelected: (_) => onChanged(key),
          ),
      ],
    );
  }
}

/// One line of chips that scrolls sideways when it does not fit, by drag as
/// well as by wheel, since a mouse has no sideways wheel.
class ChipStrip extends StatefulWidget {
  const ChipStrip({super.key, required this.children});

  final List<Widget> children;

  @override
  State<ChipStrip> createState() => _ChipStripState();
}

class _ChipStripState extends State<ChipStrip> {
  /// More chips wait past the right edge, so that edge fades.
  bool _more = false;

  bool _measure(ScrollMetrics m) {
    final more = m.extentAfter > 1;
    if (more != _more) {
      // Metrics arrive during layout.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _more = more);
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(
        scrollbars: false,
        dragDevices: PointerDeviceKind.values.toSet(),
      ),
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (n) => _measure(n.metrics),
        child: NotificationListener<ScrollUpdateNotification>(
          onNotification: (n) => _measure(n.metrics),
          child: ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (bounds) => LinearGradient(
              colors: [
                Colors.black,
                Colors.black,
                _more ? Colors.transparent : Colors.black,
              ],
              stops: [0, 1 - (32 / bounds.width).clamp(0, 1), 1],
            ).createShader(bounds),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: UiSpace.xs,
                children: widget.children,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A square icon button as tall as the others, filled while [on].
ButtonStyle toggleButtonStyle(BuildContext context, {required bool on}) {
  final t = context.ui;
  return IconButton.styleFrom(
    foregroundColor: t.foreground,
    backgroundColor: on ? t.selection : t.card,
    side: BorderSide(color: on ? t.foreground : t.outline),
    // Icon buttons ignore density, so size them like the other buttons.
    minimumSize: Size.square(controlHeight(context)),
    padding: EdgeInsets.zero,
    // Extra tap padding would knock it out of line.
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(UiRadius.control),
    ),
  );
}

/// Picks the Library's order, and whether folders split it up. A phone gets
/// the icon alone.
class SortMenu extends StatelessWidget {
  const SortMenu({
    super.key,
    required this.state,
    required this.folders,
    this.phone = false,
  });

  /// Whether the page has several folders to group by: not inside one.
  final bool folders;

  final AppState state;
  final bool phone;

  @override
  Widget build(BuildContext context) {
    final s = state.settings;
    final label = 'Sort: ${s.sort.label}';
    return MenuAnchor(
      menuChildren: [
        const MenuFocus(),
        for (final sort in LibrarySort.values)
          RadioMenuButton<LibrarySort>(
            value: sort,
            groupValue: s.sort,
            onChanged: (v) =>
                state.updateSettings(state.settings.copyWith(sort: v)),
            child: Text(sort.label),
          ),
        const Divider(),
        CheckboxMenuButton(
          value: s.libraryByFolder,
          onChanged: folders
              ? (v) => state.updateSettings(
                  state.settings.copyWith(libraryByFolder: v),
                )
              : null,
          child: const Text('Group by folder'),
        ),
      ],
      builder: (context, menu, _) {
        void toggle() => menu.isOpen ? menu.close() : menu.open();
        return phone
            ? IconButton(
                tooltip: label,
                icon: const Icon(Icons.sort, size: UiSize.icon),
                style: toggleButtonStyle(context, on: false),
                onPressed: toggle,
              )
            : SizedBox(
                height: controlHeight(context),
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.sort, size: UiSize.icon),
                  label: Text(label),
                  onPressed: toggle,
                ),
              );
      },
    );
  }
}

/// List or Grid, shared by Library and Updates and saved with the settings.
/// On a phone's Library the same setting picks Compact rows or Cards.
class ViewSwitch extends StatelessWidget {
  const ViewSwitch({super.key, required this.state, this.phone = false});

  final AppState state;
  final bool phone;

  @override
  Widget build(BuildContext context) {
    final s = state.settings;
    Widget button(String label, IconData icon, bool grid) {
      final on = s.gridView == grid;
      return IconButton(
        tooltip: label,
        isSelected: on,
        icon: Icon(icon, size: UiSize.icon),
        style: toggleButtonStyle(context, on: on),
        onPressed: () =>
            state.updateSettings(state.settings.copyWith(gridView: grid)),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: UiSpace.xs,
      children: phone
          ? [
              button('Compact', Icons.view_headline, false),
              button('Cards', Icons.view_agenda_outlined, true),
            ]
          : [
              button('List', Icons.view_list_outlined, false),
              button('Grid', Icons.grid_view, true),
            ],
    );
  }
}
