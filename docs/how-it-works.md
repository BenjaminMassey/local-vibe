# How it works

What `vibe.sh` does on each run, how Pi reaches each model server, and every option.

## Files

| File | What it is |
|---|---|
| `vibe.sh` | The launcher: picks a backend, starts or finds its server, writes Pi's provider config, runs Pi, stops the server |
| `host-llama.sh` | Runs `llama-server` with this repo's settings ([llama.cpp](llama-cpp.md)) |
| `host-radiance.sh` | Writes a radiance config and runs radiance ([radiance](radiance.md)) |
| `pi/` | Example Pi config ([Pi setup](pi.md)) |
| `logs/` | Server logs, when `vibe` starts a server: `llama-server.log`, `radiance.log` |

The host scripts work alone too, as plain foreground servers.

## A run, step by step

```
vibe [llama|radiance] [--ip ADDR[:PORT]] [pi args...]
```

1. **Pick the backend.** The first argument if it's `llama` or `radiance`, otherwise
   `VIBE_BACKEND`, otherwise `llama`. Then `--ip`, if given. Everything left goes to Pi.
2. **Find or start the server.**
   - With `--ip`: check that the server there answers, and stop with an error if not.
     Nothing is started.
   - Without: if the backend's server is already healthy on this machine, use it.
     Otherwise check that the *other* backend isn't running (both need the whole GPU),
     start the host script in the background with its output in `logs/`, and wait until
     the model is loaded: up to 3 minutes for llama.cpp, 5 for radiance. If the server
     dies while loading, the end of its log is printed.
3. **Ask the server about itself**: model id, context size, and (llama.cpp) whether it
   takes images.
4. **Write Pi's config** for this server into a separate folder (below).
5. **Run Pi** in the current directory, pointed at that provider and model.
6. **When Pi exits, stop the server**, but only if this run started it, and not with
   `VIBE_KEEP_HOST=1`. A server that was already running, or is on another machine, is
   left alone.

## Routing

| | llama.cpp | radiance |
|---|---|---|
| Port | 11434 (`PORT`) | 11435 (`VIBE_RADIANCE_PORT`) |
| Listens on, started by `vibe` | 127.0.0.1 | 127.0.0.1 |
| Listens on, host script run by hand | 0.0.0.0 (`HOST`) | 0.0.0.0 (`HOST`) |
| Ready when | `GET /health` says `"ok"` | `GET /health` lists the model as `"resident"` |
| Model id and context from | `/v1/models`, `/props` (`n_ctx`, `modalities.vision`) | `/v1/models` (`max_model_len`) |
| Pi provider | `local` | `radiance` |
| Pi config folder | `~/.cache/local-vibe/agent-llama` | `~/.cache/local-vibe/agent-radiance` |
| API key variable | `LLAMA_API_KEY` | `RADIANCE_API_KEY` |
| Log | `logs/llama-server.log` | `logs/radiance.log` |

Both servers speak the OpenAI chat API at `/v1`, and Pi uses it for both. The different
ports mean one can't be mistaken for the other. With `--ip`, the address replaces
127.0.0.1 for the chosen backend ([Another machine](remote.md)).

If the server doesn't report something, `vibe` falls back to `ALIAS` for the model id,
`CTX` for the context size, and `MMPROJ` for images.

## Pi config

Pi reads its config from `~/.pi/agent`. `vibe` never changes that folder. Instead, each
run builds a separate one (an "overlay") and points Pi at it with `PI_CODING_AGENT_DIR`:

- Everything in `~/.pi/agent` (logins, packages, extensions, sessions, ...) is linked in,
  so Pi behaves as usual and both backends share the same sessions: `vibe -c` continues
  your last session whichever backend it was on.
- `models.json` and `settings.json` are copies of yours with one provider added (`local`
  or `radiance`) and made the default. That provider is written fresh on each run from
  what the server reports, so its context size always matches the server. That matters:
  Pi uses it to decide when to compact the conversation.
- The folder is readable only by you, since `models.json` can hold an API key.

The provider is the same for both backends apart from its name and URL: Qwen4's thinking
levels and sampling ([Pi setup](pi.md#thinking-levels)), up to 32K output tokens (a
quarter of the context if that's smaller), and images resized to at most 1568×1568 px
and 1 MiB before they're sent.

## One GPU, one server

llama.cpp and radiance each need most of the GPU's memory, so `vibe` won't start one
while the other is running on this machine. Stop the other one first. If `vibe` started
it, quitting its Pi session stops it.

## Ctrl+C

| When | Ctrl+C does |
|---|---|
| The model is loading | Cancel, and stop the server if this run started it |
| In Pi | Pi's own keys: Esc stops the agent's turn, Ctrl+C clears the editor, Ctrl+C twice or Ctrl+D quits |
| The server is stopping | Return to the shell now; the server finishes stopping in the background |

Servers run in their own session (`setsid`), so stray Ctrl+C presses never reach them
directly. Only `vibe` starts and stops them.

## All options

### `vibe.sh`

| Variable | Default | What it does |
|---|---|---|
| `VIBE_BACKEND` | `llama` | Backend when none is given: `llama` or `radiance` |
| `VIBE_IP` | | Same as `--ip`: use a server on another machine |
| `VIBE_KEEP_HOST` | | `1` leaves a server it started running after Pi exits |
| `PI` | `pi` on PATH, else `~/.local/bin/pi` | The Pi binary |
| `PI_CODING_AGENT_DIR` | `~/.pi/agent` | Your Pi config folder, which the overlays copy from |
| `PORT` | `11434` | llama.cpp port |
| `VIBE_RADIANCE_PORT` | `11435` | radiance port |
| `LLAMA_API_KEY` / `RADIANCE_API_KEY` | | Key for a server that requires one |
| `ALIAS` | `qwen4-35b-a3b` | Model id (fallback, and for a server `vibe` starts) |
| `CTX` | `131072` | Context size (fallback, and for a server `vibe` starts) |
| `VIBE_LOG` | `logs/llama-server.log` | llama.cpp log |
| `VIBE_RADIANCE_LOG` | `logs/radiance.log` | radiance log |
| `VIBE_LLAMA_DIR` | `~/.cache/local-vibe/agent-llama` | llama.cpp overlay folder |
| `VIBE_RADIANCE_DIR` | `~/.cache/local-vibe/agent-radiance` | radiance overlay folder |

Any other variable reaches the host script when `vibe` starts a server, so every setting
in [llama.cpp](llama-cpp.md#settings) and [radiance](radiance.md#settings) works with
`vibe` too: `KV_TYPE=f16 vibe`, `MTP_N=0 vibe radiance`.

### Host scripts

See [llama.cpp settings](llama-cpp.md#settings) and
[radiance settings](radiance.md#settings).
