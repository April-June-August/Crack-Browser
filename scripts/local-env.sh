#!/bin/bash
# Source from Bash, or use scripts/with-local-env.sh <command> [args...].
# Keeps build caches inside this checkout; explicit environment values win.
CRACK_PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export CRACK_PROJECT_ROOT
if [ -z "${CRACK_MACOS_SDK:-}" ]; then
  if [ -n "${SDKROOT:-}" ]; then
    export CRACK_MACOS_SDK="$SDKROOT"
  elif [ -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk ]; then
    export CRACK_MACOS_SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
  else
    export CRACK_MACOS_SDK="$(xcrun --sdk macosx --show-sdk-path)"
  fi
fi
export SDKROOT="$CRACK_MACOS_SDK"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$CRACK_PROJECT_ROOT/.local/clang-module-cache}"
export SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$CRACK_PROJECT_ROOT/.local/swift-module-cache}"

# Optional machine-local additions (tool paths, analysis tools).
if [ -f "$CRACK_PROJECT_ROOT/scripts/local-env.private.sh" ]; then
  source "$CRACK_PROJECT_ROOT/scripts/local-env.private.sh"
fi
