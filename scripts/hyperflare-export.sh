#!/usr/bin/env bash
# Export OpenUncensored/NemoChonk-Nano-95B-A7B-Uncensored to a native HyperFlare core.
# Modes (via FLARE_MODE):
#   OPT1  (default): 100% lossless target (GDP_QUANT=off, MTP k=3, NVFP4 draft head) -> 45-51 tok/s
#   OPT2a          : 8-bit MXFP8 GDP + BF16 lm_head, MTP k=3                         -> 52.5-54 tok/s
#   OPT3           : 8-bit MXFP8 GDP + BF16 lm_head, MTP k=7                         -> 61.8 tok/s coding (78 peak)
set -euo pipefail

# shellcheck source=common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

VENV_PY="$FLARE_ROOT/.venv/bin/python"
if [[ ! -x "$VENV_PY" ]]; then
  echo "ERROR: HyperFlare venv not found at $VENV_PY. Run ./scripts/hyperflare-build.sh first." >&2
  exit 1
fi

if [[ ! -f "$MODEL_DIR/params.json" || ! -f "$MODEL_DIR/tekken.json" ]]; then
  echo "ERROR: Model checkpoint not found in $MODEL_DIR. Run ./scripts/download.sh first." >&2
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

# Create a clean symlinked staging directory so we don't mutate MODEL_DIR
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

PYTHONPATH_VAL="$FLARE_ROOT/pyext:$FLARE_ROOT/hyperflare:$FLARE_ROOT/recipes:$FLARE_ROOT/flashinfer/flashinfer/experimental:$FLARE_ROOT/flashinfer"

EXPORT_ARGS=(
  "$VENV_PY" -m hyperflare_recipes.cli export "$STAGE_DIR"
  --repo-id mistralai/NemoChonk-Nano-95B-A7B-Preview
  --gpus 0
  --max-concurrency "$FLARE_MAX_CONCURRENCY"
  --image-concurrency "$FLARE_IMAGE_CONCURRENCY"
  --prefill-chunk-size 4096
  --mtp-draft-tokens "$MTP_DRAFT_TOKENS"
  --speculative-token-capacity 64
  --autotune-effort "$FLARE_AUTOTUNE_EFFORT"
  --verbose
)

if [[ -n "$DRAFT_HEAD_QUANT" && "$DRAFT_HEAD_QUANT" != "none" ]]; then
  EXPORT_ARGS+=(--draft-head-quantization "$DRAFT_HEAD_QUANT")
fi

ENV_ARGS=(
  --setenv="PYTHONPATH=$PYTHONPATH_VAL"
  --setenv="PYTORCH_CUDA_ALLOC_CONF=max_split_size_mb:48"
  --setenv="PYTHONUNBUFFERED=1"
)
if [[ "$GDP_QUANT" == "mxfp8" ]]; then
  ENV_ARGS+=(--setenv="MISTRAL5_GDP_QUANT=mxfp8")
fi

echo "=== Exporting HyperFlare core: FLARE_MODE=$FLARE_MODE (GDP=$GDP_QUANT, MTP k=$MTP_DRAFT_TOKENS, draft_head=$DRAFT_HEAD_QUANT) ==="
exec systemd-run --user --wait --pipe --collect \
  --property=LimitMEMLOCK=infinity \
  "${ENV_ARGS[@]}" \
  "${EXPORT_ARGS[@]}"
