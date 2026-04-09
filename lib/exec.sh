# exec.sh - Container exec orchestration
#
# Provides: resolve_container_workdir, exec_in_container, container_shell, run_claude
# Depends on: common.sh (podman_cmd), terminal.sh (resolve_host_terminfo_dir,
#             select_exec_term, container_supports_term, capture_tty_state,
#             restore_terminal_input_modes, restore_tty_state),
#             git.sh (ensure_container_git_shared_access, append_host_git_config_env),
#             container.sh (require_running_container)
# Globals read: WORKSPACE_DIR, CONTAINER_WORKSPACE_DIR, CONTAINER_NAME,
#               CONTAINER_EXEC_USER, CONTAINER_EXEC_HOME, HOST_COLORTERM,
#               CONTAINER_UMASK

resolve_container_workdir() {
  local workspace_host_dir=""
  if ! workspace_host_dir=$(cd "${WORKSPACE_DIR}" && pwd -P 2>/dev/null); then
    printf '%s\n' "${CONTAINER_WORKSPACE_DIR}"
    return 0
  fi

  local host_cwd=""
  if ! host_cwd=$(cd "$(pwd)" && pwd -P 2>/dev/null); then
    printf '%s\n' "${CONTAINER_WORKSPACE_DIR}"
    return 0
  fi

  if [[ "${host_cwd}" == "${workspace_host_dir}" ]]; then
    printf '%s\n' "${CONTAINER_WORKSPACE_DIR}"
    return 0
  fi

  if [[ "${host_cwd}" == "${workspace_host_dir}/"* ]]; then
    printf '%s%s\n' "${CONTAINER_WORKSPACE_DIR}" "${host_cwd#"${workspace_host_dir}"}"
    return 0
  fi

  printf '%s\n' "${CONTAINER_WORKSPACE_DIR}"
}

exec_in_container() {
  local use_noalt=0
  if [[ "${1:-}" == "--noalt" ]]; then
    use_noalt=1
    shift
  fi

  require_running_container
  ensure_container_git_shared_access

  local host_terminfo_dir=""
  host_terminfo_dir=$(resolve_host_terminfo_dir || true)
  local container_workdir=""
  container_workdir=$(resolve_container_workdir)
  local selected_term=""
  local selected_terminfo_dirs=""
  local -a term_settings=()
  mapfile -t term_settings < <(select_exec_term "${host_terminfo_dir}")
  selected_term="${term_settings[0]}"
  selected_terminfo_dirs="${term_settings[1]:-}"

  if [[ "${use_noalt}" -eq 1 ]]; then
    local noalt_term="${selected_term}-noalt"
    if container_supports_term "${noalt_term}" "${selected_terminfo_dirs}"; then
      selected_term="${noalt_term}"
    elif container_supports_term "xterm-256color-noalt"; then
      selected_term="xterm-256color-noalt"
    fi
  fi

  local -a exec_args=(
    exec
    -it
    --user "${CONTAINER_EXEC_USER}"
    -w "${container_workdir}"
    -e "HOME=${CONTAINER_EXEC_HOME}"
    -e "USER=${CONTAINER_EXEC_USER}"
    -e "TERM=${selected_term}"
  )

  if [[ -n "${HOST_COLORTERM}" ]]; then
    exec_args+=(-e "COLORTERM=${HOST_COLORTERM}")
  fi

  if [[ -n "${selected_terminfo_dirs}" ]]; then
    exec_args+=(-e "TERMINFO_DIRS=${selected_terminfo_dirs}")
  fi

  if [[ -n "${CONTAINER_UMASK:-}" ]]; then
    exec_args+=(-e "LEMON_UMASK=${CONTAINER_UMASK}")
  fi

  append_host_git_config_env exec_args

  if [[ -n "${CONTAINER_UMASK:-}" ]]; then
    exec_args+=(
      "${CONTAINER_NAME}"
      /usr/local/lib/lemon/umask-exec.sh
      "$@"
    )
  else
    exec_args+=("${CONTAINER_NAME}" "$@")
  fi

  local tty_state=""
  tty_state=$(capture_tty_state)
  local cleanup_done=0
  cleanup_exec_terminal() {
    if [[ "${cleanup_done}" -eq 1 ]]; then
      return 0
    fi
    cleanup_done=1
    restore_terminal_input_modes
    restore_tty_state "${tty_state}"
  }
  trap cleanup_exec_terminal RETURN

  local exit_code=0
  set +e
  podman_cmd "${exec_args[@]}"
  exit_code=$?
  set -e

  trap - RETURN
  cleanup_exec_terminal

  return "${exit_code}"
}

container_shell() {
  exec_in_container bash
}

run_claude() {
  exec_in_container claude --dangerously-skip-permissions "$@"
}
