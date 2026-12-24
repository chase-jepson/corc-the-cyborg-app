#!/usr/bin/env bash

set -euo pipefail

required_xcodegen_version='2.46.0'

usage() {
  printf 'Usage: %s --check\n' "$0" >&2
}

fail_setup() {
  printf 'ERROR: %s\n' "$1" >&2
  printf 'No tools were installed or modified. Install the required tool explicitly, then rerun this check.\n' >&2
  exit 69
}

if [[ "${1:-}" != '--check' || "$#" -ne 1 ]]; then
  usage
  exit 64
fi

if ! command -v xcodegen >/dev/null 2>&1; then
  fail_setup "XcodeGen $required_xcodegen_version is required. Install that exact upstream release (for Homebrew: brew install xcodegen)."
fi

xcodegen_output="$(xcodegen --version 2>&1)"
xcodegen_version="$(printf '%s\n' "$xcodegen_output" | grep -E -o '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)"
if [[ "$xcodegen_version" != "$required_xcodegen_version" ]]; then
  fail_setup "XcodeGen version mismatch: found ${xcodegen_version:-unknown}; required $required_xcodegen_version."
fi

for tool in xcodebuild swift jq shasum; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    fail_setup "Required tool is unavailable: $tool."
  fi
done

xcode_output="$(xcodebuild -version 2>&1)"
xcode_version="$(printf '%s\n' "$xcode_output" | grep -E -o 'Xcode[[:space:]]+[0-9]+(\.[0-9]+)*' | head -1 | grep -E -o '[0-9]+(\.[0-9]+)*' || true)"
xcode_major="${xcode_version%%.*}"
if [[ "$xcode_major" != 26 ]]; then
  fail_setup "Xcode 26 is required for this recorded proof; found ${xcode_version:-unknown}."
fi

swift_output="$(swift --version 2>&1)"
swift_version="$(printf '%s\n' "$swift_output" | grep -E -o 'Swift version[[:space:]]+[0-9]+(\.[0-9]+)*' | head -1 | grep -E -o '[0-9]+(\.[0-9]+)*' || true)"
swift_major="${swift_version%%.*}"
if [[ "$swift_major" != 6 ]]; then
  fail_setup "Swift 6 is required for this recorded proof; found ${swift_version:-unknown}."
fi

printf 'Foundation bootstrap check passed.\n'
printf 'XcodeGen %s\n' "$xcodegen_version"
printf '%s\n' "$xcode_output" | head -2
printf '%s\n' "$swift_output" | head -1
