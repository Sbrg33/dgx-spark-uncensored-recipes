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

_abs_path() {
  local p="${1/#\~/$HOME}"
  if [[ "$p" != /* ]]; then
    p="$PWD/$p"
  fi
  if command -v realpath >/dev/null 2>&1; then
    realpath -m "$p" 2>/dev/null || printf '%s' "$p"
  else
    printf '%s' "$p"
  fi
}

HF_REPO="${HF_REPO:-OpenUncensored/NemoChonk-Nano-95B-A7B-Uncensored}"
MODEL_DIR="$(_abs_path "${MODEL_DIR:-$HOME/models/nemochonk-openuncensored}")"

# Shared API settings
HOST="${HOST:-0.0.0.0}"
PORT="${PORT:-8000}"
SERVED_MODEL_NAME="${SERVED_MODEL_NAME:-nemochonk-nano}"
API_KEY="${API_KEY:-}"

# Host to probe locally in start/verify scripts
if [[ -z "$HOST" || "$HOST" == "0.0.0.0" || "$HOST" == "::" ]]; then
  PROBE_HOST="127.0.0.1"
elif [[ "$HOST" == *:* && "$HOST" != \[*\] ]]; then
  PROBE_HOST="[$HOST]"
else
  PROBE_HOST="$HOST"
fi

# vLLM Nightly settings
IMAGE="${IMAGE:-vllm/vllm-openai:nightly}"
PULL_IMAGE="${PULL_IMAGE:-1}"
CONTAINER_NAME="${CONTAINER_NAME:-nemochonk-nano-vllm}"
GPU_MEMORY_UTILIZATION="${GPU_MEMORY_UTILIZATION:-0.65}"
MAX_MODEL_LEN="${MAX_MODEL_LEN:-262144}"
MTP_TOKENS="${MTP_TOKENS:-3}"
TEXT_ONLY="${TEXT_ONLY:-0}"

# NVIDIA HyperFlare settings
FLARE_ROOT="$(_abs_path "${FLARE_ROOT:-$HOME/mistral5-nano-flare}")"
FLARE_SERVICE="${FLARE_SERVICE:-nemochonk-hyperflare}"
FLARE_MODE="${FLARE_MODE:-OPT1}"
FLARE_MEMORY_LIMIT="${FLARE_MEMORY_LIMIT:-110G}"
FLARE_SCHEDULER_POLICY="${FLARE_SCHEDULER_POLICY:-balanced}"
FLARE_AUTOTUNE_EFFORT="${FLARE_AUTOTUNE_EFFORT:-default}"
FLARE_MAX_CONCURRENCY="${FLARE_MAX_CONCURRENCY:-4}"
FLARE_IMAGE_CONCURRENCY="${FLARE_IMAGE_CONCURRENCY:-2}"
