import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:ui' show Offset, Rect;

import 'package:launch_at_startup/launch_at_startup.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';
import 'package:workmanager/workmanager.dart';

import '../models/project.dart';
import 'app_state.dart';
import 'format.dart';
import 'notifications.dart';
import 'settings.dart';

/// Passed by the login item, so the app starts in the tray.
const hiddenFlag = '--hidden';

String get _user =>
    Platform.environment['USERNAME'] ?? Platform.environment['USER'] ?? '';

/// Named after the user: two signed-in users can land on one port, and the
/// other user's copy must not read as this one's.
String get _hello => 'repo-updater:$_user';

/// One port per user, since signed-in users share the loopback address.
int get _instancePort =>
    47000 + _user.codeUnits.fold(0, (a, c) => a * 31 + c) % 1000;

const _androidTask = 'repo-updater-check';

/// Holds a local port for as long as the app runs. False means another copy
/// has it: that copy was told to show itself, and this one should exit.
Future<bool> claimInstance(void Function() onRelaunch, {int? port}) async {
  final host = InternetAddress.loopbackIPv4;
  final at = port ?? _instancePort;
  try {
    final server = await ServerSocket.bind(host, at);
    server.listen((client) async {
      try {
        client.add(utf8.encode(_hello));
        await client.close();
      } on SocketException {
        // It hung up first. The window is still wanted.
      }
      onRelaunch();
    }, onError: (Object _) {});
    return true;
  } on SocketException {
    return !await _isOurApp(host, at);
  }
}

/// Some other program may hold the port, and that shouldn't stop the app.
Future<bool> _isOurApp(InternetAddress host, int port) async {
  try {
    final socket = await Socket.connect(host, port);
    try {
      final reply = await socket.first.timeout(const Duration(seconds: 1));
      return utf8.decode(reply, allowMalformed: true) == _hello;
    } finally {
      socket.destroy();
    }
  } on Object {
    return false;
  }
}

/// The window was maximized when last closed, but the app started in the tray.
/// Maximizing also shows a window, so it waits for the first [showWindow].
bool _maximizeOnShow = false;

/// Brings the window forward. Works before the tray is up.
Future<void> showWindow() async {
  await windowManager.show();
  if (_maximizeOnShow) {
    _maximizeOnShow = false;
    await windowManager.maximize();
  }
  await windowManager.focus();
}

/// Where the window was last closed, when that is still on a screen: its
/// title bar has to be within reach.
Rect? restoredBounds(List<double>? saved, List<Rect> screens) {
  if (saved == null || saved.length != 4) return null;
  final window = Rect.fromLTWH(saved[0], saved[1], saved[2], saved[3]);
  if (window.width < 400 || window.height < 400) return null;
  final title = Rect.fromLTWH(window.left, window.top, window.width, 32);
  final reachable = screens.any((screen) {
    final seen = screen.intersect(title);
    return seen.width >= 100 && seen.height >= 16;
  });
  return reachable ? window : null;
}

/// Puts the window back before it is first shown. Anything that goes wrong
/// leaves the default.
Future<void> restoreWindow(Settings saved, {required bool hidden}) async {
  try {
    if (saved.windowBounds != null) {
      final screens = [
        for (final d in await screenRetriever.getAllDisplays())
          (d.visiblePosition ?? Offset.zero) & (d.visibleSize ?? d.size),
      ];
      final bounds = restoredBounds(saved.windowBounds, screens);
      if (bounds != null) await windowManager.setBounds(bounds);
    }
    if (!saved.windowMaximized) return;
    if (hidden) {
      _maximizeOnShow = true;
    } else {
      await windowManager.maximize();
    }
  } on Object {
    // The default size and place.
  }
}

LaunchAtStartup get _loginItem => launchAtStartup
  ..setup(
    appName: 'Repo Updater',
    appPath: Platform.resolvedExecutable,
    args: const [hiddenFlag],
  );

/// Whether the system starts this copy of the app at sign-in.
Future<bool> loginItemOn() => _loginItem.isEnabled();

/// Starts the app in the tray at sign-in, or no longer. Answers what the system
/// does from now on, as the plugin's own answer is true whatever happened.
Future<bool> setLoginItem(bool on) async {
  await (on ? _loginItem.enable() : _loginItem.disable());
  return loginItemOn();
}

/// Keeps Android's schedule on what the settings say.
class AndroidSchedule {
  AndroidSchedule([this._register = _registerChecks]);

  final Future<void> Function(Settings) _register;

  /// What was asked for last. Null when Android didn't take it, so that the
  /// next change of any setting asks again.
  (Duration, bool)? _asked;

  Future<void> apply(Settings s) async {
    final wanted = (s.checkEvery, s.unmeteredOnly);
    if (_asked == wanted) return;
    _asked = wanted;
    try {
      await _register(s);
    } on Object {
      if (_asked == wanted) _asked = null;
      rethrow;
    }
  }
}

/// Asks Android to run checks. It may delay them to save battery.
Future<void> _registerChecks(Settings s) => Workmanager().registerPeriodicTask(
  _androidTask,
  _androidTask,
  frequency: s.checkEvery,
  constraints: Constraints(
    networkType: s.unmeteredOnly
        ? NetworkType.unmetered
        : NetworkType.connected,
  ),
  existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
);

String updatesLabel(int count) =>
    count == 0 ? 'No updates ready' : '${plural(count, 'update')} ready';

