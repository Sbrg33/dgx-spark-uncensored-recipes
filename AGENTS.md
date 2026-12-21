# Agent Setup Runbook (`AGENTS.md`)

This repository sets up **`OpenUncensored/NemoChonk-Nano-95B-A7B-Uncensored`** (Mistral 5 Nano, 95.2B total / 6.7B active, 100% lossless native MXFP4 + BF16/MXFP8) on a **single 128 GB NVIDIA DGX Spark (GB10, `sm_121`)**.

It supports **two engines** sharing the same downloaded checkpoint:
1. **NVIDIA HyperFlare (`OPT1` default):** **45–51 tok/s** single-user (**100% lossless target**, 4,800 tok/s prefill, full 30L Pixtral Vision + 1M context, ~19s cold boot). Optional `FLARE_MODE=OPT2a` (`52.5–54 tok/s`) / `OPT3` (`54–62 tok/s`, 78 peak) runs 8-bit MXFP8 GDP (+ untouched BF16 `lm_head`). Requires ~30 min Rust + FlashInfer build.
2. **Official vLLM Nightly (`vllm/vllm-openai:nightly`):** **~29–35 tok/s** single-user (**100% lossless**, ~310 tok/s multi-user, full 30L Pixtral Vision + **262K verified** context; 1M experimental). Zero manual compilation (~5 min Docker setup).

**Default choice:** Ask the user if they haven't specified, or default to **NVIDIA HyperFlare (`OPT1`)** for fastest 100% lossless single-user speed (and fall back to **vLLM Nightly** if Rust/CUDA 13.2 build tools are unavailable or the user prefers a quick Docker setup). **Never run both servers at the same time** on one Spark.

---

## Step 1: Preflight Check
Run:
```bash
./scripts/preflight.sh
```
Check the output carefully:
* **RAM:** Must be a **128 GB** DGX Spark (`>= 100 GiB` total RAM). Stop and inform the user if this is a 64 GB machine.
* **Disk space:** Needs at least **75 GB free** on the filesystem holding `MODEL_DIR` (default `$HOME/models/nemochonk-openuncensored`), plus ~20 GB if building HyperFlare.
* **Stop conflicting GPU workloads:** Make sure no other large LLM server (`tensorfold`, `llama-server`, `ollama`, `flare`, or another `vllm` container) is holding GPU memory.
* **Driver warning (vLLM):** `vllm/vllm-openai:nightly` (`cu132`) requires **driver R595+** (verified on **620.x / DGX OS 7.6+**). If `preflight.sh` warns the driver is `< 595` (e.g. R580), inform the user that `cudaErrorUnsupportedPtxVersion` will occur unless the driver is updated.
* **Headless SSH / `systemd --user` (HyperFlare):** If `preflight.sh` warns `Linger=no`, recommend `sudo loginctl enable-linger "$USER"` so the background HyperFlare service survives SSH disconnect.

## Step 2: Download Model Weights (~63.3 GB)
Ensure `hf` or `huggingface-cli` is installed (if missing, install with `uv tool install huggingface-hub` or `python3 -m pip install -U huggingface_hub`).

Run:
```bash
./scripts/download.sh
```
Important:
* Downloads **`OpenUncensored/NemoChonk-Nano-95B-A7B-Uncensored`** and **intentionally excludes `abliteration_edit.safetensors`** (the abliteration is already baked into the 4 consolidated shards; that 1 MB file is only metadata).
* Verifies all 7 required files (`params.json`, `tekken.json`, `consolidated.safetensors.index.json`, and `consolidated-00001..00004.safetensors`).

---

## Step 3A: Start NVIDIA HyperFlare (Recommended for Fastest 100% Lossless)
Requires CUDA 13.2 (`nvcc`), Rust (`cargo >= 1.88`), `uv`, native build headers (`build-essential protobuf-compiler cmake ninja-build pkg-config libssl-dev python3-dev liburing-dev`), and `systemd --user`.

```bash
# 1. Build official upstream NVIDIA/hyperflare-inference + hyperflare-recipes main (one-time, ~20-30 min)
./scripts/hyperflare-build.sh

# 2. Export the native HyperFlare core (default FLARE_MODE=OPT1 = 100% lossless target)
./scripts/hyperflare-export.sh

# 3. Start the pure-Rust server on port 8000 (model ID: nemochonk-nano)
./scripts/hyperflare-start.sh
```
* Uses official upstream `NVIDIA/hyperflare-inference` (`main`) and `local-inference-lab/hyperflare-recipes` (`main`) via `uv sync` — no third-party forks or patches.
* To stop HyperFlare later: `./scripts/hyperflare-stop.sh`
* If the user specifically asks for **54–62 tok/s** (`--gdp-quantization mxfp8`, BF16 `lm_head` untouched): export and start with `FLARE_MODE=OPT2a` (MTP `k=3`) or `FLARE_MODE=OPT3` (MTP `k=7`).

## Step 3B: Start Official vLLM Nightly (Fastest 5-Min Docker Alternative)
Requires Docker + NVIDIA Container Toolkit (`--gpus all`).

```bash
./scripts/start.sh
```
* Sets `PYTORCH_CUDA_ALLOC_CONF=expandable_segments:True` automatically.
* Defaults to `--gpu-memory-utilization 0.65 --max-model-len 262144` with **3-token MTP**, **Pixtral Vision**, **Mistral reasoning parser**, and **Mistral automatic tool calling**.
* For **experimental 1M context** in vLLM (unverified on 1× Spark; may require lower concurrency): `GPU_MEMORY_UTILIZATION=0.75 MAX_MODEL_LEN=1048576 ./scripts/start.sh`.
* To stop vLLM later: `./scripts/stop.sh`.

---

## Step 4: Verify Live Serving (Required for Both Engines)
Run:
```bash
./scripts/verify.sh
```
Confirm all checks pass:
1. `/v1/models` advertises `nemochonk-nano`
2. Reasoning + chat completion succeeds at official sampling (`temperature=1.0`, `top_p=1.0`, `min_p=0.005`) and reports measured tokens/second
3. Structured tool calling returns `finish_reason: "tool_calls"` with valid JSON arguments

## Step 5: Client Connection Info
* **Base URL:** `http://<spark-ip>:8000/v1`
* **Model ID:** `nemochonk-nano`
* **API Key:** `EMPTY` (or whatever `API_KEY` was configured in `.env`)
* **Recommended client settings:** `temperature=1.0`, `top_p=1.0`, `min_p=0.005`, `max_tokens >= 4096`, `reasoning_effort="high"`.

## Report Back to the User
When finished, report:
1. Which engine is running (**NVIDIA HyperFlare `OPT1`/`OPT2a`/`OPT3`** or **vLLM Nightly**), server URL, and model ID (`nemochonk-nano`)
2. Measured `verify.sh` output (reasoning + tool-calling pass + tok/s)
3. Any driver, build, or memory warnings observed during preflight/setup
