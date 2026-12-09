# Troubleshooting

## Checks stop with "rate limit reached"

Signed out, GitHub allows only 60 checks an hour. Connect GitHub in Settings → Accounts, or install the [GitHub CLI](https://cli.github.com/) and run `gh auth login`. Signed-in checks get 5,000 an hour. Projects a rate limit stopped are checked again on their own once it lifts.

## A project shows no update for a new release

New releases wait out the wait time set in Settings → Wait time before they count. The Notifications page lists them under Waiting. Lower the wait time, or set it to zero, to see releases as soon as they are published.

## The wrong file is picked, or none

Open the project and click Choose file to pick another file from the release. When several files fit equally, the app asks. Your choice is remembered for later releases.

## An install fails

- On Windows, press **Yes** on the User Account Control prompt ("Do you want to allow this app to make changes to your device?"). Pressing No cancels the install.
- If the app says the file is corrupt or incomplete, delete it from the project's download folder and download it again.
- Download-only projects never run an installer. Turn that off in the project's Settings tab if the project does ship one.

## No notifications

- On Windows, notifications may be switched off in Settings → System → Notifications. The app shows a banner when that happens.
- On macOS and Android, allow notifications for Repo Updater in the system settings.
- Check that Show notifications is on in the app's Notifications settings.

## Background checks run late on Android

Android may delay background work to save battery. Allow Repo Updater to run without battery restrictions in the system's battery settings.

## "Saved entries could not be read"

Some entries in the library file came from a newer version of the app or were damaged. They are left out, and the rest of the library loads. A library file that cannot be read at all is renamed to `library.json.corrupt-<time>` and the app starts empty. Backups sit in the same folder as `library.json.backup-*`.

## Where the app keeps its data

The library is `library.json` in the download folder, which is `Documents/repo-updater` on desktop unless you change it. Downloads go to the download folder or to the folder set on a project. Accounts are stored securely on the device, never in the library file.

## Still stuck?

Open an issue in [Issues](../../../issues) with your OS and version, the version and build number at the bottom of the sidebar, and the error message.
