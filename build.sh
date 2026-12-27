#!/usr/bin/env bash
# Builds release Android APK + the desktop target for the OS running this script.
# Flutter can't cross-compile desktop apps, so each OS builds its own.
# README.md, under Building from source, lists what has to be installed first.
set -e
cd "$(dirname "$0")"

case "$(uname -s)" in
  Linux)                target="linux";   out="build/linux/x64/release/bundle/" ;;
  Darwin)               target="macos";   out="build/macos/Build/Products/Release/" ;;
  MINGW*|MSYS*|CYGWIN*) target="windows"; out="build/windows/x64/runner/Release/" ;;
  *) echo "Unsupported OS: $(uname -s)" >&2; exit 1 ;;
esac

if [ "$target" = windows ]; then
  iscc="$LOCALAPPDATA/Programs/Inno Setup 6/ISCC.exe"
  [ -f "$iscc" ] || iscc="/c/Program Files (x86)/Inno Setup 6/ISCC.exe"
  [ -f "$iscc" ] || { echo "Inno Setup 6 is not installed." >&2; exit 1; }
fi

flutter pub get
# Build number shown in the app: when it was built, yyMMddHHmm.
build="$(date +%y%m%d%H%M)"
flutter build "$target" --release --dart-define=BUILD="$build"
flutter build apk --release --dart-define=BUILD="$build"

# Moves the builds to the Desktop, replacing the last ones there.
case "$target" in
  windows) desktop="$(cygpath -D)" ;;
  linux)   desktop="$(xdg-user-dir DESKTOP 2>/dev/null || echo "$HOME/Desktop")" ;;
  *)       desktop="$HOME/Desktop" ;;
esac
dest="$desktop/repo-updater-build"
rm -rf "$dest"
mkdir -p "$dest"
# Before mv, which moves the files the installer packs. -O, not /O: Git Bash
# would rewrite /O as a path.
[ "$target" = windows ] && "$iscc" -Q "-O$(cygpath -w "$dest")" windows/installer.iss
mv "${out%/}" "$dest/$target"
mv build/app/outputs/flutter-apk/app-release.apk "$dest/"

echo
echo "Desktop ($target): $dest/$target/"
[ "$target" = windows ] && echo "Installer: $dest/repo-updater-setup.exe"
echo "Android: $dest/app-release.apk"
