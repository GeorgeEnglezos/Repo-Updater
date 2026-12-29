import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/installer.dart';
import '../services/links.dart';
import '../theme/ui_tokens.dart';
import 'copy_details.dart';
import 'segments.dart';
import 'setting_rows.dart';

/// Why auto-install stopped to ask.
const onceNote =
    "Auto-install needs your answer. You'll only be asked this once.";

/// An installer with no silent mode can't be run without its window.
const windowNote =
    'This installer opens its own window, so it needs you every time. '
    'Auto-install turns off after this.';

/// What Auto-install can do on a phone: Android decides, update by update.
const androidAutoNote =
    'Updates on its own on Android 14 and later, for apps Repo Updater '
    'installed, while the app is not in use. Other updates wait for you.';

/// Why an app with Auto-install on is still asked about.
const androidOnceNote =
    'Android asks about this one. Once Repo Updater has installed it, later '
    'updates can go in without asking.';

/// Nothing runs until this is confirmed.
Future<void> showInstallDialog(
  BuildContext context,
  AppState state,
  Project p,
) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => InstallDialog(state: state, project: p),
  );
  // Back and Esc close it without going through its buttons.
  state.installs.leave(p.id);
}

class InstallDialog extends StatefulWidget {
  const InstallDialog({super.key, required this.state, required this.project});

  final AppState state;
  final Project project;

  @override
  State<InstallDialog> createState() => _InstallDialogState();
}

class _InstallDialogState extends State<InstallDialog> {
  Inspection? _inspection;
  InstallFailure? _unreadable;
  Checksum? _checksum;
  AppKind? _kind;
  String? _executable;
  bool _putsBack = false;
  late bool _desktop =
      widget.project.app?.desktop ?? widget.state.settings.desktopShortcut;
  bool _silent = false;
  bool _folderFailed = false;

