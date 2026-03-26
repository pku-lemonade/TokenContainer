#!/usr/bin/env bash
set -euo pipefail

OWNER_USER=${OWNER_USER:-youwei}
SHARED_GROUP=${SHARED_GROUP:-claude}
HOME_DIR=${HOME_DIR:-/home/${OWNER_USER}}
WORKSPACE_DIR=${WORKSPACE_DIR:-${HOME_DIR}/code}

usage() {
  cat <<EOF
Usage:
  sudo OWNER_USER=youwei SHARED_GROUP=claude ./setup-shared-access.sh [member...]

Defaults:
  OWNER_USER=${OWNER_USER}
  SHARED_GROUP=${SHARED_GROUP}
  HOME_DIR=${HOME_DIR}
  WORKSPACE_DIR=${WORKSPACE_DIR}

This script:
  - creates the shared group if needed
  - adds the owner and any extra members to that group
  - keeps ${HOME_DIR} traversable
  - makes ${WORKSPACE_DIR} group-writable with setgid inheritance
EOF
}

if [[ "${1:-}" == "help" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

if [[ "${EUID}" -ne 0 ]]; then
  printf 'Run as root, for example:\n  sudo %s %s\n' "$0" "$*" >&2
  exit 1
fi

if ! id -u "${OWNER_USER}" >/dev/null 2>&1; then
  printf 'Owner user not found: %s\n' "${OWNER_USER}" >&2
  exit 1
fi

if [[ ! -d "${HOME_DIR}" ]]; then
  printf 'Home directory not found: %s\n' "${HOME_DIR}" >&2
  exit 1
fi

if [[ ! -d "${WORKSPACE_DIR}" ]]; then
  printf 'Workspace directory not found: %s\n' "${WORKSPACE_DIR}" >&2
  exit 1
fi

if ! getent group "${SHARED_GROUP}" >/dev/null 2>&1; then
  groupadd "${SHARED_GROUP}"
fi

usermod -aG "${SHARED_GROUP}" "${OWNER_USER}"

for member in "$@"; do
  if ! id -u "${member}" >/dev/null 2>&1; then
    printf 'Skipping missing user: %s\n' "${member}" >&2
    continue
  fi
  usermod -aG "${SHARED_GROUP}" "${member}"
done

chmod 755 "${HOME_DIR}"

chgrp "${SHARED_GROUP}" "${WORKSPACE_DIR}"
chmod 2775 "${WORKSPACE_DIR}"

find "${WORKSPACE_DIR}" -type d -exec chgrp "${SHARED_GROUP}" {} +
find "${WORKSPACE_DIR}" -type d -exec chmod 2775 {} +
find "${WORKSPACE_DIR}" -type f -exec chgrp "${SHARED_GROUP}" {} +
find "${WORKSPACE_DIR}" -type f -exec chmod 664 {} +

printf 'Shared group: %s\n' "${SHARED_GROUP}"
printf 'Home permissions: %s -> 755\n' "${HOME_DIR}"
printf 'Workspace permissions refreshed: %s\n' "${WORKSPACE_DIR}"
printf 'Users should start a new login session for new group membership to take effect.\n'
printf 'Use umask 0002 in shells that write into %s.\n' "${WORKSPACE_DIR}"
