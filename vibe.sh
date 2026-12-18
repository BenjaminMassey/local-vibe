#!/usr/bin/env bash
# vibe.sh — run the Pi coding agent against a local model server.
#
# Usage: vibe.sh [llama|radiance] [--ip HOST[:PORT]] [pi args...]   (backend defaults to llama)
#   vibe.sh                   llama.cpp (Qwen4-35B-A3B)
#   vibe.sh radiance          radiance (Qwen4-35B-A3B IQ4R-V4, ROCm)
#   vibe.sh radiance --ip 192.168.0.147
#                             radiance on another machine (started there with
#                             ./host-radiance.sh); pi runs here, in this directory
#   vibe.sh --ip 192.168.0.147
#                             the same for llama.cpp (./host-llama.sh there)
#   vibe.sh -c                continue the last Pi session (llama.cpp)
#   vibe.sh --thinking xhigh  Qwen4 effort: off | low | high (default) | xhigh
#
# The server is started if needed (listening on 127.0.0.1 only) and stopped when
# pi exits, unless it was already running (or VIBE_KEEP_HOST=1). A server given with --ip is never
# started or stopped.
#
# Ctrl+C:  while the model loads   cancel and stop the server
#          inside pi               pi's keys: Esc aborts the agent, Ctrl+C clears
#                                  the editor, Ctrl+C twice / Ctrl+D quits
#          while shutting down     return to the shell now; the server finishes
#                                  stopping in the background
# Servers run in their own session (setsid), so stray Ctrl+C presses never reach
# them directly; only this script starts and stops them.
#
# Env: VIBE_BACKEND=llama|radiance (default backend), VIBE_IP (same as --ip),
#      VIBE_KEEP_HOST=1, PI=<pi binary>
#   llama:    PORT (default 11434), ALIAS (model id, default qwen4-35b-a3b), CTX (default
#             131072), LLAMA_API_KEY (needed if the server was started with one), VIBE_LOG,
#             plus anything host-llama.sh reads (KV_TYPE, MTP_N, MMPROJ, ...)
#   radiance: VIBE_RADIANCE_PORT (default 11435), ALIAS, CTX (default 131072),
#             RADIANCE_API_KEY (needed if the server was started with one),
#             VIBE_RADIANCE_LOG, plus anything host-radiance.sh reads
#             (KV_TYPE, MTP_N, VISION_PLACEMENT, HOST_POOL_MIB, ...)
#
# Neither mode modifies ~/.pi/agent: each builds an overlay agent dir
# (~/.cache/local-vibe/agent-llama, .../agent-radiance) that symlinks everything
# from ~/.pi/agent (auth, MCP, packages, sessions, ...) except models.json and
# settings.json, which are regenerated with a "local" or "radiance" provider
# merged in. The provider's model id, contextWindow and image support are read from
# the server; ALIAS and CTX are the fallbacks.
set -euo pipefail

HERE="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"

BACKEND="${VIBE_BACKEND:-llama}"
case "${1:-}" in
  llama|radiance) BACKEND="$1"; shift ;;
esac
case "$BACKEND" in
  llama|radiance) ;;
  *) echo "vibe: unknown backend '$BACKEND' (use llama or radiance)" >&2; exit 2 ;;
esac

# --ip HOST[:PORT]: use a server on another machine instead of starting one here.
REMOTE="${VIBE_IP:-}"
case "${1:-}" in
  --ip) [ $# -ge 2 ] || { echo "vibe: --ip needs an address" >&2; exit 2; }; REMOTE="$2"; shift 2 ;;
  --ip=*) REMOTE="${1#--ip=}"; shift ;;
esac

PI="${PI:-$(command -v pi || echo "$HOME/.local/bin/pi")}"
[ -x "$PI" ] || { echo "vibe: pi not found (looked for '$PI'); set PI=..." >&2; exit 1; }

# server_url <default port>: this machine, or the --ip address (with its own port, if given).
server_url() {
  case "$REMOTE" in
    "")  echo "http://127.0.0.1:$1" ;;
    *:*) echo "http://$REMOTE" ;;
    *)   echo "http://$REMOTE:$1" ;;
  esac
}
LLAMA_PORT="${PORT:-11434}"
RAD_PORT="${VIBE_RADIANCE_PORT:-11435}"
# The backend not in use is always checked on this machine (it would hold our GPU).
LLAMA_URL="http://127.0.0.1:$LLAMA_PORT"
RAD_URL="http://127.0.0.1:$RAD_PORT"
case "$BACKEND" in
  llama)    LLAMA_URL="$(server_url "$LLAMA_PORT")" ;;
  radiance) RAD_URL="$(server_url "$RAD_PORT")" ;;
