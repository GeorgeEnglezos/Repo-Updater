import 'dart:io' show Platform;

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:win32_registry/win32_registry.dart';

import 'notifications.dart';
import 'settings.dart' show NoteChannel;

const _aumid = 'RepoUpdater.RepoUpdater';
const _windowsKeys = r'Software\Microsoft\Windows\CurrentVersion';

/// Whether Windows lets this app's notes through: Settings keeps a switch for
/// the app and one for every app, as values under HKCU that are missing
/// until first turned off. [dword] reads one, or null.
bool windowsAllows(int? Function(String path, String name) dword) =>
    dword('$_windowsKeys\\Notifications\\Settings\\$_aumid', 'Enabled') != 0 &&
    dword('$_windowsKeys\\PushNotifications', 'ToastEnabled') != 0;

int? _readDword(String path, String name) {
  try {
    final key = Registry.openPath(RegistryHive.currentUser, path: path);
    try {
      return key.getIntValue(name);
    } finally {
      key.close();
    }
  } on Exception {
    // The app's key appears with its first note.
    return null;
  }
}

/// macOS only shows buttons from a category declared up front, so every set
/// of actions the note builders can produce is listed here.
const _actionSets = [
  [NoteAction.open],
  [NoteAction.skip, NoteAction.open],
  [NoteAction.download, NoteAction.skip, NoteAction.open],
  [NoteAction.openUpdates],
  [NoteAction.openUpdates, NoteAction.updateInstalled],
  [NoteAction.openFolder],
  [NoteAction.install, NoteAction.openFolder],
  [NoteAction.details],
  [NoteAction.retry, NoteAction.details],
  [NoteAction.fixSettings],
];

String _category(List<NoteAction> actions) =>
    actions.map((a) => a.name).join('-');

/// Reads a tap. The body tap carries no action: a note about one project
/// opens it, any other opens the inbox. The payload is `projectId|tag`.
/// Windows reports a button's arguments as both [actionId] and [payload], so
/// its buttons put `action|` in front.
(NoteAction, String?, String?) readTap(String? actionId, String? payload) {
  final actions = NoteAction.values.asNameMap();
  final parts = (payload ?? '').split('|');
  final name = actions.containsKey(parts.first) ? parts.removeAt(0) : actionId;
  final id = parts.first;
  final tag = parts.skip(1).join('|');
  return (
    actions[name] ?? (id.isEmpty ? NoteAction.openUpdates : NoteAction.open),
    id.isEmpty ? null : id,
    tag.isEmpty ? null : tag,
  );
}

/// A project's update note keeps one id, so a newer one replaces it and it
/// can be taken back later, even by another run. FNV-1a in 31 bits, since
/// `hashCode` may differ between builds.
int updateNoteId(String projectId) {
  var hash = 0x811c9dc5;
  for (final unit in projectId.codeUnits) {
    hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
  }
  return hash & 0x7fffffff;
}

String _payload(Note note) => [note.projectId ?? '', ?note.tag].join('|');

/// Shows [Note]s with the system's own notifications. The only file that
/// knows about the plugin.
class SystemNotifications {
  final _plugin = FlutterLocalNotificationsPlugin();

  Future<void> init(
    void Function(NoteAction, String?, String?) onAction,
  ) async {
    await _plugin.initialize(
      settings: InitializationSettings(
        android: const AndroidInitializationSettings(
          '@drawable/ic_notification',
        ),
        linux: const LinuxInitializationSettings(defaultActionName: 'Open'),
        windows: const WindowsInitializationSettings(
          appName: 'Repo Updater',
          appUserModelId: _aumid,
          guid: '6f0c1e0a-3b57-4c3f-9a55-2d1e7b8c4f10',
        ),
        macOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
          notificationCategories: [
            for (final set in _actionSets)
              DarwinNotificationCategory(
                _category(set),
                actions: [
                  for (final a in set)
                    DarwinNotificationAction.plain(
                      a.name,
                      a.label,
                      options: const {
                        DarwinNotificationActionOption.foreground,
                      },
                    ),
                ],
              ),
          ],
        ),
      ),
      onDidReceiveNotificationResponse: (r) {
        final (action, id, tag) = readTap(r.actionId, r.payload);
        onAction(action, id, tag);
      },
    );
  }

  /// Asks for permission where the system needs it.
  Future<void> requestPermission() async {
    await _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.requestNotificationsPermission();
    await _plugin
        .resolvePlatformSpecificImplementation<
          MacOSFlutterLocalNotificationsPlugin
        >()
        ?.requestPermissions(alert: true, badge: true, sound: true);
  }

  /// False when the system blocks them. Linux has no one place that says,
  /// so it counts as allowed.
  Future<bool> allowed() async {
    if (Platform.isAndroid) {
      final android = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      return await android?.areNotificationsEnabled() ?? true;
    }
    if (Platform.isMacOS) {
      final mac = _plugin
          .resolvePlatformSpecificImplementation<
            MacOSFlutterLocalNotificationsPlugin
          >();
      return (await mac?.checkPermissions())?.isEnabled ?? true;
    }
    if (Platform.isWindows) return windowsAllows(_readDword);
    return true;
  }

  /// The tap that started the app, if one did.
  Future<(NoteAction, String?, String?)?> launchedBy() async {
    final launch = await _plugin.getNotificationAppLaunchDetails();
    final r = launch?.notificationResponse;
    return r == null || !launch!.didNotificationLaunchApp
        ? null
        : readTap(r.actionId, r.payload);
  }

  /// Takes back [projectId]'s update note. Windows can only do this for a
  /// packaged app, so there the note may stay.
  Future<void> cancelUpdate(String projectId) =>
      _plugin.cancel(id: updateNoteId(projectId));

  /// Apart from update notes, the id comes from the clock, not a counter:
  /// each background run starts fresh, and a reused id replaces a note still
  /// unread. The title keeps notes sent in the same millisecond apart.
  /// Android needs 32 bits.
  Future<void> show(Note note) => _plugin.show(
    id: switch (note.projectId) {
      final id? when note.channel == NoteChannel.updates => updateNoteId(id),
      _ =>
        (DateTime.now().millisecondsSinceEpoch ^ note.title.hashCode) &
            0x7fffffff,
    },
    title: note.title,
    body: note.body,
    payload: _payload(note),
    notificationDetails: NotificationDetails(
      android: AndroidNotificationDetails(
        note.channel.name,
        note.channel.label,
        actions: [
          for (final a in note.actions)
            AndroidNotificationAction(
              a.name,
              a.label,
              showsUserInterface: true,
            ),
        ],
      ),
      macOS: DarwinNotificationDetails(
        categoryIdentifier: _category(note.actions),
      ),
      linux: LinuxNotificationDetails(
        actions: [
          for (final a in note.actions)
            LinuxNotificationAction(key: a.name, label: a.label),
        ],
      ),
      windows: WindowsNotificationDetails(
        actions: [
          for (final a in note.actions)
            WindowsAction(
              content: a.label,
              arguments: '${a.name}|${_payload(note)}',
            ),
        ],
      ),
    ),
  );
}
