import 'package:flutter/material.dart';

import '../theme/ui_tokens.dart';

/// Shows [child], a [PhoneSheet], from the bottom of a phone's screen.
Future<T?> showPhoneSheet<T>(
  BuildContext context,
  Widget child, {
  RouteSettings? route,
}) => showModalBottomSheet<T>(
  context: context,
  routeSettings: route,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => child,
);

/// What a dialog is on a wide window: a title, [child] and [actions]. Only
/// [child] scrolls, and all of it rides above the keyboard.
class PhoneSheet extends StatelessWidget {
  const PhoneSheet({
    super.key,
    required this.title,
    required this.child,
    required this.actions,
  });

  final String title;
  final Widget child;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(
      UiSpace.lg,
      0,
      UiSpace.lg,
      // The system's bar, which the keyboard covers when it is up.
      UiSpace.lg +
          MediaQuery.paddingOf(context).bottom +
          MediaQuery.viewInsetsOf(context).bottom,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(title, style: context.ui.pageTitle),
        const SizedBox(height: UiSpace.md),
        Flexible(child: SingleChildScrollView(child: child)),
        const SizedBox(height: UiSpace.lg),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          spacing: UiSpace.sm,
          children: actions,
        ),
      ],
    ),
  );
}
