# Troubleshooting

## Checks stop with "rate limit reached"

Signed out, GitHub allows only 60 checks an hour. Connect GitHub in Settings → Accounts, or install the [GitHub CLI](https://cli.github.com/) and run `gh auth login`. Signed-in checks get 5,000 an hour. Projects a rate limit stopped are checked again on their own once it lifts.

## A project shows no update for a new release

New releases wait out the wait time set in Settings → Wait time before they count. The Updates page lists them under Waiting. Lower the wait time, or set it to zero, to see releases as soon as they are published.

## The wrong file is picked, or none

When several files of a release fit your device equally, the project page shows Choose file. The one you pick is remembered for later releases. To fetch any other file, use the download icon beside it under All files; that choice is not remembered.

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

Some entries in the library file came from a newer version of the app or were damaged. They are left out, and the rest of the library loads. Backups sit in the same folder as `library.json.backup-*`.

## "Your library file is damaged" or "couldn't be opened"

A damaged library file is renamed to `library.json.corrupt-<time>` in the same folder and the app starts empty. To go back to a backup, quit the app and rename the backup to `library.json`.

A file that another program holds, such as an antivirus, is not damaged. The app leaves it alone, and a banner says that nothing you change is saved until it can open the file. Close the other program, then quit the app and open it again.

## Where the app keeps its data

The library is `library.json` in the download folder, which is `Documents/repo-updater` on desktop unless you change it. Downloads go to the download folder or to the folder set on a project. Accounts are stored securely on the device, never in the library file.

## Still stuck?

Open an issue in [Issues](../../../issues) with your OS and version, the version and build number at the bottom of the sidebar, and the error message.
