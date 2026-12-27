import 'package:flutter/material.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/device.dart';
import '../services/format.dart';
import '../services/hosts.dart';
import '../services/installer.dart';
import '../services/maturity.dart';
import '../theme/ui_tokens.dart';
import '../widgets/check_report.dart';
import '../widgets/install_dialog.dart';
import '../widgets/list_frame.dart';
import '../widgets/menu_button.dart';
import '../widgets/project_actions.dart' show cardAction;
import '../widgets/project_card.dart';
import '../widgets/project_menu.dart';
import '../widgets/segments.dart';
import '../widgets/status.dart';

/// One project in the inbox, ready to draw as a row or a card.
class _Entry {
  const _Entry(
    this.project, {
    this.versions,
    this.detail,
    this.chip,
    this.action,
  });

  final Project project;
  final String? versions;
  final String? detail;
  final (String, Color)? chip;
  final Widget? action;
}

/// Updates inbox: ready, still maturing, needs attention.
class UpdatesScreen extends StatelessWidget {
  const UpdatesScreen({
    super.key,
    required this.state,
    required this.onOpen,
    this.selectedId,
    this.onlyId,
    this.tappedTag,
    this.onShowAll,
    required this.onConnect,
  });

  final AppState state;
  final ValueChanged<Project> onOpen;
  final String? selectedId;

  /// Opens the GitHub account settings, offered when its rate limit is hit.
  final VoidCallback onConnect;

  /// Shows just this project, after its notification was tapped.
  final String? onlyId;

  /// The release that note was about, named when a newer one replaced it.
  final String? tappedTag;
  final VoidCallback? onShowAll;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final now = state.clock();
        final window = state.settings.window;
        // A phone fits one column, so there is no view to pick.
        final phone = context.layout == UiLayout.phone;
        final only = onlyId;
        final onlyName = only == null ? null : state.byId(only)?.name ?? only;
        final newer = only == null ? null : state.replacedBy(only, tappedTag);
        final projects = state.projects.where(
          (p) => only == null || p.id == only,
        );
        // A failed install needs attention, not another offer.
        List<Project> withState(Set<ProjectState> s) => projects
            .where(
              (p) => s.contains(p.state) && state.installFailed(p.id) == null,
            )
            .toList();
        final ready = withState({ProjectState.updateAvailable});
        final maturing = withState({ProjectState.maturing});
        // Failed checks that kept old data (offline, rate limited) belong
        // here too, so nothing silently looks current.
        final attention = projects
            .where(
              (p) =>
                  p.state == ProjectState.error ||
                  state.errorFor(p.id) != null ||
                  state.installFailed(p.id) != null ||
                  state.asksWhichProgram(p),
            )
            .toList();

        String failure(Project p) =>
            state.errorFor(p.id)?.plain ?? 'Check failed.';
        // Each host has a limit of its own, so the card names it.
        String reason(Project p) => switch (state.errorFor(p.id)?.kind) {
          HostErrorKind.rateLimited when p.host == Host.github =>
            "GitHub's hourly limit is used up",
          HostErrorKind.rateLimited =>
            "${hostLabel(p)}'s request limit is used up",
          _ => failure(p),
        };
        _Entry installEntry(Project p, InstallFailure failed) => _Entry(
          p,
          detail: '${ownerLine(p)}\n${failed.reason}',
          chip: ('Install failed', t.error),
          action: OutlinedButton(
            onPressed: () => showInstallDialog(context, state, p),
            child: const Text('Show details'),
          ),
        );
        _Entry checkEntry(Project p) => _Entry(
          p,
          // The reason, where there is more to say than the chip does.
          detail: state.errorFor(p.id) == null
              ? ownerLine(p)
              : '${ownerLine(p)}\n${failure(p)}',
          chip: (
            'Check failed',
            p.state == ProjectState.error ? t.error : t.warning,
          ),
          action: OutlinedButton(
            onPressed: state.isChecking(p.id)
                ? null
                : () => state.checkOne(p.id),
            child: const Text('Retry'),
          ),
        );
        // The project's own page asks, so this only leads there.
        _Entry questionEntry(Project p) => _Entry(
          p,
          detail:
              '${ownerLine(p)}\n${programsChanged(p.app!.candidates.length)}',
          chip: ('Which program is it?', t.accent),
          action: OutlinedButton(
            onPressed: () => onOpen(p),
            child: const Text('Choose program'),
          ),
        );
        bool checkFailed(Project p) =>
            state.installFailed(p.id) == null &&
            (p.state == ProjectState.error || state.errorFor(p.id) != null);
        _Entry attentionEntry(Project p) {
          final failed = state.installFailed(p.id);
          if (failed != null) return installEntry(p, failed);
          return checkFailed(p) ? checkEntry(p) : questionEntry(p);
        }

