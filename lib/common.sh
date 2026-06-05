# common.sh - Shared utilities for lemon CLI
#
# Provides: require_cmd, is_truthy, podman_cmd, podman_local_cmd,
#           current_podman_target, podman_service_url_owned_by_current_user
# Globals read: PODMAN_SERVICE_URL
#
# Error convention: library functions return non-zero on failure (never exit).
# Only require_* functions may exit — they are intentional abort-on-missing guards.

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    printf 'Required command not found: %s\n' "$1" >&2
    exit 1
  fi
}

is_truthy() {
  case "${1:-}" in
    1|true|TRUE|yes|YES|on|ON) return 0 ;;
    *) return 1 ;;
  esac
}

podman_cmd() {
  require_cmd podman

  local -a podman_args=()
  if [[ -n "${PODMAN_SERVICE_URL:-}" ]]; then
    podman_args+=(--url "${PODMAN_SERVICE_URL}")
  fi

  podman "${podman_args[@]}" "$@"
}

podman_local_cmd() {
  require_cmd podman
  podman "$@"
}

podman_service_url_owned_by_current_user() {
  [[ "${PODMAN_SERVICE_URL:-}" == unix://* ]] || return 1

  local socket_path="${PODMAN_SERVICE_URL#unix://}"
  [[ -e "${socket_path}" ]] || return 1

  local socket_uid=""
  socket_uid=$(stat -c '%u' "${socket_path}" 2>/dev/null || true)
  [[ -n "${socket_uid}" && "${socket_uid}" == "$(id -u)" ]]
}

current_podman_target() {
  if [[ -n "${PODMAN_SERVICE_URL:-}" ]]; then
    printf '%s\n' "${PODMAN_SERVICE_URL}"
    return 0
  fi

  local socket_path=""
  socket_path=$(podman info --format '{{.Host.RemoteSocket.Path}}' 2>/dev/null || true)
  if [[ -n "${socket_path}" ]]; then
    printf 'unix://%s\n' "${socket_path}"
  fi
}
