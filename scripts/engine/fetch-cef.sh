#!/bin/bash
# Fetches Crack's pinned native CEF fork, or verifies a local validated fork.
# The manifest binds native media/PiP/edit patches to the actual framework.
# Existing unverified vendor data is retained; stock CEF is not a fallback.
set -euo pipefail
cd "$(dirname "$0")/../.."

CEF_VERSION="${CEF_VERSION:-156.0.34+g69a489b+chromium-156.0.8078.129}"
ARCH="${CEF_ARCH:-macosarm64}"
NAME="cef_binary_${CEF_VERSION}_${ARCH}_minimal"
URL="${CEF_URL:-}"
PATCH_KEY="$(python3 scripts/engine/cef-engine.py key)"
LOCAL_PIN=".local/cef/${NAME}-${PATCH_KEY}.json"
LOCAL_SOURCE=".local/cef/${NAME}-${PATCH_KEY}.url"
# A newly built, attested local distribution is an explicit source selection.
if [ -z "$URL" ] && [ -s "$LOCAL_SOURCE" ]; then URL="$(cat "$LOCAL_SOURCE")"; fi
# Without a local engine, install the published prebuilt one, whose files must
# match the SHA-256 and size in scripts/engine/prebuilt-engine.json.
PREBUILT_BASE_SHA256=
if [ -z "$URL" ] && [ ! -s "$LOCAL_PIN" ] && [ ! -d vendor/cef/Release ] &&
   [ "${CEF_FETCH_VERIFY_ONLY:-}" != 1 ] && [ -f scripts/engine/prebuilt-engine.json ]; then
  PREBUILT_PIN="$(python3 scripts/engine/prebuilt-engine.py shell)"
  eval "$PREBUILT_PIN"
  if [ "$PREBUILT_BASE_MANIFEST_URL" != "$PREBUILT_BASE_URL.cra-engine.json" ]; then
    echo "The prebuilt engine pin names an unexpected manifest file." >&2
    exit 1
  fi
  URL="$PREBUILT_BASE_URL"
  echo "Using the prebuilt engine $PREBUILT_RELEASE."
fi
REUSE=0

if [ -z "$URL" ] && [ -s "$LOCAL_PIN" ]; then
  python3 scripts/engine/cef-engine.py verify-pin --version "$CEF_VERSION" --arch "$ARCH" \
    --directory vendor/cef --manifest "$LOCAL_PIN"
  REUSE=1
elif [ -d vendor/cef/Release ] && [ -s vendor/cef/.cra-engine.json ] && \
    { [ -z "$URL" ] || { [ -f vendor/cef/.cra-source ] && [ "$(cat vendor/cef/.cra-source)" = "$URL" ]; }; }; then
  python3 scripts/engine/cef-engine.py verify-distribution --version "$CEF_VERSION" --arch "$ARCH" \
    --directory vendor/cef --manifest vendor/cef/.cra-engine.json
  REUSE=1
elif [ -d vendor/cef/Release ] && [ -z "$URL" ]; then
  echo "Existing vendor/cef has no verified native fork pin for $PATCH_KEY; preserving it." >&2
  echo "Build/attest the pinned fork or select an explicitly attested CEF_URL." >&2
  exit 1
fi

