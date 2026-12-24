#!/usr/bin/env bash

# Regression harness for Scripts/check-debug-hooks.sh, on small fake app bundles (no Xcode build).
# It proves:
#   1. a bundle whose Mach-O files name no hook passes;
#   2. a Mach-O file that names a hook fails, listed by its path in the bundle (a Debug build's
#      code sits in Contents/MacOS/<name>.debug.dylib, not the main executable), also a universal
#      binary, as a Release build makes; the bundle and its executable have spaces in their names, as
#      "Corc the Cyborg.app" does;
#   2c. each of the rehearsal flags' names (RN2) and the Codex test home's flag (CX0) in a Mach-O file fails;
#   3. a hook name in a resource that is not a Mach-O file passes (Help text is not code);
#   4. a bundle with no Mach-O file, a missing bundle and no argument cannot be checked (exit 2);
#   5. a tool that fails (grep missing from PATH) is "could not check" (exit 2), never "found" (1).

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
check="$repo_root/Scripts/check-debug-hooks.sh"

work_dir="$(mktemp -d /private/tmp/test-check-debug-hooks.XXXXXX)"
trap 'rm -rf "$work_dir"' EXIT

failures=0

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  failures=$((failures + 1))
}

# machO <file> <text> [clang flags…]: a small Mach-O executable that holds <text> as a C string.
machO() {
  local file="$1" text="$2"
  shift 2
  printf '#include <stdio.h>\nint main(void) { puts("%s"); return 0; }\n' "$text" >"$work_dir/source.c"
  xcrun clang "$@" "$work_dir/source.c" -o "$file"
}

# A fresh bundle with a clean main executable, named as the app is; prints its path.
fresh_app() {
  local app
  app="$(mktemp -d "$work_dir/app.XXXXXX")/Corc the Cyborg.app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  machO "$app/Contents/MacOS/Corc the Cyborg" "Corc the Cyborg"
  printf '%s\n' "$app"
}

# run_check [args…]: runs the check; sets rc, out and err.
run_check() {
  set +e
  out="$(bash "$check" "$@" 2>"$work_dir/err")"
  rc=$?
  err="$(cat "$work_dir/err")"
  set -e
}

# CASE 1: no hook names passes.
app="$(fresh_app)"
run_check "$app"
[[ "$rc" == 0 ]] && printf 'PASS: a clean bundle passes\n' || fail "clean bundle: expected exit 0, got $rc ($err)"

# CASE 2: a hook name in a debug dylib fails, listed by its path in the bundle.
app="$(fresh_app)"
machO "$app/Contents/MacOS/Corc the Cyborg.debug.dylib" "SignalSimulation"
run_check "$app"
if [[ "$rc" != 1 ]]; then
  fail "hook in a dylib: expected exit 1, got $rc"
elif [[ "$out" != "Contents/MacOS/Corc the Cyborg.debug.dylib: SignalSimulation" ]]; then
  fail "hook in a dylib: unexpected listing: $out"
else
  printf 'PASS: a hook name in a Mach-O file fails\n'
fi

# CASE 2b: a hook name in a universal (arm64 + x86_64) binary, as a Release build makes, fails.
app="$(fresh_app)"
machO "$app/Contents/MacOS/Corc the Cyborg" "RotationThresholdOverride" -arch arm64 -arch x86_64
run_check "$app"
if [[ "$rc" != 1 ]]; then
  fail "hook in a universal binary: expected exit 1, got $rc"
elif [[ "$out" != "Contents/MacOS/Corc the Cyborg: RotationThresholdOverride" ]]; then
  fail "hook in a universal binary: unexpected listing: $out"
else
  printf 'PASS: a hook name in a universal binary fails\n'
fi

# CASE 2c (RN2, CX0): the rehearsal flags and the Codex test home's flag never reach a Release build: each name in the
# main executable fails.
for flag in corc-migration-root corc-defaults-suite corc-codex-home; do
  app="$(fresh_app)"
  machO "$app/Contents/MacOS/Corc the Cyborg" "--$flag"
  run_check "$app"
  if [[ "$rc" != 1 ]] || [[ "$out" != "Contents/MacOS/Corc the Cyborg: $flag" ]]; then
    fail "rehearsal flag $flag: expected exit 1 and the listing, got $rc: $out"
  else
    printf 'PASS: the rehearsal flag %s in a Mach-O file fails\n' "$flag"
  fi
done

# CASE 3: a hook name in a resource passes.
app="$(fresh_app)"
printf 'Launch with --commandos-rotation-percent 5\n' >"$app/Contents/Resources/help.md"
run_check "$app"
[[ "$rc" == 0 ]] && printf 'PASS: a hook name in a resource passes\n' || fail "resource: expected exit 0, got $rc ($out)"

# CASE 4: nothing to check is not a pass.
app="$(mktemp -d "$work_dir/empty.XXXXXX")/Corc the Cyborg.app"
mkdir -p "$app/Contents/Resources"
printf 'SignalSimulation\n' >"$app/Contents/Resources/notes.txt"
run_check "$app"
[[ "$rc" == 2 ]] && printf 'PASS: a bundle with no Mach-O file is not checked\n' || fail "no Mach-O: expected exit 2, got $rc"
run_check "$work_dir/missing.app"
[[ "$rc" == 2 ]] && printf 'PASS: a missing bundle is not checked\n' || fail "missing bundle: expected exit 2, got $rc"
run_check
[[ "$rc" == 2 ]] && printf 'PASS: no argument is not checked\n' || fail "no argument: expected exit 2, got $rc"

# CASE 5: a missing tool is "could not check", not "found".
app="$(fresh_app)"
tools="$(mktemp -d "$work_dir/tools.XXXXXX")"
for tool in dirname mktemp rm sed find file strings sort; do
  ln -s "$(command -v "$tool")" "$tools/$tool"
done
set +e
PATH="$tools" /bin/bash "$check" "$app" >/dev/null 2>"$work_dir/err"
rc=$?
set -e
[[ "$rc" == 2 ]] && printf 'PASS: a missing grep is not a finding\n' || fail "missing grep: expected exit 2, got $rc ($(cat "$work_dir/err"))"

if [[ "$failures" -gt 0 ]]; then
  printf '%s case(s) failed.\n' "$failures" >&2
  exit 1
fi
printf 'All cases passed.\n'
