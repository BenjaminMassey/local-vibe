# Pi setup

[Pi](https://pi.dev/) is the coding agent. `vibe.sh` runs it; this repo never changes
your Pi install or its config folder (`~/.pi/agent`).

## Install

Pi needs `curl`, `python3` and Node >= 22.19.

### Node

If your distro's Node is older than 22.19, install a standalone Node 22 where Pi's
installer looks for it (`~/.local/share/pi-node/current`). This checks the download
against Node's published checksums:

```bash
B=https://nodejs.org/dist/latest-v22.x
curl -fsSLO $B/SHASUMS256.txt
f=$(awk '$2 ~ /^node-v.*-linux-x64\.tar\.xz$/ {print $2; exit}' SHASUMS256.txt)
curl -fsSLO $B/$f && grep " $f\$" SHASUMS256.txt | sha256sum -c -
mkdir -p ~/.local/share/pi-node && tar -xf $f -C ~/.local/share/pi-node
ln -sfn ~/.local/share/pi-node/${f%.tar.xz} ~/.local/share/pi-node/current
```

### Pi

Download the installer, read it, then run it. Pi goes to `~/.pi/agent/` and is linked
as `~/.local/bin/pi`:

```bash
curl -fsSL https://pi.dev/install.sh -o install.sh
PATH="$HOME/.local/share/pi-node/current/bin:$PATH" sh install.sh
pi install npm:pi-web-access       # optional: web_search / fetch_content tools
```

`vibe.sh` finds `pi` on your PATH, then at `~/.local/bin/pi`. Set `PI=/path/to/pi` to
use another one.

## Config

`pi/` holds example config. Copy it into Pi's folder (merge by hand if you already
have these files):

```bash
cp pi/models.json pi/settings.json pi/web-search.json ~/.pi/agent/
```

| File | What it sets |
|---|---|
| `settings.json` | Default model and thinking level, compaction (reserve 20K tokens, keep the last 20K), a 10-minute HTTP idle timeout (long prompts take a while), analytics and telemetry off, Pi's built-in llama.cpp extension off, the `pi-web-access` package |
| `models.json` | A `local` provider for llama.cpp at `http://127.0.0.1:11434/v1`, at the default settings |
| `web-search.json` | `pi-web-access`: no browser cookies, no remote fetch providers, at most 12,000 characters of a page inline |

`vibe.sh` doesn't need `models.json`. On each run it writes its own provider, matching
the running server (see [How it works](how-it-works.md#pi-config)). The copy in `pi/` is
for running `pi` by itself against a llama-server you started by hand.

## Thinking levels

Qwen4 has four reasoning efforts. Pi's `--thinking` flag picks one
(`vibe --thinking xhigh`):

| Pi level | Qwen4 effort | Sampling |
|---|---|---|
| `off` | thinking disabled | temp 0.7, top-p 0.8, top-k 20, presence penalty 1.5 |
| `low` | `low` | temp 1.0, top-p 0.95, top-k 20 |
| `high` (default) | `high`, Qwen4's own default | same |
| `xhigh` | `xhigh` | same |

Pi's `minimal` and `medium` levels aren't supported. The effort goes to the model as the
chat template's `reasoning_effort`, and earlier thinking is kept in the conversation
(`preserve_thinking`). The sampling values are Qwen's recommendations.

## Keys inside Pi

| Key | Does |
|---|---|
| Esc | Stop the agent's current turn |
| Ctrl+C | Clear the editor |
| Ctrl+C twice, or Ctrl+D on an empty editor | Quit Pi (and stop the server) |
