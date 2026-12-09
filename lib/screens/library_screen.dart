import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/library_sort.dart';
import '../theme/ui_tokens.dart';
import '../widgets/accounts.dart';
import '../widgets/check_report.dart';
import '../widgets/download_frame.dart';
import '../widgets/folder_menu.dart';
import '../widgets/menu_button.dart';
import '../widgets/platforms.dart';
import '../widgets/project_actions.dart' show cardAction;
import '../widgets/project_card.dart';
import '../widgets/project_menu.dart';
import '../widgets/segments.dart';
import '../widgets/status.dart';
import 'add_dialog.dart';

/// Library: every project, as rows or cards. A folder or a
/// filter narrows the same list.
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({
    super.key,
    required this.state,
    required this.onOpen,
    required this.onFolder,
    required this.onUpdates,
    required this.onConnect,
    this.folderId,
    this.selectedId,
    this.showFolders = false,
  });

  final AppState state;
  final ValueChanged<Project> onOpen;
  final ValueChanged<String?> onFolder;

  /// Shows the Updates tab, from the phone's "not checked" chip.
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

  /// Ctrl or Shift clicked projects. Shift picks from [_anchor].
  final _picked = <String>{};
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
        showNewFolderDialog(context, widget.state);
      },
    ),
  );

  /// Plain click opens and clears the picks. Ctrl toggles one, starting
  /// from the open project; Shift picks the range from the last click.
  void _tap(Project p, List<Project> order) {
    final keys = HardwareKeyboard.instance;
    final ids = [for (final x in order) x.id];
    final anchor = ids.contains(_anchor) ? _anchor : widget.selectedId;
    if (keys.isShiftPressed && anchor != null && ids.contains(anchor)) {
      final a = ids.indexOf(anchor);
      final b = ids.indexOf(p.id);
      setState(
        () => _picked
          ..clear()
          ..addAll(ids.sublist(min(a, b), max(a, b) + 1)),
      );
    } else if (keys.isControlPressed || keys.isMetaPressed) {
      setState(() {
        final open = widget.selectedId;
        if (_picked.isEmpty && open != null && ids.contains(open)) {
          _picked.add(open);
        }
        if (!_picked.remove(p.id)) _picked.add(p.id);
        _anchor = p.id;
      });
    } else {
      setState(() {
        _picked.clear();
        _anchor = p.id;
      });
      widget.onOpen(p);
    }
  }

  bool _onKey(KeyEvent e) {
    if (e is! KeyDownEvent ||
        e.logicalKey != LogicalKeyboardKey.escape ||
        _picked.isEmpty ||
        MenuFocus.anyOpen ||
        // Off when another tab is showing; the Library stays built behind it.
        !TickerMode.valuesOf(context).enabled ||
        !(ModalRoute.of(context)?.isCurrent ?? true)) {
      return false;
    }
    setState(_picked.clear);
    return true;
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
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
        final width = MediaQuery.sizeOf(context).width;
        // By width on every device, as the shell does.
        final phone = width < phoneBelow;
        final pad = phone ? UiSpace.lg : UiSpace.xl;
        final id = widget.folderId;
        final folder = id == null ? null : state.folderById(id);
        final settings = state.settings;

        final results = sortProjects(_results(), settings.sort);
        // Shown in this order: the auto-download group first.
        final auto = [...results.where((p) => p.autoDownload)];
        final other = [...results.where((p) => !p.autoDownload)];
        final order = [...auto, ...other];
        // Removed or filtered out projects stop counting as picked.
        _picked.retainWhere({for (final p in order) p.id}.contains);
        final picked = [
          for (final p in order)
            if (_picked.contains(p.id)) p,
        ];
        final scope = folder == null
            ? state.projects.length
            : state.inFolder(folder.id).length;
        final notice = state.notice;

        final Widget content;
        if (state.projects.isEmpty && state.folders.isEmpty) {
          content = _Message(
            'Your library is empty',
            'Add a GitHub, GitLab or Codeberg repository link to start tracking its releases.',
            action: FilledButton(
              onPressed: () => showAddDialog(context, state),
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
            'Add a repository here, or move projects in from their page.',
          );
        } else {
          content = _Groups(
            state: state,
            filtering: _filtering,
            auto: auto,
            other: other,
            pad: pad,
            // Inside a folder every row would name that same folder.
            showFolder: folder == null,
            selected: (p) => _picked.isEmpty
                ? p.id == widget.selectedId
                : _picked.contains(p.id),
            onTap: (p) => _tap(p, order),
            menuFor: (p) =>
                (child) => ProjectMenu(
                  state: state,
                  project: p,
                  group: _picked.contains(p.id) ? picked : const [],
                  child: child,
                ),
          );
        }

        return PopScope(
          canPop: folder == null,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) widget.onFolder(null);
          },
          child: CustomScrollView(
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(pad, pad, pad, UiSpace.lg),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: UiSpace.lg,
                    children: [
                      if (!phone)
                        _DesktopTitle(
                          state: state,
                          title: folder?.name ?? 'All projects',
                          onAdd: () => showAddDialog(
                            context,
                            state,
                            folderId: folder?.id,
                          ),
                        ),
                      if (phone)
                        ..._phoneHeader(
                          context,
                          state,
                          folder: folder,
                          onAdd: () => showAddDialog(
                            context,
                            state,
                            folderId: folder?.id,
                          ),
                          onFolders: _showFolders,
                          onUpdatesOnly: () =>
                              setState(() => _updatesOnly = true),
                          onUpdates: widget.onUpdates,
                          onConnect: widget.onConnect,
                        ),
                      if (notice != null)
                        _Notice(
                          notice,
                          action: 'Dismiss',
                          onPressed: state.dismissNotice,
                        ),
                      for (final host in state.accounts.expired)
                        ExpiredAccountBanner(state: state, host: host),
                      if (folder != null)
                        _FolderBar(
                          state: state,
                          folder: folder,
                          onBack: () => widget.onFolder(null),
                          onSync: () => _sync(folder.id),
                        ),
                      // A phone picks the folder from its title.
                      if (widget.showFolders && !phone)
                        _FolderChips(
                          state: state,
                          folderId: folder?.id,
                          onFolder: widget.onFolder,
                        ),
                      if (state.projects.isNotEmpty) ...[
                        _SearchRow(
                          state: state,
                          phone: phone,
                          search: _search,
                          hint: folder == null
                              ? 'Search, or tag:name'
                              : 'Search in ${folder.name}',
                          folder: folder == null
                              ? null
                              : state.inFolder(folder.id),
                        ),
                        if (phone) ...[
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
                                    SortMenu(state: state, phone: true),
                                  ],
                                ),
                              ),
                              Badge(
                                isLabelVisible: _toggles > 0,
                                backgroundColor: t.success,
                                label: Text('$_toggles'),
                                child: IconButton(
                                  tooltip: 'Filters',
                                  icon: const Icon(Icons.tune, size: 20),
                                  style: toggleButtonStyle(
                                    context,
                                    on: _toggles > 0,
                                  ),
                                  onPressed: _showFilters,
                                ),
                              ),
                            ],
                          ),
                          if (_toggles > 0)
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
                        ] else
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
                          ),
                      ],
                      if (_filtering)
                        Text(
                          'Results  ${results.length} of $scope',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: t.mutedForeground,
                          ),
                        ),
                      if (picked.isNotEmpty)
                        _SelectionBar(
                          count: picked.length,
                          onAll: () => setState(
                            () => _picked.addAll(order.map((p) => p.id)),
                          ),
                          onClear: () => setState(_picked.clear),
                        ),
                    ],
                  ),
                ),
              ),
              content,
              const SliverToBoxAdapter(child: SizedBox(height: UiSpace.lg)),
            ],
          ),
        );
      },
    );
  }
}

