import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/format.dart';
import '../services/library_sort.dart';
import '../theme/ui_tokens.dart';
import '../widgets/accounts.dart';
import '../widgets/check_report.dart';
import '../widgets/download_frame.dart';
import '../widgets/folder_dialogs.dart';
import '../widgets/folder_menu.dart';
import '../widgets/menu_button.dart';
import '../widgets/platforms.dart';
import '../widgets/project_actions.dart' show cardAction;
import '../widgets/project_card.dart';
import '../widgets/project_menu.dart';
import '../widgets/segments.dart';
import '../widgets/selection_bar.dart';
import '../widgets/status.dart';
import 'add_dialog.dart';

/// Library: every project, as rows or cards. A folder or a filter narrows
/// the same list.
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({
    super.key,
    required this.state,
    required this.onOpen,
    required this.onFolder,
    required this.onUpdates,
    required this.onConnect,
    required this.searchFocus,
    required this.picked,
    required this.onPicked,
    this.folderId,
    this.selectedId,
    this.showFolders = false,
  });

  final AppState state;

  /// The search field's focus, for the shell's find shortcut.
  final FocusNode searchFocus;

  /// Ids of the picked projects in select mode, where a tap picks a project
  /// instead of opening it; null outside it. The shell keeps them, so Escape
  /// can end it wherever the keyboard is.
  final Set<String>? picked;

  /// Asks for other picks, or with null to end select mode.
  final ValueChanged<Set<String>?> onPicked;
  final ValueChanged<Project> onOpen;
  final ValueChanged<String?> onFolder;

  /// Shows the Updates page, from the phone's "not checked" chip.
  final VoidCallback onUpdates;

  /// Opens Settings > Accounts, from the phone's rate limit card.
  final VoidCallback onConnect;
  final String? folderId;
  final String? selectedId;

  /// Lists the folders here, for windows too narrow for the sidebar.
  final bool showFolders;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  final _search = TextEditingController();
  bool _autoOnly = false;
  bool _updatesOnly = false;
  final _oses = <String>{};

  final _projects = GlobalKey(debugLabel: 'Library projects');

  /// The project last clicked, where Shift picks from. Select mode starts and
  /// ends without one.
  String? _anchor;

  bool get _filtering =>
      _search.text.trim().isNotEmpty ||
      _autoOnly ||
      _updatesOnly ||
      _oses.isNotEmpty;

  Future<void> _sync(String folderId) async {
    final result = await widget.state.syncFolder(folderId);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(result)));
  }

  void _clearFilters() => setState(() {
    _search.clear();
    _clearToggles();
  });

  void _clearToggles() {
    _autoOnly = false;
    _updatesOnly = false;
    _oses.clear();
  }

  int get _toggles =>
      (_autoOnly ? 1 : 0) + (_updatesOnly ? 1 : 0) + _oses.length;

  List<Project> _results() {
    final id = widget.folderId;
    return widget.state.search(
      _search.text,
      autoOnly: _autoOnly,
      updatesOnly: _updatesOnly,
      folderId: id == null ? null : widget.state.folderById(id)?.id,
      oses: _oses,
    );
  }

  /// The phone's filters, applied as they change; the button just closes.
  Future<void> _showFilters() => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    backgroundColor: context.ui.card,
    isScrollControlled: true,
    builder: (sheet) => ListenableBuilder(
      listenable: widget.state,
      builder: (sheet, _) => StatefulBuilder(
        builder: (sheet, setSheet) {
          void change(VoidCallback f) {
            setState(f);
            setSheet(() {});
          }

          return _FilterSheet(
            autoOnly: _autoOnly,
            updatesOnly: _updatesOnly,
            oses: _oses,
            count: _results().length,
            onAuto: (v) => change(() => _autoOnly = v),
            onUpdates: (v) => change(() => _updatesOnly = v),
            onOs: (os, v) => change(() => v ? _oses.add(os) : _oses.remove(os)),
            onClear: () => change(_clearToggles),
            onDone: () => Navigator.pop(sheet),
          );
        },
      ),
    ),
  );

  Future<void> _showFolders() => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    backgroundColor: context.ui.card,
    isScrollControlled: true,
    builder: (sheet) => _FolderSheet(
      state: widget.state,
      folderId: widget.folderId,
      onPick: (id) {
        Navigator.pop(sheet);
        widget.onFolder(id);
      },
      onNew: () {
        Navigator.pop(sheet);
        unawaited(showNewFolderDialog(context, widget.state));
      },
    ),
  );

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_endWhenEmpty);
  }

  @override
  void didUpdateWidget(LibraryScreen old) {
    super.didUpdateWidget(old);
    if (old.picked != null && widget.picked == null) _anchor = null;
    if ((old.picked == null) != (widget.picked == null)) _holdProjects();
  }

  /// Keeps the projects where they are on the screen while select mode changes
  /// the height of a phone's header above them.
  void _holdProjects() {
    final before = _heightAboveProjects();
    final pixels = _projectsPosition?.pixels;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final after = _heightAboveProjects();
      final position = _projectsPosition;
      if (before == null || after == null || after == before) return;
      // At the very top the header itself stays in view.
      if (position == null || pixels == null || pixels <= 0) return;
      position.jumpTo(
        clampDouble(
          pixels + after - before,
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );
    });
  }

  ScrollPosition? get _projectsPosition => switch (_projects.currentContext) {
    final context? => Scrollable.of(context).position,
    null => null,
  };

  double? _heightAboveProjects() =>
      switch (_projects.currentContext?.findRenderObject()) {
        final RenderSliver sliver when sliver.geometry != null =>
          sliver.constraints.precedingScrollExtent,
        _ => null,
      };

  /// The projects on the page: what the folder, search and filters leave, and
  /// the picked ones, so nothing is picked out of sight.
  List<Project> _shown() {
    final results = _results();
    final picked = widget.picked ?? const {};
    if (picked.isEmpty) return results;
    final ids = {...picked, for (final p in results) p.id};
    return [
      for (final p in widget.state.projects)
        if (ids.contains(p.id)) p,
    ];
  }

  /// Ends select mode with nothing left to pick.
  void _endWhenEmpty() {
    if (widget.picked != null && _shown().isEmpty) _stopSelecting();
  }

  void _startSelecting() {
    _anchor = null;
    widget.onPicked(const {});
  }

  void _stopSelecting() => widget.onPicked(null);

  /// Plain click opens, or toggles in select mode. Ctrl toggles one, and
  /// Shift picks the range from the last click. Both start select mode, where
  /// the open project counts as clicked.
  void _tap(Project p, List<Project> order) {
    final keys = HardwareKeyboard.instance;
    final ids = [for (final x in order) x.id];
    final picked = widget.picked;
    final open = picked == null && ids.contains(widget.selectedId)
        ? widget.selectedId
        : null;
    if (keys.isShiftPressed) {
      final anchor = ids.contains(_anchor) ? _anchor! : open ?? p.id;
      final a = ids.indexOf(anchor);
      final b = ids.indexOf(p.id);
      _anchor = anchor;
      _pick({...ids.sublist(min(a, b), max(a, b) + 1)});
    } else if (picked != null || keys.isControlPressed || keys.isMetaPressed) {
      final others = {...?picked, ?open}..remove(p.id);
      final unpick = picked?.contains(p.id) ?? false;
      _anchor = p.id;
      _pick({...others, if (!unpick) p.id});
    } else {
      _anchor = p.id;
      widget.onOpen(p);
    }
  }

  /// Picks by a click. The first one may bring the bar down over the clicked
  /// row, which has the focus.
  void _pick(Set<String> ids) {
    if (widget.picked == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final row = primaryFocus?.context;
        if (row == null) return;
        unawaited(
          Scrollable.ensureVisible(
            row,
            alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
          ),
        );
      });
    }
    widget.onPicked(ids);
  }

  @override
  void dispose() {
    widget.state.removeListener(_endWhenEmpty);
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.state, _search]),
      builder: (context, _) {
        final t = context.ui;
        final state = widget.state;
        // By width on every device, as the shell does.
        final phone = context.layout == UiLayout.phone;
        final pad = phone ? UiSpace.lg : UiSpace.xl;
        final id = widget.folderId;
        final folder = id == null ? null : state.folderById(id);
        final settings = state.settings;

        final results = sortProjects(_shown(), settings.sort);
        // Inside a folder there is only that one to group by.
        final grouped = settings.libraryByFolder && folder == null;
        List<_Section> sections(Iterable<Project> ps) => grouped
            ? byFolder([...ps], state.folders)
            : [
                if (ps.isNotEmpty) (null, [...ps]),
              ];
        // Shown in this order: the auto-download group first.
        final auto = sections(results.where((p) => p.autoDownload));
        final other = sections(results.where((p) => !p.autoDownload));
        final order = [
          for (final (_, ps) in [...auto, ...other]) ...ps,
        ];
        final pickedIds = widget.picked;
        final selecting = pickedIds != null;
        final picked = [
          for (final p in order)
            if (selecting && pickedIds.contains(p.id)) p,
        ];
        final scope = folder == null
            ? state.projects.length
            : state.inFolder(folder.id).length;
        final notice = state.notice;

        void add() => showAddDialog(context, state, folderId: folder?.id);

        final Widget content;
        if (state.projects.isEmpty && state.folders.isEmpty) {
          content = _Message(
            'Your library is empty',
            'Add a GitHub, GitLab or Codeberg repository link to start tracking its releases.',
            action: FilledButton(
              onPressed: add,
              child: const Text('Add repositories'),
            ),
          );
        } else if (results.isEmpty && _filtering) {
          content = _Message(
            'No projects match',
            'Try removing a word or a filter.',
            action: OutlinedButton(
              onPressed: _clearFilters,
              child: const Text('Clear filters'),
            ),
          );
        } else if (results.isEmpty) {
          content = _Message(
            folder == null ? 'No projects yet' : 'This folder is empty',
            folder == null
                ? 'Add a repository to start tracking its releases.'
                : 'Add projects here, or tick this folder in a project\'s '
                      'Settings tab.',
            action: FilledButton(
              onPressed: add,
              child: const Text('Add repositories'),
            ),
          );
        } else {
          content = Actions(
            actions: {DirectionalFocusIntent: ProjectArrows()},
            child: _Groups(
              state: state,
              filtering: _filtering,
              auto: auto,
              other: other,
              grouped: grouped,
              pad: pad,
              // Inside a folder every row would name that same folder.
              showFolder: folder == null,
              selecting: selecting,
              selected: (p) =>
                  selecting ? picked.contains(p) : p.id == widget.selectedId,
              onTap: (p) => _tap(p, order),
              menuFor: (p) =>
                  (child) => ProjectMenu(
                    state: state,
                    project: p,
                    group: picked.contains(p) ? picked : const [],
                    onGroupRemoved: _stopSelecting,
                    child: child,
                  ),
            ),
          );
        }

        final barPadding = EdgeInsets.symmetric(
          horizontal: pad,
          vertical: UiSpace.lg,
        );
        final onSelect = order.isEmpty ? null : _startSelecting;
        // A phone's bar is one line, with the actions where its tabs were.
        final phoneBar = Padding(
          padding: barPadding,
          child: SelectionTitle(
            count: picked.length,
            onAll: picked.length == order.length
                ? null
                : () => widget.onPicked({for (final p in order) p.id}),
            onClose: _stopSelecting,
          ),
        );
        final toolbar = Stack(
          children: [
            // Keeps its room, so the list below stays put.
            Visibility(
              visible: !selecting,
              maintainState: true,
              maintainAnimation: true,
              maintainSize: true,
              child: Padding(
                padding: barPadding,
                child: Column(
                  spacing: UiSpace.lg,
                  children: [
                    LayoutBuilder(
                      builder: (context, box) => Row(
                        spacing: UiSpace.sm,
                        children: [
                          Expanded(
                            child: state.projects.isEmpty
                                ? const SizedBox.shrink()
                                : _SearchField(
                                    search: _search,
                                    focus: widget.searchFocus,
                                    hint: folder == null
                                        ? 'Search, or tag:name'
                                        : 'Search in ${folder.name}',
                                  ),
                          ),
                          // A phone has the rest under the title.
                          if (phone)
                            _SelectButton(onSelect)
                          else
                            ..._pageActions(
                              context,
                              state,
                              width: box.maxWidth,
                              folder: folder,
                              onSync: _sync,
                              onAdd: add,
                            ),
                        ],
                      ),
                    ),
                    if (phone)
                      Row(
                        spacing: UiSpace.xs,
                        children: [
                          // Wraps when large text leaves no room.
                          Expanded(
                            child: Wrap(
                              spacing: UiSpace.xs,
                              runSpacing: UiSpace.xs,
                              children: [
                                ViewSwitch(state: state, phone: true),
                                SortMenu(
                                  state: state,
                                  folders: folder == null,
                                  phone: true,
                                ),
                              ],
                            ),
                          ),
                          Badge(
                            isLabelVisible: _toggles > 0,
                            backgroundColor: t.foreground,
                            textColor: t.background,
                            label: Text('$_toggles'),
                            child: IconButton(
                              tooltip: 'Filters',
                              icon: const Icon(Icons.tune, size: UiSize.icon),
                              style: toggleButtonStyle(
                                context,
                                on: _toggles > 0,
                              ),
                              onPressed: _showFilters,
                            ),
                          ),
                        ],
                      )
                    else if (state.projects.isNotEmpty)
                      _FilterRow(
                        state: state,
                        autoOnly: _autoOnly,
                        updatesOnly: _updatesOnly,
                        oses: _oses,
                        onAuto: (v) => setState(() => _autoOnly = v),
                        onUpdates: (v) => setState(() => _updatesOnly = v),
                        onOs: (os, v) => setState(
                          () => v ? _oses.add(os) : _oses.remove(os),
                        ),
                        onSelect: onSelect,
                        folders: folder == null,
                      ),
                  ],
                ),
              ),
            ),
            if (selecting)
              // Only the bar covers the list, not all the room it keeps.
              ColoredBox(
                color: t.background,
                child: Padding(
                  padding: barPadding,
                  child: SelectionBar(
                    state: state,
                    picked: picked,
                    onAll: picked.length == order.length
                        ? null
                        : () => widget.onPicked({for (final p in order) p.id}),
                    onClose: _stopSelecting,
                  ),
                ),
              ),
          ],
        );

        // A phone's empty library has nothing to search or filter; a desktop
        // still needs Add, and Sync for an empty folder.
        final showToolbar = !phone || state.projects.isNotEmpty;
        final top = <Widget>[
          if (phone && !selecting)
            ..._phoneHeader(
              context,
              state,
              folder: folder,
              onAdd: add,
              onFolders: _showFolders,
              onUpdatesOnly: () => setState(() => _updatesOnly = true),
              onUpdates: widget.onUpdates,
              onConnect: widget.onConnect,
            ),
          if (notice != null)
            InfoBanner(
              text: notice,
              color: t.warning,
              action: TextButton(
                onPressed: state.dismissNotice,
                child: const Text('Dismiss'),
              ),
            ),
          for (final host in state.accounts.expired)
            ExpiredAccountBanner(state: state, host: host),
          // A phone picks the folder from its title.
          if (widget.showFolders && !phone)
            _FolderChips(
              state: state,
              folderId: folder?.id,
              onFolder: widget.onFolder,
            ),
        ];

        // Tab goes through the page's top, the toolbar, then the projects. By
        // place alone it would mix the pinned bar with the rows behind it.
        return FocusTraversalGroup(
          policy: OrderedTraversalPolicy(),
          child: CustomScrollView(
            slivers: [
              FocusTraversalOrder(
                order: const NumericFocusOrder(0),
                child: SliverPadding(
                  // The toolbar brings its own gap.
                  padding: EdgeInsets.fromLTRB(
                    pad,
                    top.isEmpty ? pad - UiSpace.lg : pad,
                    pad,
                    showToolbar ? 0 : UiSpace.lg,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: UiSpace.lg,
                      children: top,
                    ),
                  ),
                ),
              ),
              // Pinned while selecting, so the bar is there however far down the
              // list the picks are.
              if (showToolbar)
                FocusTraversalOrder(
                  order: const NumericFocusOrder(1),
                  child: !selecting
                      ? SliverToBoxAdapter(child: toolbar)
                      : PinnedHeaderSliver(
                          child: phone
                              ? ColoredBox(color: t.background, child: phoneBar)
                              : toolbar,
                        ),
                ),
              if (_filtering)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(pad, 0, pad, UiSpace.lg),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: UiSpace.lg,
                      children: [
                        if (phone && _toggles > 0)
                          _ActiveFilters(
                            autoOnly: _autoOnly,
                            updatesOnly: _updatesOnly,
                            oses: _oses,
                            onAuto: () => setState(() => _autoOnly = false),
                            onUpdates: () =>
                                setState(() => _updatesOnly = false),
                            onOs: (os) => setState(() => _oses.remove(os)),
                            onClear: () => setState(_clearToggles),
                          ),
                        Text(
                          'Results  ${results.length} of $scope',
                          style: t.sectionLabel,
                        ),
                      ],
                    ),
                  ),
                ),
              KeyedSubtree(key: _projects, child: content),
              const SliverToBoxAdapter(child: SizedBox(height: UiSpace.lg)),
            ],
          ),
        );
      },
    );
  }
}

