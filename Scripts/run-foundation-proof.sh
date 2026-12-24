#!/usr/bin/env bash

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
proof_root="${COMMANDOS_FOUNDATION_PROOF_ROOT:-$repo_root/Prototypes/FoundationProofs}"

usage() {
  printf 'Usage: %s <harness|lifecycle|persistence|terminal|messaging|restricted-execution|markdown|remote-control> [proof confirmation] [--preflight usage-plan.json | --usage-plan usage-plan.json --preflight-sha256 SHA-256] [--repeat N] [--only-testing Scheme/Class[/method]]\n' "$0" >&2
}

usage_plan_sha256=''
usage_plan_snapshot=''
usage_plan_snapshot_directory="${TMPDIR:-/tmp}"

discard_usage_plan_snapshot() {
  if [[ -z "$usage_plan_snapshot" ]]; then
    return 0
  fi
  case "$usage_plan_snapshot" in
    "$usage_plan_snapshot_directory"/commandos-usage-plan.*)
      if /bin/rm -f -- "$usage_plan_snapshot" >/dev/null 2>&1; then
        usage_plan_snapshot=''
        return 0
      fi
      ;;
  esac
  return 1
}

trap 'discard_usage_plan_snapshot || true' EXIT

usage_plan_read_error() {
  printf 'ERROR: usage plan could not be read safely.\n' >&2
}

fail_usage_plan_read() {
  discard_usage_plan_snapshot >/dev/null 2>&1 || true
  usage_plan_read_error
  return 64
}