if [ "$REUSE" = 0 ]; then
  if [ "${CEF_FETCH_VERIFY_ONLY:-}" = 1 ]; then
    echo "No reusable verified CEF; verification-only mode leaves vendor unchanged." >&2
    exit 1
  fi
  if [ -z "$URL" ]; then
    echo "No verified local custom CEF. Run scripts/engine/build-cef.sh, scripts/engine/fetch-prebuilt-engine.sh or set CEF_URL to an explicitly attested archive; no upstream fallback is allowed." >&2
    exit 1
  fi
  mkdir -p vendor
  STAGE="$(mktemp -d "$PWD/vendor/cef-stage.XXXXXX")"
  trap 'rm -rf "$STAGE"' EXIT
  ARCHIVE="$STAGE/$NAME.tar.bz2"
  MANIFEST="$ARCHIVE.cra-engine.json"
  # A missing or stale native manifest stops before downloading the archive.
  curl -fL --progress-bar -o "$MANIFEST" "$URL.cra-engine.json"
  if [ -n "$PREBUILT_BASE_SHA256" ]; then
    python3 scripts/engine/prebuilt-engine.py verify-file "$MANIFEST" \
      "$PREBUILT_BASE_MANIFEST_SHA256" "$PREBUILT_BASE_MANIFEST_SIZE"
  fi
  python3 scripts/engine/cef-engine.py verify-manifest --version "$CEF_VERSION" --arch "$ARCH" \
    --manifest "$MANIFEST"
  echo "Downloading attested ${NAME} from ${URL%/*}..."
  curl -fL --progress-bar -o "$ARCHIVE" "$URL"
  if [ -n "$PREBUILT_BASE_SHA256" ]; then
    python3 scripts/engine/prebuilt-engine.py verify-file "$ARCHIVE" "$PREBUILT_BASE_SHA256" "$PREBUILT_BASE_SIZE"
  fi
  python3 scripts/engine/cef-engine.py verify-archive --version "$CEF_VERSION" --arch "$ARCH" \
    --archive "$ARCHIVE" --manifest "$MANIFEST"
  tar -xjf "$ARCHIVE" -C "$STAGE"
  python3 scripts/engine/cef-engine.py verify-distribution --version "$CEF_VERSION" --arch "$ARCH" \
    --directory "$STAGE/$NAME" --manifest "$MANIFEST"
  cp "$MANIFEST" "$STAGE/$NAME/.cra-engine.json"
  printf '%s\n' "$URL" > "$STAGE/$NAME/.cra-source"
  BACKUP=""
  if [ -e vendor/cef ] || [ -L vendor/cef ]; then
    BACKUP="$(mktemp -d "$PWD/vendor/cef-previous.XXXXXX")/cef"
    mv vendor/cef "$BACKUP"
  fi
  if ! mv "$STAGE/$NAME" vendor/cef; then
    [ -z "$BACKUP" ] || mv "$BACKUP" vendor/cef
    echo "Could not promote verified CEF; previous vendor restored." >&2
    exit 1
  fi
  [ -z "$BACKUP" ] || echo "Previous CEF retained at $BACKUP"
fi

# The wrapper's assertions embed __FILE__. Map the checkout path away so the
# built app carries relative source names, not the builder's home or volume.
# The real path is used so a checkout reached through a symlink shares one
# wrapper build with its target.
CEF_REAL="$(cd vendor/cef && pwd -P)"
case "$CEF_REAL" in
  *"'"*) echo "The CEF path must not contain a single quote: $CEF_REAL" >&2; exit 1 ;;
esac
# CMake inserts these flags into shell commands, so the quotes keep a path with
# spaces in one argument.
WRAPPER_FLAGS="-fmacro-prefix-map='$CEF_REAL/'="
WRAPPER=vendor/cef/build/libcef_dll_wrapper/libcef_dll_wrapper.a
WRAPPER_STAMP=vendor/cef/build/.crack-wrapper-flags
WRAPPER_STALE=0
if [ -f "$WRAPPER" ] && [ "$(cat "$WRAPPER_STAMP" 2>/dev/null)" != "$WRAPPER_FLAGS" ]; then
  # A local pin records the wrapper's hash, so a pinned wrapper stays as built.
  if [ -z "$URL" ] && [ -s "$LOCAL_PIN" ]; then
    echo "Pinned libcef_dll_wrapper was built without path mapping; its __FILE__ names keep the checkout path." >&2
  else
    WRAPPER_STALE=1
  fi
fi
if [ ! -f "$WRAPPER" ] || [ "$WRAPPER_STALE" = 1 ]; then
  if [ "${CEF_FETCH_VERIFY_ONLY:-}" = 1 ]; then
    echo "Verified CEF is missing its path-mapped wrapper; verification-only mode will not build it." >&2
    exit 1
  fi
  echo "Building libcef_dll_wrapper..."
  cmake -S "$CEF_REAL" -B "$CEF_REAL/build" -G "Unix Makefiles" \
    -DCMAKE_BUILD_TYPE=Release -DPROJECT_ARCH=arm64 -DUSE_SANDBOX=ON \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    "-DCMAKE_C_FLAGS=$WRAPPER_FLAGS" "-DCMAKE_CXX_FLAGS=$WRAPPER_FLAGS" > vendor/cef/build-configure.log
  cmake --build "$CEF_REAL/build" --target libcef_dll_wrapper -j "$(sysctl -n hw.ncpu)" > vendor/cef/build-wrapper.log
  printf '%s' "$WRAPPER_FLAGS" > "$WRAPPER_STAMP"
fi
echo "CEF ready: vendor/cef (native patch key $PATCH_KEY)"