        // A rate limit fails every project the same way; one card each.
        final byMessage = <String, List<Project>>{};
        for (final p in attention) {
          // The rest is about one project, so it is never grouped.
          (byMessage[checkFailed(p) ? reason(p) : p.id] ??= []).add(p);
        }

        // A saved library can hold a state without its release. Its row stays,
        // as the badge counts it.
        String? versions(Project p) {
          final release = p.latestRelease;
          if (release == null) return null;
          final from = p.installedVersion ?? p.seenVersion;
          final to = release.tag;
          return '${from == null ? 'New: $to' : '$from to $to'}'
              '${release.isPrerelease ? ' (pre-release)' : ''}';
        }

        String readyDetail(Project p) {
          final waiting = state.waitingFor(p.id);
          final release = p.latestRelease;
          final published = release == null
              ? ''
              : ', published ${formatAgo(now.difference(release.publishedAt))}';
          return '${ownerLine(p)}$published'
              '${waiting == null ? '' : ', ${waiting.note}'}';
        }

        Widget group(
          String title,
          List<_Entry> entries, {
          String? note,
          List<_Cluster> clusters = const [],
        }) => entries.isEmpty && clusters.isEmpty
            ? const SizedBox.shrink()
            : Padding(
                padding: const EdgeInsets.only(top: UiSpace.xl),
                child: _Group(
                  state: state,
                  title: title,
                  note: note,
                  entries: entries,
                  clusters: clusters,
                  grid: !phone && state.settings.gridView,
                  selectedId: selectedId,
                  onOpen: onOpen,
                ),
              );

