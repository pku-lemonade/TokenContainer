# share.sh - Shared workspace and socket management
#
# Provides: apply_shared_state_acls, share_setup, share_info,
#           show_repair_help, run_shared_workspace_repair
# Depends on: common.sh (require_cmd), container.sh (container_is_running),
#             git.sh (ensure_container_git_shared_access)
# Globals read: SHARED_SOCKET_GROUP, STATE_DIR, HOME, SHARED_SOCKET_DIR,
#               SYSTEMD_SOCKET_OVERRIDE_DIR, SYSTEMD_SOCKET_OVERRIDE_PATH,
#               SHARED_SOCKET_PATH, CONTAINER_NAME, SCRIPT_DIR, CONTAINER_EXEC_USER

apply_shared_state_acls() {
  [[ -n "${SHARED_SOCKET_GROUP}" ]] || return 0

  require_cmd setfacl

  mkdir -p "${STATE_DIR}/.claude"
  if [[ ! -e "${STATE_DIR}/.claude.json" || ! -s "${STATE_DIR}/.claude.json" ]]; then
    printf '{}\n' > "${STATE_DIR}/.claude.json"
  fi

  if [[ "${STATE_DIR}" == "${HOME}"/* ]]; then
    local current="${STATE_DIR}"
    while :; do
      setfacl -m "g:${SHARED_SOCKET_GROUP}:x" "${current}"
      [[ "${current}" == "${HOME}" ]] && break
      current=$(dirname "${current}")
    done
  fi

  setfacl -R -m "g:${SHARED_SOCKET_GROUP}:rX" "${STATE_DIR}"
  while IFS= read -r -d '' dir; do
    setfacl -m "d:g:${SHARED_SOCKET_GROUP}:rX" "${dir}"
  done < <(find "${STATE_DIR}" -type d -print0)
}

share_setup() {
  require_cmd systemctl

  mkdir -p "${SHARED_SOCKET_DIR}"
  chmod 755 "${SHARED_SOCKET_DIR}"
  mkdir -p "${SYSTEMD_SOCKET_OVERRIDE_DIR}"

  {
    printf '[Socket]\n'
    printf 'ListenStream=\n'
    printf 'ListenStream=%s\n' "${SHARED_SOCKET_PATH}"
    if [[ -n "${SHARED_SOCKET_GROUP}" ]]; then
      printf 'SocketMode=0660\n'
    else
      printf 'SocketMode=0666\n'
    fi
  } > "${SYSTEMD_SOCKET_OVERRIDE_PATH}"

  if [[ -n "${SHARED_SOCKET_GROUP}" ]]; then
    require_cmd setfacl
    setfacl -m "g:${SHARED_SOCKET_GROUP}:rx,d:g:${SHARED_SOCKET_GROUP}:rwX" "${SHARED_SOCKET_DIR}"
    apply_shared_state_acls
  fi

  systemctl --user daemon-reload
  systemctl --user enable --now podman.socket
  systemctl --user restart podman.socket

  if [[ -n "${SHARED_SOCKET_GROUP}" && -S "${SHARED_SOCKET_PATH}" ]]; then
    setfacl -m "g:${SHARED_SOCKET_GROUP}:rw" "${SHARED_SOCKET_PATH}"
  fi

  printf 'Shared Podman socket enabled at: %s\n' "${SHARED_SOCKET_PATH}"
  if [[ -n "${SHARED_SOCKET_GROUP}" ]]; then
    printf 'Socket access is restricted via ACL to group: %s\n' "${SHARED_SOCKET_GROUP}"
    printf 'Claude state is group-readable at: %s\n' "${STATE_DIR}"
  fi
  printf 'If you want the socket to survive logout, also run:\n'
  printf '  sudo loginctl enable-linger %s\n' "${USER}"
}

share_info() {
  cat <<EOF
Your shared socket:
  ${SHARED_SOCKET_PATH}

Other local users can connect with:
  podman system connection add --default shared-${USER} unix://${SHARED_SOCKET_PATH}
  podman ps
  podman exec -it ${CONTAINER_NAME} claude

Or lemon can target the socket directly without changing their default Podman connection:
  PODMAN_SERVICE_URL=unix://${SHARED_SOCKET_PATH} lemon
EOF
}

show_repair_help() {
  cat <<EOF
Usage:
  ./claude.sh repair [setup-shared-access options...] [member...]

What it does:
  1. runs sudo ./setup-shared-access.sh --repair-all ...
  2. refreshes the running container Git config for user ${CONTAINER_EXEC_USER} internally
  3. does not rebuild or recreate the container image

Notes:
  - repair always implies a full workspace tree repair
  - with no member arguments, repair targets all existing members of the shared group
  - if member arguments are provided, each one must already be in the shared group
  - if the container is not running, only the host repair is applied for now
  - to apply container user/group runtime changes, recreate the container with: ${0##*/} run
EOF
}

run_shared_workspace_repair() {
  if [[ "${1:-}" == "help" || "${1:-}" == "--help" ]]; then
    show_repair_help
    return 0
  fi

  require_cmd sudo
  sudo "${SCRIPT_DIR}/setup-shared-access.sh" --repair-all "$@"

  if container_is_running; then
    ensure_container_git_shared_access
  else
    printf 'Container Git refresh was skipped because "%s" is not running.\n' "${CONTAINER_NAME}" >&2
    printf 'It will be applied automatically the next time the container is started through %s run or %s up.\n' "${0##*/}" "${0##*/}" >&2
  fi
}
