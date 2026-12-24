#!/usr/bin/env bash

set -euo pipefail

if [[ "$#" -ne 1 ]]; then
  printf 'Usage: %s <report-file-or-directory>\n' "$0" >&2
  exit 64
fi

target="$1"
if [[ ! -e "$target" ]]; then
  printf 'ERROR: sanitation target does not exist.\n' >&2
  exit 66
fi

failures=0

report_failure() {
  printf 'ERROR: protected value detected (%s).\n' "$1" >&2
  failures=$((failures + 1))
}

scan_file() {
  local file="$1"
  local normalized
  local macos_home_directory='Users'
  local unix_home_directory='home'
  local home_pattern
  home_pattern="/${macos_home_directory}/[A-Za-z0-9._-]+(/|[\",[:space:]]|$)|/${unix_home_directory}/[A-Za-z0-9._-]+(/|[\",[:space:]]|$)"
  local windows_home_pattern="[A-Za-z]:\\\\${macos_home_directory}\\\\[A-Za-z0-9._-]+(\\\\|[\",[:space:]]|$)"
  local token_pattern='(^|[^A-Za-z0-9_-])(github_pat_[A-Za-z0-9_]{20,}|gh[pousr]_[A-Za-z0-9_]{20,}|glpat-[A-Za-z0-9_-]{16,}|xox[baprs]-[A-Za-z0-9-]{16,}|sk-(proj-)?[A-Za-z0-9_-]{16,}|Bearer[[:space:]]+[A-Za-z0-9._-]{16,})'
  local identifier_candidate_pattern='(org|acct|account|user)_[A-Za-z0-9_-]{8,}'
  local key_pattern='BEGIN (RSA |OPENSSH |EC |DSA )?PRIVATE KEY'

  if ! normalized="$(LC_ALL=C sed -e 's#\\/#/#g' -e 's#\\\\#\\#g' "$file" 2>/dev/null)"; then
    report_failure 'read failure'
    return
  fi
  if LC_ALL=C grep -E -q "$home_pattern" <<<"$normalized" \
    || LC_ALL=C grep -E -i -q "$windows_home_pattern" <<<"$normalized"; then
    report_failure 'absolute home path'
  fi
  if LC_ALL=C grep -E -q "$token_pattern" <<<"$normalized"; then
    report_failure 'token'
  fi
  if LC_ALL=C grep -E -o "$identifier_candidate_pattern" <<<"$normalized" \
    | LC_ALL=C grep '[0-9]' >/dev/null; then
    report_failure 'account identifier'
  fi
  if LC_ALL=C grep -E -q "$key_pattern" <<<"$normalized"; then
    report_failure 'private key'
  fi

  if jq -e . "$file" >/dev/null 2>&1; then
    if ! jq -e '
      [.. | objects | to_entries[]
        | (.key | ascii_downcase | gsub("[^a-z0-9]"; "")) as $key
        | select($key | contains("account"))]
      | length == 0
    ' "$file" >/dev/null; then
      report_failure 'account identifier'
    fi
    if ! jq -e '
      [.. | objects | to_entries[]
        | (.key | ascii_downcase | gsub("[^a-z0-9]"; "")) as $key
        | select(($key | contains("repository")) or $key == "repo" or ($key | startswith("repoid")) or ($key | startswith("reponame")) or ($key | startswith("repourl")))
        | select(.value | type == "string")
        | select((.value | startswith("fixture-")) == false)
        | select((.value | startswith("synthetic-")) == false)]
      | length == 0
    ' "$file" >/dev/null; then
      report_failure 'non-fixture repository name'
    fi
  fi
}

if [[ -d "$target" ]]; then
  while IFS= read -r -d '' file; do
    scan_file "$file"
  done < <(find "$target" -type f -print0)
else
  scan_file "$target"
fi

if [[ "$failures" -ne 0 ]]; then
  printf 'Proof report sanitation failed with %s protected value category match(es).\n' "$failures" >&2
  exit 1
fi

printf 'Sanitation passed: no protected values found.\n'