/// The tray icon's tooltip.
String trayTooltip(int updates, DateTime? checked, DateTime now) {
  final label = 'Repo Updater: ${updatesLabel(updates)}';
  if (checked == null) return label;
  return '$label, checked ${formatAgo(now.difference(checked))}';
}

/// The tray icon, its menu and what closing the window does.
class DesktopShell with WindowListener, TrayListener {
  DesktopShell(this.state);

  final AppState state;
  String _tooltip = '';
  String _menu = '';

  /// Throws where the desktop has no tray. The window then closes as usual,
  /// which beats hiding it with no way back.
  Future<void> start({required bool hidden}) async {
    await trayManager.setIcon(
      'assets/tray/tray.${Platform.isWindows ? 'ico' : 'png'}',
    );
    await _refresh();
    trayManager.addListener(this);
    windowManager.addListener(this);
    await windowManager.setPreventClose(true);
    state.hasTray = true;
    state.addListener(_refreshQuietly);
    state.noteOpens.listen((_) => unawaited(showWindow()));
    state.installReady.listen((_) => unawaited(showWindow()));
    // The tooltip says how long ago the last check was.
    Timer.periodic(const Duration(minutes: 1), (_) => _refreshQuietly());
    await state.refreshLaunchAtLogin();
    if (hidden) await windowManager.hide();
  }

  void _refreshQuietly() {
    unawaited(_refresh().catchError((Object _) {}));
  }

  Future<void> _refresh() async {
    final ready = state.search('', updatesOnly: true);
    final tooltip = trayTooltip(ready.length, state.lastChecked, state.clock());
    if (tooltip != _tooltip && !Platform.isLinux) {
      _tooltip = tooltip;
      await trayManager.setToolTip(tooltip);
    }
    final menu = _buildMenu(ready);
    final key =
        '${state.paused}${menu.items!.map((i) => '${i.key}${i.label}').join()}';
    if (key != _menu) {
      _menu = key;
      await trayManager.setContextMenu(menu);
    }
  }

  Menu _buildMenu(List<Project> ready) => Menu(
    items: [
      MenuItem(label: updatesLabel(ready.length), disabled: true),
      for (final p in ready.take(2))
        MenuItem(
          key: 'project:${p.id}',
          label: '${p.name}   ${p.latestRelease?.tag ?? ''}',
        ),
      if (ready.length > 2)
        MenuItem(key: 'updates', label: '${ready.length - 2} more'),
      MenuItem.separator(),
      MenuItem(key: 'check', label: 'Check now'),
      MenuItem.submenu(
        label: 'Pause checks',
        submenu: Menu(
          items: [
            for (final c in CheckPause.values.where((c) => c != CheckPause.off))
              MenuItem(key: 'pause:${c.name}', label: c.label),
            if (state.paused)
              MenuItem(key: 'pause:${CheckPause.off.name}', label: 'Resume'),
          ],
        ),
      ),
      MenuItem(key: 'open', label: 'Open Repo Updater'),
      MenuItem(key: 'settings', label: 'Settings'),
      MenuItem.separator(),
      MenuItem(label: 'Checks stop when you quit', disabled: true),
      MenuItem(key: 'quit', label: 'Quit'),
    ],
  );

  @override
  void onTrayIconMouseDown() => unawaited(showWindow());

  @override
  void onTrayIconRightMouseDown() => unawaited(
    // Without this, Windows leaves the menu open on an outside click.
    // ignore: deprecated_member_use
    trayManager.popUpContextMenu(bringAppToFront: true),
  );

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    // A project's id has colons of its own.
    final [kind, ...rest] = (menuItem.key ?? '').split(':');
    final value = rest.join(':');
    switch (kind) {
      case 'project':
        state.handleNote(NoteAction.open, value);
      case 'updates':
        state.handleNote(NoteAction.openUpdates, null);
      case 'check':
        unawaited(state.checkAll());
      case 'pause':
        state.pause(CheckPause.values.byName(value));
      case 'open':
        unawaited(showWindow());
      case 'settings':
        state.handleNote(NoteAction.openSettings, null);
      case 'quit':
        unawaited(_quit());
    }
  }

  @override
  void onWindowClose() {
    unawaited(state.settings.keepRunning == true ? _hide() : _quit());
  }

  Future<void> _hide() async {
    await _rememberWindow();
    await windowManager.hide();
  }

  /// A maximized window keeps the bounds saved before, for when it no longer
  /// is. A minimized one changes nothing.
  Future<void> _rememberWindow() async {
    try {
      if (await windowManager.isMinimized()) return;
      final maximized = _maximizeOnShow || await windowManager.isMaximized();
      final b = maximized ? null : await windowManager.getBounds();
      await state.updateSettings(
        state.settings.copyWith(
          windowBounds: b == null ? null : [b.left, b.top, b.width, b.height],
          windowMaximized: maximized,
        ),
      );
    } on Object {
      // Closing matters more than the window's place.
    }
  }

  bool _quitting = false;

  Future<void> _quit() async {
    // A second Quit while the question is up changes nothing.
    if (_quitting) return;
    _quitting = true;
    try {
      final ask = state.confirmQuit;
      if (state.working && ask != null) {
        await showWindow();
        if (!await ask()) return;
      }
      await _rememberWindow();
      await state.downloads.stopForQuit();
      await state.flush();
      await trayManager.destroy();
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
    } finally {
      _quitting = false;
    }
  }
}
