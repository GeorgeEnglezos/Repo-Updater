part of 'project_detail_screen.dart';

class _ReleasePanel extends StatelessWidget {
  const _ReleasePanel({required this.state, required this.p});

  final AppState state;
  final Project p;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final muted = TextStyle(color: t.mutedForeground);
    final release = p.latestRelease;
    if (release == null) {
      return _Panel(children: [Text(noReleasesYet, style: muted)]);
    }
    final best = state.bestFilesFor(p);

    // The status box already names the version and its wait time.
    return _Panel(
      children: [
        Wrap(
          spacing: UiSpace.md,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(_published(release, state.clock()), style: muted),
            if (release.isPrerelease) StatusChip('Pre-release', t.warning),
          ],
        ),
        if (release.assets.isNotEmpty) ...[
          const SizedBox(height: UiSpace.sm),
          _Fold(
            id: '${p.id}:files',
            open: true,
            title: Text('All files (${release.assets.length})'),
            children: [
              for (final a in release.assets)
                _AssetRow(
                  a,
                  platforms: [
                    for (final MapEntry(key: os, value: b) in best.entries)
                      if (b.fileName == a.fileName) os,
                  ],
                  onDownload: _downloader(state, p, release, a),
                ),
            ],
          ),
        ],
        _Fold(
          id: '${p.id}:notes',
          title: const Text('Release notes'),
          children: [_Notes(release.notesMarkdown, repo: repoUrl(p))],
        ),
      ],
    );
  }
}

/// Tag, age and badges for one row of the Releases tab.
class _ReleaseHeading extends StatelessWidget {
  const _ReleaseHeading(this.release, this.window, this.now);

  final Release release;
  final Duration window;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final left = maturesIn(release, now: now, window: window);
    return Wrap(
      spacing: UiSpace.md,
      runSpacing: UiSpace.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          release.tag,
          style: TextStyle(
            fontFamily: UiFont.mono,
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: t.foreground,
          ),
        ),
        Text(
          _published(release, now),
          style: TextStyle(color: t.mutedForeground),
        ),
        if (release.isPrerelease) StatusChip('Pre-release', t.warning),
        if (left > Duration.zero)
          StatusChip('Ready in ${formatDuration(left)}', t.warning),
      ],
    );
  }
}

/// The repo's README, asked for once per check like the release history.
class _ReadmeTab extends StatefulWidget {
  const _ReadmeTab({required this.state, required this.p});

  final AppState state;
  final Project p;

  @override
  State<_ReadmeTab> createState() => _ReadmeTabState();
}

class _ReadmeTabState extends State<_ReadmeTab> {
  late Future<String?> _readme = widget.state.readmeFor(widget.p);

  @override
  void didUpdateWidget(_ReadmeTab old) {
    super.didUpdateWidget(old);
    if (!identical(old.p, widget.p)) {
      _readme = widget.state.readmeFor(widget.p);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _readme,
    builder: (context, snapshot) =>
        snapshot.connectionState != ConnectionState.done
        ? const _Loading()
        : _Panel(
            children: [
              if (snapshot.error case final e?)
                ..._failed(
                  context,
                  e is HostError ? e.plain : "Couldn't load the README.",
                  () => setState(() {
                    _readme = widget.state.readmeFor(widget.p);
                  }),
                )
              else if (snapshot.data case final md?)
                _Notes(md, repo: repoUrl(widget.p))
              else
                Text(
                  'No README found.',
                  style: TextStyle(color: context.ui.mutedForeground),
                ),
            ],
          ),
  );
}

class _AssetRow extends StatelessWidget {
  const _AssetRow(
    this.asset, {
    required this.onDownload,
    this.platforms = const [],
  });

  final Asset asset;
  final VoidCallback? onDownload;

  /// The chosen OS ids this file is the best one for.
  final List<String> platforms;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final row = Row(
      children: [
        Expanded(
          child: Text(
            asset.fileName,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontFamily: UiFont.mono, fontSize: 13),
          ),
        ),
        if (assetFacts(asset) case final facts when facts.isNotEmpty) ...[
          const SizedBox(width: UiSpace.sm),
          Text(facts, style: TextStyle(color: t.mutedForeground)),
        ],
        if (asset.url.isNotEmpty)
          IconButton(
            tooltip: 'Download ${asset.fileName}',
            icon: const Icon(Icons.download, size: 18),
            onPressed: onDownload,
          ),
      ],
    );
    if (platforms.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(left: UiSpace.md, top: 2, bottom: 2),
        child: row,
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: LabeledFrame(
        label: platforms.map((os) => osLabels[os] ?? os).join(' · '),
        color: t.success,
        child: row,
      ),
    );
  }
}

