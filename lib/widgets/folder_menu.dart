import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import 'folder_dialogs.dart';
import 'menu_button.dart';
import 'project_menu.dart';

/// The menu for one folder, opened by right-click or long press. Wraps the
/// folder's sidebar item or chip.
class FolderMenu extends StatelessWidget {
  const FolderMenu({
    super.key,
    required this.state,
    required this.folder,
    required this.child,
  });

  final AppState state;
  final Folder folder;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return MenuAnchor(
      consumeOutsideTap: true,
      menuChildren: [
        const MenuFocus(),
        ...menuItems(context, [
          bulkActions(context, state, state.inFolder(folder.id)),
          [
            MenuAction(
              Icons.edit_outlined,
              'Rename',
              () => showRenameFolderDialog(context, state, folder),
            ),
            MenuAction(
              Icons.delete_outline,
              'Delete folder',
              // A sync that finishes afterwards would write to a folder
              // that's gone.
              state.syncing(folder.id)
                  ? null
                  : () => showDeleteFolderDialog(context, state, folder),
              destructive: true,
            ),
          ],
        ]),
      ],
      builder: (context, menu, child) => Listener(
        // The folder counts as inside its menu, so a click on it wouldn't close
        // it, and its own tap handler keeps the gesture below from seeing one.
        onPointerDown: (e) {
          if (menu.isOpen && e.buttons == kPrimaryButton) menu.close();
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onSecondaryTapUp: (d) => menu.open(position: d.localPosition),
          onLongPressStart: (d) => menu.open(position: d.localPosition),
          child: CallbackShortcuts(
            bindings: {for (final key in menuKeys) key: menu.open},
            child: MenuOpener(
              open: (button) => menu.isOpen
                  ? menu.close()
                  : menu.open(position: menuSpot(button, context)),
              child: child!,
            ),
          ),
        ),
      ),
      child: child,
    );
  }
}
