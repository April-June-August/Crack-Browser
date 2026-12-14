#!/bin/bash
# Builds Crack.app into build/Crack.app.
#   scripts/build.sh            release build, ad-hoc signed
#   scripts/build.sh debug      debug build
#   CRACK_SIGN_IDENTITY="Developer ID Application: …" scripts/build.sh
#                               optional local Developer ID signing
#   CRACK_SITE_PERMISSIONS_FRAMEWORK=<framework path> scripts/build.sh
#                               package the locally built permission engine
#   CRACK_DOWNLOAD_LIFECYCLE_FRAMEWORK=<framework path> scripts/build.sh
#                               package the attested download lifecycle engine
#   .local/cef/download-lifecycle-framework.path
#                               default framework path for local Release builds
#   CRACK_INSTALL_DIR=<dir> scripts/build.sh
#                               also copies the app to <dir>/Crack.app
#   CRACK_VERSION=<version> scripts/build.sh
#                               override the release version below
# Builds in build/ stay unregistered with LaunchServices, so opening Crack (or
# a crack:// link) always picks the installed copy.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
source "$ROOT/scripts/local-env.sh"
CONFIG="${1:-release}"
# The release version, shared by the app and the release zip name.
VERSION="${CRACK_VERSION:-2026.12.2}"
# UTC, so the build number does not reveal the builder's time zone.
BUILD_NUMBER="${CRACK_BUILD:-$(date -u +%Y%m%d%H%M)}"

scripts/engine/fetch-cef.sh
# With no engine built or selected locally, use the published prebuilt engine.
if [ "${CRACK_USE_BASE_CEF:-0}" != 1 ] && [ -z "${CRACK_DOWNLOAD_LIFECYCLE_FRAMEWORK:-}" ] &&
   [ -z "${CRACK_SITE_PERMISSIONS_FRAMEWORK:-}" ] && [ ! -f .local/cef/combined-framework.path ] &&
   [ ! -f .local/cef/download-lifecycle-framework.path ]; then
  scripts/engine/fetch-prebuilt-engine.sh
fi

PINNED_FRAMEWORK="$ROOT/vendor/cef/Release/Chromium Embedded Framework.framework"
FRAMEWORK_SRC="$PINNED_FRAMEWORK"
DOWNLOAD_FRAMEWORK_PIN="$ROOT/.local/cef/download-lifecycle-framework.path"
# The combined engine (scripts/engine/build-cef.sh with CRACK_BUILD_COMBINED_ENGINE=1)
# carries every engine overlay and is the default whenever its pointer exists.
# CRACK_USE_BASE_CEF=1 packages the pinned base native framework instead.
COMBINED_FRAMEWORK_PIN="$ROOT/.local/cef/combined-framework.path"
COMBINED_FRAMEWORK=
if [ "${CRACK_USE_BASE_CEF:-0}" != 1 ] && [ -z "${CRACK_DOWNLOAD_LIFECYCLE_FRAMEWORK:-}" ] &&
   [ -z "${CRACK_SITE_PERMISSIONS_FRAMEWORK:-}" ] && [ -f "$COMBINED_FRAMEWORK_PIN" ]; then
  COMBINED_FRAMEWORK="$(cat "$COMBINED_FRAMEWORK_PIN")"
  if [ -z "$COMBINED_FRAMEWORK" ] || [ ! -d "$COMBINED_FRAMEWORK" ]; then
    echo "Invalid combined CEF framework path in $COMBINED_FRAMEWORK_PIN" >&2
    exit 1
  fi
  CRACK_DOWNLOAD_LIFECYCLE_FRAMEWORK="$COMBINED_FRAMEWORK"
  CRACK_SITE_PERMISSIONS_FRAMEWORK="$COMBINED_FRAMEWORK"
