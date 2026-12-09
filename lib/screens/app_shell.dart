import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/downloads.dart';
import '../services/notifications.dart';
import '../services/settings.dart';
import '../services/update_checker.dart';
import '../theme/ui_tokens.dart';
import '../widgets/app_version.dart';
import '../widgets/check_report.dart';
import '../widgets/file_chooser.dart';
import '../widgets/folder_menu.dart';
import '../widgets/install_sheet.dart';
import '../widgets/menu_button.dart';
import '../widgets/project_actions.dart' show destructiveStyle;
import '../widgets/status.dart';
import 'add_dialog.dart';
import 'library_screen.dart';
import 'project_detail_screen.dart';
import 'settings_screen.dart';
import 'setup_wizard.dart';
import 'updates_screen.dart';

/// The shell's pages, in the order the navigation lists them.
enum _Page {
  library('Library'),
  updates('Notifications'),
  settings('Settings');

  const _Page(this.label);
  final String label;
}

const _sidebarFrom = 1024.0;
const _panelFrom = 1200.0;
const _sidebarWidth = 232.0;
const _panelMinWidth = 320.0;

/// The list keeps at least this much room when the panel is dragged wider.
const _listMinWidth = 360.0;

/// Adaptive shell: bottom bar under 600, rail up to 1023,
/// sidebar with folders from 1024. From 1200 a project opens in a panel
/// beside the list; below that it opens as its own page.
class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.state});

  final AppState state;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  var _page = _Page.library;

  /// Projects waiting for their install question, and whether one is up.
  final _questions = <String>[];
  bool _asking = false;
  String? _folderId;
  String? _selectedId;

  /// The one project Updates shows, after tapping its notification.
  String? _onlyId;

  /// The release the tapped note was about, which may have been replaced.
  String? _tappedTag;
  SettingsPage _settingsPage = SettingsPage.accounts;

  /// The panel's width during a drag, saved when the drag ends.
  double? _dragWidth;

  late final StreamSubscription<Download> _failures;
  late final StreamSubscription<String> _installReady;
  late final StreamSubscription<(NoteAction, String?, String?)> _noteOpens;
  late final StreamSubscription<CheckReport> _checkDone;

  @override
  void initState() {
    super.initState();
    _failures = widget.state.downloads.failures.listen(_downloadFailed);
    _installReady = widget.state.installReady.listen(_openInstall);
    _noteOpens = widget.state.noteOpens.listen(_openNote);
    _checkDone = widget.state.checkDone.listen(_checked);
    widget.state.confirmQuit = _confirmQuit;
    if (widget.state.firstRun) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => showSetupWizard(context, widget.state),
      );
    } else if (widget.state.hasTray &&
        widget.state.settings.keepRunning == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _askKeepRunning());
    }
  }

  @override
  void dispose() {
    _failures.cancel();
    _installReady.cancel();
    _noteOpens.cancel();
    _checkDone.cancel();
    widget.state.confirmQuit = null;
    super.dispose();
  }

  Future<bool> _confirmQuit() async {
    final quit = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Quit and stop them?'),
        content: const Text(
          'Downloads or installs are still running. Quitting stops them.',
        ),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep running'),
          ),
          OutlinedButton(
            style: destructiveStyle(context.ui),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Quit'),
          ),
        ],
      ),
    );
    return quit ?? false;
  }

  /// Asked once, on first run.
  Future<void> _askKeepRunning() async {
    final state = widget.state;
    final keep = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Keep Repo Updater running in the background?'),
        content: const Text(
          'Closing the window leaves it in the tray, so it keeps checking '
          'for releases. While quit, no checks run. You can change this in '
          'Settings.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Quit when closed'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Keep running'),
          ),
        ],
      ),
    );
    if (keep != null) {
      await state.updateSettings(state.settings.copyWith(keepRunning: keep));
    }
  }

  /// One dialog at a time, so several projects are asked back to back.
  Future<void> _openInstall(String id) async {
    _questions.add(id);
    if (_asking) return;
    _asking = true;
    while (_questions.isNotEmpty && mounted) {
      await _ask(_questions.removeAt(0));
    }
    _asking = false;
  }

  Future<void> _ask(String id) async {
    final state = widget.state;
    final p = state.byId(id);
    final release = p?.latestRelease;
    if (p == null || release == null) return;
    // A file already in (maybe an early one, not the offer) needs no choice.
    if (state.canInstall(p) &&
        (state.readyToInstall(p) || !state.needsFileChoice(p))) {
      return showInstallSheet(context, state, p);
    }
    if (!state.needsFileChoice(p)) return;
    final asset = await chooseFile(
      context,
      p,
      release,
      state.choicesFor(p),
      note: p.autoInstall && state.settings.autoInstall
          ? onceNote
          : "Auto-download needs your answer. You'll only be asked this once.",
    );
    if (asset != null) await state.rememberFile(p, release, asset);
  }

  void _checked(CheckReport report) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        // With an action it would stay until closed. The line under the
        // title still opens the report.
        persist: false,
        content: Text(report.summary),
        action: SnackBarAction(
          label: 'Details',
          onPressed: () => showCheckReport(context, report),
        ),
      ),
    );
  }

  /// The card stays red after this goes, with Retry on hover.
  void _downloadFailed(Download job) {
    final state = widget.state;
    final name = state.byId(job.projectId)?.name ?? job.asset.fileName;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        // With an action it would stay until closed, even after a Retry on
        // the card worked.
        persist: false,
        content: Text('$name: ${job.error}'),
        action: SnackBarAction(
          label: 'Retry',
          onPressed: () => state.resumeDownload(job.projectId),
        ),
      ),
    );
  }

  void _openNote((NoteAction, String?, String?) tap) {
    final (action, id, tag) = tap;
    final state = widget.state;
    final p = id == null ? null : state.byId(id);
    Navigator.of(context).popUntil((route) => route.isFirst);
    // A project that has left Updates would filter the page down to nothing.
    final open = p != null && !state.onUpdates(p);
    final fix = action == NoteAction.fixSettings;
    setState(() {
      _page = fix || action == NoteAction.openSettings
          ? _Page.settings
          : open
          ? _Page.library
          : _Page.updates;
      if (fix) _settingsPage = SettingsPage.accounts;
      _onlyId = open ? null : p?.id;
      _tappedTag = tag;
      _selectedId = null;
    });
    if (open) _open(p);
    if (fix && MediaQuery.sizeOf(context).width < settingsPaneFrom) {
      openSettingsPage(context, state, SettingsPage.accounts);
    }
  }

  /// Pressing Library while already there leaves the folder. Going to another
  /// screen keeps it, so coming back lands in the same place.
  void _go(_Page page) => setState(() {
    if (page == _Page.library && _page == _Page.library) _folderId = null;
    _page = page;
    _selectedId = null;
    _onlyId = null;
  });

  void _openFolder(String? id) => setState(() {
    _page = _Page.library;
    _folderId = id;
  });

  void _open(Project p) {
    if (MediaQuery.sizeOf(context).width >= _panelFrom) {
      setState(() => _selectedId = p.id);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            ProjectDetailScreen(state: widget.state, projectId: p.id),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final state = widget.state;
    final width = MediaQuery.sizeOf(context).width;
    // Without room for the panel nothing is open, so nothing is highlighted.
    final selected = width >= _panelFrom ? _selectedId : null;
    final pages = IndexedStack(
      index: _page.index,
      children: [
        LibraryScreen(
          state: state,
          folderId: _folderId,
          selectedId: selected,
          showFolders: width < _sidebarFrom,
          onFolder: _openFolder,
          onOpen: _open,
          onUpdates: () => _go(_Page.updates),
          onConnect: () => _openNote((NoteAction.fixSettings, null, null)),
        ),
        UpdatesScreen(
          state: state,
          selectedId: selected,
          onOpen: _open,
          onlyId: _onlyId,
          tappedTag: _tappedTag,
          onShowAll: () => setState(() => _onlyId = null),
          onConnect: () => _openNote((NoteAction.fixSettings, null, null)),
        ),
        SettingsScreen(
          state: state,
          page: _settingsPage,
          showVersion: width < _sidebarFrom,
          onPage: (p) => setState(() => _settingsPage = p),
        ),
      ],
    );

    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final body = Column(
          children: [
            if (state.paused) _PausedBanner(state: state),
            Expanded(child: pages),
          ],
        );
        final updates = state.updatesCount;
        Widget updatesIcon(IconData icon) => updates == 0
            ? Icon(icon)
            : Badge(label: Text('$updates'), child: Icon(icon));
        final items = [
          (
            const Icon(Icons.grid_view_outlined),
            const Icon(Icons.grid_view),
            _Page.library.label,
          ),
          (
            updatesIcon(Icons.notifications_none),
            updatesIcon(Icons.notifications),
            _Page.updates.label,
          ),
          (
            const Icon(Icons.settings_outlined),
            const Icon(Icons.settings),
            _Page.settings.label,
          ),
        ];

        if (width < phoneBelow) {
          return Scaffold(
            body: SafeArea(child: body),
            bottomNavigationBar: NavigationBar(
              selectedIndex: _page.index,
              onDestinationSelected: (i) => _go(_Page.values[i]),
              destinations: [
                for (final (icon, selected, label) in items)
                  NavigationDestination(
                    icon: icon,
                    selectedIcon: selected,
                    label: label,
                  ),
              ],
            ),
          );
        }
        if (width < _sidebarFrom) {
          return Scaffold(
            body: SafeArea(
              child: Row(
                children: [
                  NavigationRail(
                    labelType: NavigationRailLabelType.all,
                    selectedIndex: _page.index,
                    onDestinationSelected: (i) => _go(_Page.values[i]),
                    leading: Padding(
                      padding: const EdgeInsets.symmetric(vertical: UiSpace.lg),
                      child: Image.asset(
                        'assets/tray/tray.png',
                        width: 28,
                        height: 28,
                        semanticLabel: 'Repo Updater',
                      ),
                    ),
                    destinations: [
                      for (final (icon, selected, label) in items)
                        NavigationRailDestination(
                          icon: icon,
                          selectedIcon: selected,
                          label: Text(label),
                        ),
                    ],
                  ),
                  VerticalDivider(width: 1, color: t.border),
                  Expanded(child: body),
                ],
              ),
            ),
          );
        }
        // The open folder may have been deleted.
        final folderId = state.folderById(_folderId ?? '')?.id;
        final showPanel = selected != null && state.byId(selected) != null;
        double fit(double w) => w.clamp(
          _panelMinWidth,
          max(_panelMinWidth, width - _sidebarWidth - _listMinWidth),
        );
        final panelWidth = fit(_dragWidth ?? state.settings.panelWidth);
        return Scaffold(
          body: SafeArea(
            child: Row(
              children: [
                SizedBox(
                  width: _sidebarWidth,
                  child: _Sidebar(
                    state: state,
                    current: _page,
                    folderId: folderId,
                    onNav: _go,
                    onFolder: _openFolder,
                  ),
                ),
                VerticalDivider(width: 1, color: t.border),
                Expanded(child: body),
                if (showPanel) ...[
                  _PanelHandle(
                    dragging: _dragWidth != null,
                    onDrag: (dx) =>
                        setState(() => _dragWidth = fit(panelWidth - dx)),
                    onEnd: () {
                      final end = _dragWidth;
                      setState(() => _dragWidth = null);
                      if (end == null) return;
                      state.updateSettings(
                        state.settings.copyWith(panelWidth: end),
                      );
                    },
                    onCancel: () => setState(() => _dragWidth = null),
                  ),
                  SizedBox(
                    width: panelWidth,
                    child: ColoredBox(
                      color: t.card,
                      child: ProjectDetails(
                        key: ValueKey('panel-$selected'),
                        state: state,
                        projectId: selected,
                        showClose: true,
                        onClose: () => setState(() => _selectedId = null),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

/// The line between the list and the panel. Drag it to resize the panel.
class _PanelHandle extends StatefulWidget {
  const _PanelHandle({
    required this.dragging,
    required this.onDrag,
    required this.onEnd,
    required this.onCancel,
  });

  final bool dragging;
  final ValueChanged<double> onDrag;
  final VoidCallback onEnd;
  final VoidCallback onCancel;

  @override
  State<_PanelHandle> createState() => _PanelHandleState();
}

class _PanelHandleState extends State<_PanelHandle> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final active = _hover || widget.dragging;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeLeftRight,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        key: const ValueKey('panel-handle'),
        behavior: HitTestBehavior.opaque,
        onHorizontalDragUpdate: (d) => widget.onDrag(d.delta.dx),
        onHorizontalDragEnd: (_) => widget.onEnd(),
        onHorizontalDragCancel: widget.onCancel,
        child: SizedBox(
          width: 9,
          child: Center(
            child: Container(
              width: active ? 3 : 1,
              color: active ? t.accent : t.border,
            ),
          ),
        ),
      ),
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.state,
    required this.current,
    required this.folderId,
    required this.onNav,
    required this.onFolder,
  });

  final AppState state;
  final _Page current;
  final String? folderId;
  final ValueChanged<_Page> onNav;
  final ValueChanged<String?> onFolder;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final updates = state.updatesCount;
    return ColoredBox(
      color: t.card,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: _list(context, t)),
          // Updates and Settings sit at the foot, with the version.
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: UiSpace.lg),
            child: Column(
              children: [
                _navItem(_Page.updates, updates),
                _navItem(_Page.settings, updates),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              UiSpace.lg + UiSpace.md,
              UiSpace.sm,
              UiSpace.lg,
              UiSpace.lg,
            ),
            child: AppVersion(state),
          ),
        ],
      ),
    );
  }

  Widget _navItem(_Page page, int updates) => _SidebarItem(
    key: ValueKey('nav-${page.label}'),
    label: page.label,
    icon: switch (page) {
      _Page.library => null,
      _Page.updates => Icons.notifications_none,
      _Page.settings => Icons.settings_outlined,
    },
    trailing: page == _Page.updates && updates > 0 ? '$updates' : null,
    selected: current == page && (page != _Page.library || folderId == null),
    onTap: () => onNav(page),
  );

  Widget _list(BuildContext context, UiTokens t) {
    return ListView(
      padding: const EdgeInsets.symmetric(
        horizontal: UiSpace.lg,
        vertical: UiSpace.xl,
      ),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: UiSpace.md),
          child: Text('Repo Updater', style: t.pageTitle),
        ),
        const SizedBox(height: UiSpace.xl),
        _navItem(_Page.library, 0),
        const SizedBox(height: UiSpace.xl),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            UiSpace.md,
            0,
            UiSpace.md,
            UiSpace.xs,
          ),
          child: Text(
            'Folders',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: t.mutedForeground,
            ),
          ),
        ),
        for (final f in state.folders)
          FolderMenu(
            state: state,
            folder: f,
            child: _SidebarItem(
              key: ValueKey('folder-${f.id}'),
              label: f.name,
              regular: true,
              selected: current == _Page.library && folderId == f.id,
              onTap: () => onFolder(f.id),
              menuFor: f.name,
              trailing: switch (state.updatesIn(f.id)) {
                0 => null,
                final n => '$n',
              },
            ),
          ),
        _SidebarItem(
          label: 'New folder',
          regular: true,
          color: t.accent,
          selected: false,
          onTap: () => showNewFolderDialog(context, state),
        ),
      ],
    );
  }
}