validate_usage_plan() {
  local plan="$1"
  local marker_prefix='BE''GIN'
  local marker_suffix='PRI''VATE KEY'
  local private_key_pattern="${marker_prefix} (RSA |OPENSSH |EC |DSA )?${marker_suffix}"
  if [[ ! -f "$plan" ]]; then
    fail_usage_plan_read
    return $?
  fi
  if [[ "$usage_plan_snapshot_directory" != /* || ! -d "$usage_plan_snapshot_directory" \
    || -n "$usage_plan_snapshot" ]]; then
    fail_usage_plan_read
    return $?
  fi
  if ! usage_plan_snapshot="$(
    mktemp "$usage_plan_snapshot_directory/commandos-usage-plan.XXXXXX" 2>/dev/null
  )"; then
    fail_usage_plan_read
    return $?
  fi
  if ! /bin/cp -- "$plan" "$usage_plan_snapshot" >/dev/null 2>&1; then
    fail_usage_plan_read
    return $?
  fi
  local snapshot_path="$usage_plan_snapshot"
  local predicate_status
  if jq -e --arg private_key_pattern "$private_key_pattern" '
    [.accountLabels[]?, .matrixLabels[]?, .scenarios[]?]
    | any(type == "string" and test($private_key_pattern))
  ' "$snapshot_path" >/dev/null 2>&1; then
    predicate_status=0
  else
    predicate_status=$?
  fi
  if [[ "$predicate_status" -eq 0 ]]; then
    discard_usage_plan_snapshot >/dev/null 2>&1 || true
    printf 'ERROR: usage plan violates protected-plan preflight policy.\n' >&2
    return 64
  fi
  if [[ "$predicate_status" -ne 1 ]]; then
    fail_usage_plan_read
    return $?
  fi
  local validation_status
  if jq -e --arg proof_name "$proof_name" '
    type == "object"
    and ((keys - ["proofName", "accountLabels", "matrixLabels", "scenarios", "estimatedCostUSD"]) | length == 0)
    and (.proofName == $proof_name)
    and ([.accountLabels, .matrixLabels, .scenarios] | all(type == "array" and length > 0))
    and ([.accountLabels[], .matrixLabels[], .scenarios[]] | all(
      type == "string"
      and test("^[A-Za-z][A-Za-z0-9 ._-]{0,79}$")
      and (test("^[A-Fa-f0-9]{8}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{12}$") | not)
      and (test("^(org|acct|account|user)_[A-Za-z0-9_-]{8,}$") | not)
      and (test(
        ("acct" + "_" + "[A-Za-z0-9_-]{8,}|github" + "_pat_"
        + "|gh[pousr]" + "_" + "[A-Za-z0-9_]{20,}|glpat-"
        + "[A-Za-z0-9_-]{16,}|xox[baprs]-[A-Za-z0-9-]{16,}"
        + "|sk-(proj-)?[A-Za-z0-9_-]{16,}|Bearer[[:space:]]+[A-Za-z0-9._-]{16,}")
      ) | not)
    ))
    and (.estimatedCostUSD | type == "number" and . >= 0)
  ' "$snapshot_path" >/dev/null 2>&1; then
    validation_status=0
  else
    validation_status=$?
  fi
  if [[ "$validation_status" -eq 1 ]]; then
    discard_usage_plan_snapshot >/dev/null 2>&1 || true
    printf 'ERROR: sanitized usage plan must contain proofName, nonempty accountLabels, matrixLabels, scenarios, and nonnegative estimatedCostUSD only.\n' >&2
    return 64
  fi
  if [[ "$validation_status" -ne 0 ]]; then
    fail_usage_plan_read
    return $?
  fi

  local digest_output
  if ! digest_output="$(shasum -a 256 "$snapshot_path" 2>/dev/null)"; then
    fail_usage_plan_read
    return $?
  fi
  usage_plan_sha256="${digest_output%% *}"
  if [[ ! "$usage_plan_sha256" =~ ^[a-f0-9]{64}$ ]]; then
    fail_usage_plan_read
    return $?
  fi
  local account_labels
  local matrix_labels
  local scenarios
  local estimated_cost
  if ! account_labels="$(jq -r '.accountLabels | join(", ")' "$snapshot_path" 2>/dev/null)" \
    || ! matrix_labels="$(jq -r '.matrixLabels | join(", ")' "$snapshot_path" 2>/dev/null)" \
    || ! scenarios="$(jq -r '.scenarios | join(", ")' "$snapshot_path" 2>/dev/null)" \
    || ! estimated_cost="$(jq -r '.estimatedCostUSD' "$snapshot_path" 2>/dev/null)"; then
    fail_usage_plan_read
    return $?
  fi
  if ! discard_usage_plan_snapshot; then
    usage_plan_read_error
    return 64
  fi
  printf 'Proof: %s\n' "$proof_name"
  printf 'Account labels: %s\n' "$account_labels"
  printf 'Matrix labels: %s\n' "$matrix_labels"
  printf 'Scenarios: %s\n' "$scenarios"
  printf 'Estimated cost USD: %s\n' "$estimated_cost"
  printf 'Usage plan SHA-256: %s\n' "$usage_plan_sha256"
}

if [[ "$#" -lt 1 ]]; then
  usage
  exit 64
fi

proof_name="$1"
shift
scheme=''
prerequisites='none'
required_confirmation=''

case "$proof_name" in
  harness)
    scheme='ProofHarnessTests'
    ;;
  lifecycle)
    scheme='LifecycleProofTests'
    prerequisites='signing,destructive-process'
    required_confirmation='--confirm-lifecycle-signing-and-process-control'
    ;;
  persistence)
    scheme='PersistenceProofTests'
    prerequisites='Keychain'
    required_confirmation='--confirm-persistence-keychain'
    ;;
  terminal)
    scheme='TerminalProofTests'
    prerequisites='destructive-process'
    required_confirmation='--confirm-terminal-process-control'
    ;;
  messaging)
    scheme='MessagingProofTests'
    prerequisites='provider-usage'
    required_confirmation='--confirm-messaging-provider-usage'
    ;;
  restricted-execution)
    scheme='RestrictedExecutionProofTests'
    prerequisites='provider-usage,destructive-process'
    required_confirmation='--confirm-restricted-provider-usage-and-process-control'
    ;;
  markdown)
    scheme='MarkdownProofTests'
    ;;
  remote-control)
    scheme='RemoteControlProofTests'
    prerequisites='signing,Keychain,CloudKit'
    required_confirmation='--confirm-remote-signing-keychain-cloudkit'
    ;;
  *)
    usage
    exit 64
    ;;
esac

confirmation=''
repeat_count=1
preflight_plan=''
usage_plan=''
preflight_sha256=''
only_testing=''
while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --confirm-*)
      confirmation="$1"
      shift
      ;;
    --preflight)
      if [[ "$#" -lt 2 ]]; then
        printf 'ERROR: --preflight requires a usage-plan JSON file.\n' >&2
        exit 64
      fi
      preflight_plan="$2"
      shift 2
      ;;
    --usage-plan)
      if [[ "$#" -lt 2 ]]; then
        printf 'ERROR: --usage-plan requires a usage-plan JSON file.\n' >&2
        exit 64
      fi
      usage_plan="$2"
      shift 2
      ;;
    --preflight-sha256)
      if [[ "$#" -lt 2 || ! "$2" =~ ^[a-f0-9]{64}$ ]]; then
        printf 'ERROR: --preflight-sha256 requires a lowercase SHA-256 digest.\n' >&2
        exit 64
      fi
      preflight_sha256="$2"
      shift 2
      ;;
    --repeat)
      if [[ "$#" -lt 2 || ! "$2" =~ ^[1-9][0-9]*$ ]]; then
        printf 'ERROR: --repeat requires a positive integer.\n' >&2
        exit 64
      fi
      repeat_count="$2"
      shift 2
      ;;
    --only-testing)
      if [[ "$#" -lt 2 || ! "$2" =~ ^[A-Za-z0-9_]+/[A-Za-z0-9_]+(/[A-Za-z0-9_]+)?$ ]]; then
        printf 'ERROR: --only-testing requires a Scheme/Class[/method] identifier.\n' >&2
        exit 64
      fi
      only_testing="$2"
      shift 2
      ;;
    *)
      usage
      exit 64
      ;;
  esac
done

if [[ "$prerequisites" == *'provider-usage'* && "$repeat_count" != 1 ]]; then
  printf 'ERROR: Provider-usage proofs permit only one reviewed execution.\n' >&2
  exit 64
fi

printf 'Proof: %s\n' "$proof_name"
printf 'Local prerequisites: %s\n' "$prerequisites"
if [[ "$prerequisites" == *'provider-usage'* ]]; then
  if [[ -n "$preflight_plan" ]]; then
    if [[ -n "$usage_plan" || -n "$preflight_sha256" || -n "$confirmation" || "$repeat_count" != 1 ]]; then
      printf 'ERROR: --preflight cannot be combined with execution options.\n' >&2
      exit 64
    fi
    validate_usage_plan "$preflight_plan" || exit $?
    exit 0
  fi
  printf 'Provider usage requires a validated usage-plan preflight and matching SHA-256 before launching a provider session.\n'
elif [[ -n "$preflight_plan" || -n "$usage_plan" || -n "$preflight_sha256" ]]; then
  printf 'ERROR: usage-plan preflight is only valid for provider-usage proofs.\n' >&2
  exit 64
fi

if [[ -n "$required_confirmation" && "$confirmation" != "$required_confirmation" ]]; then
  printf 'ERROR: %s requires proof-specific confirmation %s for prerequisites %s.\n' \
    "$proof_name" "$required_confirmation" "$prerequisites" >&2
  exit 64
fi
if [[ -z "$required_confirmation" && -n "$confirmation" ]]; then
  printf 'ERROR: proof does not declare a confirmation flag: %s.\n' "$proof_name" >&2
  exit 64
fi

if [[ "$prerequisites" == *'provider-usage'* ]]; then
  if [[ -z "$usage_plan" || -z "$preflight_sha256" ]]; then
    printf 'ERROR: %s requires --usage-plan and --preflight-sha256 from a validated preflight.\n' \
      "$proof_name" >&2
    exit 64
  fi
  validate_usage_plan "$usage_plan" || exit $?
  if [[ "$preflight_sha256" != "$usage_plan_sha256" ]]; then
    printf 'ERROR: supplied preflight SHA-256 does not match the validated usage plan.\n' >&2
    exit 64
  fi
fi

"$repo_root/Scripts/generate-project.sh" --proofs

for ((iteration = 1; iteration <= repeat_count; iteration++)); do
  printf 'Running %s (%s/%s).\n' "$scheme" "$iteration" "$repeat_count"
  if [[ -n "$only_testing" ]]; then
    xcodebuild \
      -project "$proof_root/FoundationProofs.xcodeproj" \
      -scheme "$scheme" \
      -destination 'platform=macOS' \
      -only-testing:"$only_testing" \
      test
  else
    xcodebuild \
      -project "$proof_root/FoundationProofs.xcodeproj" \
      -scheme "$scheme" \
      -destination 'platform=macOS' \
      test
  fi
done