fi
if [ "${CRACK_USE_BASE_CEF:-0}" != 1 ] && [ "$CONFIG" = release ] && [ -z "${CRACK_DOWNLOAD_LIFECYCLE_FRAMEWORK:-}" ] &&
   [ -z "${CRACK_SITE_PERMISSIONS_FRAMEWORK:-}" ] && [ -f "$DOWNLOAD_FRAMEWORK_PIN" ]; then
  CRACK_DOWNLOAD_LIFECYCLE_FRAMEWORK="$(cat "$DOWNLOAD_FRAMEWORK_PIN")"
  if [ -z "$CRACK_DOWNLOAD_LIFECYCLE_FRAMEWORK" ] ||
     [ ! -d "$CRACK_DOWNLOAD_LIFECYCLE_FRAMEWORK" ]; then
    echo "Invalid detached download framework path in $DOWNLOAD_FRAMEWORK_PIN" >&2
    exit 1
  fi
fi
if [ -n "${CRACK_DOWNLOAD_LIFECYCLE_FRAMEWORK:-}" ]; then
  if [ -n "${CRACK_SITE_PERMISSIONS_FRAMEWORK:-}" ] &&
     ! [ "$CRACK_SITE_PERMISSIONS_FRAMEWORK" -ef "$CRACK_DOWNLOAD_LIFECYCLE_FRAMEWORK" ]; then
    echo "Both CEF capabilities must come from the same framework." >&2
    exit 1
  fi
  FRAMEWORK_SRC="$(cd "$CRACK_DOWNLOAD_LIFECYCLE_FRAMEWORK" && pwd -P)"
  python3 scripts/engine/cef-download-lifecycle.py verify "$FRAMEWORK_SRC" "$PINNED_FRAMEWORK"
fi
if [ -n "${CRACK_SITE_PERMISSIONS_FRAMEWORK:-}" ]; then
  FRAMEWORK_SRC="$(cd "$CRACK_SITE_PERMISSIONS_FRAMEWORK" && pwd -P)"
  python3 scripts/engine/cef-site-permissions.py --verify-framework "$FRAMEWORK_SRC" \
    --reference-framework "$PINNED_FRAMEWORK"
fi
if [ -n "$COMBINED_FRAMEWORK" ]; then
  python3 scripts/engine/cef-combined-engine.py verify "$FRAMEWORK_SRC" "$PINNED_FRAMEWORK"
  echo "Using combined CEF framework: $FRAMEWORK_SRC"
elif [ "$FRAMEWORK_SRC" = "$PINNED_FRAMEWORK" ]; then
  echo "Using base CEF framework (no detached download callbacks)."
fi
if ! xcrun nm -gjU "$FRAMEWORK_SRC/Chromium Embedded Framework" |
     grep -Fx '_cef_crack_form_history_disabled_v1' >/dev/null; then
  echo "This CEF framework can record form history. Build Crack's patched CEF with scripts/engine/build-cef.sh." >&2
  exit 1
fi

# Allows an installed SDK to be selected when the newest CLT SDK references
# compiler plugins that are not shipped with that toolchain.
SDK_ARGS=()
# Optional local overrides keep parallel/restricted builds inside their own
# workspace. The normal release/CI build-system defaults remain unchanged.
if [ -n "${CRACK_SWIFT_BUILD_SYSTEM:-}" ]; then SDK_ARGS+=(--build-system "$CRACK_SWIFT_BUILD_SYSTEM"); fi
if [ -n "${CRACK_SWIFT_CACHE_ROOT:-}" ]; then
  mkdir -p "$CRACK_SWIFT_CACHE_ROOT"
  SDK_ARGS+=(--cache-path "$CRACK_SWIFT_CACHE_ROOT/cache" --config-path "$CRACK_SWIFT_CACHE_ROOT/config"
             --security-path "$CRACK_SWIFT_CACHE_ROOT/security" --manifest-cache local)
