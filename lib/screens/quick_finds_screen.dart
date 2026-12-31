import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/device.dart';
import '../services/format.dart';
import '../services/hosts.dart' show HostError, HostErrorKind;
import '../services/quick_finds.dart';
import '../services/repo_ref.dart';
import '../theme/ui_tokens.dart';
import '../widgets/accounts.dart' show showConnectDialog;
import '../widgets/menu_button.dart';
import '../widgets/platforms.dart';
import '../widgets/quick_find_list.dart';
import '../widgets/search_field.dart';
import '../widgets/segments.dart';
import '../widgets/status.dart';
import 'add_dialog.dart';

/// Popular apps to pick and add to the library, one group at a time behind a
/// tab each. The groups come from the project's own repository each time this
/// opens. A search looks through all of them, and through GitHub when asked.
class QuickFindsScreen extends StatefulWidget {
  const QuickFindsScreen({
    super.key,
    required this.state,
    required this.searchFocus,
    required this.onOpen,
    required this.onLibrary,
    this.selectedId,
    this.onBack,
  });

  final AppState state;
  final FocusNode searchFocus;

  /// Shows an added app's details.
  final ValueChanged<Project> onOpen;

  /// The project whose details are open beside the page.
  final String? selectedId;

  /// Shows the Library, where the downloads are.
  final VoidCallback onLibrary;

  /// Null where the navigation has this page, so nothing leads back.
  final VoidCallback? onBack;

  @override
  State<QuickFindsScreen> createState() => _QuickFindsScreenState();
}

class _QuickFindsScreenState extends State<QuickFindsScreen> {
  /// The id of the group that shows, or null for the first.
  String? _tab;

  final _search = TextEditingController();

  /// Keeps the field's focus when the header moves into the scroll view.
  final _searchKey = GlobalKey();

  /// The same for the tabs, which would also save how far they are scrolled
  /// sideways over the group's own place.
  final _tabsKey = GlobalKey();
  final _tabsBucket = PageStorageBucket();

  /// Where the results of a search start.
  final _foundKey = GlobalKey();

  /// Where the page was put for them.
  double _revealedAt = 0;

  /// No host has given results yet.
  bool _awaiting = false;

  /// The hosts whose found apps with nothing for the chosen device show too.
  final _all = <Host>{};

  QuickFinds get _finds => widget.state.quickFinds;

  @override
  void initState() {
    super.initState();
    _finds.addListener(_firstAnswer);
    // Its first news would come while this is being built.
    WidgetsBinding.instance.addPostFrameCallback((_) => _finds.load());
  }

  @override
  void dispose() {
    _search.dispose();
    _finds.removeListener(_firstAnswer);
    _finds.leave();
    super.dispose();
  }

  Future<void> _searchHosts() async {
    final words = _search.text.trim();
    if (words.isEmpty || _finds.busy || _finds.report != null) return;
    // The keyboard would cover the answer.
    if (isAndroid) widget.searchFocus.unfocus();
    // Asking the failed hosts again leaves the page where it is.
    final fresh = words != _finds.asked;
    final answer = _finds.search(words);
    if (fresh) {
      _all.clear();
      _revealedAt = 0;
      _awaiting = true;
      _reveal();
    }
    await answer;
    _firstAnswer();
  }

  /// Only the first host with results moves the page.
  void _firstAnswer() {
    if (!_awaiting ||
        _finds.searching() &&
            QuickFinds.searchedHosts.every((h) => _finds.hitsOn(h).isEmpty)) {
      return;
    }
    _awaiting = false;
    _reveal();
  }

  /// Brings the results up when our own matches fill the page.
  void _reveal() => WidgetsBinding.instance.addPostFrameCallback((_) {
    final part = _foundKey.currentContext;
    if (part == null || !part.mounted) return;
    final box = part.findRenderObject()!;
    final page = Scrollable.of(part).position;
    // Scrolled back up while the hosts were thinking: left alone.
    if (!page.isScrollingNotifier.value && page.pixels < _revealedAt - 1) {
      return;
    }
    final top = RenderAbstractViewport.of(box).getOffsetToReveal(box, 0).offset;
    if (top - page.pixels > page.viewportDimension / 2) {
      _revealedAt = top.clamp(0, page.maxScrollExtent);
      unawaited(
        page.animateTo(
          _revealedAt,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        ),
      );
    }
  });

