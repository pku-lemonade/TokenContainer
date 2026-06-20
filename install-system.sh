#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
PREFIX=${PREFIX:-/usr/local}
BIN_DIR=${BIN_DIR:-${PREFIX}/bin}
COMMAND_NAME=${COMMAND_NAME:-lemon}
INSTALL_ROOT=${INSTALL_ROOT:-${PREFIX}/share/${COMMAND_NAME}}
CONFIG_PATH=${CONFIG_PATH:-${INSTALL_ROOT}/lemon.conf}
REPO_CONFIG_PATH=${REPO_CONFIG_PATH:-${SCRIPT_DIR}/lemon.conf}
USE_TRACKED_CONFIG=${USE_TRACKED_CONFIG:-false}
INSTALL_LOCAL_CONFIG_OVERRIDES=${INSTALL_LOCAL_CONFIG_OVERRIDES:-auto}
TARGET_PODMAN_USER=${TARGET_PODMAN_USER:-${SUDO_USER:-${USER:-}}}
TARGET_SHARED_SOCKET_PATH=${TARGET_SHARED_SOCKET_PATH:-}
TARGET_HOME_DIR=${TARGET_HOME_DIR:-}
TARGET_WORKSPACE_DIR=${TARGET_WORKSPACE_DIR:-}
TARGET_LEMON_RUNTIME_DIR=${TARGET_LEMON_RUNTIME_DIR:-}
TARGET_CLAUDE_STATE_DIR=${TARGET_CLAUDE_STATE_DIR:-}
TARGET_CODEX_STATE_DIR=${TARGET_CODEX_STATE_DIR:-}

should_use_tracked_config() {
  case "${USE_TRACKED_CONFIG}" in
    1|true|TRUE|yes|YES|on|ON) return 0 ;;
    0|false|FALSE|no|NO|off|OFF) return 1 ;;
    auto)
      [[ -r "${REPO_CONFIG_PATH}" ]]
      return
      ;;
    *)
      printf 'Invalid USE_TRACKED_CONFIG value: %s\n' "${USE_TRACKED_CONFIG}" >&2
      exit 1
      ;;
  esac
}

should_install_local_config_overrides() {
  case "${INSTALL_LOCAL_CONFIG_OVERRIDES}" in
    1|true|TRUE|yes|YES|on|ON) return 0 ;;
    0|false|FALSE|no|NO|off|OFF) return 1 ;;
    auto)
      [[ -r "${REPO_CONFIG_PATH}" ]]
      return
      ;;
    *)
      printf 'Invalid INSTALL_LOCAL_CONFIG_OVERRIDES value: %s\n' "${INSTALL_LOCAL_CONFIG_OVERRIDES}" >&2
      exit 1
      ;;
  esac
}

write_generated_config() {
  cat > "${CONFIG_PATH}" <<EOF
PODMAN_SERVICE_URL=unix://${TARGET_SHARED_SOCKET_PATH}
WORKSPACE_DIR=${TARGET_WORKSPACE_DIR}
LEMON_RUNTIME_DIR=${TARGET_LEMON_RUNTIME_DIR}
CLAUDE_STATE_DIR=${TARGET_CLAUDE_STATE_DIR}
CODEX_STATE_DIR=${TARGET_CODEX_STATE_DIR}
EOF
}

if [[ "${EUID}" -ne 0 ]]; then
  printf 'Run as root, for example:\n  sudo %s\n' "$0" >&2
  exit 1
fi

if [[ -z "${TARGET_SHARED_SOCKET_PATH}" && -n "${TARGET_PODMAN_USER}" ]]; then
  TARGET_SHARED_SOCKET_PATH="/var/tmp/podman/${TARGET_PODMAN_USER}.sock"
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

if [[ -z "${TARGET_LEMON_RUNTIME_DIR}" ]]; then
  TARGET_LEMON_RUNTIME_DIR="${TARGET_HOME_DIR}/.local/share/lemon"
fi

if [[ -z "${TARGET_CLAUDE_STATE_DIR}" ]]; then
  TARGET_CLAUDE_STATE_DIR="${SCRIPT_DIR}/.lemon/.claude"
fi

