#!/usr/bin/env bash
# Harness for Scripts/check-swiftterm-pin.sh: it passes on this repository and on a copy of its manifests,
# and fails when any of them builds SwiftTerm from somewhere other than Vendor/SwiftTerm. Temporary folders
# only; no build, no network.
set -euo pipefail
# A hook started from a linked worktree sets GIT_DIR, and GIT_DIR wins over `git -C`: the fixtures' git init and
# add would reach this repository.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
checker="$repo_root/Scripts/check-swiftterm-pin.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0
cases=0

# fixture <name>: a git repository holding copies of the manifests the checker reads, all tracked.
fixture() {
  local dir="$work/$1"
  mkdir -p "$dir/App" "$dir/Vendor/SwiftTerm" "$dir/Packages/SwiftTermContract" "$dir/Packages/TerminalTheming"
  cp "$repo_root/App/project.yml" "$dir/App/"
  cp "$repo_root/Vendor/SwiftTerm/Package.swift" "$dir/Vendor/SwiftTerm/"
  cp "$repo_root/Packages/SwiftTermContract/Package.swift" "$dir/Packages/SwiftTermContract/"
  cp "$repo_root/Packages/TerminalTheming/Package.swift" "$dir/Packages/TerminalTheming/"
  git -C "$dir" init -q
  echo "$dir"
}

track() { git -C "$1" add -A; }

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

expect 'this repository passes' 0 'build Vendor/SwiftTerm' "$repo_root"

dir="$(fixture copy)"; track "$dir"
expect 'a copy of the manifests passes' 0 'build Vendor/SwiftTerm' "$dir"

dir="$(fixture app-url)"
perl -0pi -e 's|  SwiftTerm:\n    path: \.\./Vendor/SwiftTerm\n|  SwiftTerm:\n    url: https://github.com/migueldeicaza/SwiftTerm\n    exactVersion: 1.18.0\n|' "$dir/App/project.yml"
track "$dir"
expect 'the app back on the URL fails' 1 'is not path ../Vendor/SwiftTerm' "$dir"

dir="$(fixture app-both)"
perl -0pi -e 's|    path: \.\./Vendor/SwiftTerm\n|    path: ../Vendor/SwiftTerm\n    exactVersion: 1.18.0\n|' "$dir/App/project.yml"
track "$dir"
expect 'the app naming a version beside the path fails' 1 'also names a remote source' "$dir"

dir="$(fixture theming-url)"
perl -pi -e 's|\.package\(path: "\.\./\.\./Vendor/SwiftTerm"\)|.package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.18.0")|' \
  "$dir/Packages/TerminalTheming/Package.swift"
track "$dir"
expect 'TerminalTheming back on the URL fails' 1 'Packages/TerminalTheming does not build Vendor/SwiftTerm' "$dir"

dir="$(fixture contract-other-path)"
perl -pi -e 's|\.\./\.\./Vendor/SwiftTerm|../../Vendor/SwiftTermOld|' "$dir/Packages/SwiftTermContract/Package.swift"
track "$dir"
expect 'SwiftTermContract on another copy fails' 1 'Packages/SwiftTermContract does not build Vendor/SwiftTerm' "$dir"

dir="$(fixture theming-commented-path)"
perl -pi -e 's|^( *)(\.package\(path: "\.\./\.\./Vendor/SwiftTerm"\),)|$1// $2|' "$dir/Packages/TerminalTheming/Package.swift"
track "$dir"
expect 'a commented-out path line fails' 1 'Packages/TerminalTheming does not build Vendor/SwiftTerm' "$dir"

# review-swiftterm's bypass: the path line commented out and another SwiftTerm built from a fork's URL.
dir="$(fixture theming-fork)"
perl -pi -e 's|^( *)(\.package\(path: "\.\./\.\./Vendor/SwiftTerm"\),)|$1// $2\n$1.package(url: "https://github.com/someone/SwiftTerm", exact: "1.18.1"),|' \
  "$dir/Packages/TerminalTheming/Package.swift"
track "$dir"
expect 'a commented path and a fork URL fail' 1 'Packages/TerminalTheming does not build Vendor/SwiftTerm' "$dir"

dir="$(fixture contract-fork-beside-path)"
perl -pi -e 's|^( *)(\.package\(path: "\.\./\.\./Vendor/SwiftTerm"\),)|$1$2\n$1.package(url: "https://gitlab.example.com/Someone/swiftterm.GIT", from: "1.0.0"),|' \
  "$dir/Packages/SwiftTermContract/Package.swift"
track "$dir"
expect 'a fork URL beside the path fails, in any letter case' 1 \
  'built from a SwiftTerm URL, not Vendor/SwiftTerm: Packages/SwiftTermContract/Package.swift' "$dir"

dir="$(fixture app-second-entry)"
perl -0pi -e 's|(  SwiftTerm:\n    path: \.\./Vendor/SwiftTerm\n)|$1  OtherTerm:\n    url: "https://github.com/someone/SwiftTerm.git"\n    from: 1.0.0\n|' "$dir/App/project.yml"
track "$dir"
expect 'a SwiftTerm URL in another project.yml entry fails' 1 'built from a SwiftTerm URL, not Vendor/SwiftTerm: App/project.yml' "$dir"

