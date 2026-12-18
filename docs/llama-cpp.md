# llama.cpp backend

The default backend. `host-llama.sh` runs llama.cpp's `llama-server` on Vulkan with
Unsloth's UD-IQ3_S quant of Qwen4-35B-A3B. The settings are tuned for a 20 GB GPU
(RX 7900 XT).

```bash
vibe                      # Pi on llama.cpp (started and stopped for you)
./host-llama.sh           # or run the server by hand (it listens on the LAN; see remote.md)
```

## Install

### 1. Vulkan

You need a Vulkan driver for your GPU. On Debian with an AMD card, that's Mesa's RADV:

```bash
sudo apt install mesa-vulkan-drivers libvulkan1 vulkan-tools
vulkaninfo --summary       # should list your GPU
```

Your user must be in the `video` and `render` groups to use the GPU.

### 2. llama.cpp

You need build **12973 or newer**, which added Qwen4 support (and `--ple`). Download a
Vulkan release (`llama-*-bin-ubuntu-vulkan-x64`) from
<https://github.com/ggml-org/llama.cpp/releases> and unpack it so that `llama-server`
sits at:

```
~/Development/ai/tools/llama-cpp/llama-server
```

Check it with `~/Development/ai/tools/llama-cpp/llama-server --version`. If you keep it
elsewhere, set `LLAMA_DIR` to that folder.

### 3. Model

About 31 GB in all, from [unsloth/Qwen4-35B-A3B-GGUF](https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF):

```bash
cd ~/Development/ai/models/llm
pipx run --spec huggingface_hub hf download unsloth/Qwen4-35B-A3B-GGUF \
    --include "UD-IQ3_S/*" --local-dir Qwen4-35B-A3B-GGUF     # 18.3 GB + 11.5 GB
pipx run --spec huggingface_hub hf download unsloth/Qwen4-35B-A3B-GGUF \
    mmproj-F16.gguf --local-dir Qwen4-35B-A3B-GGUF            # vision, 0.9 GB
```

You end up with:

```
~/Development/ai/models/llm/Qwen4-35B-A3B-GGUF/
├── mmproj-F16.gguf                                    vision projector (images)
└── UD-IQ3_S/
    ├── Qwen4-35B-A3B-UD-IQ3_S-00001-of-00002.gguf     the model: goes to VRAM
    └── Qwen4-35B-A3B-UD-IQ3_S-00002-of-00002.gguf     the n-gram table: stays in RAM
```

The second file holds only the 20B "engram" n-gram table (`per_layer_token_embd`).
`host-llama.sh` keeps it in system RAM, so it costs RAM, not VRAM. llama.cpp finds it
next to the first file.

To use another folder or quant, set `MODEL_DIR` or `QUANT` (or `MODEL` for the full path
of the `-00001` file).

### 4. Try it

```bash
cd some/project
vibe
```

The first start takes a while as the model is read from disk. The server log is in
`logs/llama-server.log`.

## How Pi reaches it

- `llama-server` listens on port **11434**. When `vibe` starts it, it listens on
  127.0.0.1 only. Run by hand, `host-llama.sh` listens on all interfaces.
- Pi talks to it through a provider named `local` at `http://127.0.0.1:11434/v1`, using
  the OpenAI chat API. The model id is `qwen4-35b-a3b` (`ALIAS`).
- `vibe` writes that provider on every run, from what the server reports: model id,
  context size (`/props`) and whether it takes images. Change `CTX` and Pi follows.
- If a healthy llama-server is already on the port, `vibe` uses it and leaves it running
  when you quit.

[How it works](how-it-works.md) has the full picture.

## Settings

All of these are environment variables, for `vibe` or `host-llama.sh`:

```bash
CTX=65536 vibe            # smaller context
MMPROJ= vibe              # text only
```

| Variable | Default | What it does |
|---|---|---|
| `CTX` | `131072` | Context size in tokens (128K) |
| `KV_TYPE` | `q8_0` | KV cache type, for both K and V |
| `MMPROJ` | `$MODEL_DIR/mmproj-F16.gguf` | Vision projector. Empty (`MMPROJ=`) runs text only |
| `MMPROJ_OFFLOAD` | `0` | `1` runs the vision projector on the GPU: faster images, ~1.2 GB more VRAM |
| `MTP_N` | `0` | Speculative decoding depth with the model's built-in MTP head. `0` is off |
| `PLE` | | Another n-gram table file (from the repo's `engram/` folder), in place of `-00002` |
| `PORT` | `11434` | Port |
| `HOST` | `0.0.0.0` | Listen address when run by hand (`vibe` always uses 127.0.0.1) |
| `ALIAS` | `qwen4-35b-a3b` | Model id the server answers to |
| `LLAMA_API_KEY` | | Require this key on requests (see [remote.md](remote.md)) |
| `LLAMA_DIR` | `~/Development/ai/tools/llama-cpp` | Folder with `llama-server` |
| `MODEL_DIR` | `~/Development/ai/models/llm/Qwen4-35B-A3B-GGUF` | Model folder |
| `QUANT` | `UD-IQ3_S` | Quant subfolder |
| `MODEL` | `$MODEL_DIR/$QUANT/…-00001-of-00002.gguf` | The model file |
| `GGML_VK_DISABLE_HOST_VISIBLE_VIDMEM` | `1` | See Resizable BAR below. Empty (`=`) turns it off |

Arguments after `./host-llama.sh` go straight to `llama-server`.

The fixed settings: all layers on the GPU, flash attention on, one conversation at a
time (`--parallel 1`), the model's chat template (`--jinja`), and Qwen's thinking-mode
sampling as the server default. Pi sends its own sampling with each request anyway
(see [Pi setup](pi.md#thinking-levels)).

## Memory and speed

At the defaults on a 20 GB card:

- **VRAM:** about 19.4 GB in use including the desktop, ~1 GB free.
- **Context:** every extra 64K costs ~0.35 GB. `CTX=196608` (192K) fits with ~0.7 GB
  to spare; 256K leaves under 0.4 GB, which is too tight.
- **KV cache:** small on this hybrid model, so it stays at `q8_0`, which is near lossless.
- **Vision:** the projector runs on the CPU by default, which saves ~1.2 GB of VRAM.
  Images are slower to read.

Measured with Resizable BAR off: ~74 tok/s decode on short contexts; at 124K tokens,
~60 tok/s decode and ~1,000 tok/s prefill.

**MTP is off** because it was slower here: ~46 tok/s at `MTP_N=3`. With only 3B active
parameters, checking the drafts costs more than they save.

## Resizable BAR

With Resizable BAR off, the CPU can only see a 256 MiB window of VRAM. llama.cpp puts
some buffers (such as the recurrent state) there, they spill into system RAM, and decode
drops about 6x (to ~10 tok/s). `GGML_VK_DISABLE_HOST_VISIBLE_VIDMEM=1` prevents that,
and `host-llama.sh` sets it by default.

With Resizable BAR on, it shouldn't matter. The numbers above were measured with it set,
so it stays the default. To compare without it:

```bash
GGML_VK_DISABLE_HOST_VISIBLE_VIDMEM= vibe
```

Setting it to `0` does not work: llama.cpp only checks that the variable exists.
