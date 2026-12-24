#!/usr/bin/env bash
# Vendor the Corc avatar runtime from the design project (unpublished plan "step6-corc" §4.6).
#
#   vendor-corc.sh import <design folder>   copy the five runtime files into the package, write MANIFEST.json
#   vendor-corc.sh verify <design folder>   compare the design folder with the vendored copy (changes nothing)
#
# The design folder is only READ: plain file reads, and git with --no-optional-locks (rev-parse, diff, ls-files).
# Nothing is written there, nothing is built or run there. node runs on the VENDORED copy, from a temporary folder.
# Import removes trailing blanks (the gate rejects them), refuses a missing file, an absolute home-folder path or a
# source-map comment, and records the source commit and whether the five files differ from it.
#
# CORC_RUNTIME_DEST overrides the destination folder (the harness uses it). CORC_VENDOR_DATE overrides the date.
set -euo pipefail
# A hook started from a linked worktree sets GIT_DIR, and GIT_DIR wins over `git -C`: read the design folder's own repo.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
dest="${CORC_RUNTIME_DEST:-$repo_root/Packages/CorcAvatarCore/Sources/CorcAvatarHost/Runtime}"
# Load order: the SVG is inserted inline, then the four scripts in the order the handoff requires.
files=(corc-vector.svg corc-arm-3d.js corc-renderer.js corc-animations.js corc-controller.js)
# Built from pieces so this script does not trip the publication scan it feeds.
home_pattern='/('"Users"'|'"home"')/[A-Za-z0-9._-]+'

fail() {
  echo "vendor-corc: $1" >&2
  exit 1
}

usage() {
  echo "usage: vendor-corc.sh import|verify <design folder>" >&2
  exit 64
}

[ "$#" -eq 2 ] || usage
mode="$1"
src="${2%/}"
[ "$mode" = import ] || [ "$mode" = verify ] || usage
[ -d "$src" ] || fail "design folder not found: $2"

command -v node >/dev/null 2>&1 || fail "node not found on PATH"
command -v jq >/dev/null 2>&1 || fail "jq not found on PATH"

for f in "${files[@]}"; do
  [ -f "$src/$f" ] || fail "missing file in the design folder: $f"
  # A link could point anywhere, and the copy would follow it: refuse it.
  [ ! -L "$src/$f" ] || fail "$f in the design folder is a symbolic link"
done

