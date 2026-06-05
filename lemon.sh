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

# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
# shellcheck source=lib/terminal.sh
source "${SCRIPT_DIR}/lib/terminal.sh"
# shellcheck source=lib/git.sh
source "${SCRIPT_DIR}/lib/git.sh"
# shellcheck source=lib/container.sh
source "${SCRIPT_DIR}/lib/container.sh"
# shellcheck source=lib/exec.sh
source "${SCRIPT_DIR}/lib/exec.sh"
# shellcheck source=lib/share.sh
source "${SCRIPT_DIR}/lib/share.sh"

usage() {
  cat <<EOF
Usage:
  ./lemon.sh [claude args...]
  ./lemon.sh up
  ./lemon.sh build
  ./lemon.sh run
  ./lemon.sh shell
  ./lemon.sh claude [args...]
  ./lemon.sh status
  ./lemon.sh ps
  ./lemon.sh kill <session-id|pid>
  ./lemon.sh logs
  ./lemon.sh stop
  ./lemon.sh repair [setup-shared-access options...] [member...]
  ./lemon.sh share-setup
  ./lemon.sh share-info

Defaults:
  WORKSPACE_DIR=${WORKSPACE_DIR}
  LEMON_RUNTIME_DIR=${LEMON_RUNTIME_DIR}
  CLAUDE_STATE_DIR=${CLAUDE_STATE_DIR}
  CODEX_STATE_DIR=${CODEX_STATE_DIR}
  HOST_DATA_SHARE_DIR=${HOST_DATA_SHARE_DIR}
  CONTAINER_DATA_SHARE_DIR=${CONTAINER_DATA_SHARE_DIR}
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

show_claude_processes() {
  require_running_container
  podman_cmd exec \
    --user "${CONTAINER_EXEC_USER}" \
    -e "HOME=${CONTAINER_EXEC_HOME}" \
    "${CONTAINER_NAME}" \
    python3 /usr/local/lib/lemon/sessions.py ps --time-zone "${TZ_NAME}"
}

kill_claude_session() {
  require_running_container
  if [[ $# -lt 1 ]]; then
    printf 'Usage: %s kill <session-id|pid> [--force]\n' "${0##*/}" >&2
    exit 1
  fi
  podman_cmd exec \
    --user "${CONTAINER_EXEC_USER}" \
    -e "HOME=${CONTAINER_EXEC_HOME}" \
    "${CONTAINER_NAME}" \
    python3 /usr/local/lib/lemon/sessions.py kill "$@"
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
