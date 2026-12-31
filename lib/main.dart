import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:window_manager/window_manager.dart';
import 'package:workmanager/workmanager.dart';

import 'models/project.dart';
import 'screens/app_shell.dart';
import 'services/accounts.dart';
import 'services/app_state.dart';
import 'services/background.dart';
import 'services/device.dart';
import 'services/github_sign_in.dart';
import 'services/hosts.dart';
import 'services/installer.dart' show androidInstaller;
import 'services/library_store.dart';
import 'services/library_turn.dart';
import 'services/quick_finds.dart';
import 'services/self_update.dart';
import 'services/settings.dart';
import 'services/system_notifications.dart';
import 'services/update_checker.dart';
import 'theme/app_theme.dart';
import 'theme/ui_tokens.dart';

/// Android's periodic task. It runs in its own isolate, with no screens.
@pragma('vm:entry-point')
void backgroundCheck() {
  Workmanager().executeTask((_, _) async {
    // While the app's screens exist, the checking is theirs.
    final turn = await LibraryTurn.take();
    if (turn == null) return true;
    try {
      final notifications = SystemNotifications();
      final state = await _loadState(notifications, turn: turn);
      await notifications.init(state.handleNote);
      await state.autoCheck();
      // Android gives the task ten minutes. What it fetched installs in them.
      await state.settle(const Duration(minutes: 8));
    } on Object catch (e, stack) {
      // No check without notifications: it would count what it found as told.
      debugPrint('The background check stopped: $e\n$stack');
    } finally {
      turn.end();
    }
    return true;
  });
}