/// The desktop's right end of the search line: when it was last checked or how
/// far a check has come, Sync for a folder that follows a list, Check and Add.
/// Only icons where [width] is short.
List<Widget> _pageActions(
  BuildContext context,
  AppState state, {
  required double width,
  required Folder? folder,
  required ValueChanged<String> onSync,
  required VoidCallback onAdd,
}) {
  final t = context.ui;
  final height = controlHeight(context);
  final short = width < UiBreak.shortTop;
  final checking = state.checking;
  final syncing = folder != null && state.syncing(folder.id);

  Widget button(
    String label,
    String tooltip,
    Widget icon,
    VoidCallback? onPressed,
  ) => short
      ? IconButton(
          tooltip: tooltip,
          style: toggleButtonStyle(context, on: false),
          onPressed: onPressed,
          icon: icon,
        )
      : SizedBox(
          height: height,
          child: Tooltip(
            message: tooltip,
            child: OutlinedButton.icon(
              onPressed: onPressed,
              icon: icon,
              label: Text(label),
            ),
          ),
        );

  return [
    ConstrainedBox(
      constraints: BoxConstraints(maxWidth: width * 0.3),
      child: checking
          ? Text(
              state.checkingLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: t.mutedForeground),
            )
          : CheckedLine(
              state,
              of: folder == null ? null : state.inFolder(folder.id),
            ),
    ),
    if (folder != null && folder.source != FolderSource.local)
      button(
        'Sync',
        syncing ? 'Syncing...' : 'Sync this folder with its list',
        syncing
            ? const BusySpinner()
            : const Icon(Icons.cloud_sync_outlined, size: UiSize.icon),
        syncing ? null : () => onSync(folder.id),
      ),
    button(
      'Check',
      'Check all projects for updates',
      checking
          ? const BusySpinner()
          : const Icon(Icons.sync, size: UiSize.icon),
      state.checkAllWhenIdle,
    ),
    SizedBox(
      height: height,
      child: Tooltip(
        message: 'Add repositories',
        child: FilledButton.icon(
          onPressed: onAdd,
          icon: const Icon(Icons.add, size: UiSize.icon),
          label: const Text('Add'),
        ),
      ),
    ),
  ];
}

