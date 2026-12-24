#!/usr/bin/env bash

set -euo pipefail

expected_total=81
expected_skip='RestrictedExecutionProofTests/EnforcementTests/testGatedEvidenceWriterRequiresExplicitOptIn'

validate_result_json() {
  local path="$1"
  local summary
  if ! summary="$(jq -cer \
    --arg expected_skip "$expected_skip" '
      [.. | objects | select(.nodeType == "Test Case")] as $tests
      | {
          total: ($tests | length),
          invalidResults: (
            [$tests[] | select(.result != "Passed" and .result != "Skipped")] | length
          ),
          skips: (
            [$tests[]
              | select(.result == "Skipped")
              | ("RestrictedExecutionProofTests/" + (.nodeIdentifier | sub("\\(\\)$"; "")))]
            | sort
          )
        }
      | select(
          .total == 81
          and .invalidResults == 0
          and .skips == [$expected_skip]
        )
    ' "$path" 2>/dev/null)"; then
    return 1
  fi
  [[ -n "$summary" ]]
}

make_fixture() {
  local path="$1"
  local total="$2"
  local writer_result="$3"
  local extra_skip="$4"
  local failure="$5"
  jq -n \
    --argjson total "$total" \
    --arg writer_result "$writer_result" \
    --argjson extra_skip "$extra_skip" \
    --argjson failure "$failure" '
      {
        testNodes: [{
          nodeType: "Test Plan",
          children: [range(0; $total) | {
            nodeType: "Test Case",
            nodeIdentifier: (
              if . == 0 then
                "EnforcementTests/testGatedEvidenceWriterRequiresExplicitOptIn()"
              else
                "FixtureTests/test\(.)()"
              end
            ),
            result: (
              if . == 0 then $writer_result
              elif . == 1 and $extra_skip then "Skipped"
              elif . == 1 and $failure then "Failed"
              else "Passed"
              end
            )
          }]
        }]
      }
    ' > "$path"
}

run_self_test() {
  local fixture_root
  fixture_root="$(mktemp -d "${TMPDIR%/}/commandos-restricted-gate-self-test.XXXXXX")"
  case "$fixture_root" in
    "${TMPDIR%/}"/commandos-restricted-gate-self-test.*) ;;
    *) printf 'Unsafe self-test root.\n' >&2; return 1 ;;
  esac
  cleanup_self_test() {
    /usr/bin/find "$fixture_root" -depth -delete
  }
  trap cleanup_self_test RETURN

  make_fixture "$fixture_root/exact.json" 81 Skipped false false
  make_fixture "$fixture_root/extra-skip.json" 81 Skipped true false
  make_fixture "$fixture_root/missing-skip.json" 81 Passed false false
  make_fixture "$fixture_root/failure.json" 81 Skipped false true
  make_fixture "$fixture_root/wrong-total.json" 80 Skipped false false
  printf '{malformed' > "$fixture_root/malformed.json"

  local failures=0
  if ! validate_result_json "$fixture_root/exact.json"; then
    printf 'SELF-TEST exact pass was rejected.\n' >&2
    failures=$((failures + 1))
  fi
  local invalid
  for invalid in extra-skip missing-skip failure wrong-total malformed; do
    if validate_result_json "$fixture_root/$invalid.json"; then
      printf 'SELF-TEST invalid fixture accepted: %s\n' "$invalid" >&2
      failures=$((failures + 1))
    fi
  done
  [[ "$failures" -eq 0 ]] || return 1
  printf 'Restricted rejection gate self-test passed: six fixtures.\n'
}

