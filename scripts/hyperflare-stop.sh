#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

if systemctl --user is-active --quiet "${FLARE_SERVICE}.service" 2>/dev/null; then
  echo "Stopping ${FLARE_SERVICE}.service..."
  systemctl --user stop "${FLARE_SERVICE}.service"
  echo "[OK] Stopped ${FLARE_SERVICE}.service."
else
  echo "${FLARE_SERVICE}.service is not running."
fi

rm -f "$FLARE_ROOT/.api_key"
