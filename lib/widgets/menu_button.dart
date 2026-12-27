import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/device.dart';
import '../theme/ui_tokens.dart';

/// Shares the menu around it, so a button inside can open it. The context is
/// the button's, for the menu to open beside.
class MenuOpener extends InheritedWidget {
  const MenuOpener({super.key, required this.open, required super.child});

  final void Function(BuildContext button) open;

  static MenuOpener? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MenuOpener>();

  @override
  bool updateShouldNotify(MenuOpener old) => false;
}

/// How wide and tall a [MoreButton] is. Content beside it keeps this clear.
double moreSize() => isAndroid ? UiSize.control : UiSize.iconButton;

/// The three dots that open a project's or folder's menu. Draws nothing
/// where there is no menu.
class MoreButton extends StatelessWidget {
  const MoreButton(this.name, {super.key, this.color});

  /// What the menu is about, for the tooltip.
  final String name;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final opener = MenuOpener.of(context);
    if (opener == null) return const SizedBox.shrink();
    final size = moreSize();
    return SizedBox.square(
      dimension: size,
      child: IconButton(
        tooltip: 'More actions for $name',
        padding: EdgeInsets.zero,
        iconSize: UiSize.icon,
        color: color ?? context.ui.mutedForeground,
        icon: const Icon(Icons.more_vert),
        onPressed: () => opener.open(context),
      ),
    );
  }
}

/// Where a menu opened from [button] goes, in [anchor]'s coordinates: under
/// the button.
Offset menuSpot(BuildContext button, BuildContext anchor) {
  final from = button.findRenderObject()! as RenderBox;
  return from.localToGlobal(
    from.size.bottomLeft(Offset.zero),
    ancestor: anchor.findRenderObject(),
  );
}

/// Goes first in a menu and moves the keyboard into it as it opens, so
/// Escape closes it and the arrows move through it. A phone has no keys, and
/// focus there would open a submenu that comes first. While the menu is open,
/// Back closes it and not the page under it.
class MenuFocus extends StatefulWidget {
  const MenuFocus({super.key});

  @override
  State<MenuFocus> createState() => _MenuFocusState();
}

class _MenuFocusState extends State<MenuFocus> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || isAndroid) return;
      FocusTraversalGroup.maybeOf(context)
          ?.findFirstFocus(FocusScope.of(context), ignoreCurrentFocus: true)
          ?.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (_, _) => MenuController.maybeOf(context)?.close(),
    child: const SizedBox.shrink(),
  );
}

/// The keys that open a context menu.
const menuKeys = [
  SingleActivator(LogicalKeyboardKey.f10, shift: true),
  SingleActivator(LogicalKeyboardKey.contextMenu),
];
