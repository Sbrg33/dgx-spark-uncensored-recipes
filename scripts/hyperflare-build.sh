#!/usr/bin/env bash
# Build official upstream NVIDIA HyperFlare (main) + local-inference-lab/hyperflare-recipes (main).
set -euo pipefail

# shellcheck source=common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

MISSING_TOOLS=()
for cmd in git cargo uv nvcc protoc cmake ninja pkg-config; do
  command -v "$cmd" >/dev/null 2>&1 || MISSING_TOOLS+=("$cmd")
done
if (( ${#MISSING_TOOLS[@]} > 0 )); then
  echo "ERROR: Missing required build tool(s): ${MISSING_TOOLS[*]}" >&2
  echo "  Quick install on Ubuntu/DGX OS: ./scripts/install-deps.sh" >&2
  echo "  Or manually: sudo apt-get update && sudo apt-get install -y build-essential protobuf-compiler cmake ninja-build pkg-config libssl-dev python3-dev liburing-dev" >&2
  echo "  Install uv:   curl -LsSf https://astral.sh/uv/install.sh | sh" >&2
  echo "  Install Rust: curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh" >&2
  exit 1
fi

CARGO_VER="$(cargo --version 2>/dev/null | awk '{print $2}')"
CARGO_MAJOR="${CARGO_VER%%.*}"
CARGO_MINOR="${CARGO_VER#*.}"; CARGO_MINOR="${CARGO_MINOR%%.*}"
if [[ "$CARGO_MAJOR" =~ ^[0-9]+$ && "$CARGO_MINOR" =~ ^[0-9]+$ ]] && (( CARGO_MAJOR < 1 || (CARGO_MAJOR == 1 && CARGO_MINOR < 88) )); then
  echo "ERROR: cargo >= 1.88 is required by NVIDIA/hyperflare-inference (found ${CARGO_VER})." >&2
  echo "Run ./scripts/install-deps.sh or 'rustup update stable'." >&2
  exit 1
fi

if ! pkg-config --exists openssl liburing 2>/dev/null; then
  echo "WARN: pkg-config did not find openssl and/or liburing dev headers." >&2
  echo "      If the build fails, run: sudo apt-get install -y libssl-dev python3-dev liburing-dev" >&2
fi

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
  cargo build --release --locked
)

echo "=== 2. Clone/update & sync official local-inference-lab/hyperflare-recipes (main) ==="
if [[ ! -d "$FLARE_ROOT/recipes" ]]; then
  git clone https://github.com/local-inference-lab/hyperflare-recipes.git "$FLARE_ROOT/recipes"
else
  (cd "$FLARE_ROOT/recipes" && git fetch origin && git checkout main && git pull --ff-only)
fi

(
  cd "$FLARE_ROOT/recipes"
  # Match upstream scripts/dev_env.py build env so flashinfer-python builds cleanly without pip isolation issues.
  export BUILD_NVEP=0
  export FLASHINFER_BUILD_NO_PIP=1
  if [[ -x .venv/bin/python && -f scripts/dev_env.py ]]; then
    .venv/bin/python scripts/dev_env.py upgrade
  else
    uv sync --extra test
  fi
)

echo "[OK] Official upstream NVIDIA HyperFlare stack built under $FLARE_ROOT."
echo "  flare binary: $FLARE_ROOT/hyperflare/flare-cli/target/release/flare"
echo "  ignition CLI: $FLARE_ROOT/recipes/.venv/bin/ignition"
echo "Next step: MODEL=nano ./scripts/hyperflare-export.sh  (and/or MODEL=glimmer ./scripts/hyperflare-export.sh)"
