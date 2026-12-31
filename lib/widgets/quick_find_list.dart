import 'dart:async';

import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/device.dart';
import '../services/hosts.dart' show HostError, HostErrorKind;
import '../services/links.dart';
import '../services/quick_finds.dart';
import '../theme/ui_tokens.dart';
import 'menu_button.dart';
import 'platforms.dart';
import 'project_menu.dart';
import 'status.dart' show StarCount;

/// A project's logo, or its first letter when it has none.
class FindLogo extends StatelessWidget {
  FindLogo(QuickFind f, {super.key, this.size = _size})
    : asset = f.found ? null : f.logo,
      picture = f.picture,
      letter = f.name.characters.first.toUpperCase();

  const FindLogo.of(this.asset, this.letter, {super.key, this.size = _size})
    : picture = null;

  static const _size = 44.0;

  /// Null for one that has none: another project's may be under its name.
  final String? asset;

  /// An address to load in place of [asset].
  final String? picture;
  final String letter;
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final initial = Padding(
      padding: EdgeInsets.all(size * 0.23),
      child: FittedBox(
        child: Text(
          letter,
          style: t.pageTitle.copyWith(color: t.mutedForeground),
        ),
      ),
    );
    final round = BorderRadius.circular(size * 0.23);
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(color: t.muted, borderRadius: round),
        // Over the picture, so a white one keeps its edge on a white page.
        foregroundDecoration: BoxDecoration(
          border: Border.all(color: Colors.black.withValues(alpha: 0.13)),
          borderRadius: round,
        ),
        child: asset == null && picture == null
            ? initial
            : Image(
                image: switch (picture) {
                  final url? => NetworkImage(url),
                  null => AssetImage(asset!) as ImageProvider,
                },
                fit: BoxFit.cover,
                filterQuality: FilterQuality.medium,
                // Many logos are drawn for a white page.
                frameBuilder: (_, child, frame, _) => frame == null
                    ? child
                    : ColoredBox(color: Colors.white, child: child),
                errorBuilder: (_, _, _) => initial,
              ),
      ),
    );
  }
}

/// Logos that overlap, each with a rim of the surface they lie on.
class LogoStack extends StatelessWidget {
  LogoStack(Iterable<QuickFind> finds, {super.key, this.on})
    : logos = [for (final f in finds) FindLogo(f, size: _size)];

  /// A few well-known ones, for the ways into Quick finds.
  LogoStack.samples(int count, {super.key, this.on})
    : logos = [
        for (final owner
            in (isAndroid
                    ? const [
                        'immich-app',
                        'signalapp',
                        'azahar-emu',
                        'koreader',
                        'localsend',
                      ]
                    : const [
                        'syncthing',
                        'localsend',
                        'obsproject',
                        'audacity',
                        'pcsx2',
                      ])
                .take(count))
          FindLogo.of(
            'quick-finds/logos/$owner.webp',
            owner[0].toUpperCase(),
            size: _size,
          ),
      ];

  static const _size = 34.0;
  static const _step = 24.0;

  final List<Widget> logos;

  /// The surface under them, when that is not the page.
  final Color? on;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: _size + _step * (logos.length - 1) + 2 * UiSpace.xxs,
    height: _size + 2 * UiSpace.xxs,
    child: Stack(
      children: [
        for (final (i, logo) in logos.indexed)
          Positioned(
            left: i * _step,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: on ?? context.ui.background,
                borderRadius: BorderRadius.circular(_size * 0.23 + 2),
              ),
              child: Padding(
                padding: const EdgeInsets.all(UiSpace.xxs),
                child: logo,
              ),
            ),
          ),
      ],
    ),
  );
}

/// One app to pick by pressing anywhere on it. One the library has says so and
/// can't be picked. One with nothing for the chosen device is faded, but only
/// its newest files were looked at, so it can be.
class FindTile extends StatefulWidget {
  FindTile(this.finds, this.group, this.find, {this.card = false})
    : super(key: ValueKey('find-${group.id}-${find.link}'));

  final QuickFinds finds;
  final QuickGroup group;
  final QuickFind find;