fi
if [ -n "${CRACK_MACOS_SDK:-}" ]; then SDK_ARGS+=(--sdk "$CRACK_MACOS_SDK"); fi
# Nested sandbox-exec is unavailable inside some managed build environments.
if [ "${CRACK_SWIFT_DISABLE_SANDBOX:-}" = 1 ]; then SDK_ARGS+=(--disable-sandbox); fi
# Swift 6.4 forwards -sdk to the link driver as --sysroot. With the current
# Apple Clang this finds libraries but leaves LC_BUILD_VERSION.sdk equal to
# the minimum deployment target, opting AppKit into macOS 14 compatibility.
# Give the link driver its Darwin SDK argument too; keep the real selected
# SDK version and the minimum supported OS as separate values.
LINK_SDK="${CRACK_MACOS_SDK:-$(xcrun --sdk macosx --show-sdk-path)}"
SDK_ARGS+=(-Xswiftc -Xclang-linker -Xswiftc -isysroot -Xswiftc -Xclang-linker -Xswiftc "$LINK_SDK")
# __FILE__ in the C and Objective-C++ bridge (and in the CEF headers it
# includes) names sources relative to the checkout, never by the builder's
# home or volume path. Debug info keeps full paths for local symbolication.
for prefix in "$ROOT" "$(pwd -P)"; do
  SDK_ARGS+=(-Xcc "-fmacro-prefix-map=$prefix/=" -Xcxx "-fmacro-prefix-map=$prefix/=")
done
if [ "${CRACK_SIDEBAR_LAB_BUILD:-}" = 1 ]; then
  swift build -c "$CONFIG" "${SDK_ARGS[@]}" -Xswiftc -DCRACK_SIDEBAR_LAB
else
  swift build -c "$CONFIG" "${SDK_ARGS[@]}"
fi
BIN="$(swift build -c "$CONFIG" "${SDK_ARGS[@]}" --show-bin-path)"

# Some SwiftPM/Xcode configurations keep Debug DWARF in the executable without
# creating a dSYM. Preserve standalone matching symbols for both local configs.
for product in Crack CrackHelper; do
  SYMBOLS="$BIN/$product.dSYM"
  DWARF="$SYMBOLS/Contents/Resources/DWARF/$product"
  if [ ! -f "$DWARF" ] || [ "$BIN/$product" -nt "$DWARF" ]; then
    echo "Generating local symbols: $product ($CONFIG)"
    xcrun dsymutil "$BIN/$product" -o "$SYMBOLS"
  fi
done

# Stage the bundle, then sync it into place so the existing Crack.app directory
# keeps its identity (LaunchServices otherwise launches duplicate instances).
FINAL_APP="${CRACK_BUILD_OUTPUT_DIR:-$ROOT/build}/Crack.app"
STAGE="$(mktemp -d /tmp/crack-stage.XXXXXX)"
APP="$STAGE/Crack.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"

cp "$BIN/Crack" "$APP/Contents/MacOS/Crack"
# Release bundles drop the linker's debug map (object and source paths under
# the checkout). The matching symbols generated above stay next to the build.
strip_debug_map() {
  [ "$CONFIG" = release ] || return 0
  # strip warns that the linker's signature becomes invalid; it is re-signed below.
  xcrun strip -S "$1" 2>/dev/null || { echo "Could not strip the debug map from $1" >&2; return 1; }
}
strip_debug_map "$APP/Contents/MacOS/Crack"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUMBER/" resources/Info.plist > "$APP/Contents/Info.plist"
echo -n "APPL????" > "$APP/Contents/PkgInfo"
[ -f resources/Crack.sdef ] && cp resources/Crack.sdef "$APP/Contents/Resources/Crack.sdef"
cp resources/AppIcon.icns resources/Assets.car "$APP/Contents/Resources/"
# The Dock tile plug-in and the icon bundles behind Settings > Icon.
scripts/release/bundle-app-icons.sh "$APP" "$VERSION" "$BUILD_NUMBER"
[ -d resources/web ] && cp -R resources/web "$APP/Contents/Resources/web"
[ -d resources/brand ] && cp -R resources/brand "$APP/Contents/Resources/brand"
[ -d resources/browsers ] && cp -R resources/browsers "$APP/Contents/Resources/browsers"
[ -d resources/CrackAssets ] && cp -R resources/CrackAssets "$APP/Contents/Resources/CrackAssets"
[ -d resources/link-navigation ] && cp -R resources/link-navigation "$APP/Contents/Resources/link-navigation"
# Crack's license and the third-party licenses shown in About Crack.
cp LICENSE "$APP/Contents/Resources/LICENSE"
cp -R LICENSES "$APP/Contents/Resources/LICENSES"
CEF_CREDITS="$(dirname "$(dirname "$FRAMEWORK_SRC")")/CREDITS.html"
[ -f "$CEF_CREDITS" ] || CEF_CREDITS="$ROOT/vendor/cef/CREDITS.html"
[ -f "$CEF_CREDITS" ] && cp "$CEF_CREDITS" "$APP/Contents/Resources/LICENSES/Chromium-CREDITS.html"

