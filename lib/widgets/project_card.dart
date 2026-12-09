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

/// Below this the columns no longer fit, so rows drop the header and columns.
const _tableMinWidth = 760.0;

const _mono = TextStyle(
  fontFamily: UiFont.mono,
  fontSize: 14,
  fontFeatures: [FontFeature.tabularFigures()],
);

List<String> _oses(Project p) => [
  for (final os in releaseOses(p.latestRelease)) osLabels[os]!,
];

/// The names of [p]'s OSes with files that are in [downloading].
List<String> _downloadingOses(Project p, List<String> downloading) => [
  for (final os in releaseOses(p.latestRelease))
    if (downloading.contains(os)) osLabels[os]!,
];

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
    TextSpan(
      text: '  ${hostLabel(p)}',
      style: TextStyle(fontSize: 12, color: t.mutedForeground),
    ),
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
    child: Icon(Icons.sync, size: 14, color: context.ui.mutedForeground),
  );
}

/// Puts a project's menu around the inside of its card or row.
typedef ProjectMenuWrap = Widget Function(Widget child);

/// What a list row and a grid card share: the hover tooltip,
/// the screen reader label, and the surface that shows selection.
class _ProjectSurface extends StatelessWidget {
  const _ProjectSurface({
    this.moreAlignment = Alignment.topRight,
    this.morePadding = const EdgeInsets.all(UiSpace.xs),
    required this.project,
    required this.status,
    required this.selected,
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
      ExcludeSemantics(child: child),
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
    final oses = _oses(p);
    final fetched = _downloadingOses(p, downloading);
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
            if (oses.isNotEmpty)
              TextSpan(
                text: '\nFiles for ${oses.join(', ')}',
                style: TextStyle(color: t.mutedForeground),
              ),
            if (fetched.isNotEmpty)
              TextSpan(
                text: '\nDownloading for ${fetched.join(', ')}',
                style: TextStyle(color: t.success),
              ),
            if (p.autoDownload)
              TextSpan(
                text: '\nAuto-download on',
                style: TextStyle(color: t.success),
              ),
          ],
        ),
        constraints: const BoxConstraints(maxWidth: 320),
        padding: const EdgeInsets.all(UiSpace.md),
        child: Semantics(
          button: true,
          selected: selected,
          label: [
            '${p.name} by ${p.owner}',
            if (p.latestRelease != null) _version(p),
            '${formatCount(p.stars)} stars',
            status.$1,
            if (oses.isNotEmpty) 'files for ${oses.join(', ')}',
            if (fetched.isNotEmpty) 'downloads for ${fetched.join(', ')}',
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
            child: InkWell(
              onTap: onOpen,
              hoverColor: t.hover,
              child: menu?.call(_withMore()) ?? _withMore(),
            ),
          ),
        ),
      ),
    );
  }
}

/// The corner fold's letter and color for [p], or null for no fold. A
/// download leaves the state at up to date, so a saved file is what says
/// downloaded. An update or install outranks it.
(String, Color)? _foldOf(Project p, UiTokens t) => switch (p.state) {
  ProjectState.updateAvailable => ('U', t.success),
  ProjectState.installed => ('I', t.success),
  _ when p.downloadedFile != null || p.extraFiles.isNotEmpty => (
    'D',
    t.mutedForeground,
  ),
  _ => null,
};

/// A colored triangle in a grid card's top-right corner with one letter:
/// U update, I installed, D downloaded. The card's rounded clip trims it.
class _CornerFold extends StatelessWidget {
  const _CornerFold(this.letter, this.color);

  final String letter;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('card-fold'),
    width: 44,
    height: 44,
    alignment: Alignment.topRight,
    padding: const EdgeInsets.only(top: 3, right: 7),
    // A hard stop at the diagonal draws the triangle without a clipper.
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topRight,
        end: Alignment.bottomLeft,
        colors: [color, color, Colors.transparent, Colors.transparent],
        stops: const [0, 0.5, 0.5, 1],
      ),
    ),
    child: Text(
      letter,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        color: context.ui.card,
      ),
    ),
  );
}

/// An icon per OS the latest release has files for, in the accent color
/// when it is one this project downloads. The names are in the tooltip.
class _OsIcons extends StatelessWidget {
  const _OsIcons(this.project, this.enabled);

  final Project project;
  final List<String> enabled;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final size = MediaQuery.textScalerOf(context).scale(14);
    return Wrap(
      spacing: UiSpace.xs,
      runSpacing: UiSpace.xs,
      children: [
        for (final os in releaseOses(project.latestRelease))
          FaIcon(
            osIcons[os],
            key: ValueKey('os-$os'),
            size: size,
            color: enabled.contains(os) ? t.success : t.mutedForeground,
          ),
      ],
    );
  }
}

/// Grid item.
class ProjectCard extends StatelessWidget {
  const ProjectCard({
    super.key,
    required this.project,
    required this.status,
    required this.onOpen,
    this.downloading = const [],
    this.folderLabel,
    this.selected = false,
    this.menu,
  });