/// The desktop's top of the page: where you are, then Check and Add.
class _DesktopTitle extends StatelessWidget {
  const _DesktopTitle({
    required this.state,
    required this.title,
    required this.onAdd,
  });

  final AppState state;
  final String title;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final checking = state.checking;
    // Both sides loose, so leftover room goes between them and Add stays at
    // the right edge. The buttons may take up to two thirds.
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      spacing: UiSpace.sm,
      children: [
        Flexible(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.pageTitle,
          ),
        ),
        Flexible(
          flex: 2,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: UiSpace.sm,
            children: [
              // Widens to say how far a check has come.
              Flexible(
                child: Tooltip(
                  message: checking
                      ? state.checkingLabel
                      : 'Check all projects for updates',
                  child: OutlinedButton.icon(
                    onPressed: state.checkAllWhenIdle,
                    icon: checking
                        ? const BusySpinner()
                        : const Icon(Icons.sync, size: 18),
                    label: Text(
                      checking ? state.checkingLabel : 'Check',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
              Tooltip(
                message: 'Add repositories',
                child: FilledButton.icon(
                  onPressed: onAdd,
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Add'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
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
  String count(int n, String one, String many) => '$n ${n == 1 ? one : many}';
  Widget part(String text, {Color? color, VoidCallback? onTap}) {
    final label = Text(
      text,
      style: TextStyle(
        fontSize: 13,
        fontWeight: color == null ? FontWeight.w400 : FontWeight.w600,
        color: color ?? t.mutedForeground,
      ),
    );
    return onTap == null
        ? label
        : Semantics(
            button: true,
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(UiRadius.control),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Align(widthFactor: 1, heightFactor: 1, child: label),
              ),
            ),
          );
  }

  final parts = [
    part(count(scope.length, 'project', 'projects')),
    if (updates > 0)
      part(
        count(updates, 'update', 'updates'),
        color: t.success,
        onTap: onUpdatesOnly,
      ),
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
                            style: TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.w600,
                              color: t.foreground,
                            ),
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
                  ? const BusySpinner(size: 20)
                  : const Icon(Icons.sync),
            ),
            IconButton.filled(
              tooltip: 'Add repositories',
              onPressed: onAdd,
              style: IconButton.styleFrom(
                backgroundColor: t.accent,
                foregroundColor: t.onAccent,
              ),
              icon: const Icon(Icons.add),
            ),
          ],
        ),
        if (state.projects.isNotEmpty)
          Wrap(
            spacing: UiSpace.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final (i, p) in parts.indexed) ...[
                if (i > 0) Text('·', style: TextStyle(color: t.outline)),
                p,
              ],
            ],
          ),
      ],
    ),
    if (limit != null)
      _Notice(
        'GitHub limit reached. Resets '
        '${TimeOfDay.fromDateTime(limit).format(context)}.',
        action: 'Sign in',
        onPressed: onConnect,
      ),
  ];
}

