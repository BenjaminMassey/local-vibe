# radiance backend

[radiance](https://codeberg.org/StillDeadcode/radiance) is an inference server for AMD
GPUs (C++ and HIP, on ROCm). `host-radiance.sh` runs it with davetha's IQ4R-V4 build of
Qwen4-35B-A3B. On the same 20 GB card it decodes almost twice as fast as llama.cpp, and
it caches the conversation so far, so a long session's next turn starts in about a second.

```bash
vibe radiance             # Pi on radiance (started and stopped for you)
./host-radiance.sh        # or run the server by hand (it listens on the LAN; see remote.md)
```

## Install

### 1. ROCm

You need ROCm **7.2 or newer** in `/opt/rocm` (this machine has 7.2.4, the
`rocm-hip-sdk` package from AMD's apt repository). Follow AMD's ROCm install guide for
your distro, then check:

```bash
cat /opt/rocm/.info/version          # 7.2.x or newer
/opt/rocm/bin/rocminfo | grep gfx    # your GPU, e.g. gfx1100 for an RX 7900 XT
```

Your user must be in the `video` and `render` groups to use the GPU.

### 2. Resizable BAR

In your firmware (BIOS/UEFI) settings, turn on **Above 4G Decoding** and **Re-Size BAR
Support**. Without them, radiance keeps kernel arguments in system RAM and every kernel
launch reads them over PCIe.

### 3. Build radiance

You also need git, CMake 3.21+ and Ninja. Clone and build it at
`~/Development/ai/tools/radiance`:

```bash
git clone https://codeberg.org/StillDeadcode/radiance.git ~/Development/ai/tools/radiance
cd ~/Development/ai/tools/radiance
cmake -S . -B build -G Ninja -DRAD_GPU_TARGETS=gfx1100 -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_HIP_COMPILER=/opt/rocm/llvm/bin/clang++ -DCMAKE_HIP_FLAGS="-isystem /opt/rocm/include"
cmake --build build
```

- `RAD_GPU_TARGETS` is your GPU's `gfx` name from `rocminfo`.
- `-isystem /opt/rocm/include` is needed on Debian 13. Debian ships its own HIP 5.7
  headers in `/usr/include/hip`, and without the flag they are used in place of ROCm's.

The result is `build/bin/radiance`. If you build it elsewhere, set `RADIANCE_DIR` (the
source folder) or `RADIANCE_BIN` (the binary). `host-radiance.sh` points radiance at its
plugins with `RADIANCE_HOME=$RADIANCE_DIR/build/radiance_home`.

### 4. Model

The model is one 40 GiB `.rad` repo,
[davetha/Qwen4-35B-A3B-Radiance-IQ4R-V4](https://huggingface.co/davetha/Qwen4-35B-A3B-Radiance-IQ4R-V4).
radiance would download it on its first start, but that start would then take as long as
the download, so fetch it first. radiance's own downloader needs `curl` and `jq`, can be
re-run to resume, and checks every file's hash:

```bash
cd ~/Development/ai/tools/radiance
scripts/hfget.sh davetha/Qwen4-35B-A3B-Radiance-IQ4R-V4 \
  ~/.cache/radiance/hf/davetha/Qwen4-35B-A3B-Radiance-IQ4R-V4
```

That's where radiance looks for a Hugging Face repo id. To use a local `.rad` file
instead, set `MODEL=/path/to/model.rad`.

### 5. Try it

```bash
cd some/project
vibe radiance
```

Loading takes about a minute (longer if the model isn't in the page cache yet). The
server log is in `logs/radiance.log`. To validate the config and print what radiance
makes of it, without serving:

```bash
./host-radiance.sh --check
```

## How Pi reaches it

- radiance listens on port **11435** (`VIBE_RADIANCE_PORT` for `vibe`, `PORT` for
  `host-radiance.sh`), so it can't be mistaken for llama-server on 11434. When `vibe`
  starts it, it listens on 127.0.0.1 only. Run by hand, it listens on all interfaces.
- radiance reads its settings from a YAML file. `host-radiance.sh` writes it on every
  start, from the variables below, to `~/.cache/local-vibe/radiance.yaml`. Don't edit
  that file; it's overwritten.
- Pi talks to it through a provider named `radiance` at `http://127.0.0.1:11435/v1`,
  using the OpenAI chat API. The model id is `qwen4-35b-a3b` (`ALIAS`).
- `vibe` writes that provider on every run, with the model id and context size the
  server reports (`/v1/models`).
- If a ready radiance is already on the port, `vibe` uses it and leaves it running when
  you quit.

[How it works](how-it-works.md) has the full picture.

## Settings

All of these are environment variables, for `vibe radiance` or `host-radiance.sh`:

```bash
CTX=65536 vibe radiance
VISION_PLACEMENT=vram vibe radiance
```

| Variable | Default | What it does |
|---|---|---|
| `CTX` | `131072` | Context size in tokens (128K) |
| `KV_TYPE` | `i8` | KV cache type: `bf16`, `i8`, `i6r`, `i4r` or `fp8` |
| `MTP_N` | `2` | Speculative decoding depth with the model's MTP head. `0` is off |
| `VISION_PLACEMENT` | `ram` | Where the vision tower lives: `ram` or `vram` (below) |
| `HOST_POOL_MIB` | `6144` | Pinned RAM for weights that don't fit in VRAM. **Must stay set** |
| `CHECKPOINT_SLOTS` | `32` | Saved conversation states, 62.5 MiB of pinned RAM each |
| `PREFIX_CACHE_MIB` | `2048` | RAM for cached prompt prefixes |
| `MAX_SEQS` | `1` | Conversations at once. Each one reserves its own KV cache |
| `PORT` | `11435` | Port (for `host-radiance.sh`; `vibe` uses `VIBE_RADIANCE_PORT`) |
| `HOST` | `0.0.0.0` | Listen address when run by hand (`vibe` always uses 127.0.0.1) |
| `ALIAS` | `qwen4-35b-a3b` | Model id the server answers to |
| `RADIANCE_API_KEY` | | Require this key on requests (see [remote.md](remote.md)) |
| `MODEL` | `davetha/Qwen4-35B-A3B-Radiance-IQ4R-V4` | Hugging Face repo id or local `.rad` path |
| `RADIANCE_DIR` | `~/Development/ai/tools/radiance` | radiance source and build folder |
| `RADIANCE_BIN` | `$RADIANCE_DIR/build/bin/radiance` | The binary |
| `RADIANCE_HOME` | `$RADIANCE_DIR/build/radiance_home` | radiance's plugin folder |

Arguments after `./host-radiance.sh` go straight to `radiance`.

The fixed settings: one GPU (`tp: 1`), experts that don't fit in VRAM kept in pinned RAM,
with the busiest ones moved into VRAM as they're used (`placement: expert_tiered`), and
the n-gram table read from disk
(`ngram-placement: disk`). Sampling comes from Pi with each request (see
[Pi setup](pi.md#thinking-levels)).

**`HOST_POOL_MIB` must stay set.** radiance's automatic size is 0 on this machine, and
startup then fails with "out of memory".

## Memory and speed

At the defaults on a 20 GB RX 7900 XT with 32 GB of RAM:

| Where | What |
|---|---|
| VRAM | 16.7 GiB of weights (the trunk and most experts) + 1.6 GiB of KV cache for 128K (11.8 KiB a token, int8) |
| Pinned RAM | ~2.7 GiB: ~1 GiB of experts (they cross PCIe), the token embedding, the vision tower; plus 2 GiB of conversation checkpoints and up to 2 GiB of prefix cache |
| NVMe | The 19 GiB n-gram table, read in place from the model file |

**Vision:** with `VISION_PLACEMENT=ram`, the vision tower (852 MiB) stays in RAM and the
GPU reads it once per image, which leaves its VRAM for experts. `vram` makes the first
image faster, but pushes ~0.85 GiB more experts over PCIe.

Measured with Resizable BAR on, PCIe 3.0 x16:

- ~133 tok/s decode on short contexts, ~110 tok/s at 112K tokens.
- A 112K-token prompt took 24 s to read (~4,700 tok/s).
- The prefix is cached, so the next turn of the same conversation starts within a second.

**MTP is on at depth 2**, which the model card measured as the best depth for this model.
