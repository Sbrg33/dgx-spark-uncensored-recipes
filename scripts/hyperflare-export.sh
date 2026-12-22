#!/usr/bin/env bash
# Export MODEL=nano (default) or MODEL=glimmer to a native HyperFlare core
# using official upstream local-inference-lab/hyperflare-recipes (main).
#
# For MODEL=nano (FLARE_MODE):
#   OPT1  (default): 100% lossless target (native MXFP4/MXFP8/BF16, MTP k=3, NVFP4 draft head) -> 45-51 tok/s
#   OPT2a          : 8-bit MXFP8 GDP + untouched BF16 lm_head, MTP k=3                         -> 52.5-54 tok/s
#   OPT3           : 8-bit MXFP8 GDP + untouched BF16 lm_head, MTP k=7                         -> 54-62 tok/s (78 peak)
#
# For MODEL=glimmer (GLIMMER_KV_DTYPE=fp8|bf16):
#   Official #588 muse_glimmer recipe: QAT ModelOpt NVFP4 + 50L Vision + 5-layer DFlash-2 (default 7 drafts)
set -euo pipefail

# shellcheck source=common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

if [[ "$MODEL" == "all" ]]; then
  echo "ERROR: Export one model at a time: MODEL=nano ./scripts/hyperflare-export.sh  or  MODEL=glimmer ./scripts/hyperflare-export.sh" >&2
  exit 1
fi

IGNITION_BIN="$FLARE_ROOT/recipes/.venv/bin/ignition"
if [[ ! -x "$IGNITION_BIN" ]]; then
  echo "ERROR: ignition CLI not found at $IGNITION_BIN. Run ./scripts/hyperflare-build.sh first." >&2
  exit 1
fi

if ! systemctl --user show-environment >/dev/null 2>&1; then
  echo "ERROR: systemd --user session is not reachable (check XDG_RUNTIME_DIR / DBus over SSH)." >&2
  exit 1
fi

mkdir -p "$FLARE_ROOT"

EXPORT_ARGS=()
RECORD_KEY=""
RECORDED_DRAFT_TOKENS=""