/// The phone's own top of the page: the folder picker as the title, Check,
/// the counts with when it was checked, and the rate limit card.
List<Widget> _phoneHeader(
  BuildContext context,
  AppState state, {
  required Folder? folder,
  required VoidCallback onFolders,
  required VoidCallback onAdd,
  required VoidCallback onUpdatesOnly,
  required VoidCallback onUpdates,
  required VoidCallback onConnect,
}) {
  final t = context.ui;
  final scope = folder == null ? state.projects : state.inFolder(folder.id);
  final updates = scope
      .where((p) => p.state == ProjectState.updateAvailable)
      .length;
  final unchecked = scope.where((p) => state.errorFor(p.id) != null).length;
  final limit = state.accounts.of(Host.github) == null
      ? state.githubRateLimit?.resetAt?.toLocal()
      : null;
  Widget part(String text, {Color? color, VoidCallback? onTap}) {
    final label = Text(
      text,
      style: color == null ? t.caption : t.sectionLabel.copyWith(color: color),
    );
    return onTap == null
        ? label
        : Semantics(
            button: true,
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(UiRadius.control),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: UiSize.control),
                child: Align(widthFactor: 1, heightFactor: 1, child: label),
              ),
            ),
          );
  }

  final parts = [
    part(plural(scope.length, 'project')),
    if (updates > 0)
      part(plural(updates, 'update'), color: t.accent, onTap: onUpdatesOnly),
    if (unchecked > 0)
      part('$unchecked not checked', color: t.warning, onTap: onUpdates),
    part(checkedLabel(context, state, of: folder == null ? null : scope)),
  ];

  return [
    Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: Semantics(
                  button: true,
                  child: InkWell(
                    key: const ValueKey('library-title'),
                    onTap: onFolders,
                    borderRadius: BorderRadius.circular(UiRadius.control),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            folder?.name ?? 'All projects',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.headline,
                          ),
                        ),
                        Icon(
                          Icons.arrow_drop_down,
                          semanticLabel: 'Choose a folder',
                          color: t.foreground,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: state.checking
                  ? state.checkingLabel
                  : 'Check all projects for updates',
              onPressed: state.checkAllWhenIdle,
              icon: state.checking
                  ? const BusySpinner()
                  : const Icon(Icons.sync),
            ),
            IconButton.filled(
              tooltip: 'Add repositories',
              onPressed: onAdd,
              icon: const Icon(Icons.add),
            ),
          ],
        ),
        if (state.projects.isNotEmpty)
          Wrap(
            // Space alone sets the parts apart: a dot between them would be
            // left at the end of a line that wraps.
            spacing: UiSpace.lg,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: parts,
          ),
      ],
    ),
    if (limit != null)
      InfoBanner(
        text:
            'GitHub limit reached. Resets '
            '${TimeOfDay.fromDateTime(limit).format(context)}.',
        color: t.warning,
        action: TextButton(onPressed: onConnect, child: const Text('Connect')),
      ),
  ];
}

