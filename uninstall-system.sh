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

if [[ ! -d "${INSTALL_ROOT}" && ! -L "${BIN_DIR}/${COMMAND_NAME}" ]]; then
  printf 'Nothing to uninstall (no files found at %s).\n' "${INSTALL_ROOT}" >&2
  exit 0
fi

printf 'This will remove:\n'
printf '  %s\n' "${BIN_DIR}/${COMMAND_NAME}"
printf '  %s\n' "${INSTALL_ROOT}"
printf 'Continue? [y/N] '
read -r confirm
if [[ "${confirm}" != [yY] ]]; then
  printf 'Aborted.\n'
  exit 0
fi

rm -f "${BIN_DIR}/${COMMAND_NAME}"
rm -rf "${INSTALL_ROOT}"

printf 'Removed.\n'
