#!/usr/bin/env bash

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mutation_dir="$(mktemp -d)"
trap 'rm -rf "$mutation_dir"' EXIT

jq 'del(.properties.result.required[] | select(. == "proofID"))' \
  "$repo_root/Tests/ContractFixtures/FoundationProofManifest.schema.json" \
  > "$mutation_dir/FoundationProofManifest.schema.json"

mkdir "$mutation_dir/fixtures"
cp "$repo_root/Prototypes/FoundationProofs/Shared/TestFixtures/"*.json "$mutation_dir/fixtures/"
jq 'del(.result.proofID)' "$mutation_dir/fixtures/complete.json" > "$mutation_dir/proof-id.json"
mv "$mutation_dir/proof-id.json" "$mutation_dir/fixtures/complete.json"

if ! COMMANDOS_FOUNDATION_SCHEMA="$mutation_dir/FoundationProofManifest.schema.json" \
  COMMANDOS_FOUNDATION_FIXTURE_ROOT="$mutation_dir/fixtures" \
  "$repo_root/Scripts/test-foundations.sh" --schema-contract; then
  printf 'FAIL: proofID mutation did not make its targeted fixture pass.\n' >&2
  exit 1
fi

cp "$repo_root/Prototypes/FoundationProofs/Shared/TestFixtures/complete.json" "$mutation_dir/fixtures/complete.json"
jq 'del(.result.revision)' "$mutation_dir/fixtures/complete.json" > "$mutation_dir/revision.json"
mv "$mutation_dir/revision.json" "$mutation_dir/fixtures/complete.json"

if COMMANDOS_FOUNDATION_SCHEMA="$mutation_dir/FoundationProofManifest.schema.json" \
  COMMANDOS_FOUNDATION_FIXTURE_ROOT="$mutation_dir/fixtures" \
  "$repo_root/Scripts/test-foundations.sh" --schema-contract; then
  printf 'FAIL: unrelated revision required-field guard stopped distinguishing.\n' >&2
  exit 1
fi

printf 'Mutation control passed: removing result.required.proofID makes only its targeted fixture pass; missing revision remains rejected.\n'