/// Inside a folder: the way back, and Sync for a folder that follows a list.
class _FolderBar extends StatelessWidget {
  const _FolderBar({
    required this.state,
    required this.folder,
    required this.onBack,
    required this.onSync,
  });

  final AppState state;
  final Folder folder;
  final VoidCallback onBack;
  final VoidCallback onSync;

  @override
  Widget build(BuildContext context) {
    final syncing = state.syncing(folder.id);
    return Wrap(
      spacing: UiSpace.sm,
      runSpacing: UiSpace.sm,
      children: [
        OutlinedButton(onPressed: onBack, child: const Text('Back to library')),
        if (folder.source != FolderSource.local)
          OutlinedButton(
            onPressed: syncing ? null : onSync,
            child: Text(syncing ? 'Syncing...' : 'Sync'),
          ),
      ],
    );
  }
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
              deleteIcon: const Icon(Icons.more_vert, size: 18),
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

/// The search field, with when the library was last checked beside it.
class _SearchRow extends StatelessWidget {
  const _SearchRow({
    required this.state,
    required this.phone,
    required this.search,
    required this.hint,
    this.folder,
  });

  /// The open folder's projects, whose last check the line then reports.
  final List<Project>? folder;

  final AppState state;
  final bool phone;
  final TextEditingController search;
  final String hint;

  @override
  Widget build(BuildContext context) {
    final height = controlHeight(context);
    final iconBox = BoxConstraints.tightFor(width: 36, height: height);
    return Row(
      spacing: UiSpace.md,
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: TextField(
                controller: search,
                textAlignVertical: TextAlignVertical.center,
                decoration: InputDecoration(
                  hintText: hint,
                  constraints: BoxConstraints.tightFor(height: height),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: UiSpace.md,
                  ),
                  prefixIcon: const Icon(Icons.search, size: 18),
                  prefixIconConstraints: iconBox,
                  suffixIconConstraints: iconBox,
                  suffixIcon: search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear search',
                          padding: EdgeInsets.zero,
                          onPressed: search.clear,
                          icon: const Icon(Icons.close, size: 18),
                        ),
                ),
              ),
            ),
          ),
        ),
        // A phone says it under the title.
        if (!phone)
          ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width * 0.4,
            ),
            child: CheckedLine(state, of: folder),
          ),
      ],
    );
  }
}

/// List or grid on the left, the filters on the right.
class _FilterRow extends StatelessWidget {
  const _FilterRow({
    required this.state,
    required this.autoOnly,
    required this.updatesOnly,
    required this.oses,
    required this.onAuto,
    required this.onUpdates,
    required this.onOs,
  });

