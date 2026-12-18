# local-vibe

The [Pi](https://pi.dev/) coding agent against a local model, with one of two backends:

| Backend | Server | Model |
|---|---|---|
| `llama` (default) | llama.cpp `llama-server` (Vulkan) | Qwen4-35B-A3B (Unsloth UD-IQ3_S) |
| `radiance` | [radiance](https://codeberg.org/StillDeadcode/radiance) (ROCm/HIP) | Qwen4-35B-A3B (IQ4R-V4) |

## Usage

```bash
alias vibe='/path/to/vibe.sh'   # in ~/.bashrc

cd some/project
vibe                  # llama.cpp
vibe radiance         # radiance
vibe -c               # continue the last Pi session (llama.cpp)
vibe radiance -c      # continue the last Pi session (radiance)
vibe --ip 192.168.0.147            # llama.cpp on another machine (see below)
vibe radiance --ip 192.168.0.147   # radiance on another machine
vibe --thinking off   # any other args go straight to pi
```

`vibe.sh` starts the server if needed, opens Pi in the current directory, and
stops the server when Pi exits (only if it started it; `VIBE_KEEP_HOST=1` keeps it
running). The backends share the GPU, so it refuses to start one while the other
is running. Both use the same Pi sessions, so `-c` works across backends.

Set `VIBE_BACKEND=radiance` to change the default backend.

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
| `host-llama.sh` | Runs `llama-server` with tuned settings (`CTX`, `KV_TYPE`, `MTP_N`, `MMPROJ`, `PORT`, ...). Log: `logs/llama-server.log` |
| `host-radiance.sh` | Writes a radiance config (`~/.cache/local-vibe/radiance.yaml`) and runs radiance (`CTX`, `KV_TYPE`, `MTP_N`, `VISION_PLACEMENT`, `HOST_POOL_MIB`, `PORT`, ...). Log: `logs/radiance.log` |
| `pi/` | Example Pi config: `models.json` (the `local` llama.cpp provider, for running `pi` by hand), `settings.json`, `web-search.json` |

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

### 2a. llama.cpp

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
- You don't need to configure Pi: each run writes a `local` provider into an overlay at
  `~/.cache/local-vibe/agent-llama`, and `~/.pi/agent` is never modified. Its model id,
  `contextWindow` and image support are read from the running server, so they always
  match it (`CTX=196608 vibe` just works). `pi/models.json` holds
  the same provider at the defaults, for running `pi` without `vibe.sh`.
- Thinking: Pi's `--thinking off|low|high|xhigh` is sent as Qwen4's `reasoning_effort`
  (Pi's `minimal`/`medium` aren't supported). The default is `high`, Qwen4's own default.
  Sampling follows Qwen's recommendations (thinking: temp 1.0, top-p 0.95; off: temp 0.7,
  top-p 0.8, presence penalty 1.5).
- The defaults are tuned for a 20 GB GPU: 128K context (~19.4 GB VRAM incl. desktop),
  q8_0 KV cache, and the vision projector on CPU. Measured (Resizable BAR off): ~74 tok/s
  decode on short contexts; at 124K tokens, ~60 tok/s decode and ~1,000 tok/s prefill.
  `CTX=196608` also fits with ~0.7 GB to spare.
- MTP speculative decoding is off (`MTP_N=0`): with only 3B active parameters, it was
  slower here (~46 tok/s at `MTP_N=3`).
- `GGML_VK_DISABLE_HOST_VISIBLE_VIDMEM=1` is the script's default. With Resizable BAR
  off, it is required: without it, decode speed drops by about 6x. With ReBAR on it
  shouldn't matter; `GGML_VK_DISABLE_HOST_VISIBLE_VIDMEM= vibe` runs without it.

### 2b. radiance

Needs ROCm 7.2+ in `/opt/rocm` and a source build of radiance in
`~/Development/ai/tools/radiance` (override with `RADIANCE_DIR` or `RADIANCE_BIN`).
On Debian 13, Debian's own HIP 5.7 headers in `/usr/include/hip` shadow ROCm's, so
configure with `-isystem /opt/rocm/include`:

```bash
cd ~/Development/ai/tools/radiance
cmake -S . -B build -G Ninja -DRAD_GPU_TARGETS=gfx1100 -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_HIP_COMPILER=/opt/rocm/llvm/bin/clang++ -DCMAKE_HIP_FLAGS="-isystem /opt/rocm/include"
cmake --build build

# The model (40 GiB). radiance would also fetch it on first start, but that start
# would then take as long as the download.
scripts/hfget.sh davetha/Qwen4-35B-A3B-Radiance-IQ4R-V4 \
  ~/.cache/radiance/hf/davetha/Qwen4-35B-A3B-Radiance-IQ4R-V4
```

- radiance listens on port 11435 (`VIBE_RADIANCE_PORT`), so it can't be mistaken for
  llama-server. You don't need to configure Pi: each run writes a `radiance` provider into
  an overlay at `~/.cache/local-vibe/agent-radiance`, and `~/.pi/agent` is never modified.
  Its model id and `contextWindow` are read from the running server.
- The defaults are tuned for a 20 GB RX 7900 XT with 32 GB RAM: 128K context (int8 KV,
  1.6 GiB), the vision tower in pinned RAM (`VISION_PLACEMENT=ram`; the GPU reads it once
  per image), and the 19 GiB n-gram table read in place from the NVMe. About 1 GiB of
  experts sits in pinned RAM and crosses PCIe.
- Measured (Resizable BAR on, PCIe 3.0 x16): ~133 tok/s decode on short contexts and
  ~110 tok/s at 112K tokens. A 112K-token prompt took 24 s (~4,700 tok/s), and its prefix
  is cached, so the next turn of the same conversation starts within a second.
- MTP speculative decoding is on at depth 2 (`MTP_N=2`), as the model card recommends.
- `HOST_POOL_MIB` must stay set. radiance's automatic size is 0 on this machine, and
  startup then fails with "out of memory".
- Turn on Resizable BAR ("Above 4G Decoding" + "Re-Size BAR Support"). Without it,
  radiance keeps kernel arguments in system RAM and every launch reads them over PCIe.

## Using a server on another machine

Run the model on the machine with the GPU, and Pi (with its tools, files and shell) on
another machine on the LAN. On the GPU machine, run a host script with a key. Run by
hand, the host scripts listen on all interfaces (`HOST=127.0.0.1` limits them to the
machine itself); servers that `vibe.sh` starts listen on 127.0.0.1 only.

```bash
LLAMA_API_KEY=<secret> ./host-llama.sh          # llama.cpp, port 11434
RADIANCE_API_KEY=<secret> ./host-radiance.sh    # radiance, port 11435
```

On the other machine, which needs Pi and a checkout of this repo but no GPU or server:

```bash
LLAMA_API_KEY=<secret> ./vibe.sh --ip 192.168.0.147
RADIANCE_API_KEY=<secret> ./vibe.sh radiance --ip 192.168.0.147   # --ip host:port also works
```

- `vibe.sh` never starts or stops a server given with `--ip`. `VIBE_IP` is the same as
  `--ip`, e.g. to make it the default on a laptop.
- The model id, `contextWindow` and image support are read from the server, so `CTX`,
  `MMPROJ` and the like only need setting on the GPU machine.
- Without a key, the host scripts still serve, with a warning: anyone who can reach the
  port can use the model. The key travels as plain HTTP on the LAN. Over the internet,
  use a VPN or an SSH tunnel (`ssh -L 11434:127.0.0.1:11434 gpu-box`, then
  `--ip 127.0.0.1`) instead of opening the port.
