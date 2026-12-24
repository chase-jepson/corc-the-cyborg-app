#!/usr/bin/env bash

# Regression harness for Scripts/check-test-prefs-leaks.sh.
#
# Runs the check against a temporary HOME, so it never reads or writes the real
# ~/Library/Preferences. It proves:
#   1. no new file passes;
#   2. a new com.apple.dt.xctest.tool.plist fails, and the message says to fix the
#      test, empty the domain with `defaults delete`, wait until `defaults read` shows
#      no keys, and only then delete the file (cfprefsd writes it late and would
#      write a deleted file back) — never to wait for `plutil -p` to print "{}", which
#      it never does;
#   3. a new <Name>Tests.<UUID>.plist fails without that xctest advice;
#   4. an xctest file that was already there before the tests passes.

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
check="$repo_root/Scripts/check-test-prefs-leaks.sh"

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

failures=0

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  failures=$((failures + 1))
}

# A fresh fake HOME with an empty Preferences folder; prints its path.
fresh_home() {
  local home
  home="$(mktemp -d "$work_dir/home.XXXXXX")"
  mkdir -p "$home/Library/Preferences"
  printf '%s\n' "$home"
}

# run_check <home> <mode> <snapshot>: runs the check; sets rc and err.
run_check() {
  set +e
  err="$(HOME="$1" bash "$check" "$2" "$3" 2>&1 >/dev/null)"
  rc=$?
  set -e
}

domain='com.apple.dt.xctest.tool'

# CASE 1: nothing new passes.
home="$(fresh_home)"
run_check "$home" snapshot "$home/snapshot"
run_check "$home" compare "$home/snapshot"
[[ "$rc" == 0 ]] && printf 'PASS: nothing new passes\n' || fail "nothing new: expected exit 0, got $rc"

# CASE 2: a new xctest .standard file fails, with the fix-then-delete-when-empty advice.
home="$(fresh_home)"
run_check "$home" snapshot "$home/snapshot"
touch "$home/Library/Preferences/com.apple.dt.xctest.tool.plist"
run_check "$home" compare "$home/snapshot"
if [[ "$rc" != 1 ]]; then
  fail "new xctest file: expected exit 1, got $rc"
elif [[ "$err" != *"Fix that test first."* || "$err" != *"'defaults delete $domain'"* \
  || "$err" != *"'defaults read $domain' shows no keys"* || "$err" != *"delete ~/Library/Preferences/$domain.plist"* ]]; then
  fail "new xctest file: the message lacks the fix, empty, wait, delete advice:"$'\n'"$err"
elif [[ "$err" == *"prints {}"* ]]; then
  fail "new xctest file: the message waits for plutil to print {}, which it never does"
else
  printf 'PASS: a new xctest file fails with the fix-then-delete advice\n'
fi

# CASE 3: a new <Name>Tests.<UUID> file fails, without the xctest advice.
home="$(fresh_home)"
run_check "$home" snapshot "$home/snapshot"
touch "$home/Library/Preferences/SampleTests.0A1B2C3D-0000-4000-8000-00000000000A.plist"
run_check "$home" compare "$home/snapshot"
if [[ "$rc" != 1 ]]; then
  fail "new suite file: expected exit 1, got $rc"
elif [[ "$err" == *"defaults delete"* ]]; then
  fail "new suite file: the message gives the xctest advice for a file that is not the xctest one"
else
  printf 'PASS: a new suite file fails without the xctest advice\n'
fi

# CASE 4: an xctest file that was there before the tests passes.
home="$(fresh_home)"
touch "$home/Library/Preferences/com.apple.dt.xctest.tool.plist"
run_check "$home" snapshot "$home/snapshot"
run_check "$home" compare "$home/snapshot"
[[ "$rc" == 0 ]] && printf 'PASS: an existing xctest file passes\n' || fail "existing xctest file: expected exit 0, got $rc"

if [[ "$failures" -gt 0 ]]; then
  printf '%s case(s) failed.\n' "$failures" >&2
  exit 1
fi
printf 'All cases passed.\n'
