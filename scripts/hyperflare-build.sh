#!/usr/bin/env bash
# Build the pinned NVIDIA HyperFlare + FlashInfer b12x + sxuff GB10 stack for Mistral 5 Nano.
set -euo pipefail

# shellcheck source=common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

for cmd in git cargo python3 nvcc; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: Required build tool '$cmd' not found in PATH." >&2
    exit 1
  fi
done

mkdir -p "$FLARE_ROOT"
cd "$FLARE_ROOT"

echo "=== 1. Python 3.12 virtualenv + PyTorch cu132 + Triton ==="
PYTHON_BIN="${PYTHON_BIN:-$(command -v python3.12 || command -v python3)}"
if [[ ! -d "$FLARE_ROOT/.venv" ]]; then
  "$PYTHON_BIN" -m venv "$FLARE_ROOT/.venv"
fi
VENV_PY="$FLARE_ROOT/.venv/bin/python"
VENV_PIP="$FLARE_ROOT/.venv/bin/pip"

"$VENV_PIP" install -U pip setuptools wheel maturin
"$VENV_PIP" install --pre "torch==2.14.1" "triton==3.8.0" \
  --index-url https://download.pytorch.org/whl/cu132 || \
  "$VENV_PIP" install --pre torch triton --index-url https://download.pytorch.org/whl/nightly/cu132

echo "=== 2. Clone & build NVIDIA/hyperflare-inference @ f8be69c ==="
if [[ ! -d "$FLARE_ROOT/hyperflare" ]]; then
  git clone https://github.com/NVIDIA/hyperflare-inference.git "$FLARE_ROOT/hyperflare"
fi
(
  cd "$FLARE_ROOT/hyperflare"
  git fetch origin
  git checkout f8be69c
  cd flare-cli
  cargo build --release
)

echo "=== 3. Build flare_heliopause Python extension ==="
mkdir -p "$FLARE_ROOT/pyext"
(
  cd "$FLARE_ROOT/hyperflare/heliopause"
  VIRTUAL_ENV="$FLARE_ROOT/.venv" maturin develop --release || \
    "$VENV_PIP" install --no-build-isolation --no-deps .
)

echo "=== 4. Clone sxuff/mistral5-nano-single-spark patches ==="
if [[ ! -d "$FLARE_ROOT/sxuff-recipe" ]]; then
  git clone https://github.com/sxuff/mistral5-nano-single-spark.git "$FLARE_ROOT/sxuff-recipe"
else
  (cd "$FLARE_ROOT/sxuff-recipe" && git pull --ff-only)
fi

echo "=== 5. Clone k3wio/hyperflare-recipes + stack PRs #527, #524, #522 + sxuff patches ==="
if [[ ! -d "$FLARE_ROOT/recipes" ]]; then
  git clone https://github.com/k3wio/hyperflare-recipes.git "$FLARE_ROOT/recipes"
  (
    cd "$FLARE_ROOT/recipes"
    git fetch origin pull/527/head:pr-527 pull/524/head:pr-524 pull/522/head:pr-522
    git checkout -B spark-nano-stacked main
    git merge --no-edit pr-527 pr-524 pr-522
    git am "$FLARE_ROOT"/sxuff-recipe/patches/0*.patch
  )
else
  echo "  -> $FLARE_ROOT/recipes already exists (skipping clone/patch; delete it to rebuild cleanly)."
fi

echo "=== 6. Clone k3wio/flashinfer + stack PRs #594, #591, #592, #593 + pinned CCCL ==="
if [[ ! -d "$FLARE_ROOT/flashinfer" ]]; then
  git clone https://github.com/k3wio/flashinfer.git "$FLARE_ROOT/flashinfer"
  (
    cd "$FLARE_ROOT/flashinfer"
    git fetch origin pull/594/head:pr-594 pull/591/head:pr-591 pull/592/head:pr-592 pull/593/head:pr-593
    git checkout -B spark-nano-stacked main
    git merge --no-edit pr-594 pr-591 pr-592 pr-593
    git submodule update --init 3rdparty/cccl 3rdparty/cutlass 3rdparty/spdlog || true
    if [[ -d 3rdparty/cccl ]]; then
      (cd 3rdparty/cccl && git fetch origin 16bd510c && git checkout 16bd510c) || true
    fi
    mkdir -p flashinfer/data
    for d in csrc include; do
      [[ -e "flashinfer/data/$d" ]] || ln -s "../../$d" "flashinfer/data/$d"
    done
    for d in cccl cutlass spdlog; do
      [[ -e "flashinfer/data/$d" || ! -d "3rdparty/$d" ]] || ln -s "../../3rdparty/$d" "flashinfer/data/$d"
    done
  )
else
  echo "  -> $FLARE_ROOT/flashinfer already exists (skipping clone/patch; delete it to rebuild cleanly)."
fi

echo "[OK] NVIDIA HyperFlare stack built under $FLARE_ROOT."
echo "Next step: ./scripts/hyperflare-export.sh"