if [[ -z "${TARGET_CODEX_STATE_DIR}" ]]; then
  TARGET_CODEX_STATE_DIR="${SCRIPT_DIR}/.lemon/.codex"
fi

install -d -m 755 \
  "${INSTALL_ROOT}" \
  "${INSTALL_ROOT}/docker" \
  "${INSTALL_ROOT}/docker/apt" \
  "${INSTALL_ROOT}/lib" \
  "${INSTALL_ROOT}/lib/container-scripts" \
  "${INSTALL_ROOT}/templates" \
  "${BIN_DIR}"
install -m 755 "${SCRIPT_DIR}/lemon.sh" "${INSTALL_ROOT}/${COMMAND_NAME}"
install -m 644 "${SCRIPT_DIR}/lib/common.sh" "${INSTALL_ROOT}/lib/common.sh"
install -m 644 "${SCRIPT_DIR}/lib/terminal.sh" "${INSTALL_ROOT}/lib/terminal.sh"
install -m 644 "${SCRIPT_DIR}/lib/git.sh" "${INSTALL_ROOT}/lib/git.sh"
install -m 644 "${SCRIPT_DIR}/lib/container.sh" "${INSTALL_ROOT}/lib/container.sh"
install -m 644 "${SCRIPT_DIR}/lib/exec.sh" "${INSTALL_ROOT}/lib/exec.sh"
install -m 644 "${SCRIPT_DIR}/lib/share.sh" "${INSTALL_ROOT}/lib/share.sh"
install -m 755 "${SCRIPT_DIR}/lib/container-scripts/git-setup.sh" "${INSTALL_ROOT}/lib/container-scripts/git-setup.sh"
install -m 755 "${SCRIPT_DIR}/lib/container-scripts/umask-exec.sh" "${INSTALL_ROOT}/lib/container-scripts/umask-exec.sh"
install -m 755 "${SCRIPT_DIR}/lib/container-scripts/sessions.py" "${INSTALL_ROOT}/lib/container-scripts/sessions.py"
install -m 755 "${SCRIPT_DIR}/setup-shared-access.sh" "${INSTALL_ROOT}/setup-shared-access.sh"
install -m 755 "${SCRIPT_DIR}/docker/install-apt-packages.sh" "${INSTALL_ROOT}/docker/install-apt-packages.sh"
install -m 644 "${SCRIPT_DIR}"/docker/apt/*.txt "${INSTALL_ROOT}/docker/apt/"
install -m 644 "${SCRIPT_DIR}/lemon.defaults.conf" "${INSTALL_ROOT}/lemon.defaults.conf"
install -m 644 "${SCRIPT_DIR}/lemon.conf.example" "${INSTALL_ROOT}/lemon.conf.example"
install -m 644 "${SCRIPT_DIR}/Dockerfile" "${INSTALL_ROOT}/Dockerfile"
install -m 644 "${SCRIPT_DIR}/README.md" "${INSTALL_ROOT}/README.md"
install -m 644 "${SCRIPT_DIR}/podman.socket.override.conf" "${INSTALL_ROOT}/podman.socket.override.conf"
install -m 644 "${SCRIPT_DIR}/templates/lemon-podman-proxy.socket" "${INSTALL_ROOT}/templates/lemon-podman-proxy.socket"
install -m 644 "${SCRIPT_DIR}/templates/lemon-podman-proxy.service" "${INSTALL_ROOT}/templates/lemon-podman-proxy.service"

if should_use_tracked_config; then
  install -m 644 "${REPO_CONFIG_PATH}" "${CONFIG_PATH}"
else
  write_generated_config
  if should_install_local_config_overrides; then
    {
      printf '\n# Local overrides from %s\n' "${REPO_CONFIG_PATH}"
      cat "${REPO_CONFIG_PATH}"
    } >> "${CONFIG_PATH}"
  fi
fi

ln -sfn "${INSTALL_ROOT}/${COMMAND_NAME}" "${BIN_DIR}/${COMMAND_NAME}"

printf 'Installed:\n'
printf '  %s\n' "${BIN_DIR}/${COMMAND_NAME}"
printf '  %s\n' "${INSTALL_ROOT}"
printf '  %s\n' "${CONFIG_PATH}"