class _SidebarItem extends StatelessWidget {
  const _SidebarItem({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.trailing,
    this.regular = false,
    this.color,
    this.icon,
    this.menuFor,
  });

  final String label;

  /// Names the menu the item's three dots open; null for no dots.
  final String? menuFor;

  /// Drawn left of [label].
  final IconData? icon;
  final String? trailing;
  final bool selected;
  final bool regular;
  final Color? color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final ink = selected ? t.onAccent : color ?? t.foreground;
    final trailing = this.trailing;
    return Padding(
      padding: const EdgeInsets.only(bottom: UiSpace.xs),
      child: Semantics(
        selected: selected,
        child: Material(
          color: selected ? t.success : Colors.transparent,
          borderRadius: BorderRadius.circular(UiRadius.control),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            hoverColor: selected ? Colors.transparent : t.hover,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                // The dots have their own room, so they sit nearer the edge.
                padding: EdgeInsets.fromLTRB(
                  UiSpace.md,
                  menuFor == null ? UiSpace.sm : UiSpace.xs,
                  menuFor == null ? UiSpace.md : UiSpace.xs,
                  menuFor == null ? UiSpace.sm : UiSpace.xs,
                ),
                child: Row(
                  spacing: UiSpace.sm,
                  children: [
                    if (icon != null) Icon(icon, size: 18, color: ink),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: ink,
                          fontWeight: regular
                              ? FontWeight.w400
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                    if (trailing != null)
                      Text(
                        trailing,
                        style: TextStyle(
                          fontFamily: UiFont.mono,
                          fontSize: 13,
                          color: ink,
                        ),
                      ),
                    if (menuFor case final name?) MoreButton(name, color: ink),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Says automatic checks are off, so a quiet Updates page isn't misread.
class _PausedBanner extends StatelessWidget {
  const _PausedBanner({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(UiSpace.md, UiSpace.sm, UiSpace.md, 0),
    child: InfoBanner(
      text: pausedLabel(context, state.settings.pausedUntil),
      color: context.ui.mutedForeground,
      action: TextButton(
        onPressed: () => state.pause(CheckPause.off),
        child: const Text('Resume'),
      ),
    ),
  );
}
