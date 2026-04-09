#!/bin/sh
# git-setup.sh - Configure git shared repository and safe directories inside the container
#
# Usage: git-setup.sh <shared-config-path> <shared-repo-mode> <workspace-dir> [safe-dir...]
set -eu
shared_config_path=$1
shared_repo=$2
workspace_dir=$3
shift 3
mkdir -p "$(dirname "$shared_config_path")"
git config --file "$shared_config_path" --replace-all core.sharedRepository "$shared_repo"
git config --global --replace-all "includeIf.gitdir:${workspace_dir}/.path" "$shared_config_path"
git config --global --unset-all safe.directory || true
for safe_dir in "$@"; do
  git config --global --add safe.directory "$safe_dir"
done
