#!/usr/bin/env bash
# Export OpenUncensored/NemoChonk-Nano-95B-A7B-Uncensored to a native HyperFlare core
# using official upstream local-inference-lab/hyperflare-recipes (main).
# Modes (via FLARE_MODE):
#   OPT1  (default): 100% lossless target (BF16/MXFP8/MXFP4, MTP k=3, NVFP4 draft head) -> 45-51 tok/s
#   OPT2a          : 8-bit MXFP8 GDP + untouched BF16 lm_head, MTP k=3                  -> 52.5-54 tok/s
#   OPT3           : 8-bit MXFP8 GDP + untouched BF16 lm_head, MTP k=7                  -> 54-62 tok/s (78 peak)
set -euo pipefail

# shellcheck source=common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

IGNITION_BIN="$FLARE_ROOT/recipes/.venv/bin/ignition"
if [[ ! -x "$IGNITION_BIN" ]]; then
  echo "ERROR: ignition CLI not found at $IGNITION_BIN. Run ./scripts/hyperflare-build.sh first." >&2
  exit 1
fi

if [[ ! -f "$MODEL_DIR/params.json" || ! -f "$MODEL_DIR/tekken.json" ]]; then
  echo "ERROR: Model checkpoint not found in $MODEL_DIR. Run ./scripts/download.sh first." >&2
  exit 1
fi

if ! systemctl --user show-environment >/dev/null 2>&1; then
  echo "ERROR: systemd --user session is not reachable (check XDG_RUNTIME_DIR / DBus over SSH)." >&2
  exit 1
fi

case "$FLARE_MODE" in
  OPT1)
    GDP_QUANT="off"
    MTP_DRAFT_TOKENS="${MTP_DRAFT_TOKENS:-3}"
    DRAFT_HEAD_QUANT="${DRAFT_HEAD_QUANT:-nvfp4}"
    ;;
  OPT2a)
    GDP_QUANT="mxfp8"
    MTP_DRAFT_TOKENS="${MTP_DRAFT_TOKENS:-3}"
    DRAFT_HEAD_QUANT="${DRAFT_HEAD_QUANT:-nvfp4}"
    ;;
  OPT3)
    GDP_QUANT="mxfp8"
    MTP_DRAFT_TOKENS="${MTP_DRAFT_TOKENS:-7}"
    DRAFT_HEAD_QUANT="${DRAFT_HEAD_QUANT:-nvfp4}"
    ;;
  *)
    echo "ERROR: Unknown FLARE_MODE='$FLARE_MODE' (expected OPT1, OPT2a, or OPT3)." >&2
    exit 1
    ;;
esac

mkdir -p "$FLARE_ROOT"

# Create a clean symlinked staging directory so we never mutate MODEL_DIR
# and abliteration_edit.safetensors stays excluded.
STAGE_DIR="$FLARE_ROOT/model-stage"
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR"
for item in "$MODEL_DIR"/*; do
  base="$(basename "$item")"
  [[ "$base" == "abliteration_edit.safetensors" ]] && continue
  ln -s "$item" "$STAGE_DIR/$base"
done
if [[ ! -f "$STAGE_DIR/config.json" ]]; then
  printf '{"architectures": ["Mistral5ForConditionalGeneration"]}\n' > "$STAGE_DIR/config.json"
fi
if [[ -f "$STAGE_DIR/consolidated.safetensors.index.json" && ! -e "$STAGE_DIR/model.safetensors.index.json" ]]; then
  ln -s consolidated.safetensors.index.json "$STAGE_DIR/model.safetensors.index.json"
fi

EXPORT_ARGS=(
  "$IGNITION_BIN" export "$STAGE_DIR"
  --repo-id "$HF_REPO"
  --gpus 0
  --max-concurrency "$FLARE_MAX_CONCURRENCY"
  --image-concurrency "$FLARE_IMAGE_CONCURRENCY"
  --prefill-chunk-size 4096
  --mtp-draft-tokens "$MTP_DRAFT_TOKENS"
  --speculative-token-capacity 64
  --autotune-effort "$FLARE_AUTOTUNE_EFFORT"
  --verbose
)

if [[ "$GDP_QUANT" == "mxfp8" ]]; then
  EXPORT_ARGS+=(--gdp-quantization mxfp8)
fi

if [[ -n "$DRAFT_HEAD_QUANT" && "$DRAFT_HEAD_QUANT" != "none" ]]; then
  EXPORT_ARGS+=(--draft-head-quantization "$DRAFT_HEAD_QUANT")
fi

ENV_ARGS=(
  --setenv="HOME=$HOME"
  --setenv="PYTORCH_CUDA_ALLOC_CONF=max_split_size_mb:48"
  --setenv="PYTHONUNBUFFERED=1"
)
if [[ -n "${CUDA_HOME:-}" ]]; then
  ENV_ARGS+=(--setenv="CUDA_HOME=$CUDA_HOME")
fi

LOG_FILE="$FLARE_ROOT/export-${FLARE_MODE}.log"
echo "=== Exporting HyperFlare core (upstream main): FLARE_MODE=$FLARE_MODE (GDP=$GDP_QUANT, MTP k=$MTP_DRAFT_TOKENS, draft_head=$DRAFT_HEAD_QUANT) ==="
systemd-run --user --wait --pipe --collect \
  --property=LimitMEMLOCK=infinity \
  "${ENV_ARGS[@]}" \
  "${EXPORT_ARGS[@]}" | tee "$LOG_FILE"

# Record the exact exported core path and MTP depth for this FLARE_MODE so
# hyperflare-start.sh never mixes OPT1/OPT2a/OPT3 cores or other models.
EXPORTED_ENTRY="$(awk '/^Exported cache entry: / { sub(/^Exported cache entry: /, ""); path=$0 } END { print path }' "$LOG_FILE")"
if [[ -n "$EXPORTED_ENTRY" ]]; then
  if [[ -d "$EXPORTED_ENTRY" && -f "$EXPORTED_ENTRY/model.safetensors" ]]; then
    CORE_FILE="$EXPORTED_ENTRY/model.safetensors"
  else
    CORE_FILE="$EXPORTED_ENTRY"
  fi
  printf '%s\n' "$CORE_FILE" > "$FLARE_ROOT/core-${FLARE_MODE}.path"
  printf '%s\n' "$MTP_DRAFT_TOKENS" > "$FLARE_ROOT/core-${FLARE_MODE}.mtp"
  echo "[OK] Recorded exported core for FLARE_MODE=$FLARE_MODE (MTP k=$MTP_DRAFT_TOKENS): $CORE_FILE"
else
  echo "ERROR: Export finished but 'Exported cache entry:' was not found in $LOG_FILE." >&2
  exit 1
fi
