#!/usr/bin/env bash
# Idempotent prerequisite installer for a fresh NVIDIA DGX Spark (Ubuntu / DGX OS).
# Installs only what is missing: native apt build headers (for HyperFlare), uv, hf CLI, and Rust >= 1.88.
# Does NOT touch existing model weights, exported cores, Docker, or NVIDIA drivers/CUDA toolkit.
set -euo pipefail

# shellcheck source=common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

echo "=== DGX Spark Prerequisite Setup (idempotent) ==="

# 1. Native Ubuntu/DGX OS build packages (needed for NVIDIA HyperFlare & flare-heliopause)
APT_PKGS=(
  build-essential
  curl
  git
  protobuf-compiler
  cmake
  ninja-build
  pkg-config
  libssl-dev
  python3-dev
  liburing-dev
)

if command -v apt-get >/dev/null 2>&1 && command -v dpkg-query >/dev/null 2>&1; then
  MISSING_PKGS=()
  for pkg in "${APT_PKGS[@]}"; do
    if ! dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -qx "install ok installed"; then
      MISSING_PKGS+=("$pkg")
    fi
  done
  if (( ${#MISSING_PKGS[@]} > 0 )); then
    echo "Installing missing system packages via apt: ${MISSING_PKGS[*]}"
    if [[ "$(id -u)" -eq 0 ]]; then
      apt-get update && apt-get install -y "${MISSING_PKGS[@]}"
    else
      sudo apt-get update && sudo apt-get install -y "${MISSING_PKGS[@]}"
    fi
  else
    echo "[OK] All required apt build packages are already installed."
  fi
else
  echo "[WARN] apt-get/dpkg-query not detected; ensure native build tools are installed manually:" >&2
  echo "       ${APT_PKGS[*]}" >&2
fi

# 2. uv (Python environment & tool manager used by hyperflare-recipes and hf CLI)
if ! command -v uv >/dev/null 2>&1; then
  echo "Installing uv..."
  curl -LsSf https://astral.sh/uv/install.sh | sh
  export PATH="$HOME/.local/bin:$PATH"
fi
echo "[OK] uv: $(uv --version)"

# 3. Hugging Face CLI (hf)
if ! command -v hf >/dev/null 2>&1 && ! command -v huggingface-cli >/dev/null 2>&1; then
  echo "Installing Hugging Face CLI via uv..."
  uv tool install huggingface-hub
  export PATH="$HOME/.local/bin:$PATH"
fi
echo "[OK] Hugging Face CLI: $(command -v hf || command -v huggingface-cli)"

# 4. Rust toolchain >= 1.88 (required by NVIDIA/hyperflare-inference edition = "2024")
_cargo_ok() {
  command -v cargo >/dev/null 2>&1 || return 1
  local ver major minor
  ver="$(cargo --version | awk '{print $2}')"
  major="${ver%%.*}"
  minor="${ver#*.}"; minor="${minor%%.*}"
  [[ "$major" =~ ^[0-9]+$ && "$minor" =~ ^[0-9]+$ ]] || return 1
  (( major > 1 || (major == 1 && minor >= 88) ))
}

if ! _cargo_ok; then
  if command -v rustup >/dev/null 2>&1; then
    echo "Updating Rust toolchain via rustup (HyperFlare requires cargo >= 1.88)..."
    rustup update stable
    rustup default stable
  else
    echo "Installing Rust toolchain via rustup (HyperFlare requires cargo >= 1.88)..."
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --default-toolchain stable
  fi
  export PATH="$HOME/.cargo/bin:$PATH"
fi
if ! _cargo_ok; then
  echo "ERROR: cargo >= 1.88 is required, found: $(cargo --version 2>/dev/null || echo none)." >&2
  echo "Ensure $HOME/.cargo/bin precedes any older distro cargo on PATH." >&2
  exit 1
fi
echo "[OK] Rust: $(cargo --version)"

# 5. CUDA Toolkit check (do not auto-overwrite DGX OS CUDA/driver)
if command -v nvcc >/dev/null 2>&1; then
  echo "[OK] CUDA compiler: $(nvcc --version | tail -n 1)"
else
  echo "[WARN] nvcc not found on PATH (checked ${CUDA_HOME:-/usr/local/cuda}/bin)." >&2
  echo "       CUDA 13.2 toolkit (nvcc + CUPTI) is required for NVIDIA HyperFlare (not needed for vLLM Docker)." >&2
fi

echo ""
echo "[OK] Prerequisite setup complete. Next step: MODEL=all ./scripts/preflight.sh"
