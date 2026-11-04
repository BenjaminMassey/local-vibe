#!/usr/bin/env bash
# Host Qwen3.8-27B (Unsloth IQ4_XS, MTP head included) on llama.cpp Vulkan
# for the Pi coding agent. OpenAI-compatible API at http://$HOST:$PORT/v1
#
# Any setting can be overridden from the environment, e.g.:
#   CTX=65536 ./host-llama.sh
#   MMPROJ= ./host-llama.sh                          # text-only
#   CTX=98304 MMPROJ_OFFLOAD=1 ./host-llama.sh       # vision on GPU (fast images, less context)
set -euo pipefail

LLAMA_DIR="${LLAMA_DIR:-$HOME/Development/ai/tools/llama-cpp}"
MODEL="${MODEL:-$HOME/Development/ai/models/llm/Qwen3.8-27B-IQ4_XS.gguf}"
# Vision projector. Set MMPROJ= (empty) to run text-only.
MMPROJ="${MMPROJ-$HOME/Development/ai/models/llm/Qwen3.8-27b-mmproj-F16.gguf}"
ALIAS="${ALIAS:-qwen3.8-27b}"
HOST="${HOST:-127.0.0.1}"
PORT="${PORT:-11434}"

CTX="${CTX:-131072}"       # 128K: ~18.9 GB VRAM incl. desktop (~1.5 GB free)
# 0 = run the vision projector on CPU: saves ~1.2 GB VRAM, images take ~13 s
# instead of ~2 s. With 1, CTX must drop to ~96K to fit.
MMPROJ_OFFLOAD="${MMPROJ_OFFLOAD:-0}"
KV_TYPE="${KV_TYPE:-q4_0}" # q4_0: +0.14% PPL vs f16, same decode speed, ~15% slower prefill at depth
MTP_N="${MTP_N:-3}"        # MTP draft depth; 3 measured best here (2 ~same), 0 disables

# Resizable BAR is off on this machine, so the CPU-visible VRAM window is only
# 256 MiB. Without this, llama.cpp places buffers (e.g. the recurrent state) in
# that window, they overflow into system RAM, and decode drops to ~10 tok/s.
export GGML_VK_DISABLE_HOST_VISIBLE_VIDMEM="${GGML_VK_DISABLE_HOST_VISIBLE_VIDMEM:-1}"

mm_args=()
if [[ -n "$MMPROJ" ]]; then
  mm_args=(--mmproj "$MMPROJ")
  if [[ "$MMPROJ_OFFLOAD" == 0 ]]; then
    mm_args+=(--no-mmproj-offload)
  fi
fi

spec_args=()
if [[ "$MTP_N" -gt 0 ]]; then
  spec_args=(--spec-type draft-mtp --spec-draft-n-max "$MTP_N")
fi

exec "$LLAMA_DIR/llama-server" \
  --model "$MODEL" \
  --alias "$ALIAS" \
  --host "$HOST" --port "$PORT" \
  --n-gpu-layers 999 \
  --ctx-size "$CTX" \
  --flash-attn on \
  --cache-type-k "$KV_TYPE" --cache-type-v "$KV_TYPE" \
  --parallel 1 \
  --jinja \
  "${mm_args[@]}" \
  "${spec_args[@]}" \
  --temp 0.6 --top-p 0.95 --top-k 20 --min-p 0.0 \
  "$@"
