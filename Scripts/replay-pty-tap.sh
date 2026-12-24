#!/bin/bash
# replay-pty-tap.sh <tap file> [look record n]
# Replays a Debug PTY tap (written by a Debug build launched with --commandos-debug-pty-tap, under
# <data folder>/debug/pty-tap/) into a real SwiftTerm view at the pane's size, up to one look of the paste rule
# (default: the last look before the tap's first hold; or the look whose record "n" is given), and prints the
# box rows, each box cell's character and SGR attributes, the pasted line and the first differing cell.
# It runs SwiftTermContract's PtyTapReplayTests/testReplayTheNamedTap: a heavy command (one swift test).
# A raw tap holds message text: keep it in the data folder; never commit one.
set -euo pipefail
usage() { echo "usage: replay-pty-tap.sh <tap file> [look record n]" >&2; exit 2; }
[ $# -ge 1 ] && [ $# -le 2 ] || usage
[ -f "$1" ] || { echo "no tap at $1" >&2; exit 2; }
if [ $# -eq 2 ]; then
  case "$2" in ""|*[!0-9]*) usage ;; esac
  export PTY_TAP_LOOK="$2"
fi
PTY_TAP="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
export PTY_TAP
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
swift test --package-path "$root/Packages/SwiftTermContract" --filter 'PtyTapReplayTests/testReplayTheNamedTap' 2>&1 \
  | sed -n '/^######## PTY tap replay/,/^########$/p'
