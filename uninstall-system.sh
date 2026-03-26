#!/usr/bin/env bash
set -euo pipefail

PREFIX=${PREFIX:-/usr/local}
BIN_DIR=${BIN_DIR:-${PREFIX}/bin}
COMMAND_NAME=${COMMAND_NAME:-lemon}
INSTALL_ROOT=${INSTALL_ROOT:-${PREFIX}/share/${COMMAND_NAME}}

if [[ "${EUID}" -ne 0 ]]; then
  printf 'Run as root, for example:\n  sudo %s\n' "$0" >&2
  exit 1
fi

rm -f "${BIN_DIR}/${COMMAND_NAME}"
rm -rf "${INSTALL_ROOT}"

printf 'Removed:\n'
printf '  %s\n' "${BIN_DIR}/${COMMAND_NAME}"
printf '  %s\n' "${INSTALL_ROOT}"
