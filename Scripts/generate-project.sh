#!/usr/bin/env bash

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
proof_root="${COMMANDOS_FOUNDATION_PROOF_ROOT:-$repo_root/Prototypes/FoundationProofs}"

if [[ "${1:-}" != '--proofs' || "$#" -ne 1 ]]; then
  printf 'Usage: %s --proofs\n' "$0" >&2
  exit 64
fi

"$repo_root/Scripts/bootstrap.sh" --check

if [[ ! -f "$proof_root/project.yml" ]]; then
  printf 'ERROR: proof project specification not found.\n' >&2
  exit 66
fi

(
  cd "$proof_root"
  xcodegen generate --spec project.yml
)

if [[ ! -f "$proof_root/FoundationProofs.xcodeproj/project.pbxproj" ]]; then
  printf 'ERROR: XcodeGen exited without creating FoundationProofs.xcodeproj.\n' >&2
  exit 70
fi

printf 'Generated FoundationProofs.xcodeproj with XcodeGen 2.46.0.\n'