  Project get _p => widget.project;
  String get _file => _p.downloadedFile ?? '';

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final state = widget.state;
    try {
      final inspection = await state.installs.inspect(_file);
      final names = inspection.executables;
      final remembered = _p.app?.executable;
      final known = remembered == null
          ? null
          : names
                .where((n) => remembered.replaceAll(r'\', '/').endsWith(n))
                .firstOrNull;
      final putsBack = await state.putsBack(_p);
      if (!mounted) return;
      setState(() {
        _putsBack = putsBack;
        _inspection = inspection;
        _kind = inspection.kind ?? _p.app?.kind;
        _executable = known ?? guessExecutable(names, _p.name);
      });
      final checksum = await state.checksumOf(_p);
      if (mounted) setState(() => _checksum = checksum);
    } on Object catch (e) {
      if (!mounted) return;
      setState(
        () => _unreadable = e is InstallFailure
            ? e
            : InstallFailure(
                "Repo Updater couldn't check this file.",
                'Try again, or open the download folder and install it by '
                    'hand.',
                details: '$e',
              ),
      );
    }
  }

  void _reload() {
    setState(() {
      _inspection = null;
      _checksum = null;
      _unreadable = null;
    });
    unawaited(_load());
  }

  bool get _apk => _inspection?.type == InstallerType.apk;

  bool get _needsWindow =>
      _kind == AppKind.installer &&
      !_apk &&
      !(_inspection?.canRunSilently ?? true);

  bool get _ready {
    final inspection = _inspection;
    // Nothing runs before the file has been compared with the host's.
    if (inspection == null || _kind == null || _checksum == null) return false;
    return inspection.executables.isEmpty || _executable != null;
  }

  void _start() {
    final inspection = _inspection!;
    widget.state.install(
      _p,
      kind: _kind!,
      type: inspection.type,
      // A lone .exe has no list to choose from.
      executable: inspection.kind == null && _kind == AppKind.portable
          ? path.basename(_file)
          : _executable,
      desktop: _desktop,
      silent: _silent,
    );
  }

  void _close() {
    widget.state.installs.leave(_p.id);
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.state.installs,
    builder: (context, _) {
      final job = widget.state.installs.of(_p.id);
      final verb = _p.app == null ? 'Install' : 'Update';
      return AlertDialog(
        title: Text('$verb ${_p.name}'),
        content: SizedBox(
          width: UiSize.dialog,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: UiSpace.sm,
              children: job == null ? _form(context) : _progress(context, job),
            ),
          ),
        ),
        actions: job == null ? _formActions(verb) : _jobActions(job),
      );
    },
  );

  List<Widget> _form(BuildContext context) {
    final t = context.ui;
    final muted = TextStyle(color: t.mutedForeground);
    final tag = _p.downloadedTag ?? '';
    final installed = _p.installedVersion;
    final inspection = _inspection;
    final failure = _unreadable;
    if (failure != null) return _failureLines(context, failure);
    return [
      // Installing by hand still turns Auto-install off for a window
      // installer, so that warning shows even with Settings holding it.
      if (_p.autoInstall && (_needsWindow || widget.state.settings.autoInstall))
        Text(
          _needsWindow
              ? windowNote
              : _apk
              ? androidOnceNote
              : onceNote,
          style: TextStyle(color: t.accent),
        ),
      Text(installed == null ? tag : '$installed to $tag'),
      if (widget.state.installs.cpuWarning(_file) case final warning?)
        Text(warning, style: TextStyle(color: t.warning)),
      if (_p.isNewer(installed, tag))
        Text(
          'This is older than what you have.',
          style: TextStyle(color: t.warning),
        ),
      switch (_checksum) {
        null => Text('Checking the file...', style: muted),
        Checksum.matches => Text('Checksum verified', style: muted),
        Checksum.unknown => Text(
          'Not verified: the host lists no checksum',
          style: muted,
        ),
        Checksum.differs => Text(
          "This file doesn't match the host's checksum. It may be damaged or "
          'changed.',
          style: TextStyle(color: t.warning),
        ),
      },
      if (inspection == null)
        const LinearProgressIndicator()
      else ...[
        if (inspection.kind == null) ...[
          const Text('Installer or portable app?'),
          Segments<AppKind>(
            options: const {
              AppKind.installer: 'Installer',
              AppKind.portable: 'Portable app',
            },
            value: _kind,
            onChanged: (k) => setState(() => _kind = k),
          ),
          // Says why Install is off until one is chosen.
          if (_kind == null) Text('Pick one to continue.', style: muted),
        ],
        if (_kind == AppKind.portable) ..._portableOptions(context),
        if (_kind == AppKind.installer) ...[
          if (inspection.canRunSilently)
            CheckTile(
              title: const Text('Install silently'),
              subtitle: const Text(
                'Skips the installer window and its options.',
              ),
              value: _silent,
              onChanged: (v) => setState(() => _silent = v ?? false),
            ),
          Text(widget.state.installs.permissionNote, style: muted),
        ],
      ],
    ];
  }

  List<Widget> _portableOptions(BuildContext context) {
    final t = context.ui;
    final names = _inspection!.executables;
    final folder = path.join(widget.state.installFolderFor(_p), appFolder);
    final tag = _p.downloadedTag;
    return [
      Text(
        _putsBack
            ? 'Puts back the copy kept of $tag in $folder, with the saves and '
                  'settings from when you last used $tag. '
                  '${_p.installedVersion} is kept with its own.'
            : _p.app == null
            ? 'Unpacks to $folder'
            : 'Backs up, then updates $folder',
        style: TextStyle(color: t.mutedForeground),
      ),
      if (names.isNotEmpty) ...[
        const Text('Which program is the app?'),
        RadioGroup<String>(
          groupValue: _executable,
          onChanged: (v) => setState(() => _executable = v),
          child: Column(
            children: [
              for (final n in names)
                RadioListTile<String>(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: n,
                  title: Text(n, style: t.monoSmall),
                ),
            ],
          ),
        ),
      ],
      CheckTile(
        title: Text(widget.state.installs.menuShortcut),
        value: true,
        onChanged: null,
      ),
      CheckTile(
        title: const Text('Desktop shortcut'),
        value: _desktop,
        onChanged: (v) => setState(() => _desktop = v ?? false),
      ),
    ];
  }

  List<Widget> _formActions(String verb) => [
    OutlinedButton(
      onPressed: () => Navigator.pop(context),
      child: const Text('Cancel'),
    ),
    if (_unreadable case final failure?) ...[
      _openFolder,
      // Details mean an error got in the way. Without any, the file itself is
      // the reason, and reading it again changes nothing.
      if (failure.details.isNotEmpty) ...[
        CopyDetails(failure),
        OutlinedButton(onPressed: _reload, child: const Text('Retry')),
      ],
    ] else if (_checksum == Checksum.differs)
      OutlinedButton(
        style: context.ui.destructiveButton,
        onPressed: _ready ? _start : null,
        child: Text('$verb anyway'),
      )
    else
      FilledButton(onPressed: _ready ? _start : null, child: Text(verb)),
  ];

  Widget get _openFolder => OutlinedButton(
    onPressed: () async {
      final opened = await openFolder(path.dirname(_file));
      if (mounted) setState(() => _folderFailed = !opened);
    },
    child: const Text('Open download folder'),
  );

  List<Widget> _failureLines(BuildContext context, InstallFailure failure) => [
    Text(failure.reason, style: TextStyle(color: context.ui.error)),
    Text(failure.tryThis),
    if (_folderFailed)
      Text(
        "Couldn't open that folder.",
        style: TextStyle(color: context.ui.error),
      ),
  ];

  List<Widget> _progress(BuildContext context, InstallJob job) =>
      switch (job.status) {
        InstallStatus.queued => const [
          Text('Waiting for another install to finish.'),
          LinearProgressIndicator(),
        ],
        InstallStatus.running || InstallStatus.waiting => [
          Text('${job.step.isEmpty ? 'Starting' : job.step}...'),
          const LinearProgressIndicator(),
          const Text('You can close this. The install carries on.'),
        ],
        InstallStatus.unsure => const [
          Text("The installer finished, but the system doesn't list the app."),
          Text('Did it install?'),
        ],
        InstallStatus.done => [
          Text('Done. ${_p.name} is on version ${job.request.tag}.'),
          if (job.warning case final warning?)
            Text(warning, style: TextStyle(color: context.ui.warning)),
        ],
        InstallStatus.failed => _failureLines(context, job.failure!),
      };

  List<Widget> _jobActions(InstallJob job) {
    final id = _p.id;
    final installs = widget.state.installs;
    return switch (job.status) {
      InstallStatus.unsure => [
        OutlinedButton(
          onPressed: () => installs.answer(id, installed: false),
          child: const Text("It didn't install"),
        ),
        FilledButton(
          onPressed: () => installs.answer(id, installed: true),
          child: const Text('It installed'),
        ),
      ],
      InstallStatus.failed => [
        if (job.failure!.details.isNotEmpty) CopyDetails(job.failure!),
        _openFolder,
        OutlinedButton(onPressed: _close, child: const Text('Close')),
        FilledButton(
          onPressed: () => installs.dismiss(id),
          child: const Text('Retry'),
        ),
      ],
      _ => [FilledButton(onPressed: _close, child: const Text('Close'))],
    };
  }
}
