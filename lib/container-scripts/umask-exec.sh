#!/bin/sh
# umask-exec.sh - Apply umask then exec the given command
#
# Usage: umask-exec.sh <command> [args...]
# Reads LEMON_UMASK from environment.
set -eu
umask "$LEMON_UMASK"
exec "$@"