/// The folders as chips, for windows too narrow for the sidebar.
class _FolderChips extends StatelessWidget {
  const _FolderChips({
    required this.state,
    required this.folderId,
    required this.onFolder,
  });

  final AppState state;
  final String? folderId;
  final ValueChanged<String?> onFolder;

  @override
  Widget build(BuildContext context) => ChipStrip(
    children: [
      for (final f in state.folders)
        FolderMenu(
          state: state,
          folder: f,
          // Built below the menu, so the chip can reach it.
          child: Builder(
            builder: (context) => FilterChip(
              key: ValueKey('folder-${f.id}'),
              label: Text(f.name),
              selected: f.id == folderId,
              onSelected: (on) => onFolder(on ? f.id : null),
              deleteIcon: const Icon(Icons.more_vert, size: UiSize.icon),
              deleteButtonTooltipMessage: 'More actions for ${f.name}',
              onDeleted: () => MenuOpener.of(context)?.open(context),
            ),
          ),
        ),
      ActionChip(
        label: const Text('New folder'),
        onPressed: () => showNewFolderDialog(context, state),
      ),
    ],
  );
}

class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.search,
    required this.focus,
    required this.hint,
  });

  final TextEditingController search;
  final FocusNode focus;
  final String hint;

  @override
  Widget build(BuildContext context) {
    final height = controlHeight(context);
    final iconBox = BoxConstraints.tightFor(
      width: UiSize.iconButton,
      height: height,
    );
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Actions(
          // Escape clears the text, and with none does what it does
          // elsewhere.
          actions: {
            if (search.text.isNotEmpty)
              DismissIntent: CallbackAction<DismissIntent>(
                onInvoke: (_) {
                  search.clear();
                  return null;
                },
              ),
          },
          child: TextField(
            controller: search,
            focusNode: focus,
            textAlignVertical: TextAlignVertical.center,
            decoration: InputDecoration(
              hintText: hint,
              constraints: BoxConstraints.tightFor(height: height),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: UiSpace.md,
              ),
              prefixIcon: const Icon(Icons.search, size: UiSize.icon),
              prefixIconConstraints: iconBox,
              suffixIconConstraints: iconBox,
              suffixIcon: search.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear search',
                      padding: EdgeInsets.zero,
                      onPressed: search.clear,
                      icon: const Icon(Icons.close, size: UiSize.icon),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Starts select mode. Off with nothing to pick.
class _SelectButton extends StatelessWidget {
  const _SelectButton(this.onPressed, {this.short = false});

  final VoidCallback? onPressed;

  /// Shows an icon in place of the word.
  final bool short;

  @override
  Widget build(BuildContext context) => short
      ? IconButton(
          tooltip: 'Select',
          style: toggleButtonStyle(context, on: false),
          onPressed: onPressed,
          icon: const Icon(Icons.checklist, size: UiSize.icon),
        )
      : SizedBox(
          height: controlHeight(context),
          child: OutlinedButton(
            onPressed: onPressed,
            child: const Text('Select'),
          ),
        );
}

/// List or grid on the left, the filters and Select on the right.
class _FilterRow extends StatelessWidget {
  const _FilterRow({
    required this.state,
    required this.autoOnly,
    required this.updatesOnly,
    required this.oses,
    required this.onAuto,
    required this.onUpdates,
    required this.onOs,
    required this.onSelect,
    required this.folders,
  });

  final AppState state;
  final VoidCallback? onSelect;

  /// As in [SortMenu].
  final bool folders;
  final bool autoOnly;
  final bool updatesOnly;
  final Set<String> oses;
  final ValueChanged<bool> onAuto;
  final ValueChanged<bool> onUpdates;
  final void Function(String os, bool on) onOs;

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, box) => _row(context, box.maxWidth));

  Widget _row(BuildContext context, double width) {
    final t = context.ui;
    final short = width < UiBreak.shortFilters;
    // The filters move to their own line when they don't fit beside the view
    // switch, and wrap again if one line is not enough.
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: UiSpace.sm,
      children: [
        Expanded(
          child: Wrap(
            spacing: UiSpace.lg,
            runSpacing: UiSpace.sm,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                spacing: UiSpace.xs,
                children: [
                  ViewSwitch(state: state),
                  // Its words give way to the filters in a narrow list.
                  SortMenu(
                    state: state,
                    folders: folders,
                    phone: width < UiBreak.shortSort,
                  ),
                ],
              ),
              Wrap(
                spacing: UiSpace.xs,
                runSpacing: UiSpace.xs,
                children: [
                  FilterToggle(
                    tooltip: short ? 'Auto-download' : null,
                    label: Text(short ? 'Auto' : 'Auto-download'),
                    selected: autoOnly,
                    onSelected: onAuto,
                  ),
                  FilterToggle(
                    label: const Text('Updates'),
                    selected: updatesOnly,
                    onSelected: onUpdates,
                  ),
                  for (final MapEntry(key: os, value: label)
                      in osLabels.entries)
                    FilterToggle(
                      tooltip: label,
                      label: FaIcon(
                        osIcons[os],
                        size: UiSize.icon,
                        color: t.foreground,
                      ),
                      selected: oses.contains(os),
                      onSelected: (v) => onOs(os, v),
                    ),
                ],
              ),
            ],
          ),
        ),
        _SelectButton(onSelect, short: short),
      ],
    );
  }
}

