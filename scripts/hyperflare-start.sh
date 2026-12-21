#!/usr/bin/env bash
# Start the exported HyperFlare pure-Rust server in the background via systemd --user.
set -euo pipefail

# shellcheck source=common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

FLARE_BIN="${FLARE_BIN:-$FLARE_ROOT/hyperflare/flare-cli/target/release/flare}"
MODE_CORE_RECORD="$FLARE_ROOT/core-${FLARE_MODE}.path"
STAGE_CORE_ROOT="$HOME/.cache/flare/cores/models/model-stage"
LEGACY_CORE_ROOT="${FLARE_CORE_ROOT:-$HOME/.cache/flare/cores/models/NemoChonk-Nano-95B-A7B-Preview}"

if [[ ! -x "$FLARE_BIN" ]]; then
  echo "ERROR: flare binary not found at $FLARE_BIN. Run ./scripts/hyperflare-build.sh first." >&2
  exit 1
fi

PACKAGE=""
if [[ -n "${FLARE_PACKAGE:-}" ]]; then
  PACKAGE="$FLARE_PACKAGE"
elif [[ -f "$MODE_CORE_RECORD" ]]; then
  RECORDED="$(head -n 1 "$MODE_CORE_RECORD" | tr -d '\r\n')"
  if [[ -n "$RECORDED" && -f "$RECORDED" ]]; then
    PACKAGE="$RECORDED"
  fi
fi
if [[ -z "$PACKAGE" ]]; then
  PACKAGE="$(ls -dt "$STAGE_CORE_ROOT"/*/model.safetensors 2>/dev/null | head -n 1 || true)"
fi
if [[ -z "$PACKAGE" ]]; then
  PACKAGE="$(ls -dt "$LEGACY_CORE_ROOT"/*/model.safetensors 2>/dev/null | head -n 1 || true)"
fi
if [[ -z "$PACKAGE" && -d "$HOME/.cache/flare/cores" ]]; then
  PACKAGE="$(find "$HOME/.cache/flare/cores" -type f -name 'model.safetensors' -printf '%T@ %p\n' 2>/dev/null | sort -nr | awk 'NR==1 {print $2}' || true)"
fi
if [[ -z "$PACKAGE" || ! -f "$PACKAGE" ]]; then
  echo "ERROR: No exported model.safetensors found for FLARE_MODE=$FLARE_MODE. Run FLARE_MODE=$FLARE_MODE ./scripts/hyperflare-export.sh first." >&2
  exit 1
fi

case "$FLARE_MODE" in
  OPT3) DEFAULT_K=7 ;;
  *)    DEFAULT_K=3 ;;
esac
MTP_DRAFT_TOKENS="${MTP_DRAFT_TOKENS:-$DEFAULT_K}"

# Stop any existing HyperFlare unit first
systemctl --user stop "${FLARE_SERVICE}.service" >/dev/null 2>&1 || true
systemctl --user reset-failed "${FLARE_SERVICE}.service" >/dev/null 2>&1 || true

CMD=(
  "$FLARE_BIN" run "$PACKAGE"
  --offline
  --gpus 0
  --host "$HOST"
  --port "$PORT"
  --served-model-name "$SERVED_MODEL_NAME"
  --scheduler-policy "$FLARE_SCHEDULER_POLICY"
  --mtp-draft-tokens "$MTP_DRAFT_TOKENS"
)

# Local development-signed cores require explicit publisher approval on unattended
# first use under systemd --user (no TTY). Derive the exact SHA-256 fingerprint
# from ~/.config/flare/development-publisher.json written by `ignition export`.
DEV_PUB_JSON="$HOME/.config/flare/development-publisher.json"
if [[ -f "$DEV_PUB_JSON" ]]; then
  DEV_FP="$(python3 -c '
import hashlib, json, sys
data = json.load(open(sys.argv[1]))
if isinstance(data, list) and data:
    pk = data[0].get("public_key")
    raw = bytes.fromhex(pk) if isinstance(pk, str) else bytes(pk)
    print(hashlib.sha256(raw).hexdigest())
' "$DEV_PUB_JSON" 2>/dev/null || true)"
  if [[ -n "$DEV_FP" ]]; then
    CMD+=(--dangerously-approve-key "$DEV_FP" --dangerously-accept-publisher local-development)
  fi
fi

if [[ -n "$FLARE_MEMORY_LIMIT" ]]; then
  CMD+=(--memory-limit "$FLARE_MEMORY_LIMIT")
fi

API_KEY_FILE="$FLARE_ROOT/.api_key"
if [[ -n "$API_KEY" ]]; then
  umask 077
  printf '%s' "$API_KEY" > "$API_KEY_FILE"
  CMD+=(--api-key-file "$API_KEY_FILE")
else
  rm -f "$API_KEY_FILE"
fi

if [[ -n "${EXTRA_FLARE_ARGS:-}" ]]; then
  # shellcheck disable=SC2206
  CMD+=(${EXTRA_FLARE_ARGS})
fi

echo "Starting HyperFlare (${FLARE_SERVICE}.service)..."
echo "  Package: $PACKAGE"
echo "  Mode:    $FLARE_MODE (MTP k=$MTP_DRAFT_TOKENS, mem=$FLARE_MEMORY_LIMIT)"
echo "  Listen:  http://${HOST}:${PORT}/v1 (model: ${SERVED_MODEL_NAME})"

systemd-run --user --unit="$FLARE_SERVICE" --collect \
  --property=LimitMEMLOCK=infinity \
  "${CMD[@]}" >/dev/null

CURL_AUTH=()
if [[ -n "$API_KEY" ]]; then
  CURL_AUTH=(-H "Authorization: Bearer ${API_KEY}")
fi

echo "Waiting for HyperFlare on http://127.0.0.1:${PORT}/v1/models (usually ~20-45s)..."
MAX_WAIT=180
ELAPSED=0
while (( ELAPSED < MAX_WAIT )); do
  UNIT_STATE="$(systemctl --user is-active "${FLARE_SERVICE}.service" 2>/dev/null || true)"
  if [[ "$UNIT_STATE" == "failed" ]] || { (( ELAPSED >= 4 )) && [[ "$UNIT_STATE" != "active" && "$UNIT_STATE" != "activating" ]]; }; then
    echo "ERROR: ${FLARE_SERVICE}.service exited during startup (state: ${UNIT_STATE:-unknown}). Last 60 log lines:" >&2
    journalctl --user -u "${FLARE_SERVICE}.service" -n 60 --no-pager >&2 || true
    exit 1
  fi
  if curl -fsS "${CURL_AUTH[@]}" "http://127.0.0.1:${PORT}/v1/models" >/dev/null 2>&1; then
    echo "[OK] HyperFlare is ready at http://127.0.0.1:${PORT}/v1 (model: ${SERVED_MODEL_NAME}) in ${ELAPSED}s!"
    echo "Follow logs with: journalctl --user -u ${FLARE_SERVICE}.service -f"
    exit 0
  fi
  sleep 2
  ELAPSED=$((ELAPSED + 2))
done

echo "ERROR: Timed out after ${MAX_WAIT}s waiting for HyperFlare. Check logs: journalctl --user -u ${FLARE_SERVICE}.service -f" >&2
exit 1
