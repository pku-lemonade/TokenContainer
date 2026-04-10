#!/usr/bin/env bash
# setup-shared-access.sh - Configure shared workspace access for multi-user environments
#
# This script runs as root (via sudo) and:
#   - Creates and manages a shared Unix group for workspace collaboration
#   - Sets filesystem permissions and ACLs on workspace directories
#   - Configures system-level Git safe.directory and sharedRepository settings
#   - Provisions per-user workspace directories
#   - Optionally repairs the full workspace tree (--repair-all)
#
# Standalone: cannot source lib/*.sh (runs as root independently).
set -euo pipefail

OWNER_USER=${OWNER_USER:-${SUDO_USER:-}}
SHARED_GROUP=${SHARED_GROUP:-claude}
HOME_DIR=${HOME_DIR:-}
WORKSPACE_DIR=${WORKSPACE_DIR:-}
REPAIR_EXISTING_TREE=${REPAIR_EXISTING_TREE:-0}
CONFIGURE_SYSTEM_GIT=${CONFIGURE_SYSTEM_GIT:-1}
SYSTEM_GIT_SHARED_REPOSITORY=${SYSTEM_GIT_SHARED_REPOSITORY:-group}
SYSTEM_GIT_SHARED_CONFIG_PATH=${SYSTEM_GIT_SHARED_CONFIG_PATH:-/etc/gitconfig-claude-shared}

_is_truthy() {
  case "${1:-}" in
    1|true|TRUE|yes|YES|on|ON) return 0 ;;
    *) return 1 ;;
  esac
}

usage() {
  local display_owner_user="${OWNER_USER:-<required>}"
  local display_home_dir="${HOME_DIR:-}"
  if [[ -z "${display_home_dir}" ]]; then
    if [[ -n "${OWNER_USER}" ]]; then
      display_home_dir="/home/${OWNER_USER}"
    else
      display_home_dir="<owner-home>"
    fi
  fi
  local display_workspace_dir="${WORKSPACE_DIR:-${display_home_dir}/code}"
  cat <<EOF
Usage:
  sudo ./setup-shared-access.sh [options] [member...]

Options:
  --owner <user>
  --group <group>
  --home <dir>
  --workspace <dir>
  --repair-all
  --no-configure-host-git
  --host-git-config <path>
  --help

Defaults:
  OWNER_USER=${display_owner_user}
  SHARED_GROUP=${SHARED_GROUP}
  HOME_DIR=${display_home_dir}
  WORKSPACE_DIR=${display_workspace_dir}
  REPAIR_EXISTING_TREE=${REPAIR_EXISTING_TREE}
  CONFIGURE_SYSTEM_GIT=${CONFIGURE_SYSTEM_GIT}
  SYSTEM_GIT_SHARED_REPOSITORY=${SYSTEM_GIT_SHARED_REPOSITORY}
  SYSTEM_GIT_SHARED_CONFIG_PATH=${SYSTEM_GIT_SHARED_CONFIG_PATH}

This script:
  - creates the shared group if needed
  - in normal setup mode, adds the owner and any extra members to that group
  - keeps ${display_home_dir} traversable
  - makes ${display_workspace_dir} and its top-level directories group-writable with setgid inheritance
  - normalizes default ACLs so new workspace dirs are not world-writable
  - configures protected host Git defaults for shared repos under ${display_workspace_dir}
  - creates ${display_workspace_dir}/<username> for the relevant shared users
  - optionally repairs the full existing workspace tree when --repair-all is used
  - when --repair-all is used, repairs existing ${SHARED_GROUP} members only
EOF
}

warn_missing_setfacl() {
  printf 'Warning: setfacl not found; new workspace items will follow the current umask.\n' >&2
}

require_option_value() {
  local option="$1"
  local value="${2-}"

  if [[ -z "${value}" ]]; then
    printf 'Option requires a value: %s\n' "${option}" >&2
    exit 1
  fi
}

discover_group_users() {
  getent passwd | awk -F: '
    $3 >= 1000 &&
    $3 != 65534 &&
    $6 ~ "^/home/" &&
    $7 !~ /(nologin|false)$/ {
      print $1
    }
  ' | while IFS= read -r username; do
    if id -nG "${username}" 2>/dev/null | tr ' ' '\n' | grep -Fxq -- "${SHARED_GROUP}"; then
      printf '%s\n' "${username}"
    fi
  done
}

user_in_shared_group() {
  local username="$1"
  id -nG "${username}" 2>/dev/null | tr ' ' '\n' | grep -Fxq -- "${SHARED_GROUP}"
}

