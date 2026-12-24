#!/usr/bin/env bash
# Every package that builds SwiftTerm must build the one the app ships: the vendored copy in Vendor/SwiftTerm
# (its README). The app (App/project.yml) and TerminalTheming and SwiftTermContract name it by path, on a live
# (uncommented) line, and no manifest outside Prototypes/ builds any SwiftTerm from a URL (upstream's, a fork's,
# any letter case), so the screen checks, the replays and the panes all run the same, patched SwiftTerm.
#
#   check-swiftterm-pin.sh [root]   check the repository at root (default: this script's repository)
set -euo pipefail

root="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
cd "$root"
# A hook started from a linked worktree sets GIT_DIR, and GIT_DIR wins over the folder: read root's own index.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX

fail() {
  echo "SwiftTerm pin: $1" >&2
  exit 1
}

[ -f Vendor/SwiftTerm/Package.swift ] || fail "Vendor/SwiftTerm/Package.swift is missing"

# App/project.yml's `SwiftTerm:` package entry, up to the next entry at its indent.
app_entry="$(awk '/^  SwiftTerm:/ {f = 1; next} f && /^  [^ #]/ {exit} f {print}' App/project.yml)"
app_path="$(printf '%s\n' "$app_entry" | awk '$1 == "path:" {print $2}')"
[ "$app_path" = "../Vendor/SwiftTerm" ] || fail "App/project.yml's SwiftTerm is not path ../Vendor/SwiftTerm (got ${app_path:-no path})"
if printf '%s\n' "$app_entry" | grep -qE '^ +(url|exactVersion|from|branch|revision):'; then
  fail "App/project.yml's SwiftTerm also names a remote source"
fi

# The dependency line itself, alone on its line: a commented-out one does not count. A live line with a trailing
# comment does not count either: it fails closed, and that is accepted.
vendored_line='^[[:space:]]*\.package\(path: "\.\./\.\./Vendor/SwiftTerm"\),?[[:space:]]*$'
for package in SwiftTermContract TerminalTheming; do
  grep -qE "$vendored_line" "Packages/$package/Package.swift" \
    || fail "Packages/$package does not build Vendor/SwiftTerm"
done

# Any URL (a scheme's `://` or `git@`) whose last path part is SwiftTerm or SwiftTerm.git, in any letter case,
# anywhere in the file: no line shape is assumed, so a `.package(` call split over lines, a URL in a constant, a
# trailing comma or a YAML comment after it all count (review-swiftterm N1). The vendored path has no scheme, and
# a longer name (SwiftTermKit) does not match. Tracked manifests only: what ships, never a build folder's checkouts.
any_url="(://|git@)[^\"'[:space:]]*/swiftterm(\.git)?([^a-z0-9_.-]|\$)"
remote="$(git ls-files -z -- '*Package.swift' '*project.yml' ':!Prototypes/*' \
  | xargs -0 grep -liE "$any_url" || true)"
[ -z "$remote" ] || fail "built from a SwiftTerm URL, not Vendor/SwiftTerm: $(printf '%s ' $remote)"

echo "SwiftTerm pin: the app, TerminalTheming and SwiftTermContract build Vendor/SwiftTerm"
