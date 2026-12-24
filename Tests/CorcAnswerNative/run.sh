#!/bin/sh
# Link the production answer view and avatar host for the offscreen native checks.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swift run --package-path "$here" --scratch-path "$tmp" CorcAnswerNativeChecks
