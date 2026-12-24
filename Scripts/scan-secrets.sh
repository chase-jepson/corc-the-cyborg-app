#!/usr/bin/env bash

set -euo pipefail

script_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
repo_root="${COMMANDOS_SECRET_SCAN_REPO_ROOT:-$script_root}"
sanitizer="$script_root/Scripts/sanitize-proof-report.sh"
scan_target=''
scan_history=false

usage() {
  printf 'Usage: %s --working-tree [--history-if-present] | --path <path>\n' "$0" >&2
}

while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --working-tree)
      scan_target="$repo_root"
      shift
      ;;
    --history-if-present)
      scan_history=true
      shift
      ;;
    --path)
      if [[ "$#" -lt 2 ]]; then
        usage
        exit 64
      fi
      scan_target="$2"
      shift 2
      ;;
    *)
      usage
      exit 64
      ;;
  esac
done

if [[ -z "$scan_target" || ! -e "$scan_target" ]]; then
  usage
  exit 64
fi

failures=0
while IFS= read -r -d '' file; do
  if ! "$sanitizer" "$file" >/dev/null 2>&1; then
    if LC_ALL=C grep -E -q 'BEGIN (RSA |OPENSSH |EC |DSA )?PRIVATE KEY' "$file" 2>/dev/null; then
      printf 'ERROR: private key material found in scan target.\n' >&2
    else
      printf 'ERROR: protected value found in scan target.\n' >&2
    fi
    failures=$((failures + 1))
  fi
done < <(
  find "$scan_target" -type f \
    ! -path "$repo_root/.git" \
    ! -path '*/.git/*' \
    ! -path '*/docs/reference/*' \
    ! -path '*/xcuserdata/*' \
    -print0
)

if [[ "$scan_history" == true ]] && git -C "$repo_root" rev-parse --git-dir >/dev/null 2>&1; then
  if ! history_patch="$(git -C "$repo_root" log --all -p -- . ':(exclude)docs/reference/**')"; then
    printf 'ERROR: Git history could not be read.\n' >&2
    failures=$((failures + 1))
    history_patch=''
  fi
  if ! history_normalized="$(printf '%s\n' "$history_patch" | LC_ALL=C sed -e 's#\\/#/#g' -e 's#\\\\#\\#g')"; then
    printf 'ERROR: Git history could not be normalized.\n' >&2
    failures=$((failures + 1))
    history_normalized=''
  fi
  home_pattern='/'"Users"'/[A-Za-z0-9._-]+(/|[",[:space:]]|$)|/'"home"'/[A-Za-z0-9._-]+(/|[",[:space:]]|$)'
  windows_home_pattern='[A-Za-z]:\\'"Users"'\\[A-Za-z0-9._-]+(\\|[",[:space:]]|$)'
  token_pattern='(^|[^A-Za-z0-9_-])(github_pat_[A-Za-z0-9_]{20,}|gh[pousr]_[A-Za-z0-9_]{20,}|glpat-[A-Za-z0-9_-]{16,}|xox[baprs]-[A-Za-z0-9-]{16,}|sk-(proj-)?[A-Za-z0-9_-]{16,}|Bearer[[:space:]]+[A-Za-z0-9._-]{16,})'
  identifier_candidate_pattern='(org|acct|account|user)_[A-Za-z0-9_-]{8,}'
  key_pattern='BEGIN (RSA |OPENSSH |EC |DSA )?PRIVATE KEY'
  identifier_json_pattern='^[+-].*"[^"]*account[^"]*"[[:space:]]*:[[:space:]]*"[^"]+"[[:space:]]*[,}]'
  repository_json_pattern='^[+-].*"(repo|repo(id|name|url)|[^"]*repository[^"]*)"[[:space:]]*:[[:space:]]*"[^"]+"[[:space:]]*[,}]'
  if LC_ALL=C grep -E -q "$home_pattern|$token_pattern|$key_pattern" <<<"$history_normalized" \
    || LC_ALL=C grep -E -i -q "$windows_home_pattern" <<<"$history_normalized" \
    || LC_ALL=C grep -E -o "$identifier_candidate_pattern" <<<"$history_normalized" \
      | LC_ALL=C grep '[0-9]' >/dev/null; then
    printf 'ERROR: protected value found in Git history.\n' >&2
    failures=$((failures + 1))
  fi
  if LC_ALL=C grep -E -i -q "$identifier_json_pattern" <<<"$history_normalized"; then
    printf 'ERROR: account identifier found in Git history.\n' >&2
    failures=$((failures + 1))
  fi
  history_repository_matches="$(LC_ALL=C grep -E -i "$repository_json_pattern" \
    <<<"$history_normalized" || true)"
  if [[ -n "$history_repository_matches" ]] && \
    LC_ALL=C grep -E -v '"(fixture|synthetic)-[^" ]+"[[:space:]]*[,}]?[[:space:]]*$' \
    <<<"$history_repository_matches" >/dev/null; then
    printf 'ERROR: non-fixture repository name found in Git history.\n' >&2
    failures=$((failures + 1))
  fi
  printf 'Git history scanned.\n'
fi

if [[ "$failures" -ne 0 ]]; then
  printf 'Secret and path scan failed with %s matching file or history set(s).\n' "$failures" >&2
  exit 1
fi

printf 'Secret and path scan passed.\n'
