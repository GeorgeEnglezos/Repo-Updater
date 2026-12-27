import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../models/project.dart';
import '../services/asset_picker.dart';
import '../services/format.dart';
import '../services/status_box.dart' show noReleasesYet;
import '../theme/ui_tokens.dart';
import 'menu_button.dart';
import 'platforms.dart';
import 'segments.dart' show controlHeight;
import 'status.dart';

const _statusWidth = 180.0;
const _versionWidth = 120.0;

/// On a phone the chip shares its line with the project's name, which keeps
/// the rest.
const _phoneChipShare = 0.65;

/// What the checkbox of select mode takes at the left of a card or row.
const _checkWidth = UiSpace.lg + Checkbox.width;

/// How wide and tall the triangle in a card's corner is.
const _foldSize = 44.0;

/// From the triangle's top and right edge to its icon. Puts the icon's middle
/// 13 from each, which is as far as it then is from the diagonal.
const _foldInset = 5.0;
const _foldIconSize = 16.0;

/// How far from the card's edge the triangle leaves room beside it, on the
/// lines at its top.
const _besideFold = _foldSize - UiSpace.sm;

const _tooltipWidth = 320.0;

/// Below this the columns no longer fit, so rows drop the header and columns.
const _tableMinWidth = 760.0;

String _names(Iterable<String> oses) =>
    oses.map((os) => osLabels[os]).join(', ');

/// Said in place of the icons when the release has files, but none for the
/// platforms in [downloading].
String _notFor(List<String> downloading) => 'Not for ${_names(downloading)}';

/// Which of the latest release's platforms [p] downloads, and which it leaves,
/// for the tooltip and screen readers.
List<String> _platformLines(Project p, List<String> downloading) {
  final all = releaseOses(p.latestRelease);
  final on = all.where(downloading.contains);
  final rest = all.where((os) => !downloading.contains(os));
  return [
    if (on.isNotEmpty)
      'Downloads ${_names(on)} files'
    else if (all.isNotEmpty)
      _notFor(downloading),
    if (rest.isNotEmpty)
      '${on.isEmpty ? 'Available' : 'Also available'}: ${_names(rest)}',
  ];
}

String _version(Project p) =>
    '${p.latestRelease?.tag ?? ''}${p.latestRelease?.isPrerelease ?? false ? ' pre' : ''}';

/// The owner, the host when it is not GitHub, and a sync mark for
/// auto-download. Folder and tags are on the project page.
List<InlineSpan> _ownerSpans(
  Project p,
  UiTokens t, {
  String lead = '',
  bool sync = true,
}) => [
  TextSpan(
    text: '$lead${p.owner}',
    style: TextStyle(color: t.mutedForeground),
  ),
  if (p.host != Host.github)
    TextSpan(text: '  ${hostLabel(p)}', style: t.caption),
  if (sync && p.autoDownload)
    WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: Padding(
        padding: const EdgeInsets.only(left: UiSpace.xs),
        child: const _AutoMark(),
      ),
    ),
];

class _AutoMark extends StatelessWidget {
  const _AutoMark();

  @override
  Widget build(BuildContext context) => Tooltip(
    message: 'Auto-download on',
    child: Icon(
      Icons.sync,
      size: UiSize.iconSmall,
      color: context.ui.mutedForeground,
    ),
  );
}

/// Puts a project's menu around the inside of its card or row.
typedef ProjectMenuWrap = Widget Function(Widget child);

/// Marks a project's card or row, so the arrow keys can tell it from the
/// buttons inside.
class ProjectFocusNode extends FocusNode {
  ProjectFocusNode({super.debugLabel});
}

