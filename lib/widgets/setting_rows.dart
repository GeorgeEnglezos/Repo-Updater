import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/app_state.dart';
import '../theme/ui_tokens.dart';
import 'list_frame.dart';
import 'platforms.dart';
import 'segments.dart';

/// Check intervals in minutes, with their labels.
const checkIntervals = {
  15: '15 min',
  30: '30 min',
  60: '1 h',
  180: '3 h',
  360: '6 h',
  720: '12 h',
  1440: '24 h',
};

/// So the controls of a page line up down its right edge.
const settingControlWidth = 220.0;

/// Rows on one surface, with a hairline between them.
class SettingsCard extends StatelessWidget {
  const SettingsCard({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return ListFrame(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, child) in children.indexed) ...[
            if (i > 0) const Divider(),
            child,
          ],
        ],
      ),
    );
  }
}

/// A setting's text on the left and its control on the right.
class SettingRow extends StatelessWidget {
  const SettingRow({
    super.key,
    required this.label,
    required this.control,
    this.note,
    this.stacked = false,
  });

  final String label;
  final String? note;
  final Widget control;

  /// Keeps the control under the text at any width, for a wide control.
  final bool stacked;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    // The control never names itself, so the two can't drift apart. Screen
    // readers get the name from it alone.
    final control = Semantics(label: label, child: this.control);
    final text = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: UiSpace.xs,
      children: [
        ExcludeSemantics(child: Text(label, style: t.label)),
        if (note != null) Text(note!, style: t.caption),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: UiSpace.lg,
        vertical: UiSpace.md,
      ),
      child: LayoutBuilder(
        builder: (context, box) => stacked || box.maxWidth < UiBreak.stackRow
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: UiSpace.sm,
                children: [text, control],
              )
            : Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                spacing: UiSpace.lg,
                children: [
                  Expanded(flex: 3, child: text),
                  Flexible(flex: 2, child: control),
                ],
              ),
      ),
    );
  }
}

/// Light and Dark side by side as one switch: a click anywhere flips the
/// theme, and a filled thumb slides to the one in use.
class ThemeSwitch extends StatelessWidget {
  const ThemeSwitch({super.key, required this.dark, required this.onChanged});

  final bool dark;
  final ValueChanged<bool> onChanged;

