#!/bin/bash
# Package a built Crack.app as a zip for distribution, with its SHA-256.
#   scripts/release/package-app.sh [build/Crack.app] [output directory]
# The output directory defaults to build/release. The zip is named
# Crack-<version>-macos-<cpu>.zip and SHA256SUMS.txt lists it.
#
# The archive keeps symbolic links, but no extended attributes, resource
# forks, quarantine flags, ACLs or Finder metadata, and stores its times in
# UTC. The app and the zip both pass scripts/release/privacy-scan.py, or
# nothing is written.
set -euo pipefail
cd "$(dirname "$0")/../.."
APP="${1:-build/Crack.app}"
OUT="${2:-build/release}"
[ -d "$APP/Contents" ] || { echo "Build Crack.app first with scripts/build.sh." >&2; exit 1; }
[ "$(basename "$APP")" = Crack.app ] || { echo "Expected a bundle named Crack.app: $APP" >&2; exit 1; }

codesign --verify --deep --strict "$APP"
python3 scripts/release/privacy-scan.py "$APP"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
CPU="$(xcrun lipo -archs "$APP/Contents/MacOS/Crack" | tr ' ' '+')"
NAME="Crack-$VERSION-macos-$CPU.zip"
mkdir -p "$OUT"
STAGE="$(mktemp -d "$OUT/.package.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

TZ=UTC /usr/bin/ditto -c -k --keepParent --norsrc --noextattr --noqtn --noacl "$APP" "$STAGE/$NAME"
python3 scripts/release/privacy-scan.py "$STAGE/$NAME"

# The archive must unpack to a bundle whose signature still holds.
CHECK="$STAGE/unpacked"
mkdir "$CHECK"
/usr/bin/ditto -x -k "$STAGE/$NAME" "$CHECK"
codesign --verify --deep --strict "$CHECK/Crack.app"

(cd "$STAGE" && shasum -a 256 "$NAME" > SHA256SUMS.txt)
mv "$STAGE/$NAME" "$STAGE/SHA256SUMS.txt" "$OUT/"
echo "Packaged $OUT/$NAME"
cat "$OUT/SHA256SUMS.txt"
