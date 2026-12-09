import 'package:flutter/material.dart';

import '../services/app_state.dart';
import '../services/build_info.dart';
import '../services/links.dart';
import '../services/self_update.dart';
import '../theme/ui_tokens.dart';
import 'status.dart';

final versionLabel = [
  'v $appVersion',
  if (buildNumber != null) '(build $buildNumber)',
  'developed by George Englezos',
].join(' ');

/// The app's version, with a chip above it when a newer release is out.
/// Listens itself: Settings isn't rebuilt when the state changes.
class AppVersion extends StatelessWidget {
  const AppVersion(this.state, {super.key});

  final AppState state;

  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: state, builder: _build);

  Widget _build(BuildContext context, Widget? _) {
    final update = state.appUpdate;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (update != null) ...[
          _UpdateChip(
            update.tag.startsWith('v') ? update.tag : 'v${update.tag}',
            releasePage(update),
          ),
          const SizedBox(height: UiSpace.xs),
        ],
        Text(
          versionLabel,
          style: TextStyle(fontSize: 12, color: context.ui.mutedForeground),
        ),
      ],
    );
  }
}

/// Opens the new release's page in the browser.
class _UpdateChip extends StatelessWidget {
  const _UpdateChip(this.version, this.url);

  final String version;
  final String url;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: 'Open the release page',
    child: Semantics(
      button: true,
      label: 'Repo Updater $version is available. Open the release page.',
      excludeSemantics: true,
      onTap: () => openWebLink(url),
      child: InkWell(
        key: const ValueKey('app-update'),
        borderRadius: BorderRadius.circular(UiRadius.control),
        onTap: () => openWebLink(url),
        child: StatusChip(
          '$version available',
          context.ui.accent,
          icon: Icons.open_in_new,
        ),
      ),
    ),
  );
}