/// The arrow keys go from project to project. Past the last one that way, or
/// with none there, they go wherever Flutter would send them.
class ProjectArrows extends Action<DirectionalFocusIntent> {
  @override
  void invoke(DirectionalFocusIntent intent) {
    final focus = primaryFocus!;
    // On a button inside a project, that project counts as the start.
    final from =
        (focus.ancestors.whereType<ProjectFocusNode>().firstOrNull ?? focus)
            .rect;
    final right = intent.direction == TraversalDirection.right;
    final down = intent.direction == TraversalDirection.down;
    final sideways = right || intent.direction == TraversalDirection.left;

    // How far on a project starts, negative when it is not that way. Half a
    // pixel forgives rounding.
    double ahead(Rect r) => switch (intent.direction) {
      TraversalDirection.down => r.top - from.bottom,
      TraversalDirection.up => from.top - r.bottom,
      TraversalDirection.right => r.left - from.right,
      TraversalDirection.left => from.left - r.right,
    };
    double aside(Rect r) => sideways
        ? (r.center.dy - from.center.dy).abs()
        : (r.center.dx - from.center.dx).abs();

    ProjectFocusNode? next;
    for (final node
        in focus.nearestScope!.descendants.whereType<ProjectFocusNode>()) {
      if (!node.canRequestFocus || ahead(node.rect) < -0.5) continue;
      if (sideways && aside(node.rect) > 0.5) continue;
      final best = next?.rect;
      final gap = best == null ? 0 : ahead(node.rect) - ahead(best);
      if (best == null ||
          gap < -0.5 ||
          (gap < 0.5 && aside(node.rect) < aside(best))) {
        next = node;
      }
    }
    if (next == null) {
      focus.focusInDirection(intent.direction);
      return;
    }
    FocusTraversalPolicy.defaultTraversalRequestFocusCallback(
      next,
      alignmentPolicy: right || down
          ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
          : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
    );
  }
}

/// What a list row and a grid card share: the hover tooltip,
/// the screen reader label, and the surface that shows selection.
class _ProjectSurface extends StatelessWidget {
  const _ProjectSurface({
    this.moreAlignment = Alignment.topRight,
    this.morePadding = const EdgeInsets.all(UiSpace.xs),
    required this.project,
    required this.status,
    required this.selected,
    required this.selecting,
    required this.onOpen,
    required this.shape,
    required this.child,
    required this.downloading,
    this.folderLabel,
    this.menu,
  });

  final Project project;
  final (String, Color) status;
  final bool selected;

  /// Shows a checkbox, ticked when [selected].
  final bool selecting;
  final VoidCallback onOpen;
  final ShapeBorder shape;
  final Widget child;
  final List<String> downloading;
  final String? folderLabel;

  /// Where the menu button sits over the content.
  final Alignment moreAlignment;
  final EdgeInsets morePadding;
  final ProjectMenuWrap? menu;

