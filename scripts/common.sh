#!/usr/bin/env bash
# Shared configuration loader (sourced by scripts/*).
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

if [[ -f "$REPO_ROOT/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$REPO_ROOT/.env"
  set +a
fi

HF_REPO="${HF_REPO:-OpenUncensored/NemoChonk-Nano-95B-A7B-Uncensored}"
MODEL_DIR="${MODEL_DIR:-$HOME/models/nemochonk-openuncensored}"
# Expand leading ~ if set via .env
MODEL_DIR="${MODEL_DIR/#\~/$HOME}"

IMAGE="${IMAGE:-vllm/vllm-openai:nightly}"
PULL_IMAGE="${PULL_IMAGE:-1}"
CONTAINER_NAME="${CONTAINER_NAME:-nemochonk-nano-vllm}"

HOST="${HOST:-0.0.0.0}"
PORT="${PORT:-8000}"
SERVED_MODEL_NAME="${SERVED_MODEL_NAME:-nemochonk-nano}"

GPU_MEMORY_UTILIZATION="${GPU_MEMORY_UTILIZATION:-0.65}"
MAX_MODEL_LEN="${MAX_MODEL_LEN:-262144}"
MTP_TOKENS="${MTP_TOKENS:-3}"
TEXT_ONLY="${TEXT_ONLY:-0}"
API_KEY="${API_KEY:-}"
