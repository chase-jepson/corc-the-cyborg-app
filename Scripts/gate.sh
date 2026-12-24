#!/usr/bin/env bash
# Local CI gate. This repository has no CI workflow, so run the checks here before pushing. Also invoked by the .githooks/pre-push hook.
#
# Enable the hook once per clone:  git config core.hooksPath .githooks
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

echo "==> SwiftTerm pin: every package that builds SwiftTerm must build the vendored copy the app ships"
bash Scripts/check-swiftterm-pin.sh

echo "==> Corc pin: the vendored Corc runtime must match its manifest"
bash Scripts/check-corc-pin.sh

gate_start="$(date '+%Y-%m-%d %H:%M:%S')"

prefs_snapshot="$(mktemp)"
xctest_pids="$(mktemp)"
# Sample the pids of this checkout's xctest processes. The system log names a beep by pid, and other
# sessions may run tests on this Mac at the same time. The path match ignores case: macOS paths are
# case-insensitive, and pwd and swift may spell the checkout differently.
( while :; do ps -axww -o pid=,command= | awk -v root="$repo_root/" 'index(tolower($0), tolower(root)) && /xctest/ {print $1}' >> "$xctest_pids"; sleep 0.25; done ) &
sampler_pid=$!
trap 'kill "$sampler_pid" 2>/dev/null || true; rm -f "$prefs_snapshot" "$xctest_pids"' EXIT
bash Scripts/check-test-prefs-leaks.sh snapshot "$prefs_snapshot"

# The script harnesses run after the snapshot, so the leak check below covers them. Each runs on temporary
# folders only (no Xcode build, no network, no sound; three compile small C files, and the first cases of
# test-install.sh and the cases of test-rename-code-folder.sh read the real process list) and, under set -e, a
# failing one fails the gate. None of them writes to this checkout's git (test-install.sh and
# test-rename-code-folder.sh unset GIT_* first, for a hook started from a worktree; test-check-swiftterm-pin.sh only
# lists its tracked files, and runs git init in temporary folders; test-rename-code-folder.sh makes its repos, a
# fake HOME, a fake gh and a fake app under /private/tmp).
# test-codex-test-home-guard.sh makes a fake owner home under /private/tmp; the guard also takes the identity (stat)
# of the real ~/.codex, as on every run, and reads nothing in it.
# test-foundations.sh is left out: it builds.
echo "==> script harnesses: install.sh, check-debug-hooks.sh, codex-test-home-guard.sh, check-test-prefs-leaks.sh, check-swiftterm-pin.sh, check-corc-pin.sh, vendor-corc.sh, rename-code-folder.sh"
bash Scripts/test-install.sh
bash Scripts/test-check-debug-hooks.sh
bash Scripts/test-codex-test-home-guard.sh
bash Scripts/test-check-test-prefs-leaks.sh
bash Scripts/test-check-swiftterm-pin.sh
bash Scripts/test-check-corc-pin.sh
# test-vendor-corc.sh needs node and jq on PATH (it says so in one line when one is missing). Time-bounded: two
# minutes, then it fails (exec form, so a signal exit is not hidden).
perl -e 'alarm 120; exec @ARGV' bash Scripts/test-vendor-corc.sh
# Time-bounded: ten minutes (it runs in about three and a half minutes; some cases send signals to a process group
# of their own).
perl -e 'alarm 600; exec @ARGV' bash Scripts/test-rename-code-folder.sh

echo "==> Selectable Corc answer: native layout, selection and scrolling"
bash Tests/CorcAnswerNative/run.sh

# On a Git version that Corc was not checked with, a setting that the tests don't know skips a test. Here it fails.
export CORC_STRICT_GIT_SETTINGS=1
shopt -s nullglob
for pkg in Packages/*/; do
  if [ -f "${pkg}Package.swift" ]; then
    echo "==> swift test: ${pkg}"
    ( cd "$pkg" && swift test )
  fi
done

echo "==> Test defaults: no new <Name>Tests.<UUID>.plist or xctest .standard file in ~/Library/Preferences"
bash Scripts/check-test-prefs-leaks.sh compare "$prefs_snapshot"

echo "==> Test run is silent: no alert sound from xctest since the gate started"
bash Scripts/check-test-beeps.sh "$gate_start" "$xctest_pids"

echo "GATE PASS"
