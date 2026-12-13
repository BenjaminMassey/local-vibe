# local-vibe

The [Pi](https://pi.dev/) coding agent against a local model, with one of two backends:

| Backend | Server | Model |
|---|---|---|
| `llama` (default) | llama.cpp `llama-server` (Vulkan) | Qwen4-35B-A3B (Unsloth UD-IQ3_S) |
| `strata` | Strata (`strata launch`) | whatever its preset launches |

## Usage

```bash
alias vibe='/path/to/vibe.sh'   # in ~/.bashrc

cd some/project
vibe                  # llama.cpp
vibe strata           # Strata
vibe -c               # continue the last Pi session (llama.cpp)
vibe strata -c        # continue the last Pi session (Strata)
vibe --thinking off   # any other args go straight to pi
```

`vibe.sh` starts the server if needed, opens Pi in the current directory, and
stops the server when Pi exits (only if it started it; `VIBE_KEEP_HOST=1` keeps it
running). The backends share the GPU, so it refuses to start one while the other
is running. Both use the same Pi sessions, so `-c` works across backends.

Set `VIBE_BACKEND=strata` to change the default backend.

**Keys:**

| When | Key | Does |
|---|---|---|
| Model loading | Ctrl+C | Cancel and stop the server |
| In Pi | Esc | Abort the agent's current turn |
| In Pi | Ctrl+C / Ctrl+C twice / Ctrl+D | Clear the editor / quit / quit (empty editor) |
| Shutting down | Ctrl+C | Return to the shell now; the server keeps stopping in the background |

Extra Ctrl+C presses can't interrupt a shutdown: the server runs in its own session.

| File | Purpose |
|---|---|
| `vibe.sh` | Launcher (see the header for all env options) |
| `host-strata.sh` | `start` / `stop` / `status` / `restart` a Strata preset (`STRATA_PRESET`, default `Gyro-M 128K`) |
| `host-llama.sh` | Runs `llama-server` with tuned settings (`CTX`, `KV_TYPE`, `MTP_N`, `MMPROJ`, `PORT`, ...). Log: `logs/llama-server.log` |
| `pi/` | Example Pi config: `models.json` (the `local` llama.cpp provider), `settings.json`, `web-search.json` |

## Setup

### 1. Pi

Needs `curl`, `python3`, and Node >= 22.19. If your distro's Node is older, install a
standalone Node 22 where Pi's installer looks for it:

```bash
B=https://nodejs.org/dist/latest-v22.x
curl -fsSLO $B/SHASUMS256.txt
f=$(awk '$2 ~ /^node-v.*-linux-x64\.tar\.xz$/ {print $2; exit}' SHASUMS256.txt)
curl -fsSLO $B/$f && grep " $f\$" SHASUMS256.txt | sha256sum -c -
mkdir -p ~/.local/share/pi-node && tar -xf $f -C ~/.local/share/pi-node
ln -sfn ~/.local/share/pi-node/${f%.tar.xz} ~/.local/share/pi-node/current
```

Install Pi (read the script first). It goes to `~/.pi/agent/`, linked as `~/.local/bin/pi`:

```bash
curl -fsSL https://pi.dev/install.sh -o install.sh
PATH="$HOME/.local/share/pi-node/current/bin:$PATH" sh install.sh
pi install npm:pi-web-access       # optional: web_search / fetch_content tools
```

Copy the example config (merge it by hand if you already have these files):

```bash
cp pi/models.json pi/settings.json pi/web-search.json ~/.pi/agent/
```

`vibe.sh` finds `pi` on PATH, then at `~/.local/bin/pi`. Set `PI=` to use another path.

### 2a. Strata

Install Strata with the installer from [Niko1221/Strata](https://github.com/Niko1221/Strata)
(read the script first). It links `strata` into `~/.local/bin`:

```bash
curl -fsSL https://github.com/Niko1221/Strata/releases/latest/download/install.sh -o install.sh && sh install.sh
strata launch
```

In the `strata launch` screens, pick a model and size, and save it as a preset
named `Gyro-M 128K` (or set `STRATA_PRESET` to your preset's name). The first run
downloads the engine and model and tunes it. Then stop it with `strata launch --stop`,
so `vibe.sh` can start and stop it itself.

- To use a different preset, set `STRATA_PRESET`. List presets with
  `strata launch --list-presets`.
- You don't need to configure Pi for Strata. Each run writes the `strata` provider into
  an overlay at `~/.cache/local-vibe/agent`, and `~/.pi/agent` is never modified.

### 2b. llama.cpp

Default paths are set in `host-llama.sh`. Override them with `LLAMA_DIR`, `MODEL_DIR`,
`QUANT`, `MODEL` and `MMPROJ` (`MMPROJ=` with no value runs text-only).

```bash
# Vulkan build of llama.cpp with Qwen4 support (build 12973 or newer; needs `--ple`):
# unpack a release (llama-*-bin-ubuntu-vulkan-x64) from
# https://github.com/ggml-org/llama.cpp/releases into ~/Development/ai/tools/llama-cpp/

cd ~/Development/ai/models/llm
pipx run --spec huggingface_hub hf download unsloth/Qwen4-35B-A3B-GGUF \
    --include "UD-IQ3_S/*" --local-dir Qwen4-35B-A3B-GGUF     # 18.3 GB + 11.5 GB
pipx run --spec huggingface_hub hf download unsloth/Qwen4-35B-A3B-GGUF \
    mmproj-F16.gguf --local-dir Qwen4-35B-A3B-GGUF            # vision, 0.9 GB
```

- Each quant is two files. `-00001` is the model and goes to VRAM. `-00002` is only
  the 20B n-gram "engram" table, which `host-llama.sh` keeps in system RAM
  (`--override-tensor per_layer_token_embd=CPU`), so it costs RAM, not VRAM. To use a
  more precise table from the repo's `engram/` folder, set `PLE=<path>`.
- `pi/models.json` defines the `local` provider: `http://127.0.0.1:11434/v1`, model
  `qwen4-35b-a3b`, `contextWindow: 131072`. **If you change `CTX` in `host-llama.sh`,
  change `contextWindow` to match.** Otherwise compaction triggers at the wrong point.
- Thinking: Pi's `--thinking off|low|high|xhigh` is sent as Qwen4's `reasoning_effort`
  (Pi's `minimal`/`medium` aren't supported). The default is `high`, Qwen4's own default.
  Sampling follows Qwen's recommendations (thinking: temp 1.0, top-p 0.95; off: temp 0.7,
  top-p 0.8, presence penalty 1.5).
- The defaults are tuned for a 20 GB GPU: 128K context (~19.4 GB VRAM incl. desktop),
  q8_0 KV cache, and the vision projector on CPU. Measured: ~74 tok/s decode, ~60 tok/s
  and ~1,000 tok/s prefill at 124K tokens. `CTX=196608` also fits with ~0.7 GB to spare.
- MTP speculative decoding is off (`MTP_N=0`): with only 3B active parameters, it was
  slower here (~46 tok/s at `MTP_N=3`).
- With Resizable BAR off, keep `GGML_VK_DISABLE_HOST_VISIBLE_VIDMEM=1` (the script's
  default). Without it, decode speed drops by about 6x.
