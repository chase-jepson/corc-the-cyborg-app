#!/usr/bin/env bash
# Codex's locked tool list for audits (R29): re-derive it for a new Codex version.
# Steps and the record to keep: docs/evidence/codex-tool-lock-2026-10-03.md, "Re-deriving for a new Codex version".
#
#   codex-tool-list.sh derive <codex binary> <out folder>
#       Runs `<codex> --version` and `<codex> debug models --bundled` with env -i and scratch HOME and CODEX_HOME
#       (no sign-in, no config, no model), then writes source.json, models-before.json and codex-cli-<v>.json to
#       <out folder> and runs `check` on them.
#   codex-tool-list.sh lock <source.json>
#       The locked list on stdout: tool_mode and multi_agent_version null on every model, nothing else changed.
#   codex-tool-list.sh record <source.json>
#       Each model's two fields before the lock on stdout ("(absent)" when the source leaves one out).
#   codex-tool-list.sh check <source.json> <locked.json>
#       Exits 0 only when every model of <locked.json> has both fields null and putting the recorded values back
#       gives <source.json> byte for byte. Prints both files' SHA-256 and size.
#
# Needs jq (brew install jq). jq must write the source back byte for byte (checked), or the lock would change
# more than the two fields.
set -euo pipefail

fields='["tool_mode","multi_agent_version"]'

fail() {
  echo "codex-tool-list: $*" >&2
  exit 1
}

command -v jq >/dev/null || { echo "codex-tool-list: jq is required (brew install jq)" >&2; exit 2; }

check_round_trip() {
  jq -c . "$1" | cmp -s - "$1" || fail "jq does not write $1 back byte for byte; do not pin it"
}

lock() {
  check_round_trip "$1"
  jq -c --argjson f "$fields" '.models |= map(reduce $f[] as $k (.; .[$k] = null))' "$1"
}

record() {
  jq --argjson f "$fields" \
    '[.models[] | . as $m | {slug} + (reduce $f[] as $k ({}; .[$k] = (if $m | has($k) then $m[$k] else "(absent)" end)))]' "$1"
}

digest() {
  echo "$1  $(shasum -a 256 <"$2" | cut -d' ' -f1)  $(wc -c <"$2" | tr -d ' ') bytes"
}

check() {
  local source=$1 locked=$2 before
  check_round_trip "$source"
  jq -e --argjson f "$fields" 'all(.models[]; . as $m | all($f[]; . as $k | ($m | has($k)) and $m[$k] == null))' \
    "$locked" >/dev/null || fail "$locked: a model does not have both fields null"
  before=$(mktemp)
  record "$source" >"$before"
  if ! jq -c --argjson f "$fields" --slurpfile b "$before" '
    .models |= [. as $ms | range(length) as $i | $ms[$i]
      | if .slug != $b[0][$i].slug then error("model \($i) is \(.slug); the source has \($b[0][$i].slug)") else . end
      | reduce $f[] as $k (.; if $b[0][$i][$k] == "(absent)" then del(.[$k]) else .[$k] = $b[0][$i][$k] end)]' \
    "$locked" | cmp -s - "$source"; then
    rm -f "$before"
    fail "$locked differs from $source beyond the two fields"
  fi
  rm -f "$before"
  digest source "$source"
  digest locked "$locked"
}

derive() {
  local codex=$1 out=$2 scratch version
  scratch=$(mktemp -d)
  mkdir "$scratch/home" "$scratch/codex-home"
  version=$(env -i PATH=/usr/bin:/bin HOME="$scratch/home" CODEX_HOME="$scratch/codex-home" "$codex" --version)
  [[ "$version" =~ ^codex-cli\ ([0-9]+\.[0-9]+\.[0-9]+)$ ]] || fail "unexpected --version line: $version"
  local number=${BASH_REMATCH[1]}
  mkdir -p "$out"
  env -i PATH=/usr/bin:/bin HOME="$scratch/home" CODEX_HOME="$scratch/codex-home" "$codex" debug models --bundled \
    >"$out/source.json" 2>"$scratch/stderr" || fail "debug models --bundled failed: $(cat "$scratch/stderr")"
  [[ ! -s "$scratch/stderr" ]] || fail "debug models --bundled wrote to stderr: $(cat "$scratch/stderr")"
  record "$out/source.json" >"$out/models-before.json"
  lock "$out/source.json" >"$out/codex-cli-$number.json"
  echo "version $version"
  check "$out/source.json" "$out/codex-cli-$number.json"
  echo "scratch homes (Codex writes tmp/arg0 there): $scratch"
}

case "${1:-}" in
  derive) [[ $# -eq 3 ]] || fail "usage: derive <codex binary> <out folder>"; derive "$2" "$3" ;;
  lock) [[ $# -eq 2 ]] || fail "usage: lock <source.json>"; lock "$2" ;;
  record) [[ $# -eq 2 ]] || fail "usage: record <source.json>"; record "$2" ;;
  check) [[ $# -eq 3 ]] || fail "usage: check <source.json> <locked.json>"; check "$2" "$3" ;;
  *) fail "usage: derive | lock | record | check (see the top of this script)" ;;
esac
