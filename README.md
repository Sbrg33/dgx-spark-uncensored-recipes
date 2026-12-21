# Mistral 5 Nano Uncensored (`NemoChonk-Nano-95B`) on One DGX Spark

Clean, 100% lossless serving recipe for **[`OpenUncensored/NemoChonk-Nano-95B-A7B-Uncensored`](https://huggingface.co/OpenUncensored/NemoChonk-Nano-95B-A7B-Uncensored)** on a single **128 GB NVIDIA DGX Spark (GB10, `sm_121`)** — supporting **two engines** sharing the exact same downloaded weights:

1. **NVIDIA HyperFlare (Official upstream `NVIDIA/hyperflare-inference` + `local-inference-lab/hyperflare-recipes` `main`, Pure Rust + FlashInfer `b12x`):** **45–51 tok/s** (**100% lossless** `OPT1`, **4,800 tok/s** prefill, full **30L Pixtral Vision** + **1M context**, ~19s cold boot) — or **52.5–62 tok/s** (78 peak) with `--gdp-quantization mxfp8` (`OPT2a`/`OPT3`, BF16 `lm_head` untouched).
2. **Official vLLM Nightly (`vllm/vllm-openai:nightly`):** **~29–35 tok/s** (**100% lossless**, **~310 tok/s** multi-user, full **30L Pixtral Vision** + **262K verified** context, zero manual compilation).

> **Using a coding agent to set this up?** Point your agent at [`AGENTS.md`](AGENTS.md) — it contains an exact step-by-step setup and verification runbook for both engines.

## Engine Comparison (Same `OpenUncensored` Weights)

| Engine | Single-User Decode | 32K Cold Prefill | Target Quality | Vision + Context | Setup Effort |
| :--- | :---: | :---: | :--- | :--- | :--- |
| **NVIDIA HyperFlare (`OPT1`)** | **45–51 tok/s** | **~4,800 tok/s** | **100% lossless** *(NVFP4 MTP draft head only; unmodified native MXFP4/MXFP8/BF16 target)* | Full 30L Vision + **1M** | ~30 min Rust + FlashInfer build |
| **NVIDIA HyperFlare (`OPT2a` / `OPT3`)** | **52.5–62 tok/s** *(78 peak)* | **~5,390 tok/s** | **8-bit MXFP8 GDP** + untouched BF16 `lm_head` | Full 30L Vision + **1M** | Same build (`FLARE_MODE=OPT2a` or `OPT3`) |
| **Official vLLM Nightly** | **~29–35 tok/s** *(310 multi)* | **~2,200–2,500 tok/s** | **100% lossless** *(untouched weights)* | Full 30L Vision + **262K** *(1M experimental)* | ~5 min (1-command Docker) |

## Requirements
* **Hardware:** 1× **NVIDIA DGX Spark (128 GB unified memory, GB10 / `sm_121`)**.
* **Shared:** ~75 GB free disk space, Hugging Face CLI (`hf` or `huggingface-cli`), `curl`, `python3`.
* **For vLLM Nightly:** Docker + NVIDIA Container Toolkit, driver **R595+** (verified on **DGX OS 7.6 / `620.x`**; R580 fails on `cu132` PTX).
* **For NVIDIA HyperFlare:** CUDA 13.2 toolkit (`nvcc`), Rust (`cargo >= 1.88`), [`uv`](https://docs.astral.sh/uv/), native build packages (`build-essential protobuf-compiler cmake ninja-build pkg-config libssl-dev python3-dev liburing-dev`), and `systemd --user` (for headless SSH persistence, run `sudo loginctl enable-linger "$USER"`).

---

## Step 1: Preflight & Download Weights (Shared by Both Engines)

```bash
cp .env.example .env       # optional customization
./scripts/preflight.sh     # verifies 128 GB RAM, GB10, driver, Docker, disk space
./scripts/download.sh      # downloads ~63.3 GB (skips abliteration_edit.safetensors)
```

---

## Option A: Run with NVIDIA HyperFlare (Fastest 100% Lossless — 45–51 tok/s)

```bash
# 1. One-time build of official upstream NVIDIA/hyperflare-inference + hyperflare-recipes (main)
./scripts/hyperflare-build.sh

# 2. Export the native core once (default FLARE_MODE=OPT1 = 100% lossless target)
./scripts/hyperflare-export.sh

# 3. Start the pure-Rust server on http://0.0.0.0:8000/v1 (model: nemochonk-nano)
./scripts/hyperflare-start.sh

# 4. Verify live reasoning, speed, and tool calling
./scripts/verify.sh
```

Stop HyperFlare anytime:
```bash
./scripts/hyperflare-stop.sh
```

Want **54–62 tok/s (78 peak)** with 8-bit MXFP8 GDP (still keeping `lm_head` full BF16)?
```bash
FLARE_MODE=OPT2a ./scripts/hyperflare-export.sh && FLARE_MODE=OPT2a ./scripts/hyperflare-start.sh
# or FLARE_MODE=OPT3 for MTP k=7 coding bursts (up to 78 tok/s peak)
```

---

## Option B: Run with Official vLLM Nightly (Fastest Setup — ~29–35 tok/s Lossless)

```bash
./scripts/start.sh         # pulls vllm/vllm-openai:nightly and starts on :8000/v1
./scripts/verify.sh        # verifies health, chat, reasoning, speed, and tool calling
```

Stop vLLM anytime:
```bash
./scripts/stop.sh
```

*(You can also run vLLM via `docker compose up -d` — honors `API_KEY` and `MTP_TOKENS >= 1`; use `./scripts/start.sh` if you need `TEXT_ONLY=1` or `MTP_TOKENS=0`. Do not run vLLM and HyperFlare at the same time — both start scripts enforce mutual exclusion.)*

---

## Recommended Client & Sampling Settings

Both engines expose the same OpenAI-compatible API at `http://<spark-ip>:8000/v1` with model ID `nemochonk-nano`:
* **`temperature`:** `1.0`
* **`top_p`:** `1.0`
* **`min_p`:** `0.005`
* **`reasoning_effort`:** `"low"`, `"high"` *(default)*, or `"max"`
* **`max_tokens`:** **`>= 4096`** *(critical — lower caps truncate `[THINK]` chains)*

## Troubleshooting
* **vLLM `cudaErrorUnsupportedPtxVersion`:** Driver is too old for the `cu132` PTX kernels in `vllm/vllm-openai:nightly` (R580 fails). Update DGX OS / NVIDIA driver to **R595+ (verified 620.x)**.
* **HyperFlare stops when you close SSH:** Enable user lingering once with `sudo loginctl enable-linger "$USER"`.
* **Why is `abliteration_edit.safetensors` excluded?** The abliteration is already baked directly into `consolidated-00001..00004.safetensors`. That 1 MB file is only researcher metadata and can confuse engines that scan `*.safetensors`.

## Credits & Licenses
* **This recipe repository:** MIT License ([`LICENSE`](LICENSE)).
* **HyperFlare engine & official Mistral 5 recipe:** Upstream [`NVIDIA/hyperflare-inference`](https://github.com/NVIDIA/hyperflare-inference) and [`local-inference-lab/hyperflare-recipes`](https://github.com/local-inference-lab/hyperflare-recipes) (Apache 2.0).
* **Model weights:** Governed by the **Mistral 5 Ecosystem Open-Weight License** (`OpenUncensored/NemoChonk-Nano-95B-A7B-Uncensored`).
