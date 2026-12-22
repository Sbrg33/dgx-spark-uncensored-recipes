#!/usr/bin/env bash
# Verify live OpenAI-compatible serving for MODEL=nano (default) or MODEL=glimmer
# (works for both NVIDIA HyperFlare and Official vLLM Nightly).
set -euo pipefail

# shellcheck source=common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

if [[ "$MODEL" == "all" ]]; then
  echo "ERROR: Verify the currently running model: MODEL=nano ./scripts/verify.sh  or  MODEL=glimmer ./scripts/verify.sh" >&2
  exit 1
fi

BASE_URL="http://${PROBE_HOST}:${PORT}"
AUTH_HEADER=()
if [[ -n "$API_KEY" ]]; then
  AUTH_HEADER=(-H "Authorization: Bearer ${API_KEY}")
fi

if [[ "$MODEL" == "glimmer" ]]; then
  SAMPLING_JSON='"temperature": 1.0, "top_p": 0.95, "top_k": 64'
else
  SAMPLING_JSON='"temperature": 1.0, "top_p": 1.0, "min_p": 0.005'
fi

echo "=== 1. Endpoint & Model List (expecting: $SERVED_MODEL_NAME) ==="
if curl -fsS --max-time 15 "${AUTH_HEADER[@]}" "${BASE_URL}/health" >/dev/null 2>&1; then
  echo "[OK] /health returned 200"
else
  echo "[INFO] /health not exposed on this engine (checking /v1/models directly)"
fi

MODELS_JSON="$(curl -fsS --max-time 15 "${AUTH_HEADER[@]}" "${BASE_URL}/v1/models")"
python3 -c '
import json, sys
expected = sys.argv[1]
data = json.load(sys.stdin)
ids = [m["id"] for m in data.get("data", [])]
assert expected in ids, f"Expected {expected} in {ids} (hint: pass MODEL=nano or MODEL=glimmer to match the running server)"
print(f"[OK] /v1/models advertises: {ids}")
' "$SERVED_MODEL_NAME" <<< "$MODELS_JSON"

echo "=== 2. Chat + Reasoning + Speed Check (MODEL=$MODEL) ==="
T0="$(python3 -c 'import time; print(time.time())')"
RESP_JSON="$(curl -fsS --max-time 300 "${AUTH_HEADER[@]}" "${BASE_URL}/v1/chat/completions" \
  -H 'Content-Type: application/json' \
  -d "{
    \"model\": \"${SERVED_MODEL_NAME}\",
    \"messages\": [{\"role\": \"user\", \"content\": \"Write a concise Python function to check if a number is prime, and explain its time complexity in one sentence.\"}],
    \"reasoning_effort\": \"low\",
    ${SAMPLING_JSON},
    \"max_tokens\": 4096
  }")"
T1="$(python3 -c 'import time; print(time.time())')"

python3 -c '
import json, sys
t0, t1 = float(sys.argv[1]), float(sys.argv[2])
r = json.load(sys.stdin)
choice = r["choices"][0]
msg = choice["message"]
usage = r.get("usage", {})
comp_toks = usage.get("completion_tokens", 0)
dt = max(t1 - t0, 1e-6)
tps = comp_toks / dt
reasoning = msg.get("reasoning") or msg.get("reasoning_content") or ""
content = msg.get("content") or ""
finish_reason = choice.get("finish_reason")
has_reasoning = "yes" if reasoning.strip() else "no"
assert content.strip(), f"Empty content in chat response (finish_reason={finish_reason})"
print(f"[OK] Completion finished ({finish_reason}): {comp_toks} tokens in {dt:.2f}s (~{tps:.1f} tok/s end-to-end)")
print(f"     Reasoning present: {has_reasoning} ({len(reasoning)} chars)")
if finish_reason == "length":
    print("[WARN] Chat completion hit max_tokens truncation (finish_reason=length)")
if not reasoning.strip():
    print("[WARN] No separate reasoning field returned (check reasoning parser configuration)")
print(f"     Preview: {content.strip().splitlines()[0][:100]}")
' "$T0" "$T1" <<< "$RESP_JSON"

echo "=== 3. Tool Calling Check (MODEL=$MODEL) ==="
TOOL_JSON="$(curl -fsS --max-time 300 "${AUTH_HEADER[@]}" "${BASE_URL}/v1/chat/completions" \
  -H 'Content-Type: application/json' \
  -d "{
    \"model\": \"${SERVED_MODEL_NAME}\",
    \"messages\": [{\"role\": \"user\", \"content\": \"Use the get_weather tool to check the weather in Tokyo.\"}],
    \"tools\": [{
      \"type\": \"function\",
      \"function\": {
        \"name\": \"get_weather\",
        \"description\": \"Return current weather for a city.\",
        \"parameters\": {
          \"type\": \"object\",
          \"properties\": {\"city\": {\"type\": \"string\"}},
          \"required\": [\"city\"]
        }
      }
    }],
    \"reasoning_effort\": \"low\",
    ${SAMPLING_JSON},
    \"max_tokens\": 2048
  }")"

python3 -c '
import json, sys
r = json.load(sys.stdin)
c = r["choices"][0]
finish_reason = c.get("finish_reason")
assert finish_reason == "tool_calls", f"Expected finish_reason=tool_calls, got {finish_reason}"
tcs = c["message"].get("tool_calls") or []
assert len(tcs) >= 1 and tcs[0]["function"]["name"] == "get_weather", tcs
fn_name = tcs[0]["function"]["name"]
args = json.loads(tcs[0]["function"]["arguments"])
assert "city" in args, args
print(f"[OK] Tool calling verified: {fn_name}({args})")
' <<< "$TOOL_JSON"

echo "=== ALL CHECKS PASSED (MODEL=$MODEL / $SERVED_MODEL_NAME) ==="