  /// It shares its line with others: the button to its page then waits until a
  /// mouse or the keyboard gets here. A row always has it.
  final bool card;

  @override
  State<FindTile> createState() => _FindTileState();
}

class _FindTileState extends State<FindTile> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final FindTile(:finds, :group, :find) = widget;
    final had = finds.inLibrary(find);
    final off = had || !find.fits(finds.os);
    final on = finds.picked(group, find);
    // A finger can't point at anything.
    final waits = widget.card && !isAndroid;
    final color = on
        ? Color.alphaBlend(t.accent.withValues(alpha: chipTint), t.background)
        : _hovered
        ? t.muted
        : t.background;
    final source = IconButton(
      tooltip: 'Open ${find.name} on ${find.source}',
      style: IconButton.styleFrom(
        backgroundColor: color,
        foregroundColor: t.mutedForeground,
      ),
      // The arrow says that it leaves the app.
      icon: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: UiSpace.xs,
        children: [
          FaIcon(hostIcons[find.ref.host], size: UiSize.icon),
          const Icon(Icons.open_in_new, size: UiSize.iconSmall),
        ],
      ),
      onPressed: () => unawaited(openWebLink(find.url)),
    );
    final name = Text(
      find.name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: t.cardTitle.copyWith(color: off ? t.mutedForeground : null),
    );
    final facts = [
      if (find.platforms.isNotEmpty)
        Semantics(
          label: 'For ${find.platforms.map((os) => osLabels[os]).join(', ')}',
          child: OsIcons(find.platforms, color: t.mutedForeground),
        ),
      if (find.stars case final stars?) StarCount(stars, style: t.caption),
    ];
    // Large icons would push the name out of a shared line.
    final large = MediaQuery.textScalerOf(context).scale(1) > 1.3;
    // One button to a screen reader, apart from the one to its page.
    final pick = MergeSemantics(
      child: Semantics(
        button: !had,
        selected: on,
        child: InkWell(
          borderRadius: BorderRadius.circular(UiRadius.phoneCard),
          hoverColor: Colors.transparent,
          onTap: had ? null : () => finds.pick(group, [find], on: !on),
          child: Padding(
            padding: const EdgeInsets.all(UiSpace.sm),
            child: Row(
              spacing: UiSpace.md,
              children: [
                _MarkedLogo(find, on: on, had: had, faded: off, rim: color),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (large)
                        Wrap(spacing: UiSpace.sm, children: [name, ...facts])
                      else
                        Row(
                          spacing: UiSpace.sm,
                          children: [
                            Flexible(child: name),
                            ...facts,
                          ],
                        ),
                      _About(
                        find.description,
                        had
                            ? 'In your library'
                            : find.about.isNotEmpty
                            ? find.about
                            : find.found
                            ? 'No description'
                            : find.ref.owner,
                      ),
                      if (find.found) _FoundFacts(find, os: finds.os),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final shows = _hovered || _focused;
    final tile = KeyedSubtree(key: const ValueKey('tile'), child: pick);
    return _FindMenu(
      find,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onFocusChange: (v) => setState(() => _focused = v),
          child: Material(
            color: color,
            borderRadius: BorderRadius.circular(UiRadius.phoneCard),
            child: waits
                ? Stack(
                    alignment: AlignmentDirectional.centerEnd,
                    // While it is hidden the button lies under the tile, so a
                    // finger there picks the app.
                    children: [
                      if (shows) tile,
                      Padding(
                        key: const ValueKey('source'),
                        padding: const EdgeInsets.only(right: UiSpace.xs),
                        child: Opacity(
                          opacity: shows ? 1 : 0,
                          alwaysIncludeSemantics: true,
                          child: source,
                        ),
                      ),
                      if (!shows) tile,
                    ],
                  )
                : Row(
                    children: [
                      Expanded(child: pick),
                      source,
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

/// One line about an app. Pointing at it shows all that the project says.
class _About extends StatelessWidget {
  const _About(this.all, this.text);

  final String all;
  final String text;

  @override
  Widget build(BuildContext context) {
    final line = Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: context.ui.caption,
    );
    if (all.isEmpty) return line;
    return Tooltip(
      message: all,
      constraints: const BoxConstraints(maxWidth: 420),
      // A long press opens the menu.
      triggerMode: TooltipTriggerMode.manual,
      excludeFromSemantics: true,
      child: line,
    );
  }
}

/// Whose app a search found, or that it has nothing for [os].
class _FoundFacts extends StatelessWidget {
  const _FoundFacts(this.find, {required this.os});

  final QuickFind find;
  final String? os;

  @override
  Widget build(BuildContext context) => Text(
    find.fits(os)
        ? 'by ${find.ref.owner}${find.archived ? ' · archived' : ''}'
              '${find.checked ? '' : ' · files not checked'}'
        : find.platforms.isEmpty
        ? 'No app found'
        : 'No ${osLabels[os]} app found',
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: context.ui.caption,
  );
}

/// A logo with a tick on its corner once the app is picked, or in the library.
class _MarkedLogo extends StatelessWidget {
  const _MarkedLogo(
    this.find, {
    required this.on,
    required this.had,
    required this.faded,
    required this.rim,
  });

  final QuickFind find;
  final bool on;
  final bool had;
  final bool faded;

  /// The color behind it, which sets the tick off from the logo.
  final Color rim;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Opacity(opacity: faded ? 0.55 : 1, child: FindLogo(find)),
        if (on || had)
          Positioned(
            right: -UiSpace.xs,
            bottom: -UiSpace.xs,
            child: Container(
              width: 21,
              height: 21,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: on ? t.accent : t.success,
                border: Border.all(color: rim, width: UiSize.thickLine),
              ),
              child: Icon(
                Icons.check,
                size: 13,
                color: on ? t.onAccent : t.background,
              ),
            ),
          ),
      ],
    );
  }
}

/// The menu for one app, opened by right-click, long press or the menu key.
class _FindMenu extends StatelessWidget {
  const _FindMenu(this.find, {required this.child});

  final QuickFind find;
  final Widget child;

  @override
  Widget build(BuildContext context) => MenuAnchor(
    consumeOutsideTap: true,
    menuChildren: [
      const MenuFocus(),
      MenuItemButton(
        leadingIcon: const Icon(Icons.open_in_new, size: UiSize.icon),
        onPressed: () => unawaited(openWebLink(find.url)),
        child: Text('Open on ${find.source}'),
      ),
    ],
    builder: (context, menu, child) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      // While it is open, a click on the tile only closes it.
      onTap: menu.isOpen ? menu.close : null,
      onSecondaryTapUp: (d) => menu.open(position: d.localPosition),
      onLongPressStart: (d) => menu.open(position: d.localPosition),
      child: IgnorePointer(
        ignoring: menu.isOpen,
        child: CallbackShortcuts(
          bindings: {for (final key in menuKeys) key: menu.open},
          child: child!,
        ),
      ),
    ),
    child: child,
  );
}

/// Apps with the group each is from: side by side, or a row each with no
/// [columns].
List<Widget> findTiles(
  QuickFinds finds,
  List<(QuickGroup, QuickFind)> shown, {
  int? columns,
}) => [
  if (columns == null)
    for (final (g, f) in shown) FindTile(finds, g, f)
  else
    for (var i = 0; i < shown.length; i += columns)
      Padding(
        padding: EdgeInsets.only(top: i == 0 ? 0 : UiSpace.xs),
        child: Row(
          spacing: UiSpace.md,
          children: [
            for (var c = i; c < i + columns; c++)
              Expanded(
                child: c < shown.length
                    ? FindTile(finds, shown[c].$1, shown[c].$2, card: true)
                    : const SizedBox.shrink(),
              ),
          ],
        ),
      ),
];

/// Picks every app of a group that the library lacks, or none of them.
class SelectAllButton extends StatelessWidget {
  const SelectAllButton(this.finds, this.group, {super.key});

  final QuickFinds finds;
  final QuickGroup group;

  @override
  Widget build(BuildContext context) {
    final free = [
      for (final f in finds.shown(group))
        if (!finds.inLibrary(f)) f,
    ];
    if (free.isEmpty) return const SizedBox.shrink();
    final all = free.every((f) => finds.picked(group, f));
    return TextButton(
      style: context.ui.linkButton,
      onPressed: () => finds.pick(group, free, on: !all),
      child: Text(all ? 'Clear all' : 'Select all ${free.length}'),
    );
  }
}

/// Quick finds inside setup: a line for each group, which opens its apps in
/// the same place.
class FindsInSetup extends StatelessWidget {
  const FindsInSetup(this.finds, {super.key});

  final QuickFinds finds;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final open = finds.open;
    if (open != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            spacing: UiSpace.xs,
            children: [
              IconButton(
                tooltip: 'Back to all groups',
                icon: const Icon(Icons.arrow_back),
                onPressed: () => finds.show(null),
              ),
              Expanded(child: Text(open.name, style: t.pageTitle)),
              SelectAllButton(finds, open),
            ],
          ),
          ...findTiles(finds, [for (final f in finds.shown(open)) (open, f)]),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Quick finds', style: t.label),
        Text('Picked by hand, not checked for safety', style: t.caption),
        const SizedBox(height: UiSpace.xs),
        for (final g in finds.groups ?? const <QuickGroup>[])
          if (finds.shown(g) case final shown when shown.isNotEmpty)
            _SetupGroup(finds, g, shown),
      ],
    );
  }
}

class _SetupGroup extends StatelessWidget {
  const _SetupGroup(this.finds, this.group, this.shown);

  final QuickFinds finds;
  final QuickGroup group;
  final List<QuickFind> shown;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final picked = shown.where((f) => finds.picked(group, f)).length;
    return Semantics(
      button: true,
      child: InkWell(
        key: ValueKey('group-${group.id}'),
        borderRadius: BorderRadius.circular(UiRadius.control),
        onTap: () => finds.show(group),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: UiSpace.sm),
          child: Row(
            spacing: UiSpace.md,
            children: [
              LogoStack(shown.take(3)),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      group.name,
                      style: t.label.copyWith(fontWeight: FontWeight.w600),
                    ),
                    Text(group.about, style: t.caption),
                  ],
                ),
              ),
              if (picked > 0)
                Text(
                  '$picked picked',
                  style: t.sectionLabel.copyWith(color: t.accent),
                ),
              const Icon(Icons.chevron_right, size: UiSize.icon),
            ],
          ),
        ),
      ),
    );
  }
}

