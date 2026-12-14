#!/bin/bash
# Dev loop: debug build into build/CrackDev.app, launch it, and rebuild + relaunch on
# every save under Sources/ or resources/.
#   scripts/dev.sh           watch and relaunch (Ctrl-C quits the app too)
#   scripts/dev.sh --once    build and launch once, logs in this terminal
#   CRACK_DATA_DIR=<dir> scripts/dev.sh    use another profile (default build/dev-data)
# CrackDev is its own app (executable name, bundle id, profile), so it runs next to the
# installed Crack, `killall Crack` elsewhere leaves it alone, and it never claims crack:// or
# http links. CEF is copied and signed once; each rebuild only swaps the Crack binaries,
# in a separate SwiftPM scratch dir so parallel `scripts/build.sh` runs don't collide.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
source "$ROOT/scripts/local-env.sh"
NAME=CrackDev
APP="$ROOT/build/$NAME.app"
SCRATCH="$ROOT/.build/dev"
STAMP="$SCRATCH/.dev-stamp"
export CRACK_DATA_DIR="${CRACK_DATA_DIR:-$ROOT/build/dev-data}"
PB=/usr/libexec/PlistBuddy
PID=""

SDK_ARGS=(--sdk "$CRACK_MACOS_SDK" -Xswiftc -Xclang-linker -Xswiftc -isysroot -Xswiftc -Xclang-linker -Xswiftc "$CRACK_MACOS_SDK")
[ "${CRACK_SWIFT_DISABLE_SANDBOX:-}" != 1 ] || SDK_ARGS+=(--disable-sandbox)

# "<name suffix>|<plist suffix>", as in scripts/build.sh.
HELPERS=("|" " (Alerts)|.alerts" " (GPU)|.gpu" " (Plugin)|.plugin" " (Renderer)|.renderer")

write_dev_info() {
  sed -e "s/__VERSION__/0.0.0-dev/" -e "s/__BUILD__/0/" resources/Info.plist > "$APP/Contents/Info.plist"
  $PB -c "Set :CFBundleExecutable $NAME" -c "Set :CFBundleIdentifier com.mayjunejuly.crack.dev" \
      -c "Set :CFBundleName $NAME" -c "Set :CFBundleDisplayName $NAME" \
      -c "Delete :CFBundleURLTypes" -c "Delete :CFBundleDocumentTypes" \
      -c "Delete :UTExportedTypeDeclarations" "$APP/Contents/Info.plist"
}

bootstrap() {
  echo "Creating $APP (one time)..."
  rm -rf "$APP"
  mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
  echo -n "APPL????" > "$APP/Contents/PkgInfo"
  local fw="$APP/Contents/Frameworks/Chromium Embedded Framework.framework"
  cp -R "$ROOT/vendor/cef/Release/Chromium Embedded Framework.framework" "$APP/Contents/Frameworks/"
  find "$fw/Libraries" -name '*.dylib' -exec codesign --force --sign - {} \; 2>/dev/null
  codesign --force --sign - "$fw"
  for entry in "${HELPERS[@]}"; do
    local ns="${entry%%|*}" ps="${entry#*|}"
    local helper="$APP/Contents/Frameworks/$NAME Helper$ns.app"
    mkdir -p "$helper/Contents/MacOS"
    sed -e "s/__NAME_SUFFIX__/$ns/g" -e "s/__PLIST_SUFFIX__/$ps/g" -e "s/__VERSION__/0.0.0-dev/" -e "s/__BUILD__/0/" \
        -e "s/Crack Helper/$NAME Helper/g" -e "s/com\.mayjunejuly\.crack\.helper/com.mayjunejuly.crack.dev.helper/" \
        resources/Helper-Info.plist > "$helper/Contents/Info.plist"
    echo -n "APPL????" > "$helper/Contents/PkgInfo"
  done
}

