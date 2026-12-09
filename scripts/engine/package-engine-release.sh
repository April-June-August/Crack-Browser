#!/bin/bash
# Package the verified local engines as a prebuilt engine release (maintainers).
#   scripts/engine/package-engine-release.sh <release tag> [output directory]
# The output directory defaults to build/engine-release/<tag>. It receives:
#   crack-engine-base-<version>-<arch>.tar.bz2                 base distribution
#   crack-engine-base-<version>-<arch>.tar.bz2.cra-engine.json its manifest
#   crack-engine-combined-<version>-<arch>.zip                 combined framework
#                                                              and its attestations
#   SHA256SUMS.txt
# and scripts/engine/prebuilt-engine.json is rewritten to pin these files at
# CRACK_ENGINE_RELEASE_URL (default: the GitHub release <tag>). Upload the
# four files to that release and commit the pin with the matching engine
# patches. Debug symbols are not included.
set -euo pipefail
cd "$(dirname "$0")/../.."
TAG="${1:?Usage: scripts/engine/package-engine-release.sh <release tag> [output directory]}"
OUT="${2:-build/engine-release/$TAG}"
URL="${CRACK_ENGINE_RELEASE_URL:-https://github.com/April-June-August/Crack-Browser/releases/download/$TAG/}"

# Both engines must be the verified ones this checkout builds with.
CEF_FETCH_VERIFY_ONLY=1 scripts/engine/fetch-cef.sh >/dev/null
eval "$(grep -E '^CEF_VERSION=' scripts/engine/fetch-cef.sh)"
ARCH="${CEF_ARCH:-macosarm64}"
REFERENCE="$PWD/vendor/cef/Release/Chromium Embedded Framework.framework"
FRAMEWORK="$(cat .local/cef/combined-framework.path 2>/dev/null || true)"
[ -n "$FRAMEWORK" ] && [ -d "$FRAMEWORK" ] || { echo "No combined engine is selected in .local/cef/combined-framework.path." >&2; exit 1; }
python3 scripts/engine/cef-combined-engine.py verify "$FRAMEWORK" "$REFERENCE"
python3 scripts/engine/cef-download-lifecycle.py verify "$FRAMEWORK" "$REFERENCE"

SOURCE="$(cat vendor/cef/.cra-source 2>/dev/null || true)"
case "$SOURCE" in
  file://*) ARCHIVE="$(python3 -c 'import sys, urllib.parse; print(urllib.parse.unquote(sys.argv[1][7:]))' "$SOURCE")" ;;
  *) echo "vendor/cef was not installed from a local distribution archive." >&2; exit 1 ;;
esac
python3 scripts/engine/cef-engine.py verify-archive --version "$CEF_VERSION" --arch "$ARCH" \
  --archive "$ARCHIVE" --manifest vendor/cef/.cra-engine.json

STEM="$(printf '%s' "$CEF_VERSION" | tr '+' '-')-$ARCH"
BASE="crack-engine-base-$STEM.tar.bz2"
COMBINED="crack-engine-combined-$STEM.zip"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
STAGE="$(mktemp -d "$OUT/.package.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

cp "$ARCHIVE" "$STAGE/$BASE"
cp vendor/cef/.cra-engine.json "$STAGE/$BASE.cra-engine.json"
mkdir "$STAGE/base"
tar -xjf "$STAGE/$BASE" -C "$STAGE/base"
python3 scripts/release/privacy-scan.py "$STAGE/base"
rm -rf "$STAGE/base"

mkdir "$STAGE/combined"
FRAMEWORK_NAME="$(basename "$FRAMEWORK")"
/usr/bin/ditto --norsrc --noextattr --noqtn --noacl "$FRAMEWORK" "$STAGE/combined/$FRAMEWORK_NAME"
cp "$FRAMEWORK.crack-combined-engine.json" "$FRAMEWORK.crack-download-lifecycle.json" "$STAGE/combined/"
find "$STAGE/combined" -name .DS_Store -delete
TREE="$(python3 scripts/engine/prebuilt-engine.py tree "$STAGE/combined/$FRAMEWORK_NAME")"
python3 scripts/release/privacy-scan.py "$STAGE/combined"
(cd "$STAGE/combined" && TZ=UTC /usr/bin/ditto -c -k --norsrc --noextattr --noqtn --noacl . "$STAGE/$COMBINED")
python3 scripts/release/privacy-scan.py "$STAGE/$COMBINED"
mkdir "$STAGE/unpacked"
/usr/bin/ditto -x -k "$STAGE/$COMBINED" "$STAGE/unpacked"
[ "$(python3 scripts/engine/prebuilt-engine.py tree "$STAGE/unpacked/$FRAMEWORK_NAME")" = "$TREE" ] ||
  { echo "The combined archive does not unpack to the same framework." >&2; exit 1; }

python3 scripts/engine/prebuilt-engine.py write --release "$TAG" --url "$URL" \
  --base-archive "$STAGE/$BASE" --base-manifest "$STAGE/$BASE.cra-engine.json" \
  --combined-zip "$STAGE/$COMBINED" --framework "$FRAMEWORK" --tree-sha256 "$TREE" \
  --output scripts/engine/prebuilt-engine.json
(cd "$STAGE" && shasum -a 256 "$BASE" "$BASE.cra-engine.json" "$COMBINED" > SHA256SUMS.txt)
mv "$STAGE/$BASE" "$STAGE/$BASE.cra-engine.json" "$STAGE/$COMBINED" "$STAGE/SHA256SUMS.txt" "$OUT/"
echo "Packaged engine release $TAG in $OUT"
cat "$OUT/SHA256SUMS.txt"
