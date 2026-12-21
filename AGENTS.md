# Agent Setup Runbook (`AGENTS.md`)

This repository sets up **`OpenUncensored/NemoChonk-Nano-95B-A7B-Uncensored`** (Mistral 5 Nano, 95.2B total / 6.7B active, 100% lossless native MXFP4 + BF16/MXFP8) on a **single 128 GB NVIDIA DGX Spark (GB10, `sm_121`)** using the official **`vllm/vllm-openai:nightly`** Docker image.

Follow these steps in order. Do not skip verification.

## Step 1: Preflight Check
Run:
```bash
./scripts/preflight.sh
```
Check the output carefully:
* **RAM:** Must be a **128 GB** DGX Spark (`>= 100 GiB` total RAM). Stop and inform the user if this is a 64 GB machine.
* **Disk space:** Needs at least **75 GB free** on the filesystem holding `MODEL_DIR` (default `$HOME/models/nemochonk-openuncensored`).
* **Docker + GPU:** `docker` must be running and able to access the GB10 GPU (`--gpus all`).
* **NVIDIA Driver:** `vllm/vllm-openai:nightly` (`cu132`) is verified on **driver `620.x`+ (DGX OS 7.6+)**. If `preflight.sh` warns that the driver is `580.x` (R580), warn the user before starting vLLM that `cudaErrorUnsupportedPtxVersion` may occur unless the driver is updated.
* **Stop conflicting GPU workloads:** Make sure no other large LLM server (`tensorfold`, `llama-server`, `ollama`, or another `vllm` container) is holding GPU memory before Step 3.

## Step 2: Download Model Weights (~63.3 GB)
Ensure `hf` or `huggingface-cli` is installed (if missing, install with `uv tool install huggingface-hub` or `python3 -m pip install -U huggingface_hub`).

Run:
```bash
./scripts/download.sh
```
Important:
* This downloads **`OpenUncensored/NemoChonk-Nano-95B-A7B-Uncensored`** and **intentionally excludes `abliteration_edit.safetensors`** (the abliteration is already baked into the 4 consolidated shards; that 1 MB file is only metadata).
* The script automatically verifies all 7 required files exist (`params.json`, `tekken.json`, `consolidated.safetensors.index.json`, and `consolidated-00001-of-00004.safetensors` through `00004-of-00004`).

## Step 3: Start vLLM Server
Run:
```bash
./scripts/start.sh
```
Notes:
* Pulls `vllm/vllm-openai:nightly` (unless `PULL_IMAGE=0`) and starts a detached container named `nemochonk-nano-vllm` on port `8000` (configurable via `.env`).
* Sets `PYTORCH_CUDA_ALLOC_CONF=expandable_segments:True` (required on DGX Spark unified memory to prevent ~15 GiB allocator bloat during long prefills).
* Defaults to `--gpu-memory-utilization 0.65 --max-model-len 262144` with **3-token MTP**, **Pixtral Vision**, **Mistral reasoning parser**, and **Mistral automatic tool calling**.
* Cold startup takes ~1–3 minutes while weights load and CUDA graphs capture. `start.sh` waits automatically until `/health` returns HTTP 200.
* If the user specifically requested **1M context**, run:
  ```bash
  GPU_MEMORY_UTILIZATION=0.75 MAX_MODEL_LEN=1048576 ./scripts/start.sh
  ```

## Step 4: Verify Live Serving (Required)
Run:
```bash
./scripts/verify.sh
```
Confirm all checks pass:
1. `/health` returns `200 OK`
2. `/v1/models` advertises `nemochonk-nano`
3. Reasoning + chat completion succeeds at official sampling (`temperature=1.0`, `top_p=1.0`, `min_p=0.005`) and reports measured tokens/second
4. Structured tool calling returns `finish_reason: "tool_calls"` with valid JSON arguments

## Step 5: Optional Web UI or Client Wiring
* **If the user wants a browser ChatGPT-style UI:** Stop the standalone container (`./scripts/stop.sh`) and run:
  ```bash
  docker compose --profile ui up -d
  ```
  Open WebUI will listen on `http://<spark-ip>:8080` wired directly to vLLM on `127.0.0.1:8000/v1`.
* **If the user is connecting a coding agent (Claude Code / Cursor / Continue / OpenCode / Open WebUI):**
  * Base URL: `http://<spark-ip>:8000/v1`
  * Model ID: `nemochonk-nano`
  * API Key: `EMPTY` (or whatever `API_KEY` was configured in `.env`)
  * Recommended client parameters: `temperature=1.0`, `top_p=1.0`, `min_p=0.005`, `max_tokens >= 4096`, `reasoning_effort="high"`.

## Report Back to the User
When finished, report:
1. Server URL (`http://<spark-ip>:8000/v1`) and model ID (`nemochonk-nano`)
2. Measured `verify.sh` output (reasoning + tool-calling pass + tok/s)
3. Any driver/memory warnings observed during preflight
