import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/github_sign_in.dart';
import '../theme/ui_tokens.dart';
import 'project_actions.dart' show openLink;
import 'status.dart';

/// Connects GitHub with a short code the user enters on its site. Answers
/// true when the user would rather paste a token.
class GitHubCodeDialog extends StatefulWidget {
  const GitHubCodeDialog({
    super.key,
    required this.state,
    required this.signIn,
  });

  final AppState state;
  final GitHubSignIn signIn;

  @override
  State<GitHubCodeDialog> createState() => _GitHubCodeDialogState();
}

class _GitHubCodeDialogState extends State<GitHubCodeDialog> {
  SignInCode? _code;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  /// GitHub approved, and the account is being saved: too late to go back.
  bool _connecting = false;

  /// This dialog's own route: another dialog may be on top of it by the time
  /// the user approves.
  late final _route = ModalRoute.of(context);

  bool get _open => mounted && (_route?.isActive ?? false);

  /// Gets a code and waits until it is approved, which closes the dialog.
  Future<void> _run() async {
    setState(() => _error = null);
    try {
      final code = await widget.signIn.start();
      if (!_open) return;
      setState(() => _code = code);
      final token = await widget.signIn.waitForToken(
        code,
        cancelled: () => !_open,
      );
      if (token == null || !_open) return;
      setState(() => _connecting = true);
      final error = await widget.state.accounts.connect(Host.github, token);
      if (error != null) throw SignInFailure(error);
      if (mounted) Navigator.of(context).removeRoute(_route!);
    } on SignInFailure catch (e) {
      if (!_open) return;
      setState(() {
        _error = e.message;
        _code = null;
        _connecting = false;
      });
    }
  }

  Future<void> _copyAndOpen(SignInCode code) async {
    await Clipboard.setData(ClipboardData(text: code.userCode));
    if (mounted) await openLink(context, code.page);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final code = _code;
    final error = _error;
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: UiSpace.lg,
      children: [
        if (error != null) ...[
          Semantics(
            liveRegion: true,
            child: Text(error, style: TextStyle(color: t.error)),
          ),
          FilledButton(onPressed: _run, child: const Text('Get a new code')),
        ] else ...[
          const Text(
            'Connecting lets Repo Updater check more projects per hour and '
            'import your stars. Paste this code on GitHub, then approve.',
          ),
          Container(
            padding: const EdgeInsets.symmetric(vertical: UiSpace.xl),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: t.muted,
              borderRadius: BorderRadius.circular(UiRadius.phoneCard),
            ),
            child: ExcludeSemantics(
              excluding: code == null,
              child: FittedBox(
                child: SelectableText(
                  code?.userCode ?? '····-····',
                  style: t.headline.copyWith(fontFamily: t.mono.fontFamily),
                ),
              ),
            ),
          ),
          FilledButton(
            onPressed: code == null || _connecting
                ? null
                : () => _copyAndOpen(code),
            child: const Text('Copy code and open GitHub'),
          ),
          Row(
            spacing: UiSpace.sm,
            children: [
              const BusySpinner(),
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    code == null
                        ? 'Getting a code...'
                        : _connecting
                        ? 'Approved. Connecting...'
                        : 'Waiting for your approval on GitHub...',
                    style: t.caption,
                  ),
                ),
              ),
            ],
          ),
        ],
        Container(
          padding: const EdgeInsets.all(UiSpace.md),
          decoration: BoxDecoration(
            border: Border.all(color: t.border),
            borderRadius: BorderRadius.circular(UiRadius.phoneCard),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Repo Updater can only read public info', style: t.label),
              Text(
                "It can't see your private projects or change anything on "
                'GitHub. Your sign-in is saved only on this device.',
                style: t.caption,
              ),
            ],
          ),
        ),
      ],
    );
    const title = 'Connect GitHub';
    final useToken = TextButton(
      onPressed: _connecting ? null : () => Navigator.pop(context, true),
      child: const Text('Need private projects? Use a token'),
    );
    return PopScope(
      canPop: !_connecting,
      child: context.layout == UiLayout.phone
          ? Dialog.fullscreen(
              child: Scaffold(
                appBar: AppBar(title: Text(title, style: t.pageTitle)),
                body: SafeArea(
                  child: Column(
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(UiSpace.lg),
                          child: body,
                        ),
                      ),
                      useToken,
                      const SizedBox(height: UiSpace.lg),
                    ],
                  ),
                ),
              ),
            )
          : AlertDialog(
              scrollable: true,
              title: const Text(title),
              content: SizedBox(width: UiSize.dialog, child: body),
              actions: [
                useToken,
                OutlinedButton(
                  onPressed: _connecting ? null : () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
              ],
            ),
    );
  }
}