apply_dir_defaults() {
  local dir="$1"

  chgrp "${SHARED_GROUP}" "${dir}"
  chmod 2775 "${dir}"

  if ! command -v setfacl >/dev/null 2>&1; then
    warn_missing_setfacl
    return
  fi

  setfacl -m u::rwx,g::rwx,o::r-x,m::rwx "${dir}"
  setfacl -d -m u::rwx,g::rwx,o::r-x,m::rwx "${dir}"
}

ensure_user_workspace_dir() {
  local username="$1"
  local user_dir="${WORKSPACE_DIR}/${username}"

  if [[ -e "${user_dir}" && ! -d "${user_dir}" ]]; then
    printf 'Workspace path exists but is not a directory: %s\n' "${user_dir}" >&2
    exit 1
  fi

  if [[ ! -d "${user_dir}" ]]; then
    install -d -m 2775 -o "${username}" -g "${SHARED_GROUP}" "${user_dir}"
  else
    chown "${username}:${SHARED_GROUP}" "${user_dir}"
  fi

  apply_dir_defaults "${user_dir}"
}

repair_existing_workspace_tree() {
  find "${WORKSPACE_DIR}" -type d -exec chgrp "${SHARED_GROUP}" {} +
  find "${WORKSPACE_DIR}" -type d -exec chmod 2775 {} +
  find "${WORKSPACE_DIR}" -type f -exec chgrp "${SHARED_GROUP}" {} +
  find "${WORKSPACE_DIR}" -type f -exec chmod u+rw,g+rw,o+r,o-w {} +

  if ! command -v setfacl >/dev/null 2>&1; then
    warn_missing_setfacl
    return
  fi

  find "${WORKSPACE_DIR}" -type d -print0 | xargs -0 -r setfacl -m u::rwx,g::rwx,o::r-x,m::rwx
  find "${WORKSPACE_DIR}" -type d -print0 | xargs -0 -r setfacl -d -m u::rwx,g::rwx,o::r-x,m::rwx
}

ensure_system_git_value() {
  local key="$1"
  local value="$2"

  if ! command -v git >/dev/null 2>&1; then
    printf 'Warning: git not found; skipping protected Git config for %s.\n' "${WORKSPACE_DIR}" >&2
    return
  fi

  if git config --system --get-all "${key}" 2>/dev/null | grep -Fqx -- "${value}"; then
    return
  fi

  git config --system --add "${key}" "${value}"
}

configure_system_git_shared_access() {
  _is_truthy "${CONFIGURE_SYSTEM_GIT}" || return 0

  if ! command -v git >/dev/null 2>&1; then
    printf 'Warning: git not found; skipping protected Git config for %s.\n' "${WORKSPACE_DIR}" >&2
    return
  fi

  ensure_system_git_value safe.directory "${WORKSPACE_DIR}"
  ensure_system_git_value safe.directory "${WORKSPACE_DIR}/*"
  git config --file "${SYSTEM_GIT_SHARED_CONFIG_PATH}" --replace-all core.sharedRepository "${SYSTEM_GIT_SHARED_REPOSITORY}"
  git config --system --replace-all "includeIf.gitdir:${WORKSPACE_DIR}/.path" "${SYSTEM_GIT_SHARED_CONFIG_PATH}"
}

members=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --owner)
      require_option_value "$1" "${2-}"
      OWNER_USER="$2"
      shift 2
      ;;
    --group)
      require_option_value "$1" "${2-}"
      SHARED_GROUP="$2"
      shift 2
      ;;
    --home)
      require_option_value "$1" "${2-}"
      HOME_DIR="$2"
      shift 2
      ;;
    --workspace)
      require_option_value "$1" "${2-}"
      WORKSPACE_DIR="$2"
      shift 2
      ;;
    --repair-all)
      REPAIR_EXISTING_TREE=1
      shift
      ;;
    --no-configure-host-git)
      CONFIGURE_SYSTEM_GIT=0
      shift
      ;;
    --host-git-config)
      require_option_value "$1" "${2-}"
      SYSTEM_GIT_SHARED_CONFIG_PATH="$2"
      shift 2
      ;;
    help|--help)
      usage
      exit 0
      ;;
    --)
      shift
      members+=("$@")
      break
      ;;
    -*)
      printf 'Unknown option: %s\n' "$1" >&2
      usage >&2
      exit 1
      ;;
    *)
      members+=("$1")
      shift
      ;;
  esac
