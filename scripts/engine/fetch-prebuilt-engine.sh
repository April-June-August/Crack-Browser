#!/bin/bash
# Download and verify the prebuilt engine pinned in scripts/engine/prebuilt-engine.json.
#   scripts/engine/fetch-prebuilt-engine.sh
# Installs the base distribution into vendor/cef (through scripts/engine/fetch-cef.sh),
# unpacks the combined framework into .local/cef/prebuilt/<release> and selects
# it in .local/cef/combined-framework.path. Every file is checked against the
# pinned SHA-256 and size, the unpacked framework against the pinned tree
# digest, and the framework against its attestations, before it is selected.
# scripts/build.sh runs this when no engine has been built or selected locally.
set -euo pipefail
cd "$(dirname "$0")/../.."

# The pin must describe this checkout's engine patches.
PREBUILT_PIN="$(python3 scripts/engine/prebuilt-engine.py shell)"
eval "$PREBUILT_PIN"
scripts/engine/fetch-cef.sh

REFERENCE="$PWD/vendor/cef/Release/Chromium Embedded Framework.framework"
DEST="$PWD/.local/cef/prebuilt/$PREBUILT_RELEASE"
FRAMEWORK="$DEST/Chromium Embedded Framework.framework"
POINTER=.local/cef/combined-framework.path

if [ -f "$POINTER" ] && [ "$(cat "$POINTER")" != "$FRAMEWORK" ]; then
  echo "Another combined engine is already selected in $POINTER; leaving it unchanged." >&2
  echo "Remove that file to use the prebuilt engine $PREBUILT_RELEASE." >&2
  exit 1
fi

if [ ! -d "$FRAMEWORK" ] ||
   [ "$(python3 scripts/engine/prebuilt-engine.py tree "$FRAMEWORK")" != "$PREBUILT_COMBINED_TREE_SHA256" ]; then
  mkdir -p .local/cef/prebuilt
  STAGE="$(mktemp -d "$PWD/.local/cef/prebuilt/.stage.XXXXXX")"
  trap 'rm -rf "$STAGE"' EXIT
  echo "Downloading the prebuilt engine $PREBUILT_RELEASE..."
  curl -fL --progress-bar -o "$STAGE/$PREBUILT_COMBINED_ASSET" "$PREBUILT_COMBINED_URL"
  python3 scripts/engine/prebuilt-engine.py verify-file "$STAGE/$PREBUILT_COMBINED_ASSET" \
    "$PREBUILT_COMBINED_SHA256" "$PREBUILT_COMBINED_SIZE"
  mkdir "$STAGE/engine"
  /usr/bin/ditto -x -k "$STAGE/$PREBUILT_COMBINED_ASSET" "$STAGE/engine"
  if [ "$(python3 scripts/engine/prebuilt-engine.py tree "$STAGE/engine/Chromium Embedded Framework.framework")" != \
       "$PREBUILT_COMBINED_TREE_SHA256" ]; then
    echo "The prebuilt engine does not unpack to the pinned framework." >&2
    exit 1
  fi
  rm -rf "$DEST"
  mv "$STAGE/engine" "$DEST"
fi

python3 scripts/engine/cef-combined-engine.py verify "$FRAMEWORK" "$REFERENCE"
python3 scripts/engine/cef-download-lifecycle.py verify "$FRAMEWORK" "$REFERENCE"
printf '%s\n' "$FRAMEWORK" > "$POINTER"
echo "Prebuilt engine $PREBUILT_RELEASE ready: $FRAMEWORK"
