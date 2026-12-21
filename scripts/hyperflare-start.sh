#!/usr/bin/env bash
# Start the exported HyperFlare pure-Rust server in the background via systemd --user.
set -euo pipefail

# shellcheck source=common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

case "$FLARE_MODE" in
  OPT1|OPT2a|OPT3) ;;
  *)
    echo "ERROR: Unknown FLARE_MODE='$FLARE_MODE' (expected OPT1, OPT2a, or OPT3)." >&2
    exit 1
    ;;
esac

if ! systemctl --user show-environment >/dev/null 2>&1; then
  echo "ERROR: systemd --user session is not reachable (check XDG_RUNTIME_DIR / DBus over SSH)." >&2
  exit 1
fi

# Enforce mutual exclusion with vLLM container on shared 128 GB unified memory.
if [[ "${FORCE:-0}" != "1" ]] && command -v docker >/dev/null 2>&1; then
  if docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null | grep -qx "true"; then
    echo "ERROR: vLLM container '$CONTAINER_NAME' is currently running. Stop it first with ./scripts/stop.sh (or set FORCE=1)." >&2
    exit 1
  fi
fi

FLARE_BIN="${FLARE_BIN:-$FLARE_ROOT/hyperflare/flare-cli/target/release/flare}"
MODE_CORE_RECORD="$FLARE_ROOT/core-${FLARE_MODE}.path"
MODE_MTP_RECORD="$FLARE_ROOT/core-${FLARE_MODE}.mtp"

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

if [[ -z "$PACKAGE" || ! -f "$PACKAGE" ]]; then
  echo "ERROR: No exported core recorded for FLARE_MODE=$FLARE_MODE ($MODE_CORE_RECORD)." >&2
  echo "Run: FLARE_MODE=$FLARE_MODE ./scripts/hyperflare-export.sh" >&2
  echo "(Or pass an explicit core path via FLARE_PACKAGE=/path/to/model.safetensors)" >&2
  exit 1
fi

case "$FLARE_MODE" in
  OPT3) DEFAULT_K=7 ;;
  *)    DEFAULT_K=3 ;;
esac
if [[ -z "${MTP_DRAFT_TOKENS:-}" && -f "$MODE_MTP_RECORD" ]]; then
  RECORDED_K="$(head -n 1 "$MODE_MTP_RECORD" | tr -d '\r\n')"
  if [[ "$RECORDED_K" =~ ^[0-9]+$ ]]; then
    DEFAULT_K="$RECORDED_K"
  fi
fi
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
# for the `local-development` profile in ~/.config/flare/development-publisher.json.
DEV_PUB_JSON="$HOME/.config/flare/development-publisher.json"
if [[ -f "$DEV_PUB_JSON" ]]; then
  DEV_FP="$(python3 -c '
import hashlib, json, sys
data = json.load(open(sys.argv[1]))
if not isinstance(data, list):
    sys.exit(1)
entry = next((e for e in data if isinstance(e, dict) and (e.get("namespace") == "local-development" or e.get("development") is True)), None)
if entry is None:
    sys.exit(1)
pk = entry.get("public_key")
raw = bytes.fromhex(pk) if isinstance(pk, str) else bytes(pk)
if len(raw) != 32:
    sys.exit(1)
print(hashlib.sha256(raw).hexdigest())
' "$DEV_PUB_JSON")" || {
    echo "ERROR: Failed to parse local-development public_key from $DEV_PUB_JSON." >&2
    exit 1
  }
  CMD+=(--dangerously-approve-key "$DEV_FP" --dangerously-accept-publisher local-development)
fi

if [[ -n "$FLARE_MEMORY_LIMIT" ]]; then
  CMD+=(--memory-limit "$FLARE_MEMORY_LIMIT")
fi

mkdir -p "$FLARE_ROOT"
API_KEY_FILE="$FLARE_ROOT/.api_key"
CLEANUP_API_KEY=0
trap 'if [[ "$CLEANUP_API_KEY" == "1" ]]; then rm -f "$API_KEY_FILE"; fi' EXIT

if [[ -n "$API_KEY" ]]; then
  umask 077
  printf '%s' "$API_KEY" > "$API_KEY_FILE"
  CLEANUP_API_KEY=1
  CMD+=(--api-key-file "$API_KEY_FILE")
else
  rm -f "$API_KEY_FILE"
fi

if [[ -n "${EXTRA_FLARE_ARGS:-}" ]]; then
  set -f
  # shellcheck disable=SC2206
  CMD+=(${EXTRA_FLARE_ARGS})
  set +f
fi

echo "Starting HyperFlare (${FLARE_SERVICE}.service)..."
echo "  Package: $PACKAGE"
echo "  Mode:    $FLARE_MODE (MTP k=$MTP_DRAFT_TOKENS, mem=$FLARE_MEMORY_LIMIT)"
echo "  Listen:  http://${HOST}:${PORT}/v1 (model: ${SERVED_MODEL_NAME})"

systemd-run --user --unit="$FLARE_SERVICE" --collect \
  --property=LimitMEMLOCK=infinity \
  --setenv="HOME=$HOME" \
  "${CMD[@]}" >/dev/null

CURL_AUTH=()
if [[ -n "$API_KEY" ]]; then
  CURL_AUTH=(-H "Authorization: Bearer ${API_KEY}")
fi

echo "Waiting for HyperFlare on http://${PROBE_HOST}:${PORT}/v1/models (usually ~20-45s)..."
MAX_WAIT=180
ELAPSED=0
while (( ELAPSED < MAX_WAIT )); do
  UNIT_STATE="$(systemctl --user is-active "${FLARE_SERVICE}.service" 2>/dev/null || true)"
  if [[ "$UNIT_STATE" == "failed" ]] || { (( ELAPSED >= 4 )) && [[ "$UNIT_STATE" != "active" && "$UNIT_STATE" != "activating" ]]; }; then
    echo "ERROR: ${FLARE_SERVICE}.service exited during startup (state: ${UNIT_STATE:-unknown}). Last 60 log lines:" >&2
    journalctl --user -u "${FLARE_SERVICE}.service" -n 60 --no-pager >&2 || true
    exit 1
  fi
  if curl -fsS --max-time 5 "${CURL_AUTH[@]}" "http://${PROBE_HOST}:${PORT}/v1/models" >/dev/null 2>&1; then
    CLEANUP_API_KEY=0
    echo "[OK] HyperFlare is ready at http://${PROBE_HOST}:${PORT}/v1 (model: ${SERVED_MODEL_NAME}) in ${ELAPSED}s!"
    echo "Follow logs with: journalctl --user -u ${FLARE_SERVICE}.service -f"
    exit 0
  fi
  sleep 2
  ELAPSED=$((ELAPSED + 2))
done

echo "ERROR: Timed out after ${MAX_WAIT}s waiting for HyperFlare. Check logs: journalctl --user -u ${FLARE_SERVICE}.service -f" >&2
exit 1
