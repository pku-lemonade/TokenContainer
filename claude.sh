#!/usr/bin/env bash
set -euo pipefail

SCRIPT_PATH="${BASH_SOURCE[0]}"
while [[ -L "${SCRIPT_PATH}" ]]; do
  SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${SCRIPT_PATH}")" && pwd)
  SCRIPT_PATH=$(readlink "${SCRIPT_PATH}")
  [[ "${SCRIPT_PATH}" != /* ]] && SCRIPT_PATH="${SCRIPT_DIR}/${SCRIPT_PATH}"
done
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${SCRIPT_PATH}")" && pwd)

DEFAULT_CONFIG_PATH="${SCRIPT_DIR}/lemon.defaults.conf"
SYSTEM_CONFIG_PATH=${LEMON_SYSTEM_CONFIG_PATH:-/etc/lemon.conf}
LOCAL_CONFIG_PATH=${LEMON_CONFIG_PATH:-${SCRIPT_DIR}/lemon.conf}

if [[ ! -r "${DEFAULT_CONFIG_PATH}" ]]; then
  printf 'Default config not found: %s\n' "${DEFAULT_CONFIG_PATH}" >&2
  exit 1
fi

 # shellcheck disable=SC1090
source "${DEFAULT_CONFIG_PATH}"

if [[ -r "${SYSTEM_CONFIG_PATH}" ]]; then
  # shellcheck disable=SC1090
  source "${SYSTEM_CONFIG_PATH}"
fi

if [[ -r "${LOCAL_CONFIG_PATH}" ]]; then
  # shellcheck disable=SC1090
  source "${LOCAL_CONFIG_PATH}"
fi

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
  ./claude.sh ps
  ./claude.sh kill <session-id|pid>
  ./claude.sh logs
  ./claude.sh stop
  ./claude.sh repair [setup-shared-access options...] [member...]
  ./claude.sh share-setup
  ./claude.sh share-info

Defaults:
  WORKSPACE_DIR=${WORKSPACE_DIR}
  STATE_DIR=${STATE_DIR}
  SHARED_SOCKET_PATH=${SHARED_SOCKET_PATH}
  SHARED_SOCKET_GROUP=${SHARED_SOCKET_GROUP}
  CONTAINER_UMASK=${CONTAINER_UMASK}
  CONTAINER_GIT_SAFE_DIRECTORY=${CONTAINER_GIT_SAFE_DIRECTORY}
  CONTAINER_GIT_SHARED_REPOSITORY=${CONTAINER_GIT_SHARED_REPOSITORY}
  PODMAN_SERVICE_URL=${PODMAN_SERVICE_URL}

Config files:
  ${DEFAULT_CONFIG_PATH}
  ${SYSTEM_CONFIG_PATH}
  ${LOCAL_CONFIG_PATH}
EOF
}

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    printf 'Required command not found: %s\n' "$1" >&2
    exit 1
  fi
}

podman_cmd() {
  require_cmd podman

  local -a podman_args=()
  if [[ -n "${PODMAN_SERVICE_URL}" ]]; then
    podman_args+=(--url "${PODMAN_SERVICE_URL}")
  fi

  podman "${podman_args[@]}" "$@"
}

current_podman_target() {
  if [[ -n "${PODMAN_SERVICE_URL}" ]]; then
    printf '%s\n' "${PODMAN_SERVICE_URL}"
    return 0
  fi

  local socket_path=""
  socket_path=$(podman info --format '{{.Host.RemoteSocket.Path}}' 2>/dev/null || true)
  if [[ -n "${socket_path}" ]]; then
    printf 'unix://%s\n' "${socket_path}"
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
    # Exit alternate screen buffer if Claude Code failed to send rmcup.
    printf '\033[?1049l'
    # Show cursor in case it was left hidden.
    printf '\033[?25h'
    # Reset all character attributes (colors, bold, etc.).
    printf '\033[0m'
    # Drain the entire kitty keyboard protocol stack in one operation.
    # The numeric parameter pops up to N entries; an empty stack is a no-op.
    printf '\033[<99u'
    # Reset xterm key-format and modified-key resources to their initial
    # values.
    printf '\033[>f'
    printf '\033[>m'
  fi
}

append_host_git_config_env() {
  local -n exec_args_ref=$1

  case "${INJECT_HOST_GIT_CONFIG}" in
    1|true|TRUE|yes|YES|on|ON) ;;
    *) return 0 ;;
  esac

  if ! command -v git >/dev/null 2>&1; then
    return 0
  fi

  exec_args_ref+=(
    -e "GIT_CONFIG_GLOBAL=/dev/null"
    -e "GIT_CONFIG_NOSYSTEM=1"
  )

  local index=0
  local entry=""
  while IFS= read -r -d '' entry; do
    local key="${entry%%$'\n'*}"
    local value="${entry#*$'\n'}"

    if [[ "${key}" == "${value}" ]]; then
      continue
    fi

    exec_args_ref+=(
      -e "GIT_CONFIG_KEY_${index}=${key}"
      -e "GIT_CONFIG_VALUE_${index}=${value}"
    )
    index=$((index + 1))
  done < <(git config --global --null --list 2>/dev/null || true)

  exec_args_ref+=(-e "GIT_CONFIG_COUNT=${index}")
}

build_image() {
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
    --tag "${IMAGE_NAME}"
    "${SCRIPT_DIR}"
  )

  podman_cmd "${build_args[@]}"
}

prepare_runtime_terminfo_dir() {
  if ! command -v infocmp >/dev/null 2>&1 || ! command -v tic >/dev/null 2>&1; then
    return 1
  fi

  local term="${HOST_TERM:-${TERM:-}}"
  [[ -n "${term}" ]] || return 1

  local override_parent="${STATE_DIR}"
  local override_dir="${STATE_DIR}/terminfo-host"
  mkdir -p "${override_parent}"

  local tmp_dir=""
  tmp_dir=$(mktemp -d "${override_parent}/terminfo-host.tmp.XXXXXX")

  local compiled_any=0
  local compile_term=""
  for compile_term in "${term}" "xterm-256color"; do
    if ! infocmp "${compile_term}" >/dev/null 2>&1; then
      continue
    fi

    if infocmp "${compile_term}" 2>/dev/null | tic -x -o "${tmp_dir}" /dev/stdin >/dev/null 2>&1; then
      compiled_any=1
    fi
  done

  if [[ "${compiled_any}" -eq 0 ]]; then
    rm -rf "${tmp_dir}"
    return 1
  fi

  rm -rf "${override_dir}"
  mv "${tmp_dir}" "${override_dir}"
  printf '%s\n' "${override_dir}"
}

resolve_host_terminfo_dir() {
  if [[ -n "${HOST_TERMINFO_DIR}" ]]; then
    [[ -d "${HOST_TERMINFO_DIR}" ]] || return 1
    printf '%s\n' "${HOST_TERMINFO_DIR}"
    return 0
  fi

  local runtime_terminfo_dir=""
  runtime_terminfo_dir=$(prepare_runtime_terminfo_dir || true)
  if [[ -n "${runtime_terminfo_dir}" ]]; then
    printf '%s\n' "${runtime_terminfo_dir}"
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
  if ! workspace_host_dir=$(cd "${WORKSPACE_DIR}" && pwd -P 2>/dev/null); then
    printf '%s\n' "/workspace"
    return 0
  fi

  local host_cwd=""
  if ! host_cwd=$(cd "$(pwd)" && pwd -P 2>/dev/null); then
    printf '%s\n' "/workspace"
    return 0
  fi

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

  podman_cmd "${probe_args[@]}" >/dev/null 2>&1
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

ensure_container_git_shared_access() {
  local -a safe_directories=("/workspace")
  if [[ -n "${CONTAINER_GIT_SAFE_DIRECTORY:-}" ]]; then
    safe_directories+=("${CONTAINER_GIT_SAFE_DIRECTORY}")
  fi

  local shared_config_path="${CONTAINER_EXEC_HOME}/.gitconfig-lemon-shared"
  local safe_dir=""
  local -a git_setup_args=(
    exec
    --user "${CONTAINER_EXEC_USER}"
    -e "HOME=${CONTAINER_EXEC_HOME}"
    -e "USER=${CONTAINER_EXEC_USER}"
    "${CONTAINER_NAME}"
    sh
    -c
    '
set -eu
shared_config_path=$1
shared_repo=$2
shift 2
mkdir -p "$(dirname "$shared_config_path")"
git config --file "$shared_config_path" --replace-all core.sharedRepository "$shared_repo"
git config --global --replace-all "includeIf.gitdir:/workspace/.path" "$shared_config_path"
git config --global --unset-all safe.directory || true
for safe_dir in "$@"; do
  git config --global --add safe.directory "$safe_dir"
done
'
    sh
    "${shared_config_path}"
    "${CONTAINER_GIT_SHARED_REPOSITORY}"
  )

  for safe_dir in "${safe_directories[@]}"; do
    git_setup_args+=("${safe_dir}")
  done

  podman_cmd "${git_setup_args[@]}" >/dev/null
}

up_container() {
  build_image
  run_container
}

run_container() {
  if [[ ! -d "${WORKSPACE_DIR}" ]]; then
    printf 'Workspace directory not found: %s\n' "${WORKSPACE_DIR}" >&2
    exit 1
  fi

  mkdir -p "${STATE_DIR}/.claude"
  if [[ ! -e "${STATE_DIR}/.claude.json" || ! -s "${STATE_DIR}/.claude.json" ]]; then
    printf '{}\n' > "${STATE_DIR}/.claude.json"
  fi

  local host_terminfo_dir=""
  host_terminfo_dir=$(resolve_host_terminfo_dir || true)

  local -a run_args=(
    run
    -d
    --name "${CONTAINER_NAME}"
    --replace
    --restart unless-stopped
    --http-proxy=false
    --userns keep-id
    --user "${CONTAINER_EXEC_USER}"
    --group-add keep-groups
  )

  if [[ -n "${PODMAN_NETWORK:-}" ]]; then
    run_args+=(--network "${PODMAN_NETWORK}")
  fi

  run_args+=(
    -e "TZ=${TZ_NAME}"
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

  podman_cmd "${run_args[@]}"
  ensure_container_git_shared_access
}

require_running_container() {
  local inspect_output=""
  if ! inspect_output=$(podman_cmd inspect --format '{{.State.Status}}' "${CONTAINER_NAME}" 2>&1); then
    printf '%s\n' "${inspect_output}" >&2
    local podman_target=""
    podman_target=$(current_podman_target || true)
    if [[ -n "${podman_target}" ]]; then
      printf 'Current Podman target: %s\n' "${podman_target}" >&2
    fi
    printf 'Unable to inspect container "%s". Verify lemon is talking to the expected Podman service.\n' "${CONTAINER_NAME}" >&2
    exit 1
  fi

  if [[ "${inspect_output}" != "running" ]]; then
    printf 'Container "%s" is %s. Start it with: %s run\n' "${CONTAINER_NAME}" "${inspect_output}" "${0##*/}" >&2
    exit 1
  fi
}

