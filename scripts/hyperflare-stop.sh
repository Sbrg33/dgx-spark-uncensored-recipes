#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

STOPPED=0
for svc in "$FLARE_SERVICE" "nemochonk-hyperflare"; do
  if systemctl --user is-active --quiet "${svc}.service" 2>/dev/null; then
    echo "Stopping ${svc}.service..."
    systemctl --user stop "${svc}.service"
    echo "[OK] Stopped ${svc}.service."
    STOPPED=1
  fi
done

if (( STOPPED == 0 )); then
  echo "${FLARE_SERVICE}.service is not running."
fi

rm -f "$FLARE_ROOT/.api_key"
