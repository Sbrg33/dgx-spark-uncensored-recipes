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
    warn "Only ${MEM_AVAIL_GIB} GiB currently available — stop other GPU/LLM processes before starting a server"
  fi
else
  warn "Could not read /proc/meminfo (not running on Linux?)"
fi

if command -v nvidia-smi >/dev/null 2>&1; then
  GPU_NAME="$(nvidia-smi --query-gpu=name --format=csv,noheader | head -n1 | xargs)"
  DRIVER_VER="$(nvidia-smi --query-gpu=driver_version --format=csv,noheader | head -n1 | xargs)"
  DRIVER_MAJOR="${DRIVER_VER%%.*}"
  ok "GPU: ${GPU_NAME:-unknown} | NVIDIA Driver: ${DRIVER_VER:-unknown}"
  if [[ "$DRIVER_MAJOR" =~ ^[0-9]+$ ]] && (( DRIVER_MAJOR < 595 )); then
    warn "Driver ${DRIVER_VER} (< 595; R580 fails) may hit cudaErrorUnsupportedPtxVersion on vllm:nightly cu132 wheels. Update DGX OS / driver to R595+ (verified 620.x)."
  fi
else
  fail "nvidia-smi not found"
fi

for tool in curl python3; do
  if command -v "$tool" >/dev/null 2>&1; then
    ok "Core tool present: $tool"
  else
    fail "Required core tool '$tool' not found in PATH"
  fi
done

# Docker is only required for vLLM Nightly (not NVIDIA HyperFlare).
if command -v docker >/dev/null 2>&1; then
  if docker info >/dev/null 2>&1; then
    if docker info --format '{{json .Runtimes}}' 2>/dev/null | grep -qi "nvidia"; then
      ok "Docker daemon reachable with NVIDIA runtime (ready for vLLM Nightly)"
    else
      warn "Docker daemon reachable, but NVIDIA Container Toolkit runtime was not detected (needed for vLLM --gpus all)"
    fi
  else
    if [[ "${REQUIRE_DOCKER:-0}" == "1" ]]; then
      fail "Docker is installed but daemon is not reachable (check permissions / docker group)"
    else
      warn "Docker daemon is not reachable (only needed for vLLM Nightly; NVIDIA HyperFlare does not need Docker)"
    fi
  fi
else
  if [[ "${REQUIRE_DOCKER:-0}" == "1" ]]; then
    fail "docker not found (required when REQUIRE_DOCKER=1)"
  else
    warn "docker not found (only needed for vLLM Nightly; NVIDIA HyperFlare does not need Docker)"
  fi
fi

CHECK_PATH="$MODEL_DIR"
while [[ ! -d "$CHECK_PATH" ]]; do
  CHECK_PATH="$(dirname "$CHECK_PATH")"
done
case "$MODEL" in
  glimmer) NEED_GB=25 ;;
  all)     NEED_GB=100 ;;
  *)       NEED_GB=75 ;;
esac
FREE_GB="$(df -BG "$CHECK_PATH" 2>/dev/null | awk 'NR==2 {gsub(/G/,"",$4); print $4}' || true)"
if [[ -n "$FREE_GB" && "$FREE_GB" =~ ^[0-9]+$ ]]; then
  if (( FREE_GB >= NEED_GB )); then
    ok "Disk space at $CHECK_PATH: ${FREE_GB} GB free (>= ${NEED_GB} GB needed for MODEL=$MODEL)"
  else
    warn "Only ${FREE_GB} GB free at $CHECK_PATH (${NEED_GB} GB recommended for MODEL=$MODEL; verify if weights are already downloaded)"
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
  if ! pkg-config --exists openssl liburing 2>/dev/null; then
    warn "Missing libssl-dev and/or liburing-dev headers for HyperFlare (install: sudo apt-get install -y libssl-dev liburing-dev python3-dev)"
  fi
  if command -v python3 >/dev/null 2>&1; then
    if ! python3 -c 'import pathlib, sysconfig, sys; sys.exit(0 if (pathlib.Path(sysconfig.get_paths()["include"]) / "Python.h").is_file() else 1)' 2>/dev/null; then
      warn "System python3-dev (Python.h) not found; install with 'sudo apt-get install -y python3-dev' if uv uses system Python to build flare-heliopause"
    fi
  fi
else
  warn "Missing HyperFlare build tool(s): ${MISSING_FLARE[*]} (only needed for NVIDIA HyperFlare; install system deps with: sudo apt-get install -y build-essential protobuf-compiler cmake ninja-build pkg-config libssl-dev python3-dev liburing-dev)"
fi

if command -v systemctl >/dev/null 2>&1; then
  if systemctl --user show-environment >/dev/null 2>&1; then
    ok "systemd --user session reachable (for HyperFlare service)"
    if command -v loginctl >/dev/null 2>&1; then
      LINGER="$(loginctl show-user "${USER:-$(id -un)}" -p Linger --value 2>/dev/null || true)"
      if [[ "$LINGER" == "no" ]]; then
        warn "systemd user lingering is disabled (Linger=no); background HyperFlare server may stop on SSH logout. Enable with: sudo loginctl enable-linger ${USER:-$(id -un)}"
      fi
    fi
  else
    warn "systemd --user session is not reachable (check XDG_RUNTIME_DIR / DBus over SSH; required for HyperFlare scripts)"
  fi
fi

echo "=== Summary: ${FAIL} failure(s), ${WARN} warning(s) ==="
if (( FAIL > 0 )); then
  exit 1
fi
