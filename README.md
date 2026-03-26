# Claude Container

This is a small Podman setup for running Claude Code against a mounted workspace.

Defaults:
- Base image: Debian Trixie via `node:22-trixie-slim`
- Time zone: `America/Los_Angeles`
- Default workspace on host: `$HOME/code`
- Claude state on host: `$HOME/.local/share/lemon`
- Workspace in container: `/workspace`
- Proxy target: `host.containers.internal:50834`

Quick start:

```sh
cd ~/code/claude-dev-container
./claude.sh up
./claude.sh
```

System-wide install:

```sh
cd ~/code/claude-dev-container
sudo ./install-system.sh
lemon
```

What `claude.sh` does:
- With no subcommand, it forwards arguments straight to `claude`, so `./claude.sh --help` behaves like `claude --help`.
- When you launch it from somewhere under the mounted host workspace, it enters the matching subdirectory inside `/workspace`.
- `up`: builds the image, then replaces and starts the `claude-dev` container.
- `build`: only builds the image.
- `run`: only replaces and starts the container.
- `shell`: opens a bash shell in the running container while preserving your host terminal color settings.
- `claude`: launches Claude Code in the running container with the same terminal settings.
- `share-setup`: configures your user Podman socket for other local users on Linux with systemd.
- `share-info`: prints the exact `podman system connection add ...` command for other users.

System-wide command:
- `install-system.sh` installs the tool as `lemon` in `/usr/local/bin` and its files in `/usr/local/share/lemon`.
- `uninstall-system.sh` removes that system-wide install.

What `claude.sh` does not do:
- It does not install Podman.
- It does not make your host files globally shared by itself.
- It does not run `sudo loginctl enable-linger "$USER"` for you.
- It does not help on non-systemd hosts for the shared-socket part.

Exact steps:
1. Build and start the container:

```sh
cd ~/code/claude-dev-container
./claude.sh up
```

2. Log in to Claude yourself:

```sh
./claude.sh
```

3. If you want other local users to use the same Podman engine and the same container, set up the shared socket:

```sh
./claude.sh share-setup
sudo loginctl enable-linger "$USER"
./claude.sh share-info
```

4. Give the printed `podman system connection add ...` command to the other users.

5. They connect to your Podman socket and then can use the same running container:

```sh
podman ps
podman exec -it claude-dev bash
```

Notes:
- By default the container mounts `$HOME/code` at `/workspace`.
- To use another repo or a bigger shared tree, override `WORKSPACE_DIR`.
- Claude auth state is persisted under `$HOME/.local/share/lemon`.
- `shell` and `claude` pass through `TERM` and `COLORTERM`. If your terminal uses a custom terminfo directory such as `~/.terminfo`, `claude.sh run` mounts it into the container automatically so TUIs can render the same palette and capabilities.
- If the running container does not support the exact host `TERM`, the wrapper falls back to `xterm-256color` instead of leaving users on a broken custom terminal entry.
- Interactive launches run as the container's `node` user with `HOME=/home/node`, and Claude state is bind-mounted directly into that home so Claude is not running as `root`.
- The container runs with `--userns keep-id` so the `node` user can write the host-mounted workspace and Claude state under rootless Podman.
- The shared access is at the Podman engine level, not a special container feature.
- If all users use your Podman socket, they all see and control the same `claude-dev` container.
- `build` and `up` use the proxy settings from `claude.sh` for the `npm install` step inside the image build.
- If your Clash port is not `50834`, override it:

```sh
PROXY_PORT=7890 ./claude.sh up
```

- If your proxy is HTTP-only, override both URLs:

```sh
HTTP_PROXY_URL=http://host.containers.internal:50834 \
ALL_PROXY_URL=http://host.containers.internal:50834 \
./claude.sh up
```

- On Linux rootless Podman, if the proxy only listens on host loopback, add:

```sh
PODMAN_NETWORK=slirp4netns:allow_host_loopback=true ./claude.sh up
```

This applies to both `podman build` and `podman run`.

- To mount a different project:

```sh
WORKSPACE_DIR=$HOME/code/some-other-repo ./claude.sh up
```

- Even before you make `$HOME/code` directly host-shared, users connecting through your Podman service can still work with the bind-mounted files from inside the container using your permissions.
