#!/bin/bash
# Build and activate an attested custom CEF locally, then rebuild Crack.
# No engine publishing, application distribution or remote repository mutations.
#   scripts/engine/update-cef.sh <cef_version>
# Port the exact native patch series/commit guards before selecting a new version.
set -euo pipefail
cd "$(dirname "$0")/../.."
NEW="${1:?usage: scripts/engine/update-cef.sh <cef_version>}"
[[ "$NEW" =~ ^[0-9]+\.[0-9]+\.[0-9]+\+g[0-9a-f]+\+chromium-[0-9.]+$ ]] || { echo "Not a CEF version: $NEW" >&2; exit 1; }
export CEF_VERSION="$NEW"
scripts/engine/build-cef.sh
scripts/engine/fetch-cef.sh
# Only change the default version after the custom build and activation verify.
python3 - "$NEW" <<'PY'
from pathlib import Path
import re, sys
p = Path('scripts/engine/fetch-cef.sh'); text = p.read_text()
text, count = re.subn(r'^CEF_VERSION=.*$', lambda _: 'CEF_VERSION="${CEF_VERSION:-' + sys.argv[1] + '}"', text, count=1, flags=re.M)
if count != 1: raise SystemExit('Missing CEF version pin')
p.write_text(text)
PY
unset CEF_VERSION
scripts/build.sh release
echo "Crack now builds locally with CEF $NEW. Verify build/Crack.app before using it."