  /// [child] with the menu button laid over its corner. The content's words
  /// are already in the surface's label, the button speaks for itself.
  Widget _withMore() => Stack(
    fit: StackFit.passthrough,
    children: [
      ExcludeSemantics(
        child: selecting
            ? Row(
                children: [
                  Padding(
                    padding: const EdgeInsets.only(left: UiSpace.lg),
                    child: _Tick(selected),
                  ),
                  Expanded(child: child),
                ],
              )
            : child,
      ),
      if (menu != null)
        Positioned.fill(
          child: Align(
            alignment: moreAlignment,
            child: Padding(
              padding: morePadding,
              child: MoreButton(project.name),
            ),
          ),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final p = project;
    final tags = p.topics;
    final platforms = _platformLines(p, downloading);
    final fold = _Fold.of(p);
    // Measured from the center, so a card's tooltip would otherwise land on
    // its own download controls. Rows have room: their controls are centered.
    return LayoutBuilder(
      builder: (context, box) => Tooltip(
        verticalOffset: box.hasBoundedHeight
            ? box.maxHeight / 2 + UiSpace.xs
            : null,
        richMessage: TextSpan(
          children: [
            TextSpan(
              text: '${p.owner} / ${p.name}\n',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            // In full, as a narrow card or row cuts them short.
            TextSpan(
              text:
                  '${[if (p.latestRelease != null) _version(p), status.$1].join(' · ')}\n',
              style: TextStyle(color: t.foreground),
            ),
            TextSpan(
              text: p.description ?? 'No description provided',
              style: TextStyle(
                color: p.description == null ? t.mutedForeground : t.foreground,
              ),
            ),
            TextSpan(
              text: tags.isEmpty
                  ? '\nNo topics'
                  : '\n${tags.take(8).map((x) => '#$x').join('  ')}${tags.length > 8 ? '  +${tags.length - 8}' : ''}',
              style: TextStyle(color: t.mutedForeground),
            ),
            if (folderLabel != null)
              TextSpan(
                text: '\nIn $folderLabel',
                style: TextStyle(color: t.mutedForeground),
              ),
            for (final line in platforms)
              TextSpan(
                text: '\n$line',
                style: TextStyle(color: t.mutedForeground),
              ),
            if (p.autoDownload)
              TextSpan(
                text: '\nAuto-download on',
                style: TextStyle(color: t.foreground),
              ),
          ],
        ),
        constraints: const BoxConstraints(maxWidth: _tooltipWidth),
        padding: const EdgeInsets.all(UiSpace.md),
        child: Semantics(
          button: true,
          selected: selected,
          checked: selecting ? selected : null,
          label: [
            '${p.name} by ${p.owner}',
            if (p.latestRelease != null) _version(p),
            '${formatCount(p.stars)} stars',
            status.$1,
            // The fold's letter, in words. Skipped when the status says it.
            if (fold != null && fold.meaning != status.$1) fold.meaning,
            ...platforms,
            if (p.autoDownload) 'auto-download on',
          ].join(', '),
          container: true,
          explicitChildNodes: true,
          onTap: onOpen,
          child: Material(
            key: const ValueKey('card-surface'),
            color: selected ? Color.alphaBlend(t.selection, t.card) : t.card,
            shape: shape,
            clipBehavior: Clip.antiAlias,
            child: _FocusRing(
              name: p.name,
              shape: shape,
              onOpen: onOpen,
              child: menu?.call(_withMore()) ?? _withMore(),
            ),
          ),
        ),
      ),
    );
  }
}

/// Select mode's checkbox. Only drawn: the card or row around it takes the tap
/// and the keyboard.
class _Tick extends StatelessWidget {
  const _Tick(this.on);

  final bool on;

  @override
  Widget build(BuildContext context) => ExcludeFocus(
    child: IgnorePointer(
      child: SizedBox.square(
        dimension: Checkbox.width,
        child: Checkbox(value: on, onChanged: (_) {}),
      ),
    ),
  );
}

/// The surface's ink, with a ring while the keyboard is on it. A click takes
/// the focus too, for the arrows to go on from, but draws no ring.
class _FocusRing extends StatefulWidget {
  const _FocusRing({
    required this.name,
    required this.shape,
    required this.onOpen,
    required this.child,
  });

  final String name;
  final ShapeBorder shape;
  final VoidCallback onOpen;
  final Widget child;

  @override
  State<_FocusRing> createState() => _FocusRingState();
}

class _FocusRingState extends State<_FocusRing> {
  late final _node = ProjectFocusNode(debugLabel: widget.name);
  bool _clicked = false;

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final shape = widget.shape;
    return InkWell(
      focusNode: _node,
      onTapUp: (_) {
        _clicked = true;
        _node.requestFocus();
      },
      onTap: widget.onOpen,
      onFocusChange: (on) {
        if (!on) _clicked = false;
      },
      hoverColor: t.hover,
      focusColor: Colors.transparent,
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          // Under the InkWell's own Focus, so this rebuilds as it changes.
          Positioned.fill(
            child: Builder(
              builder: (context) {
                final on =
                    Focus.of(context).hasPrimaryFocus &&
                    !_clicked &&
                    FocusManager.instance.highlightMode ==
                        FocusHighlightMode.traditional;
                if (!on) return const SizedBox.shrink();
                return IgnorePointer(
                  child: DecoratedBox(
                    key: const ValueKey('project-focus'),
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: t.accent,
                        width: UiSize.thickLine,
                      ),
                      borderRadius: shape is RoundedRectangleBorder
                          ? shape.borderRadius
                          : null,
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// What a grid card's corner fold says, by its icon.
enum _Fold {
  update(Icons.autorenew, 'Update available'),
  installed(Icons.computer, 'Installed'),
  downloaded(Icons.folder, 'Downloaded');

  const _Fold(this.icon, this.meaning);
  final IconData icon;
  final String meaning;

  Color color(UiTokens t) => switch (this) {
    update => t.accent,
    installed => t.success,
    downloaded => t.mutedForeground,
  };

  /// The fold for [p], or null for none. A download leaves the state at up to
  /// date, so a saved file is what says downloaded. An update or install
  /// outranks it.
  static _Fold? of(Project p) => switch (p.state) {
    ProjectState.updateAvailable => update,
    ProjectState.installed => installed,
    _ when p.downloadedFile != null || p.extraFiles.isNotEmpty => downloaded,
    _ => null,
  };
}

/// A colored triangle in a grid card's top-right corner with an icon. The
/// card's rounded clip trims it.
class _CornerFold extends StatelessWidget {
  const _CornerFold(this.fold);

  final _Fold fold;

  @override
  Widget build(BuildContext context) {
    final color = fold.color(context.ui);
    return Tooltip(
      message: fold.meaning,
      child: Container(
        key: const ValueKey('card-fold'),
        width: _foldSize,
        height: _foldSize,
        alignment: Alignment.topRight,
        padding: const EdgeInsets.all(_foldInset),
        // A hard stop at the diagonal draws the triangle without a clipper.
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topRight,
            end: Alignment.bottomLeft,
            colors: [color, color, Colors.transparent, Colors.transparent],
            stops: const [0, 0.5, 0.5, 1],
          ),
        ),
        child: Icon(fold.icon, size: _foldIconSize, color: context.ui.card),
      ),
    );
  }
}

/// An icon per OS in [downloading] that the latest release has files for. The
/// tooltip names the others.
class _OsIcons extends StatelessWidget {
  const _OsIcons(this.project, this.downloading);

  final Project project;
  final List<String> downloading;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final all = releaseOses(project.latestRelease);
    final on = all.where(downloading.contains);
    if (on.isEmpty && all.isNotEmpty) {
      return Text(
        _notFor(downloading),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: t.caption,
      );
    }
    final size = MediaQuery.textScalerOf(context).scale(UiSize.iconSmall);
    return Wrap(
      spacing: UiSpace.xs,
      runSpacing: UiSpace.xs,
      children: [
        for (final os in on)
          FaIcon(
            osIcons[os],
            key: ValueKey('os-$os'),
            size: size,
            color: t.foreground,
          ),
      ],
    );
  }
}

/// [child] with the status chip at the far end. The chip takes its room first,
/// up to [share] of the line, and [child] is cut to what is left.
class _BesideStatus extends StatelessWidget {
  const _BesideStatus({
    required this.status,
    required this.share,
    required this.child,
    this.align = CrossAxisAlignment.center,
  });

  final (String, Color) status;
  final double share;
  final CrossAxisAlignment align;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: align,
      spacing: UiSpace.sm,
      children: [
        Flexible(child: child),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: (box.maxWidth - UiSpace.sm) * share,
          ),
          child: StatusChip(status.$1, status.$2),
        ),
      ],
    ),
  );
}

/// Grid item.
class ProjectCard extends StatelessWidget {
  const ProjectCard({
    super.key,
    required this.project,
    required this.status,
    required this.onOpen,
    required this.downloading,
    this.folderLabel,
    this.selected = false,
    this.selecting = false,
    this.menu,
  });

  final Project project;
  final (String, Color) status;
  final VoidCallback onOpen;
  final bool selected;
  final bool selecting;
  final ProjectMenuWrap? menu;

  /// OS ids the app downloads this project for, named in the tooltip.
  final List<String> downloading;

  /// Where the project lives, when that is not obvious from the screen.
  final String? folderLabel;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final p = project;
    final update = p.state == ProjectState.updateAvailable;
    final fold = _Fold.of(p);
    final version = Text(
      _version(p),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: t.mono,
    );
    return _ProjectSurface(
      project: p,
      status: status,
      selected: selected,
      selecting: selecting,
      onOpen: onOpen,
      folderLabel: folderLabel,
      downloading: downloading,
      menu: menu,
      morePadding: EdgeInsets.only(
        top: UiSpace.sm,
        right: fold == null ? UiSpace.sm : _besideFold,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(UiRadius.card),
        side: BorderSide(
          color: update
              ? t.accent
              : selected
              ? t.outline
              : t.border,
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Padding(
            padding: const EdgeInsets.all(UiSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  // Keeps the name clear of the fold's triangle.
                  padding: EdgeInsets.only(
                    right:
                        (menu == null ? 0 : moreSize()) +
                        (fold == null ? 0 : _besideFold - UiSpace.lg),
                  ),
                  child: Text(
                    p.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.cardTitle,
                  ),
                ),
                Text.rich(
                  TextSpan(children: _ownerSpans(p, t)),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.caption,
                ),
                const SizedBox(height: UiSpace.sm),
                _OsIcons(p, downloading),
                const Spacer(),
                if (fold != null && cornerSays(status))
                  version
                else
                  _BesideStatus(status: status, share: 1, child: version),
              ],
            ),
          ),
          if (fold != null)
            Positioned(top: 0, right: 0, child: _CornerFold(fold)),
        ],
      ),
    );
  }
}

