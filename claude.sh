#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

IMAGE_NAME=${IMAGE_NAME:-claude-dev}
CONTAINER_NAME=${CONTAINER_NAME:-claude-dev}
WORKSPACE_DIR=${WORKSPACE_DIR:-${HOME}/code}
DEFAULT_STATE_DIR=${HOME}/.local/share/lemon
STATE_DIR=${STATE_DIR:-${DEFAULT_STATE_DIR}}
SHARED_SOCKET_DIR=${SHARED_SOCKET_DIR:-/var/tmp/podman-${USER}}
SHARED_SOCKET_PATH=${SHARED_SOCKET_PATH:-${SHARED_SOCKET_DIR}/podman.sock}
SYSTEMD_SOCKET_OVERRIDE_DIR=${SYSTEMD_SOCKET_OVERRIDE_DIR:-${HOME}/.config/systemd/user/podman.socket.d}
SYSTEMD_SOCKET_OVERRIDE_PATH=${SYSTEMD_SOCKET_OVERRIDE_PATH:-${SYSTEMD_SOCKET_OVERRIDE_DIR}/override.conf}
TZ_NAME=${TZ_NAME:-America/Los_Angeles}
HOST_TERM=${HOST_TERM:-${TERM:-xterm-256color}}
HOST_COLORTERM=${HOST_COLORTERM:-${COLORTERM:-}}
HOST_TERMINFO_DIR=${HOST_TERMINFO_DIR:-}
CONTAINER_TERMINFO_DIR=${CONTAINER_TERMINFO_DIR:-/root/.terminfo-host}
CONTAINER_EXEC_USER=${CONTAINER_EXEC_USER:-node}
CONTAINER_EXEC_HOME=${CONTAINER_EXEC_HOME:-/home/node}
PROXY_HOST=${PROXY_HOST:-host.containers.internal}
PROXY_PORT=${PROXY_PORT:-50834}
HTTP_PROXY_URL=${HTTP_PROXY_URL:-http://${PROXY_HOST}:${PROXY_PORT}}
ALL_PROXY_URL=${ALL_PROXY_URL:-socks5h://${PROXY_HOST}:${PROXY_PORT}}
NO_PROXY_LIST=${NO_PROXY_LIST:-127.0.0.1,localhost,.local}
CLAUDE_CODE_VERSION=${CLAUDE_CODE_VERSION:-latest}

usage() {
  cat <<EOF
Usage:
  ./claude.sh [claude args...]
  ./claude.sh up
  ./claude.sh build
  ./claude.sh run
  ./claude.sh shell
  ./claude.sh claude [args...]
  ./claude.sh status
  ./claude.sh logs
  ./claude.sh stop
  ./claude.sh share-setup
  ./claude.sh share-info

Defaults:
  IMAGE_NAME=${IMAGE_NAME}
  CONTAINER_NAME=${CONTAINER_NAME}
  WORKSPACE_DIR=${WORKSPACE_DIR}
  STATE_DIR=${STATE_DIR}
  SHARED_SOCKET_PATH=${SHARED_SOCKET_PATH}
  TZ_NAME=${TZ_NAME}
  HOST_TERM=${HOST_TERM}
  HOST_COLORTERM=${HOST_COLORTERM}
  CONTAINER_EXEC_USER=${CONTAINER_EXEC_USER}
  CONTAINER_EXEC_HOME=${CONTAINER_EXEC_HOME}
  PROXY_HOST=${PROXY_HOST}
  PROXY_PORT=${PROXY_PORT}

Optional overrides:
  HOST_TERM=xterm-kitty
  HOST_COLORTERM=truecolor
  HOST_TERMINFO_DIR=$HOME/.terminfo
  CONTAINER_EXEC_USER=node
  CONTAINER_EXEC_HOME=/home/node
  PODMAN_NETWORK=slirp4netns:allow_host_loopback=true
  HTTP_PROXY_URL=http://host.containers.internal:50834
  ALL_PROXY_URL=socks5h://host.containers.internal:50834
EOF
}

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    printf 'Required command not found: %s\n' "$1" >&2
    exit 1
  fi
}

capture_tty_state() {
  stty -g 2>/dev/null || true
}

restore_tty_state() {
  local tty_state="${1:-}"
  [[ -n "${tty_state}" ]] || return 0
  stty "${tty_state}" 2>/dev/null || stty sane 2>/dev/null || true
}

restore_terminal_input_modes() {
  if [[ -t 1 ]]; then
    # Restore kitty keyboard protocol state if the child forgot to pop it.
    printf '\033[<u'
    # Reset xterm modified-key resources to their initial values.
    printf '\033[>m'
  fi
}

build_image() {
  require_cmd podman
  local -a build_args=(
    build
    --http-proxy=false
  )

  if [[ -n "${PODMAN_NETWORK:-}" ]]; then
    build_args+=(--network "${PODMAN_NETWORK}")
  fi

  build_args+=(
    --file "${SCRIPT_DIR}/Dockerfile"
    --build-arg "TZ=${TZ_NAME}"
    --build-arg "CLAUDE_CODE_VERSION=${CLAUDE_CODE_VERSION}"
    --build-arg "HTTP_PROXY=${HTTP_PROXY_URL}"
    --build-arg "HTTPS_PROXY=${HTTP_PROXY_URL}"
    --build-arg "ALL_PROXY=${ALL_PROXY_URL}"
    --build-arg "http_proxy=${HTTP_PROXY_URL}"
    --build-arg "https_proxy=${HTTP_PROXY_URL}"
    --build-arg "all_proxy=${ALL_PROXY_URL}"
    --build-arg "NO_PROXY=${NO_PROXY_LIST}"
    --build-arg "no_proxy=${NO_PROXY_LIST}"
    --tag "${IMAGE_NAME}"
    "${SCRIPT_DIR}"
  )

  podman "${build_args[@]}"
}

resolve_host_terminfo_dir() {
  if [[ -n "${HOST_TERMINFO_DIR}" ]]; then
    [[ -d "${HOST_TERMINFO_DIR}" ]] || return 1
    printf '%s\n' "${HOST_TERMINFO_DIR}"
    return 0
  fi

  if [[ -n "${TERMINFO:-}" && -d "${TERMINFO}" ]]; then
    printf '%s\n' "${TERMINFO}"
    return 0
  fi

  if [[ -d "${HOME}/.terminfo" ]]; then
    printf '%s\n' "${HOME}/.terminfo"
    return 0
  fi

  return 1
}

resolve_container_workdir() {
  local workspace_host_dir=""
  workspace_host_dir=$(cd "${WORKSPACE_DIR}" && pwd -P)

  local host_cwd=""
  host_cwd=$(pwd -P)

  if [[ "${host_cwd}" == "${workspace_host_dir}" ]]; then
    printf '%s\n' "/workspace"
    return 0
  fi

  if [[ "${host_cwd}" == "${workspace_host_dir}/"* ]]; then
    printf '%s%s\n' "/workspace" "${host_cwd#"${workspace_host_dir}"}"
    return 0
  fi

  printf '%s\n' "/workspace"
}

container_supports_term() {
  local term="$1"
  local terminfo_dirs="${2:-}"
  local -a probe_args=(
    exec
    -e "TERM=${term}"
  )

  if [[ -n "${terminfo_dirs}" ]]; then
    probe_args+=(-e "TERMINFO_DIRS=${terminfo_dirs}")
  fi

  probe_args+=(
    "${CONTAINER_NAME}"
    bash
    -lc
    'infocmp "$TERM" >/dev/null 2>&1'
  )

  podman "${probe_args[@]}" >/dev/null 2>&1
}

select_exec_term() {
  local host_terminfo_dir="$1"
  local preferred_term="${HOST_TERM}"
  local custom_terminfo_dirs=""

  if [[ -n "${host_terminfo_dir}" ]]; then
    custom_terminfo_dirs="${CONTAINER_TERMINFO_DIR}:"
    if container_supports_term "${preferred_term}" "${custom_terminfo_dirs}"; then
      printf '%s\n%s\n' "${preferred_term}" "${custom_terminfo_dirs}"
      return 0
    fi
  fi

  if container_supports_term "${preferred_term}"; then
    printf '%s\n\n' "${preferred_term}"
    return 0
  fi

  printf '%s\n\n' "xterm-256color"
}

up_container() {
  build_image
  run_container
}

run_container() {
  require_cmd podman

  if [[ ! -d "${WORKSPACE_DIR}" ]]; then
    printf 'Workspace directory not found: %s\n' "${WORKSPACE_DIR}" >&2
    exit 1
  fi

  mkdir -p "${STATE_DIR}/.claude"
  touch "${STATE_DIR}/.claude.json"

  local host_terminfo_dir=""
  host_terminfo_dir=$(resolve_host_terminfo_dir || true)

  local -a run_args=(
    run
    -d
    --name "${CONTAINER_NAME}"
    --restart unless-stopped
    --userns keep-id
    -e "TZ=${TZ_NAME}"
    -e "HTTP_PROXY=${HTTP_PROXY_URL}"
    -e "HTTPS_PROXY=${HTTP_PROXY_URL}"
    -e "ALL_PROXY=${ALL_PROXY_URL}"
    -e "http_proxy=${HTTP_PROXY_URL}"
    -e "https_proxy=${HTTP_PROXY_URL}"
    -e "all_proxy=${ALL_PROXY_URL}"
    -e "NO_PROXY=${NO_PROXY_LIST}"
    -e "no_proxy=${NO_PROXY_LIST}"
    -e "HOST_TERM=${HOST_TERM}"
    -e "HOST_COLORTERM=${HOST_COLORTERM}"
    -e "CONTAINER_TERMINFO_DIR=${CONTAINER_TERMINFO_DIR}"
    -v "${WORKSPACE_DIR}:/workspace"
    -v "${STATE_DIR}/.claude:${CONTAINER_EXEC_HOME}/.claude"
    -v "${STATE_DIR}/.claude.json:${CONTAINER_EXEC_HOME}/.claude.json"
  )

  if [[ -n "${host_terminfo_dir}" ]]; then
    run_args+=(-v "${host_terminfo_dir}:${CONTAINER_TERMINFO_DIR}:ro")
  fi

  run_args+=(
    "${IMAGE_NAME}"
    sleep infinity
  )

  if [[ -n "${PODMAN_NETWORK:-}" ]]; then
    run_args=(run -d --name "${CONTAINER_NAME}" --restart unless-stopped --network "${PODMAN_NETWORK}" "${run_args[@]:6}")
  fi

  podman rm -f "${CONTAINER_NAME}" >/dev/null 2>&1 || true
  podman "${run_args[@]}"
}

exec_in_container() {
  require_cmd podman

  local host_terminfo_dir=""
  host_terminfo_dir=$(resolve_host_terminfo_dir || true)
  local container_workdir=""
  container_workdir=$(resolve_container_workdir)
  local selected_term=""
  local selected_terminfo_dirs=""
  local -a term_settings=()
  mapfile -t term_settings < <(select_exec_term "${host_terminfo_dir}")
  selected_term="${term_settings[0]}"
  selected_terminfo_dirs="${term_settings[1]:-}"

  local -a exec_args=(
    exec
    -it
    --user "${CONTAINER_EXEC_USER}"
    -w "${container_workdir}"
    -e "HOME=${CONTAINER_EXEC_HOME}"
    -e "USER=${CONTAINER_EXEC_USER}"
    -e "TERM=${selected_term}"
  )

  if [[ -n "${HOST_COLORTERM}" ]]; then
    exec_args+=(-e "COLORTERM=${HOST_COLORTERM}")
  fi

  if [[ -n "${selected_terminfo_dirs}" ]]; then
    exec_args+=(-e "TERMINFO_DIRS=${selected_terminfo_dirs}")
  fi

  exec_args+=("${CONTAINER_NAME}" "$@")

  local tty_state=""
  tty_state=$(capture_tty_state)

  podman "${exec_args[@]}"
  local exit_code=$?

  restore_terminal_input_modes
  restore_tty_state "${tty_state}"

  return "${exit_code}"
}

container_shell() {
  exec_in_container bash
}

run_claude() {
  exec_in_container claude "$@"
}

show_status() {
  require_cmd podman
  podman ps -a --filter "name=^${CONTAINER_NAME}$"
}

show_logs() {
  require_cmd podman
  podman logs "${CONTAINER_NAME}"
}

stop_container() {
  require_cmd podman
  podman stop "${CONTAINER_NAME}"
}

share_setup() {
  require_cmd systemctl

  mkdir -p "${SHARED_SOCKET_DIR}"
  chmod 755 "${SHARED_SOCKET_DIR}"
  mkdir -p "${SYSTEMD_SOCKET_OVERRIDE_DIR}"
  cp "${SCRIPT_DIR}/podman.socket.override.conf" "${SYSTEMD_SOCKET_OVERRIDE_PATH}"

  systemctl --user daemon-reload
  systemctl --user enable --now podman.socket
  systemctl --user restart podman.socket

  printf 'Shared Podman socket enabled at: %s\n' "${SHARED_SOCKET_PATH}"
  printf 'If you want the socket to survive logout, also run:\n'
  printf '  sudo loginctl enable-linger %s\n' "${USER}"
}

share_info() {
  cat <<EOF
Your shared socket:
  ${SHARED_SOCKET_PATH}

Other local users can connect with:
  podman system connection add --default shared-${USER} unix://${SHARED_SOCKET_PATH}
  podman ps
  podman exec -it ${CONTAINER_NAME} bash
EOF
}

case "${1:-}" in
  "")
    run_claude
    ;;
  up)
    up_container
    ;;
  build)
    build_image
    ;;
  run)
    run_container
    ;;
  shell)
    container_shell
    ;;
  claude)
    shift
    run_claude "$@"
    ;;
  status)
    show_status
    ;;
  logs)
    show_logs
    ;;
  stop)
    stop_container
    ;;
  share-setup)
    share_setup
    ;;
  share-info)
    share_info
    ;;
  help|script-help)
    usage
    ;;
  *)
    run_claude "$@"
    ;;
esac
