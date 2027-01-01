<p align="center">
  <img src="Docs/media/logo.png" width="128" alt="Repo Updater icon" />
</p>

<h1 align="center">Repo Updater</h1>

<p align="center">
  <img src="https://img.shields.io/badge/platform-Windows%20%7C%20macOS%20%7C%20Linux%20%7C%20Android-blue" alt="Platform" />
  <img src="https://img.shields.io/badge/built%20with-Flutter-02569B" alt="Built with Flutter" />
  <img src="https://img.shields.io/badge/license-MIT-green" alt="License: MIT" />
</p>

A desktop and Android app that keeps the programs you get from GitHub, GitLab, Codeberg, Forgejo and Gitea up to date. Add a project once, and Repo Updater checks it for new releases, picks the right file for your device, downloads it and can install it for you.

<table>
  <tr>
    <td width="50%"><img width="100%" alt="Adding a repository, turning on Auto-download and Auto-install, opening a project, pasting several links at once and showing the projects with updates" src="Docs/media/intro.gif" /></td>
    <td width="50%"><img width="100%" alt="The same steps in the dark theme" src="Docs/media/intro-dark.gif" /></td>
  </tr>
  <tr>
    <td colspan="2" align="center"><img width="200" alt="The same on an Android phone: adding a repository, downloading it automatically, opening a project and adding several links at once" src="Docs/media/phone-intro.gif" /></td>
  </tr>
</table>

## What it does

Repo Updater groups, downloads, installs and updates all the git projects you want to follow:

- **Add projects** by link, paste many links at once, or import a user's repositories, your starred repositories, a GitHub star list or a GitLab group.
- **Discover**: pick from groups of popular apps, and they are added and sorted into folders for you. Press Enter in its search to look through GitHub, GitLab and Codeberg too.
- **Check for updates** on launch, on a schedule or by hand.
- Set a wait time, so a release counts only after it has been out for a while. A release that gets pulled within that time never reaches you.
- The app **picks the right file for your OS and CPU** from each release. When several fit equally it asks, and remembers the one you choose.
- Several downloads run at once, resume after a dropped connection, and are checked against published **SHA-256 sums**.
- The app **runs installers** (Inno Setup, NSIS, MSI, deb, rpm, pkg, dmg, apk, AppImage) or **unpacks portable apps**, keeping the version before so you can restore it from the Releases tab.
- Select several projects and install their **APKs on a USB-connected Android phone** in one go, over adb.

## Getting started

### Install

Download the file for your platform from [Releases](../../releases):

| Platform | File |
|----------|------|
| Windows | `repo-updater-setup.exe` (installer) or `repo-updater-windows.zip` (portable) |
| macOS | `repo-updater-macos.zip` |
| Linux | `repo-updater-linux-x86_64.AppImage` (single file) or `repo-updater-linux-x64.tar.gz` (unpack and run `install.sh`) |
| Android | `repo-updater-android.apk` |

#### Opening it on a Mac

Apple hasn't checked (notarized) this app, so macOS blocks it the first time. To open it:

1. Unzip `repo-updater-macos.zip`, move the app to **Applications** and open it. Close the warning that appears.
2. Open **System Settings > Privacy & Security** and scroll down to **Security**.
3. Press **Open Anyway** beside the message about Repo Updater, then confirm.