/// A group's name and how many projects it holds.
class GroupTitle extends StatelessWidget {
  const GroupTitle(this.title, this.count, {super.key});

  final String title;
  final int count;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: title),
          TextSpan(
            text: '  $count',
            style: TextStyle(
              fontFamily: UiFont.mono,
              fontWeight: FontWeight.w400,
              color: t.mutedForeground,
            ),
          ),
        ],
      ),
      style: t.pageTitle,
    );
  }
}

/// The list view: a table when the columns fit, or plain one-line rows when
/// not. A sliver, so only the rows near the screen are built.
class ProjectTable extends StatelessWidget {
  const ProjectTable({
    super.key,
    required this.count,
    required this.row,
    this.selecting = false,
  });

  final int count;

  /// The rows show checkboxes, which the header leaves room for.
  final bool selecting;
  final IndexedWidgetBuilder row;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    const corner = Radius.circular(UiRadius.card);
    return DecoratedSliver(
      // In front, so the rows' own surfaces don't cover the border.
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        border: Border.all(color: t.border),
        borderRadius: const BorderRadius.all(corner),
      ),
      sliver: SliverLayoutBuilder(
        builder: (context, box) {
          final wide = box.crossAxisExtent >= _tableMinWidth;
          return SliverMainAxisGroup(
            slivers: [
              if (wide)
                SliverToBoxAdapter(
                  child: Column(
                    children: [
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          UiSpace.lg + (selecting ? _checkWidth : 0),
                          UiSpace.sm,
                          UiSpace.lg + moreSize(),
                          UiSpace.sm,
                        ),
                        child: _Columns(
                          project: Text('Project', style: t.sectionLabel),
                          version: Text('Version', style: t.sectionLabel),
                          status: Text('Status', style: t.sectionLabel),
                        ),
                      ),
                      Divider(color: t.outline),
                    ],
                  ),
                ),
              SliverList.builder(
                itemCount: count,
                // The outer rows follow the frame's corners.
                itemBuilder: (context, i) => ClipRRect(
                  borderRadius: BorderRadius.vertical(
                    top: i == 0 && !wide ? corner : Radius.zero,
                    bottom: i == count - 1 ? corner : Radius.zero,
                  ),
                  child: row(context, i),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Columns extends StatelessWidget {
  const _Columns({
    required this.project,
    required this.version,
    required this.status,
  });

  final Widget project;
  final Widget version;
  final Widget status;

  @override
  Widget build(BuildContext context) {
    return Row(
      spacing: UiSpace.lg,
      children: [
        Expanded(child: project),
        SizedBox(width: _versionWidth, child: version),
        SizedBox(
          width: _statusWidth,
          child: Align(alignment: Alignment.centerLeft, child: status),
        ),
      ],
    );
  }
}

/// One row of [ProjectTable].
class ProjectRow extends StatelessWidget {
  const ProjectRow({
    super.key,
    required this.project,
    required this.status,
    required this.onOpen,
    required this.downloading,
    this.folderLabel,
    this.selected = false,
    this.selecting = false,
    this.menu,
  });

  final Project project;
  final (String, Color) status;
  final VoidCallback onOpen;
  final String? folderLabel;
  final bool selected;
  final bool selecting;
  final ProjectMenuWrap? menu;

  /// OS ids the app downloads this project for, named in the tooltip.
  final List<String> downloading;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final p = project;
    final name = Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: p.name,
            style: TextStyle(fontWeight: FontWeight.w600, color: t.foreground),
          ),
          ..._ownerSpans(p, t, lead: '  '),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        name,
        if (releaseOses(p.latestRelease).isNotEmpty) _OsIcons(p, downloading),
      ],
    );
    final version = Text(
      _version(p),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: t.mono,
    );
    final chip = StatusChip(status.$1, status.$2);
    return _ProjectSurface(
      project: p,
      status: status,
      selected: selected,
      selecting: selecting,
      onOpen: onOpen,
      folderLabel: folderLabel,
      downloading: downloading,
      menu: menu,
      moreAlignment: Alignment.centerRight,
      shape: Border(bottom: BorderSide(color: t.border)),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          UiSpace.lg,
          UiSpace.sm,
          UiSpace.lg + (menu == null ? 0 : moreSize()),
          UiSpace.sm,
        ),
        child: LayoutBuilder(
          builder: (context, box) {
            final width =
                box.maxWidth +
                2 * UiSpace.lg +
                (selecting ? _checkWidth : 0) +
                (menu == null ? 0 : moreSize());
            // Too narrow for the columns: the same line, sized to fit.
            if (width < _tableMinWidth) {
              return ConstrainedBox(
                constraints: const BoxConstraints(minHeight: UiSize.control),
                child: Row(
                  spacing: UiSpace.sm,
                  children: [
                    Expanded(child: title),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: box.maxWidth / 4),
                      child: version,
                    ),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: box.maxWidth / 3),
                      child: chip,
                    ),
                  ],
                ),
              );
            }
            return ConstrainedBox(
              constraints: const BoxConstraints(minHeight: UiSize.control),
              child: _Columns(project: title, version: version, status: chip),
            );
          },
        ),
      ),
    );
  }
}

