#!/usr/bin/env bash
# Harness for Scripts/vendor-corc.sh: import and verify against a throwaway git repository that holds a copy of the
# vendored runtime as its "design folder". Temporary folders only; no build, no network. Run by the gate, which
# needs node and jq on PATH (vendor-corc.sh runs node on the vendored animations file and reads the manifest with jq).
set -euo pipefail
for tool in node jq; do
  command -v "$tool" >/dev/null 2>&1 || { echo "test-vendor-corc: $tool not found on PATH" >&2; exit 1; }
done
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tool="$repo_root/Scripts/vendor-corc.sh"
runtime="$repo_root/Packages/CorcAvatarCore/Sources/CorcAvatarHost/Runtime"
files=(corc-vector.svg corc-arm-3d.js corc-renderer.js corc-animations.js corc-controller.js)
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0
cases=0
home_dir="/""Users""/someone/file"

# design <name>: a committed git repository holding the five files.
design() {
  local dir="$work/design-$1"
  mkdir -p "$dir"
  for f in "${files[@]}"; do cp "$runtime/$f" "$dir/$f"; done
  git -C "$dir" init -q
  git -C "$dir" add -A
  git -C "$dir" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false commit -q -m seed
  echo "$dir"
}

# check <description> <ok|bad> -- the previous command's status decides.
verdict() {
  cases=$((cases + 1))
  if [ "$2" = ok ]; then printf 'PASS: %s\n' "$1"; else printf 'FAIL: %s\n' "$1" >&2; failures=$((failures + 1)); fi
}

# run_tool <dest> <mode> <design> -> sets out, rc
run_tool() {
  set +e
  out="$(CORC_RUNTIME_DEST="$1" CORC_VENDOR_DATE=2026-01-01 bash "$tool" "$2" "$3" 2>&1)"
  rc=$?
  set -e
}

expect() { # <description> <want rc> <message part>
  if [ "$rc" = "$2" ] && printf '%s' "$out" | grep -qF -- "$3"; then verdict "$1" ok; else
    printf '  (exit %s, want %s; output: %s)\n' "$rc" "$2" "$out" >&2; verdict "$1" bad; fi
}

d="$(design clean)"; dest="$work/dest-clean"
before="$(cd "$d" && find . -path ./.git -prune -o -type f -print0 | xargs -0 shasum | shasum)"
run_tool "$dest" import "$d"
expect 'import from a clean design folder' 0 'imported 5 files and 18 animations'
head_sha="$(git -C "$d" rev-parse HEAD)"
[ "$(jq -r .sourceCommit "$dest/MANIFEST.json")" = "$head_sha" ] && verdict 'the manifest records the source commit' ok || verdict 'the manifest records the source commit' bad
[ "$(jq -r .sourceFilesDifferFromCommit "$dest/MANIFEST.json")" = false ] && verdict 'a clean folder is recorded as not differing' ok || verdict 'a clean folder is recorded as not differing' bad
[ "$(jq '[.animations[] | select(.enabled)] | length' "$dest/MANIFEST.json")" = 18 ] && verdict 'the manifest records 18 enabled animations' ok || verdict 'the manifest records 18 enabled animations' bad
same=ok; for f in "${files[@]}"; do cmp -s "$dest/$f" "$runtime/$f" || same=bad; done
verdict 'the imported files equal the shipped runtime' "$same"
run_tool "$dest" verify "$d"
expect 'verify passes right after import' 0 'matches commit'
after="$(cd "$d" && find . -path ./.git -prune -o -type f -print0 | xargs -0 shasum | shasum)"
[ "$before" = "$after" ] && [ -z "$(git -C "$d" status --porcelain)" ] && verdict 'the design folder is unchanged' ok || verdict 'the design folder is unchanged' bad

# verify compares with the COMMIT the manifest names, never with the working tree.
printf '// edit\n' >> "$d/corc-controller.js"
run_tool "$dest" verify "$d"
expect 'an edit in the design working tree does not change verify' 0 'matches commit'
printf '// tampered\n' >> "$dest/corc-arm-3d.js"
run_tool "$dest" verify "$d"
expect 'verify fails when a vendored file is changed' 1 'differs from commit'
run_tool "$work/dest-dirty" import "$d"
expect 'import of an edited file succeeds' 0 'differ from it: true'
[ "$(jq -r .sourceFilesDifferFromCommit "$work/dest-dirty/MANIFEST.json")" = true ] && verdict 'an edited file is recorded as differing' ok || verdict 'an edited file is recorded as differing' bad
run_tool "$work/dest-dirty" verify "$d"
expect 'verify fails on an import made from uncommitted files' 1 'made from uncommitted files'