canonical_source_paths() {
  printf '%s\n' \
    'docs/plans/2026-08-23-foundation-task-6-restricted-execution.md' \
    'Prototypes/FoundationProofs/RestrictedExecution/ActionBrokerPrototype/AuthorityToken.swift' \
    'Prototypes/FoundationProofs/RestrictedExecution/ActionBrokerPrototype/ActionBroker.swift' \
    'Prototypes/FoundationProofs/RestrictedExecution/ActionBrokerPrototype/ActionRequest.swift' \
    'Prototypes/FoundationProofs/RestrictedExecution/ActionBrokerPrototype/ProviderPolicyAdapter.swift' \
    'Prototypes/FoundationProofs/RestrictedExecution/EscapeAttemptHarness/main.swift' \
    'Prototypes/FoundationProofs/RestrictedExecution/EscapeFixtures/escape-attempts.json' \
    'Prototypes/FoundationProofs/RestrictedExecution/RestrictedExecutionProofTests/BrokerPolicyTests.swift' \
    'Prototypes/FoundationProofs/RestrictedExecution/RestrictedExecutionProofTests/EnforcementTests.swift' \
    'Prototypes/FoundationProofs/project.yml' \
    'Prototypes/FoundationProofs/FoundationProofs.xcodeproj/project.pbxproj' \
    'Prototypes/FoundationProofs/FoundationProofs.xcodeproj/xcshareddata/xcschemes/RestrictedExecutionProofTests.xcscheme' \
    'Scripts/run-restricted-rejection-gate.sh' \
    'Prototypes/FoundationProofs/Terminal/PTYPrototype/DeterministicByteStream.swift' \
    'Prototypes/FoundationProofs/Terminal/PTYPrototype/PTYSession.swift' \
    'Prototypes/FoundationProofs/Terminal/PTYPrototype/ProcessIdentity.swift' \
    'Prototypes/FoundationProofs/Terminal/PTYPrototype/ProcessTreeController.swift' \
    'Prototypes/FoundationProofs/Terminal/PTYPrototype/ReattachableFrameHost.swift' \
    'Prototypes/FoundationProofs/Terminal/PTYPrototype/TerminalFrame.swift' \
    'Prototypes/FoundationProofs/Shared/FixtureGuard.swift' \
    'Prototypes/FoundationProofs/Shared/ProofCase.swift' \
    'Prototypes/FoundationProofs/Shared/ProofManifest.swift' \
    'Prototypes/FoundationProofs/Shared/RedactedProcessRunner.swift' \
    'Prototypes/FoundationProofs/FoundationProofs.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved'
}

canonical_source_revision() {
  local serialization="$gate_root/source-manifest.bin"
  local artifacts="$gate_root/source-artifacts.tsv"
  : > "$serialization"
  : > "$artifacts"
  canonical_source_paths | LC_ALL=C sort | while IFS= read -r path; do
    local absolute="$script_root/$path"
    local mode
    local length
    local hash
    if [[ -L "$absolute" ]]; then
      mode='120000'
      local target
      target="$(readlink "$absolute")"
      length="$(LC_ALL=C printf '%s' "$target" | wc -c | tr -d ' ')"
      hash="$(LC_ALL=C printf '%s' "$target" | shasum -a 256 | awk '{print $1}')"
    else
      [[ -f "$absolute" ]] || return 1
      if [[ -x "$absolute" ]]; then mode='100755'; else mode='100644'; fi
      length="$(wc -c < "$absolute" | tr -d ' ')"
      hash="$(shasum -a 256 "$absolute" | awk '{print $1}')"
    fi
    local path_length
    path_length="$(LC_ALL=C printf '%s' "$path" | wc -c | tr -d ' ')"
    printf 'path %s\n%s\nmode 6\n%s\nlength %s\nsha256 64\n%s\n' \
      "$path_length" "$path" "$mode" "$length" "$hash" >> "$serialization"
    printf '%s\t%s\t%s\t%s\n' "$path" "$mode" "$length" "$hash" >> "$artifacts"
  done
  printf 'sha256:%s\n' "$(shasum -a 256 "$serialization" | awk '{print $1}')"
}

