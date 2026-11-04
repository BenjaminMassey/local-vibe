#!/usr/bin/env bash
# host-strata.sh — start / stop / check the local Strata server from a saved launch preset.
#
# Usage: ./host-strata.sh [start|stop|status|restart]    (default: start)
# Env:   STRATA_PRESET   preset name (default "Gyro-M 128K"; see `strata launch --list-presets`)
#
# `start` returns once the server is serving; it keeps running in the background
# until `./host-strata.sh stop`. Starting when the same preset is already serving is a no-op.
set -euo pipefail

PRESET="${STRATA_PRESET:-Gyro-M 128K}"
command -v strata >/dev/null || { echo "host: 'strata' not found on PATH" >&2; exit 1; }

# Exit 0 if a Strata server is answering (needs the running launch's config file).
is_up() {
  local cfg
  cfg="$(pgrep -af 'serve\.server .*--config' | sed -n 's/.*--config \([^ ]*\).*/\1/p' | head -n1 || true)"
  [ -r "$cfg" ] || return 1
  python3 -I - "$cfg" <<'PY'
import json, sys, urllib.request
cfg = json.load(open(sys.argv[1]))
req = urllib.request.Request(f"http://{cfg.get('host', '127.0.0.1')}:{cfg.get('port', 8080)}/v1/models",
                             headers={"Authorization": f"Bearer {cfg.get('api_key', '')}"})
urllib.request.urlopen(req, timeout=5).read()
PY
}

case "${1:-start}" in
  start)
    echo "host: starting Strata preset '$PRESET' (can take a minute or two)..." >&2
    # --no-tui: serve in the background, print the address, return.
    strata launch --preset "$PRESET" --no-tui --yes </dev/null
    for _ in $(seq 1 120); do is_up && { echo "host: Strata is serving" >&2; exit 0; }; sleep 2; done
    echo "host: Strata did not become ready (see 'strata logs')" >&2
    exit 1
    ;;
  stop)
    strata launch --stop --preset "$PRESET" </dev/null
    ;;
  restart)
    "$0" stop || true
    "$0" start
    ;;
  status)
    if is_up; then echo "up"; else echo "down"; exit 1; fi
    ;;
  *)
    echo "usage: $0 [start|stop|status|restart]" >&2
    exit 2
    ;;
esac
