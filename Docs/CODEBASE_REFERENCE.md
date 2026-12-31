# Codebase reference

How the Repo Updater Flutter app is organized. App version 0.1.0, Dart SDK ^3.11.

## Project structure

```
lib/
├── main.dart          # Entry point: loads the library, tray, window, single instance, Android background task
├── models/            # Data shared by the UI and the logic layer
├── screens/           # Top-level screens and the app shell
├── services/          # Logic: checking, downloads, installs, storage, hosts, notifications
├── theme/             # Colors, text styles, sizes, spacing, layout widths; light and OLED themes
└── widgets/           # Reusable UI: project cards, menus, setting rows, dialogs
test/                  # Unit and widget tests, mirroring lib/
windows/ linux/ macos/ android/   # Platform runners; windows/installer.iss is the Inno Setup script,
                                  # linux/packaging/ has the Linux .desktop file and install.sh
quick-finds/           # The Quick finds lists, one JSON file per group, and their logos
tool/quick_finds.dart  # Updates the lists' stars, descriptions, platforms and logos; run by hand
packages/apk_session/  # Android plugin: installs APKs through PackageInstaller sessions. A plugin so the background check's engine has it too
```

## Layers

The UI never talks to the network or the disk directly. Screens and widgets read from and call into `AppState` (`lib/services/app_state.dart`), a `ChangeNotifier` that owns the library and settings and coordinates the services below it.

| File | Role |
|------|------|
| `models/project.dart` | `Project`, `Release`, `Asset`, folders and the other models, with their JSON |
| `models/paused_download.dart` | A paused download as the library keeps it across a restart |
| `services/app_state.dart` | The app's state and every action the UI can take |
| `services/library_store.dart` | Reads and writes `library.json`: atomic saves, backups, a corrupt file set aside |
| `services/library_turn.dart` | Android: whether the screens or the background check may save the library |
| `services/settings.dart` | `Settings` and its JSON |
| `services/accounts.dart` | Sign-ins per host, stored with `flutter_secure_storage` |
| `services/hosts.dart` | GitHub (REST and GraphQL, optional GitHub CLI token), GitLab and Forgejo/Gitea/Codeberg APIs |
| `services/repo_ref.dart` | Parses a link into host plus path |
| `services/update_checker.dart` | Checks many projects at once with a per-host request limit |
| `services/maturity.dart` | The wait time: which release counts as ready |
| `services/asset_picker.dart` | Scores a release's files for this OS and CPU |
| `services/quick_finds.dart` | Quick finds: reads the lists, holds the picks, searches the hosts and runs the add |
| `services/downloads.dart` | The download queue: parallel downloads, resume, retries, SHA-256 checks |
| `services/installer*.dart` | Detects the installer type, runs it or unpacks a portable app, shortcuts, undo |
| `services/cleanup.dart` | Finds files in the download folder that no project uses |
| `services/sideload.dart` | Sends an APK to a phone over adb |
| `services/background.dart` | Launch at login, tray, single instance, scheduled checks |
| `services/notifications.dart`, `system_notifications.dart` | Notification content, action buttons and the platform plugin |
| `screens/app_shell.dart` | Navigation (bottom bar, rail or sidebar by width) and the side panel |
| `screens/library_screen.dart` | Library: list and grid views, folders, search, multi-select |
| `screens/quick_finds_screen.dart` | Quick finds: a tab of apps per group, a search through them and the hosts, and the result of an add |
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
| `win32_registry` | Windows: whether notifications are switched off for the app |

## Data on disk

| What | Where |
|------|-------|
| Library and settings | `library.json` in the download folder, `Documents/repo-updater` by default. On Android, the app's support folder |
| Where the library is | `library-folder.txt` in the app's support folder |
| Downloads | The download folder, or a project's own folder |
| Accounts | `flutter_secure_storage` |

## Quick finds lists

The app reads `quick-finds/index.json` and the files it names from the `main` branch, so a change there reaches every copy without a release. The copy built into the app stands in when that fails.

- To add a project, add a line to a group's file with `repo` (`owner/name`, or a full link for another host), `about` and `platforms`. The app shows the project's own description, and `about` when that is over 60 characters or missing. `name` is only needed when the repository's own name reads badly.
- A group shows its projects in the file's order, so put the best known first.
- Then run `flutter test tool/quick_finds.dart`. It needs a signed-in GitHub CLI and FFmpeg. It fills in `platforms`, `stars` and the project's own `description`, fetches missing logos and lists projects that moved, closed or lost their files.
- Logos ship with the app, so a new project shows a letter until the next release.

## Tests

```bash
flutter analyze
flutter test
```

Tests use fakes for the network and the platform plugins, and real files in the system's temp folder. A few run the system's own `tar` or PowerShell, and some only run on the OS they are about. None needs a device. Test data, fakes and the `AppState` builder are in `test/fixtures.dart`, helpers that pump widgets in `test/pump.dart`.

## Release builds

`build.bat` and `build.sh` build the desktop app for the current OS plus the Android APK, with `--dart-define=BUILD=<yyMMddHHmm>` as the build number shown in the app. What they need installed is in the [README](../README.md#building-from-source). `.github/workflows/build.yml` builds every platform on GitHub Actions when a release is published with a tag like `v1.2.0`, takes the app's version from the tag and attaches the files to the release. On Linux it makes the tarball (the bundle plus `linux/packaging/`, unpacking into one `repo-updater/` folder) and an AppImage of the same bundle with [appimagetool](https://github.com/AppImage/appimagetool), pinned by version and checksum. Run by hand, it rebuilds a release's files, or makes a test build when no tag is given.

### Android signing key

Android only installs an update signed with the same key as the installed app, so every release needs this one. Make it once, in PowerShell from the repository's folder. keytool (part of the JDK) asks for a new password:

```powershell
keytool -genkeypair -keystore "$HOME\repo-updater.jks" -alias repo-updater -keyalg RSA -keysize 4096 -validity 10000 -dname "CN=Repo Updater"
```

Keep the file out of the repository, and back it up together with its password. If either is lost, installed apps can't be updated anymore: everyone has to uninstall and install again.

Give both to GitHub Actions as secrets. The second command asks for the password:

```powershell
[Convert]::ToBase64String([IO.File]::ReadAllBytes("$HOME\repo-updater.jks")) | gh secret set ANDROID_KEYSTORE
gh secret set ANDROID_KEY_PASSWORD
```

To sign local builds with it too, make `android/key.properties` (git-ignored). Use forward slashes in the path, and write a backslash in the password twice:

```properties
storeFile=C:/Users/you/repo-updater.jks
password=your password
```

Without the key, a local build or a test build on GitHub gets a debug key and says so, and a release's Android build fails. So does rebuilding a tag from before the key was added. An app signed with a debug key has to be uninstalled once before a release installs.
