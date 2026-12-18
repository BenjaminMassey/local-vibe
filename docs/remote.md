# Using a model server on another machine

Run the model on the machine with the GPU, and Pi on another machine on your network,
such as a laptop. Pi's tools, files and shell commands all stay on the laptop; only the
prompts and replies go over the network.

```
 laptop                                    GPU machine (192.168.0.147)
 ┌──────────────────────────┐              ┌──────────────────────────────┐
 │ vibe --ip 192.168.0.147  │   HTTP       │ ./host-llama.sh     :11434   │
 │   └─ Pi, in your project ├─────────────►│   or                         │
 │      (tools run here)    │   + API key  │ ./host-radiance.sh  :11435   │
 └──────────────────────────┘              └──────────────────────────────┘
```

## Setup

**On the GPU machine**, start a server with a key of your choice. Run by hand, the host
scripts listen on all interfaces:

```bash
LLAMA_API_KEY=<secret> ./host-llama.sh          # llama.cpp, port 11434
RADIANCE_API_KEY=<secret> ./host-radiance.sh    # radiance, port 11435
```

It stays in the foreground; Ctrl+C stops it.

**On the other machine**, you need Pi ([Pi setup](pi.md)) and a copy of this repo, but no
GPU, llama.cpp or radiance. Use the same key:

```bash
LLAMA_API_KEY=<secret> vibe --ip 192.168.0.147
RADIANCE_API_KEY=<secret> vibe radiance --ip 192.168.0.147
```

## Details

- **`--ip`** takes an address, or an address and port (`--ip 192.168.0.147:9000`).
  Without a port it uses the backend's usual one (11434 or 11435). It goes right after
  the backend name (`vibe radiance --ip …`), or first if you use the default backend.
- **`VIBE_IP`** does the same as `--ip`. Put it (and the key) in the laptop's
  `~/.bashrc` to make plain `vibe` use the GPU machine.
- **Nothing on the other machine is started or stopped.** `vibe` checks that the server
  answers, uses it, and leaves it running when you quit.
- **Settings live on the GPU machine.** `vibe` reads the model id, context size and image
  support from the server. Set `CTX`, `MMPROJ` and the like where the server runs.
- **One conversation at a time.** Both servers take one conversation at once by default.
  Two Pi sessions against one server will wait for each other.

## Errors

| Message | Meaning |
|---|---|
| `no ready llama-server at …` / `no ready radiance at …` | Nothing answered at that address and port. Is the host script running there, and is the model finished loading? |
| `the server at … wants an API key` | The server has a key and you didn't set one, or set the wrong one. |

## Security

- **Without a key, anyone who can reach the port can use the model.** The host scripts
  still start without one, but print a warning.
- **The key is sent as plain HTTP.** That's fine on a home network, not over the
  internet. Don't open these ports to the internet. Use a VPN, or an SSH tunnel:

  ```bash
  ssh -N -L 11434:127.0.0.1:11434 gpu-machine     # leave this running
  LLAMA_API_KEY=<secret> vibe --ip 127.0.0.1      # in another terminal
  ```

- **Servers that `vibe` starts itself listen on 127.0.0.1 only**, so normal local use
  is never reachable from the network.
- To run a host script by hand for this machine only: `HOST=127.0.0.1 ./host-llama.sh`.
- The keys are read from the environment: they never appear on a command line, and
  radiance's is never written to its config file. On the client, `vibe` writes the key
  into Pi's provider config in `~/.cache/local-vibe/` (readable only by you).