/// Remote images stay off: notes are third-party text, and loading a picture
/// would tell its server who opened them. The alt text stands in.
class _Notes extends StatelessWidget {
  const _Notes(this.markdown, {required this.repo});

  final String markdown;

  /// The repository's web address, for its relative links.
  final String repo;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    if (markdown.trim().isEmpty) {
      return Text(
        'No notes for this release.',
        style: TextStyle(color: t.mutedForeground),
      );
    }
    final body = TextStyle(color: t.foreground, fontSize: 14, height: 1.5);
    final heading = body.copyWith(fontWeight: FontWeight.w600);
    return MarkdownBody(
      data: markdown,
      selectable: true,
      onTapLink: (_, href, _) {
        if (href != null) openLink(context, linkTarget(repo, href));
      },
      imageBuilder: (_, _, alt) =>
          Text(alt ?? '', style: TextStyle(color: t.mutedForeground)),
      styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
        p: body,
        listBullet: body,
        a: TextStyle(color: t.accent),
        h1: heading.copyWith(fontSize: 18),
        h2: heading.copyWith(fontSize: 16),
        h3: heading,
        h4: heading,
        code: TextStyle(
          color: t.foreground,
          backgroundColor: t.muted,
          fontFamily: UiFont.mono,
          fontSize: 13,
        ),
        codeblockDecoration: BoxDecoration(
          color: t.muted,
          borderRadius: BorderRadius.circular(UiRadius.control),
        ),
        blockquoteDecoration: BoxDecoration(
          border: Border(left: BorderSide(color: t.outline, width: 2)),
        ),
        horizontalRuleDecoration: BoxDecoration(
          border: Border(top: BorderSide(color: t.border)),
        ),
      ),
    );
  }
}

/// Every release, newest first.
class _ReleasesTab extends StatefulWidget {
  const _ReleasesTab({required this.state, required this.p});

  final AppState state;
  final Project p;

  @override
  State<_ReleasesTab> createState() => _ReleasesTabState();
}

class _ReleasesTabState extends State<_ReleasesTab> {
  late Future<FetchResult> _history = widget.state.historyFor(widget.p);

  // A check replaces the project and drops the cached history.
  @override
  void didUpdateWidget(_ReleasesTab old) {
    super.didUpdateWidget(old);
    if (!identical(old.p, widget.p)) {
      _history = widget.state.historyFor(widget.p);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final muted = TextStyle(color: t.mutedForeground);
    final window = widget.state.settings.window;
    return FutureBuilder(
      future: _history,
      builder: (context, snapshot) => switch (snapshot.data) {
        null => const _Loading(),
        FetchFailed(:final error) => _Panel(
          children: _failed(
            context,
            error.plain,
            () => setState(() {
              _history = widget.state.historyFor(widget.p);
            }),
          ),
        ),
        Fetched(:final info) when info.releases.isEmpty => _Panel(
          children: [Text(noReleasesYet, style: muted)],
        ),
        Fetched(:final info) => _Panel(
          children: [
            for (final (i, r) in newestFirst(info.releases).indexed) ...[
              if (i > 0) const Divider(),
              _Fold(
                id: '${widget.p.id}:release:${r.tag}',
                title: _ReleaseHeading(r, window, widget.state.clock()),
                children: [
                  if (r.assets.isEmpty)
                    Text(_noFiles, style: muted)
                  else
                    for (final a in r.assets)
                      _AssetRow(
                        a,
                        onDownload: _downloader(widget.state, widget.p, r, a),
                      ),
                  const SizedBox(height: UiSpace.md),
                  _Notes(r.notesMarkdown, repo: repoUrl(widget.p)),
                ],
              ),
            ],
          ],
        ),
      },
    );
  }
}

class _SettingsTab extends StatelessWidget {
  const _SettingsTab({
    required this.state,
    required this.p,
    required this.onClose,
  });

  final AppState state;
  final Project p;
  final VoidCallback onClose;