# Builds and swaps changed binaries into the bundle. Returns non-zero on a compile error.
build() {
  mkdir -p "$SCRATCH"
  touch "$STAMP"
  swift build -c debug --scratch-path "$SCRATCH" "${SDK_ARGS[@]}" || return 1
  local bin
  bin="$(swift build -c debug --scratch-path "$SCRATCH" "${SDK_ARGS[@]}" --show-bin-path)"
  [ -d "$APP/Contents/Frameworks/$NAME Helper.app" ] || bootstrap
  write_dev_info || return 1
  cp resources/AppIcon.icns resources/Assets.car "$APP/Contents/Resources/" || return 1
  scripts/release/bundle-app-icons.sh "$APP" 0.0.0-dev 0 || return 1
  codesign --force --sign - "$APP/Contents/PlugIns/CrackDockTilePlugIn.plugin" || return 1
  for entry in "${HELPERS[@]}"; do
    local ns="${entry%%|*}"
    local helper="$APP/Contents/Frameworks/$NAME Helper$ns.app"
    if ! cmp -s "$bin/CrackHelper" "$helper/Contents/MacOS/$NAME Helper$ns"; then
      cp "$bin/CrackHelper" "$helper/Contents/MacOS/$NAME Helper$ns"
      codesign --force --sign - --entitlements resources/CrackHelper.entitlements "$helper"
    fi
  done
  cp "$bin/Crack" "$APP/Contents/MacOS/$NAME"
  for d in web brand browsers CrackAssets link-navigation; do
    [ -d "resources/$d" ] && rsync -a --delete "resources/$d/" "$APP/Contents/Resources/$d/"
  done
  cp resources/Crack.sdef "$APP/Contents/Resources/Crack.sdef"
  cp LICENSE "$APP/Contents/Resources/LICENSE"
  rsync -a --exclude Chromium-CREDITS.html LICENSES/ "$APP/Contents/Resources/LICENSES/"
  [ -f vendor/cef/CREDITS.html ] && cp vendor/cef/CREDITS.html "$APP/Contents/Resources/LICENSES/Chromium-CREDITS.html"
  codesign --force --sign - --entitlements resources/Crack.entitlements "$APP"
}

stop() {
  [ -n "$PID" ] || return 0
  if kill -0 "$PID" 2>/dev/null; then
    kill -TERM "$PID" 2>/dev/null || true
    for _ in $(seq 50); do kill -0 "$PID" 2>/dev/null || break; sleep 0.1; done
    kill -KILL "$PID" 2>/dev/null || true
  fi
  wait "$PID" 2>/dev/null || true
  PID=""
}

launch() {
  "$APP/Contents/MacOS/$NAME" &
  PID=$!
  echo "▶ $NAME running (pid $PID, profile $CRACK_DATA_DIR)"
}

changed() {
  [ -n "$(find Sources resources Package.swift -newer "$STAMP" -type f \
          \( -name '*.swift' -o -name '*.m' -o -name '*.mm' -o -name '*.h' -o -name '*.plist' -o -name '*.py' -o -path 'resources/*' \) \
          -print -quit 2>/dev/null)" ]
}

scripts/engine/fetch-cef.sh >/dev/null
trap 'stop; exit 0' INT TERM
trap stop EXIT

build || { [ "${1:-}" = "--once" ] && exit 1; echo "✗ Build failed; fix it and save to retry."; }
[ -x "$APP/Contents/MacOS/$NAME" ] && launch
if [ "${1:-}" = "--once" ]; then wait "$PID"; exit 0; fi

echo "Watching Sources/, CompanionApps/, Modules/ and resources/ (Ctrl-C to quit)"
while true; do
  sleep 0.4
  changed || continue
  sleep 0.2  # let editors finish multi-file saves
  echo "↻ Change detected, rebuilding..."
  start=$(date +%s)
  if build; then
    stop
    launch
    echo "✓ Relaunched in $(( $(date +%s) - start ))s"
  else
    echo "✗ Build failed; $NAME keeps running the last good build."
  fi
done
