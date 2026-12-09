#!/bin/bash
# Install an already-built local Crack.app. No download, update service or launch.
#   scripts/install.sh [build/Crack.app] [/Applications]
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${1:-build/Crack.app}"
DEST="${2:-${CRACK_INSTALL_DIR:-/Applications}}"
[ -d "$APP" ] || { echo "Build Crack.app first with scripts/build.sh." >&2; exit 1; }
ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")"
[ "$ID" = com.mayjunejuly.crack ] || { echo "Refusing to install a different application identity: $ID" >&2; exit 1; }
if pgrep -xq Crack; then
  echo "Quit Crack before installing this local build." >&2; exit 1
fi
mkdir -p "$DEST"
DEST="$(cd "$DEST" && pwd)"
APP="$(cd "$APP" && pwd)"
TARGET="$DEST/Crack.app"
[ "$APP" != "$TARGET" ] || { echo "Source and destination are identical." >&2; exit 1; }
STAGE="$(mktemp -d "$DEST/.crack-install.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
/usr/bin/ditto "$APP" "$STAGE/Crack.app"
BACKUP=""
if [ -e "$TARGET" ]; then
  BACKUP="$DEST/Crack-before-$(date +%Y%m%d%H%M%S)-$$.app"
  mv "$TARGET" "$BACKUP"
fi
if ! mv "$STAGE/Crack.app" "$TARGET"; then
  [ -z "$BACKUP" ] || mv "$BACKUP" "$TARGET"
  exit 1
fi
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$LSREGISTER" -f "$TARGET"
echo "Installed local build: $TARGET"
[ -z "$BACKUP" ] || echo "Previous app preserved: $BACKUP"
