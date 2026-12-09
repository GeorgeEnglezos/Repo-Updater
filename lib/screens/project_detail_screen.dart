import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/asset_picker.dart';
import '../services/device.dart';
import '../services/format.dart';
import '../services/hosts.dart';
import '../services/links.dart';
import '../services/maturity.dart';
import '../services/repo_ref.dart';
import '../services/sideload.dart';
import '../services/status_box.dart';
import '../theme/ui_tokens.dart';
import '../widgets/download_frame.dart';
import '../widgets/file_chooser.dart';
import '../widgets/folder_field.dart';
import '../widgets/install_sheet.dart';
import '../widgets/labeled_frame.dart';
import '../widgets/platforms.dart';
import '../widgets/project_actions.dart';
import '../widgets/setting_rows.dart';
import '../widgets/status.dart';

part 'project_status_box.dart';
part 'project_tabs.dart';

const _maxContentWidth = 860.0;

/// What a Download button does, or null while this project already has a
/// download running.
VoidCallback? _downloader(
  AppState state,
  Project p,
  Release release,
  Asset asset,
) {
  if (asset.url.isEmpty || state.downloads.of(p.id) != null) return null;
  return () => state.download(p, release, asset);
}

/// Project page for windows too narrow for the side panel.
class ProjectDetailScreen extends StatelessWidget {
  const ProjectDetailScreen({
    super.key,
    required this.state,
    required this.projectId,
  });

  final AppState state;
  final String projectId;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(state.byId(projectId)?.name ?? '')),
      // The list's own padding does not clear Android's gesture bar.
      body: SafeArea(
        child: ProjectDetails(
          state: state,
          projectId: projectId,
          // The bar above already names it.
          showName: false,
          onClose: () => Navigator.pop(context),
        ),
      ),
    );
  }
}

/// Project details: a header, the status box, then Latest
/// release, Releases and Settings tabs. Fills the side panel or a page.
class ProjectDetails extends StatelessWidget {
  const ProjectDetails({
    super.key,
    required this.state,
    required this.projectId,
    required this.onClose,
    this.showClose = false,
    this.showName = true,
  });

  /// False where something above the details already names the project.
  final bool showName;

  final AppState state;
  final String projectId;
  final VoidCallback onClose;

  /// The page has a back button of its own; the panel needs this one.
  final bool showClose;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final p = state.byId(projectId);
        if (p == null) return const SizedBox.shrink();
        // A phone shows the latest release at the top of Releases instead.
        final tabs = <(String, Widget Function())>[
          ('README', () => _ReadmeTab(state: state, p: p)),
          if (!isAndroid)
            ('Latest release', () => _ReleasePanel(state: state, p: p)),
          (
            'Releases',
            () => isAndroid
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: UiSpace.lg,
                    children: [
                      _ReleasePanel(state: state, p: p),
                      _ReleasesTab(state: state, p: p),
                    ],
                  )
                : _ReleasesTab(state: state, p: p),
          ),
          (
            'Settings',
            () => _SettingsTab(state: state, p: p, onClose: onClose),
          ),
        ];
        return DefaultTabController(
          length: tabs.length,
          // Latest release, or on a phone the Releases tab it tops.
          initialIndex: 1,
          child: LayoutBuilder(
            builder: (context, box) {
              final gutter = max(
                UiSpace.xl,
                (box.maxWidth - _maxContentWidth) / 2,
              );
              return ListView(
                padding: EdgeInsets.fromLTRB(
                  gutter,
                  UiSpace.xl,
                  gutter,
                  UiSpace.xxl,
                ),
                children: [
                  _Header(
                    p,
                    showName: showName,
                    onClose: showClose ? onClose : null,
                  ),
                  const SizedBox(height: UiSpace.lg),
                  _StatusBox(state: state, p: p),
                  const SizedBox(height: UiSpace.md),
                  TabBar(
                    isScrollable: true,
                    tabAlignment: TabAlignment.start,
                    labelPadding: const EdgeInsets.symmetric(
                      horizontal: UiSpace.md,
                    ),
                    tabs: [for (final (label, _) in tabs) Tab(text: label)],
                  ),
                  const SizedBox(height: UiSpace.lg),
                  Builder(
                    builder: (context) {
                      final controller = DefaultTabController.of(context);
                      return ListenableBuilder(
                        listenable: controller,
                        builder: (context, _) => tabs[controller.index].$2(),
                      );
                    },
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }
}

class _Header extends StatelessWidget {
  const _Header(this.p, {this.showName = true, this.onClose});

  final Project p;
  final bool showName;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final muted = TextStyle(color: t.mutedForeground);
    final tags = p.topics;
    final onClose = this.onClose;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: UiSpace.sm,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (showName)
                    Text(
                      p.name,
                      style: TextStyle(
                        fontSize: 22,
                        height: 1.2,
                        fontWeight: FontWeight.w700,
                        color: t.foreground,
                      ),
                    ),
                  Wrap(
                    spacing: UiSpace.md,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(ownerLine(p), style: muted),
                      StarCount(p.stars, style: muted),
                    ],
                  ),
                ],
              ),
            ),
            if (onClose != null)
              OutlinedButton(onPressed: onClose, child: const Text('Close')),
          ],
        ),
        if (p.description case final d?) ...[
          const SizedBox(height: UiSpace.md),
          Text(d),
        ],
        if (tags.isNotEmpty) ...[
          const SizedBox(height: UiSpace.sm),
          Wrap(
            spacing: UiSpace.xs,
            runSpacing: UiSpace.xs,
            children: [for (final x in tags) StatusChip(x, t.mutedForeground)],
          ),
        ],
        TextButton(
          style: TextButton.styleFrom(
            padding: EdgeInsets.zero,
            foregroundColor: t.accent,
          ),
          onPressed: () => openLink(context, repoUrl(p)),
          child: Text('Open on ${hostLabel(p)}'),
        ),
      ],
    );
  }
}