container_is_running() {
  local inspect_output=""
  inspect_output=$(podman_cmd inspect --format '{{.State.Status}}' "${CONTAINER_NAME}" 2>/dev/null || true)
  [[ "${inspect_output}" == "running" ]]
}

exec_in_container() {
  local use_noalt=0
  if [[ "${1:-}" == "--noalt" ]]; then
    use_noalt=1
    shift
  fi

  require_running_container
  ensure_container_git_shared_access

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

  if [[ "${use_noalt}" -eq 1 ]]; then
    local noalt_term="${selected_term}-noalt"
    if container_supports_term "${noalt_term}" "${selected_terminfo_dirs}"; then
      selected_term="${noalt_term}"
    elif container_supports_term "xterm-256color-noalt"; then
      selected_term="xterm-256color-noalt"
    fi
  fi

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

  if [[ -n "${CONTAINER_UMASK:-}" ]]; then
    exec_args+=(-e "LEMON_UMASK=${CONTAINER_UMASK}")
  fi

  append_host_git_config_env exec_args

  if [[ -n "${CONTAINER_UMASK:-}" ]]; then
    exec_args+=(
      "${CONTAINER_NAME}"
      sh
      -c
      'umask "$LEMON_UMASK"; exec "$@"'
      sh
      "$@"
    )
  else
    exec_args+=("${CONTAINER_NAME}" "$@")
  fi

  local tty_state=""
  tty_state=$(capture_tty_state)
  local cleanup_done=0
  cleanup_exec_terminal() {
    if [[ "${cleanup_done}" -eq 1 ]]; then
      return 0
    fi
    cleanup_done=1
    restore_terminal_input_modes
    restore_tty_state "${tty_state}"
  }
  trap cleanup_exec_terminal RETURN

  local exit_code=0
  set +e
  podman_cmd "${exec_args[@]}"
  exit_code=$?
  set -e

  trap - RETURN
  cleanup_exec_terminal

  return "${exit_code}"
}

