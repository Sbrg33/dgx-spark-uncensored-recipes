#!/usr/bin/env bash
# Build official upstream NVIDIA HyperFlare (main) + local-inference-lab/hyperflare-recipes (main).
set -euo pipefail

# shellcheck source=common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

for cmd in git cargo uv nvcc; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: Required build tool '$cmd' not found in PATH." >&2
    if [[ "$cmd" == "uv" ]]; then
      echo "Install uv with: curl -LsSf https://astral.sh/uv/install.sh | sh" >&2
    elif [[ "$cmd" == "cargo" ]]; then
      echo "Install Rust (>= 1.88) with: curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh" >&2
    fi
    exit 1
  fi
done

mkdir -p "$FLARE_ROOT"
cd "$FLARE_ROOT"

echo "=== 1. Clone/update & build official NVIDIA/hyperflare-inference (main) ==="
if [[ ! -d "$FLARE_ROOT/hyperflare" ]]; then
  git clone https://github.com/NVIDIA/hyperflare-inference.git "$FLARE_ROOT/hyperflare"
else
  (cd "$FLARE_ROOT/hyperflare" && git fetch origin && git checkout main && git pull --ff-only)
fi
(
  cd "$FLARE_ROOT/hyperflare/flare-cli"
  cargo build --release
)

echo "=== 2. Clone/update & sync official local-inference-lab/hyperflare-recipes (main) ==="
if [[ ! -d "$FLARE_ROOT/recipes" ]]; then
  git clone https://github.com/local-inference-lab/hyperflare-recipes.git "$FLARE_ROOT/recipes"
else
  (cd "$FLARE_ROOT/recipes" && git fetch origin && git checkout main && git pull --ff-only)
fi

(
  cd "$FLARE_ROOT/recipes"
  # uv sync pulls ignition[prepare] + flare-heliopause (NVIDIA/hyperflare-inference@main),
  # flashinfer-python (local-inference-lab/flashinfer@main), and pinned PyTorch cu132 / CUDA deps.
  if [[ -d .venv && -f scripts/dev_env.py ]]; then
    uv sync
    .venv/bin/python scripts/dev_env.py upgrade
  else
    uv sync
  fi
)

echo "[OK] Official upstream NVIDIA HyperFlare stack built under $FLARE_ROOT."
echo "  flare binary: $FLARE_ROOT/hyperflare/flare-cli/target/release/flare"
echo "  ignition CLI: $FLARE_ROOT/recipes/.venv/bin/ignition"
echo "Next step: ./scripts/hyperflare-export.sh"