You may have to do this again after an update. [Apple's guide](https://support.apple.com/en-us/102445) explains the warning.

#### Installing on Linux

The AppImage is one file: mark it executable (`chmod +x repo-updater-linux-x86_64.AppImage`, or Properties > Permissions in your file manager) and run it. It needs no install.

The tarball unpacks into a `repo-updater` folder. Run `./install.sh` inside it to install for your user, without sudo: the app goes to `~/.local/opt/repo-updater`, with a `repo-updater` command in `~/.local/bin`, an app menu entry and an icon. Run it again from a newer tarball to upgrade; it prints the uninstall command at the end. You can also skip the install and run `./repo_updater` from the folder.

### First run

A short setup walks you through connecting GitHub and adding projects.

## Features

### Library

- **Folders** you make yourself, or folders linked to a star list or group. **Sync** pulls in projects added there since.
- Rename or delete a folder from its menu. Deleting keeps its projects, unless you tick to remove them too, with or without their downloaded files and installed apps.
- Open a project's menu by right-click, long press or the three dots.
- Press **Select** to pick several projects, then check, download, move or remove them together. Ctrl and Shift click pick too.

<table>
  <tr>
    <td width="80%"><img width="100%" alt="Browsing the library: folders, list and grid views, sorting, grouping by folder, filters, search, a side panel, the project and folder menus and selecting several projects" src="Docs/media/library.gif" /></td>
    <td width="20%"><img width="100%" alt="Browsing the library on an Android phone: folders, compact and card views, sorting, filters, search, a project page, a project menu and selecting several projects" src="Docs/media/phone-library.gif" /></td>
  </tr>
</table>

### Discover

Pick from groups of popular apps and press **Add**. Each group becomes a folder in your library. Type in the search and press Enter to look through GitHub, GitLab and Codeberg too. Apps for every system show. Tick the box by the search to list only those for your device.

<table>
  <tr>
    <td width="80%"><img width="100%" alt="Picking apps from groups in Discover, searching GitHub and GitLab for a markdown editor, and adding three apps to the library" src="Docs/media/discover.gif" /></td>
    <td width="20%"><img width="100%" alt="Discover on an Android phone: looking through the groups, listing only Android apps, searching for an ebook reader and adding three apps to the library" src="Docs/media/phone-discover.gif" /></td>
  </tr>
</table>

### Share from GitHub (Android)

Open a repository in your phone's browser, press **Share** and pick **Repo Updater**. Its link is filled in for you: choose a folder and press **Add**.

<div align="center">
  <img width="240" alt="Sharing a repository's GitHub page from the browser to Repo Updater on an Android phone, choosing a folder and adding it" src="Docs/media/phone-share.gif" />
</div>

### Checking for updates

- Set how many hours a release has to be out before it counts, and whether pre-releases count.
- **Rate limits** are tracked per server. Checks a limit stopped start again once it lifts.
- The app keeps running in the **tray** and can **launch at login**. On Android, checks run in the background.

### Repo information

Each project opens in a side panel with README, Latest release, Releases and Settings tabs. When several files of a release fit your device equally, Choose file asks which one you want and remembers it for later releases; the download icon beside a file under All files fetches any other one, just that once. Per project you can turn checks off, turn on **Auto-download** or **Auto-install**, pick a download folder and extra platforms, or mark it **download-only**. Right-click a project for quick actions: update, check now, Auto-download, Auto-install, platforms, folders, open on GitHub, copy the link, open its download folder or remove it.

<div align="center">
   <img width="100%" alt="Opening HandBrake's side panel, going through its README, Latest release, Releases and Settings tabs, then right-clicking it to show the project menu with its Platforms and Folders submenus" src="Docs/media/repo-info.gif" />
</div>

### Downloads and installs

- Turn on **Auto-download** or **Auto-install** in a project's menu or Settings tab. Auto-install needs a **silent installer**, or on Android an app that Repo Updater installed (see [What works where](#what-works-where)).
- **Settings > Downloads** can pause all automatic installs, or only those of one kind, such as MSI installers.
- Choose **how many downloads** run at once.
- Keep **old releases** instead of replacing them: the last one or all, for every project or just one.
- Save files for **other platforms** too, for example an APK to copy to a phone.
- On Windows, installers that need admin rights show the User Account Control prompt first. Portable apps are unpacked with a **backup and an undo**.
- Add **desktop shortcuts** for portable apps if you want them.
- **Send an APK** to an Android phone over adb.
- The **library lives in the download folder**, so copying that folder to another computer brings the library along.

### Settings

Accounts, checking, wait time, downloads, automatic installs, notifications and a light or dark theme.

<table>
  <tr>
    <td width="80%"><img width="100%" alt="Going through every settings page, turning automatic installs off and on, and switching to the dark theme" src="Docs/media/settings.gif" /></td>
    <td width="20%"><img width="100%" alt="Settings on an Android phone: accounts, checks and downloads, notifications and the dark theme" src="Docs/media/phone-settings.gif" /></td>
  </tr>
</table>

## Platforms

| Platform | Notes |
|----------|-------|
| Windows | Windows 10 and 11, x64 |
| macOS | The app is not notarized |
| Linux | x64. Storing accounts needs libsecret |
| Android | Android 11 or later |

### What works where

| Feature | Windows | macOS | Linux | Android |
|---------|---------|-------|-------|---------|
| **Update checks** (on launch, on a schedule, by hand) | Yes | Yes | Yes | Yes |
| **Checks while the window is closed** | Tray, launch at login | Tray, launch at login | Tray, launch at login | Background checks |
| **Notifications** | Yes | Yes | Yes | Yes |
| **Downloads** (resume, SHA-256 check) | Yes | Yes | Yes | Yes |
| **Install through the app** | Inno Setup, NSIS, MSI, MSIX, other setup `.exe`, portable zip | dmg, pkg, `.app` in a zip | deb, rpm, AppImage, portable tar | APK |
| **Auto-install** | Portable apps, Inno Setup, NSIS, MSI | No | Portable apps (AppImage, tar) | Updates of apps Repo Updater installed, on Android 14 or later |
| **Shortcuts** | Start Menu, optional Desktop | No | App menu entry, optional Desktop | No |
| **Send APKs to a phone over adb** | Yes | Yes | Yes | No |

Installers not listed under Auto-install open their own window or ask for your password, so they always need you.

On Android, the system decides update by update. It lets Repo Updater update an app without asking only on Android 12 or later, when Repo Updater itself installed the version on the phone, and when the app is built for a recent enough Android. So the first install of every app asks, and so does the first update of an app that came from somewhere else. After that, pressing Install no longer brings up Android's question.

Updates go in on their own, also from the background check, on Android 14 or later. Updating an app closes it, so Repo Updater first asks Android whether the app is in use, and an update of an app you are using waits for the next check. Android 12 and 13 cannot answer that, so there every update waits at Ready to install until you press Install. So does any update Android wants to ask about. Android 11 always asks.

## Building from source

You need the [Flutter SDK](https://docs.flutter.dev/get-started/install), 3.41 or later (releases are built with 3.41.1), and the tools for what you build. `flutter doctor` checks the ones Flutter itself needs.

| To build | Install |
|----------|---------|
| Windows app | Visual Studio with the "Desktop development with C++" workload |
| Windows installer | [Inno Setup 6](https://jrsoftware.org/isinfo.php) |
| macOS app | Xcode and CocoaPods |
| Linux app | `clang cmake ninja-build pkg-config libgtk-3-dev libsecret-1-dev libayatana-appindicator3-dev` (Debian and Ubuntu package names) |
| Android APK | Android SDK and JDK 17 |

```bash
flutter pub get
flutter run -d windows    # or: -d macos / -d linux / an Android device
```

`build.bat` (Windows) and `build.sh` (any OS) make release builds of the desktop app for the OS you are on, plus the Android APK, so they need the Android tools too. On Windows they also make the installer. The builds go to `repo-updater-build` on your Desktop, replacing the last ones there.

See the [Codebase Reference](Docs/CODEBASE_REFERENCE.md) for how the code is organized, and [Troubleshooting](Docs/TROUBLESHOOTING.md) for common problems.

## Contributing and support

Report bugs in [Issues](../../issues) with steps to reproduce. Feature ideas and fixes to the docs are welcome there too.

## Credits

- [Fira Sans and Fira Code](https://github.com/mozilla/Fira) fonts, under the SIL Open Font License
- The logos in Discover belong to their projects. A project being listed doesn't mean it endorses Repo Updater, or that its files were checked.

## License

[MIT](LICENSE)

Repo Updater is an independent project. It isn't affiliated with or endorsed by Git, GitHub, GitLab or Codeberg, whose names are trademarks of their owners.
