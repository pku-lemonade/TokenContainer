# git.sh - Git configuration for shared repositories
#
# Provides: append_host_git_config_env, ensure_container_git_shared_access
# Depends on: common.sh (is_truthy, podman_cmd)
# Globals read: INJECT_HOST_GIT_CONFIG, CONTAINER_EXEC_HOME, CONTAINER_EXEC_USER,
#               CONTAINER_NAME, CONTAINER_WORKSPACE_DIR, CONTAINER_GIT_SAFE_DIRECTORY,
#               CONTAINER_GIT_SHARED_REPOSITORY

append_host_git_config_env() {
  local -n exec_args_ref=$1

  is_truthy "${INJECT_HOST_GIT_CONFIG}" || return 0

  if ! command -v git >/dev/null 2>&1; then
    printf 'Warning: git not found; INJECT_HOST_GIT_CONFIG had no effect.\n' >&2
    return 0
  fi

  exec_args_ref+=(
    -e "GIT_CONFIG_GLOBAL=/dev/null"
    -e "GIT_CONFIG_NOSYSTEM=1"
  )

  local index=0
  local entry=""
  while IFS= read -r -d '' entry; do
    local key="${entry%%$'\n'*}"
    local value="${entry#*$'\n'}"

    if [[ "${key}" == "${value}" ]]; then
      continue
    fi

    exec_args_ref+=(
      -e "GIT_CONFIG_KEY_${index}=${key}"
      -e "GIT_CONFIG_VALUE_${index}=${value}"
    )
    index=$((index + 1))
  done < <(git config --global --null --list 2>/dev/null || true)

  exec_args_ref+=(-e "GIT_CONFIG_COUNT=${index}")
}

ensure_container_git_shared_access() {
  local -a safe_directories=("${CONTAINER_WORKSPACE_DIR}")
  if [[ -n "${CONTAINER_GIT_SAFE_DIRECTORY:-}" ]]; then
    safe_directories+=("${CONTAINER_GIT_SAFE_DIRECTORY}")
  fi

  local shared_config_path="${CONTAINER_EXEC_HOME}/.gitconfig-lemon-shared"
  local safe_dir=""
  local -a git_setup_args=(
    exec
    --user "${CONTAINER_EXEC_USER}"
    -e "HOME=${CONTAINER_EXEC_HOME}"
    -e "USER=${CONTAINER_EXEC_USER}"
    "${CONTAINER_NAME}"
    /usr/local/lib/lemon/git-setup.sh
    "${shared_config_path}"
    "${CONTAINER_GIT_SHARED_REPOSITORY}"
    "${CONTAINER_WORKSPACE_DIR}"
  )

  for safe_dir in "${safe_directories[@]}"; do
    git_setup_args+=("${safe_dir}")
  done

  podman_cmd "${git_setup_args[@]}" >/dev/null
}