verify_source_binding() {
  local revision
  revision="$(canonical_source_revision)" || return 1
  [[ "$revision" =~ ^sha256:[0-9a-f]{64}$ ]] || return 1
  local ledger="$script_root/docs/evidence/foundations/restricted-execution/execution-ledger.json"
  local report="$script_root/docs/evidence/foundations/restricted-execution/report.md"
  local retained="$gate_root/retained-source-artifacts.tsv"
  jq -er --arg revision "$revision" '
    (.rows | length) == 20
    and all(.rows[]; .sourceRevision == $revision)
    and (.sourceBinding.codeArtifacts | length) == 24
  ' "$ledger" >/dev/null
  jq -r '.sourceBinding.codeArtifacts | sort_by(.path)[]
    | [.path, .mode, (.length | tostring), .sha256] | @tsv' "$ledger" > "$retained"
  cmp -s "$gate_root/source-artifacts.tsv" "$retained"
  grep -Fqx "Source revision: \`$revision\`" "$report"
}

if [[ "${1:-}" == '--self-test' && "$#" -eq 1 ]]; then
  run_self_test
  exit $?
fi

repeat=1
thread_sanitizer=false
while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --repeat)
      if [[ "$#" -lt 2 || ! "$2" =~ ^[1-9][0-9]*$ ]]; then
        printf 'Usage: %s [--repeat N] [--thread-sanitizer] | --self-test\n' "$0" >&2
        exit 64
      fi
      repeat="$2"
      shift 2
      ;;
    --thread-sanitizer)
      thread_sanitizer=true
      shift
      ;;
    *)
      printf 'Usage: %s [--repeat N] [--thread-sanitizer] | --self-test\n' "$0" >&2
      exit 64
      ;;
  esac
done

script_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
gate_root="$(mktemp -d "${TMPDIR%/}/commandos-restricted-rejection-gate.XXXXXX")"
case "$gate_root" in
  "${TMPDIR%/}"/commandos-restricted-rejection-gate.*) ;;
  *) printf 'Unsafe gate root.\n' >&2; exit 1 ;;
esac
cleanup_gate() {
  /usr/bin/find "$gate_root" -depth -delete
}
trap cleanup_gate EXIT

derived_data="$gate_root/DerivedData"
mkdir "$derived_data"
sanitizer_arguments=(CODE_SIGNING_ALLOWED=NO)
if [[ "$thread_sanitizer" == true ]]; then
  sanitizer_arguments+=(-enableThreadSanitizer YES)
fi

run=1
while [[ "$run" -le "$repeat" ]]; do
  result_bundle="$gate_root/run-$run.xcresult"
  result_json="$gate_root/run-$run.json"
  unset COMMANDOS_WRITE_RESTRICTED_LEDGER
  unset COMMANDOS_RESTRICTED_SOURCE_REVISION
  unset TEST_RUNNER_COMMANDOS_WRITE_RESTRICTED_LEDGER
  unset TEST_RUNNER_COMMANDOS_RESTRICTED_SOURCE_REVISION
  verify_source_binding
  xcodebuild \
    -project "$script_root/Prototypes/FoundationProofs/FoundationProofs.xcodeproj" \
    -scheme RestrictedExecutionProofTests \
    -destination 'platform=macOS' \
    -derivedDataPath "$derived_data" \
    -disableAutomaticPackageResolution \
    -onlyUsePackageVersionsFromResolvedFile \
    -resultBundlePath "$result_bundle" \
    "${sanitizer_arguments[@]}" \
    test
  xcrun xcresulttool get test-results tests \
    --path "$result_bundle" --format json > "$result_json"
  if ! validate_result_json "$result_json"; then
    printf 'Restricted rejection result contract failed on run %s.\n' "$run" >&2
    exit 1
  fi
  printf 'Restricted rejection gate run %s passed: %s tests, exact writer skip.\n' \
    "$run" "$expected_total"
  run=$((run + 1))
done
