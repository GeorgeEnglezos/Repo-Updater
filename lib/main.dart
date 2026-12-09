import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';
import 'package:workmanager/workmanager.dart';

import 'models/project.dart';
import 'screens/app_shell.dart';
import 'services/accounts.dart';
import 'services/app_state.dart';
import 'services/background.dart';
import 'services/hosts.dart';
import 'services/library_store.dart';
import 'services/self_update.dart';
import 'services/settings.dart';
import 'services/system_notifications.dart';
import 'services/update_checker.dart';
import 'theme/app_theme.dart';
import 'theme/ui_tokens.dart';

/// Registered while the app's screens exist, so Android's background task
/// leaves the checking to them instead of saving over their library.
const _uiPort = 'repo-updater-ui';

const _androidDownloads = '/storage/emulated/0/Download/repo-updater';

/// Android's periodic task. It runs in its own isolate, with no screens.
@pragma('vm:entry-point')
void backgroundCheck() {
  Workmanager().executeTask((_, _) async {
    if (await _uiRunning()) return true;
    final notifications = SystemNotifications();
    final state = await _loadState(notifications, background: true);
    await notifications.init(state.handleNote);
    await state.autoCheck();
    return true;
  });
}

/// The name outlives a closed activity, so only an answer counts.
Future<bool> _uiRunning() async {
  final ui = IsolateNameServer.lookupPortByName(_uiPort);
  if (ui == null) return false;
  final reply = ReceivePort();
  ui.send(reply.sendPort);
  try {
    await reply.first.timeout(const Duration(seconds: 2));
    return true;
  } on TimeoutException {
    return false;
  } finally {
    reply.close();
  }
}

Future<AppState> _loadState(
  SystemNotifications notifications, {
  bool hasTray = false,
  bool background = false,
  void Function(Settings)? onSettings,
}) async {
  final dir = await getApplicationSupportDirectory();
  // Minimal Linux installs have no Documents folder to report.
  final documents = await getApplicationDocumentsDirectory().catchError(
    (Object _) => dir,
    test: (e) => e is MissingPlatformDirectoryException,
  );
  final defaultRoot = Platform.isAndroid
      ? _androidDownloads
      : p.join(documents.path, 'repo-updater');
  final legacy = File(p.join(dir.path, LibraryStore.fileName));
  // Android has no download folder to pick, and its shared Download folder
  // is no place for the library.
  final store = Platform.isAndroid
      ? LibraryStore(legacy)
      : await LibraryStore.inDownloadFolder(
          pointer: File(p.join(dir.path, 'library-folder.txt')),
          legacy: legacy,
          defaultRoot: defaultRoot,
        );
  final client = http.Client();
  late final AppState state;
  state = AppState(
    notify: notifications.show,
    unnotify: notifications.cancelUpdate,
    notificationsAllowed: notifications.allowed,
    // Asked once, in setup; the others show notifications without asking.
    askNotifications: Platform.isAndroid || Platform.isMacOS
        ? notifications.requestPermission
        : null,
    isMetered: () async => (await Connectivity().checkConnectivity()).contains(
      ConnectivityResult.mobile,
    ),
    // Signed in like the library's checks, for the higher rate limit.
    fetchSelf: () =>
        state.checkerFor(state.settings).hosts[Host.github]!.fetch(selfRepo),
    hasTray: hasTray,
    background: background,
    onSettings: onSettings,
    store: store,
    readCliToken: readGhToken,
    accountStore: const AccountStore(),
    checkToken: (host, token) => checkToken(client, host, token),
    defaultDownloadRoot: defaultRoot,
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
  // Behind the system bars; the screens' SafeAreas keep content clear of them.
  if (Platform.isAndroid) {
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
  DesktopShell? shell;
  if (desktop && !await claimInstance(() => unawaited(showWindow()))) exit(0);
  if (desktop) await windowManager.ensureInitialized();

  final notifications = SystemNotifications();
  var scheduled = (Duration.zero, false);
  Future<void> applySettings(Settings s) async {
    await shell?.applySettings(s);
    if (!Platform.isAndroid || scheduled == (s.checkEvery, s.unmeteredOnly)) {
      return;
    }
    scheduled = (s.checkEvery, s.unmeteredOnly);
    await scheduleAndroidChecks(s);
  }

  final state = await _loadState(
    notifications,
    hasTray: desktop,
    onSettings: (s) => unawaited(applySettings(s).catchError((Object _) {})),
  );
  PlatformDispatcher.instance.onError = (error, stack) {
    debugPrint('$error\n$stack');
    state.report(error);
    return true;
  };
  try {
    await notifications.init(state.handleNote);
  } on Object {
    // Optional: the app works without them, and sending fails quietly.
  }
  if (desktop) await restoreWindow(state.settings.windowBounds);
  runApp(RepoUpdaterApp(state: state));
  unawaited(state.refreshCliStatus());
  unawaited(state.checkAppUpdate());
  Connectivity().onConnectivityChanged.listen((network) {
    if (!network.contains(ConnectivityResult.none)) state.backOnline();
  }, onError: (Object _) {});
  unawaited(_startNotifications(state, notifications));
  if (desktop) {
    shell = DesktopShell(state);
    try {
      await shell.start(hidden: args.contains(hiddenFlag));
    } on Object {
      // No tray on this desktop: the window just closes as usual.
      await showWindow();
    }
  }
  if (Platform.isAndroid) {
    final port = ReceivePort()
      ..listen((reply) => (reply as SendPort).send(true));
    IsolateNameServer.removePortNameMapping(_uiPort);
    IsolateNameServer.registerPortWithName(port.sendPort, _uiPort);
    try {
      await Workmanager().initialize(backgroundCheck);
      await applySettings(state.settings);
    } on Object {
      // Checks still run while the app is open.
    }
  }
  unawaited(state.checkDownloads());
  // Catch-up check on launch, only once a full interval has passed.
  if (state.checkIsDue(state.clock())) {
    unawaited(state.autoCheck());
  } else {
    // Background checks leave their downloads for now.
    if (Platform.isAndroid) unawaited(state.runAutomatic());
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
