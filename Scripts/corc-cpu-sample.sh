#!/usr/bin/env bash
# CPU of Corc's avatar page, for the step 6 U1 numbers (plan §4.6 "CPU"; run at Q1, headed, with a Debug app).
# The Debug app logs the WebContent pid at .notice when its page is ready (subsystem dev.commandos.app, category
# corc-panel, "corc webcontent pid=N"; .notice so `log show` keeps it); this script reads the newest such line and
# samples that one process. It never signals a process and never runs pgrep. Wall time is read in milliseconds, so a
# short state (the 6.4 s idle cycle) is measured over its real length.
#
#   corc-cpu-sample.sh <label> <seconds> [pid]
#
# Prints "<label>: X.XX % of one core over S.SSS s (pid N)". Run it once per state of the mapping, with the app in that
# state: at rest (5 min), idle cycle (6.4 s, start it as an idle begins), asleep after 30 s, hidden, occluded,
# minimized without float. Pass the pid to skip the log lookup.
set -euo pipefail

label="${1:?label}"
seconds="${2:?seconds}"
pid="${3:-}"

if [ -z "$pid" ]; then
  pid="$(log show --last 30m --info --style compact \
    --predicate 'subsystem == "dev.commandos.app" AND category == "corc-panel"' 2>/dev/null |
    sed -n 's/.*corc webcontent pid=\([0-9][0-9]*\).*/\1/p' | tail -1)"
fi
[ -n "$pid" ] || { echo "no WebContent pid in the log; start the Debug app first (or pass the pid)" >&2; exit 1; }
ps -p "$pid" -o comm= | grep -q WebContent || { echo "pid $pid is not a WebContent process" >&2; exit 1; }

# cputime is [[dd-]hh:]mm:ss.ss; convert to seconds.
cpu_seconds() {
  ps -p "$pid" -o cputime= | awk '{
    n = split($1, t, /[-:]/); s = 0
    for (i = 1; i <= n; i++) s = s * 60 + t[i]
    if ($1 ~ /-/) { s = t[1] * 86400 + t[2] * 3600 + t[3] * 60 + t[4] }
    printf "%.2f", s }'
}

# Wall clock in milliseconds (`date` has no sub-second format on macOS).
now_ms() { perl -MTime::HiRes=time -e 'printf "%d", time * 1000'; }

start_cpu="$(cpu_seconds)"
start_wall="$(now_ms)"
sleep "$seconds"
end_cpu="$(cpu_seconds)"
end_wall="$(now_ms)"
awk -v a="$start_cpu" -v b="$end_cpu" -v ms="$((end_wall - start_wall))" -v label="$label" -v pid="$pid" \
  'BEGIN { w = ms / 1000; printf "%s: %.2f %% of one core over %.3f s (pid %s)\n", label, (b - a) / w * 100, w, pid }'
