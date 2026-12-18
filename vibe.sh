#!/usr/bin/env bash
# vibe.sh — run the Pi coding agent against a local model server.
#
# Usage: vibe.sh [llama|radiance|strata] [pi args...]   (backend defaults to llama)
#   vibe.sh                   llama.cpp (Qwen4-35B-A3B)
#   vibe.sh radiance          radiance (Qwen4-35B-A3B IQ4R-V4, ROCm)
#   vibe.sh strata            Strata (the model of STRATA_PRESET)
#   vibe.sh -c                continue the last Pi session (llama.cpp)
#   vibe.sh --thinking xhigh  Qwen4 effort: off | low | high (default) | xhigh
#
# The server is started if needed and stopped when pi exits, unless it was
# already running (or VIBE_KEEP_HOST=1).
#
# Ctrl+C:  while the model loads   cancel and stop the server
#          inside pi               pi's keys: Esc aborts the agent, Ctrl+C clears
#                                  the editor, Ctrl+C twice / Ctrl+D quits
#          while shutting down     return to the shell now; the server finishes
#                                  stopping in the background
# Servers run in their own session (setsid), so stray Ctrl+C presses never reach
# them directly; only this script starts and stops them.
#
# Env: VIBE_BACKEND=llama|radiance|strata (default backend), VIBE_KEEP_HOST=1, PI=<pi binary>
#   strata:   STRATA_PRESET, VIBE_THINKING, VIBE_MAX_TOKENS, VIBE_IMAGES, STRATA_API_KEY
#   llama:    PORT (default 11434), ALIAS (model id, default qwen4-35b-a3b), CTX (default
#             131072), VIBE_LOG, plus anything host-llama.sh reads (KV_TYPE, MTP_N, MMPROJ, ...)
#   radiance: VIBE_RADIANCE_PORT (default 11435), ALIAS, CTX (default 131072),
#             VIBE_RADIANCE_LOG, plus anything host-radiance.sh reads
#             (KV_TYPE, MTP_N, VISION_PLACEMENT, HOST_POOL_MIB, ...)
#
# No mode modifies ~/.pi/agent: each builds an overlay agent dir
# (~/.cache/local-vibe/agent-llama, .../agent-radiance, .../agent for Strata) that
# symlinks everything from ~/.pi/agent (auth, MCP, packages, sessions, ...) except
# models.json and settings.json, which are regenerated with a "local", "radiance"
# or "strata" provider merged in. For llama and radiance, the provider's model id
# follows ALIAS and its contextWindow follows CTX.
set -euo pipefail

HERE="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"

BACKEND="${VIBE_BACKEND:-llama}"
case "${1:-}" in
  strata|llama|radiance) BACKEND="$1"; shift ;;
esac
case "$BACKEND" in
  strata|llama|radiance) ;;
  *) echo "vibe: unknown backend '$BACKEND' (use llama, radiance or strata)" >&2; exit 2 ;;
esac

PI="${PI:-$(command -v pi || echo "$HOME/.local/bin/pi")}"
[ -x "$PI" ] || { echo "vibe: pi not found (looked for '$PI'); set PI=..." >&2; exit 1; }