/// owner · version · OS icons · auto-download mark, for a phone row.
class _PhoneMeta extends StatelessWidget {
  const _PhoneMeta(this.project, this.downloading);

  final Project project;
  final List<String> downloading;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final p = project;
    final dot = Text('  ·  ', style: TextStyle(color: t.outline));
    return DefaultTextStyle.merge(
      style: t.caption,
      child: Row(
        children: [
          Flexible(
            child: Text.rich(
              TextSpan(children: _ownerSpans(p, t, sync: false)),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (p.latestRelease != null) ...[
            dot,
            Flexible(
              child: Text(
                _version(p),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.monoSmall,
              ),
            ),
          ],
          if (releaseOses(p.latestRelease).isNotEmpty) ...[
            dot,
            Flexible(child: _OsIcons(p, downloading)),
          ],
          if (p.autoDownload) ...[dot, const _AutoMark()],
        ],
      ),
    );
  }
}

/// A phone's compact list row: name and status, then owner, version and OS.
class PhoneProjectRow extends StatelessWidget {
  const PhoneProjectRow({
    super.key,
    required this.project,
    required this.status,
    required this.onOpen,
    required this.downloading,
    this.folderLabel,
    this.selected = false,
    this.selecting = false,
    this.menu,
  });

  final Project project;
  final (String, Color) status;
  final VoidCallback onOpen;
  final List<String> downloading;
  final String? folderLabel;
  final bool selected;
  final bool selecting;
  final ProjectMenuWrap? menu;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final p = project;
    return _ProjectSurface(
      project: p,
      status: status,
      selected: selected,
      selecting: selecting,
      onOpen: onOpen,
      folderLabel: folderLabel,
      downloading: downloading,
      menu: menu,
      shape: Border(bottom: BorderSide(color: t.border)),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: UiSpace.lg,
          vertical: UiSpace.md,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: UiSpace.xs,
          children: [
            // Only this line is level with the menu button.
            Padding(
              padding: EdgeInsets.only(
                right: menu == null ? 0 : moreSize() - UiSpace.md,
              ),
              child: _BesideStatus(
                status: status,
                share: _phoneChipShare,
                child: Text(
                  p.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.cardTitle,
                ),
              ),
            ),
            _PhoneMeta(p, downloading),
          ],
        ),
      ),
    );
  }
}

