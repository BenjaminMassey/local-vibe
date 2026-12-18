#!/usr/bin/env bash
# Host Qwen4-35B-A3B (Unsloth UD-IQ3_S) on llama.cpp Vulkan
# for the Pi coding agent. OpenAI-compatible API at http://$HOST:$PORT/v1
#
# Any setting can be overridden from the environment, e.g.:
#   CTX=65536 ./host-llama.sh
#   CTX=196608 ./host-llama.sh                       # 192K: fits, but only ~0.7 GB VRAM headroom
#   MMPROJ= ./host-llama.sh                          # text-only
#   MMPROJ_OFFLOAD=1 ./host-llama.sh                 # vision on GPU (fast images, less VRAM)
#
# Run by hand, it listens on all interfaces, so other machines on the LAN can use it
# (`vibe.sh --ip <this machine>`). Set a key; the clients set the same LLAMA_API_KEY:
#   LLAMA_API_KEY=<secret> ./host-llama.sh
#   HOST=127.0.0.1 ./host-llama.sh                   # this machine only (what vibe.sh does)
set -euo pipefail

LLAMA_DIR="${LLAMA_DIR:-$HOME/Development/ai/tools/llama-cpp}"
MODEL_DIR="${MODEL_DIR:-$HOME/Development/ai/models/llm/Qwen4-35B-A3B-GGUF}"
QUANT="${QUANT:-UD-IQ3_S}"
# The quant is two files: -00001 holds the model (goes to VRAM), -00002 holds
# only the 20B n-gram "engram" table (per_layer_token_embd), which stays in
# system RAM (see --override-tensor below). llama.cpp finds -00002 next to -00001.
MODEL="${MODEL:-$MODEL_DIR/$QUANT/Qwen4-35B-A3B-$QUANT-00001-of-00002.gguf}"
# Optional: a different-precision engram table (unsloth's engram/*.gguf_file),
# loaded with --ple in place of the quant's own -00002 file. Costs RAM, not VRAM.
PLE="${PLE:-}"
# Vision projector. Set MMPROJ= (empty) to run text-only.
MMPROJ="${MMPROJ-$MODEL_DIR/mmproj-F16.gguf}"
ALIAS="${ALIAS:-qwen4-35b-a3b}"
HOST="${HOST:-0.0.0.0}"
PORT="${PORT:-11434}"
# If set, requests must carry it (Authorization: Bearer). llama-server reads it from
# the environment, so it never appears on the command line.
if [[ -n "${LLAMA_API_KEY:-}" ]]; then
  export LLAMA_API_KEY
else
  unset LLAMA_API_KEY
  if [[ "$HOST" != 127.* && "$HOST" != localhost && "$HOST" != ::1 ]]; then
    echo "host: WARNING: listening on $HOST with no LLAMA_API_KEY; anyone who can reach port $PORT can use the model" >&2
  fi
fi

CTX="${CTX:-131072}"       # 128K: ~19.4 GB VRAM incl. desktop (~1 GB free). Each
                           # extra 64K costs ~0.35 GB; 256K leaves <0.4 GB, too tight.
# 0 = run the vision projector on CPU: saves ~1.2 GB VRAM, images are slower.
MMPROJ_OFFLOAD="${MMPROJ_OFFLOAD:-0}"
KV_TYPE="${KV_TYPE:-q8_0}" # KV is small on this hybrid model, so keep it near-lossless
# MTP draft depth (the head is built into the quant). Off by default: on this
# 3B-active MoE, verifying drafts costs more than it saves (measured ~46 tok/s
# with MTP_N=3 vs ~74 tok/s without).
MTP_N="${MTP_N:-0}"

# Needed with Resizable BAR off: the CPU-visible VRAM window is then only 256 MiB,
# llama.cpp places buffers (e.g. the recurrent state) in it, they overflow into
# system RAM, and decode drops to ~10 tok/s. This machine now has ReBAR on, where
# the setting shouldn't matter; it stays on because the README's llama.cpp numbers
# were measured with it. Set GGML_VK_DISABLE_HOST_VISIBLE_VIDMEM= (empty) to try
# without. (llama.cpp only checks whether the variable exists, so =0 still disables.)
if [[ -n "${GGML_VK_DISABLE_HOST_VISIBLE_VIDMEM-1}" ]]; then
  export GGML_VK_DISABLE_HOST_VISIBLE_VIDMEM="${GGML_VK_DISABLE_HOST_VISIBLE_VIDMEM-1}"
else
  unset GGML_VK_DISABLE_HOST_VISIBLE_VIDMEM
fi

mm_args=()
if [[ -n "$MMPROJ" ]]; then
  mm_args=(--mmproj "$MMPROJ")
  if [[ "$MMPROJ_OFFLOAD" == 0 ]]; then
    mm_args+=(--no-mmproj-offload)
  fi
fi

ple_args=()
if [[ -n "$PLE" ]]; then
  ple_args=(--ple "$PLE")
fi

spec_args=()
if [[ "$MTP_N" -gt 0 ]]; then
  spec_args=(--spec-type draft-mtp --spec-draft-n-max "$MTP_N")
fi

# Sampling: Qwen4's recommended thinking-mode defaults. Pi sends its own
# per-request values (pi/models.json), which take precedence.
exec "$LLAMA_DIR/llama-server" \
  --model "$MODEL" \
  "${ple_args[@]}" \
  --alias "$ALIAS" \
  --host "$HOST" --port "$PORT" \
  --n-gpu-layers 999 \
  --override-tensor per_layer_token_embd=CPU \
  --ctx-size "$CTX" \
  --flash-attn on \
  --cache-type-k "$KV_TYPE" --cache-type-v "$KV_TYPE" \
  --parallel 1 \
  --jinja \
  "${mm_args[@]}" \
  "${spec_args[@]}" \
  --temp 1.0 --top-p 0.95 --top-k 20 --min-p 0.0 --presence-penalty 0.0 \
  "$@"