  final AppState state;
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
    // The filters move to their own line when they don't fit beside the view
    // switch, and wrap again if one line is not enough.
    return SizedBox(
      width: double.infinity,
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
              SortMenu(state: state, phone: width < 640),
            ],
          ),
          Wrap(
            spacing: UiSpace.xs,
            runSpacing: UiSpace.xs,
            children: [
              FilterToggle(
                label: const Text('Auto-download'),
                selected: autoOnly,
                onSelected: onAuto,
              ),
              FilterToggle(
                label: const Text('Updates'),
                selected: updatesOnly,
                onSelected: onUpdates,
              ),
              for (final MapEntry(key: os, value: label) in osLabels.entries)
                FilterToggle(
                  tooltip: label,
                  label: FaIcon(
                    osIcons[os],
                    size: 16,
                    color: oses.contains(os) ? t.onAccent : t.foreground,
                  ),
                  selected: oses.contains(os),
                  onSelected: (v) => onOs(os, v),
                ),
            ],
          ),
        ],
      ),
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
          InputChip(label: const Text('Auto-download'), onDeleted: onAuto),
        if (updatesOnly)
          InputChip(label: const Text('Updates'), onDeleted: onUpdates),
        for (final MapEntry(key: os, value: label) in osLabels.entries)
          if (oses.contains(os))
            InputChip(
              avatar: FaIcon(osIcons[os], size: 14, color: t.foreground),
              label: Text(label),
              onDeleted: () => onOs(os),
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
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: t.mutedForeground,
        ),
      ),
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
                      size: 14,
                      color: oses.contains(os) ? t.onAccent : t.foreground,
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
                    child: Text(
                      'Show $count ${count == 1 ? 'project' : 'projects'}',
                    ),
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

/// How many projects are picked, with Select all and Clear.
class _SelectionBar extends StatelessWidget {
  const _SelectionBar({
    required this.count,
    required this.onAll,
    required this.onClear,
  });

  final int count;
  final VoidCallback onAll;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return Wrap(
      spacing: UiSpace.sm,
      runSpacing: UiSpace.sm,
      children: [
        Container(
          height: controlHeight(context),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: UiSpace.md),
          decoration: BoxDecoration(
            color: t.selection,
            border: Border.all(color: t.success),
            borderRadius: BorderRadius.circular(UiRadius.control),
          ),
          child: Text(
            '$count selected',
            style: TextStyle(fontWeight: FontWeight.w600, color: t.foreground),
          ),
        ),
        OutlinedButton(onPressed: onAll, child: const Text('Select all')),
        OutlinedButton(onPressed: onClear, child: const Text('Clear')),
      ],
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
            Text(
              title,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: t.foreground,
              ),
            ),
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

/// The projects as rows or cards: the auto-download group, then the rest.
class _Groups extends StatelessWidget {
  const _Groups({
    required this.state,
    required this.filtering,
    required this.auto,
    required this.other,
    required this.pad,
    required this.showFolder,
    required this.selected,
    required this.onTap,
    required this.menuFor,
  });

  final AppState state;

  /// A filter is on, so an empty group has nothing to teach.
  final bool filtering;
  final List<Project> auto;
  final List<Project> other;
  final double pad;

  /// Each project names its folder.
  final bool showFolder;
  final bool Function(Project p) selected;
  final ValueChanged<Project> onTap;
  final ProjectMenuWrap Function(Project p) menuFor;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final now = state.clock();
    final grid = state.settings.gridView;
    final phone = MediaQuery.sizeOf(context).width < phoneBelow;
    final showAuto = !filtering || auto.isNotEmpty;
    final scale = MediaQuery.textScalerOf(context).scale(1);

    Widget item(Project p) {
      final status = statusFor(state, p, t, now);
      final folderLabel = showFolder && p.folderIds.isNotEmpty
          ? state.folderById(p.folderIds.first)?.name
          : null;
      return DownloadFrame(
        key: ValueKey('download:${p.id}'),
        state: state,
        project: p,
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
                onOpen: () => onTap(p),
                menu: menuFor(p),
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
                      maxCrossAxisExtent: 300,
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
                    row: (context, i) => item(items[i]),
                  ),
          );

    Widget title(Key key, String text, int count) => SliverPadding(
      padding: EdgeInsets.fromLTRB(pad, 0, pad, UiSpace.sm),
      sliver: SliverToBoxAdapter(child: GroupTitle(text, count, key: key)),
    );

    return SliverMainAxisGroup(
      slivers: [
        if (showAuto)
          title(const ValueKey('group-auto'), 'Auto-download', auto.length),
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
        else if (auto.isNotEmpty)
          view(auto),
        if (other.isNotEmpty) ...[
          if (showAuto)
            const SliverToBoxAdapter(child: SizedBox(height: UiSpace.xl)),
          title(const ValueKey('group-other'), 'Other projects', other.length),
          view(other),
        ],
      ],
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice(this.text, {required this.action, required this.onPressed});

  final String text;
  final String action;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: UiSpace.lg,
        vertical: UiSpace.sm,
      ),
      decoration: BoxDecoration(
        color: t.warning.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(UiRadius.control),
      ),
      child: Row(
        spacing: UiSpace.sm,
        children: [
          Expanded(
            child: Text(text, style: TextStyle(color: t.foreground)),
          ),
          OutlinedButton(onPressed: onPressed, child: Text(action)),
        ],
      ),
    );
  }
}