# The same transform for both modes: trailing blanks off every line, as the gate's [[:blank:]] rule reads them. A CR
# at a line end goes too. C locale, so the result does not depend on the caller's locale. Reads a path, or stdin for "-".
normalize() { LC_ALL=C sed -E 's/[[:blank:]'"$(printf '\r')"']+$//' "$@"; }
sha() { shasum -a 256 "$1" | awk '{print $1}'; }
sha_stdin() { shasum -a 256 | awk '{print $1}'; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

if [ "$mode" = verify ]; then
  [ -f "$dest/MANIFEST.json" ] || fail "no MANIFEST.json in $dest"
  commit="$(jq -r .sourceCommit "$dest/MANIFEST.json")"
  git --no-optional-locks -C "$src" cat-file -e "$commit^{commit}" 2>/dev/null \
    || fail "the manifest's source commit $commit is not in the design folder's history"
  # What was vendored is compared with the COMMITTED files at the recorded commit, never the working tree.
  bad=0
  for f in "${files[@]}"; do
    [ -f "$dest/$f" ] && [ ! -L "$dest/$f" ] || { echo "vendor-corc: not vendored: $f" >&2; bad=1; continue; }
    git --no-optional-locks -C "$src" show "$commit:$f" > "$work/$f.blob" 2>/dev/null \
      || { echo "vendor-corc: $f is not in commit ${commit:0:7}" >&2; bad=1; continue; }
    normalize "$work/$f.blob" > "$work/$f"
    if ! cmp -s "$work/$f" "$dest/$f"; then
      echo "vendor-corc: differs from commit ${commit:0:7}: $f" >&2
      bad=1
    fi
    want="$(jq -r --arg n "$f" '.files[] | select(.name == $n) | .sourceSha256' "$dest/MANIFEST.json")"
    [ "$want" = "$(sha "$work/$f.blob")" ] || { echo "vendor-corc: manifest source hash is stale: $f" >&2; bad=1; }
  done
  flag="$(jq -r .sourceFilesDifferFromCommit "$dest/MANIFEST.json")"
  echo "vendor-corc: the manifest records source files differing from the commit: $flag"
  [ "$flag" = false ] || { echo "vendor-corc: the import was made from uncommitted files" >&2; bad=1; }
  [ "$bad" = 0 ] || fail "the vendored copy does not match commit ${commit:0:7} (run import to re-sync)"
  head_now="$(git --no-optional-locks -C "$src" rev-parse HEAD 2>/dev/null || echo unknown)"
  if [ "$head_now" != "$commit" ]; then
    echo "vendor-corc: note: the design folder is at $head_now; the manifest records $commit (the five files still match it)"
  fi
  echo "vendor-corc: the vendored copy matches commit ${commit:0:7} of the design folder"
  exit 0
fi

# import
commit="$(git --no-optional-locks -C "$src" rev-parse HEAD 2>/dev/null)" || fail "the design folder is not a git repository"
differs=false
git --no-optional-locks -C "$src" diff --quiet HEAD -- "${files[@]}" || differs=true
git --no-optional-locks -C "$src" ls-files --error-unmatch -- "${files[@]}" >/dev/null 2>&1 || differs=true

for f in "${files[@]}"; do
  normalize "$src/$f" > "$work/$f"
  if grep -Eq "$home_pattern" "$work/$f"; then fail "$f holds an absolute home-folder path"; fi
  if grep -q 'sourceMappingURL' "$work/$f"; then fail "$f holds a source-map comment"; fi
done

# The animation list comes from running the VENDORED animations file in a bare sandbox, never from the source.
cp "$work/corc-animations.js" "$work/animations.js"
mkdir -p "$work/node-cwd"
manifest="$(cd "$work/node-cwd" && node - "$work" "$src" "$commit" "$differs" "${CORC_VENDOR_DATE:-$(date +%F)}" "${files[@]}" <<'JS'
const fs = require('fs'), vm = require('vm'), crypto = require('crypto');
const [staged, source, commit, differs, date, ...names] = process.argv.slice(2);
const sha = (p) => crypto.createHash('sha256').update(fs.readFileSync(p)).digest('hex');
const sandbox = { window: {} };
vm.runInNewContext(fs.readFileSync(`${staged}/animations.js`, 'utf8'), sandbox, { timeout: 5000 });
const defs = sandbox.window.CorcAnimationDefinitions;
if (!defs || typeof defs !== 'object') { console.error('corc-animations.js defines no CorcAnimationDefinitions'); process.exit(1); }
const animations = Object.entries(defs).map(([name, d]) => ({ name, kind: d.kind, enabled: d.enabled === true }));
const files = names.map((name) => ({
  name,
  sourceSha256: sha(`${source}/${name}`),
  vendoredSha256: sha(`${staged}/${name}`),
  bytes: fs.statSync(`${staged}/${name}`).size,
}));
process.stdout.write(JSON.stringify({
  schema: 1, sourceCommit: commit, sourceFilesDifferFromCommit: differs === 'true', copiedOn: date, files, animations,
}, null, 2) + '\n');
JS
)" || fail "could not read the animation list from the vendored corc-animations.js"
printf '%s\n' "$manifest" > "$work/MANIFEST.json"
count="$(jq '.animations | length' "$work/MANIFEST.json")"
[ "$count" = 18 ] || fail "expected 18 animations, found $count"

mkdir -p "$dest"
for f in "${files[@]}"; do cp "$work/$f" "$dest/$f"; done
cp "$work/MANIFEST.json" "$dest/MANIFEST.json"
echo "vendor-corc: imported ${#files[@]} files and $count animations from commit ${commit:0:7} (files differ from it: $differs)"
