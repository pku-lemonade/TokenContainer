#!/bin/sh
set -eu

if [ "$#" -eq 0 ]; then
  echo "usage: install-apt-packages PACKAGE_FILE..." >&2
  exit 2
fi

packages="$(mktemp)"
trap 'rm -f "$packages"' EXIT

sed 's/[[:space:]]*#.*$//' "$@" \
  | awk 'NF { print $1 }' \
  | sort -u > "$packages"

if [ ! -s "$packages" ]; then
  echo "No packages requested." >&2
  exit 0
fi

apt-get update
xargs apt-get install -y --no-install-recommends < "$packages"
rm -rf /var/lib/apt/lists/*
