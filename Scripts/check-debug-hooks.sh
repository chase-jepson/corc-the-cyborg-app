#!/usr/bin/env bash
# Fails when a built app (Corc the Cyborg.app) names a Debug-only test hook: a name from debug-hook-names.txt (the
# list DebugHooksSourceTests checks the sources against) found by `strings` in any Mach-O file of the
# bundle — the app, a Debug build's debug dylib, the embedded helper. Resources are not code and are
# not read. install.sh runs it on the Release build before it installs anything.
#
#   check-debug-hooks.sh <Corc the Cyborg.app>
#
# Exit 0: no hook names. Exit 1: found (each listed as "<file in the bundle>: <name>"). Exit 2: could
# not check (no app, no names, no Mach-O file, or a tool failed).
set -euo pipefail
# Any other step that fails is "could not check" too, never set -e's 1, which reads as "found".
trap 'echo "check-debug-hooks: a step failed at line $LINENO" >&2; exit 2' ERR

names_file="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/debug-hook-names.txt"
app="${1:-}"
if [ $# -ne 1 ] || [ ! -d "$app" ]; then
  echo "usage: $0 <Corc the Cyborg.app>" >&2
  exit 2
fi

work_dir="$(mktemp -d)" || exit 2
trap 'rm -rf "$work_dir"' EXIT

if [ ! -f "$names_file" ]; then
  echo "no $names_file" >&2
  exit 2
fi
# Trimmed, as DebugHooksSourceTests reads them. grep exits 1 when nothing is left: an empty list,
# which is checked next.
{ sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$names_file" | grep -v -e '^#' -e '^$' || [ $? -eq 1 ]; } \
  >"$work_dir/names"
if [ ! -s "$work_dir/names" ]; then
  echo "no hook names in $names_file" >&2
  exit 2
fi

if ! find "$app" -type f -print0 >"$work_dir/files"; then
  echo "could not list $app" >&2
  exit 2
fi
scanned=0
found=0
while IFS= read -r -d '' file; do
  if ! kind="$(file -b "$file")"; then
    echo "file failed on $file" >&2
    exit 2
  fi
  case "$kind" in
    *Mach-O*) ;;
    *) continue ;;
  esac
  scanned=$((scanned + 1))
  if ! strings -a "$file" >"$work_dir/strings"; then
    echo "strings failed on $file" >&2
    exit 2
  fi
  status=0
  grep -F -o -f "$work_dir/names" "$work_dir/strings" >"$work_dir/hits" || status=$?
  case "$status" in
    0)
      found=1
      LC_ALL=C sort -u "$work_dir/hits" | while IFS= read -r name; do printf '%s: %s\n' "${file#"$app"/}" "$name"; done
      ;;
    1) ;;
    *)
      echo "grep failed on $file" >&2
      exit 2
      ;;
  esac
done <"$work_dir/files"

if [ "$scanned" -eq 0 ]; then
  echo "no Mach-O file in $app" >&2
  exit 2
fi
if [ "$found" -eq 1 ]; then
  echo "Debug hook names found in $app" >&2
  exit 1
fi
echo "no Debug hook names in the $scanned Mach-O files of $app"