# Every helper initializes Seatbelt before loading CEF. Fail packaging if the
# matching runtime is absent instead of producing an app whose helpers cannot
# safely start. The dylib is signed below with the other framework libraries.
if [ ! -f "$FRAMEWORK_SRC/Libraries/libcef_sandbox.dylib" ]; then
  echo "Missing CEF sandbox runtime: $FRAMEWORK_SRC/Libraries/libcef_sandbox.dylib" >&2
  exit 1
fi
cp -R "$FRAMEWORK_SRC" "$APP/Contents/Frameworks/"
# CEF needs one helper app per process type (see cef_variables.cmake,
# CEF_HELPER_APP_SUFFIXES). Format: "<name suffix>|<plist suffix>".
for entry in "|" " (Alerts)|.alerts" " (GPU)|.gpu" " (Plugin)|.plugin" " (Renderer)|.renderer"; do
  NAME_SUFFIX="${entry%%|*}"
  PLIST_SUFFIX="${entry#*|}"
  HELPER="$APP/Contents/Frameworks/Crack Helper${NAME_SUFFIX}.app"
  mkdir -p "$HELPER/Contents/MacOS"
  cp "$BIN/CrackHelper" "$HELPER/Contents/MacOS/Crack Helper${NAME_SUFFIX}"
  strip_debug_map "$HELPER/Contents/MacOS/Crack Helper${NAME_SUFFIX}"
  sed -e "s/__NAME_SUFFIX__/${NAME_SUFFIX}/g" -e "s/__PLIST_SUFFIX__/${PLIST_SUFFIX}/g" \
      -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUMBER/" \
      resources/Helper-Info.plist > "$HELPER/Contents/Info.plist"
  echo -n "APPL????" > "$HELPER/Contents/PkgInfo"
done

# Finder metadata from the source tree is not part of the app.
find "$APP" -name .DS_Store -delete

# Code signing, innermost first. Ad-hoc by default; set CRACK_SIGN_IDENTITY to a
# "Developer ID Application: …" identity for a local build with the
# hardened runtime, timestamps and the CEF entitlements.
IDENTITY="${CRACK_SIGN_IDENTITY:--}"
sign() {  # sign <path> [entitlements]
  local target="$1" ent="${2:-}"
  if [ "$IDENTITY" = "-" ]; then
    codesign --force --sign - "$target"
  else
    local args=(--force --sign "$IDENTITY" --options runtime --timestamp)
    [ -n "$ent" ] && args+=(--entitlements "$ent")
    codesign "${args[@]}" "$target"
  fi
}
FW="$APP/Contents/Frameworks/Chromium Embedded Framework.framework"
find "$FW/Libraries" -name '*.dylib' -print0 2>/dev/null | while IFS= read -r -d '' lib; do sign "$lib"; done
sign "$FW"
for h in "$APP"/Contents/Frameworks/*.app; do
  case "$h" in
    *" (Renderer).app"|*" (GPU).app") entitlements="$ROOT/resources/CrackHelperJIT.entitlements" ;;
    *" (Alerts).app") entitlements="$ROOT/resources/CrackHelperAlerts.entitlements" ;;
    *) entitlements="$ROOT/resources/CrackHelper.entitlements" ;;
  esac
  sign "$h" "$entitlements"
done
sign "$APP/Contents/PlugIns/CrackDockTilePlugIn.plugin"
sign "$APP" "$ROOT/resources/Crack.entitlements"

LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
mkdir -p "$FINAL_APP"
rsync -a --delete "$APP/" "$FINAL_APP/"
"$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true
rm -rf "$STAGE"
"$LSREGISTER" -u "$FINAL_APP" >/dev/null 2>&1 || true
echo "Built $FINAL_APP"

# Local installation is opt-in and never downloads or launches an app.
if [ -n "${CRACK_INSTALL_DIR:-}" ]; then
  scripts/install.sh "$FINAL_APP" "$CRACK_INSTALL_DIR"
fi