dir="$(fixture contract-lookalike)"
perl -pi -e 's|^( *)(\.package\(path: "\.\./\.\./Vendor/SwiftTerm"\),)|$1$2\n$1.package(url: "https://github.com/someone/SwiftTermKit", from: "1.0.0"),|' \
  "$dir/Packages/SwiftTermContract/Package.swift"
track "$dir"
expect 'a URL of a package only named like SwiftTerm passes' 0 'build Vendor/SwiftTerm' "$dir"

# review-swiftterm N1: the URL scan must not depend on how the line is laid out.
dir="$(fixture third-multiline)"
mkdir -p "$dir/Packages/NewCore"
cat > "$dir/Packages/NewCore/Package.swift" <<'MANIFEST'
let package = Package(
  name: "NewCore",
  dependencies: [
    .package(
      url: "https://github.com/migueldeicaza/SwiftTerm",
      exact: "1.18.0"
    ),
  ]
)
MANIFEST
track "$dir"
expect 'a package call split over lines fails' 1 'Packages/NewCore/Package.swift' "$dir"

dir="$(fixture url-constant)"
mkdir -p "$dir/Packages/NewCore"
cat > "$dir/Packages/NewCore/Package.swift" <<'MANIFEST'
let terminalURL = "https://github.com/someone/SwiftTerm"
let package = Package(name: "NewCore", dependencies: [.package(url: terminalURL, exact: "1.18.1")])
MANIFEST
track "$dir"
expect 'a SwiftTerm URL in a constant fails' 1 'Packages/NewCore/Package.swift' "$dir"

dir="$(fixture app-flow-comma)"
perl -0pi -e 's|(  SwiftTerm:\n    path: \.\./Vendor/SwiftTerm\n)|$1  OtherTerm: {url: "https://github.com/someone/SwiftTerm", from: "1.0.0"}\n|' "$dir/App/project.yml"
track "$dir"
expect 'a project.yml URL followed by a comma fails' 1 'built from a SwiftTerm URL, not Vendor/SwiftTerm: App/project.yml' "$dir"

dir="$(fixture app-yaml-comment)"
perl -0pi -e 's|(  SwiftTerm:\n    path: \.\./Vendor/SwiftTerm\n)|$1  OtherTerm:\n    url: https://github.com/someone/SwiftTerm # fork\n    from: 1.0.0\n|' "$dir/App/project.yml"
track "$dir"
expect 'a project.yml URL followed by a comment fails' 1 'built from a SwiftTerm URL, not Vendor/SwiftTerm: App/project.yml' "$dir"

dir="$(fixture app-ssh-url)"
perl -0pi -e 's|(  SwiftTerm:\n    path: \.\./Vendor/SwiftTerm\n)|$1  OtherTerm:\n    url: git\@github.com:someone/SwiftTerm.git\n    from: 1.0.0\n|' "$dir/App/project.yml"
track "$dir"
expect 'a git@ SwiftTerm URL fails' 1 'built from a SwiftTerm URL, not Vendor/SwiftTerm: App/project.yml' "$dir"

dir="$(fixture third-package)"
mkdir -p "$dir/Packages/NewCore"
printf '%s\n' '// let p = .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.18.0")' \
  > "$dir/Packages/NewCore/Package.swift"
track "$dir"
expect 'another package on the URL fails' 1 'Packages/NewCore/Package.swift' "$dir"

clean="$(fixture git-dir-clean)"; track "$clean"
dir="$(fixture git-dir-third-package)"
mkdir -p "$dir/Packages/NewCore"
printf '%s\n' '// .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.18.0")' \
  > "$dir/Packages/NewCore/Package.swift"
track "$dir"
cases=$((cases + 1))
set +e
out="$(GIT_DIR="$clean/.git" bash "$checker" "$dir" 2>&1)"
rc=$?
set -e
if [ "$rc" = 1 ] && printf '%s' "$out" | grep -qF 'Packages/NewCore/Package.swift'; then
  printf 'PASS: %s\n' 'a GIT_DIR in the environment does not change which index is read'
else
  printf 'FAIL: GIT_DIR in the environment (exit %s; output: %s)\n' "$rc" "$out" >&2
  failures=$((failures + 1))
fi

dir="$(fixture untracked-package)"
track "$dir"
mkdir -p "$dir/Packages/NewCore"
printf '%s\n' '// .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.18.0")' \
  > "$dir/Packages/NewCore/Package.swift"
expect 'an untracked manifest is not read' 0 'build Vendor/SwiftTerm' "$dir"

dir="$(fixture prototype)"
mkdir -p "$dir/Prototypes/Probe"
printf '%s\n' '// .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.18.0")' \
  > "$dir/Prototypes/Probe/Package.swift"
track "$dir"
expect 'a prototype on the URL passes' 0 'build Vendor/SwiftTerm' "$dir"

dir="$(fixture no-vendor)"
rm "$dir/Vendor/SwiftTerm/Package.swift"
track "$dir"
expect 'a missing vendored copy fails' 1 'Vendor/SwiftTerm/Package.swift is missing' "$dir"

if [ "$failures" -ne 0 ]; then
  printf '\ncheck-swiftterm-pin harness FAILED: %s of %s cases.\n' "$failures" "$cases" >&2
  exit 1
fi
printf '\ncheck-swiftterm-pin harness passed: %s cases.\n' "$cases"
