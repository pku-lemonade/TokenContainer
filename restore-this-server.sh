#!/usr/bin/env bash
set -euo pipefail

SCRIPT_PATH="${BASH_SOURCE[0]}"
while [[ -L "${SCRIPT_PATH}" ]]; do
  SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${SCRIPT_PATH}")" && pwd)
  SCRIPT_PATH=$(readlink "${SCRIPT_PATH}")
  [[ "${SCRIPT_PATH}" != /* ]] && SCRIPT_PATH="${SCRIPT_DIR}/${SCRIPT_PATH}"
done
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${SCRIPT_PATH}")" && pwd)

OWNER_USER=youwei
OWNER_HOME=/home/youwei
WORKSPACE_DIR=/home/youwei/code
STATE_DIR=/home/youwei/.local/share/lemon
SHARED_GROUP=claude
SHARED_MEMBERS=(
  feiyang
  yxx
  junchi
  zhaoyibo
  lizhuoran200
  zhuohang
)

if [[ "$(id -un)" != "${OWNER_USER}" ]]; then
  printf 'Run this restore script as %s.\n' "${OWNER_USER}" >&2
  exit 1
fi

sudo env \
  TARGET_PODMAN_USER="${OWNER_USER}" \
  TARGET_HOME_DIR="${OWNER_HOME}" \
  TARGET_WORKSPACE_DIR="${WORKSPACE_DIR}" \
  TARGET_STATE_DIR="${STATE_DIR}" \
  USE_TRACKED_CONFIG=1 \
  "${SCRIPT_DIR}/install-system.sh"

sudo env \
  OWNER_USER="${OWNER_USER}" \
  SHARED_GROUP="${SHARED_GROUP}" \
  HOME_DIR="${OWNER_HOME}" \
  WORKSPACE_DIR="${WORKSPACE_DIR}" \
  "${SCRIPT_DIR}/setup-shared-access.sh" "${SHARED_MEMBERS[@]}"

SHARED_SOCKET_GROUP="${SHARED_GROUP}" "${SCRIPT_DIR}/claude.sh" share-setup

install -d -m 755 \
  "${OWNER_HOME}/.config/systemd/user" \
  "${OWNER_HOME}/.config/systemd/user/podman.socket.d"

install -m 644 \
  "${SCRIPT_DIR}/server-backup/systemd-user/podman.socket.d/override.conf" \
  "${OWNER_HOME}/.config/systemd/user/podman.socket.d/override.conf"
install -m 644 \
  "${SCRIPT_DIR}/server-backup/systemd-user/lemon-podman-proxy.socket" \
  "${OWNER_HOME}/.config/systemd/user/lemon-podman-proxy.socket"
install -m 644 \
  "${SCRIPT_DIR}/server-backup/systemd-user/lemon-podman-proxy.service" \
  "${OWNER_HOME}/.config/systemd/user/lemon-podman-proxy.service"

systemctl --user daemon-reload
systemctl --user enable --now podman.socket lemon-podman-proxy.socket
systemctl --user restart podman.socket lemon-podman-proxy.socket

sudo loginctl enable-linger "${OWNER_USER}"

"${SCRIPT_DIR}/claude.sh" up

printf 'Restored lemon for %s on this server.\n' "${OWNER_USER}"
