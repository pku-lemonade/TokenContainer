#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
PREFIX=${PREFIX:-/usr/local}
BIN_DIR=${BIN_DIR:-${PREFIX}/bin}
COMMAND_NAME=${COMMAND_NAME:-lemon}
INSTALL_ROOT=${INSTALL_ROOT:-${PREFIX}/share/${COMMAND_NAME}}

if [[ "${EUID}" -ne 0 ]]; then
  printf 'Run as root, for example:\n  sudo %s\n' "$0" >&2
  exit 1
fi

install -d -m 755 "${INSTALL_ROOT}" "${BIN_DIR}"
install -m 755 "${SCRIPT_DIR}/claude.sh" "${INSTALL_ROOT}/${COMMAND_NAME}"
install -m 755 "${SCRIPT_DIR}/Dockerfile" "${INSTALL_ROOT}/Dockerfile"
install -m 644 "${SCRIPT_DIR}/README.md" "${INSTALL_ROOT}/README.md"
install -m 644 "${SCRIPT_DIR}/podman.socket.override.conf" "${INSTALL_ROOT}/podman.socket.override.conf"
ln -sfn "${INSTALL_ROOT}/${COMMAND_NAME}" "${BIN_DIR}/${COMMAND_NAME}"

printf 'Installed:\n'
printf '  %s\n' "${BIN_DIR}/${COMMAND_NAME}"
printf '  %s\n' "${INSTALL_ROOT}"
