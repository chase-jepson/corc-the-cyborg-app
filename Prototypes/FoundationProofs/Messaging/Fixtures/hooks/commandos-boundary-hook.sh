#!/bin/sh
# CommandOS safe-boundary hook — SYNTHETIC TEMPLATE (Foundation Task 5, ruling A1-1).
#
# Seeded into each Claude proof workspace's settings.json for the Stop and SessionStart events. It
# appends ONE state-signal record (event, session id, ISO-8601 timestamp) to a harness-owned drop file
# OUTSIDE the repo, named by $COMMANDOS_HOOK_DROP.
#
# DECISION-NEUTRAL FAIL-OPEN (binding): a hook must NEVER alter session behavior. A non-zero Stop-hook
# exit can block the session from stopping and corrupt every boundary observation. So this script:
#   - exits 0 UNCONDITIONALLY,
#   - writes NOTHING to stdout or stderr (the whole body is redirected to /dev/null, `|| true`),
#   - only appends to the drop file.
# The hook session id is correlation-only; restart-leg resume keys come from the documented resume
# surface, never from this record. This template is committed synthetic and hashed into evidence — no
# real home path or credential ever appears here.
{
  input=$(cat)
  event=$(printf '%s' "$input" | sed -n 's/.*"hook_event_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
  session=$(printf '%s' "$input" | sed -n 's/.*"session_id"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
  timestamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  printf '%s\t%s\t%s\n' "$event" "$session" "$timestamp" >> "${COMMANDOS_HOOK_DROP}"
} >/dev/null 2>&1 || true
exit 0