if [[ "$MODEL" == "nano" ]]; then
  if [[ ! -f "$NANO_MODEL_DIR/params.json" || ! -f "$NANO_MODEL_DIR/tekken.json" ]]; then
    echo "ERROR: Mistral 5 Nano checkpoint not found in $NANO_MODEL_DIR. Run MODEL=nano ./scripts/download.sh first." >&2
    exit 1
  fi

  case "$FLARE_MODE" in
    OPT1)
      GDP_QUANT="off"
      DRAFT_TOKENS="${MTP_DRAFT_TOKENS:-3}"
      DRAFT_HEAD_QUANT="${DRAFT_HEAD_QUANT:-nvfp4}"
      ;;
    OPT2a)
      GDP_QUANT="mxfp8"
      DRAFT_TOKENS="${MTP_DRAFT_TOKENS:-3}"
      DRAFT_HEAD_QUANT="${DRAFT_HEAD_QUANT:-nvfp4}"
      ;;
    OPT3)
      GDP_QUANT="mxfp8"
      DRAFT_TOKENS="${MTP_DRAFT_TOKENS:-7}"
      DRAFT_HEAD_QUANT="${DRAFT_HEAD_QUANT:-nvfp4}"
      ;;
    *)
      echo "ERROR: Unknown FLARE_MODE='$FLARE_MODE' (expected OPT1, OPT2a, or OPT3)." >&2
      exit 1
      ;;
  esac

  # Clean symlinked staging dir so MODEL_DIR is never mutated and metadata stays excluded.
  STAGE_DIR="$FLARE_ROOT/model-stage-nano"
  rm -rf "$STAGE_DIR"
  mkdir -p "$STAGE_DIR"
  for item in "$NANO_MODEL_DIR"/*; do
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
    --repo-id "$NANO_HF_REPO"
    --gpus 0
    --max-concurrency "$FLARE_MAX_CONCURRENCY"
    --image-concurrency "$FLARE_IMAGE_CONCURRENCY"
    --prefill-chunk-size 4096
    --mtp-draft-tokens "$DRAFT_TOKENS"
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

  RECORD_KEY="nano-${FLARE_MODE}"
  RECORDED_DRAFT_TOKENS="$DRAFT_TOKENS"
  echo "=== Exporting HyperFlare core (MODEL=nano, FLARE_MODE=$FLARE_MODE, GDP=$GDP_QUANT, MTP k=$DRAFT_TOKENS, draft_head=$DRAFT_HEAD_QUANT) ==="

elif [[ "$MODEL" == "glimmer" ]]; then
  if [[ ! -f "$GLIMMER_MODEL_DIR/config.json" || ! -f "$GLIMMER_MODEL_DIR/model.safetensors.index.json" ]]; then
    echo "ERROR: Muse Glimmer 1.5 checkpoint not found in $GLIMMER_MODEL_DIR. Run MODEL=glimmer ./scripts/download.sh first." >&2
    exit 1
  fi
  case "$GLIMMER_KV_DTYPE" in
    fp8|bf16) ;;
    *)
      echo "ERROR: Unknown GLIMMER_KV_DTYPE='$GLIMMER_KV_DTYPE' (expected fp8 or bf16)." >&2
      exit 1
      ;;
  esac

  DRAFT_TOKENS="${MTP_DRAFT_TOKENS:-$GLIMMER_FLARE_DRAFT_TOKENS}"

  if (( DRAFT_TOKENS > 0 )); then
    if [[ ! -s "$GLIMMER_MODEL_DIR/assistant/config.json" || ! -s "$GLIMMER_MODEL_DIR/assistant/model.safetensors" ]]; then
      echo "ERROR: DFlash-2 assistant not found in $GLIMMER_MODEL_DIR/assistant. Run MODEL=glimmer ./scripts/download.sh first." >&2
      exit 1
    fi
  fi

  # Clean symlinked staging dir (includes co-located assistant/ for DFlash-2, excludes oblique-ablation.safetensors).
  STAGE_DIR="$FLARE_ROOT/model-stage-glimmer"
  rm -rf "$STAGE_DIR"
  mkdir -p "$STAGE_DIR"
  for item in "$GLIMMER_MODEL_DIR"/*; do
    base="$(basename "$item")"
    [[ "$base" == "oblique-ablation.safetensors" ]] && continue
    ln -s "$item" "$STAGE_DIR/$base"
  done

  EXPORT_ARGS=(
    "$IGNITION_BIN" export "$STAGE_DIR"
    --repo-id "$GLIMMER_HF_REPO"
    --gpus 0
    --max-concurrency "$FLARE_MAX_CONCURRENCY"
    --image-concurrency "$FLARE_IMAGE_CONCURRENCY"
    --prefill-chunk-size 2048
    --kv-cache-dtype "$GLIMMER_KV_DTYPE"
    --mtp-draft-tokens "$DRAFT_TOKENS"
    --speculative-token-capacity 64
    --autotune-effort "$FLARE_AUTOTUNE_EFFORT"
    --verbose
  )

  RECORD_KEY="glimmer-${GLIMMER_KV_DTYPE}"
  RECORDED_DRAFT_TOKENS="$DRAFT_TOKENS"
  echo "=== Exporting HyperFlare core (MODEL=glimmer, KV=$GLIMMER_KV_DTYPE, DFlash-2 drafts=$DRAFT_TOKENS, Vision=50L) ==="
fi

ENV_ARGS=(
  --setenv="HOME=$HOME"
  --setenv="PYTORCH_CUDA_ALLOC_CONF=max_split_size_mb:48"
  --setenv="PYTHONUNBUFFERED=1"
)
if [[ -n "${CUDA_HOME:-}" ]]; then
  ENV_ARGS+=(--setenv="CUDA_HOME=$CUDA_HOME")
fi

LOG_FILE="$FLARE_ROOT/export-${RECORD_KEY}.log"
systemd-run --user --wait --pipe --collect \
  --property=LimitMEMLOCK=infinity \
  "${ENV_ARGS[@]}" \
  "${EXPORT_ARGS[@]}" 2>&1 | tee "$LOG_FILE"

EXPORTED_ENTRY="$(awk '/^Exported cache entry: / { sub(/^Exported cache entry: /, ""); path=$0 } END { print path }' "$LOG_FILE")"
if [[ -n "$EXPORTED_ENTRY" ]]; then
  if [[ -d "$EXPORTED_ENTRY" ]]; then
    CORE_FILE="$EXPORTED_ENTRY/model.safetensors"
  else
    CORE_FILE="$EXPORTED_ENTRY"
  fi
  if [[ ! -f "$CORE_FILE" || ! -s "$CORE_FILE" ]]; then
    echo "ERROR: Exported core file is missing or empty: $CORE_FILE (parsed from $LOG_FILE)." >&2
    exit 1
  fi
  printf '%s\n' "$CORE_FILE" > "$FLARE_ROOT/core-${RECORD_KEY}.path"
  printf '%s\n' "$RECORDED_DRAFT_TOKENS" > "$FLARE_ROOT/core-${RECORD_KEY}.mtp"
  echo "[OK] Recorded exported core for ${RECORD_KEY} (drafts=${RECORDED_DRAFT_TOKENS}): $CORE_FILE"
else
  echo "ERROR: Export finished but 'Exported cache entry:' was not found in $LOG_FILE." >&2
  exit 1
fi
