# terminal.sh - Terminal state management and terminfo handling
#
# Provides: capture_tty_state, restore_tty_state, restore_terminal_input_modes,
#           prepare_runtime_terminfo_dir, resolve_host_terminfo_dir,
#           container_supports_term, select_exec_term
# Depends on: common.sh (podman_cmd)
# Globals read: HOST_TERM, TERM, LEMON_RUNTIME_DIR, HOST_TERMINFO_DIR, TERMINFO, HOME,
#               CONTAINER_NAME, CONTAINER_TERMINFO_DIR

capture_tty_state() {
  stty -g 2>/dev/null || true
}

restore_tty_state() {
  local tty_state="${1:-}"
  [[ -n "${tty_state}" ]] || return 0
  stty "${tty_state}" 2>/dev/null || stty sane 2>/dev/null || true
}

restore_terminal_input_modes() {
  if [[ -t 1 ]]; then
    # Exit alternate screen buffer if Claude Code failed to send rmcup.
    printf '\033[?1049l'
    # Show cursor in case it was left hidden.
    printf '\033[?25h'
    # Reset all character attributes (colors, bold, etc.).
    printf '\033[0m'
    # Drain the entire kitty keyboard protocol stack in one operation.
    # The numeric parameter pops up to N entries; an empty stack is a no-op.
    printf '\033[<99u'
    # Reset xterm key-format and modified-key resources to their initial
    # values.
    printf '\033[>f'
    printf '\033[>m'
  fi
}

prepare_runtime_terminfo_dir() {
  if ! command -v infocmp >/dev/null 2>&1 || ! command -v tic >/dev/null 2>&1; then
    return 1
  fi

  local term="${HOST_TERM:-${TERM:-}}"
  [[ -n "${term}" ]] || return 1

  local override_parent="${LEMON_RUNTIME_DIR}"
  local override_dir="${LEMON_RUNTIME_DIR}/terminfo-host"

  if [[ -d "${override_dir}" ]]; then
    printf '%s\n' "${override_dir}"
    return 0
  fi

  mkdir -p "${override_parent}" 2>/dev/null || return 1

  local tmp_dir=""
  tmp_dir=$(mktemp -d "${override_parent}/terminfo-host.tmp.XXXXXX")

  local compiled_any=0
  local compile_term=""
  for compile_term in "${term}" "xterm-256color"; do
    if ! infocmp "${compile_term}" >/dev/null 2>&1; then
      continue
    fi

    if infocmp "${compile_term}" 2>/dev/null | tic -x -o "${tmp_dir}" /dev/stdin >/dev/null 2>&1; then
      compiled_any=1
    fi
  done

  if [[ "${compiled_any}" -eq 0 ]]; then
    rm -rf "${tmp_dir}"
    return 1
  fi

  rm -rf "${override_dir}"
  mv "${tmp_dir}" "${override_dir}"
  printf '%s\n' "${override_dir}"
}

resolve_host_terminfo_dir() {
  if [[ -n "${HOST_TERMINFO_DIR}" ]]; then
    [[ -d "${HOST_TERMINFO_DIR}" ]] || return 1
    printf '%s\n' "${HOST_TERMINFO_DIR}"
    return 0
  fi

  local runtime_terminfo_dir=""
  runtime_terminfo_dir=$(prepare_runtime_terminfo_dir || true)
  if [[ -n "${runtime_terminfo_dir}" ]]; then
    printf '%s\n' "${runtime_terminfo_dir}"
    return 0
  fi

  if [[ -n "${TERMINFO:-}" && -d "${TERMINFO}" ]]; then
    printf '%s\n' "${TERMINFO}"
    return 0
  fi

  if [[ -d "${HOME}/.terminfo" ]]; then
    printf '%s\n' "${HOME}/.terminfo"
    return 0
  fi

  return 1
}

container_supports_term() {
  local term="$1"
  local terminfo_dirs="${2:-}"
  local -a probe_args=(
    exec
    -e "TERM=${term}"
  )

  if [[ -n "${terminfo_dirs}" ]]; then
    probe_args+=(-e "TERMINFO_DIRS=${terminfo_dirs}")
  fi

  probe_args+=(
    "${CONTAINER_NAME}"
    bash
    -lc
    'infocmp "$TERM" >/dev/null 2>&1'
  )

  podman_cmd "${probe_args[@]}" >/dev/null 2>&1
}

select_exec_term() {
  local host_terminfo_dir="$1"
  local preferred_term="${HOST_TERM}"
  local custom_terminfo_dirs=""

  if [[ -n "${host_terminfo_dir}" ]]; then
    custom_terminfo_dirs="${CONTAINER_TERMINFO_DIR}:"
    if container_supports_term "${preferred_term}" "${custom_terminfo_dirs}"; then
      printf '%s\n%s\n' "${preferred_term}" "${custom_terminfo_dirs}"
      return 0
    fi
  fi

  if container_supports_term "${preferred_term}"; then
    printf '%s\n\n' "${preferred_term}"
    return 0
  fi

  printf '%s\n\n' "xterm-256color"
}