  Future<void> _confirmRemove(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final choice = await confirmRemove(context, state, [p]);
    if (choice == null) return;
    // The window may have been resized while the dialog was open; the answer
    // still stands.
    if (context.mounted) onClose();
    await removeAs(messenger, state, [p], choice);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final defaults = state.defaultPlatforms;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Panel(
          title: 'Updates',
          children: [
            CheckTile(
              title: const Text('Check for updates'),
              value: p.checksEnabled,
              onChanged: (v) => state.setChecksEnabled(p.id, v ?? false),
            ),
            CheckTile(
              title: const Text('Auto-download'),
              subtitle: Text(
                p.autoInstall
                    ? 'Kept on by Auto-install.'
                    : 'Downloads new releases once they pass the wait time.',
              ),
              value: p.autoDownload,
              onChanged: p.autoInstall
                  ? null
                  : (v) => state.setAutoDownload(p.id, v ?? false),
            ),
            if (!isAndroid)
              CheckTile(
                title: const Text('Download only'),
                subtitle: const Text(
                  'Never offers to install. Turns on by itself when a '
                  'download has nothing to run on this device.',
                ),
                value: p.downloadOnly,
                onChanged: (v) => state.setDownloadOnly(p.id, v ?? false),
              ),
          ],
        ),
        if (!isAndroid) ...[
          const SizedBox(height: UiSpace.lg),
          _Panel(
            title: 'Platforms',
            children: [
              CheckTile(
                title: Text(
                  'Use the default (${defaults.map((os) => osLabels[os]).join(', ')})',
                ),
                value: p.platforms == null,
                onChanged: (on) => setPlatformsOf(context, state, {
                  p: on ?? false ? null : state.platformsFor(p),
                }),
              ),
              if (p.platforms case final chosen?)
                for (final MapEntry(key: os, value: name) in osLabels.entries)
                  CheckTile(
                    title: Text(name),
                    value: chosen.contains(os),
                    // One always stays ticked.
                    onChanged: isLastPlatform(chosen, os)
                        ? null
                        : (on) => setPlatformsOf(context, state, {
                            p: withPlatform(chosen, os, on ?? false),
                          }),
                  ),
            ],
          ),
          const SizedBox(height: UiSpace.lg),
          _Panel(
            title: 'Download folder',
            children: [
              Text(
                'Leave empty to use the default folder.',
                style: TextStyle(color: t.mutedForeground),
              ),
              const SizedBox(height: UiSpace.sm),
              FolderField(
                value: p.downloadFolder,
                hint: state.defaultFolderFor(p),
                onChanged: (f) => state.setDownloadFolder(p.id, f),
              ),
            ],
          ),
        ],
        const SizedBox(height: UiSpace.lg),
        _Panel(
          title: 'Folders',
          children: [
            if (state.folders.isEmpty)
              Text(
                'No folders yet.',
                style: TextStyle(color: t.mutedForeground),
              )
            else
              for (final f in state.folders)
                CheckTile(
                  title: Text(f.name),
                  value: p.folderIds.contains(f.id),
                  onChanged: (on) => state.setInFolder(p.id, f.id, on ?? false),
                ),
          ],
        ),
        const SizedBox(height: UiSpace.lg),
        OutlinedButton(
          style: destructiveStyle(t),
          onPressed: () => _confirmRemove(context),
          child: const Text('Remove from library'),
        ),
      ],
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({this.title, required this.children});

  final String? title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final title = this.title;
    return SizedBox(
      width: double.infinity,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null) ...[
            Text(
              title,
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: context.ui.foreground,
              ),
            ),
            const SizedBox(height: UiSpace.xs),
          ],
          ...children,
        ],
      ),
    );
  }
}

class _Fold extends StatelessWidget {
  const _Fold({
    required this.id,
    required this.title,
    required this.children,
    this.open = false,
  });

  final String id;
  final Widget title;
  final List<Widget> children;

  /// Open until the user closes it.
  final bool open;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return ExpansionTile(
      // Keeps the open or closed state when a tab switch rebuilds the fold.
      key: PageStorageKey(id),
      initiallyExpanded: open,
      title: DefaultTextStyle.merge(
        style: const TextStyle(fontSize: 14),
        child: title,
      ),
      dense: true,
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: UiSpace.sm),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      shape: const Border(),
      collapsedShape: const Border(),
      textColor: t.foreground,
      collapsedTextColor: t.foreground,
      iconColor: t.mutedForeground,
      collapsedIconColor: t.mutedForeground,
      children: [
        // Scrollables inside must not share the fold's storage slot: the fold
        // saves a bool there and they would read it as a scroll offset.
        KeyedSubtree(
          key: const PageStorageKey('content'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: children,
          ),
        ),
      ],
    );
  }
}

const _noFiles = 'This release has no downloadable files.';

String _published(Release r, DateTime now) =>
    'Published ${formatAgo(now.difference(r.publishedAt))}';

/// Shown while a tab's content is on its way.
class _Loading extends StatelessWidget {
  const _Loading();

  @override
  Widget build(BuildContext context) => const Center(
    child: Padding(
      padding: EdgeInsets.all(UiSpace.xl),
      child: CircularProgressIndicator(),
    ),
  );
}

/// What a tab shows when its content could not be fetched.
List<Widget> _failed(
  BuildContext context,
  String message,
  VoidCallback retry,
) => [
  Text(message, style: TextStyle(color: context.ui.error)),
  const SizedBox(height: UiSpace.md),
  OutlinedButton(onPressed: retry, child: const Text('Retry')),
];
