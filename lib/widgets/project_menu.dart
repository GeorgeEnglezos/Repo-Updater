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

/// One action in a right-click menu. [color] marks a destructive one.
Widget menuItem(
  IconData icon,
  String label,
  VoidCallback? onPressed, {
  Color? color,
}) => MenuItemButton(
  leadingIcon: Icon(icon, size: 18),
  style: color == null
      ? null
      : MenuItemButton.styleFrom(foregroundColor: color, iconColor: color),
  onPressed: onPressed,
  child: Text(label),
);

const menuDivider = Divider(height: UiSpace.sm);

/// True when every one is, false when none is, null for a mix.
bool? _all(Iterable<bool> xs) => xs.isNotEmpty && xs.every((x) => x)
    ? true
    : xs.any((x) => x)
    ? null
    : false;

/// One at a time, so each file choice or install sheet waits its turn.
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

/// Download, install, check and auto flags for several projects at once:
/// a multi-pick or a whole folder.
List<Widget> bulkActions(
  BuildContext context,
  AppState state,
  List<Project> ps,
) {
  // Outlives the menu's owner, for dialogs shown after it has gone.
  final dialogs = Navigator.of(context).context;
  final missing = [
    for (final p in ps)
      if (state.hasMissing(p) && state.downloads.of(p.id) == null) p,
  ];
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
  final autoDownload = _all(ps.map((p) => p.autoDownload));
  final autoInstall = _all(canAuto.map((p) => p.autoInstall));

  return [
    if (missing.isNotEmpty)
      menuItem(
        Icons.download,
        'Download latest',
        () => _each(missing, (p) => downloadLatest(dialogs, state, p)),
      ),
    if (installable.isNotEmpty)
      menuItem(
        Icons.install_desktop,
        installLabel,
        () => _each(installable, (p) => installLatest(dialogs, state, p)),
      ),
    if (phonable.isNotEmpty)
      menuItem(
        Icons.phone_android,
        'Send to phone',
        () => sendToPhone(dialogs, phonable),
      ),
    menuItem(
      Icons.sync,
      'Check now',
      ps.every((p) => state.isChecking(p.id))
          ? null
          : () => state.checkSome([for (final p in ps) p.id]),
    ),
    CheckboxMenuButton(
      tristate: true,
      value: autoDownload,
      // Auto-install keeps auto-download on, so only those can't change.
      onChanged: ps.every((p) => p.autoInstall)
          ? null
          : (_) => state.setAutoDownloadFor([
              for (final p in ps) p.id,
            ], autoDownload != true),
      child: const Text('Auto-download'),
    ),
    if (eligible.isNotEmpty)
      CheckboxMenuButton(
        tristate: true,
        value: autoInstall,
        onChanged: canAuto.isEmpty
            ? null
            : (_) => state.setAutoInstallFor([
                for (final p in canAuto) p.id,
              ], autoInstall != true),
        child: Text(switch ((canAuto.isEmpty, state.settings.autoInstall)) {
          (true, _) => 'Auto-install (needs a silent installer)',
          (_, false) => 'Auto-install (off in Settings)',
          _ => 'Auto-install',
        }),
      ),
    _platformsMenu(dialogs, state, ps),
  ];
}

/// Ticks reflect what each project downloads now, its default included.
/// Ticking an OS adds it to each project and keeps their others.
Widget _platformsMenu(BuildContext context, AppState state, List<Project> ps) {
  final onDefault = _all(ps.map((p) => p.platforms == null));
  return SubmenuButton(
    leadingIcon: const Icon(Icons.devices_outlined, size: 18),
    menuChildren: [
      CheckboxMenuButton(
        tristate: true,
        value: onDefault,
        onChanged: ps.isEmpty
            ? null
            : (_) => setPlatformsOf(context, state, {
                for (final p in ps)
                  p: onDefault == true ? state.platformsFor(p) : null,
              }),
        child: const Text('Use the default'),
      ),
      menuDivider,
      for (final MapEntry(key: os, value: name) in osLabels.entries)
        _platformItem(context, state, ps, os, name),
    ],
    child: const Text('Platforms'),
  );
}

