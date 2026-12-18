# local-vibe

Run the [Pi](https://pi.dev/) coding agent on a local model (Qwen4-35B-A3B, currently) with one
command. `vibe.sh` starts a model server, opens Pi in your current directory, and stops
the server when you quit.

There are two servers (backends) to choose from:

- **llama** (default): llama.cpp on Vulkan (widely usable)
- **radiance**: radiance on ROCm (faster for appropriate AMD cards)

## Usage

Add an alias once:

```bash
alias vibe='/path/to/local-vibe/vibe.sh'   # in ~/.bashrc
```

Then, from any project:

```bash
vibe                       # start Pi on llama.cpp
vibe radiance              # start Pi on radiance
vibe -c                    # continue your last Pi session
vibe --thinking off        # anything else goes straight to Pi
vibe --ip 192.168.0.147    # use the model server on another machine
```

Quit Pi with `/quit` or Ctrl+C twice: the server stops with it.

## Docs

- [Pi setup](docs/pi.md): install Pi, its config, thinking levels
- [llama.cpp](docs/llama-cpp.md): install, model download, settings, tuning
- [radiance](docs/radiance.md): install, model download, settings, tuning
- [Another machine](docs/remote.md): run the model on one machine and Pi on another
- [How it works](docs/how-it-works.md): server lifecycle, ports, Pi config, all options
