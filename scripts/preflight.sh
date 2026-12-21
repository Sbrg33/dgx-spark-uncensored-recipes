#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

FAIL=0
WARN=0

ok()   { printf "[OK]   %s\n" "$*"; }
warn() { printf "[WARN] %s\n" "$*"; WARN=$((WARN + 1)); }
fail() { printf "[FAIL] %s\n" "$*"; FAIL=$((FAIL + 1)); }

echo "=== DGX Spark Preflight Check ==="

ARCH="$(uname -m)"
if [[ "$ARCH" == "aarch64" || "$ARCH" == "arm64" ]]; then
  ok "Architecture: $ARCH"
else
  warn "Architecture is $ARCH (DGX Spark is aarch64; x86_64 works too if you have >=80 GB VRAM)"
fi

if [[ -r /proc/meminfo ]]; then
  MEM_TOTAL_KB="$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)"
  MEM_AVAIL_KB="$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)"
  MEM_TOTAL_GIB=$(( MEM_TOTAL_KB / 1024 / 1024 ))
  MEM_AVAIL_GIB=$(( MEM_AVAIL_KB / 1024 / 1024 ))
  if (( MEM_TOTAL_GIB >= 100 )); then
    ok "System memory: ${MEM_TOTAL_GIB} GiB total (${MEM_AVAIL_GIB} GiB available)"
  else
    fail "Only ${MEM_TOTAL_GIB} GiB total memory detected (128 GB DGX Spark required; model needs ~60 GiB + KV cache)"
  fi
  if (( MEM_AVAIL_GIB < 75 )); then
    warn "Only ${MEM_AVAIL_GIB} GiB currently available — stop other GPU/LLM processes before starting vLLM"
  fi
else
  warn "Could not read /proc/meminfo (not running on Linux?)"
fi

if command -v nvidia-smi >/dev/null 2>&1; then
  GPU_NAME="$(nvidia-smi --query-gpu=name --format=csv,noheader | head -n1 | xargs)"
  DRIVER_VER="$(nvidia-smi --query-gpu=driver_version --format=csv,noheader | head -n1 | xargs)"
  DRIVER_MAJOR="${DRIVER_VER%%.*}"
  ok "GPU: ${GPU_NAME:-unknown} | NVIDIA Driver: ${DRIVER_VER:-unknown}"
  if [[ "$DRIVER_MAJOR" =~ ^[0-9]+$ ]] && (( DRIVER_MAJOR < 600 )); then
    warn "Driver ${DRIVER_VER} (< 600 / R580) may hit cudaErrorUnsupportedPtxVersion on vllm:nightly cu132 wheels. Update DGX OS / driver to 620.x+ if vLLM fails at startup."
  fi
else
  fail "nvidia-smi not found"
fi

if command -v docker >/dev/null 2>&1; then
  if docker info >/dev/null 2>&1; then
    ok "Docker daemon reachable"
  else
    fail "Docker is installed but daemon is not reachable (check permissions / docker group)"
  fi
else
  fail "docker not found"
fi

CHECK_PATH="$MODEL_DIR"
while [[ ! -d "$CHECK_PATH" ]]; do
  CHECK_PATH="$(dirname "$CHECK_PATH")"
done
FREE_GB="$(df -BG "$CHECK_PATH" 2>/dev/null | awk 'NR==2 {gsub(/G/,"",$4); print $4}' || true)"
if [[ -n "$FREE_GB" && "$FREE_GB" =~ ^[0-9]+$ ]]; then
  if (( FREE_GB >= 75 )); then
    ok "Disk space at $CHECK_PATH: ${FREE_GB} GB free (>= 75 GB needed)"
  else
    warn "Only ${FREE_GB} GB free at $CHECK_PATH (model weights alone are ~63.3 GB; verify if weights are already downloaded)"
  fi
fi

if command -v hf >/dev/null 2>&1; then
  ok "Hugging Face CLI found: $(command -v hf)"
elif command -v huggingface-cli >/dev/null 2>&1; then
  ok "Hugging Face CLI found: $(command -v huggingface-cli)"
else
  warn "Neither 'hf' nor 'huggingface-cli' found. Install before download: uv tool install huggingface-hub (or pip install -U huggingface_hub)"
fi

MISSING_FLARE=()
for tool in git cargo uv nvcc protoc cmake ninja pkg-config systemd-run; do
  command -v "$tool" >/dev/null 2>&1 || MISSING_FLARE+=("$tool")
done
if (( ${#MISSING_FLARE[@]} == 0 )); then
  ok "NVIDIA HyperFlare build tools present (git, cargo, uv, nvcc, protoc, cmake, ninja, pkg-config, systemd-run)"
else
  warn "Missing HyperFlare build tool(s): ${MISSING_FLARE[*]} (only needed for NVIDIA HyperFlare; install system deps with: sudo apt-get install -y build-essential protobuf-compiler cmake ninja-build pkg-config libssl-dev liburing-dev)"
fi

echo "=== Summary: ${FAIL} failure(s), ${WARN} warning(s) ==="
if (( FAIL > 0 )); then
  exit 1
fi
