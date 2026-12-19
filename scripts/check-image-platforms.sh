#!/usr/bin/env bash
# Fail if any image in the compose file lacks a linux/arm64 build (the host is Apple silicon).
# Used by CI on every Renovate PR; also runnable locally: scripts/check-image-platforms.sh
set -euo pipefail
cd "$(dirname "$0")/.."
platform="${1:-linux/arm64}"
fail=0
while read -r img; do
  # capture first: `grep -q` closing the pipe early would trip pipefail
  out=$(docker buildx imagetools inspect "$img" 2>/dev/null || true)
  if grep -Eq "Platform:[[:space:]]*$platform(/[a-z0-9]+)?\$" <<<"$out"; then
    echo "ok    $img"
  else
    echo "FAIL  $img has no $platform build" >&2
    fail=1
  fi
done < <(docker compose --profile vpn --profile no-vpn config --images | sort -u)
exit "$fail"
