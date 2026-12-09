#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/local-env.sh"
if [ "$#" -eq 0 ]; then
  echo 'Usage: scripts/with-local-env.sh <command> [args...]' >&2
  exit 2
fi
exec "$@"
