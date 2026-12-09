# Codebase reference

How the Repo Updater Flutter app is organized. App version 0.0.1, Dart SDK ^3.11.

## Project structure

```
lib/
├── main.dart          # Entry point: loads the library, tray, window, single instance, Android background task
├── models/            # Data shared by the UI and the logic layer
├── screens/           # Top-level screens and the app shell
├── services/          # Logic: checking, downloads, installs, storage, hosts, notifications
├── theme/             # Colors, spacing and type tokens, light and OLED themes
└── widgets/           # Reusable UI: project cards, menus, setting rows, dialogs
test/                  # Unit and widget tests, mirroring lib/
windows/ linux/ macos/ android/   # Platform runners; windows/installer.iss is the Inno Setup script
```

## Layers

The UI never talks to the network or the disk directly. Screens and widgets read from and call into `AppState` (`lib/services/app_state.dart`), a `ChangeNotifier` that owns the library and settings and coordinates the services below it.

| File | Role |
|------|------|
| `models/project.dart` | `Project`, `Release`, `Asset`, folders and the other models, with their JSON |
| `services/app_state.dart` | The app's state and every action the UI can take |
| `services/library_store.dart` | Reads and writes `library.json`: atomic saves, backups, a corrupt file set aside |
| `services/settings.dart` | `Settings` and its JSON |
| `services/accounts.dart` | Sign-ins per host, stored with `flutter_secure_storage` |
| `services/hosts.dart` | GitHub (REST and GraphQL, optional GitHub CLI token), GitLab and Forgejo/Gitea/Codeberg APIs |
| `services/repo_ref.dart` | Parses a link into host plus path |
| `services/update_checker.dart` | Checks many projects at once with a per-host request limit |
| `services/maturity.dart` | The wait time: which release counts as ready |
| `services/asset_picker.dart` | Scores a release's files for this OS and CPU |
| `services/downloads.dart` | The download queue: parallel downloads, resume, retries, SHA-256 checks |
| `services/installer*.dart` | Detects the installer type, runs it or unpacks a portable app, shortcuts, undo |
| `services/cleanup.dart` | Finds files in the download folder that no project uses |
| `services/sideload.dart` | Sends an APK to a phone over adb |
| `services/background.dart` | Launch at login, tray, single instance, scheduled checks |
| `services/notifications.dart`, `system_notifications.dart` | Notification content, action buttons and the platform plugin |
| `screens/app_shell.dart` | Navigation (bottom bar, rail or sidebar by width) and the side panel |
| `screens/library_screen.dart` | Library: list and grid views, folders, search, multi-select |
| `screens/updates_screen.dart` | Ready, waiting and failed projects |
| `screens/project_detail_screen.dart`, `project_tabs.dart` | README, Latest release, Releases and Settings tabs |
| `screens/settings_screen.dart` | Settings pages |
| `screens/setup_wizard.dart` | First-run setup |

## Dependencies

| Package | Purpose |
|---------|---------|
| `http` | Host APIs and downloads |
| `path`, `path_provider` | Paths and the platform's app folders |
| `url_launcher` | Opening links and folders |
| `flutter_markdown_plus` | README and release notes |
| `font_awesome_flutter` | Host and OS icons |
| `file_selector` | Folder picker |
| `crypto` | SHA-256 checks |
| `flutter_local_notifications` | Notifications with action buttons |
| `window_manager`, `screen_retriever` | Window size and position on desktop |
| `tray_manager` | Tray icon and menu |
| `launch_at_startup` | Launch at login |
| `workmanager` | Android background checks |
| `connectivity_plus` | Metered connection detection and catching up when back online |
| `flutter_secure_storage` | Accounts, stored securely on the device |
| `win32_registry` | Windows: installed programs and the notification switch |

## Data on disk

| What | Where |
|------|-------|
| Library and settings | `library.json` in the download folder, `Documents/repo-updater` by default. On Android, the app's support folder |
| Where the library is | `library-folder.txt` in the app's support folder |
| Downloads | The download folder, or a project's own folder |
| Accounts | `flutter_secure_storage` |

## Tests

```bash
flutter analyze
flutter test
```

Tests use fakes for the network, the disk and the platform plugins (`test/fixtures.dart`), so they run on any OS without a device.

## Release builds

`build.bat` and `build.sh` build the desktop app for the current OS plus the Android APK, with `--dart-define=BUILD=<yyMMddHHmm>` as the build number shown in the app. `.github/workflows/build.yml` does the same on GitHub Actions for every `v*` tag and attaches the files to a release.
