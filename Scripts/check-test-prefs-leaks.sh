#!/usr/bin/env bash
# Fails when a test run leaves new `<Name>Tests.<UUID>.plist` files, or a new
# `com.apple.dt.xctest.tool.plist`, in ~/Library/Preferences.
#
# `UserDefaults(suiteName: "<Name>Tests.<UUID>")` leaves one such file per test: removePersistentDomain
# empties the domain, but cfprefsd keeps the file. Tests use an absolute-path suite in a temporary
# folder instead (each package's TestDefaults), which never writes to ~/Library/Preferences.
# `com.apple.dt.xctest.tool` is the `.standard` domain of the xctest that `swift test` runs, so a
# test writing `UserDefaults.standard` creates that file. Other `<Name>.<UUID>` files are not
# checked: agents' own probes make those, and they would fail the gate.
#
#   check-test-prefs-leaks.sh snapshot <file>   record the matching names now
#   check-test-prefs-leaks.sh compare <file>    fail, listing them, if new names appeared since
#
# Another gate running at the same time on older code can add names and fail this check; the
# listed names show which test classes they came from. A new xctest file gets one more note: fix the
# test, empty the domain with `defaults delete`, wait until `defaults read` shows no keys, then delete
# the file (cfprefsd writes it lazily, and a file deleted while it still holds keys is written back).
set -euo pipefail

prefs_dir="$HOME/Library/Preferences"
leak_pattern='^([A-Za-z0-9_]+Tests\.[0-9A-Fa-f-]{36}|com\.apple\.dt\.xctest\.tool)\.plist$'
xctest_domain='com.apple.dt.xctest.tool'
xctest_file="$xctest_domain.plist"

usage() {
  echo "usage: $0 snapshot|compare <file>" >&2
  exit 2
}

# Sorted for comm. grep exits 1 when nothing matches: that is the clean case, not an error.
matching_names() {
  ls -1 "$prefs_dir" | { grep -E "$leak_pattern" || [ $? -eq 1 ]; } | LC_ALL=C sort
}

[ $# -eq 2 ] || usage
mode="$1"
snapshot="$2"

case "$mode" in
  snapshot)
    matching_names >"$snapshot"
    ;;
  compare)
    [ -f "$snapshot" ] || { echo "No snapshot at $snapshot; run '$0 snapshot' before the tests." >&2; exit 2; }
    current="$(mktemp)"
    trap 'rm -f "$current"' EXIT
    matching_names >"$current"
    leaked="$(LC_ALL=C comm -13 "$snapshot" "$current")"
    if [ -n "$leaked" ]; then
      echo "Tests left $(wc -l <<<"$leaked" | tr -d ' ') new defaults file(s) in ~/Library/Preferences:" >&2
      sed 's/^/  /' <<<"$leaked" >&2
      echo "Use an absolute-path suite in a temporary folder (the package's TestDefaults), not a plain suite name or UserDefaults.standard." >&2
      if grep -qxF "$xctest_file" <<<"$leaked"; then
        echo "$xctest_file means a test wrote UserDefaults.standard. Fix that test first." >&2
        echo "Then run 'defaults delete $xctest_domain'. If it says \"not found\", the domain is already empty." >&2
        echo "Wait a few seconds, until 'defaults read $xctest_domain' shows no keys: an empty { } or \"does not exist\"." >&2
        echo "Then delete ~/Library/Preferences/$xctest_file if it is still there." >&2
        echo "cfprefsd writes the file late. A file deleted while it still holds keys comes back." >&2
      fi
      exit 1
    fi
    echo "No new test defaults files in ~/Library/Preferences."
    ;;
  *)
    usage
    ;;
esac