esac
llama_healthy() { curl -sf "$LLAMA_URL/health" 2>/dev/null | grep -q '"ok"'; }
# radiance's /health: {"status":"ok","models":{"<id>":"resident"}} once the model is loaded.
radiance_healthy() { curl -sf "$RAD_URL/health" 2>/dev/null | grep -q '"resident"'; }
radiance_up() { pgrep -f 'build/bin/radiance --config' >/dev/null || radiance_healthy; }

# Wait for a child, but return 130 at once if Ctrl+C sets INTERRUPTED.
# (A plain foreground command would delay the INT trap until it finished.)
INTERRUPTED=0
wait_pid() {
  local pid=$1 rc
  while :; do
    rc=0; wait "$pid" 2>/dev/null || rc=$?
    kill -0 "$pid" 2>/dev/null || return "$rc"
    [ "$INTERRUPTED" = 1 ] && return 130
  done
}

# Stop whatever we started when the script exits (quit, Ctrl+C, error).
STARTED=""          # "llama" or "radiance" once we start a server
SERVER_PID=""       # llama-server or radiance (its own session leader)
cleanup() {
  local rc=$?
  trap - EXIT TERM HUP
  INTERRUPTED=0
  trap 'INTERRUPTED=1' INT
  if [ -z "$STARTED" ] || [ "${VIBE_KEEP_HOST:-0}" = 1 ]; then
    [ -n "$STARTED" ] && echo "vibe: leaving the $STARTED server running (VIBE_KEEP_HOST=1)" >&2
    exit "$rc"
  fi
  if [ -n "$SERVER_PID" ] && kill -0 "$SERVER_PID" 2>/dev/null; then
    echo "vibe: stopping $STARTED... (Ctrl+C: return now, it keeps stopping in the background)" >&2
    kill -TERM -- "-$SERVER_PID" 2>/dev/null || kill -TERM "$SERVER_PID" 2>/dev/null || true
    local src=0
    wait_pid "$SERVER_PID" || src=$?
    if [ "$src" = 130 ] && [ "$INTERRUPTED" = 1 ]; then
      echo "vibe: still stopping in the background" >&2
    else
      echo "vibe: stopped" >&2
    fi
  fi
  exit "$rc"
}
trap cleanup EXIT
# Before pi starts, Ctrl+C cancels (cleanup stops anything we started).
trap 'echo >&2; echo "vibe: cancelled" >&2; exit 130' INT
trap 'exit 143' TERM HUP

# Run pi in the foreground. Not exec: we need to stay around to stop the server.
# pi puts the terminal in raw mode and reads Ctrl+C as a key; if a SIGINT still
# reaches us (e.g. `pi -p`), pi handles it and we carry on to the cleanup.
run_pi() {
  export PI_SKIP_VERSION_CHECK=1
  echo "vibe: in pi, Esc aborts the agent; Ctrl+C twice or Ctrl+D quits" >&2
  trap 'true' INT
  set +e
  "$PI" "$@"
  exit $?
}

