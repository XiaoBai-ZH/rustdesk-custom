#!/usr/bin/env bash

set -euo pipefail

dmg=${1:?DMG path required}
expected=${2:?Expected version required}
mount_dir=$(mktemp -d "${TMPDIR:-/tmp}/rustdesk-dmg.XXXXXXXX")
mounted=false

cleanup() {
  if [[ "$mounted" == true ]]; then
    # Crash reporting can briefly hold the read-only test volume open.
    hdiutil detach "$mount_dir" || hdiutil detach -force "$mount_dir" || return 1
  fi
  rmdir "$mount_dir"
}
trap 'status=$?; cleanup || exit 1; exit "$status"' EXIT

hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mount_dir" "$dmg"
mounted=true
app="$mount_dir/RustDesk.app"
codesign --verify --deep --strict --verbose=2 "$app"
if ! reported=$("$app/Contents/MacOS/RustDesk" --version); then
  echo "RustDesk from the DMG could not run --version" >&2
  exit 1
fi
if [[ "$reported" != "$expected" ]]; then
  printf 'RustDesk version mismatch: expected %s, got %s\n' "$expected" "$reported" >&2
  exit 1
fi
printf 'RustDesk %s DMG launch check passed\n' "$reported"