Widget _platformItem(
  BuildContext context,
  AppState state,
  List<Project> ps,
  String os,
  String name,
) {
  final has = _all(ps.map((p) => state.platformsFor(p).contains(os)));
  final on = has != true;
  // One platform always stays ticked, so a project with only this one keeps it.
  final changes = {
    for (final p in ps)
      if (state.platformsFor(p).contains(os) != on)
        p: withPlatform(state.platformsFor(p), os, on),
  }..removeWhere((_, next) => next.isEmpty);
  return CheckboxMenuButton(
    tristate: true,
    value: has,
    onChanged: changes.isEmpty
        ? null
        : (_) => setPlatformsOf(context, state, changes),
    child: Text(name),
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
  });

  final AppState state;
  final Project project;
  final Widget child;

  /// The picked projects, when [project] is one of several. The menu then
  /// acts on all of them.
  final List<Project> group;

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

  Future<void> _copyLink() async {
    await Clipboard.setData(ClipboardData(text: repoUrl(widget.project)));
    if (mounted) say(context, 'Link copied.');
  }

  List<Widget> _many(List<Project> ps) {
    final t = context.ui;
    final state = widget.state;
    return [
      MenuItemButton(child: Text('${ps.length} projects')),
      menuDivider,
      ...bulkActions(context, state, ps),
      menuDivider,
      _foldersMenu(ps),
      menuDivider,
      menuItem(Icons.link, 'Copy links', () => _copyLinks(ps)),
      menuDivider,
      menuItem(
        Icons.delete_outline,
        'Remove',
        () => _removeAll(ps),
        color: t.error,
      ),
    ];
  }

  Widget _foldersMenu(List<Project> ps) => SubmenuButton(
    leadingIcon: const Icon(Icons.drive_file_move_outline, size: 18),
    menuChildren: [
      if (widget.state.folders.isEmpty)
        const MenuItemButton(child: Text('No folders yet'))
      else
        for (final f in widget.state.folders) _folderItem(ps, f.id, f.name),
    ],
    child: const Text('Folders'),
  );

  Widget _folderItem(List<Project> ps, String folderId, String name) =>
      CheckboxMenuButton(
        tristate: true,
        value: _inFolder(ps, folderId),
        onChanged: (_) => _flipFolder(ps, folderId),
        child: Text(name),
      );

  bool? _inFolder(List<Project> ps, String folderId) =>
      _all(ps.map((p) => p.folderIds.contains(folderId)));

  /// Adds all of [ps] to the folder, or takes them all out when all are in.
  Future<void> _flipFolder(List<Project> ps, String folderId) {
    final inIt = _inFolder(ps, folderId);
    return _each([
      for (final p in ps)
        if (p.folderIds.contains(folderId) == (inIt == true)) p,
    ], (p) => widget.state.setInFolder(p.id, folderId, inIt != true));
  }

  /// [ps] as the library has them now, so an open sheet shows each change.
  List<Project> _fresh(List<Project> ps) => [
    for (final p in ps) ?widget.state.byId(p.id),
  ];

  /// The phone menu: a bottom sheet, as an anchored popup runs off the
  /// screen. Keeps to what an APK needs; the desktop file handling stays out.
  Future<void> _sheet(List<Project> ps) {
    final state = widget.state;
    // Outlives the menu's owner, for dialogs shown after it has gone.
    final dialogs = Navigator.of(context).context;
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => ListenableBuilder(
        listenable: state,
        builder: (sheet, _) {
          final t = sheet.ui;
          final now = _fresh(ps);
          if (now.isEmpty) return const SizedBox.shrink();
          final one = now.length == 1 ? now.first : null;
          final tag = one?.latestRelease?.tag;
          final (installable, installLabel) = _installable(state, now);
          Widget row(
            IconData icon,
            String label,
            VoidCallback? run, {
            Color? color,
          }) => ListTile(
            minTileHeight: 48,
            leading: Icon(icon),
            iconColor: color,
            textColor: color,
            title: Text(label),
            enabled: run != null,
            onTap: run == null
                ? null
                : () {
                    Navigator.pop(sheet);
                    run();
                  },
          );
          return SafeArea(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      UiSpace.lg,
                      0,
                      UiSpace.lg,
                      UiSpace.sm,
                    ),
                    child: Row(
                      spacing: UiSpace.sm,
                      children: [
                        Expanded(
                          child: Text(
                            one?.name ?? '${now.length} projects',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              color: t.foreground,
                            ),
                          ),
                        ),
                        if (tag != null)
                          Text(
                            tag,
                            style: TextStyle(
                              fontFamily: UiFont.mono,
                              fontSize: 13,
                              color: t.mutedForeground,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (installable.isNotEmpty)
                    row(
                      Icons.install_mobile,
                      installLabel,
                      () => _each(
                        installable,
                        (p) => installLatest(dialogs, state, p),
                      ),
                    ),
                  row(
                    Icons.sync,
                    'Check now',
                    now.every((p) => state.isChecking(p.id))
                        ? null
                        : () => state.checkSome([for (final p in now) p.id]),
                  ),
                  SwitchListTile(
                    secondary: const Icon(Icons.autorenew),
                    title: const Text('Download automatically'),
                    value: _all(now.map((p) => p.autoDownload)) == true,
                    // Auto-install keeps auto-download on.
                    onChanged: now.every((p) => p.autoInstall)
                        ? null
                        : (on) => state.setAutoDownloadFor([
                            for (final p in now) p.id,
                          ], on),
                  ),
                  row(
                    Icons.drive_file_move_outline,
                    'Folders',
                    () => _folderSheet(dialogs, now),
                  ),
                  const Divider(),
                  if (one != null)
                    row(
                      Icons.open_in_new,
                      'Open on ${hostLabel(one)}',
                      () => openLink(dialogs, repoUrl(one)),
                    ),
                  row(
                    Icons.link,
                    one == null ? 'Copy links' : 'Copy link',
                    () => one == null ? _copyLinks(now) : _copyLink(),
                  ),
                  const Divider(),
                  row(
                    Icons.delete_outline,
                    'Remove',
                    () => _removeAll(one == null ? now : [widget.project]),
                    color: t.error,
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// Folder ticks for the phone menu, a second sheet over the first.
  Future<void> _folderSheet(BuildContext context, List<Project> ps) {
    final state = widget.state;
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => ListenableBuilder(
        listenable: state,
        builder: (_, _) {
          final now = _fresh(ps);
          return SafeArea(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (state.folders.isEmpty)
                    const ListTile(title: Text('No folders yet'))
                  else
                    for (final f in state.folders)
                      CheckboxListTile(
                        tristate: true,
                        title: Text(f.name),
                        value: _inFolder(now, f.id),
                        onChanged: (_) => _flipFolder(now, f.id),
                      ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _copyLinks(List<Project> ps) async {
    await Clipboard.setData(ClipboardData(text: ps.map(repoUrl).join('\n')));
    if (mounted) say(context, 'Links copied.');
  }

  Future<void> _removeAll(List<Project> ps) async {
    final messenger = ScaffoldMessenger.of(context);
    final choice = await confirmRemove(context, widget.state, ps);
    if (choice != null) await removeAs(messenger, widget.state, ps, choice);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final state = widget.state;
    final p = widget.project;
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
      menuChildren: widget.group.length > 1
          ? [const MenuFocus(), ..._many(widget.group)]
          : [
              const MenuFocus(),
              ...bulkActions(context, state, [p]),
              menuDivider,
              _foldersMenu([p]),
              menuDivider,
              menuItem(
                Icons.open_in_new,
                'Open on ${hostLabel(p)}',
                () => openLink(context, repoUrl(p)),
              ),
              menuItem(Icons.link, 'Copy link', _copyLink),
              menuItem(
                Icons.folder_open,
                'Open download folder',
                () => openFolderOrSay(context, state.openFolderFor(p)),
              ),
              menuDivider,
              menuItem(
                Icons.delete_outline,
                'Remove',
                () => _removeAll([p]),
                color: t.error,
              ),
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
