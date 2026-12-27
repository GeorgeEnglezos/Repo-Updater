import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/device.dart';
import '../services/repo_ref.dart';
import '../services/sideload.dart';
import '../theme/ui_tokens.dart';
import 'menu_button.dart';
import 'platforms.dart';
import 'project_actions.dart';

/// One line of a project's or folder's menu. The desktop menu and the phone
/// sheet draw the same list, so an action is added, named and ruled out in one
/// place. A null [run] greys it out.
class MenuAction {
  const MenuAction(
    this.icon,
    this.label,
    this.run, {
    this.destructive = false,
    this.desktopOnly = false,
  }) : toggle = false,
       ticked = null,
       options = null,
       empty = null;

  /// On, off, or null for a mix.
  const MenuAction.toggle(
    this.label,
    this.ticked,
    this.run, {
    this.icon,
    this.desktopOnly = false,
  }) : toggle = true,
       destructive = false,
       options = null,
       empty = null;

  /// Opens [options], or says [empty] when there are none.
  const MenuAction.more(
    this.icon,
    this.label,
    this.options, {
    this.empty,
    this.desktopOnly = false,
  }) : toggle = false,
       ticked = null,
       run = null,
       destructive = false;

  final IconData? icon;
  final String label;
  final VoidCallback? run;
  final bool toggle;
  final bool? ticked;
  final bool destructive;

  /// Asked for each time they are drawn, so an open sheet shows each change.
  final MenuGroups Function()? options;
  final String? empty;

  /// For files and installs a phone doesn't handle.
  final bool desktopOnly;
}

/// A menu's actions, with a line between the groups.
typedef MenuGroups = List<List<MenuAction>>;

/// [groups] as the items of a desktop menu.
List<Widget> menuItems(BuildContext context, MenuGroups groups) => [
  for (final (i, group) in groups.indexed) ...[
    if (i > 0) const Divider(height: UiSpace.sm),
    for (final a in group) _menuItem(context, a),
  ],
];

/// What [more] opens in a desktop menu.
List<Widget> optionItems(BuildContext context, MenuAction more) {
  final groups = more.options!();
  return groups.isEmpty ? [_MenuNote(more.empty!)] : menuItems(context, groups);
}

Widget _menuItem(BuildContext context, MenuAction a) {
  final icon = a.icon == null ? null : Icon(a.icon, size: UiSize.icon);
  final label = Text(a.label);
  if (a.options != null) {
    return SubmenuButton(
      leadingIcon: icon,
      menuChildren: optionItems(context, a),
      child: label,
    );
  }
  final run = a.run;
  if (a.toggle) {
    return CheckboxMenuButton(
      tristate: true,
      value: a.ticked,
      onChanged: run == null ? null : (_) => run(),
      child: label,
    );
  }
  final error = context.ui.error;
  return MenuItemButton(
    leadingIcon: icon,
    style: a.destructive
        ? MenuItemButton.styleFrom(foregroundColor: error, iconColor: error)
        : null,
    onPressed: run,
    child: label,
  );
}

/// A line in a menu that is only read.
class _MenuNote extends StatelessWidget {
  const _MenuNote(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(UiSpace.md),
    child: Text(text, style: context.ui.caption),
  );
}

/// True when every one is, false when none is, null for a mix.
bool? _all(Iterable<bool> xs) => xs.isNotEmpty && xs.every((x) => x)
    ? true
    : xs.any((x) => x)
    ? null
    : false;

/// One at a time, so each file choice or install dialog waits its turn.
/// Runs on even if the menu's owner leaves the screen part way.
Future<void> _each(
  List<Project> ps,
  Future<void> Function(Project p) run,
) async {
  for (final p in ps) {
    await run(p);
  }
}

/// The projects that can be installed or updated now, and what one button
/// for all of them says.
(List<Project>, String) _installable(AppState state, List<Project> ps) {
  final able = [
    for (final p in ps)
      if (state.installLabel(p) != null) p,
  ];
  final labels = {for (final p in able) state.installLabel(p)};
  return (able, labels.length == 1 ? labels.first! : 'Install or update');
}

/// Fetches what [ps] miss of their latest releases. Ruled out when nothing
/// is missing, or it is already on its way.
MenuAction downloadAction(
  BuildContext dialogs,
  AppState state,
  List<Project> ps,
) {
  final missing = [
    for (final p in ps)
      if (state.hasMissing(p) && state.downloads.of(p.id) == null) p,
  ];
  return MenuAction(
    Icons.download,
    'Download latest',
    missing.isEmpty
        ? null
        : () => _each(missing, (p) => downloadLatest(dialogs, state, p)),
  );
}

MenuAction checkAction(AppState state, List<Project> ps) => MenuAction(
  Icons.sync,
  'Check now',
  ps.every((p) => state.isChecking(p.id))
      ? null
      : () => state.checkSome([for (final p in ps) p.id]),
);

