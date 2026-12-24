#!/usr/bin/env bash
# The vendored Corc runtime must match its manifest (unpublished plan "step6-corc" §4.6): the five files are
# there as plain files (not links) with the manifest's hash and size, nothing else ships beside them but
# MANIFEST.json and README.md, the manifest lists 18 distinct animations, the manifest says the source files matched
# their commit, and no file holds an absolute home-folder path. Local files only: no network, no git.
#
#   check-corc-pin.sh [root]   check the repository at root (default: this script's repository)
set -euo pipefail

root="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
runtime="$root/Packages/CorcAvatarCore/Sources/CorcAvatarHost/Runtime"
manifest="$runtime/MANIFEST.json"
files=(corc-vector.svg corc-arm-3d.js corc-renderer.js corc-animations.js corc-controller.js)
# Built from pieces so this script does not trip the publication scan.
home_pattern='/('"Users"'|'"home"')/[A-Za-z0-9._-]+'

fail() {
  echo "Corc pin: $1" >&2
  exit 1
}

[ -f "$manifest" ] || fail "MANIFEST.json is missing"
jq -e . "$manifest" >/dev/null 2>&1 || fail "MANIFEST.json is not valid JSON"

names="$(jq -r '.files[].name' "$manifest")"
[ "$names" = "$(printf '%s\n' "${files[@]}")" ] || fail "the manifest does not list exactly the five runtime files, in load order"

# A runtime imported from files that were not committed has no provenance the gate can trust.
jq -e '.sourceFilesDifferFromCommit == false' "$manifest" >/dev/null 2>&1 \
  || fail "the manifest records that the source files differ from the source commit (or does not say)"

count="$(jq '.animations | length' "$manifest")"
[ "$count" = 18 ] || fail "the manifest lists $count animations, not 18"
distinct="$(jq '[.animations[].name] | unique | length' "$manifest")"
[ "$distinct" = 18 ] || fail "the manifest's 18 animation names are not all different"

for f in "${files[@]}"; do
  [ -f "$runtime/$f" ] && [ ! -L "$runtime/$f" ] || fail "$f is missing or is a symbolic link"
  want="$(jq -r --arg n "$f" '.files[] | select(.name == $n) | .vendoredSha256' "$manifest")"
  got="$(shasum -a 256 "$runtime/$f" | awk '{print $1}')"
  [ "$want" = "$got" ] || fail "$f does not match its manifest hash"
  size="$(jq -r --arg n "$f" '.files[] | select(.name == $n) | .bytes' "$manifest")"
  [ "$size" = "$(wc -c < "$runtime/$f" | tr -d ' ')" ] || fail "$f does not match its manifest size"
  if grep -Eq "$home_pattern" "$runtime/$f"; then fail "$f holds an absolute home-folder path"; fi
done

# Nothing else ships: not corc-capture.js, not a stray copy of a review page.
allowed=(MANIFEST.json README.md "${files[@]}")
while IFS= read -r -d '' path; do
  rel="${path#"$runtime"/}"
  known=false
  for name in "${allowed[@]}"; do
    [ "$rel" = "$name" ] && [ ! -L "$path" ] && known=true
  done
  [ "$known" = true ] || fail "unlisted file or link in the runtime folder: $rel"
done < <(find "$runtime" ! -type d -print0)

echo "Corc pin: the vendored runtime matches its manifest (5 files, 18 animations)"