done
set -- "${members[@]}"

HOME_DIR=${HOME_DIR:-/home/${OWNER_USER}}
WORKSPACE_DIR=${WORKSPACE_DIR:-${HOME_DIR}/code}

if [[ "${1:-}" == "help" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

if [[ "${EUID}" -ne 0 ]]; then
  printf 'Run as root, for example:\n  sudo %s --repair-all\n' "$0" >&2
  exit 1
fi

if [[ -z "${OWNER_USER}" ]]; then
  printf 'Owner user not set. Re-run with sudo or pass --owner <user>.\n' >&2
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
  if [[ "${REPAIR_EXISTING_TREE}" == "1" ]]; then
    printf 'Shared group not found for repair: %s\n' "${SHARED_GROUP}" >&2
    exit 1
  fi
  groupadd "${SHARED_GROUP}"
fi

workspace_users=()

if [[ "${REPAIR_EXISTING_TREE}" == "1" ]]; then
  if [[ $# -gt 0 ]]; then
    for member in "$@"; do
      if ! id -u "${member}" >/dev/null 2>&1; then
        printf 'Repair user not found: %s\n' "${member}" >&2
        exit 1
      fi
      if ! user_in_shared_group "${member}"; then
        printf 'Repair refused: %s is not in shared group %s\n' "${member}" "${SHARED_GROUP}" >&2
        exit 1
      fi
      workspace_users+=("${member}")
    done
  else
    while IFS= read -r username; do
      [[ -n "${username}" ]] || continue
      workspace_users+=("${username}")
    done < <(discover_group_users)
  fi
else
  workspace_users=("${OWNER_USER}")
  for member in "$@"; do
    if ! id -u "${member}" >/dev/null 2>&1; then
      printf 'Skipping missing user: %s\n' "${member}" >&2
      continue
    fi
    workspace_users+=("${member}")
  done
fi

declare -A seen_workspace_users=()
deduped_workspace_users=()
for username in "${workspace_users[@]}"; do
  [[ -n "${username}" ]] || continue
  if [[ -n "${seen_workspace_users[${username}]:-}" ]]; then
    continue
  fi
  seen_workspace_users["${username}"]=1
  deduped_workspace_users+=("${username}")
done
workspace_users=("${deduped_workspace_users[@]}")

if [[ "${REPAIR_EXISTING_TREE}" != "1" ]]; then
  for username in "${workspace_users[@]}"; do
    usermod -aG "${SHARED_GROUP}" "${username}"
  done
fi

chmod 755 "${HOME_DIR}"

apply_dir_defaults "${WORKSPACE_DIR}"
configure_system_git_shared_access

for username in "${workspace_users[@]}"; do
  ensure_user_workspace_dir "${username}"
done

while IFS= read -r -d '' dir; do
  apply_dir_defaults "${dir}"
done < <(find "${WORKSPACE_DIR}" -mindepth 1 -maxdepth 1 -type d -print0)

if [[ "${REPAIR_EXISTING_TREE}" == "1" ]]; then
  repair_existing_workspace_tree
fi

printf 'Shared group: %s\n' "${SHARED_GROUP}"
printf 'Home permissions: %s -> 755\n' "${HOME_DIR}"
printf 'Workspace permissions refreshed: %s\n' "${WORKSPACE_DIR}"
if [[ "${REPAIR_EXISTING_TREE}" == "1" && $# -eq 0 ]]; then
  printf 'All existing members of %s were included in the repair.\n' "${SHARED_GROUP}"
fi
if _is_truthy "${CONFIGURE_SYSTEM_GIT}"; then
  printf 'Host Git safe.directory ensured for: %s and %s/*\n' "${WORKSPACE_DIR}" "${WORKSPACE_DIR}"
  printf 'Host Git workspace include: %s\n' "${SYSTEM_GIT_SHARED_CONFIG_PATH}"
  printf 'Host Git workspace core.sharedRepository: %s\n' "${SYSTEM_GIT_SHARED_REPOSITORY}"
fi
printf 'Per-user workspace directories ensured under: %s\n' "${WORKSPACE_DIR}"
if [[ "${REPAIR_EXISTING_TREE}" == "1" ]]; then
  printf 'Existing workspace tree was repaired recursively.\n'
else
  printf 'Only %s and its top-level directories were refreshed.\n' "${WORKSPACE_DIR}"
fi
printf 'Users should start a new login session for new group membership to take effect.\n'
printf 'Use umask 0002 in shells that write into %s.\n' "${WORKSPACE_DIR}"
