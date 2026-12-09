import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/installer.dart';
import '../services/links.dart';
import '../theme/ui_tokens.dart';
import 'project_actions.dart' show destructiveStyle;
import 'segments.dart';
import 'setting_rows.dart';

/// Why auto-install stopped to ask.
const onceNote =
    "Auto-install needs your answer. You'll only be asked this once.";

/// An installer with no silent mode can't be run without its window.
const windowNote =
    'This installer opens its own window, so it needs you every time. '
    'Auto-install turns off after this.';

/// Nothing runs until this is confirmed.
Future<void> showInstallSheet(
  BuildContext context,
  AppState state,
  Project p,
) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => InstallSheet(state: state, project: p),
  );
  // Back and Esc close it without going through its buttons.
  state.installs.leave(p.id);
}

class InstallSheet extends StatefulWidget {
  const InstallSheet({super.key, required this.state, required this.project});

  final AppState state;
  final Project project;

  @override
  State<InstallSheet> createState() => _InstallSheetState();
}

class _InstallSheetState extends State<InstallSheet> {
  Inspection? _inspection;
  InstallFailure? _unreadable;
  Checksum? _checksum;
  AppKind? _kind;
  String? _executable;
  late bool _desktop =
      widget.project.app?.desktop ?? widget.state.settings.desktopShortcut;
  bool _silent = false;
  bool _copied = false;
  bool _folderFailed = false;

  Project get _p => widget.project;
  String get _file => _p.downloadedFile ?? '';

  @override
  void initState() {
    super.initState();
    _load();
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
      if (!mounted) return;
      setState(() {
        _inspection = inspection;
        _kind = inspection.kind ?? _p.app?.kind;
        _executable = known ?? guessExecutable(names, _p.name);
      });
      final checksum = await state.checksumOf(_p);
      if (mounted) setState(() => _checksum = checksum);
    } on InstallFailure catch (e) {
      if (mounted) setState(() => _unreadable = e);
    }
  }

  bool get _needsWindow =>
      _kind == AppKind.installer && !(_inspection?.canRunSilently ?? true);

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
      // A lone program has no list to choose from.
      executable: inspection.executables.isEmpty && _kind == AppKind.portable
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
          width: 460,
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
          _needsWindow ? windowNote : onceNote,
          style: TextStyle(color: t.success),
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
        null => Text('Checking the file', style: muted),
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
    return [
      Text(
        _p.app == null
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
                  title: Text(
                    n,
                    style: const TextStyle(
                      fontFamily: UiFont.mono,
                      fontSize: 13,
                    ),
                  ),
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
      if (failure.details.isNotEmpty) _copyDetails(failure),
      _openFolder,
    ] else if (_checksum == Checksum.differs)
      OutlinedButton(
        style: destructiveStyle(context.ui),
        onPressed: _ready ? _start : null,
        child: Text('$verb anyway'),
      )
    else
      FilledButton(onPressed: _ready ? _start : null, child: Text(verb)),
  ];

  Widget _copyDetails(InstallFailure failure) => OutlinedButton(
    onPressed: () async {
      await Clipboard.setData(ClipboardData(text: '$failure'));
      if (mounted) setState(() => _copied = true);
    },
    child: Text(_copied ? 'Copied' : 'Copy details'),
  );

  Widget get _openFolder => OutlinedButton(
    onPressed: () async {
      final opened = await openFolder(path.dirname(_file));
      if (mounted) setState(() => _folderFailed = !opened);
    },
    child: Text(
      _folderFailed ? "Couldn't open that folder" : 'Open download folder',
    ),
  );

  List<Widget> _failureLines(BuildContext context, InstallFailure failure) => [
    Text(failure.reason, style: TextStyle(color: context.ui.error)),
    Text(failure.tryThis),
  ];

  List<Widget> _progress(BuildContext context, InstallJob job) =>
      switch (job.status) {
        InstallStatus.queued => const [
          Text('Waiting for another install to finish.'),
          LinearProgressIndicator(),
        ],
        InstallStatus.running || InstallStatus.waiting => [
          Text(job.step.isEmpty ? 'Starting' : job.step),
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
    final close = FilledButton(onPressed: _close, child: const Text('Close'));
    return switch (job.status) {
      InstallStatus.unsure => [
        OutlinedButton(
          onPressed: () => installs.answer(id, installed: false),
          child: const Text('No'),
        ),
        FilledButton(
          onPressed: () => installs.answer(id, installed: true),
          child: const Text('Yes'),
        ),
      ],
      InstallStatus.failed => [
        if (job.failure!.details.isNotEmpty) _copyDetails(job.failure!),
        _openFolder,
        OutlinedButton(
          onPressed: () => installs.dismiss(id),
          child: const Text('Try again'),
        ),
        close,
      ],
      _ => [close],
    };
  }
}