/// The phone's filters that are on, each removable, with Clear.
class _ActiveFilters extends StatelessWidget {
  const _ActiveFilters({
    required this.autoOnly,
    required this.updatesOnly,
    required this.oses,
    required this.onAuto,
    required this.onUpdates,
    required this.onOs,
    required this.onClear,
  });

  final bool autoOnly;
  final bool updatesOnly;
  final Set<String> oses;
  final VoidCallback onAuto;
  final VoidCallback onUpdates;
  final ValueChanged<String> onOs;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return Wrap(
      spacing: UiSpace.sm,
      runSpacing: UiSpace.sm,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (autoOnly)
          FilterTag(label: const Text('Auto-download'), onRemoved: onAuto),
        if (updatesOnly)
          FilterTag(label: const Text('Updates'), onRemoved: onUpdates),
        for (final MapEntry(key: os, value: label) in osLabels.entries)
          if (oses.contains(os))
            FilterTag(
              label: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: UiSpace.xs,
                children: [
                  FaIcon(
                    osIcons[os],
                    size: UiSize.iconSmall,
                    color: t.foreground,
                  ),
                  Text(label),
                ],
              ),
              onRemoved: () => onOs(os),
            ),
        TextButton(onPressed: onClear, child: const Text('Clear')),
      ],
    );
  }
}