        final check = OutlinedButton(
          onPressed: state.checkAllWhenIdle,
          child: Text(state.checking ? state.checkingLabel : 'Check now'),
        );
        return ListView(
          padding: EdgeInsets.all(phone ? UiSpace.lg : UiSpace.xl),
          children: [
            if (phone) ...[
              Wrap(
                spacing: UiSpace.sm,
                runSpacing: UiSpace.sm,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text('Updates', style: t.headline),
                  check,
                ],
              ),
              Align(alignment: Alignment.centerLeft, child: CheckedLine(state)),
            ] else
              Wrap(
                spacing: UiSpace.sm,
                runSpacing: UiSpace.sm,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (state.projects.isNotEmpty) ViewSwitch(state: state),
                  Wrap(
                    spacing: UiSpace.sm,
                    runSpacing: UiSpace.sm,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [CheckedLine(state), check],
                  ),
                ],
              ),
            if (only != null)
              Padding(
                padding: const EdgeInsets.only(top: UiSpace.md),
                child: Wrap(
                  spacing: UiSpace.sm,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      newer == null
                          ? 'Showing $onlyName'
                          : 'Showing $onlyName. $tappedTag was replaced by '
                                '$newer.',
                      style: TextStyle(color: t.mutedForeground),
                    ),
                    TextButton(
                      onPressed: onShowAll,
                      child: const Text('Show all'),
                    ),
                  ],
                ),
              ),
            if (ready.isEmpty && maturing.isEmpty && attention.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: UiSpace.xl),
                child: Text(
                  state.projects.isEmpty
                      ? 'Add repositories in the Library to track their releases.'
                      : 'You are up to date.',
                  style: TextStyle(color: t.mutedForeground),
                ),
              ),
            group('Ready', [
              for (final p in ready)
                _Entry(
                  p,
                  versions: versions(p),
                  detail: readyDetail(p),
                  // The next step first, as on a phone's card.
                  action: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: UiSpace.sm,
                    children: [
                      if (cardAction(context, state, p) case final button?)
                        Flexible(child: button),
                      IconButton(
                        tooltip: 'Skip this release',
                        style: toggleButtonStyle(context, on: false),
                        onPressed: () => state.markSeen(p.id),
                        icon: const Icon(Icons.close, size: UiSize.icon),
                      ),
                    ],
                  ),
                ),
            ]),
            group(
              'Waiting',
              [
                for (final p in maturing)
                  _Entry(
                    p,
                    versions: p.latestRelease?.tag,
                    chip: switch (p.latestRelease) {
                      null => null,
                      final release => (
                        waitLabel(maturesIn(release, now: now, window: window)),
                        t.warning,
                      ),
                    },
                  ),
              ],
              note:
                  'Published less than ${formatWait(window)} ago. They do not '
                  'count as updates yet.',
            ),
            group(
              'Needs attention',
              [
                for (final ps in byMessage.values)
                  if (ps.length == 1) attentionEntry(ps.single),
              ],
              clusters: [
                for (final MapEntry(key: message, value: ps)
                    in byMessage.entries)
                  if (ps.length > 1)
                    _Cluster(
                      key: ValueKey('cluster-$message'),
                      state: state,
                      message: message,
                      error: state.errorFor(ps.first.id),
                      github: ps.first.host == Host.github,
                      now: now,
                      onConnect: onConnect,
                      tiles: [
                        for (final p in ps)
                          _Tile(
                            key: ValueKey(p.id),
                            state: state,
                            entry: attentionEntry(p),
                            grid: false,
                            selected: p.id == selectedId,
                            onOpen: () => onOpen(p),
                          ),
                      ],
                    ),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _Group extends StatelessWidget {
  const _Group({
    required this.state,
    required this.title,
    required this.entries,
    required this.grid,
    required this.selectedId,
    required this.onOpen,
    this.note,
    this.clusters = const [],
  });

  final AppState state;
  final String title;
  final String? note;
  final List<_Entry> entries;

  /// Cards that stand for several projects, drawn above [entries].
  final List<_Cluster> clusters;
  final bool grid;
  final String? selectedId;
  final ValueChanged<Project> onOpen;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final note = this.note;
    final scale = MediaQuery.textScalerOf(context).scale(1);
    Widget tile(_Entry e) => _Tile(
      key: ValueKey(e.project.id),
      state: state,
      entry: e,
      grid: grid,
      selected: e.project.id == selectedId,
      onOpen: () => onOpen(e.project),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: UiSpace.sm,
      children: [
        GroupTitle(
          title,
          entries.length + clusters.fold(0, (n, c) => n + c.tiles.length),
        ),
        if (note != null)
          Text(note, style: TextStyle(color: t.mutedForeground)),
        ...clusters,
        if (entries.isEmpty)
          const SizedBox.shrink()
        else if (grid)
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: UiSize.card,
              // Android's buttons are taller at any width.
              mainAxisExtent: (isAndroid ? 224 : 200) * scale,
              crossAxisSpacing: UiSpace.md,
              mainAxisSpacing: UiSpace.md,
            ),
            itemCount: entries.length,
            itemBuilder: (context, i) => tile(entries[i]),
          )
        else
          ListFrame(
            child: Column(
              // Rows without an action button would shrink to their text.
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [for (final e in entries) tile(e)],
            ),
          ),
      ],
    );
  }
}

/// One card for projects that failed with the same [message]; its rows
/// open on demand.
class _Cluster extends StatelessWidget {
  const _Cluster({
    super.key,
    required this.state,
    required this.message,
    required this.error,
    required this.github,
    required this.now,
    required this.onConnect,
    required this.tiles,
  });

