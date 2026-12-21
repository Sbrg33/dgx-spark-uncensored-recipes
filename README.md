# Mistral 5 Nano Uncensored (`NemoChonk-Nano-95B`) on One DGX Spark

Clean, 100% lossless **vLLM Nightly** serving recipe for **[`OpenUncensored/NemoChonk-Nano-95B-A7B-Uncensored`](https://huggingface.co/OpenUncensored/NemoChonk-Nano-95B-A7B-Uncensored)** on a single **128 GB NVIDIA DGX Spark (GB10, `sm_121`)**.

> **Using a coding agent to set this up?** Point your agent at [`AGENTS.md`](AGENTS.md) — it contains an exact, step-by-step setup and verification runbook.

## What You Get
* **Model:** `OpenUncensored/NemoChonk-Nano-95B-A7B-Uncensored` (`95.2B` total / `6.7B` active parameters, native MXFP4 routed experts + BF16/MXFP8 trunk, `~59 GiB` on disk).
* **Quality:** **100% lossless** (zero extra quantization added), minimal harmless-prompt drift (`KL = 0.031`), ~2–3% refusal rate, official Mistral tokenizer/reasoning/tool-call parsers.
* **Engine:** Official **`vllm/vllm-openai:nightly`** Docker image (DGX Spark `sm_121` verified via `vllm#75682`).
* **Features:** Full **30-layer Pixtral Vision** (text + images), built-in **3-token MTP** speculative decoding, **262K default context** (configurable up to **1M**), reasoning (`low` / `high` / `max`), and automatic tool calling.
* **Expected Speed (1× DGX Spark):** **~29–35 tok/s** single-user decode (~2,200–2,500 tok/s prefill, up to ~310 tok/s aggregate under high concurrency).

## Requirements
* **Hardware:** 1× **NVIDIA DGX Spark (128 GB unified memory, GB10 / `sm_121`)** (64 GB OEM variants will not fit).
* **Software:**
  * **DGX OS 7.6+** with an updated CUDA 13.2-compatible NVIDIA driver (verified on **`620.x`**; older **R580** drivers can hit `cudaErrorUnsupportedPtxVersion` with the precompiled `cu132` wheel — see Troubleshooting).
  * **Docker** with **NVIDIA Container Toolkit** (`docker run --rm --gpus all ...`).
  * **~75 GB free disk space** for the model weights (`~63.3 GB`) + container layers.
  * Hugging Face CLI (`hf` or `huggingface-cli`, installable via `uv tool install huggingface-hub` or `pip install -U huggingface_hub`).

## Quick Start

```bash
# 1. Optional: copy .env.example to .env if you want to customize port/context/model path
cp .env.example .env

# 2. Check driver, Docker GPU access, RAM, and disk space
./scripts/preflight.sh

# 3. Download OpenUncensored NemoChonk-Nano-95B (~63.3 GB, skips abliteration_edit.safetensors)
./scripts/download.sh

# 4. Pull vLLM nightly and start the server (OpenAI API on :8000/v1)
./scripts/start.sh

# 5. Run live health, chat, reasoning, speed, and tool-calling checks
./scripts/verify.sh
```

Stop the server anytime (keeps downloaded weights):
```bash
./scripts/stop.sh
```

## Optional: Add a ChatGPT-Style Web UI (Open WebUI)

If you want a browser chat UI with image uploads and collapsible reasoning traces, run via Docker Compose with the `ui` profile:

```bash
docker compose --profile ui up -d
```
* **vLLM OpenAI API:** `http://<spark-ip>:8000/v1` (model ID: `nemochonk-nano`)
* **Open WebUI:** `http://<spark-ip>:8080`

*(Stop `scripts/start.sh` first with `./scripts/stop.sh` if switching to `docker compose` so they don't compete for port `8000` and GPU memory.)*

## Recommended Client & Sampling Settings

Mistral 5 Nano & `OpenUncensored` are calibrated for:
* **`model`:** `nemochonk-nano`
* **`temperature`:** `1.0`
* **`top_p`:** `1.0`
* **`min_p`:** `0.005`
* **`reasoning_effort`:** `"low"`, `"high"` *(default)*, or `"max"`
* **`max_tokens`:** **`>= 4096`** *(critical — lower caps cut off `[THINK]` reasoning traces mid-thought)*

## Common Configuration Overrides (`.env` or Env Vars)

| Variable | Default | Purpose |
| :--- | :--- | :--- |
| `MODEL_DIR` | `$HOME/models/nemochonk-openuncensored` | Local folder for the downloaded model shards |
| `PORT` | `8000` | OpenAI API port |
| `MAX_MODEL_LEN` | `262144` | Context window (`262144` is official Spark default; set `1048576` with `GPU_MEMORY_UTILIZATION=0.75` for 1M) |
| `GPU_MEMORY_UTILIZATION` | `0.65` | Fraction of unified memory reserved by vLLM (keeps OS headroom on Spark) |
| `MTP_TOKENS` | `3` | Built-in speculative decoding tokens (`0` disables MTP) |
| `TEXT_ONLY` | `0` | Set `1` to add `--language-model-only` and skip the vision encoder |
| `API_KEY` | *(empty)* | Optional Bearer token (`--api-key`) if exposing on a shared LAN |

Example — launch with full **1M (`1,048,576`) context**:
```bash
GPU_MEMORY_UTILIZATION=0.75 MAX_MODEL_LEN=1048576 ./scripts/start.sh
```

## Troubleshooting

* **`cudaErrorUnsupportedPtxVersion` on startup:** Your Spark's NVIDIA driver is too old for the `cu132` PTX kernels in `vllm/vllm-openai:nightly` (commonly seen on older **R580** drivers). Update DGX OS / NVIDIA driver to **620.x+**, or switch to a driver-matched container build.
* **Memory growth during huge 200K+ prompts:** `scripts/start.sh` sets `PYTORCH_CUDA_ALLOC_CONF=expandable_segments:True` automatically, which prevents PyTorch's allocator from reserving ~15 GiB of extra unified memory during long prefills.
* **Why is `abliteration_edit.safetensors` excluded?** The abliteration is already baked directly into `consolidated-00001..00004.safetensors`. `abliteration_edit.safetensors` (~1 MB) is only a researcher reference file storing projection vectors and can confuse engines that glob `*.safetensors`.

## Licenses
* **This recipe repository:** MIT License ([`LICENSE`](LICENSE)).
* **Model weights:** Governed by the **Mistral 5 Ecosystem Open-Weight License** (see the upstream model card on Hugging Face).
