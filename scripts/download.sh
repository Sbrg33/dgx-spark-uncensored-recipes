#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

mkdir -p "$MODEL_DIR"

echo "Downloading $HF_REPO -> $MODEL_DIR"
echo "Note: Excluding abliteration_edit.safetensors (~1 MB metadata file; abliteration is baked into the 4 shards)."

if command -v hf >/dev/null 2>&1; then
  hf download "$HF_REPO" \
    --exclude "abliteration_edit.safetensors" \
    --local-dir "$MODEL_DIR"
elif command -v huggingface-cli >/dev/null 2>&1; then
  huggingface-cli download "$HF_REPO" \
    --exclude "abliteration_edit.safetensors" \
    --local-dir "$MODEL_DIR"
else
  echo "ERROR: Neither 'hf' nor 'huggingface-cli' is installed." >&2
  echo "Install with: uv tool install huggingface-hub  (or: pip install -U huggingface_hub)" >&2
  exit 1
fi

# Remove extra metadata safetensors if it somehow existed from an earlier download
if [[ -f "$MODEL_DIR/abliteration_edit.safetensors" ]]; then
  echo "Removing extra non-weight file: $MODEL_DIR/abliteration_edit.safetensors"
  rm -f "$MODEL_DIR/abliteration_edit.safetensors"
fi

REQUIRED_FILES=(
  "params.json"
  "tekken.json"
  "consolidated.safetensors.index.json"
  "consolidated-00001-of-00004.safetensors"
  "consolidated-00002-of-00004.safetensors"
  "consolidated-00003-of-00004.safetensors"
  "consolidated-00004-of-00004.safetensors"
)

echo "Verifying checkpoint files in $MODEL_DIR..."
for f in "${REQUIRED_FILES[@]}"; do
  if [[ ! -s "$MODEL_DIR/$f" ]]; then
    echo "ERROR: Missing or empty required file: $MODEL_DIR/$f" >&2
    exit 1
  fi
done

echo "[OK] All 7 required Mistral 5 Nano checkpoint files verified in $MODEL_DIR."