  final AppState state;
  final String message;
  final HostError? error;
  final bool github;
  final DateTime now;
  final VoidCallback onConnect;
  final List<_Tile> tiles;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final limited = error?.kind == HostErrorKind.rateLimited;
    final connect =
        limited && github && state.accounts.tokenFor(Host.github) == null;
    final left = error?.resetAt?.difference(now);
    final resets = limited && left != null && left > Duration.zero;
    // Across a phone the buttons share the width evenly.
    final phone = context.layout == UiLayout.phone;
    Widget share(Widget button) => phone ? Expanded(child: button) : button;
    final count = plural(tiles.length, 'project');
    return ListFrame(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(UiSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(message, style: t.cardTitle),
                Text(
                  '$count were not checked.'
                  '${resets ? ' Resets in ${formatWait(left)}.' : ''}',
                  style: t.caption,
                ),
                const SizedBox(height: UiSpace.md),
                Row(
                  spacing: UiSpace.sm,
                  children: [
                    share(
                      OutlinedButton(
                        onPressed: state.checking
                            ? null
                            : () => state.checkSome([
                                for (final tile in tiles) tile.entry.project.id,
                              ]),
                        child: const Text('Retry all'),
                      ),
                    ),
                    if (connect)
                      share(
                        FilledButton(
                          onPressed: onConnect,
                          child: const Text('Connect GitHub'),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const Divider(),
          ExpansionTile(
            shape: const Border(),
            collapsedShape: const Border(),
            title: Text('Show $count', style: t.label),
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: tiles,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({
    super.key,
    required this.state,
    required this.entry,
    required this.grid,
    required this.selected,
    required this.onOpen,
  });

  final AppState state;
  final _Entry entry;
  final bool grid;
  final bool selected;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final e = entry;
    final versions = e.versions;
    final detail = e.detail;
    final chip = e.chip;
    final action = e.action;
    final name = Text(
      e.project.name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: grid
          ? t.cardTitle
          : TextStyle(fontWeight: FontWeight.w600, color: t.foreground),
    );
    final version = versions == null
        ? null
        : Text(
            versions,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.mono,
          );
    final sub = detail == null
        ? null
        : Text(
            detail,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: t.caption,
          );
    final badge = chip == null
        ? null
        : StatusChip(chip.$1, chip.$2, maxLines: 2);
    final fill = selected ? Color.alphaBlend(t.selection, t.card) : t.card;

    // The card or row itself: tap opens it, right-click its menu.
    Widget shell(ShapeBorder shape, EdgeInsets padding, Widget child) =>
        Material(
          color: fill,
          shape: shape,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onOpen,
            hoverColor: t.hover,
            child: ProjectMenu(
              state: state,
              project: e.project,
              child: Padding(padding: padding, child: child),
            ),
          ),
        );

    if (grid) {
      return shell(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(UiRadius.card),
          side: BorderSide(color: selected ? t.outline : t.border),
        ),
        const EdgeInsets.all(UiSpace.lg),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: name),
                MoreButton(e.project.name),
              ],
            ),
            ?version,
            ?sub,
            const Spacer(),
            ?badge,
            if (badge != null && action != null)
              const SizedBox(height: UiSpace.xs),
            ?action,
          ],
        ),
      );
    }
    return shell(
      Border(bottom: BorderSide(color: t.border)),
      const EdgeInsets.symmetric(horizontal: UiSpace.lg, vertical: UiSpace.sm),
      LayoutBuilder(
        builder: (context, box) {
          // Too narrow to share a line: stack it, so names stay readable.
          if (box.maxWidth < UiBreak.stackRow) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: UiSpace.xs,
              children: [
                Row(
                  children: [
                    Expanded(child: name),
                    MoreButton(e.project.name),
                  ],
                ),
                ?version,
                ?sub,
                ?badge,
                if (action != null)
                  Align(alignment: Alignment.centerRight, child: action),
              ],
            );
          }
          return ConstrainedBox(
            constraints: const BoxConstraints(minHeight: UiSize.control),
            child: Row(
              spacing: UiSpace.md,
              children: [
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        spacing: UiSpace.sm,
                        children: [
                          Flexible(child: name),
                          if (version != null) Flexible(child: version),
                        ],
                      ),
                      ?sub,
                    ],
                  ),
                ),
                if (badge != null)
                  Flexible(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: badge,
                    ),
                  ),
                ?action,
                MoreButton(e.project.name),
              ],
            ),
          );
        },
      ),
    );
  }
}