/// Turns auto-download on for all of [ps], or off when all have it.
MenuAction autoDownloadAction(AppState state, List<Project> ps) {
  final on = _all(ps.map((p) => p.autoDownload));
  return MenuAction.toggle(
    'Auto-download',
    on,
    // Auto-install keeps auto-download on, so only those can't change.
    ps.every((p) => p.autoInstall)
        ? null
        : () =>
              state.setAutoDownloadFor([for (final p in ps) p.id], on != true),
    icon: Icons.autorenew,
  );
}

/// Every folder, ticked when it holds [ps].
MenuAction foldersAction(AppState state, List<Project> ps) => MenuAction.more(
  Icons.drive_file_move_outline,
  'Folders',
  () => _folderOptions(state, _fresh(state, ps)),
  empty: 'No folders yet',
);

/// Asks once, then takes [ps] out of the library. [onRemoved] runs unless
/// that was cancelled, just before they go, so it can still close what shows
/// them.
MenuAction removeAction(
  BuildContext dialogs,
  AppState state,
  List<Project> ps, {
  VoidCallback? onRemoved,
}) => MenuAction(
  Icons.delete_outline,
  'Remove',
  ps.isEmpty
      ? null
      : () async {
          final messenger = ScaffoldMessenger.of(dialogs);
          final choice = await confirmRemove(dialogs, state, ps);
          if (choice == null) return;
          onRemoved?.call();
          await removeAs(messenger, state, ps, choice);
        },
  destructive: true,
);

MenuGroups _folderOptions(AppState state, List<Project> ps) => [
  if (state.folders.isNotEmpty)
    [
      for (final f in state.folders)
        MenuAction.toggle(
          f.name,
          _inFolder(ps, f.id),
          () => _flipFolder(state, ps, f.id),
        ),
    ],
];

bool? _inFolder(List<Project> ps, String folderId) =>
    _all(ps.map((p) => p.folderIds.contains(folderId)));

/// Adds all of [ps] to the folder, or takes them all out when all are in.
Future<void> _flipFolder(AppState state, List<Project> ps, String folderId) {
  final inIt = _inFolder(ps, folderId);
  return _each([
    for (final p in ps)
      if (p.folderIds.contains(folderId) == (inIt == true)) p,
  ], (p) => state.setInFolder(p.id, folderId, inIt != true));
}

/// [ps] as the library has them now, so an open sheet shows each change.
List<Project> _fresh(AppState state, List<Project> ps) => [
  for (final p in ps) ?state.byId(p.id),
];

/// Download, install, check and auto flags for several projects at once:
/// a multi-pick or a whole folder.
List<MenuAction> bulkActions(
  BuildContext context,
  AppState state,
  List<Project> ps,
) {
  // Outlives the menu's owner, for dialogs shown after it has gone.
  final dialogs = Navigator.of(context).context;
  final download = downloadAction(dialogs, state, ps);
  final (installable, installLabel) = _installable(state, ps);
  final phonable = [
    for (final p in ps)
      if (phoneApk(p) != null) p,
  ];
  final eligible = [
    for (final p in ps)
      if (state.installsHere(p)) p,
  ];
  // One already on can always be switched off, silent installer or not.
  final canAuto = [
    for (final p in eligible)
      if (p.autoInstall || state.canAutoInstall(p)) p,
  ];
  final autoInstall = _all(canAuto.map((p) => p.autoInstall));

  return [
    if (download.run != null) download,
    if (installable.isNotEmpty)
      MenuAction(
        isAndroid ? Icons.install_mobile : Icons.install_desktop,
        installLabel,
        () => _each(installable, (p) => installLatest(dialogs, state, p)),
      ),
    if (phonable.isNotEmpty)
      MenuAction(
        Icons.phone_android,
        'Send to phone',
        () => sendToPhone(dialogs, phonable),
        desktopOnly: true,
      ),
    checkAction(state, ps),
    autoDownloadAction(state, ps),
    if (eligible.isNotEmpty)
      MenuAction.toggle(
        switch ((canAuto.isEmpty, state.settings.autoInstall)) {
          (true, _) => 'Auto-install (needs a silent installer)',
          (_, false) => 'Auto-install (off in Settings)',
          _ => 'Auto-install',
        },
        autoInstall,
        canAuto.isEmpty
            ? null
            : () => state.setAutoInstallFor([
                for (final p in canAuto) p.id,
              ], autoInstall != true),
        desktopOnly: true,
      ),
    MenuAction.more(
      Icons.devices_outlined,
      'Platforms',
      () => _platformOptions(dialogs, state, ps),
      desktopOnly: true,
    ),
  ];
}