# Make an overlay agent dir: symlinks to everything in the real one except the
# two files the caller generates (models.json, settings.json).
mirror_agent_dir() {
  local src_dir=$1 overlay=$2 entry name
  mkdir -p "$overlay"
  chmod 700 "$overlay"
  for entry in "$src_dir"/* "$src_dir"/.[!.]*; do
    [ -e "$entry" ] || continue
    name="$(basename "$entry")"
    case "$name" in models.json|settings.json) continue ;; esac
    ln -sfn "$entry" "$overlay/$name"
  done
}

# Build an overlay agent dir for a local Qwen4 server: your models.json /
# settings.json plus a Qwen4 provider (made the default) whose contextWindow
# follows the server's context size.
# Usage: qwen_overlay <overlay> <provider> <display name> <base url> <model id> <ctx> <images 0|1> [api key]
qwen_overlay() {
  local src_dir="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"
  mirror_agent_dir "$src_dir" "$1"
  SRC_DIR="$src_dir" OVERLAY="$1" PROVIDER="$2" DISPLAY_NAME="$3" BASE_URL="$4" \
  MODEL_ID="$5" CTX="$6" IMAGES="$7" API_KEY="${8:-}" \
  python3 -I - <<'PY' || { echo "vibe: could not build the Pi config for $2" >&2; exit 1; }
import json, os

src, out = os.environ["SRC_DIR"], os.environ["OVERLAY"]
name = os.environ["PROVIDER"]

def load(fname):
    try:
        with open(os.path.join(src, fname)) as fh:
            return json.load(fh)
    except FileNotFoundError:
        return {}

def write(fname, data):
    path = os.path.join(out, fname)
    fd = os.open(path + ".tmp", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as fh:
        json.dump(data, fh, indent=2)
    os.replace(path + ".tmp", path)

ctx = int(os.environ["CTX"])
model = {
    "id": os.environ["MODEL_ID"],
    "name": os.environ["DISPLAY_NAME"],
    "reasoning": True,
    "thinkingLevelMap": {"off": "off", "minimal": None, "low": "low",
                         "medium": None, "high": "high", "xhigh": "xhigh"},
    "input": ["text", "image"] if os.environ["IMAGES"] == "1" else ["text"],
    "cost": {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0},
    # Must match the server's context size (CTX), or compaction triggers at the wrong point.
    "contextWindow": ctx,
    "maxTokens": min(32768, ctx // 4),
    "samplingParams": {"temperature": 1.0, "top_p": 0.95, "top_k": 20,
                       "min_p": 0.0, "presence_penalty": 0.0},
    "samplingParamsByThinkingLevel": {
        "off": {"temperature": 0.7, "top_p": 0.8, "presence_penalty": 1.5}},
}
if os.environ["IMAGES"] == "1":
    model["inputLimits"] = {"images": {"resize": {"maxWidth": 1568, "maxHeight": 1568,
                                                  "maxBytes": 1048576, "jpegQuality": 85}}}
provider = {
    "baseUrl": os.environ["BASE_URL"],
    "api": "openai-completions",
    "apiKey": os.environ["API_KEY"] or "none",
    "compat": {
        "supportsStore": False,
        "supportsDeveloperRole": False,
        "supportsReasoningEffort": False,
        "supportsUsageInStreaming": True,
        "supportsStrictMode": False,
        "maxTokensField": "max_tokens",
        "thinkingFormat": "chat-template",
        "chatTemplateKwargs": {
            "enable_thinking": {"$var": "thinking.enabled"},
            "reasoning_effort": {"$var": "thinking.effort"},
            "preserve_thinking": True,
        },
    },
    "models": [model],
}
models = load("models.json")
models.setdefault("providers", {})[name] = provider
write("models.json", models)

settings = load("settings.json")
settings["defaultProvider"] = name
settings["defaultModel"] = os.environ["MODEL_ID"]
settings["enabledModels"] = [name + "/*"]
write("settings.json", settings)
PY
  export PI_CODING_AGENT_DIR="$1"
}

# server_info <url> <api key>: print "<model id> <context size> <images 0|1>" as the
# server reports them, "-" for any it doesn't. Exits with a message on a key error.
#   /v1/models  id (both servers); max_model_len (radiance)
#   /props      default_generation_settings.n_ctx, modalities.vision (llama.cpp)
server_info() {
  API_KEY="$2" python3 -I - "$1" <<'PY'
import json, os, sys, urllib.error, urllib.request
base = sys.argv[1]

def get(path):
    req = urllib.request.Request(base + path)
    if os.environ["API_KEY"]:
        req.add_header("Authorization", "Bearer " + os.environ["API_KEY"])
    try:
        return json.load(urllib.request.urlopen(req, timeout=10))
    except urllib.error.HTTPError as e:
        if e.code in (401, 403):
            raise SystemExit("vibe: the server at %s wants an API key: set %s to its key"
                             % (base, os.environ.get("KEY_VAR", "the API key")))
        return {}
    except (OSError, ValueError):
        return {}

cards = get("/v1/models").get("data") or [{}]
props = get("/props")
model = cards[0].get("id")
ctx = cards[0].get("max_model_len") or (props.get("default_generation_settings") or {}).get("n_ctx")
vision = (props.get("modalities") or {}).get("vision")
print(model or "-", ctx or "-", "-" if vision is None else int(bool(vision)))
PY
}

# ---------------------------------------------------------------- llama.cpp
run_llama() {
  local log="${VIBE_LOG:-$HERE/logs/llama-server.log}"
  local model="${ALIAS:-qwen4-35b-a3b}"
  local ctx="${CTX:-131072}"
  local overlay="${VIBE_LLAMA_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/local-vibe/agent-llama}"
  # Fallback if the server doesn't say: host-llama.sh runs text-only when MMPROJ is set but empty.
  local images=1
  [ "${MMPROJ-unset}" = "" ] && images=0

  if [ -n "$REMOTE" ]; then
    # Another machine's server: never start or stop it, and its GPU isn't ours to check.
    llama_healthy || {
      echo "vibe: no ready llama-server at $LLAMA_URL. On that machine, run: ./host-llama.sh" >&2
      exit 1
    }
    echo "vibe: using llama-server on $LLAMA_URL" >&2
  elif llama_healthy; then
    echo "vibe: using llama-server already running on $LLAMA_URL" >&2
  else
    if radiance_up; then
      echo "vibe: radiance is running and holds the GPU; stop it first" >&2
      exit 1
    fi
    if curl -s -o /dev/null "$LLAMA_URL" 2>/dev/null; then
      echo "vibe: something is listening on $LLAMA_URL but isn't a healthy llama-server; waiting for it..." >&2
    else
      mkdir -p "$(dirname "$log")"
      echo "vibe: starting llama-server (log: $log)..." >&2
      HOST=127.0.0.1 PORT="$LLAMA_PORT" ALIAS="$model" CTX="$ctx" setsid "$HERE/host-llama.sh" </dev/null >"$log" 2>&1 &
      SERVER_PID=$!
      STARTED=llama
    fi

    for _ in $(seq 1 180); do
      llama_healthy && break
      if [ -n "$SERVER_PID" ] && ! kill -0 "$SERVER_PID" 2>/dev/null; then
        echo "vibe: llama-server exited during startup. Last log lines:" >&2
        tail -20 "$log" >&2
        exit 1
      fi
      sleep 1
    done
    llama_healthy || { echo "vibe: llama-server did not become healthy in 180s; see $log" >&2; exit 1; }
    echo "vibe: model loaded" >&2
  fi

  local info served_id served_ctx served_images
  info="$(KEY_VAR=LLAMA_API_KEY server_info "$LLAMA_URL" "${LLAMA_API_KEY:-}")" || exit 1
  read -r served_id served_ctx served_images <<<"$info"
  [ "$served_id" != - ] && model="$served_id"
  [ "$served_ctx" != - ] && ctx="$served_ctx"
  [ "$served_images" != - ] && images="$served_images"

  local where=local
  [ -n "$REMOTE" ] && where="$REMOTE"
  qwen_overlay "$overlay" local "Qwen4 35B-A3B (llama.cpp @ $where)" "$LLAMA_URL/v1" "$model" "$ctx" "$images" \
    "${LLAMA_API_KEY:-}"

  echo "vibe: pi → local/$model @ $LLAMA_URL/v1 (context $ctx)" >&2
  run_pi --provider local --model "$model" "$@"
}

# ---------------------------------------------------------------- radiance
run_radiance() {
  local log="${VIBE_RADIANCE_LOG:-$HERE/logs/radiance.log}"
  local model="${ALIAS:-qwen4-35b-a3b}"
  local ctx="${CTX:-131072}"
  local overlay="${VIBE_RADIANCE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/local-vibe/agent-radiance}"

  if [ -n "$REMOTE" ]; then
    # Another machine's server: never start or stop it, and its GPU isn't ours to check.
    radiance_healthy || {
      echo "vibe: no ready radiance at $RAD_URL. On that machine, run: ./host-radiance.sh" >&2
      exit 1
    }
    echo "vibe: using radiance on $RAD_URL" >&2
  elif radiance_healthy; then
    echo "vibe: using radiance already running on $RAD_URL" >&2
  else
    if llama_healthy; then
      echo "vibe: llama-server is running on $LLAMA_URL and holds the GPU; stop it first" >&2
      exit 1
    fi
    if radiance_up; then
      echo "vibe: radiance is already starting or running elsewhere; waiting for $RAD_URL..." >&2
    else
      mkdir -p "$(dirname "$log")"
      echo "vibe: starting radiance (log: $log)..." >&2
      HOST=127.0.0.1 PORT="$RAD_PORT" ALIAS="$model" CTX="$ctx" setsid "$HERE/host-radiance.sh" </dev/null >"$log" 2>&1 &
      SERVER_PID=$!
      STARTED=radiance
    fi

    # Loading takes about a minute (a cold page cache makes it longer).
    for _ in $(seq 1 300); do
      radiance_healthy && break
      if [ -n "$SERVER_PID" ] && ! kill -0 "$SERVER_PID" 2>/dev/null; then
        echo "vibe: radiance exited during startup. Errors and warnings from the log:" >&2
        grep -E '^(E|W) ' "$log" | tail -10 >&2 || tail -20 "$log" >&2
        exit 1
      fi
      sleep 1
    done
    radiance_healthy || { echo "vibe: radiance did not become ready in 300s; see $log" >&2; exit 1; }
    echo "vibe: model loaded" >&2
  fi

  # Take the model id and context size from the server, so they match however it was
  # started (here or elsewhere).
  local info served_id served_ctx served_images
  info="$(KEY_VAR=RADIANCE_API_KEY server_info "$RAD_URL" "${RADIANCE_API_KEY:-}")" || exit 1
  read -r served_id served_ctx served_images <<<"$info"
  [ "$served_id" != - ] && model="$served_id"
  [ "$served_ctx" != - ] && ctx="$served_ctx"

  local where=local
  [ -n "$REMOTE" ] && where="$REMOTE"
  qwen_overlay "$overlay" radiance "Qwen4 35B-A3B (radiance @ $where)" "$RAD_URL/v1" "$model" "$ctx" 1 \
    "${RADIANCE_API_KEY:-}"

  echo "vibe: pi → radiance/$model @ $RAD_URL/v1 (context $ctx)" >&2
  run_pi --provider radiance --model "$model" "$@"
}

"run_$BACKEND" "$@"