Future<AppState> _loadState(
  SystemNotifications notifications, {
  LibraryTurn? turn,
  void Function(Settings)? onSettings,
  bool desktop = false,
}) async {
  final library = await findLibrary(turn: turn);
  final client = http.Client();
  late final AppState state;
  state = AppState(
    notify: notifications.show,
    unnotify: notifications.cancelUpdate,
    notificationsAllowed: notifications.allowed,
    // Asked once, in setup; the others show notifications without asking.
    askNotifications: isAndroid || Platform.isMacOS
        ? notifications.requestPermission
        : null,
    isMetered: () async => (await Connectivity().checkConnectivity()).contains(
      ConnectivityResult.mobile,
    ),
    // Signed in like the library's checks, for the higher rate limit.
    fetchSelf: () =>
        state.checkerFor(state.settings).hosts[Host.github]!.fetch(selfRepo),
    fetchQuickFinds: () => loadQuickFinds(client, rootBundle),
    background: turn != null,
    takeShared: isAndroid && turn == null
        ? () => androidInstaller.invokeMethod<String>('takeShared')
        : null,
    onSettings: onSettings,
    loginItemOn: desktop ? loginItemOn : null,
    setLoginItem: desktop ? setLoginItem : null,
    store: library.store,
    libraryLost: library.store == null,
    readCliToken: readGhToken,
    accountStore: const AccountStore(),
    checkToken: (host, token) => checkToken(client, host, token),
    githubSignIn: GitHubSignIn(client, githubClientId),
    defaultDownloadRoot: library.downloads,
    checkerFor: (s) => UpdateChecker(
      hosts: {
        Host.github: GitHubApi(
          client,
          token: state.accounts.tokenFor(Host.github),
          source: s.githubSource,
          onTokenRejected: () => state.accounts.tokenRejected(Host.github),
          onAccountRejected: (t) =>
              state.accounts.accountRejected(Host.github, t),
        ),
        Host.gitlab: GitLabApi(
          client,
          token: state.accounts.tokenFor(Host.gitlab),
          onAccountRejected: (t) =>
              state.accounts.accountRejected(Host.gitlab, t),
        ),
        Host.codeberg: ForgejoApi(
          client,
          token: state.accounts.tokenFor(Host.codeberg),
          onAccountRejected: (t) =>
              state.accounts.accountRejected(Host.codeberg, t),
        ),
        // No token: one client serves every self-hosted server.
        Host.forgejo: ForgejoApi(client),
      },
      clock: DateTime.now,
      window: s.window,
      includePrereleases: s.includePrereleases,
      hasFile: state.hasFileFor,
    ),
  );
  await state.load();
  return state;
}

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (isAndroid) {
    // Before the library is read below, or a save by the background check
    // could be missed and then overwritten.
    await claimLibrary();
    // Behind the system bars; the screens' SafeAreas keep content clear of them.
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }
  LicenseRegistry.addLicense(() async* {
    for (final font in ['FiraSans', 'FiraCode']) {
      yield LicenseEntryWithLineBreaks([
        font,
      ], await rootBundle.loadString('assets/fonts/OFL-$font.txt'));
    }
  });
  final desktop = Platform.isWindows || Platform.isLinux || Platform.isMacOS;
  if (desktop && !await claimInstance(() => unawaited(showWindow()))) exit(0);
  if (desktop) await windowManager.ensureInitialized();

  AppState? opened;
  PlatformDispatcher.instance.onError = (error, stack) {
    debugPrint('$error\n$stack');
    opened?.report();
    return true;
  };
  final notifications = SystemNotifications();
  final schedule = AndroidSchedule();
  final state = opened = await _loadState(
    notifications,
    desktop: desktop,
    onSettings: isAndroid
        ? (s) => unawaited(schedule.apply(s).catchError((Object _) {}))
        : null,
  );
  try {
    await notifications.init(state.handleNote);
  } on Object {
    // Optional: the app works without them, and sending fails quietly.
  }
  final hidden = args.contains(hiddenFlag);
  if (desktop) await restoreWindow(state.settings, hidden: hidden);
  runApp(RepoUpdaterApp(state: state));
  unawaited(state.refreshCliStatus());
  unawaited(state.checkAppUpdate());
  Connectivity().onConnectivityChanged.listen((network) {
    if (!network.contains(ConnectivityResult.none)) state.backOnline();
  }, onError: (Object _) {});
  unawaited(_startNotifications(state, notifications));
  if (desktop) {
    try {
      await DesktopShell(state).start(hidden: hidden);
    } on Object {
      // No tray on this desktop: the window just closes as usual.
      await showWindow();
    }
  }
  if (isAndroid) {
    try {
      await Workmanager().initialize(backgroundCheck);
      await schedule.apply(state.settings);
    } on Object {
      // Checks still run while the app is open.
    }
  }
  unawaited(state.mendApps());
  unawaited(state.clearOrphans());
  unawaited(state.checkDownloads());
  // Catch-up check on launch, only once a full interval has passed.
  if (state.checkIsDue(state.clock())) {
    unawaited(state.autoCheck());
  } else {
    // Background checks leave their downloads for now.
    if (isAndroid) unawaited(state.runAutomatic());
    unawaited(state.checkMissing());
  }
}

Future<void> _startNotifications(
  AppState state,
  SystemNotifications notifications,
) async {
  state.startTimers();
  await WidgetsBinding.instance.endOfFrame;
  try {
    final launch = await notifications.launchedBy();
    if (launch != null) state.handleNote(launch.$1, launch.$2, launch.$3);
    await state.refreshNotificationStatus();
  } on Object {
    // Nothing here is worth stopping the app for.
  }
}

class RepoUpdaterApp extends StatelessWidget {
  const RepoUpdaterApp({super.key, required this.state});

  final AppState state;

  static final _light = buildTheme(UiTokens.light, Brightness.light);
  static final _dark = buildTheme(UiTokens.oled, Brightness.dark);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, shell) {
        final dark = state.settings.darkTheme;
        final icons = dark ? Brightness.light : Brightness.dark;
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            systemNavigationBarColor: Colors.transparent,
            // Without this, 3-button navigation keeps a scrim of its own.
            systemNavigationBarContrastEnforced: false,
            statusBarIconBrightness: icons,
            systemNavigationBarIconBrightness: icons,
          ),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            title: 'Repo Updater',
            theme: _light,
            darkTheme: _dark,
            themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            home: shell,
          ),
        );
      },
      child: AppShell(state: state),
    );
  }
}