/// Ticks reflect what each project downloads now, its default included.
/// Ticking an OS adds it to each project and keeps their others.
MenuGroups _platformOptions(
  BuildContext context,
  AppState state,
  List<Project> ps,
) {
  final onDefault = _all(ps.map((p) => p.platforms == null));
  final offered = offeredPlatforms(ps);
  return [
    [
      MenuAction.toggle(
        'Use the default',
        onDefault,
        ps.isEmpty
            ? null
            : () => setPlatformsOf(context, state, {
                for (final p in ps)
                  p: onDefault == true
                      ? startingPlatforms(p, state.platformsFor(p))
                      : null,
              }),
      ),
    ],
    [
      for (final os in offered)
        _platformOption(context, state, ps, offered, os),
    ],
  ];
}

MenuAction _platformOption(
  BuildContext context,
  AppState state,
  List<Project> ps,
  List<String> offered,
  String os,
) {
  final has = _all(ps.map((p) => state.platformsFor(p).contains(os)));
  final on = has != true;
  // One platform always stays ticked, so a project with only this one keeps it.
  final changes = {
    for (final p in ps)
      if (state.platformsFor(p).contains(os) != on)
        // A default the release has no files for isn't on show, so it doesn't
        // come along.
        p: withPlatform(
          [...state.platformsFor(p).where(offered.contains)],
          os,
          on,
        ),
  }..removeWhere((_, next) => next.isEmpty);
  return MenuAction.toggle(
    osLabels[os]!,
    has,
    changes.isEmpty ? null : () => setPlatformsOf(context, state, changes),
  );
}

/// The menu for one project, opened by right-click or long
/// press. Goes inside the card's InkWell: outside it, the card's tooltip would
/// take the long press first.
class ProjectMenu extends StatefulWidget {
  const ProjectMenu({
    super.key,
    required this.state,
    required this.project,
    required this.child,
    this.group = const [],
    this.onGroupRemoved,
  });

  final AppState state;
  final Project project;
  final Widget child;

  /// The picked projects, when [project] is one of several. The menu then
  /// acts on all of them.
  final List<Project> group;

  /// Runs once Remove has taken the whole [group] out.
  final VoidCallback? onGroupRemoved;

  @override
  State<ProjectMenu> createState() => _ProjectMenuState();
}

class _ProjectMenuState extends State<ProjectMenu> {
  final _menu = MenuController();

  /// The row's or card's focus, which sits around this menu.
  FocusNode? _row;

  /// Whether the keyboard was on the row as the menu opened.
  bool _rowHadFocus = false;