  static const _slide = Duration(milliseconds: 200);

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    const radius = BorderRadius.all(Radius.circular(UiRadius.control));
    const inner = BorderRadius.all(Radius.circular(UiRadius.control - 2));
    Widget side(String label, IconData icon) => Expanded(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: UiSpace.xs,
        children: [
          Icon(icon, size: UiSize.icon, color: t.foreground),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.label,
            ),
          ),
        ],
      ),
    );

    return Semantics(
      toggled: dark,
      label: 'Dark theme',
      child: SizedBox(
        // As tall as a one-line list tile, like the page list under it.
        height: controlHeight(context, 56),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: radius,
            // The ring shows focus, as on the app's outlined buttons.
            focusColor: Colors.transparent,
            onTap: () => onChanged(!dark),
            child: Builder(
              // Under the InkWell's own Focus, so this rebuilds as it changes.
              builder: (context) {
                final focused = Focus.of(context).hasFocus;
                // The thicker ring takes a pixel of padding, so nothing moves.
                return Container(
                  padding: EdgeInsets.all(focused ? 1 : 2),
                  decoration: BoxDecoration(
                    border: focused
                        ? Border.all(color: t.accent, width: UiSize.thickLine)
                        : Border.all(color: t.outline),
                    borderRadius: radius,
                  ),
                  child: Stack(
                    // Fills the track, so the labels sit in its middle.
                    fit: StackFit.expand,
                    children: [
                      AnimatedAlign(
                        alignment: dark
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        duration: _slide,
                        curve: Curves.easeOut,
                        child: FractionallySizedBox(
                          widthFactor: 0.5,
                          heightFactor: 1,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: t.selection,
                              border: Border.all(color: t.foreground),
                              borderRadius: inner,
                            ),
                          ),
                        ),
                      ),
                      // The label above already says which one is in use.
                      ExcludeSemantics(
                        child: Row(
                          children: [
                            side('Light', Icons.light_mode_outlined),
                            side('Dark', Icons.dark_mode_outlined),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// An on/off setting. The whole row is the tap target.
class SettingSwitch extends StatelessWidget {
  const SettingSwitch({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.note,
    this.indent = false,
  });

  final String label;
  final String? note;
  final bool value;

  /// Sits under the switch above it, which it depends on.
  final bool indent;

  /// Null turns the row off.
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      // The switch has 4 of its own, which brings it to the controls' edge.
      contentPadding: EdgeInsets.only(
        left: indent ? UiSpace.lg + UiSpace.xl : UiSpace.lg,
        right: UiSpace.md,
      ),
      minVerticalPadding: UiSpace.md,
      title: Text(label, style: const TextStyle(fontWeight: FontWeight.w500)),
      subtitle: note == null ? null : Text(note!),
      value: value,
      onChanged: onChanged,
    );
  }
}

/// Pick one from a list too long for [Segments]. A [value] that is not in
/// [options], from an older or hand-edited file, shows as blank.
class SettingChoice<T> extends StatelessWidget {
  const SettingChoice({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
  });

  final Map<T, String> options;
  final T value;

  /// Null turns the control off.
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final change = onChanged;
    return Container(
      width: settingControlWidth,
      height: controlHeight(context),
      padding: const EdgeInsets.symmetric(horizontal: UiSpace.md),
      decoration: BoxDecoration(
        color: t.card,
        border: Border.all(color: change == null ? t.border : t.outline),
        borderRadius: BorderRadius.circular(UiRadius.control),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          isExpanded: true,
          value: options.containsKey(value) ? value : null,
          dropdownColor: t.card,
          borderRadius: BorderRadius.circular(UiRadius.control),
          style: t.body,
          items: [
            for (final MapEntry(:key, value: text) in options.entries)
              DropdownMenuItem(
                value: key,
                child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: change == null
              ? null
              : (picked) {
                  if (picked != null) change(picked);
                },
        ),
      ),
    );
  }
}

/// One checkbox per platform. One always stays ticked.
class PlatformChecks extends StatelessWidget {
  const PlatformChecks({
    super.key,
    required this.chosen,
    required this.onChanged,
  });

  final List<String> chosen;
  final ValueChanged<List<String>> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (final MapEntry(key: os, value: name) in osLabels.entries)
          CheckTile(
            key: ValueKey('platform-$os'),
            dense: true,
            title: Text(name),
            subtitle: isLastPlatform(chosen, os)
                ? const Text('One platform always stays on.')
                : null,
            value: chosen.contains(os),
            onChanged: isLastPlatform(chosen, os)
                ? null
                : (on) => onChanged(withPlatform(chosen, os, on ?? false)),
          ),
      ],
    );
  }
}

/// A whole number of hours, saved when typing pauses and on any way of
/// leaving the field. Left empty, it goes back to the saved [value].
class HoursField extends StatefulWidget {
  const HoursField({super.key, required this.value, required this.onChanged});

  final int value;
  final ValueChanged<int> onChanged;

  @override
  State<HoursField> createState() => _HoursFieldState();
}

class _HoursFieldState extends State<HoursField> {
  late final _controller = TextEditingController(text: '${widget.value}');

  Timer? _pause;

  /// What was typed and not saved yet.
  int? _typed;

  @override
  void didUpdateWidget(HoursField old) {
    super.didUpdateWidget(old);
    if (int.tryParse(_controller.text) case final typed?
        when _typed == null && typed != widget.value) {
      _controller.text = '${widget.value}';
    }
  }

  @override
  void dispose() {
    _pause?.cancel();
    // After this frame: saving rebuilds widgets, which a closing page can't.
    if (_typed case final hours?) {
      final save = widget.onChanged;
      scheduleMicrotask(() => save(hours));
    }
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    _pause?.cancel();
    final hours = _typed;
    _typed = null;
    if (hours != null) widget.onChanged(hours);
  }

  void _restoreIfEmpty() {
    if (_controller.text.isEmpty) _controller.text = '${widget.value}';
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: settingControlWidth,
      child: Focus(
        onFocusChange: (focused) {
          if (focused) return;
          _save();
          _restoreIfEmpty();
        },
        child: TextField(
          key: const ValueKey('maturity-hours'),
          controller: _controller,
          keyboardType: TextInputType.number,
          // Four digits is over a year, and keeps the sum far from overflow.
          inputFormatters: [
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(4),
          ],
          textAlignVertical: TextAlignVertical.center,
          decoration: InputDecoration(
            suffixText: 'hours',
            constraints: BoxConstraints.tightFor(
              height: controlHeight(context),
            ),
          ),
          onChanged: (text) {
            _typed = int.tryParse(text);
            _pause?.cancel();
            _pause = Timer(const Duration(milliseconds: 500), _save);
          },
          onSubmitted: (_) {
            _save();
            _restoreIfEmpty();
          },
        ),
      ),
    );
  }
}

/// A checkbox row with the box first, flush with the text around it.
class CheckTile extends StatelessWidget {
  const CheckTile({
    super.key,
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
    this.dense,
  });

  final Widget title;
  final Widget? subtitle;
  final bool value;
  final ValueChanged<bool?>? onChanged;
  final bool? dense;

  @override
  Widget build(BuildContext context) => CheckboxListTile(
    dense: dense,
    contentPadding: EdgeInsets.zero,
    controlAffinity: ListTileControlAffinity.leading,
    title: title,
    subtitle: subtitle,
    value: value,
    onChanged: onChanged,
  );
}

// The rows Settings and the setup wizard both show, built once so the two
// screens can't drift apart.

/// How often checks run.
List<Widget> scheduleRows(AppState state) {
  final s = state.settings;
  return [
    SettingRow(
      label: 'Check interval',
      note: 'How often Repo Updater looks for new releases.',
      control: SettingChoice<int>(
        options: checkIntervals,
        value: s.checkEvery.inMinutes,
        onChanged: (m) =>
            state.updateSettings(state.settings.copyWith(checkMinutes: m)),
      ),
    ),
    SettingSwitch(
      label: 'Check on app start',
      note: 'Catches up on what came out while the app was closed.',
      value: s.checkOnStart,
      onChanged: (v) =>
          state.updateSettings(state.settings.copyWith(checkOnStart: v)),
    ),
  ];
}

/// Staying in the tray. Empty where there is no tray.
List<Widget> backgroundRows(AppState state) {
  final s = state.settings;
  if (!state.hasTray) return const [];
  return [
    SettingSwitch(
      label: 'Keep running in background',
      note:
          'Closing the window leaves the app in the tray. While quit, no '
          'checks run.',
      value: s.keepRunning ?? false,
      onChanged: (v) =>
          state.updateSettings(state.settings.copyWith(keepRunning: v)),
    ),
    SettingSwitch(
      label: 'Launch at login',
      note: state.loginProblem ?? 'Starts in the tray when you sign in.',
      value: s.launchAtLogin,
      onChanged: state.setLaunchAtLogin,
    ),
  ];
}

/// How long a release waits before it counts, and whether pre-releases do.
List<Widget> maturityRows(AppState state) {
  final s = state.settings;
  return [
    SettingRow(
      label: 'Wait before a release counts as an update',
      note:
          'Protects you from releases that get pulled or quickly fixed. 0 '
          'turns it off.',
      control: HoursField(
        value: s.maturityHours,
        onChanged: (h) =>
            state.updateSettings(state.settings.copyWith(maturityHours: h)),
      ),
    ),
    SettingSwitch(
      label: 'Include pre-releases',
      value: s.includePrereleases,
      onChanged: (v) =>
          state.updateSettings(state.settings.copyWith(includePrereleases: v)),
    ),
  ];
}