/// The phone's filter sheet. Each change applies at once.
class _FilterSheet extends StatelessWidget {
  const _FilterSheet({
    required this.autoOnly,
    required this.updatesOnly,
    required this.oses,
    required this.count,
    required this.onAuto,
    required this.onUpdates,
    required this.onOs,
    required this.onClear,
    required this.onDone,
  });

  final bool autoOnly;
  final bool updatesOnly;
  final Set<String> oses;

  /// How many projects the filters leave.
  final int count;
  final ValueChanged<bool> onAuto;
  final ValueChanged<bool> onUpdates;
  final void Function(String os, bool on) onOs;
  final VoidCallback onClear;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    Widget label(String text) => Padding(
      padding: const EdgeInsets.only(top: UiSpace.xs),
      child: Text(text, style: t.sectionLabel),
    );
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          UiSpace.lg,
          0,
          UiSpace.lg,
          UiSpace.lg,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: UiSpace.md,
          children: [
            Text('Filter projects', style: t.pageTitle),
            label('Show only'),
            Wrap(
              spacing: UiSpace.sm,
              runSpacing: UiSpace.sm,
              children: [
                FilterChip(
                  label: const Text('Auto-download'),
                  selected: autoOnly,
                  onSelected: onAuto,
                ),
                FilterChip(
                  label: const Text('Updates'),
                  selected: updatesOnly,
                  onSelected: onUpdates,
                ),
              ],
            ),
            label('Has files for'),
            Wrap(
              spacing: UiSpace.sm,
              runSpacing: UiSpace.sm,
              children: [
                for (final MapEntry(key: os, value: name) in osLabels.entries)
                  FilterChip(
                    avatar: FaIcon(
                      osIcons[os],
                      size: UiSize.iconSmall,
                      color: t.foreground,
                    ),
                    label: Text(name),
                    selected: oses.contains(os),
                    showCheckmark: false,
                    onSelected: (v) => onOs(os, v),
                  ),
              ],
            ),
            const SizedBox(height: UiSpace.sm),
            Row(
              spacing: UiSpace.sm,
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: onClear,
                    child: const Text('Clear'),
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: FilledButton(
                    onPressed: onDone,
                    child: Text('Show ${plural(count, 'project')}'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The phone's folder picker, opened from the title. Long-press a folder
/// for its menu, as on its chip.
class _FolderSheet extends StatelessWidget {
  const _FolderSheet({
    required this.state,
    required this.folderId,
    required this.onPick,
    required this.onNew,
  });

  final AppState state;
  final String? folderId;
  final ValueChanged<String?> onPick;
  final VoidCallback onNew;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    Widget tile(
      String? id,
      String name,
      int count,
      IconData icon, {
      int updates = 0,
    }) {
      final on = id == folderId;
      return ListTile(
        selected: on,
        selectedTileColor: t.selection,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(UiRadius.control),
        ),
        leading: Icon(icon, color: t.foreground),
        title: Text(
          name,
          style: TextStyle(
            fontWeight: on ? FontWeight.w600 : FontWeight.w400,
            color: t.foreground,
          ),
        ),
        // Built inside the folder's menu, so the dots can reach it.
        trailing: Builder(
          builder: (context) => Row(
            mainAxisSize: MainAxisSize.min,
            spacing: UiSpace.sm,
            children: [
              if (updates > 0) Badge(label: Text('$updates')),
              Text(
                '$count',
                style: TextStyle(
                  fontFamily: UiFont.mono,
                  color: t.mutedForeground,
                ),
              ),
              if (id != null) MoreButton(name),
            ],
          ),
        ),
        onTap: () => onPick(id),
      );
    }

    return ListenableBuilder(
      listenable: state,
      builder: (context, _) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
            UiSpace.sm,
            0,
            UiSpace.sm,
            UiSpace.lg,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  UiSpace.sm,
                  0,
                  UiSpace.sm,
                  UiSpace.sm,
                ),
                child: Text('Folders', style: t.pageTitle),
              ),
              tile(
                null,
                'All projects',
                state.projects.length,
                Icons.grid_view,
              ),
              for (final f in state.folders)
                FolderMenu(
                  state: state,
                  folder: f,
                  child: tile(
                    f.id,
                    f.name,
                    state.inFolder(f.id).length,
                    Icons.folder_outlined,
                    updates: state.updatesIn(f.id),
                  ),
                ),
              ListTile(
                leading: Icon(
                  Icons.create_new_folder_outlined,
                  color: t.accent,
                ),
                title: Text('New folder', style: TextStyle(color: t.accent)),
                onTap: onNew,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What the page says in place of projects when there are none to show.
class _Message extends StatelessWidget {
  const _Message(this.title, this.body, {this.action});

  final String title;
  final String body;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.all(UiSpace.xxl),
        child: Column(
          children: [
            Text(title, style: t.pageTitle),
            const SizedBox(height: UiSpace.xs),
            Text(
              body,
              textAlign: TextAlign.center,
              style: TextStyle(color: t.mutedForeground),
            ),
            if (action != null) ...[
              const SizedBox(height: UiSpace.lg),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

/// Projects shown together, and the folder that names them.
typedef _Section = (Folder?, List<Project>);

/// The projects as rows or cards: the auto-download group, then the rest.
class _Groups extends StatelessWidget {
  const _Groups({
    required this.state,
    required this.filtering,
    required this.auto,
    required this.other,
    required this.grouped,
    required this.pad,
    required this.showFolder,
    required this.selecting,
    required this.selected,
    required this.onTap,
    required this.menuFor,
  });

  final AppState state;

  /// A filter is on, so an empty group has nothing to teach.
  final bool filtering;
  final List<_Section> auto;
  final List<_Section> other;

  /// Each section gets its folder's name.
  final bool grouped;
  final double pad;

  /// Each project names its folder.
  final bool showFolder;

  /// Each project shows a checkbox, ticked when [selected].
  final bool selecting;
  final bool Function(Project p) selected;
  final ValueChanged<Project> onTap;
  final ProjectMenuWrap Function(Project p) menuFor;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final now = state.clock();
    final grid = state.settings.gridView;
    final phone = context.layout == UiLayout.phone;
    final showAuto = !filtering || auto.isNotEmpty;
    final scale = MediaQuery.textScalerOf(context).scale(1);

    Widget item(Project p) {
      final status = statusFor(state, p, t, now);
      final folderLabel = showFolder && p.folderIds.isNotEmpty
          ? state.folderById(p.folderIds.first)?.name
          : null;
      // Tab visits a project and what is in it before the next one.
      return FocusTraversalGroup(
        key: ValueKey('download:${p.id}'),
        child: DownloadFrame(
          state: state,
          project: p,
          selecting: selecting,
          radius: grid ? (phone ? UiRadius.phoneCard : UiRadius.card) : 0,
          alignment: grid ? Alignment.bottomRight : Alignment.centerRight,
          child: phone
              ? grid
                    ? PhoneProjectCard(
                        key: ValueKey(p.id),
                        project: p,
                        status: status,
                        folderLabel: folderLabel,
                        downloading: state.platformsFor(p),
                        selected: selected(p),
                        selecting: selecting,
                        onOpen: () => onTap(p),
                        menu: menuFor(p),
                        action: cardAction(context, state, p),
                      )
                    : PhoneProjectRow(
                        key: ValueKey(p.id),
                        project: p,
                        status: status,
                        folderLabel: folderLabel,
                        downloading: state.platformsFor(p),
                        selected: selected(p),
                        selecting: selecting,
                        onOpen: () => onTap(p),
                        menu: menuFor(p),
                      )
              : grid
              ? ProjectCard(
                  key: ValueKey(p.id),
                  project: p,
                  status: status,
                  folderLabel: folderLabel,
                  downloading: state.platformsFor(p),
                  selected: selected(p),
                  selecting: selecting,
                  onOpen: () => onTap(p),
                  menu: menuFor(p),
                )
              : ProjectRow(
                  key: ValueKey(p.id),
                  project: p,
                  status: status,
                  folderLabel: folderLabel,
                  downloading: state.platformsFor(p),
                  selected: selected(p),
                  selecting: selecting,
                  onOpen: () => onTap(p),
                  menu: menuFor(p),
                ),
        ),
      );
    }

    // A phone's rows run edge to edge; its cards stack in one column.
    Widget view(List<Project> items) => phone && !grid
        ? SliverMainAxisGroup(
            slivers: [
              SliverToBoxAdapter(child: Divider(height: 1, color: t.border)),
              SliverList.builder(
                itemCount: items.length,
                itemBuilder: (context, i) => item(items[i]),
              ),
            ],
          )
        : SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: pad),
            sliver: grid && phone
                ? SliverList.separated(
                    itemCount: items.length,
                    itemBuilder: (context, i) => item(items[i]),
                    separatorBuilder: (_, _) =>
                        const SizedBox(height: UiSpace.sm),
                  )
                : grid
                ? SliverGrid.builder(
                    gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: UiSize.card,
                      // Grows with the user's text size so nothing clips.
                      mainAxisExtent: 144 * scale,
                      crossAxisSpacing: UiSpace.md,
                      mainAxisSpacing: UiSpace.md,
                    ),
                    itemCount: items.length,
                    itemBuilder: (context, i) => item(items[i]),
                  )
                : ProjectTable(
                    count: items.length,
                    selecting: selecting,
                    row: (context, i) => item(items[i]),
                  ),
          );

    Widget title(Key key, String text, int count) => SliverPadding(
      padding: EdgeInsets.fromLTRB(pad, 0, pad, UiSpace.sm),
      sliver: SliverToBoxAdapter(child: GroupTitle(text, count, key: key)),
    );

    List<Widget> sections(List<_Section> all) => [
      for (final (i, (folder, ps)) in all.indexed) ...[
        if (grouped)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              pad,
              i == 0 ? 0 : UiSpace.lg,
              pad,
              UiSpace.sm,
            ),
            sliver: SliverToBoxAdapter(
              child: Text(
                '${folder?.name ?? 'No folder'}  ${ps.length}',
                style: t.sectionLabel,
              ),
            ),
          ),
        view(ps),
      ],
    ];

    int count(List<_Section> all) => all.fold(0, (n, s) => n + s.$2.length);

    return SliverMainAxisGroup(
      slivers: [
        if (showAuto)
          title(const ValueKey('group-auto'), 'Auto-download', count(auto)),
        if (showAuto && auto.isEmpty)
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: pad),
            sliver: SliverToBoxAdapter(
              child: Text(
                "Turn on Auto-download in a project's menu to see it here.",
                style: TextStyle(color: t.mutedForeground),
              ),
            ),
          )
        else
          ...sections(auto),
        if (other.isNotEmpty) ...[
          if (showAuto)
            const SliverToBoxAdapter(child: SizedBox(height: UiSpace.xl)),
          title(const ValueKey('group-other'), 'Other projects', count(other)),
          ...sections(other),
        ],
      ],
    );
  }
}
