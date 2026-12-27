import 'package:flutter/material.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/notifications.dart';
import '../theme/ui_tokens.dart';
import 'github_code_dialog.dart';
import 'project_actions.dart' show confirmDestructive, openLink;
import 'setting_rows.dart';
import 'status.dart';

const _tokenPages = {
  Host.github: 'https://github.com/settings/personal-access-tokens/new',
  Host.gitlab:
      'https://gitlab.com/-/user_settings/personal_access_tokens'
      '?name=Repo%20Updater&scopes=read_api',
  Host.codeberg: 'https://codeberg.org/user/settings/applications',
};

const _uses = {
  Host.github:
      'Needed to import your star lists and to check hundreds of projects '
      'without hitting limits. Public repositories need no permission ticked; '
      'for private ones tick Contents, read-only.',
  Host.gitlab:
      'Lets the app check private projects on GitLab. Tick the read_api '
      'scope.',
  Host.codeberg:
      'Lets the app check private repositories on Codeberg. Give it the '
      'read:repository and read:user scopes.',
};

/// Settings > Accounts.
class AccountsSection extends StatelessWidget {
  const AccountsSection({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: UiSpace.sm,
      children: [
        for (final host in state.accounts.expired)
          ExpiredAccountBanner(state: state, host: host),
        SettingsCard(
          children: [
            // No sign-in for self-hosted servers yet.
            for (final host in Host.values.where((h) => h != Host.forgejo))
              _AccountRow(state: state, host: host),
          ],
        ),
        Text(
          'Stored securely on this device only.',
          style: TextStyle(color: context.ui.mutedForeground),
        ),
      ],
    );
  }
}

class _AccountRow extends StatelessWidget {
  const _AccountRow({required this.state, required this.host});

  final AppState state;
  final Host host;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final account = state.accounts.of(host);
    final expired = state.accounts.tokenExpired(host);
    final limitReset = host == Host.github && account == null
        ? state.githubRateLimit?.resetAt?.toLocal()
        : null;
    void connect() => showConnectDialog(context, state, host);
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: UiSpace.xs,
      children: [
        Text(hostName(host), style: t.label),
        Text(
          account == null
              ? 'Not connected'
              : '@${account.login}, token ${expired ? 'expired' : 'ok'}',
          style: expired ? t.caption.copyWith(color: t.error) : t.caption,
        ),
        if (limitReset != null)
          Text(
            "Anonymous: GitHub's limit of 60 requests an hour is used up. "
            'Resets at ${TimeOfDay.fromDateTime(limitReset).format(context)}.',
            style: t.caption,
          ),
      ],
    );
    final buttons = Wrap(
      spacing: UiSpace.sm,
      runSpacing: UiSpace.sm,
      children: [
        if (limitReset != null)
          FilledButton(onPressed: connect, child: const Text('Connect'))
        else if (account == null || expired)
          OutlinedButton(
            onPressed: connect,
            child: Text(account == null ? 'Connect' : 'Reconnect'),
          ),
        if (account != null)
          OutlinedButton(
            onPressed: () => _disconnect(context),
            child: const Text('Disconnect'),
          ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: UiSpace.lg,
        vertical: UiSpace.md,
      ),
      child: LayoutBuilder(
        builder: (context, box) => box.maxWidth < UiBreak.stackRow
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: UiSpace.sm,
                children: [text, buttons],
              )
            : Row(
                spacing: UiSpace.sm,
                children: [
                  Expanded(child: text),
                  buttons,
                ],
              ),
      ),
    );
  }

  Future<void> _disconnect(BuildContext context) async {
    final ok = await confirmDestructive(
      context,
      title: 'Disconnect ${hostName(host)}?',
      body: 'The token is removed from this device. $signedOutNote',
      action: 'Disconnect',
    );
    if (ok) await state.accounts.disconnect(host);
  }
}

/// Says a saved token stopped working, on the Library and in Settings.
class ExpiredAccountBanner extends StatelessWidget {
  const ExpiredAccountBanner({
    super.key,
    required this.state,
    required this.host,
  });

  final AppState state;
  final Host host;

  @override
  Widget build(BuildContext context) => InfoBanner(
    text: '${hostName(host)} token expired. Checks continue signed out.',
    color: context.ui.error,
    action: TextButton(
      onPressed: () => showConnectDialog(context, state, host),
      child: const Text('Reconnect'),
    ),
  );
}

/// Connects [host]: GitHub with a code where the app can, else with a token.
Future<void> showConnectDialog(
  BuildContext context,
  AppState state,
  Host host,
) async {
  final signIn = state.githubSignIn;
  if (host == Host.github && signIn != null) {
    final wantsToken = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      // A phone's fills the screen, behind the status bar too.
      useSafeArea: context.layout != UiLayout.phone,
      builder: (_) => GitHubCodeDialog(state: state, signIn: signIn),
    );
    if (wantsToken != true || !context.mounted) return;
  }
  await showDialog<void>(
    context: context,
    builder: (_) => _ConnectDialog(state: state, host: host),
  );
}

class _ConnectDialog extends StatefulWidget {
  const _ConnectDialog({required this.state, required this.host});

  final AppState state;
  final Host host;

  @override
  State<_ConnectDialog> createState() => _ConnectDialogState();
}

class _ConnectDialogState extends State<_ConnectDialog> {
  final _token = TextEditingController();
  bool _busy = false;
  bool _shown = false;
  String? _error;

  @override
  void dispose() {
    _token.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final token = _token.text.trim();
    if (_busy || token.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await widget.state.accounts.connect(widget.host, token);
    if (!mounted) return;
    if (error == null) {
      Navigator.pop(context);
    } else {
      setState(() {
        _busy = false;
        _error = error;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final host = widget.host;
    // A check under way would still save the token after a cancel.
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        // Above a phone's keyboard there is no room for all of it.
        scrollable: true,
        title: Text('Connect ${hostName(host)}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: UiSpace.md,
          children: [
            Text(
              '${_uses[host]} It needs only read-only access, and is stored '
              'securely on this device only.',
            ),
            OutlinedButton(
              onPressed: () => openLink(context, _tokenPages[host]!),
              child: const Text('Create token'),
            ),
            TextField(
              controller: _token,
              autofocus: true,
              obscureText: !_shown,
              autocorrect: false,
              enableSuggestions: false,
              enabled: !_busy,
              decoration: InputDecoration(
                labelText: 'Token',
                errorText: _error,
                errorMaxLines: 3,
                suffixIcon: IconButton(
                  tooltip: _shown ? 'Hide token' : 'Show token',
                  icon: Icon(
                    _shown ? Icons.visibility_off : Icons.visibility,
                    size: UiSize.icon,
                  ),
                  onPressed: () => setState(() => _shown = !_shown),
                ),
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _connect(),
            ),
          ],
        ),
        actions: [
          OutlinedButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: _busy || _token.text.trim().isEmpty ? null : _connect,
            child: Text(_busy ? 'Checking...' : 'Connect'),
          ),
        ],
      ),
    );
  }
}
