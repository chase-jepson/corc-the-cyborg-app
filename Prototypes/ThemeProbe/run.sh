#!/usr/bin/env bash
# TH4a probe runner (docs/evidence/claude-theme-probe-2026-09-30.md). Starts the REAL claude/codex CLI
# on the default account, sends no prompt (no model spend), and logs every terminal byte.
# Usage: run.sh <scenario> <outdir> <cwd>
#   scenarios: claude-light claude-dark claude-black claude-colorfgbg claude-bogus claude-resume
#              codex-light codex-main
# Then: python3 analyze.py <outdir>
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PROBE_CLAUDE_BIN="$(command -v claude)"
export PROBE_CODEX_BIN="$(command -v codex)"
( cd "$here" && swift build -q )
exec "$here/.build/debug/ThemeProbe" "$@"
