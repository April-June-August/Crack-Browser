#!/bin/bash
# Builds the CEF binary distribution Crack ships, from source, with H.264/AAC.
#
# Spotify's prebuilt CEF (cef-builds.spotifycdn.com) leaves proprietary codecs out,
# so MP4/HLS video (X, Instagram, Reddit, most news sites) never plays. Codecs are a
# compile-time switch in Chromium and FFmpeg is linked into the framework, so the
# only fix is building CEF ourselves with proprietary_codecs + ffmpeg_branding=Chrome.
#
# Builds the CEF_VERSION pinned in scripts/engine/fetch-cef.sh (or the one in the environment;
# scripts/engine/update-cef.sh does that); besides the codecs only the fixes in
# engine-patches/ (chromium/, cef-native-edit/ and cef/) change. The pinned CEF
# automated-distribution guide budgets 200 GB free; reduced Release usage is
# not measured here. Requires full Xcode, not the standalone Command Line Tools.
# Re-running resumes: the checkout is kept and ninja only rebuilds what changed.
#
# Output: $CEF_BUILD_DIR/chromium/src/cef/binary_distrib/cef_binary_<ver>_macosarm64_minimal.tar.bz2
# Its attested archive is selected by the local .local/cef pointer; no upload is performed.
# CRACK_BUILD_DETACHED_DOWNLOAD_ENGINE=1 uses a separate checkout and produces
# an opt-in framework attestation without replacing the active distribution.
# CRACK_BUILD_COMBINED_ENGINE=1 also uses a separate checkout. It stacks every
# engine overlay (dialogs, save models, auth metadata, final dialog gaps, site
# permissions, download lifecycle, download abort) via
# scripts/engine/cef-combined-engine.py and attests the framework for build.sh.
set -euo pipefail
cd "$(dirname "$0")/../.."
ROOT="$PWD"
DETACHED_DOWNLOAD_ENGINE="${CRACK_BUILD_DETACHED_DOWNLOAD_ENGINE:-0}"
COMBINED_ENGINE="${CRACK_BUILD_COMBINED_ENGINE:-0}"
if [ "$COMBINED_ENGINE" = 1 ]; then DETACHED_DOWNLOAD_ENGINE=1; fi
PINNED_FRAMEWORK="$ROOT/vendor/cef/Release/Chromium Embedded Framework.framework"
if [ "$DETACHED_DOWNLOAD_ENGINE" = 1 ]; then
  : "${CEF_BUILD_DIR:?Select a separate CEF_BUILD_DIR for the detached download overlay}"
  "$ROOT/scripts/engine/fetch-cef.sh"
fi

eval "$(grep -E '^CEF_VERSION=' scripts/engine/fetch-cef.sh)"
# 154.0.34+g14c5a08+chromium-154.0.8037.98: CEF commit 14c5a08 on branch 8037.
CEF_COMMIT="$(sed -E 's/.*\+g([0-9a-f]+)\+.*/\1/' <<<"$CEF_VERSION")"
CEF_BRANCH="$(sed -E 's/.*chromium-[0-9]+\.[0-9]+\.([0-9]+)\..*/\1/' <<<"$CEF_VERSION")"
NATIVE_EDIT_CEF_COMMIT=69a489b1dd77e5af1f2523665120b4f882cd39d6
case "$NATIVE_EDIT_CEF_COMMIT" in
  "$CEF_COMMIT"*) ;;
  *) echo "Port the native edit bridge before building CEF $CEF_VERSION." >&2; exit 1 ;;
esac
echo "Building CEF $CEF_VERSION (branch $CEF_BRANCH, commit $CEF_COMMIT)"
# .noindex keeps Spotlight out of ~40 GB of sources.
CEF_BUILD_DIR="${CEF_BUILD_DIR:-$HOME/cef-build.noindex}"

if [[ "$CEF_BUILD_DIR" == *" "* ]]; then
  echo "Chromium requires a build path without spaces: $CEF_BUILD_DIR" >&2
  exit 1
fi
xcodebuild -version >/dev/null
# The Chromium GN toolchain selects its Xcode SDK independently of Crack.
unset SDKROOT

