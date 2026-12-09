import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../theme/ui_tokens.dart';
import 'menu_button.dart';
import 'project_actions.dart';
import 'project_menu.dart';

String _deleteNote(int projects, FolderSource source) {
  final note = switch (projects) {
    0 => 'No projects leave your library.',
    1 => 'Its 1 project is removed from your library.',
    _ => 'Its $projects projects are removed from your library.',
  };
  return switch (source) {
    FolderSource.local => note,
    FolderSource.githubList =>
      '$note This does not change your list on GitHub.',
    FolderSource.gitlabGroup =>
      '$note This does not change your group on GitLab.',
    FolderSource.codebergOrg =>
      '$note This does not change your organization on Codeberg.',
  };
}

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

  Future<void> _delete(BuildContext context) async {
    final ok = await confirmDestructive(
      context,
      title: 'Delete ${folder.name}?',
      body: _deleteNote(state.onlyInFolder(folder.id).length, folder.source),
      action: 'Delete',
    );
    if (ok) await state.deleteFolder(folder.id);
  }

  @override
  Widget build(BuildContext context) {
    final error = context.ui.error;
    return MenuAnchor(
      consumeOutsideTap: true,
      menuChildren: [
        const MenuFocus(),
        ...bulkActions(context, state, state.inFolder(folder.id)),
        menuDivider,
        menuItem(
          Icons.delete_outline,
          'Delete folder',
          // A sync that finishes afterwards would write to a folder that's gone.
          state.syncing(folder.id) ? null : () => _delete(context),
          color: error,
        ),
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