LLAMA_PORT="${PORT:-11434}"
LLAMA_URL="http://127.0.0.1:$LLAMA_PORT"
RAD_PORT="${VIBE_RADIANCE_PORT:-11435}"
RAD_URL="http://127.0.0.1:$RAD_PORT"
llama_healthy() { curl -sf "$LLAMA_URL/health" 2>/dev/null | grep -q '"ok"'; }
strata_up() { command -v strata >/dev/null && "$HERE/host-strata.sh" status >/dev/null 2>&1; }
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
STARTED=""          # "strata", "llama" or "radiance" once we start a server
LLAMA_PID=""        # llama-server or radiance (its own session leader)
START_PID=""        # host-strata.sh start (its own session leader)
cleanup() {
  local rc=$?
  trap - EXIT TERM HUP
  INTERRUPTED=0
  trap 'INTERRUPTED=1' INT
  if [ -z "$STARTED" ] || [ "${VIBE_KEEP_HOST:-0}" = 1 ]; then
    [ -n "$STARTED" ] && echo "vibe: leaving the $STARTED server running (VIBE_KEEP_HOST=1)" >&2
    exit "$rc"
  fi
  local stop_pid=""
  case "$STARTED" in
    strata)
      # Cancel a launch that is still loading, then stop it, detached from the terminal.
      [ -n "$START_PID" ] && kill -TERM -- "-$START_PID" 2>/dev/null || true
      echo "vibe: stopping Strata... (Ctrl+C: return now, it keeps stopping in the background)" >&2
      setsid "$HERE/host-strata.sh" stop </dev/null >/dev/null 2>&1 &
      stop_pid=$!
      ;;
    llama|radiance)
      if [ -n "$LLAMA_PID" ] && kill -0 "$LLAMA_PID" 2>/dev/null; then
        echo "vibe: stopping $STARTED... (Ctrl+C: return now, it keeps stopping in the background)" >&2
        kill -TERM -- "-$LLAMA_PID" 2>/dev/null || kill -TERM "$LLAMA_PID" 2>/dev/null || true
        stop_pid=$LLAMA_PID
      fi
      ;;
  esac
  if [ -n "$stop_pid" ]; then
    local src=0
    wait_pid "$stop_pid" || src=$?
    if [ "$src" = 130 ] && [ "$INTERRUPTED" = 1 ]; then
      echo "vibe: still stopping in the background" >&2
    elif [ "$STARTED" = strata ] && [ "$src" != 0 ]; then
      echo "vibe: could not stop Strata; run $HERE/host-strata.sh stop" >&2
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
# Usage: qwen_overlay <overlay> <provider> <display name> <base url> <model id> <ctx> <images 0|1>
qwen_overlay() {
  local src_dir="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"
  mirror_agent_dir "$src_dir" "$1"
  SRC_DIR="$src_dir" OVERLAY="$1" PROVIDER="$2" DISPLAY_NAME="$3" BASE_URL="$4" \
  MODEL_ID="$5" CTX="$6" IMAGES="$7" \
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
    "apiKey": "none",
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

# ---------------------------------------------------------------- llama.cpp
run_llama() {
  local log="${VIBE_LOG:-$HERE/logs/llama-server.log}"
  local model="${ALIAS:-qwen4-35b-a3b}"
  local ctx="${CTX:-131072}"
  local overlay="${VIBE_LLAMA_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/local-vibe/agent-llama}"
  # host-llama.sh runs text-only when MMPROJ is set but empty.
  local images=1
  [ "${MMPROJ-unset}" = "" ] && images=0

  if llama_healthy; then
    echo "vibe: using llama-server already running on $LLAMA_URL" >&2
  else
    if strata_up; then
      echo "vibe: Strata is running and holds the GPU; stop it first: $HERE/host-strata.sh stop" >&2
      exit 1
    fi
    if radiance_up; then
      echo "vibe: radiance is running and holds the GPU; stop it first" >&2
      exit 1
    fi
    if curl -s -o /dev/null "$LLAMA_URL" 2>/dev/null; then
      echo "vibe: something is listening on $LLAMA_URL but isn't a healthy llama-server; waiting for it..." >&2
    else
      mkdir -p "$(dirname "$log")"
      echo "vibe: starting llama-server (log: $log)..." >&2
      PORT="$LLAMA_PORT" ALIAS="$model" CTX="$ctx" setsid "$HERE/host-llama.sh" </dev/null >"$log" 2>&1 &
      LLAMA_PID=$!
      STARTED=llama
    fi

    for _ in $(seq 1 180); do
      llama_healthy && break
      if [ -n "$LLAMA_PID" ] && ! kill -0 "$LLAMA_PID" 2>/dev/null; then
        echo "vibe: llama-server exited during startup. Last log lines:" >&2
        tail -20 "$log" >&2
        exit 1
      fi
      sleep 1
    done
    llama_healthy || { echo "vibe: llama-server did not become healthy in 180s; see $log" >&2; exit 1; }
    echo "vibe: model loaded" >&2
  fi

  qwen_overlay "$overlay" local "Qwen4 35B-A3B (local llama.cpp)" "$LLAMA_URL/v1" "$model" "$ctx" "$images"

  echo "vibe: pi → local/$model @ $LLAMA_URL/v1" >&2
  run_pi --provider local --model "$model" "$@"
}

# ---------------------------------------------------------------- Strata
run_strata() {
  command -v strata >/dev/null || { echo "vibe: 'strata' not found on PATH" >&2; exit 1; }
  local src_dir="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"
  local overlay="${VIBE_STRATA_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/local-vibe/agent}"

  if ! strata_up; then
    if llama_healthy; then
      echo "vibe: llama-server is running on $LLAMA_URL and holds the GPU; stop it first" >&2
      exit 1
    fi
    if radiance_up; then
      echo "vibe: radiance is running and holds the GPU; stop it first" >&2
      exit 1
    fi
    STARTED=strata
    # Background + wait so Ctrl+C cancels at once; output minus the API key line.
    setsid "$HERE/host-strata.sh" start </dev/null > >(grep --line-buffered -v 'sk-strata' >&2) &
    START_PID=$!
    wait "$START_PID" || true
    START_PID=""
    strata_up || { echo "vibe: Strata failed to start (see 'strata logs')" >&2; exit 1; }
  fi

  # Live connection settings (URL, model id, context) from the running launch.
  local connect_json
  if ! connect_json="$(strata connect pi --output json 2>/dev/null)"; then
    echo "vibe: could not read the Strata connection — is 'strata launch' running?" >&2
    exit 1
  fi

  # The JSON output masks the key, so read it from the running launch's config
  # (the --config file of the serve.server process). STRATA_API_KEY overrides.
  local launch_cfg
  launch_cfg="$(pgrep -af 'serve\.server .*--config' | sed -n 's/.*--config \([^ ]*\).*/\1/p' | head -n1 || true)"
  if [ -z "${STRATA_API_KEY:-}" ] && [ ! -r "$launch_cfg" ]; then
    echo "vibe: no running Strata server found, or set STRATA_API_KEY" >&2
    exit 1
  fi

  mirror_agent_dir "$src_dir" "$overlay"

  # Generate merged models.json / settings.json; prints "<baseUrl> <modelId>".
  local base_url model_id
  read -r base_url model_id < <(
    CONNECT_JSON="$connect_json" LAUNCH_CFG="$launch_cfg" SRC_DIR="$src_dir" OVERLAY="$overlay" \
    VIBE_THINKING="${VIBE_THINKING:-medium}" VIBE_MAX_TOKENS="${VIBE_MAX_TOKENS:-16384}" \
    python3 -I - <<'PY'
import json, os

connect = json.loads(os.environ["CONNECT_JSON"])
if not connect.get("ok"):
    raise SystemExit("vibe: strata connect reported a problem")
files = {os.path.basename(f["path"]): json.loads(f["text"]) for f in connect["files"]}
src, out = os.environ["SRC_DIR"], os.environ["OVERLAY"]

def load(name):
    try:
        with open(os.path.join(src, name)) as fh:
            return json.load(fh)
    except FileNotFoundError:
        return {}

def write(name, data):
    path = os.path.join(out, name)
    fd = os.open(path + ".tmp", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as fh:
        json.dump(data, fh, indent=2)
    os.replace(path + ".tmp", path)

# models.json: your providers + strata's provider
strata_provider = files["models.json"]["providers"]["strata"]
launch = {}
if os.path.isfile(os.environ.get("LAUNCH_CFG", "")):
    with open(os.environ["LAUNCH_CFG"]) as fh:
        launch = json.load(fh)
strata_provider["apiKey"] = os.environ.get("STRATA_API_KEY") or launch["api_key"]
# `strata connect pi` always advertises text-only input, even when the launch
# runs the picture reader (strata-vision). Without "image" pi won't send images.
images = os.environ.get("VIBE_IMAGES", "auto")
has_vision = bool(launch.get("vision")) if images == "auto" else images == "1"
for m in strata_provider["models"]:
    # Strata's default 4096 output cap is tight for a coding agent writing files.
    m["maxTokens"] = max(m.get("maxTokens", 0), int(os.environ["VIBE_MAX_TOKENS"]))
    if has_vision:
        m["input"] = sorted(set(m.get("input", ["text"])) | {"image"}, key=["text", "image"].index)
        # Shrink big screenshots before upload: the CPU reader is slow on large images.
        m.setdefault("inputLimits", {"images": {"resize": {
            "maxWidth": 1568, "maxHeight": 1568, "maxBytes": 1048576, "jpegQuality": 85}}})
models = load("models.json")
models.setdefault("providers", {})["strata"] = strata_provider
write("models.json", models)

# settings.json: your settings + strata's defaults
settings = load("settings.json")
settings.update(files["settings.json"])
settings["defaultThinkingLevel"] = os.environ["VIBE_THINKING"]
settings["enabledModels"] = ["strata/*"]
write("settings.json", settings)

print(strata_provider["baseUrl"], strata_provider["models"][0]["id"])
PY
  )
  [ -n "${model_id:-}" ] || { echo "vibe: could not build the Pi config for Strata" >&2; exit 1; }

  # Fail fast if the server isn't answering (key read from the overlay file, not argv).
  python3 -I - "$base_url" "$overlay/models.json" <<'PY' || { echo "vibe: Strata at $base_url is not responding" >&2; exit 1; }
import json, sys, urllib.request
base, models_path = sys.argv[1], sys.argv[2]
key = json.load(open(models_path))["providers"]["strata"]["apiKey"]
req = urllib.request.Request(base.rstrip("/") + "/models", headers={"Authorization": f"Bearer {key}"})
urllib.request.urlopen(req, timeout=5).read()
PY

  echo "vibe: pi → strata/$model_id @ $base_url" >&2
  export PI_CODING_AGENT_DIR="$overlay"
  run_pi --provider strata --model "$model_id" "$@"
}

# ---------------------------------------------------------------- radiance
run_radiance() {
  local log="${VIBE_RADIANCE_LOG:-$HERE/logs/radiance.log}"
  local model="${ALIAS:-qwen4-35b-a3b}"
  local ctx="${CTX:-131072}"
  local overlay="${VIBE_RADIANCE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/local-vibe/agent-radiance}"

  if radiance_healthy; then
    echo "vibe: using radiance already running on $RAD_URL" >&2
  else
    if strata_up; then
      echo "vibe: Strata is running and holds the GPU; stop it first: $HERE/host-strata.sh stop" >&2
      exit 1
    fi
    if llama_healthy; then
      echo "vibe: llama-server is running on $LLAMA_URL and holds the GPU; stop it first" >&2
      exit 1
    fi
    if radiance_up; then
      echo "vibe: radiance is already starting or running elsewhere; waiting for $RAD_URL..." >&2
    else
      mkdir -p "$(dirname "$log")"
      echo "vibe: starting radiance (log: $log)..." >&2
      PORT="$RAD_PORT" ALIAS="$model" CTX="$ctx" setsid "$HERE/host-radiance.sh" </dev/null >"$log" 2>&1 &
      LLAMA_PID=$!
      STARTED=radiance
    fi

    # Loading takes about a minute (a cold page cache makes it longer).
    for _ in $(seq 1 300); do
      radiance_healthy && break
      if [ -n "$LLAMA_PID" ] && ! kill -0 "$LLAMA_PID" 2>/dev/null; then
        echo "vibe: radiance exited during startup. Errors and warnings from the log:" >&2
        grep -E '^(E|W) ' "$log" | tail -10 >&2 || tail -20 "$log" >&2
        exit 1
      fi
      sleep 1
    done
    radiance_healthy || { echo "vibe: radiance did not become ready in 300s; see $log" >&2; exit 1; }
    echo "vibe: model loaded" >&2
  fi

  qwen_overlay "$overlay" radiance "Qwen4 35B-A3B (local radiance)" "$RAD_URL/v1" "$model" "$ctx" 1

  echo "vibe: pi → radiance/$model @ $RAD_URL/v1" >&2
  run_pi --provider radiance --model "$model" "$@"
}

"run_$BACKEND" "$@"
