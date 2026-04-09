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
  require_cmd python3
  python3 "${SCRIPT_DIR}/lemon_sessions.py" \
    --container-name "${CONTAINER_NAME}" \
    --container-exec-user "${CONTAINER_EXEC_USER}" \
    --container-exec-home "${CONTAINER_EXEC_HOME}" \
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
    --container-exec-home "${CONTAINER_EXEC_HOME}" \
    --podman-service-url "${PODMAN_SERVICE_URL}" \
    --host-claude-dir "${STATE_DIR}/.claude" \
    kill "$@"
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
