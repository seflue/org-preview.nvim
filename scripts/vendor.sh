#!/usr/bin/env bash
# Fetch every file listed in assets/vendor/VERSIONS into assets/vendor.
# See the header of VERSIONS for the line format.
#
# Requires: curl.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR="$ROOT/assets/vendor"
CDN="https://cdn.jsdelivr.net/npm"

while read -r pkg path target _; do
  case "$pkg" in "" | "#"*) continue ;; esac
  target="${target:-$(basename "$path")}"
  [[ "$target" == */ ]] && target="$target$(basename "$path")"
  mkdir -p "$(dirname "$VENDOR/$target")"
  echo "$pkg/$path -> $target"
  # Download next to the target first, so a failed fetch leaves the old file.
  curl -fsSL "$CDN/$pkg/$path" -o "$VENDOR/$target.part"
  mv "$VENDOR/$target.part" "$VENDOR/$target"
done <"$VENDOR/VERSIONS"
