#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
PREFIX=${PREFIX:-/usr/local}
BIN_DIR=${BIN_DIR:-${PREFIX}/bin}
COMMAND_NAME=${COMMAND_NAME:-lemon}
INSTALL_ROOT=${INSTALL_ROOT:-${PREFIX}/share/${COMMAND_NAME}}
CONFIG_PATH=${CONFIG_PATH:-${INSTALL_ROOT}/lemon.conf}
TARGET_PODMAN_USER=${TARGET_PODMAN_USER:-${SUDO_USER:-${USER:-}}}
TARGET_SHARED_SOCKET_PATH=${TARGET_SHARED_SOCKET_PATH:-}
TARGET_HOME_DIR=${TARGET_HOME_DIR:-}
TARGET_WORKSPACE_DIR=${TARGET_WORKSPACE_DIR:-}
TARGET_STATE_DIR=${TARGET_STATE_DIR:-}

if [[ "${EUID}" -ne 0 ]]; then
  printf 'Run as root, for example:\n  sudo %s\n' "$0" >&2
  exit 1
fi

if [[ -z "${TARGET_SHARED_SOCKET_PATH}" && -n "${TARGET_PODMAN_USER}" ]]; then
  TARGET_SHARED_SOCKET_PATH="/var/tmp/podman-${TARGET_PODMAN_USER}/podman.sock"
fi

if [[ -z "${TARGET_SHARED_SOCKET_PATH}" ]]; then
  printf 'Unable to determine shared Podman socket path.\n' >&2
  printf 'Set TARGET_SHARED_SOCKET_PATH or TARGET_PODMAN_USER when running %s.\n' "$0" >&2
  exit 1
fi

if [[ -z "${TARGET_HOME_DIR}" && -n "${TARGET_PODMAN_USER}" ]]; then
  TARGET_HOME_DIR=$(getent passwd "${TARGET_PODMAN_USER}" | cut -d: -f6 || true)
fi

if [[ -z "${TARGET_HOME_DIR}" ]]; then
  printf 'Unable to determine home directory for Podman owner.\n' >&2
  printf 'Set TARGET_HOME_DIR when running %s.\n' "$0" >&2
  exit 1
fi

if [[ -z "${TARGET_WORKSPACE_DIR}" ]]; then
  TARGET_WORKSPACE_DIR="${TARGET_HOME_DIR}/code"
fi

if [[ -z "${TARGET_STATE_DIR}" ]]; then
  TARGET_STATE_DIR="${TARGET_HOME_DIR}/.local/share/lemon"
fi

install -d -m 755 "${INSTALL_ROOT}" "${BIN_DIR}"
install -m 755 "${SCRIPT_DIR}/claude.sh" "${INSTALL_ROOT}/${COMMAND_NAME}"
install -m 755 "${SCRIPT_DIR}/lemon_sessions.py" "${INSTALL_ROOT}/lemon_sessions.py"
install -m 644 "${SCRIPT_DIR}/lemon.defaults.conf" "${INSTALL_ROOT}/lemon.defaults.conf"
install -m 644 "${SCRIPT_DIR}/Dockerfile" "${INSTALL_ROOT}/Dockerfile"
install -m 644 "${SCRIPT_DIR}/README.md" "${INSTALL_ROOT}/README.md"
install -m 644 "${SCRIPT_DIR}/podman.socket.override.conf" "${INSTALL_ROOT}/podman.socket.override.conf"

cat > "${CONFIG_PATH}" <<EOF
PODMAN_SERVICE_URL=unix://${TARGET_SHARED_SOCKET_PATH}
WORKSPACE_DIR=${TARGET_WORKSPACE_DIR}
STATE_DIR=${TARGET_STATE_DIR}
EOF

ln -sfn "${INSTALL_ROOT}/${COMMAND_NAME}" "${BIN_DIR}/${COMMAND_NAME}"

printf 'Installed:\n'
printf '  %s\n' "${BIN_DIR}/${COMMAND_NAME}"
printf '  %s\n' "${INSTALL_ROOT}"
printf '  %s\n' "${CONFIG_PATH}"