/// A phone's card: name, owner and status, then the version (old to new
/// for an update) and OS, with the project's next step as [action]. That hides
/// while [selecting], when a tap anywhere picks the card.
class PhoneProjectCard extends StatelessWidget {
  const PhoneProjectCard({
    super.key,
    required this.project,
    required this.status,
    required this.onOpen,
    this.action,
    required this.downloading,
    this.folderLabel,
    this.selected = false,
    this.selecting = false,
    this.menu,
  });

  final Project project;
  final (String, Color) status;
  final VoidCallback onOpen;
  final Widget? action;
  final List<String> downloading;
  final String? folderLabel;
  final bool selected;
  final bool selecting;
  final ProjectMenuWrap? menu;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final p = project;
    final update = p.state == ProjectState.updateAvailable;
    final from = p.installedVersion ?? p.seenVersion;
    final surface = _ProjectSurface(
      project: p,
      status: status,
      selected: selected,
      selecting: selecting,
      onOpen: onOpen,
      folderLabel: folderLabel,
      downloading: downloading,
      menu: menu,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(UiRadius.phoneCard),
        side: BorderSide(
          color: update
              ? t.accent
              : selected
              ? t.outline
              : t.border,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(UiSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: UiSpace.md,
          children: [
            Padding(
              padding: EdgeInsets.only(
                right: menu == null ? 0 : moreSize() - UiSpace.md + UiSpace.xs,
              ),
              child: _BesideStatus(
                status: status,
                share: _phoneChipShare,
                align: CrossAxisAlignment.start,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.cardTitle,
                    ),
                    Text.rich(
                      TextSpan(
                        children: [
                          ..._ownerSpans(p, t, sync: false),
                          if (p.autoDownload)
                            const TextSpan(text: '  ·  auto-download'),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.caption,
                    ),
                  ],
                ),
              ),
            ),
            ConstrainedBox(
              constraints: BoxConstraints(minHeight: controlHeight(context)),
              child: Row(
                spacing: UiSpace.md,
                children: [
                  Flexible(
                    // Room for old to new; icons wrap first.
                    flex: 3,
                    child: Text.rich(
                      TextSpan(
                        children: [
                          // Unless the chip above says so already.
                          if (p.latestRelease == null &&
                              status.$1 != noReleasesYet)
                            TextSpan(
                              text: noReleasesYet,
                              style: TextStyle(
                                fontFamily: UiFont.sans,
                                color: t.mutedForeground,
                              ),
                            )
                          else if (p.latestRelease != null) ...[
                            if (update && from != null)
                              TextSpan(
                                text: '$from  →  ',
                                style: TextStyle(color: t.mutedForeground),
                              ),
                            TextSpan(text: _version(p)),
                          ],
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.monoSmall,
                    ),
                  ),
                  Flexible(child: _OsIcons(p, downloading)),
                  // Keeps the text clear of the button laid over this corner,
                  // and the card's height when that hides.
                  if (action case final a?)
                    Visibility(
                      visible: false,
                      maintainSize: true,
                      maintainAnimation: true,
                      maintainState: true,
                      child: a,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (action == null || selecting) return surface;
    // Outside the surface, so screen readers reach the button on its own.
    return Stack(
      children: [
        surface,
        Positioned(right: UiSpace.md, bottom: UiSpace.md, child: action!),
      ],
    );
  }
}
