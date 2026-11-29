#!/usr/bin/env bash
# Admits a Swift build seed only within the size limit, and says so when it does not.
set -euo pipefail

target="${1:-.build}"
limit_kib="${2:-6291456}"
if [[ ! "$limit_kib" =~ ^[1-9][0-9]*$ ]]; then
  echo "Invalid Swift cache size limit (KiB): $limit_kib" >&2
  exit 64
fi
size_kib="$(du -sk "$target" | awk '{print $1}')"
echo "Swift build cache ($target): $size_kib KiB (limit $limit_kib KiB)"
if (( 10#$size_kib <= 10#$limit_kib )); then
  echo "save=true" >> "$GITHUB_OUTPUT"
else
  echo "::warning title=Swift cache too large::$target is $size_kib KiB, over the $limit_kib KiB limit, so no seed was saved and later runs restore an older one."
fi
