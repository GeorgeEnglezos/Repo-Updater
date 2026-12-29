#!/usr/bin/env bash
# Installs Repo Updater for the current user, no sudo needed. Run it again to upgrade.
set -e
cd "$(dirname "$0")"

app="$HOME/.local/opt/repo-updater"
bin="$HOME/.local/bin"
apps="$HOME/.local/share/applications"
icons="$HOME/.local/share/icons/hicolor/256x256/apps"

rm -rf "$app"
mkdir -p "$app" "$bin" "$apps" "$icons"
cp -r repo_updater lib data "$app/"
ln -sfn "$app/repo_updater" "$bin/repo-updater"
# The menu entry has to point at the installed binary, quoted in case HOME has a space.
sed "s|^Exec=.*|Exec=\"$app/repo_updater\"|" repo-updater.desktop > "$apps/repo-updater.desktop"
cp repo-updater.png "$icons/repo-updater.png"

echo "Installed Repo Updater to $app. Start it from the app menu or with: repo-updater"
case ":$PATH:" in
  *":$bin:"*) ;;
  *) echo "Note: $bin is not on your PATH, so the repo-updater command works after you add it." ;;
esac
echo "Uninstall: rm -rf \"$app\" \"$bin/repo-updater\" \"$apps/repo-updater.desktop\" \"$icons/repo-updater.png\""
