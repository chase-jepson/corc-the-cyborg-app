#!/usr/bin/env bash
# Fails when a test run played the macOS alert sound.
# usage: check-test-beeps.sh "<start time, YYYY-MM-DD HH:MM:SS local>" [<file of xctest pids, one per line>]
#
# An unhandled key sent through NSApp.sendEvent makes AppKit call NSBeep. The sound plays in the
# developer's headphones. systemsoundserverd logs each play as "Incoming Request", naming the xctest process.
# Fix a beeping test with the QuietWindow helper in the test target (see QuietWindow.swift).
#
# The log is machine-wide. Other sessions may run their own tests at the same time.
# With a pid file, only the xctest processes in that file count (gate.sh samples them).
# Without one, every xctest process counts.
#
# Fail closed: if `log show` itself fails, the check fails. A silent "0" would hide a beep.
set -euo pipefail

start="${1:?usage: check-test-beeps.sh \"YYYY-MM-DD HH:MM:SS\" [pid file]}"
pid_file="${2:-}"

# The unified log flushes a moment after the sound plays.
sleep 2

if ! log_output="$(/usr/bin/log show --start "$start" --style compact \
  --predicate 'process == "systemsoundserverd" AND eventMessage CONTAINS "Incoming Request"' 2>&1)"; then
  echo "FAIL: 'log show' failed, so the beep count is unknown:"
  echo "$log_output"
  exit 1
fi

beep_lines="$(printf '%s\n' "$log_output" | grep 'xctest' || true)"
if [ -n "$pid_file" ]; then
  # Fail closed: a gate always runs xctest, so an empty pid list means the sampler missed them (for
  # example a path spelled in another case) and a beep could not be attributed.
  pids="$( (grep -E '^[0-9]+$' "$pid_file" || true) | sort -u | paste -sd'|' -)"
  if [ -z "$pids" ]; then
    echo "FAIL: no xctest process of this checkout was sampled, so the beep count is unknown."
    exit 1
  fi
  # Keep the lines whose "inClientPID <pid>(xctest)" is one of ours.
  beep_lines="$(printf '%s\n' "$beep_lines" | grep -E "inClientPID ($pids)\\(" || true)"
fi
beeps="$(printf '%s' "$beep_lines" | grep -c . || true)"
if [ "$beeps" -gt 0 ]; then
  echo "FAIL: the test run played the alert sound $beeps time(s) since $start."
  echo "A test sent a key that nothing handled. Make its windows QuietWindow (see QuietWindow.swift in the test target)."
  exit 1
fi
echo "No alert sound since $start."
