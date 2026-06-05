# container.sh - Podman container lifecycle management
#
# Provides: build_image, run_container, up_container, require_running_container,
#           container_is_running, show_status, show_logs, stop_container
# Depends on: common.sh (podman_cmd, podman_local_cmd, current_podman_target,
#                         podman_service_url_owned_by_current_user),
#             terminal.sh (resolve_host_terminfo_dir),
#             git.sh (ensure_container_git_shared_access)
# Globals read: IMAGE_NAME, CONTAINER_NAME, DOCKERFILE_TARGET,
#               CONTAINER_EXEC_USER, CONTAINER_EXEC_HOME,
#               WORKSPACE_DIR, CONTAINER_WORKSPACE_DIR, CLAUDE_STATE_DIR,
#               CODEX_STATE_DIR, HOST_DATA_SHARE_DIR,
#               CONTAINER_DATA_SHARE_DIR, SCRIPT_DIR, TZ_NAME, PODMAN_NETWORK,
#               HOST_TERM, HOST_COLORTERM, CONTAINER_TERMINFO_DIR

build_image() {
  local -a build_args=(
    build
    --http-proxy=false
  )

  if [[ -n "${PODMAN_NETWORK:-}" ]]; then
    build_args+=(--network "${PODMAN_NETWORK}")
  fi

  build_args+=(
    --file "${SCRIPT_DIR}/Dockerfile"
    --build-arg "TZ=${TZ_NAME}"
    --target "${DOCKERFILE_TARGET}"
    --tag "${IMAGE_NAME}"
    "${SCRIPT_DIR}"
  )

  podman_cmd "${build_args[@]}"
}

run_container() {
  if [[ ! -d "${WORKSPACE_DIR}" ]]; then
    printf 'Workspace directory not found: %s\n' "${WORKSPACE_DIR}" >&2
    exit 1
  fi

  if [[ -n "${HOST_DATA_SHARE_DIR:-}" && ! -d "${HOST_DATA_SHARE_DIR}" ]]; then
    printf 'Shared data directory not found: %s\n' "${HOST_DATA_SHARE_DIR}" >&2
    exit 1
  fi

  mkdir -p "${CLAUDE_STATE_DIR}/.claude" "${CODEX_STATE_DIR}"
  if [[ ! -e "${CLAUDE_STATE_DIR}/.claude.json" || ! -s "${CLAUDE_STATE_DIR}/.claude.json" ]]; then
    printf '{}\n' > "${CLAUDE_STATE_DIR}/.claude.json"
  fi

  local host_terminfo_dir=""
  host_terminfo_dir=$(resolve_host_terminfo_dir || true)

  local -a run_args=(
    run
    -d
    --name "${CONTAINER_NAME}"
    --replace
    --restart unless-stopped
    --http-proxy=false
    --userns keep-id
    --user "${CONTAINER_EXEC_USER}"
    --group-add keep-groups
  )

  if [[ -n "${PODMAN_NETWORK:-}" ]]; then
    run_args+=(--network "${PODMAN_NETWORK}")
  fi

  run_args+=(
    -e "TZ=${TZ_NAME}"
    -e "HOST_TERM=${HOST_TERM}"
    -e "HOST_COLORTERM=${HOST_COLORTERM}"
    -e "CONTAINER_TERMINFO_DIR=${CONTAINER_TERMINFO_DIR}"
    -v "${WORKSPACE_DIR}:${CONTAINER_WORKSPACE_DIR}"
    -v "${CLAUDE_STATE_DIR}/.claude:${CONTAINER_EXEC_HOME}/.claude"
    -v "${CLAUDE_STATE_DIR}/.claude.json:${CONTAINER_EXEC_HOME}/.claude.json"
    -v "${CODEX_STATE_DIR}:${CONTAINER_EXEC_HOME}/.codex"
  )

  if [[ -n "${HOST_DATA_SHARE_DIR:-}" ]]; then
    run_args+=(-v "${HOST_DATA_SHARE_DIR}:${CONTAINER_DATA_SHARE_DIR}")
  fi

  if [[ -n "${host_terminfo_dir}" ]]; then
    run_args+=(-v "${host_terminfo_dir}:${CONTAINER_TERMINFO_DIR}:ro")
  fi

  run_args+=(
    "${IMAGE_NAME}"
    sleep infinity
  )

  if podman_service_url_owned_by_current_user; then
    podman_local_cmd "${run_args[@]}"
  else
    podman_cmd "${run_args[@]}"
  fi

  ensure_container_git_shared_access
}

up_container() {
  build_image
  run_container
}

require_running_container() {
  local inspect_output=""
  if ! inspect_output=$(podman_cmd inspect --format '{{.State.Status}}' "${CONTAINER_NAME}" 2>&1); then
    printf '%s\n' "${inspect_output}" >&2
    local podman_target=""
    podman_target=$(current_podman_target || true)
    if [[ -n "${podman_target}" ]]; then
      printf 'Current Podman target: %s\n' "${podman_target}" >&2
    fi
    printf 'Unable to inspect container "%s". Verify lemon is talking to the expected Podman service.\n' "${CONTAINER_NAME}" >&2
    exit 1
  fi

  if [[ "${inspect_output}" != "running" ]]; then
    printf 'Container "%s" is %s. Start it with: %s run\n' "${CONTAINER_NAME}" "${inspect_output}" "${0##*/}" >&2
    exit 1
  fi
}

container_is_running() {
  local inspect_output=""
  inspect_output=$(podman_cmd inspect --format '{{.State.Status}}' "${CONTAINER_NAME}" 2>/dev/null || true)
  [[ "${inspect_output}" == "running" ]]
}

show_status() {
  podman_cmd ps -a --filter "name=^${CONTAINER_NAME}$"
}

show_logs() {
  podman_cmd logs "${CONTAINER_NAME}"
}

stop_container() {
  podman_cmd stop "${CONTAINER_NAME}"
}
