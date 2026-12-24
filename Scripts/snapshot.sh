#!/usr/bin/env bash
# Headless snapshots of the real Corc the Cyborg UI: renders the workspace, each Settings tab and Help to PNG
# files without putting a window on screen or taking focus. See docs/qa/snapshot-harness.md.
#
#   Scripts/snapshot.sh [--spec FILE] [--out DIR] [--app PATH | --no-build] [--keep] [--allow-other-windows]
#
#   --spec FILE   what to render (JSON; every field optional). Default: every surface, light and dark.
#   --out DIR     where the PNGs and manifest.json go: a new or empty folder, or one this script wrote
#                 before (it holds a .commandos-snapshot-out marker). Only the files the previous run
#                 listed in its manifest.json are replaced. Default: a folder per repository under
#                 /private/tmp/commandos-snapshot.
#   --app PATH    render this already-built Corc the Cyborg.app (e.g. a lane's own Debug build).
#   --no-build    reuse this repository's last build instead of building the app first.
#   --keep        keep the run folder (fixture, defaults, logs) for a look afterwards.
#   --allow-other-windows
#                 report, but do not fail on, windows other apps put on screen during the run (while
#                 someone is working at the Mac). A system prompt (Keychain, notification permission)
#                 still fails the run. Pass it only when someone is at the Mac, not by habit.
#
# The app runs as a copy with its own bundle identifier (dev.commandos.app.snapshot), its home in the run
# folder, and a clean environment, so it cannot read or write the real app's defaults, saved sessions or
# window state; the app itself refuses to start otherwise. A watcher checks from outside that none of
# its windows reaches the screen, no other process puts up a new window (a prompt), it never becomes
# the frontmost app, and it never has a file open under the real home; it also ends every process the
# run started. Exit status 0: every PNG was written and every check held (the exit codes are in the doc).
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
parent=/private/tmp/commandos-snapshot
# Per repository, so lanes in different worktrees never share a build or an output folder.
repo_key="$(printf '%s' "$repo_root" | shasum | cut -c1-10)"
derived_data="$parent/derived-data-$repo_key"
out="$parent/latest-$repo_key"
out_marker=".commandos-snapshot-out"
spec=""
built_app="$derived_data/Build/Products/Debug/Corc the Cyborg.app"
build=1
keep=0
allow_other_windows=0
snapshot_bundle_id=dev.commandos.app.snapshot
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# The app enforces the spec's timeoutSeconds (at most 900); this outer limit catches a hung launch.
outer_limit_seconds=960