  final Project project;
  final (String, Color) status;
  final VoidCallback onOpen;
  final bool selected;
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
    final fold = _foldOf(p, t);
    return _ProjectSurface(
      project: p,
      status: status,
      selected: selected,
      onOpen: onOpen,
      folderLabel: folderLabel,
      downloading: downloading,
      menu: menu,
      morePadding: EdgeInsets.only(
        top: UiSpace.sm,
        right: fold == null ? UiSpace.sm : 36,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(UiRadius.card),
        side: BorderSide(
          color: update
              ? t.success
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
                    right: menu == null
                        ? (fold == null ? 0 : 20)
                        : moreSize() + (fold == null ? 0 : 20),
                  ),
                  child: Text(
                    p.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: t.foreground,
                    ),
                  ),
                ),
                Text.rich(
                  TextSpan(children: _ownerSpans(p, t)),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13),
                ),
                const SizedBox(height: UiSpace.sm),
                _OsIcons(p, downloading),
                const Spacer(),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  spacing: UiSpace.sm,
                  children: [
                    Flexible(
                      child: Text(
                        _version(p),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _mono.copyWith(color: t.foreground),
                      ),
                    ),
                    Flexible(child: StatusChip(status.$1, status.$2)),
                  ],
                ),
              ],
            ),
          ),
          if (fold != null)
            Positioned(top: 0, right: 0, child: _CornerFold(fold.$1, fold.$2)),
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
          TextSpan(
            text: title,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          TextSpan(
            text: '  $count',
            style: TextStyle(fontFamily: UiFont.mono, color: t.mutedForeground),
          ),
        ],
      ),
      style: TextStyle(fontSize: 18, color: t.foreground),
    );
  }
}

/// The list view: a table when the columns fit, or plain one-line rows when
/// not. A sliver, so only the rows near the screen are built.
class ProjectTable extends StatelessWidget {
  const ProjectTable({super.key, required this.count, required this.row});

  final int count;
  final IndexedWidgetBuilder row;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final head = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      color: t.mutedForeground,
    );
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
                          UiSpace.lg,
                          UiSpace.sm,
                          UiSpace.lg + moreSize(),
                          UiSpace.sm,
                        ),
                        child: _Columns(
                          project: Text('Project', style: head),
                          version: Text('Version', style: head),
                          status: Text('Status', style: head),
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
    this.downloading = const [],
    this.folderLabel,
    this.selected = false,
    this.menu,
  });

  final Project project;
  final (String, Color) status;
  final VoidCallback onOpen;
  final String? folderLabel;
  final bool selected;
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
      style: _mono.copyWith(color: t.foreground),
    );
    final chip = StatusChip(status.$1, status.$2);
    return _ProjectSurface(
      project: p,
      status: status,
      selected: selected,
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
                box.maxWidth + 2 * UiSpace.lg + (menu == null ? 0 : moreSize());
            // Too narrow for the columns: the same line, sized to fit.
            if (width < _tableMinWidth) {
              return ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 40),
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
              constraints: const BoxConstraints(minHeight: 40),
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
      style: TextStyle(fontSize: 13, color: t.mutedForeground),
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
                style: _mono.copyWith(fontSize: 13, color: t.foreground),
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
    this.downloading = const [],
    this.folderLabel,
    this.selected = false,
    this.menu,
  });

  final Project project;
  final (String, Color) status;
  final VoidCallback onOpen;
  final List<String> downloading;
  final String? folderLabel;
  final bool selected;
  final ProjectMenuWrap? menu;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final p = project;
    return _ProjectSurface(
      project: p,
      status: status,
      selected: selected,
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
          spacing: 3,
          children: [
            // Only this line is level with the menu button.
            Padding(
              padding: EdgeInsets.only(
                right: menu == null ? 0 : moreSize() - UiSpace.md,
              ),
              child: Row(
                // Each side keeps up to half; the chip sits at the right edge.
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                spacing: UiSpace.sm,
                children: [
                  Flexible(
                    child: Text(
                      p.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: t.foreground,
                      ),
                    ),
                  ),
                  Flexible(child: StatusChip(status.$1, status.$2)),
                ],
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
/// for an update) and OS, with the project's next step as [action].
class PhoneProjectCard extends StatelessWidget {
  const PhoneProjectCard({
    super.key,
    required this.project,
    required this.status,
    required this.onOpen,
    this.action,
    this.downloading = const [],
    this.folderLabel,
    this.selected = false,
    this.menu,
  });

  final Project project;
  final (String, Color) status;
  final VoidCallback onOpen;
  final Widget? action;
  final List<String> downloading;
  final String? folderLabel;
  final bool selected;
  final ProjectMenuWrap? menu;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final p = project;
    final update = p.state == ProjectState.updateAvailable;
    final from = p.installedVersion ?? p.seenVersion;
    const pad = UiSpace.md + 2;
    final surface = _ProjectSurface(
      project: p,
      status: status,
      selected: selected,
      onOpen: onOpen,
      folderLabel: folderLabel,
      downloading: downloading,
      menu: menu,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(UiRadius.phoneCard),
        side: BorderSide(
          color: update
              ? t.success
              : selected
              ? t.outline
              : t.border,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(pad),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: UiSpace.md,
          children: [
            Padding(
              padding: EdgeInsets.only(
                right: menu == null ? 0 : moreSize() - pad + UiSpace.xs,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: UiSpace.sm,
                children: [
                  Flexible(
                    flex: 3,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          p.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: t.foreground,
                          ),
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
                          style: TextStyle(
                            fontSize: 13,
                            color: t.mutedForeground,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Flexible(flex: 2, child: StatusChip(status.$1, status.$2)),
                ],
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
                          if (p.latestRelease == null)
                            TextSpan(
                              text: noReleasesYet,
                              style: TextStyle(
                                fontFamily: UiFont.sans,
                                color: t.mutedForeground,
                              ),
                            )
                          else ...[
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
                      style: _mono.copyWith(fontSize: 13, color: t.foreground),
                    ),
                  ),
                  Flexible(child: _OsIcons(p, downloading)),
                  // Keeps the text clear of the button laid over this corner.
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
    if (action == null) return surface;
    // Outside the surface, so screen readers reach the button on its own.
    return Stack(
      children: [
        surface,
        Positioned(right: pad, bottom: pad, child: action!),
      ],
    );
  }
}
