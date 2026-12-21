#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

if [[ ! -f "$MODEL_DIR/params.json" || ! -f "$MODEL_DIR/tekken.json" ]]; then
  echo "ERROR: Model checkpoint not found in $MODEL_DIR." >&2
  echo "Run ./scripts/download.sh first (or set MODEL_DIR in .env)." >&2
  exit 1
fi

if [[ "$PULL_IMAGE" == "1" ]]; then
  echo "Pulling $IMAGE..."
  docker pull "$IMAGE"
fi

if docker inspect "$CONTAINER_NAME" >/dev/null 2>&1; then
  echo "Stopping existing container $CONTAINER_NAME..."
  docker rm -f "$CONTAINER_NAME" >/dev/null
fi

VLLM_ARGS=(
  /model
  --served-model-name "$SERVED_MODEL_NAME"
  --host "$HOST"
  --port "$PORT"
  --tokenizer-mode mistral
  --config-format mistral
  --tensor-parallel-size 1
  --gpu-memory-utilization "$GPU_MEMORY_UTILIZATION"
  --max-model-len "$MAX_MODEL_LEN"
  --enable-auto-tool-choice
  --tool-call-parser mistral
  --reasoning-parser mistral
)

if (( MTP_TOKENS > 0 )); then
  VLLM_ARGS+=(--speculative-config "{\"method\":\"mtp\",\"num_speculative_tokens\":${MTP_TOKENS}}")
fi

if [[ "$TEXT_ONLY" == "1" ]]; then
  VLLM_ARGS+=(--language-model-only)
fi

if [[ -n "$API_KEY" ]]; then
  VLLM_ARGS+=(--api-key "$API_KEY")
fi

echo "Starting $CONTAINER_NAME ($IMAGE)..."
echo "  Model:   $MODEL_DIR -> $SERVED_MODEL_NAME"
echo "  Listen:  http://${HOST}:${PORT}/v1"
echo "  Context: $MAX_MODEL_LEN (GMU=$GPU_MEMORY_UTILIZATION, MTP=$MTP_TOKENS, TEXT_ONLY=$TEXT_ONLY)"

docker run -d \
  --name "$CONTAINER_NAME" \
  --restart unless-stopped \
  --gpus all \
  --ipc=host \
  --network host \
  --ulimit memlock=-1 \
  --ulimit stack=67108864 \
  -e PYTORCH_CUDA_ALLOC_CONF=expandable_segments:True \
  -v "$MODEL_DIR":/model:ro \
  "$IMAGE" \
  "${VLLM_ARGS[@]}" >/dev/null

echo "Waiting for vLLM health endpoint on http://127.0.0.1:${PORT}/health (usually 60–180s)..."
MAX_WAIT=360
ELAPSED=0
while (( ELAPSED < MAX_WAIT )); do
  if ! docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null | grep -qx "true"; then
    echo "ERROR: Container $CONTAINER_NAME exited during startup. Last 60 log lines:" >&2
    docker logs --tail 60 "$CONTAINER_NAME" >&2 || true
    exit 1
  fi
  if curl -fsS "http://127.0.0.1:${PORT}/health" >/dev/null 2>&1; then
    echo "[OK] vLLM is ready at http://127.0.0.1:${PORT}/v1 (model: ${SERVED_MODEL_NAME}) in ${ELAPSED}s!"
    echo "Follow logs with: docker logs -f $CONTAINER_NAME"
    exit 0
  fi
  sleep 3
  ELAPSED=$((ELAPSED + 3))
done

echo "ERROR: Timed out after ${MAX_WAIT}s waiting for /health. Check logs: docker logs -f $CONTAINER_NAME" >&2
exit 1