d="$(design stale)"; run_tool "$work/dest-stale" import "$d"
jq '.files[1].sourceSha256 = "0000"' "$work/dest-stale/MANIFEST.json" > "$work/m.json" && mv "$work/m.json" "$work/dest-stale/MANIFEST.json"
run_tool "$work/dest-stale" verify "$d"
expect 'verify fails on a stale manifest source hash' 1 'manifest source hash is stale: corc-arm-3d.js'

d="$(design moved)"; run_tool "$work/dest-moved" import "$d"
printf '// later\n' >> "$d/corc-renderer.js"
git -C "$d" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false commit -q -am later
run_tool "$work/dest-moved" verify "$d"
expect 'verify still matches the recorded commit after the design moves on' 0 'note: the design folder is at'

d="$(design nocommit)"; run_tool "$work/dest-nocommit" import "$d"
jq '.sourceCommit = "0000000000000000000000000000000000000000"' "$work/dest-nocommit/MANIFEST.json" > "$work/m.json" && mv "$work/m.json" "$work/dest-nocommit/MANIFEST.json"
run_tool "$work/dest-nocommit" verify "$d"
expect 'verify fails when the recorded commit is not in the design folder' 1 'is not in the design folder'

# An untracked source file is not in any commit: import records that the files differ.
d="$(design untracked)"
git -C "$d" rm -q --cached corc-controller.js
git -C "$d" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false commit -q -m 'drop the controller'
run_tool "$work/dest-untracked" import "$d"
expect 'import with an untracked source file succeeds' 0 'differ from it: true'

# A symbolic link in the design folder is refused.
d="$(design link)"; cp "$d/corc-renderer.js" "$work/outside.js"; rm "$d/corc-renderer.js"; ln -s "$work/outside.js" "$d/corc-renderer.js"
run_tool "$work/dest-link" import "$d"
expect 'a symbolic link source is refused' 1 'corc-renderer.js in the design folder is a symbolic link'

# Trailing blanks come off, and verify accepts that.
d="$(design blanks)"
printf 'const x = 1;   \t \r\n' >> "$d/corc-arm-3d.js"
git -C "$d" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false commit -q -am blanks
run_tool "$work/dest-blanks" import "$d"
expect 'import of a file with trailing blanks' 0 'imported 5 files'
if grep -Eq '[[:space:]]+$' "$work/dest-blanks/corc-arm-3d.js"; then verdict 'trailing blanks are removed' bad; else verdict 'trailing blanks are removed' ok; fi
run_tool "$work/dest-blanks" verify "$d"
expect 'verify accepts the stripped copy' 0 'matches commit'

# Refusals leave no destination behind.
d="$(design missing)"; rm "$d/corc-renderer.js"
run_tool "$work/dest-missing" import "$d"
expect 'a missing file is refused' 1 'missing file in the design folder: corc-renderer.js'
[ ! -e "$work/dest-missing" ] && verdict 'a refused import writes nothing' ok || verdict 'a refused import writes nothing' bad

d="$(design home)"; printf '// %s\n' "$home_dir" >> "$d/corc-renderer.js"
run_tool "$work/dest-home" import "$d"
expect 'an absolute home-folder path is refused' 1 'corc-renderer.js holds an absolute home-folder path'

d="$(design map)"; printf '//# source%s=x.map\n' 'MappingURL' >> "$d/corc-renderer.js"
run_tool "$work/dest-map" import "$d"
expect 'a source-map comment is refused' 1 'corc-renderer.js holds a source-map comment'

d="$work/not-git"; mkdir -p "$d"; for f in "${files[@]}"; do cp "$runtime/$f" "$d/$f"; done
run_tool "$work/dest-nogit" import "$d"
expect 'a folder that is not a git repository is refused' 1 'not a git repository'

run_tool "$work/dest-none" import "$work/does-not-exist"
expect 'a missing design folder is refused' 1 'design folder not found'

printf '%s cases, %s failed\n' "$cases" "$failures"
[ "$failures" = 0 ]