  void _download() {
    final n = _finds.downloadable.length;
    _finds.download();
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('Downloading ${plural(n, 'app')}')));
    widget.onLibrary();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.state, _finds, _search]),
    builder: (context, _) => LayoutBuilder(builder: _page),
  );

  Widget _page(BuildContext context, BoxConstraints box) {
    final phone = context.layout == UiLayout.phone;
    final pad = phone ? UiSpace.lg : UiSpace.xl;
    final results = _finds.busy || _finds.report != null;
    final searching = _search.text.trim().isNotEmpty;
    // An app's fill reaches past its logo, which lines up with the title.
    final inset = results ? 0.0 : UiSpace.sm;
    final groups = [
      for (final g in _finds.groups ?? const <QuickGroup>[])
        if (_finds.shown(g).isNotEmpty) g,
    ];
    final open = results || searching
        ? null
        : groups.where((g) => g.id == _tab).firstOrNull ?? groups.firstOrNull;
    final scale = MediaQuery.textScalerOf(context).scale(1);
    // With little height, as over a keyboard, only the bar stays in place.
    final short = box.maxHeight < UiBreak.shortPage * scale;
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(pad, UiSpace.lg, pad, UiSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: UiSpace.md,
            children: [
              _header(
                context,
                stacked: phone || box.maxWidth < UiBreak.cards * scale,
                // Large text on a phone leaves the title no room beside the menu.
                tight: box.maxWidth < 300 * scale,
                results: results,
              ),
              if (short && !results && _finds.overLimit) _limitNote(),
            ],
          ),
        ),
        if (open != null) ...[
          _tabs(groups, open, pad),
          const SizedBox(height: UiSpace.md),
        ],
      ],
    );
    final bar = results
        ? _resultBar(phone: phone)
        : _finds.count > 0
        ? _pickBar(context, phone: phone, note: !short)
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!short) header,
        Expanded(
          child: CustomScrollView(
            // A group comes back where it was left. The rest, other words
            // for a search too, starts at its top.
            key: open != null
                ? PageStorageKey('finds-${open.id}')
                : ValueKey((results, _search.text.trim())),
            slivers: [
              if (short) SliverToBoxAdapter(child: header),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  pad - inset,
                  0,
                  pad - inset,
                  UiSpace.lg,
                ),
                sliver: results
                    ? SliverToBoxAdapter(
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 640),
                            child: FindsResult(
                              widget.state,
                              selectedId: widget.selectedId,
                              onOpen: widget.onOpen,
                            ),
                          ),
                        ),
                      )
                    : _groups(
                        open,
                        // Two side by side would leave no room for the names.
                        rows: phone || box.maxWidth < 600 * scale,
                        wide: box.maxWidth >= 900 * scale,
                      ),
              ),
            ],
          ),
        ),
        if (bar != null)
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: context.ui.border)),
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: pad,
                vertical: UiSpace.md,
              ),
              child: bar,
            ),
          ),
      ],
    );
  }

  Widget _tabs(List<QuickGroup> groups, QuickGroup open, double pad) =>
      PageStorage(
        key: _tabsKey,
        bucket: _tabsBucket,
        child: DefaultTabController(
          // Another device has other groups.
          key: ValueKey(groups.map((g) => g.id).join(' ')),
          length: groups.length,
          initialIndex: groups.indexOf(open),
          child: TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            padding: EdgeInsets.symmetric(horizontal: pad - UiSpace.md),
            labelPadding: const EdgeInsets.symmetric(horizontal: UiSpace.md),
            indicatorColor: context.ui.accent,
            onTap: (i) => setState(() => _tab = groups[i].id),
            tabs: [for (final g in groups) Tab(text: g.name)],
          ),
        ),
      );

  Widget _header(
    BuildContext context, {
    required bool stacked,
    required bool tight,
    required bool results,
  }) {
    final t = context.ui;
    final search = SearchField(
      key: _searchKey,
      search: _search,
      focus: widget.searchFocus,
      hint: 'Search apps',
      maxWidth: double.infinity,
      pill: true,
      onEnter: _searchHosts,
    );
    // Where the sidebar names the page, a title would only repeat it.
    final titled = widget.onBack != null;
    final under = titled && stacked;
    // Shrinks a little on a narrow phone, where it would take two lines.
    final title = FittedBox(
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.centerStart,
      child: Text('Quick finds', style: t.headline),
    );
    // Together at the start, where the eye is.
    final inRow = [
      if (!under)
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: search,
          ),
        ),
      if (!tight) _OsMenu(_finds),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: UiSpace.md,
      children: [
        if (titled || !results)
          ConstrainedBox(
            constraints: BoxConstraints(minHeight: controlHeight(context)),
            child: Row(
              spacing: UiSpace.md,
              children: [
                if (titled) ...[
                  IconButton(
                    tooltip: 'Back',
                    icon: const Icon(Icons.arrow_back),
                    onPressed: widget.onBack,
                  ),
                  if (under || results) Expanded(child: title) else title,
                ],
                // A result has nothing to search.
                if (!results) ...inRow,
              ],
            ),
          ),
        if (!results) ...[
          if (tight)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: _OsMenu(_finds),
            ),
          if (under) search,
          if (_finds.builtIn)
            Text('The newest list could not be loaded.', style: t.caption),
        ],
      ],
    );
  }

  Widget _groups(QuickGroup? open, {required bool rows, required bool wide}) {
    final groups = _finds.groups;
    if (groups == null) {
      return const SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.all(UiSpace.xxl),
          child: Center(
            child: CircularProgressIndicator(semanticsLabel: 'Loading'),
          ),
        ),
      );
    }
    if (groups.isEmpty) {
      return SliverToBoxAdapter(
        child: LoadFailed(
          'The lists could not be loaded.',
          onRetry: _finds.load,
        ),
      );
    }
    final columns = rows
        ? null
        : wide
        ? 3
        : 2;
    if (open != null) {
      return SliverList.list(
        children: [
          ...findTiles(_finds, [
            for (final f in _finds.shown(open)) (open, f),
          ], columns: columns),
          Padding(
            padding: const EdgeInsets.fromLTRB(UiSpace.sm, UiSpace.md, 0, 0),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: SelectAllButton(_finds, open),
            ),
          ),
        ],
      );
    }
    // One in two groups shows once, under the group it is picked in.
    final ours = <RepoRef, (QuickGroup, QuickFind)>{};
    for (final g in groups) {
      for (final f in _finds.shown(g, _search.text.trim())) {
        if (!ours.containsKey(f.ref) || _finds.picked(g, f)) {
          ours[f.ref] = (g, f);
        }
      }
    }
    return SliverMainAxisGroup(
      slivers: [
        SliverList.list(
          children: [
            _heading('Our picks'),
            if (ours.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: UiSpace.sm),
                child: Text(
                  'None of our picks match.',
                  style: context.ui.caption,
                ),
              ),
            ...findTiles(_finds, [...ours.values], columns: columns),
          ],
        ),
        ..._found(ours.keys.toSet(), columns),
      ],
    );
  }

  Widget _heading(String text, {FaIconData? icon, bool busy = false}) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(
          UiSpace.sm,
          0,
          UiSpace.sm,
          UiSpace.xs,
        ),
        child: Row(
          spacing: UiSpace.sm,
          children: [
            if (icon != null) FaIcon(icon, size: UiSize.icon),
            Flexible(child: Text(text, style: context.ui.pageTitle)),
            if (busy)
              const SizedBox.square(
                dimension: UiSize.icon,
                child: CircularProgressIndicator(strokeWidth: UiSize.thickLine),
              ),
          ],
        ),
      );

  /// What the hosts have for the search, without [ours], or the way to ask
  /// them.
  List<Widget> _found(Set<RepoRef> ours, int? columns) {
    final finds = _finds;
    final query = _search.text.trim();
    if (finds.asked != query) {
      return [SliverToBoxAdapter(child: _ask(query))];
    }
    const hosts = QuickFinds.searchedHosts;
    return [
      SliverToBoxAdapter(
        child: Padding(
          key: _foundKey,
          padding: const EdgeInsets.fromLTRB(
            UiSpace.sm,
            UiSpace.lg,
            UiSpace.sm,
            0,
          ),
          child: Text(
            'Anyone can publish on the sites below. Check the owner before you '
            'add one.',
            style: context.ui.caption,
          ),
        ),
      ),
      for (final host in hosts) ..._foundOn(host, query, ours, columns),
      if (!finds.searching() &&
          hosts.every((h) => finds.hitsOn(h).isEmpty) &&
          finds.errorOn(Host.github) == null)
        SliverToBoxAdapter(
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              onPressed: () => showAddDialog(context, widget.state),
              child: const Text('Add by link'),
            ),
          ),
        ),
    ];
  }

  List<Widget> _foundOn(
    Host host,
    String query,
    Set<RepoRef> ours,
    int? columns,
  ) {
    final t = context.ui;
    final finds = _finds;
    final name = hostName(host);
    final gitHub = host == Host.github;
    final searching = finds.searching(host);
    final error = finds.errorOn(host);
    final all = _all.contains(host);
    final hits = finds.hitsOn(host).where((f) => !ours.contains(f.ref));
    final fit = hits.where((f) => f.fits(finds.os)).toList();
    final rest = hits.where((f) => !f.fits(finds.os)).toList();
    final os = osLabels[finds.os];
    final more = fit.isEmpty ? '' : ' more';
    final none = os == null ? 'nothing to install' : 'no $os app';
    final shown = error == null && hits.isNotEmpty;
    final said = searching
        ? 'Searching...'
        : gitHub && error != null
        ? 'GitHub gave no results.'
        : error?.kind == HostErrorKind.rateLimited
        ? '$name is too busy for searches right now.'
        : error != null
        ? '$name could not be searched. ${error.plain}'
        : finds.hitsOn(host).isEmpty
        ? '$name found nothing for "$query".'
        : hits.isEmpty
        ? '$name found only what is in our picks.'
        : plural(hits.length, 'result');
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(top: UiSpace.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _heading('From $name', icon: hostIcons[host], busy: searching),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  UiSpace.sm,
                  0,
                  UiSpace.sm,
                  UiSpace.xs,
                ),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    said,
                    semanticsLabel: searching || shown ? '$name: $said' : null,
                    style: t.caption,
                  ),
                ),
              ),
              if (error != null)
                if (gitHub)
                  _searchFailed(error)
                else
                  Padding(
                    padding: const EdgeInsets.only(left: UiSpace.sm),
                    child: TextButton(
                      style: t.linkButton,
                      onPressed: _searchHosts,
                      child: Text('Try $name again'),
                    ),
                  ),
              if (gitHub && finds.filesUnread)
                Padding(
                  padding: const EdgeInsets.all(UiSpace.sm),
                  child: MutedNote(
                    action: TextButton(
                      onPressed: _connect,
                      child: const Text('Connect'),
                    ),
                    child: const Text(
                      "GitHub's hourly limit without a sign-in is used up, so "
                      'the files of these were not checked.',
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      SliverList.list(
        children: [
          ...findTiles(finds, [
            for (final f in [...fit, if (all) ...rest]) (finds.groupOf(f), f),
          ], columns: columns),
          if (rest.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(UiSpace.sm, UiSpace.sm, 0, 0),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  style: t.linkButton,
                  onPressed: () =>
                      setState(() => all ? _all.remove(host) : _all.add(host)),
                  child: Text(
                    all
                        ? 'Hide the ${rest.length} with $none'
                        : '${rest.length}$more ${rest.length == 1 ? 'has' : 'have'} '
                              '$none. Show',
                  ),
                ),
              ),
            ),
        ],
      ),
    ];
  }

  Widget _ask(String query) {
    final t = context.ui;
    return Padding(
      padding: const EdgeInsets.fromLTRB(UiSpace.sm, UiSpace.lg, UiSpace.sm, 0),
      child: Material(
        color: t.muted,
        borderRadius: BorderRadius.circular(UiRadius.phoneCard),
        child: Semantics(
          button: true,
          child: InkWell(
            key: const ValueKey('ask-hosts'),
            borderRadius: BorderRadius.circular(UiRadius.phoneCard),
            onTap: _searchHosts,
            child: Padding(
              padding: const EdgeInsets.all(UiSpace.lg),
              child: Row(
                spacing: UiSpace.md,
                children: [
                  const Icon(Icons.search, size: UiSize.icon),
                  Expanded(
                    child: Text(
                      'Search GitHub, GitLab and Codeberg for "$query"',
                      style: t.cardTitle,
                    ),
                  ),
                  if (!isAndroid)
                    ExcludeSemantics(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          border: Border.all(color: t.outline),
                          borderRadius: BorderRadius.circular(UiRadius.control),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: UiSpace.sm,
                            vertical: UiSpace.xxs,
                          ),
                          child: Text('Enter', style: t.caption),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _searchFailed(HostError error) {
    final t = context.ui;
    final limited = error.kind == HostErrorKind.rateLimited;
    final wait = error.resetAt?.difference(DateTime.now());
    return Container(
      margin: const EdgeInsets.all(UiSpace.sm),
      padding: const EdgeInsets.all(UiSpace.lg),
      decoration: BoxDecoration(
        color: t.muted,
        borderRadius: BorderRadius.circular(UiRadius.phoneCard),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: UiSpace.sm,
        children: [
          Text(
            limited ? 'GitHub needs a short break' : 'The search did not work',
            style: t.cardTitle,
          ),
          Text(
            limited
                ? [
                    if (_finds.signedOut)
                      'Without a sign-in it allows about 10 searches a minute.',
                    wait == null || wait.isNegative
                        ? 'Try again in a minute.'
                        : 'Try again in ${formatWait(wait)}.',
                    if (_finds.signedOut) 'Connecting GitHub raises the limit.',
                  ].join(' ')
                : error.plain,
          ),
          Wrap(
            spacing: UiSpace.sm,
            runSpacing: UiSpace.sm,
            children: [
              OutlinedButton(
                onPressed: _searchHosts,
                child: const Text('Try again'),
              ),
              if (limited && _finds.signedOut)
                OutlinedButton(
                  onPressed: _connect,
                  child: const Text('Connect GitHub'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _connect() async {
    await showConnectDialog(context, widget.state, Host.github);
    // What the limit held back may be free now.
    if (mounted && !_finds.signedOut && _search.text.trim() == _finds.asked) {
      await _searchHosts();
    }
  }

  Widget _limitNote() => MutedNote(
    action: TextButton(onPressed: _connect, child: const Text('Connect')),
    child: const Text(
      'GitHub allows about ${QuickFinds.signedOutAnHour} new apps an hour '
      'without a sign-in. The rest are added now and checked later.',
    ),
  );

  /// What is picked and where it goes.
  Widget _pickBar(
    BuildContext context, {
    required bool phone,
    required bool note,
  }) {
    final t = context.ui;
    final finds = _finds;
    final add = FilledButton(
      onPressed: finds.add,
      child: Text('Add ${plural(finds.count, 'app')}'),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: UiSpace.md,
      children: [
        if (note && finds.overLimit) _limitNote(),
        Row(
          spacing: UiSpace.sm,
          children: [
            LogoStack(finds.picks.take(phone ? 3 : 6)),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      '${plural(finds.count, 'app')} picked',
                      style: t.cardTitle,
                    ),
                  ),
                  Text(
                    'Into ${finds.pickedGroups.join(', ')}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.caption,
                  ),
                  Text('Not checked for safety', style: t.caption),
                ],
              ),
            ),
            OutlinedButton(onPressed: finds.clear, child: const Text('Clear')),
            if (!phone) add,
          ],
        ),
        if (phone) add,
      ],
    );
  }

  /// The next step of an add: ending it, or fetching what it brought.
  Widget _resultBar({required bool phone}) {
    final finds = _finds;
    final ready = finds.busy ? 0 : finds.downloadable.length;
    final buttons = [
      if (finds.busy)
        OutlinedButton(
          onPressed: finds.stopping ? null : finds.stop,
          child: Text(finds.stopping ? 'Stopping...' : 'Stop'),
        )
      else
        OutlinedButton(onPressed: finds.dismiss, child: const Text('Done')),
      if (ready > 0)
        FilledButton(
          onPressed: _download,
          child: Text('Download ${plural(ready, 'app')}'),
        ),
    ];
    return phone
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: UiSpace.sm,
            children: buttons,
          )
        : Row(
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: UiSpace.sm,
            children: buttons,
          );
  }
}

/// Chooses the device to list apps for.
class _OsMenu extends StatelessWidget {
  const _OsMenu(this.finds);

  final QuickFinds finds;

  @override
  Widget build(BuildContext context) {
    String label(String? os) => os == null ? 'All devices' : osLabels[os] ?? os;
    return MenuAnchor(
      menuChildren: [
        const MenuFocus(),
        for (final os in [...quickFindPlatforms, null])
          MenuItemButton(
            leadingIcon: Icon(
              os == finds.os
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              size: UiSize.icon,
            ),
            onPressed: () => finds.showOs(os),
            child: Semantics(selected: os == finds.os, child: Text(label(os))),
          ),
      ],
      builder: (context, menu, _) => SizedBox(
        height: controlHeight(context),
        child: OutlinedButton(
          key: const ValueKey('finds-os'),
          style: OutlinedButton.styleFrom(shape: const StadiumBorder()),
          onPressed: () => menu.isOpen ? menu.close() : menu.open(),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: UiSpace.xs,
            children: [
              Text(finds.os == null ? label(null) : 'For ${label(finds.os)}'),
              const Icon(Icons.expand_more, size: UiSize.icon),
            ],
          ),
        ),
      ),
    );
  }
}