/// An add from its start to its result: a headline, then each app and how it
/// came out, the ones with a problem first.
class FindsResult extends StatefulWidget {
  const FindsResult(
    this.state, {
    super.key,
    required this.onOpen,
    this.selectedId,
  });

  final AppState state;
  final ValueChanged<Project> onOpen;
  final String? selectedId;

  @override
  State<FindsResult> createState() => _FindsResultState();
}

class _FindsResultState extends State<FindsResult> {
  static final _notFound = const HostError(HostErrorKind.notFound, '').plain;
  bool _all = false;

  (String, String) get _headline {
    final f = widget.state.quickFinds;
    if (f.busy) {
      final (due, total) = f.progress;
      return (
        'Adding ${due < 1 ? 1 : due} of $total',
        'Added apps stay in your library if you stop',
      );
    }
    final n = f.landed;
    final failed = f.report?.failed.length ?? 0;
    // Those removed since are not counted.
    final total = n + failed;
    final ready = f.downloadable.length;
    return (
      n == 0
          ? (failed == 0 ? 'Removed from your library' : 'Nothing was added')
          : n < total
          ? '$n of $total ${n == 1 ? 'is' : 'are'} in your library'
          : n == 1
          ? '1 app is in your library'
          : '$n apps are in your library',
      [
        if (n > 0) ...[
          'Nothing is installed yet.',
          if (ready < n)
            ready == 0
                ? 'None is ready to download.'
                : '$ready ${ready == 1 ? 'is' : 'are'} ready to download.'
          else if (context.layout != UiLayout.phone && f.allInFolders)
            '${n == 1 ? 'It is' : 'They are'} in ${f.into}.',
        ],
        ?f.kept,
      ].join(' '),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final finds = widget.state.quickFinds;
    final (title, note) = _headline;
    final (due, total) = finds.progress;
    bool fine(QuickFind f) => finds.outcomeOf(f) == FindOutcome.added;
    final odd = finds.busy
        ? const <QuickFind>[]
        : [
            for (final o in [FindOutcome.failed, FindOutcome.later])
              ...finds.batch.where((f) => finds.outcomeOf(f) == o),
          ];
    final rest = finds.busy ? finds.batch : finds.batch.where(fine).toList();
    final folded = odd.isNotEmpty && rest.isNotEmpty && !_all;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(0, UiSpace.lg, 0, UiSpace.xl),
          child: Column(
            spacing: UiSpace.xs,
            children: [
              Semantics(
                // Read out when it starts and ends, not at every app between.
                liveRegion: !finds.busy || due <= 1,
                child: Text(
                  title,
                  textAlign: TextAlign.center,
                  style: t.headline,
                ),
              ),
              if (note.isNotEmpty)
                Text(
                  note,
                  textAlign: TextAlign.center,
                  style: t.body.copyWith(color: t.mutedForeground),
                ),
              if (finds.busy)
                Padding(
                  padding: const EdgeInsets.only(top: UiSpace.sm),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: LinearProgressIndicator(
                      value: total == 0 ? null : due / total,
                      minHeight: 6,
                      borderRadius: BorderRadius.circular(3),
                      semanticsLabel: 'Adding apps',
                    ),
                  ),
                ),
            ],
          ),
        ),
        for (final f in odd) _row(context, f),
        if (folded)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              style: t.linkButton,
              onPressed: () => setState(() => _all = true),
              child: Text('Show the ${rest.length} that worked'),
            ),
          )
        else
          for (final f in rest) _row(context, f),
      ],
    );
  }

  Widget _row(BuildContext context, QuickFind f) {
    final t = context.ui;
    final finds = widget.state.quickFinds;
    final outcome = finds.outcomeOf(f);
    final missing = finds.whyFailed(f) == _notFound;
    final (word, color) = switch (outcome) {
      FindOutcome.added => ('Added', t.success),
      FindOutcome.later => ('Checked later', t.warning),
      FindOutcome.failed => (missing ? 'Not found' : 'Not added', t.error),
      null when finds.checking(f) => ('Checking', t.mutedForeground),
      null => ('Waiting', t.mutedForeground),
    };
    final note = missing
        ? 'It may be private, renamed or removed'
        : finds.noteOf(f) ?? f.about;
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 60),
      child: Padding(
        padding: const EdgeInsets.all(UiSpace.sm),
        child: Row(
          spacing: UiSpace.md,
          children: [
            FindLogo(f),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(f.name, style: t.cardTitle),
                  if (note.isNotEmpty)
                    Text(
                      note,
                      style: t.body.copyWith(color: t.mutedForeground),
                    ),
                ],
              ),
            ),
            Text(
              word,
              style: t.sectionLabel.copyWith(
                color: color,
                fontWeight: outcome == null ? FontWeight.w400 : null,
              ),
            ),
          ],
        ),
      ),
    );
    final project = widget.state.byId(f.ref.id);
    if (project == null) return row;
    // As in the library: a press shows its details, a right click its menu.
    final open = project.id == widget.selectedId;
    return MergeSemantics(
      child: Semantics(
        button: true,
        selected: open,
        child: Material(
          color: open
              ? Color.alphaBlend(t.selection, t.background)
              : t.background,
          borderRadius: BorderRadius.circular(UiRadius.phoneCard),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('added-${project.id}'),
            hoverColor: t.hover,
            onTap: () => widget.onOpen(project),
            child: ProjectMenu(
              state: widget.state,
              project: project,
              child: row,
            ),
          ),
        ),
      ),
    );
  }
}
