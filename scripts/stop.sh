#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

if docker inspect "$CONTAINER_NAME" >/dev/null 2>&1; then
  echo "Stopping and removing $CONTAINER_NAME..."
  docker rm -f "$CONTAINER_NAME" >/dev/null
  echo "[OK] Stopped $CONTAINER_NAME (downloaded weights in $MODEL_DIR were kept)."
else
  echo "Container $CONTAINER_NAME is not running."
fi
