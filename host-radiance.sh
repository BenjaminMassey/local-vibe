#!/usr/bin/env bash
# Host Qwen4-35B-A3B (davetha's IQ4R-V4 .rad) on radiance (ROCm/HIP)
# for the Pi coding agent. OpenAI-compatible API at http://$HOST:$PORT/v1
#
# Any setting can be overridden from the environment, e.g.:
#   CTX=65536 ./host-radiance.sh
#   VISION_PLACEMENT=vram ./host-radiance.sh     # vision tower in VRAM (less room for experts)
#   ./host-radiance.sh --check                   # extra args go to radiance
#
# Run by hand, it listens on all interfaces, so other machines on the LAN can use it
# (`vibe.sh radiance --ip <this machine>`). Set a key; the clients set the same RADIANCE_API_KEY:
#   RADIANCE_API_KEY=<secret> ./host-radiance.sh
#   HOST=127.0.0.1 ./host-radiance.sh            # this machine only (what vibe.sh does)
#
# Memory layout at the defaults (20 GB RX 7900 XT, 32 GB RAM), from radiance's startup report:
#   VRAM   16.7 GiB weights (trunk + most experts) + 1.6 GiB KV for 128K context
#   RAM    ~2.7 GiB pinned: ~1 GiB of experts, the token embedding, the vision tower
#          + 2 GiB linear-attention checkpoints and up to PREFIX_CACHE_MIB of prefix cache
#   NVMe   the 19 GiB n-gram table, read in place from the .rad (ngram-placement: disk)
set -euo pipefail

RADIANCE_DIR="${RADIANCE_DIR:-$HOME/Development/ai/tools/radiance}"
RADIANCE_BIN="${RADIANCE_BIN:-$RADIANCE_DIR/build/bin/radiance}"
export RADIANCE_HOME="${RADIANCE_HOME:-$RADIANCE_DIR/build/radiance_home}"
# A local .rad path, or a Hugging Face repo id (fetched into ~/.cache/radiance/hf on first use).
MODEL="${MODEL:-davetha/Qwen4-35B-A3B-Radiance-IQ4R-V4}"
ALIAS="${ALIAS:-qwen4-35b-a3b}"
HOST="${HOST:-0.0.0.0}"
PORT="${PORT:-11435}"
# If set, every request but /health must carry it (Authorization: Bearer). radiance reads it
# from the environment (api-key-env), so it is never written to the config file.
RADIANCE_API_KEY="${RADIANCE_API_KEY:-}"

CTX="${CTX:-131072}"                   # 128K: 1.6 GiB of int8 KV (11.8 KiB a token)
KV_TYPE="${KV_TYPE:-i8}"               # bf16 | i8 | i6r | i4r | fp8
MAX_SEQS="${MAX_SEQS:-1}"              # one agent at a time; each extra sequence reserves its own KV
# ram: the vision tower (852 MiB) stays in pinned RAM and the GPU reads it once per image,
# so its VRAM goes to experts. vram: faster first image, ~0.85 GiB more experts over PCIe.
VISION_PLACEMENT="${VISION_PLACEMENT:-ram}"
# Pinned RAM for weights that don't fit in VRAM. Must be set: radiance's auto picks 0 on
# this machine and startup then fails with "out of memory".
HOST_POOL_MIB="${HOST_POOL_MIB:-6144}"
# Linear-attention snapshots (62.5 MiB each, pinned RAM). Lets a long agent conversation
# resume from its prefix instead of re-reading the whole history every turn.
CHECKPOINT_SLOTS="${CHECKPOINT_SLOTS:-32}"
PREFIX_CACHE_MIB="${PREFIX_CACHE_MIB:-2048}"
# MTP draft depth (the head is in the container). The model card measured 2 as the best
# depth on this model; 0 turns drafting off.
MTP_N="${MTP_N:-2}"

[ -x "$RADIANCE_BIN" ] || { echo "host: radiance not built at $RADIANCE_BIN (set RADIANCE_DIR or RADIANCE_BIN)" >&2; exit 1; }

key_line=""
if [ -n "$RADIANCE_API_KEY" ]; then
  export RADIANCE_API_KEY
  key_line="  api-key-env: RADIANCE_API_KEY"
elif [[ "$HOST" != 127.* && "$HOST" != localhost && "$HOST" != ::1 ]]; then
  echo "host: WARNING: listening on $HOST with no RADIANCE_API_KEY; anyone who can reach port $PORT can use the model" >&2
fi

# radiance takes its settings from a YAML file; write one per launch.
CONF_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/local-vibe"
mkdir -p "$CONF_DIR"
CONF="$CONF_DIR/radiance.yaml"
cat >"$CONF" <<EOF
# Written by host-radiance.sh on each start; edit the script or its env vars instead.
server:
  host: $HOST
  port: $PORT
$key_line
models:
  $ALIAS:
    model: $MODEL
    tp: 1
    placement: expert_tiered
    ngram-placement: disk
    vision-tower-placement: $VISION_PLACEMENT
    host-pool-mib: $HOST_POOL_MIB
    kv-cache-dtype: $KV_TYPE
    max-model-len: $CTX
    max-num-seqs: $MAX_SEQS
    checkpoint-slots: $CHECKPOINT_SLOTS
    prefix-cache-mib: $PREFIX_CACHE_MIB
    num-speculative-tokens: $MTP_N
EOF

# Sampling comes from Pi per request (the radiance provider vibe.sh writes).
exec "$RADIANCE_BIN" --config "$CONF" "$@"