while [ $# -gt 0 ]; do
  case "$1" in
    --spec) spec="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"; shift 2 ;;
    # Absolute now: the checks below run here, the writes after `cd "$repo_root"`.
    --out) case "$2" in /*) out="$2" ;; *) out="$PWD/$2" ;; esac; shift 2 ;;
    --app) built_app="$(cd "$2" && pwd)"; build=0; shift 2 ;;
    --no-build) build=0; shift ;;
    --keep) keep=1; shift ;;
    --allow-other-windows) allow_other_windows=1; shift ;;
    -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
    *) echo "snapshot.sh: unknown option $1" >&2; exit 64 ;;
  esac
done

# Never write into a folder that holds someone else's files: only a new or empty folder, or one this
# script wrote before.
if [ -d "$out" ] && [ ! -e "$out/$out_marker" ] && [ -n "$(ls -A "$out")" ]; then
  echo "snapshot.sh: $out has other files and no $out_marker marker; pass an empty or new --out folder" >&2
  exit 64
fi

mkdir -p "$parent"
cd "$repo_root"

if [ "$build" = 1 ]; then
  echo "==> Building Corc the Cyborg (Debug)"
  (cd App && xcodegen generate --quiet && xcodebuild -scheme CommandOS -configuration Debug \
    -derivedDataPath "$derived_data" -quiet build)
fi
[ -d "$built_app" ] || { echo "snapshot.sh: no build at $built_app (run without --no-build)" >&2; exit 66; }

# The outside watcher, rebuilt when its source changes.
watch_source="$repo_root/Scripts/snapshot-watch.swift"
watch_bin="$parent/snapshot-watch-$(shasum "$watch_source" | cut -c1-12)"
if [ ! -x "$watch_bin" ]; then
  echo "==> Building the screen watcher"
  # Built aside, then moved into place: several lanes may run this script at once.
  xcrun swiftc -O "$watch_source" -o "$watch_bin.$$"
  mv -f "$watch_bin.$$" "$watch_bin"
fi

run_root="$(mktemp -d "$parent/run-XXXXXX")"
snapshot_app="$run_root/CorcSnapshot.app"
app_pid=""
watch_pid=""
limit_pid=""

# Whether `pid` is one of this run's processes: its working folder is inside the run folder (a pane
# runs in a fixture project). A recycled pid belongs to someone else and fails this.
is_ours() {
  local cwd
  cwd="$(lsof -a -p "$1" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')"
  case "$cwd" in
    "$run_root"/*|"${run_root#/private}"/*) return 0 ;;
    *) return 1 ;;
  esac
}

# Session panes run in their own sessions: end any the watcher saw that outlived the app.
stop_leftovers() {
  local leftovers pid ours=""
  leftovers="$(sed -n 's/^descendants=//p' "$run_root/watch.txt" 2>/dev/null || true)"
  for pid in $leftovers; do
    if kill -0 "$pid" 2>/dev/null && is_ours "$pid"; then ours="$ours $pid"; fi
  done
  [ -n "$ours" ] || return 0
  for pid in $ours; do kill -TERM "$pid" 2>/dev/null || true; done
  sleep 1
  for pid in $ours; do kill -KILL "$pid" 2>/dev/null || true; done
}

cleanup() {
  if [ -n "$app_pid" ] && kill -0 "$app_pid" 2>/dev/null; then kill -KILL "$app_pid" 2>/dev/null || true; fi
  # An interrupted run: stop the outer limit (it would otherwise kill a pid that may be reused) and
  # the watcher, which still writes what it saw, including the processes to end.
  if [ -n "$limit_pid" ]; then kill -TERM "$limit_pid" 2>/dev/null || true; wait "$limit_pid" 2>/dev/null || true; fi
  if [ -n "$watch_pid" ]; then kill -TERM "$watch_pid" 2>/dev/null || true; wait "$watch_pid" 2>/dev/null || true; fi
  stop_leftovers
  if [ -d "$snapshot_app" ]; then "$lsregister" -u "$snapshot_app" > /dev/null 2>&1 || true; fi
  if [ "$keep" = 0 ]; then
    case "$run_root" in
      "$parent"/run-*) rm -rf "$run_root" ;;
    esac
  else
    echo "Run folder kept: $run_root"
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# An isolated copy of the app: its own bundle identifier means its own defaults domain and saved
# window state, whatever AppKit writes behind the app's back; a background-only app has no Dock icon
# and cannot become the active app.
ditto "$built_app" "$snapshot_app"
info="$snapshot_app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $snapshot_bundle_id" "$info"
/usr/libexec/PlistBuddy -c "Set :CFBundleName Corc Snapshot" "$info"
/usr/libexec/PlistBuddy -c "Delete :CFBundleDisplayName" "$info" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :CFBundleDisplayName string Corc Snapshot" "$info"
# The executable by the bundle's own word ("Corc the Cyborg" since step 6), so a build of either name runs.
app_executable="$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$info")"
/usr/libexec/PlistBuddy -c "Delete :LSBackgroundOnly" "$info" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :LSBackgroundOnly bool true" "$info"
codesign --force --deep --sign - "$snapshot_app" 2>/dev/null
mkdir -p "$run_root/home"
if [ -n "$spec" ]; then cp "$spec" "$run_root/spec.json"; fi

echo "==> Rendering (nothing will appear on screen)"
set +e
# `env` execs the app, so $! is the app itself: the watcher checks the process that owns the windows.
env -i \
  HOME="$run_root/home" CFFIXED_USER_HOME="$run_root/home" TMPDIR="$run_root/home/" \
  PATH=/usr/bin:/bin:/usr/sbin:/sbin LANG=en_US.UTF-8 \
  "$snapshot_app/Contents/MacOS/$app_executable" -ApplePersistenceIgnoreState YES \
  --commandos-snapshot "$run_root" < /dev/null > "$run_root/app.log" 2>&1 &
app_pid=$!
"$watch_bin" "$app_pid" > "$run_root/watch.txt" &
watch_pid=$!
# The outer limit. It kills only the app it was started for; its sleep ends with it.
(
  trap 'kill "$sleep_pid" 2>/dev/null; exit 0' TERM
  sleep "$outer_limit_seconds" & sleep_pid=$!
  wait "$sleep_pid"
  case "$(ps -p "$app_pid" -o command= 2>/dev/null)" in
    *"$snapshot_app"*) kill -KILL "$app_pid" 2>/dev/null ;;
  esac
) > /dev/null 2>&1 &
limit_pid=$!
wait "$app_pid"
app_status=$?
kill -TERM "$limit_pid" 2>/dev/null
wait "$limit_pid" 2>/dev/null
limit_pid=""
wait "$watch_pid"
watch_pid=""
set -e
app_pid=""

cat "$run_root/app.log"
value() { sed -n "s/^$1=//p" "$run_root/watch.txt"; }
echo "Watcher: $(grep -v -e '^descendants=' -e '^real_home_file=' -e '^real_home_system_read=' -e '^new_window=' "$run_root/watch.txt" | tr '\n' ' ')"

if [ "$(value on_screen_max)" != "0" ] || [ "$(value frontmost_polls)" != "0" ]; then
  echo "snapshot.sh: FAILED — a window reached the screen ($(value on_screen_max)) or the app was frontmost ($(value frontmost_polls) polls)" >&2
  exit 71
fi
if [ "$(value real_home_files)" != "0" ]; then
  echo "snapshot.sh: FAILED — the app had files open under the real home:" >&2
  sed -n 's/^real_home_file=/  /p' "$run_root/watch.txt" >&2
  exit 73
fi
if [ "$(value new_windows)" != "0" ]; then
  echo "New on-screen windows from other processes during the run (a prompt, or someone at the Mac):" >&2
  sed -n 's/^new_window=/  /p' "$run_root/watch.txt" >&2
  if [ "$(value prompt_windows)" != "0" ]; then
    echo "snapshot.sh: FAILED — a system prompt appeared (Keychain, notification permission or similar)" >&2
    exit 74
  fi
  if [ "$allow_other_windows" = 0 ]; then
    echo "snapshot.sh: FAILED — rerun, or pass --allow-other-windows if these are yours" >&2
    exit 74
  fi
fi
if [ "$app_status" != 0 ]; then
  echo "snapshot.sh: FAILED — the app exited with $app_status" >&2
  exit "$app_status"
fi

# Where the pictures came from, so wrong evidence can be traced.
git_dirty=false
if [ -n "$(git -C "$repo_root" status --porcelain 2>/dev/null)" ]; then git_dirty=true; fi
json_string() { printf '"%s"' "$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g')"; }
plutil -insert source -json "{\"app\": $(json_string "$built_app"), \
\"appBinarySHA1\": $(json_string "$(shasum "$built_app/Contents/MacOS/$app_executable" | cut -d' ' -f1)"), \
\"repository\": $(json_string "$repo_root"), \
\"commit\": $(json_string "$(git -C "$repo_root" rev-parse HEAD 2>/dev/null || echo unknown)"), \
\"dirty\": $git_dirty}" "$run_root/out/manifest.json"

# Replace only what the previous run in this folder wrote (its manifest lists it).
mkdir -p "$out"
if [ -f "$out/manifest.json" ]; then
  index=0
  while previous="$(plutil -extract "entries.$index.file" raw -o - "$out/manifest.json" 2>/dev/null)"; do
    case "$previous" in
      */*|.*|"") ;;
      *.png) rm -f "$out/$previous" ;;
    esac
    index=$((index + 1))
  done
  rm -f "$out/manifest.json"
fi
cp "$run_root/out/"*.png "$run_root/out/manifest.json" "$out/"
touch "$out/$out_marker"
echo "==> $(plutil -extract entries raw -o - "$out/manifest.json") PNGs in $out"