  /// The menu's focus sits inside the row, and Flutter does not tell the row
  /// when that focus goes with the menu, so its focus tint would stay. Taking
  /// the focus out while the menu is still there tells it. A row the keyboard
  /// was on gets the focus back on its own.
  void _onClose() {
    if (!_rowHadFocus) _row?.unfocus();
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  /// Shift+F10 or the menu key opens the focused project's menu.
  bool _onKey(KeyEvent e) {
    if (e is! KeyDownEvent ||
        !(_row?.hasFocus ?? false) ||
        !menuKeys.any((k) => k.accepts(e, HardwareKeyboard.instance))) {
      return false;
    }
    _show();
    return true;
  }

  List<Project> get _acting =>
      widget.group.length > 1 ? widget.group : [widget.project];

  void _show([Offset? at]) =>
      isAndroid ? _sheet(_acting) : _menu.open(position: at);

  /// What the menu offers for [ps], one project or several picked ones. An
  /// open sheet asks again after the row it came from has gone, so this can't
  /// use the row's own context: [dialogs] is the navigator's.
  MenuGroups _actions(BuildContext dialogs, List<Project> ps) {
    final state = widget.state;
    final one = ps.length == 1 ? ps.first : null;
    return [
      bulkActions(dialogs, state, ps),
      [foldersAction(state, ps)],
      [
        if (one != null)
          MenuAction(
            Icons.open_in_new,
            'Open on ${hostLabel(one)}',
            () => openLink(dialogs, repoUrl(one)),
          ),
        MenuAction(
          Icons.link,
          one == null ? 'Copy links' : 'Copy link',
          () => _copyLinks(ps),
        ),
        if (one != null)
          MenuAction(
            Icons.folder_open,
            'Open download folder',
            () => openFolderOrSay(dialogs, state.openFolderFor(one)),
            desktopOnly: true,
          ),
      ],
      [
        removeAction(
          dialogs,
          state,
          ps,
          onRemoved: widget.group.isEmpty ? null : widget.onGroupRemoved,
        ),
      ],
    ];
  }

  /// The phone menu: a bottom sheet, as an anchored popup runs off the
  /// screen.
  Future<void> _sheet(List<Project> ps) {
    // Outlives the menu's owner, for what opens after it has gone.
    final dialogs = Navigator.of(context).context;
    return _showSheet(context, widget.state, (sheet) {
      final now = _fresh(widget.state, ps);
      if (now.isEmpty) return const [];
      final one = now.length == 1 ? now.first : null;
      return [
        _SheetTitle(
          one?.name ?? '${now.length} projects',
          one?.latestRelease?.tag,
        ),
        for (final (i, group) in _actions(dialogs, now).indexed) ...[
          if (i > 0) const Divider(),
          for (final a in group)
            if (!a.desktopOnly)
              _SheetItem(
                a,
                onMore: () => showOptionsSheet(dialogs, widget.state, a),
              ),
        ],
      ];
    });
  }

  Future<void> _copyLinks(List<Project> ps) async {
    await Clipboard.setData(ClipboardData(text: ps.map(repoUrl).join('\n')));
    if (mounted) {
      say(context, ps.length == 1 ? 'Link copied.' : 'Links copied.');
    }
  }

  @override
  Widget build(BuildContext context) {
    _row = Focus.maybeOf(context, scopeOk: true);
    if (isAndroid) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPress: () => _sheet(_acting),
        child: MenuOpener(open: (_) => _sheet(_acting), child: widget.child),
      );
    }
    return MenuAnchor(
      controller: _menu,
      consumeOutsideTap: true,
      onOpen: () => _rowHadFocus = _row?.hasFocus ?? false,
      onClose: _onClose,
      menuChildren: [
        const MenuFocus(),
        if (_acting.length > 1) ...[
          _MenuNote('${_acting.length} projects'),
          const Divider(height: UiSpace.sm),
        ],
        ...menuItems(context, _actions(Navigator.of(context).context, _acting)),
      ],
      builder: (anchor, menu, child) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        // The card counts as inside its menu, so a click there would leave
        // the menu open and open the project as well.
        onTap: menu.isOpen ? menu.close : null,
        onSecondaryTapUp: (d) => menu.open(position: d.localPosition),
        onLongPressStart: (d) => menu.open(position: d.localPosition),
        child: MenuOpener(
          open: (button) => menu.isOpen
              ? menu.close()
              : menu.open(position: menuSpot(button, anchor)),
          child: child!,
        ),
      ),
      child: widget.child,
    );
  }
}

/// What [more] opens on a phone: its options in a sheet of their own.
Future<void> showOptionsSheet(
  BuildContext context,
  AppState state,
  MenuAction more,
) => _showSheet(context, state, (_) {
  final options = more.options!().expand((group) => group);
  return [
    _SheetTitle(more.label, null),
    if (options.isEmpty) ListTile(title: Text(more.empty!)),
    for (final a in options)
      CheckboxListTile(
        tristate: true,
        title: Text(a.label),
        value: a.ticked,
        onChanged: a.run == null ? null : (_) => a.run!(),
      ),
  ];
});

/// A bottom sheet that redraws as the library changes.
Future<void> _showSheet(
  BuildContext context,
  AppState state,
  List<Widget> Function(BuildContext sheet) rows,
) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (_) => ListenableBuilder(
    listenable: state,
    builder: (sheet, _) => SafeArea(
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: rows(sheet)),
      ),
    ),
  ),
);

/// The top of the phone sheet: what it acts on.
class _SheetTitle extends StatelessWidget {
  const _SheetTitle(this.name, this.tag);

  final String name;
  final String? tag;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return Padding(
      padding: const EdgeInsets.fromLTRB(UiSpace.lg, 0, UiSpace.lg, UiSpace.sm),
      child: Row(
        spacing: UiSpace.sm,
        children: [
          Expanded(
            child: Text(
              name,
              overflow: TextOverflow.ellipsis,
              style: t.cardTitle,
            ),
          ),
          if (tag case final tag?)
            Text(tag, style: t.monoSmall.copyWith(color: t.mutedForeground)),
        ],
      ),
    );
  }
}

/// [action] as a row of the phone sheet. All but a switch close the sheet.
class _SheetItem extends StatelessWidget {
  const _SheetItem(this.action, {required this.onMore});

  final MenuAction action;

  /// Opens the action's options.
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final a = action;
    final run = a.options == null ? a.run : onMore;
    if (a.toggle) {
      return SwitchListTile(
        secondary: Icon(a.icon),
        title: Text(a.label),
        value: a.ticked == true,
        onChanged: run == null ? null : (_) => run(),
      );
    }
    final color = a.destructive ? context.ui.error : null;
    return ListTile(
      minTileHeight: kMinInteractiveDimension,
      leading: Icon(a.icon),
      iconColor: color,
      textColor: color,
      title: Text(a.label),
      enabled: run != null,
      onTap: run == null
          ? null
          : () {
              Navigator.pop(context);
              run();
            },
    );
  }
}