container_shell() {
  exec_in_container bash
}

run_claude() {
  exec_in_container claude --dangerously-skip-permissions "$@"
}

show_repair_help() {
  cat <<EOF
Usage:
  ./claude.sh repair [setup-shared-access options...] [member...]

What it does:
  1. runs sudo ./setup-shared-access.sh --repair-all ...
  2. refreshes the running container Git config for user ${CONTAINER_EXEC_USER} internally
  3. does not rebuild or recreate the container image

Notes:
  - repair always implies a full workspace tree repair
  - with no member arguments, repair targets all existing members of the shared group
  - if member arguments are provided, each one must already be in the shared group
  - if the container is not running, only the host repair is applied for now
  - to apply container user/group runtime changes, recreate the container with: ${0##*/} run
EOF
}

run_shared_workspace_repair() {
  if [[ "${1:-}" == "help" || "${1:-}" == "--help" ]]; then
    show_repair_help
    return 0
  fi

  require_cmd sudo
  sudo "${SCRIPT_DIR}/setup-shared-access.sh" --repair-all "$@"

  if container_is_running; then
    ensure_container_git_shared_access
  else
    printf 'Container Git refresh was skipped because "%s" is not running.\n' "${CONTAINER_NAME}" >&2
    printf 'It will be applied automatically the next time the container is started through %s run or %s up.\n' "${0##*/}" "${0##*/}" >&2
  fi
}

show_status() {
  podman_cmd ps -a --filter "name=^${CONTAINER_NAME}$"
}

show_claude_processes() {
  require_running_container
  require_cmd python3
  python3 "${SCRIPT_DIR}/lemon_sessions.py" \
    --container-name "${CONTAINER_NAME}" \
    --container-exec-user "${CONTAINER_EXEC_USER}" \
    --podman-service-url "${PODMAN_SERVICE_URL}" \
    --host-claude-dir "${STATE_DIR}/.claude" \
    ps
}

kill_claude_session() {
  require_running_container
  require_cmd python3
  if [[ $# -lt 1 ]]; then
    printf 'Usage: %s kill <session-id|pid> [--force]\n' "${0##*/}" >&2
    exit 1
  fi
  python3 "${SCRIPT_DIR}/lemon_sessions.py" \
    --container-name "${CONTAINER_NAME}" \
    --container-exec-user "${CONTAINER_EXEC_USER}" \
    --podman-service-url "${PODMAN_SERVICE_URL}" \
    --host-claude-dir "${STATE_DIR}/.claude" \
    kill "$@"
}

show_logs() {
  podman_cmd logs "${CONTAINER_NAME}"
}

stop_container() {
  podman_cmd stop "${CONTAINER_NAME}"
}

apply_shared_state_acls() {
  [[ -n "${SHARED_SOCKET_GROUP}" ]] || return 0

  require_cmd setfacl

  mkdir -p "${STATE_DIR}/.claude"
  if [[ ! -e "${STATE_DIR}/.claude.json" || ! -s "${STATE_DIR}/.claude.json" ]]; then
    printf '{}\n' > "${STATE_DIR}/.claude.json"
  fi

  if [[ "${STATE_DIR}" == "${HOME}"/* ]]; then
    local current="${STATE_DIR}"
    while :; do
      setfacl -m "g:${SHARED_SOCKET_GROUP}:x" "${current}"
      [[ "${current}" == "${HOME}" ]] && break
      current=$(dirname "${current}")
    done
  fi

  setfacl -R -m "g:${SHARED_SOCKET_GROUP}:rX" "${STATE_DIR}"
  while IFS= read -r -d '' dir; do
    setfacl -m "d:g:${SHARED_SOCKET_GROUP}:rX" "${dir}"
  done < <(find "${STATE_DIR}" -type d -print0)
}

share_setup() {
  require_cmd systemctl

  mkdir -p "${SHARED_SOCKET_DIR}"
  chmod 755 "${SHARED_SOCKET_DIR}"
  mkdir -p "${SYSTEMD_SOCKET_OVERRIDE_DIR}"

  {
    printf '[Socket]\n'
    printf 'ListenStream=\n'
    printf 'ListenStream=%s\n' "${SHARED_SOCKET_PATH}"
    if [[ -n "${SHARED_SOCKET_GROUP}" ]]; then
      printf 'SocketMode=0660\n'
    else
      printf 'SocketMode=0666\n'
    fi
  } > "${SYSTEMD_SOCKET_OVERRIDE_PATH}"

  if [[ -n "${SHARED_SOCKET_GROUP}" ]]; then
    require_cmd setfacl
    setfacl -m "g:${SHARED_SOCKET_GROUP}:rx,d:g:${SHARED_SOCKET_GROUP}:rwX" "${SHARED_SOCKET_DIR}"
    apply_shared_state_acls
  fi

  systemctl --user daemon-reload
  systemctl --user enable --now podman.socket
  systemctl --user restart podman.socket

  if [[ -n "${SHARED_SOCKET_GROUP}" && -S "${SHARED_SOCKET_PATH}" ]]; then
    setfacl -m "g:${SHARED_SOCKET_GROUP}:rw" "${SHARED_SOCKET_PATH}"
  fi

  printf 'Shared Podman socket enabled at: %s\n' "${SHARED_SOCKET_PATH}"
  if [[ -n "${SHARED_SOCKET_GROUP}" ]]; then
    printf 'Socket access is restricted via ACL to group: %s\n' "${SHARED_SOCKET_GROUP}"
    printf 'Claude state is group-readable at: %s\n' "${STATE_DIR}"
  fi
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
  podman exec -it ${CONTAINER_NAME} claude

Or lemon can target the socket directly without changing their default Podman connection:
  PODMAN_SERVICE_URL=unix://${SHARED_SOCKET_PATH} lemon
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
  ps)
    show_claude_processes
    ;;
  kill)
    shift
    kill_claude_session "$@"
    ;;
  logs)
    show_logs
    ;;
  stop)
    stop_container
    ;;
  repair)
    shift
    run_shared_workspace_repair "$@"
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
