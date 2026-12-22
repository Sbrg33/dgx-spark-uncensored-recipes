#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

STOPPED=0
for cname in "$CONTAINER_NAME" "nemochonk-nano-vllm" "spark-vllm-glimmer"; do
  if docker inspect "$cname" >/dev/null 2>&1; then
    echo "Stopping and removing $cname..."
    docker rm -f "$cname" >/dev/null
    echo "[OK] Stopped $cname (downloaded weights were kept)."
    STOPPED=1
  fi
done

if (( STOPPED == 0 )); then
  echo "No vLLM container is running."
fi
