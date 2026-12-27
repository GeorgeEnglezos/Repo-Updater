import 'package:flutter/material.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/format.dart';
import '../theme/ui_tokens.dart';
import 'project_actions.dart';

/// Asks for a name and creates the folder.
Future<void> showNewFolderDialog(BuildContext context, AppState state) async {
  final name = await _askName(
    context,
    state,
    title: 'New folder',
    action: 'Create',
  );
  if (name != null) await state.createFolder(name);
}

/// Asks for [folder]'s new name.
Future<void> showRenameFolderDialog(
  BuildContext context,
  AppState state,
  Folder folder,
) async {
  // Outlives the folder's menu, for the dialog shown after it may have gone.
  final dialogs = Navigator.of(context).context;
  final projects = state.inFolder(folder.id);
  final name = await _askName(
    context,
    state,
    title: 'Rename folder',
    action: 'Rename',
    renaming: folder,
  );
  if (name == null) return;
  await state.renameFolder(folder.id, name);
  if (dialogs.mounted && _leftBehind(state, projects)) {
    await offerMove(dialogs, state);
  }
}

/// Asks before [folder] is deleted, and whether its projects go with it.
Future<void> showDeleteFolderDialog(
  BuildContext context,
  AppState state,
  Folder folder,
) async {
  final messenger = ScaffoldMessenger.of(context);
  // Outlives the folder's menu, which goes with the folder.
  final dialogs = Navigator.of(context).context;
  final projects = state.inFolder(folder.id);
  final answer = await _confirmDelete(context, state, folder, projects);
  if (answer == null) return;
  // First, as where a project's files are can depend on its folder.
  if (answer.projectsToo) {
    await removeAs(messenger, state, projects, answer.choice);
  }
  await state.deleteFolder(folder.id);
  if (dialogs.mounted && _leftBehind(state, projects)) {
    await offerMove(dialogs, state);
  }
}

/// Whether files of a folder's [projects] are no longer where they belong once
/// it changed, as downloads can be grouped by folder.
bool _leftBehind(AppState state, List<Project> projects) {
  final ids = {for (final p in projects) p.id};
  return state.settings.groupByFolder &&
      state.misplaced.any((p) => ids.contains(p.id));
}

/// What happens on the host when an imported folder is deleted: nothing.
String? _hostNote(FolderSource source) => switch (source) {
  FolderSource.local => null,
  FolderSource.githubList => 'This does not change your list on GitHub.',
  FolderSource.gitlabGroup => 'This does not change your group on GitLab.',
  FolderSource.codebergOrg =>
    'This does not change your organization on Codeberg.',
};

/// What stays on this device when projects leave the library as [choice] says.
String _stays(RemoveChoice choice) => switch (choice) {
  (files: false, app: false) => 'Downloaded files and installed apps stay.',
  (files: true, app: false) => 'Installed apps stay.',
  (files: false, app: true) =>
    'Downloaded files and other installed apps stay.',
  (files: true, app: true) => 'Other installed apps stay.',
};

/// Null is Cancel.
Future<({bool projectsToo, RemoveChoice choice})?> _confirmDelete(
  BuildContext context,
  AppState state,
  Folder folder,
  List<Project> projects,
) {
  final t = context.ui;
  final count = projects.length;
  final shared = projects
      .where(
        (p) => p.folderIds.any(
          (id) => id != folder.id && state.folderById(id) != null,
        ),
      )
      .length;
  var projectsToo = false;
  var choice = keepAll;
  return showDialog(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setState) => AlertDialog(
        scrollable: true,
        title: Text('Delete ${folder.name}?'),
        content: SizedBox(
          width: UiSize.dialog,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                [
                  'The folder is deleted.',
                  if (projectsToo) ...[
                    'Its ${plural(count, 'project leaves', 'projects leave')} '
                        'your library.',
                    if (shared > 0)
                      '${someOf(shared, count)} also in another folder.',
                    _stays(choice),
                  ] else if (count > 0)
                    'Its ${plural(count, 'project stays', 'projects stay')} in '
                        'your library.',
                  ?_hostNote(folder.source),
                ].join(' '),
              ),
              if (count > 0)
                CheckboxListTile(
                  key: const ValueKey('remove-projects'),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: projectsToo,
                  onChanged: (v) => setState(() {
                    projectsToo = v ?? false;
                    choice = keepAll;
                  }),
                  title: Text('Also remove its ${plural(count, 'project')}'),
                ),
              if (projectsToo)
                RemoveExtras(
                  state: state,
                  projects: projects,
                  choice: choice,
                  onChanged: (c) => setState(() => choice = c),
                ),
            ],
          ),
        ),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          OutlinedButton(
            style: t.destructiveButton,
            onPressed: () => Navigator.pop(dialogContext, (
              projectsToo: projectsToo,
              choice: choice,
            )),
            child: const Text('Delete'),
          ),
        ],
      ),
    ),
  );
}

Future<String?> _askName(
  BuildContext context,
  AppState state, {
  required String title,
  required String action,
  Folder? renaming,
}) => showDialog<String>(
  context: context,
  builder: (_) => _NameDialog(
    state: state,
    title: title,
    action: action,
    renaming: renaming,
  ),
);

class _NameDialog extends StatefulWidget {
  const _NameDialog({
    required this.state,
    required this.title,
    required this.action,
    this.renaming,
  });

  final AppState state;
  final String title;

  /// Names the button that finishes.
  final String action;

  /// The folder to rename; null for a new one.
  final Folder? renaming;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(text: widget.renaming?.name);

  bool get _taken =>
      widget.state.folderNameTaken(_name.text, except: widget.renaming?.id);

  bool get _usable => _name.text.trim().isNotEmpty && !_taken;

  @override
  void initState() {
    super.initState();
    // Typing replaces the old name.
    _name.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _name.text.length,
    );
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _finish() => Navigator.pop(context, _name.text);

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: UiSpace.xs,
      children: [
        const Text('Folder name'),
        TextField(
          controller: _name,
          autofocus: true,
          decoration: InputDecoration(
            errorText: _taken ? 'A folder already has this name.' : null,
          ),
          onChanged: (_) => setState(() {}),
          // Keeps the focus when the name can't be used.
          onEditingComplete: () {
            if (_usable) _finish();
          },
        ),
      ],
    ),
    actions: [
      OutlinedButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: _usable ? _finish : null,
        child: Text(widget.action),
      ),
    ],
  );
}