# ANGLE compiles Metal shaders; Xcode ships the Metal toolchain separately.
# Accept the installed component's directory when xcrun's shim cannot run it.
CEF_METAL_GN_SETTING=
if [ -n "${CEF_METAL_TOOLCHAIN_DIR:-}" ]; then
  CEF_METAL_TOOLCHAIN_DIR="$(cd "$CEF_METAL_TOOLCHAIN_DIR" && pwd -P)"
  if [[ "$CEF_METAL_TOOLCHAIN_DIR" =~ [[:space:]\"] ]] ||
     [ ! -x "$CEF_METAL_TOOLCHAIN_DIR/metallib" ]; then
    echo "Invalid ANGLE Metal tool directory: $CEF_METAL_TOOLCHAIN_DIR" >&2
    exit 1
  fi
  "$CEF_METAL_TOOLCHAIN_DIR/metal" --version
  CEF_METAL_GN_SETTING=" angle_metal_toolchain_dir=\"$CEF_METAL_TOOLCHAIN_DIR\""
else
  xcrun metal --version >/dev/null 2>&1 || xcodebuild -downloadComponent MetalToolchain
fi

mkdir -p "$CEF_BUILD_DIR"
tmutil addexclusion "$CEF_BUILD_DIR" 2>/dev/null || true

if [ ! -d "$CEF_BUILD_DIR/depot_tools" ]; then
  git clone --depth 1 https://chromium.googlesource.com/chromium/tools/depot_tools.git "$CEF_BUILD_DIR/depot_tools"
fi
# Bootstrap once (python, gn); DEPOT_TOOLS_UPDATE=0 below keeps it from updating.
[ -f "$CEF_BUILD_DIR/depot_tools/python3_bin_reldir.txt" ] || "$CEF_BUILD_DIR/depot_tools/ensure_bootstrap" || true
# automate-git.py from the branch being built (it changes between branches).
AUTOMATE="$CEF_BUILD_DIR/automate/$CEF_BRANCH/automate-git.py"
if [ ! -f "$AUTOMATE" ]; then
  mkdir -p "$(dirname "$AUTOMATE")"
  rm -rf "$CEF_BUILD_DIR/cef-tools"
  git -C "$CEF_BUILD_DIR" clone --depth 1 --branch "$CEF_BRANCH" https://github.com/chromiumembedded/cef.git cef-tools
  cp "$CEF_BUILD_DIR/cef-tools/tools/automate/automate-git.py" "$AUTOMATE"
  rm -rf "$CEF_BUILD_DIR/cef-tools"
fi

export PATH="$CEF_BUILD_DIR/depot_tools:$PATH"
export DEPOT_TOOLS_UPDATE=0
export CEF_ARCHIVE_FORMAT=tar.bz2
export CEF_ENABLE_ARM64=1
export GN_OUT_CONFIGS=Release_GN_arm64
CEF_SYMBOL_DEFINES="symbol_level=0 blink_symbol_level=0 v8_symbol_level=0 enable_dsyms=false"
DISTRIB_SYMBOL_ARGS=(--no-symbols)
if [ "$DETACHED_DOWNLOAD_ENGINE" = 1 ]; then
  CEF_SYMBOL_DEFINES="symbol_level=1 blink_symbol_level=1 v8_symbol_level=1 enable_dsyms=true"
  DISTRIB_SYMBOL_ARGS=()
fi
export GN_DEFINES="is_official_build=true proprietary_codecs=true ffmpeg_branding=Chrome $CEF_SYMBOL_DEFINES$CEF_METAL_GN_SETTING"
CEF_BUILD_JOBS="${CEF_BUILD_JOBS:-4}"
if ! [[ "$CEF_BUILD_JOBS" =~ ^[1-9][0-9]*$ ]]; then
  echo "CEF_BUILD_JOBS must be a positive integer." >&2
  exit 1
fi

automate() {
  python3 "$AUTOMATE" \
    --download-dir="$CEF_BUILD_DIR" \
    --depot-tools-dir="$CEF_BUILD_DIR/depot_tools" \
    --branch="$CEF_BRANCH" \
    --checkout="$CEF_COMMIT" \
    --arm64-build \
    --no-chromium-history \
    --no-depot-tools-update \
    --with-pgo-profiles \
    --no-debug-build \
    --minimal-distrib-only \
    "$@"
}

PATCHES="$PWD/engine-patches/chromium"
NATIVE_EDIT_PATCH="$PWD/engine-patches/cef-native-edit/cef-native-edit-result.patch"
DOWNLOAD_SOURCE="$CEF_BUILD_DIR/chromium/src"
RELEASE_OUT=out/Release_GN_arm64
UPSTREAM_READY="$CEF_BUILD_DIR/.crack-cef-upstream-release-arm64"
CHROMIUM_COMMIT="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["chromium_commit"])' \
  "$ROOT/engine-patches/cef/media-series.json")"
UPSTREAM_IDENTITY="$NATIVE_EDIT_CEF_COMMIT $CHROMIUM_COMMIT $GN_DEFINES"
cd "$CEF_BUILD_DIR"
# 1. Check out dependencies and run the upstream CEF patcher before any
#    Crack patches. A resumed patched tree only regenerates its GN graph.
if [ -f "$UPSTREAM_READY" ]; then
  if [ "$(cat "$UPSTREAM_READY")" != "$UPSTREAM_IDENTITY" ] ||
     [ ! -f "$DOWNLOAD_SOURCE/$RELEASE_OUT/args.gn" ]; then
    echo "CEF prepared checkout has a different configuration. Select a separate build directory." >&2
    exit 1
  fi
else
  if [ "${CEF_REUSE_SYNCED_SOURCE:-0}" = 1 ]; then
    test -f "$CEF_BUILD_DIR/chromium/.gclient_entries"
  else
    automate --no-build --no-distrib
  fi
fi
if [ "$(git -C "$DOWNLOAD_SOURCE" rev-parse HEAD)" != "$CHROMIUM_COMMIT" ] ||
   [ "$(git -C "$DOWNLOAD_SOURCE/cef" rev-parse HEAD)" != "$NATIVE_EDIT_CEF_COMMIT" ]; then
  echo "CEF checkout does not match the native engine source pins." >&2
  exit 1
fi
if [ ! -f "$UPSTREAM_READY" ]; then
  (cd "$DOWNLOAD_SOURCE/cef" &&
    vpython3 -vpython-spec "$DOWNLOAD_SOURCE/vpython.toml" tools/gclient_hook.py)
  printf '%s\n' "$UPSTREAM_IDENTITY" > "$UPSTREAM_READY"
fi
# CRACK_CEF_PREPARE_ONLY=1 stops after the upstream CEF patcher, before any
# Crack patch, e.g. to generate an overlay against the prepared tree.
if [ "${CRACK_CEF_PREPARE_ONLY:-0}" = 1 ]; then
  echo "Prepared upstream CEF checkout: $DOWNLOAD_SOURCE"
  exit 0
fi
# 2. Crack's Chromium fixes on top (skipped when already applied).
for p in "$PATCHES"/*.patch; do
  if git -C chromium/src apply --check "$p" 2>/dev/null; then
    git -C chromium/src apply "$p" && echo "Applied $(basename "$p")"
  else
    git -C chromium/src apply --check --reverse "$p" || { echo "$(basename "$p") does not apply" >&2; exit 1; }
  fi
done
# The native edit-result bridge patches CEF itself, not chromium/src. Its
# Boolean result is required for application Undo after web editing declines.
# A CEF update must port and verify this private implementation patch explicitly.
if git -C chromium/src/cef apply --check "$NATIVE_EDIT_PATCH" 2>/dev/null; then
  git -C chromium/src/cef apply "$NATIVE_EDIT_PATCH"
  echo "Applied native edit-result bridge"
else
  git -C chromium/src/cef apply --check --reverse "$NATIVE_EDIT_PATCH" || {
    echo "Native edit-result bridge does not match this CEF source" >&2
    exit 1
  }
fi
# Ordered native media/PiP patches overlap CEF and Chromium files. The helper
# verifies the complete base/final state and stages the entire series first.
python3 "$ROOT/scripts/engine/cef-engine.py" apply --source "$CEF_BUILD_DIR/chromium/src" \
  --version "$CEF_VERSION" --arch macosarm64
if [ "$COMBINED_ENGINE" = 1 ]; then
  python3 "$ROOT/scripts/engine/cef-combined-engine.py" apply "$DOWNLOAD_SOURCE"
elif [ "$DETACHED_DOWNLOAD_ENGINE" = 1 ]; then
  python3 "$ROOT/scripts/engine/cef-download-lifecycle.py" apply "$DOWNLOAD_SOURCE"
elif [ "$(python3 "$ROOT/scripts/engine/cef-download-lifecycle.py" source-state "$DOWNLOAD_SOURCE")" != base ]; then
  echo "Use a clean base checkout to produce the active CEF distribution." >&2
  exit 1
fi
if [ "$COMBINED_ENGINE" != 1 ]; then
  python3 "$ROOT/scripts/engine/cef-download-abort.py" apply "$DOWNLOAD_SOURCE" --overlay form-history
fi
# 3. Refresh only the generated graph. The upstream hook also runs its patcher,
#    which would fail on source that now contains downstream edits.
(cd "$DOWNLOAD_SOURCE" && gn gen "$RELEASE_OUT")
if [ -n "${CEF_FRAMEWORK_LINK_RESOURCE_ADAPTER:-}" ]; then
  : "${CEF_FRAMEWORK_LINK_RESOURCE_EVIDENCE:?Select a new evidence path for the CEF link rule}"
  python3 "$CEF_FRAMEWORK_LINK_RESOURCE_ADAPTER" \
    --ninja "$DOWNLOAD_SOURCE/$RELEASE_OUT/obj/cef/cef_framework_shared_library.ninja" \
    --evidence "$CEF_FRAMEWORK_LINK_RESOURCE_EVIDENCE" --thinlto-jobs 2 --linker-threads 2 \
    --sole-owner-confirmed
fi
# CEF_NINJA_KEEP_GOING=1 keeps compiling unrelated targets after a failure,
# so an unattended run finishes as much work as possible for a later resume.
NINJA_KEEP_GOING=()
if [ "${CEF_NINJA_KEEP_GOING:-0}" = 1 ]; then NINJA_KEEP_GOING=(-k 0); fi
(cd "$DOWNLOAD_SOURCE" && autoninja -j "$CEF_BUILD_JOBS" ${NINJA_KEEP_GOING[@]+"${NINJA_KEEP_GOING[@]}"} -C "$RELEASE_OUT" cefclient)
# 4. Package the same pinned framework and its matching Release symbols.
rm -rf chromium/src/cef/binary_distrib
(cd "$DOWNLOAD_SOURCE/cef" &&
  vpython3 -vpython-spec "$DOWNLOAD_SOURCE/vpython.toml" tools/make_distrib.py \
    --output-dir="$DOWNLOAD_SOURCE/cef/binary_distrib" --allow-partial \
    --ninja-build --arm64-build --minimal --no-docs ${DISTRIB_SYMBOL_ARGS[@]+"${DISTRIB_SYMBOL_ARGS[@]}"})

# Bind a distribution to the exact source patch identity before it can be fetched.
DIST_NAME="cef_binary_${CEF_VERSION}_macosarm64_minimal"
DIST_ROOT="$CEF_BUILD_DIR/chromium/src/cef/binary_distrib"
if [ "$DETACHED_DOWNLOAD_ENGINE" = 1 ]; then
  DOWNLOAD_FRAMEWORK="$DIST_ROOT/$DIST_NAME/Release/Chromium Embedded Framework.framework"
  DOWNLOAD_DSYM="$DIST_ROOT/${DIST_NAME}_release_symbols/Chromium Embedded Framework.dSYM"
  test -f "$DOWNLOAD_DSYM/Contents/Resources/DWARF/Chromium Embedded Framework"
  FRAMEWORK_UUID="$(xcrun dwarfdump --uuid "$DOWNLOAD_FRAMEWORK/Chromium Embedded Framework" | awk '{print $2, $3}')"
  SYMBOL_UUID="$(xcrun dwarfdump --uuid "$DOWNLOAD_DSYM" | awk '{print $2, $3}')"
  if [ -z "$FRAMEWORK_UUID" ] || [ "$FRAMEWORK_UUID" != "$SYMBOL_UUID" ]; then
    echo "Detached download framework and dSYM UUIDs do not match." >&2
    exit 1
  fi
  python3 "$ROOT/scripts/engine/cef-download-lifecycle.py" attest \
    "$DOWNLOAD_SOURCE" "$DOWNLOAD_FRAMEWORK" "$PINNED_FRAMEWORK"
  if [ "$COMBINED_ENGINE" = 1 ]; then
    python3 "$ROOT/scripts/engine/cef-combined-engine.py" attest \
      "$DOWNLOAD_SOURCE" "$DOWNLOAD_FRAMEWORK" "$PINNED_FRAMEWORK"
    printf 'CRACK_COMBINED_FRAMEWORK=%s\n' "$DOWNLOAD_FRAMEWORK"
  fi
  printf 'CRACK_DOWNLOAD_LIFECYCLE_FRAMEWORK=%s\n' "$DOWNLOAD_FRAMEWORK"
  printf 'CRACK_DOWNLOAD_LIFECYCLE_DSYM=%s\nCEF UUID %s\n' "$DOWNLOAD_DSYM" "$FRAMEWORK_UUID"
  exit 0
fi
python3 "$ROOT/scripts/engine/cef-engine.py" attest --version "$CEF_VERSION" --arch macosarm64 \
  --directory "$DIST_ROOT/$DIST_NAME" --archive "$DIST_ROOT/$DIST_NAME.tar.bz2" \
  --manifest "$DIST_ROOT/$DIST_NAME.tar.bz2.cra-engine.json"
PATCH_KEY="$(python3 "$ROOT/scripts/engine/cef-engine.py" key)"
mkdir -p "$ROOT/.local/cef"
python3 - "$DIST_ROOT/$DIST_NAME.tar.bz2" "$ROOT/.local/cef/${DIST_NAME}-${PATCH_KEY}.url" <<'PYLOCAL'
from pathlib import Path
import os, sys
p = Path(sys.argv[2]); temp = p.with_suffix('.url.tmp')
if temp.exists(): raise SystemExit('Local CEF pin temporary path already exists')
temp.write_text(Path(sys.argv[1]).resolve().as_uri() + '\n'); os.replace(temp, p)
PYLOCAL
