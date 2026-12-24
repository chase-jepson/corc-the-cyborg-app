#!/usr/bin/env bash
# Harness for Scripts/check-corc-pin.sh: it passes on this repository and on a copy of the vendored runtime, and
# fails on a changed byte, a missing file, an unlisted file or link, a link in place of a file, a manifest without 18
# names, repeated names, an import from uncommitted files and an absolute home-folder path. Temporary folders only; no build, no network, no git.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
checker="$repo_root/Scripts/check-corc-pin.sh"
runtime_rel="Packages/CorcAvatarCore/Sources/CorcAvatarHost/Runtime"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0
cases=0
# Built from pieces so this harness does not trip the publication scan.
home_dir="/""Users""/someone/file"

# fixture <name>: a copy of the vendored runtime under a fake root.
fixture() {
  local dir="$work/$1"
  mkdir -p "$dir/$runtime_rel"
  cp "$repo_root/$runtime_rel"/* "$dir/$runtime_rel/"
  echo "$dir"
}

# edit_manifest <dir> <jq filter>
edit_manifest() {
  local m="$1/$runtime_rel/MANIFEST.json"
  jq "$2" "$m" > "$m.new" && mv "$m.new" "$m"
}

# expect <description> <exit> <message part> <dir>
expect() {
  local out rc
  cases=$((cases + 1))
  set +e
  out="$(bash "$checker" "$4" 2>&1)"
  rc=$?
  set -e
  if [ "$rc" != "$2" ] || ! printf '%s' "$out" | grep -qF -- "$3"; then
    printf 'FAIL: %s (exit %s, want %s; output: %s)\n' "$1" "$rc" "$2" "$out" >&2
    failures=$((failures + 1))
  else
    printf 'PASS: %s\n' "$1"
  fi
}

expect 'this repository passes' 0 'matches its manifest' "$repo_root"

dir="$(fixture copy)"
expect 'a copy of the runtime passes' 0 'matches its manifest' "$dir"

dir="$(fixture changed-js)"
printf '// x\n' >> "$dir/$runtime_rel/corc-renderer.js"
expect 'a changed byte in a script fails' 1 'corc-renderer.js does not match its manifest hash' "$dir"

dir="$(fixture changed-svg)"
perl -pi -e 'if ($. == 3) { s/a/b/ }' "$dir/$runtime_rel/corc-vector.svg"
expect 'a changed byte in the SVG fails' 1 'corc-vector.svg does not match its manifest hash' "$dir"

dir="$(fixture missing-file)"
rm "$dir/$runtime_rel/corc-arm-3d.js"
expect 'a missing file fails' 1 'corc-arm-3d.js is missing' "$dir"

dir="$(fixture no-manifest)"
rm "$dir/$runtime_rel/MANIFEST.json"
expect 'a missing manifest fails' 1 'MANIFEST.json is missing' "$dir"

dir="$(fixture bad-json)"
printf '{' > "$dir/$runtime_rel/MANIFEST.json"
expect 'a manifest that is not JSON fails' 1 'not valid JSON' "$dir"

dir="$(fixture seventeen)"
edit_manifest "$dir" '.animations |= .[1:]'
expect 'a manifest with 17 names fails' 1 'lists 17 animations, not 18' "$dir"

dir="$(fixture nineteen)"
edit_manifest "$dir" '.animations += [{name: "extra", kind: "one-shot", enabled: true}]'
expect 'a manifest with 19 names fails' 1 'lists 19 animations, not 18' "$dir"

dir="$(fixture repeated-name)"
edit_manifest "$dir" '.animations[1].name = .animations[0].name'
expect 'a manifest that repeats a name fails' 1 'not all different' "$dir"

dir="$(fixture wrong-size)"
edit_manifest "$dir" '.files[1].bytes += 1'
expect 'a wrong size in the manifest fails' 1 'corc-arm-3d.js does not match its manifest size' "$dir"

dir="$(fixture file-dropped-from-manifest)"
edit_manifest "$dir" '.files |= .[1:]'
expect 'a manifest that drops a file fails' 1 'does not list exactly the five runtime files' "$dir"

dir="$(fixture capture-shipped)"
printf 'window.CorcCapture = {};\n' > "$dir/$runtime_rel/corc-capture.js"
expect 'corc-capture.js beside the runtime fails' 1 'unlisted file or link in the runtime folder: corc-capture.js' "$dir"

# A home-folder path with the manifest brought up to date, so only the path check can fail.
dir="$(fixture home-path)"
printf '// %s\n' "$home_dir" >> "$dir/$runtime_rel/corc-controller.js"
new_hash="$(shasum -a 256 "$dir/$runtime_rel/corc-controller.js" | awk '{print $1}')"
new_size="$(wc -c < "$dir/$runtime_rel/corc-controller.js" | tr -d ' ')"
edit_manifest "$dir" ".files[4].vendoredSha256 = \"$new_hash\" | .files[4].bytes = $new_size"
expect 'an absolute home-folder path fails' 1 'corc-controller.js holds an absolute home-folder path' "$dir"

dir="$(fixture uncommitted-import)"
edit_manifest "$dir" '.sourceFilesDifferFromCommit = true'
expect 'a manifest recording an import from uncommitted files fails' 1 'source files differ from the source commit' "$dir"

dir="$(fixture flag-missing)"
edit_manifest "$dir" 'del(.sourceFilesDifferFromCommit)'
expect 'a manifest without the flag fails' 1 'source files differ from the source commit' "$dir"

# A link to an identical file outside the folder has the right hash, so only the link test can fail it.
dir="$(fixture link-for-file)"
cp "$repo_root/$runtime_rel/corc-vector.svg" "$work/outside.svg"
rm "$dir/$runtime_rel/corc-vector.svg"
ln -s "$work/outside.svg" "$dir/$runtime_rel/corc-vector.svg"
expect 'a symbolic link in place of a file fails' 1 'corc-vector.svg is missing or is a symbolic link' "$dir"

dir="$(fixture link-extra)"
ln -s "$work/outside.svg" "$dir/$runtime_rel/extra.svg"
expect 'an extra symbolic link fails' 1 'unlisted file or link in the runtime folder: extra.svg' "$dir"

dir="$(fixture link-readme)"
rm "$dir/$runtime_rel/README.md"
ln -s "$work/outside.svg" "$dir/$runtime_rel/README.md"
expect 'a symbolic link as README.md fails' 1 'unlisted file or link in the runtime folder: README.md' "$dir"

dir="$(fixture word-name)"
printf 'x\n' > "$dir/$runtime_rel/README.md corc-vector.svg"
expect 'a file named from two allowed names fails' 1 'unlisted file or link in the runtime folder: README.md corc-vector.svg' "$dir"

dir="$(fixture subfolder)"
mkdir "$dir/$runtime_rel/sub"
printf 'x\n' > "$dir/$runtime_rel/sub/corc-vector.svg"
expect 'a file in a subfolder fails' 1 'unlisted file or link in the runtime folder: sub/corc-vector.svg' "$dir"

printf '%s cases, %s failed\n' "$cases" "$failures"
[ "$failures" = 0 ]
