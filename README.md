# Lemon

Lemon runs Claude Code inside a shared Podman container with a mounted workspace.

## User

Install the command once:

```sh
cd ~/code/claude-dev-container
sudo ./install-system.sh
```

Normal use:

```sh
lemon
lemon --help
lemon -r
lemon -c
```

What it does by default:
- Launches Claude inside the running `claude-dev` container.
- Includes Claude Code and Codex CLI in the image.
- Starts in the matching `/workspace/...` subdirectory when your host cwd is under the mounted workspace.
- Runs Claude as container user `node`, with Claude state at `/home/node/.claude`.
- Also bind-mounts `/data/share` at `/data/share` when that host directory exists.
- Passes through normal Claude CLI flags.
- Adds `--dangerously-skip-permissions` to every Claude launch.

Useful commands:

```sh
lemon status
lemon ps
lemon kill <session-id>
lemon shell
lemon logs
lemon stop
```

Session recovery:
- `lemon -r` opens Claude's built-in resume picker for persisted sessions.
- `lemon -c` continues the most recent conversation in the current directory.
- `lemon ps` shows live Claude sessions with exact `sessionId`, last activity, title/prompt, and cwd.
- `lemon kill <session-id>` or `lemon kill <pid>` stops a live Claude process. Add `--force` to send `SIGKILL`.

## Admin / Config

Initial setup on the owner machine:

```sh
cd ~/code/claude-dev-container
./claude.sh up
sudo ./install-system.sh
sudo ./setup-shared-access.sh <shared-user>
SHARED_SOCKET_GROUP=claude ./claude.sh share-setup
sudo loginctl enable-linger "$USER"
```

What that sets up:
- Image and container: `claude-dev`
- Dockerfile target: `full`
- Host workspace: `/home/<owner>/code`
- Host Claude state: `/home/<owner>/.local/share/lemon`
- Shared Podman socket: `/var/tmp/podman/<owner>.sock`
- Shared local group: `claude`
- Shared workspace permissions and Git settings so repos can be used across `claude` users
- The container runs as `node` with preserved host supplementary groups to avoid root-owned workspace drift
- `share-setup` grants the shared group read access to the mounted Claude state under `STATE_DIR`
- The owner's default rootless Podman socket remains available at `%t/podman/podman.sock`, and the shared socket proxies to it

Repair the shared workspace later with one command:

```sh
cd ~/code/claude-dev-container
./claude.sh repair
```

What `repair` does:
- Repairs workspace permissions and ACLs recursively
- Repairs per-user workspace state for existing `claude` members
- Refreshes shared host Git settings for the workspace
- Refreshes container Git access state internally if the container is already running

How shared users access it:
- They do not need `podman system connection add`.
- They do not need their own container.
- They do need to be added to group `claude`.
- After being added to the group, they need a new login session, or `newgrp claude`.

Config files, in load order:
1. [`lemon.defaults.conf`](./lemon.defaults.conf)
2. `/etc/lemon.conf`
3. `lemon.conf` next to the installed script

The intended model is:
- Keep common defaults in [`lemon.defaults.conf`](./lemon.defaults.conf).
- Let the installed `lemon.conf` pin machine-specific values such as `PODMAN_SERVICE_URL`, `WORKSPACE_DIR`, and `STATE_DIR`.
- This private backup repo intentionally tracks [`lemon.conf`](./lemon.conf) with the exact current server values.
- [`install-system.sh`](./install-system.sh) reuses the tracked `lemon.conf` automatically when it exists.
- Avoid per-user environment injection unless you explicitly want it.
- Override the extra shared-data mount with `HOST_DATA_SHARE_DIR` and `CONTAINER_DATA_SHARE_DIR` if you do not want the default `/data/share:/data/share` bind.
- Override `DOCKERFILE_TARGET` if you want a smaller image. Available targets are `base`, `pdf`, `tex-debian`, and `full`.

Docker image composition:
- Package groups live under [`docker/apt`](./docker/apt) so common layers can be reused independently.
- `base` contains Claude, Codex, and core development tools.
- `pdf` adds Poppler, MuPDF, and `pdf2svg`.
- `tex-debian` adds the Debian TeX Live packages used by the current environment.
- `full` adds the general CLI, diagram/font, HDL/debug, and nested container tools.
- There are upstream TeX Live images such as `texlive/texlive`, but this image stays on `node:trixie` so the `node` user, npm, Claude, Codex, and Debian package graph remain predictable. The TeX layer is isolated instead of copying TeX trees across unrelated bases, so it can be rebuilt or swapped later without disturbing the base agent image.

Relevant scripts:
- [`claude.sh`](./claude.sh): main wrapper used both locally and when installed as `lemon`
- [`lib/container-scripts/sessions.py`](./lib/container-scripts/sessions.py): session management for `lemon ps` and `lemon kill` (runs inside the container)
- [`install-system.sh`](./install-system.sh): installs `lemon` into `/usr/local/bin`
- [`restore-this-server.sh`](./restore-this-server.sh): restores the exact current single-server setup from this private backup repo
- [`setup-shared-access.sh`](./setup-shared-access.sh): creates the shared group, fixes `WORKSPACE_DIR` plus top-level workspace directories, normalizes default ACLs, provisions `${WORKSPACE_DIR}/<username>` directories, and supports `--repair-all` for a full recursive repair of existing shared-group members

Notes:
- The current shared model is one container, one Claude state, many local users.
- Repo-local Claude settings are also tracked in [`.claude/settings.json`](./.claude/settings.json).
- Git config injection is off by default. Enable it with `INJECT_HOST_GIT_CONFIG=true` if you want the caller's host `git config --global` to be injected into that session.
- If you are repairing an existing workspace tree with mixed owners or groups, run `./claude.sh repair` or `sudo ./setup-shared-access.sh --repair-all`. Repair only targets existing shared-group members.
- Avoid running Git as `root` in the shared workspace. That creates root-owned repo internals and breaks multi-user commits until permissions are repaired.
- After changing container runtime settings, recreate the container with `./claude.sh run`.
- Socket access is restricted with ACLs on the shared socket path. This is used instead of `SocketGroup=` because the rootless user socket could not chown the socket group on this machine.
- `share-setup` keeps the normal rootless socket at `%t/podman/podman.sock` and exposes the shared socket at `/var/tmp/podman/<owner>.sock` through a separate proxy unit.

Exact restore on this server:

```sh
./restore-this-server.sh
```
