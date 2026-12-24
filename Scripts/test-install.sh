#!/usr/bin/env bash

# Regression harness for Scripts/install.sh, with a fake xcodegen and xcodebuild first on PATH and
# its build folder, log and destination in a temporary folder. It sources install.sh and runs one
# step; rm, ditto and codesign are stand-ins that stop the run when reached, so nothing is built or
# installed. It proves:
#   1. sourcing install.sh runs no step; (1b) its build folder and log are private to this user;
#   2. a failing xcodebuild says "BUILD FAILED — see <log>", shows the log's end, and exits 1 (under
#      set -e it used to stop with no word: its output goes to the log);
#   3. a build log without "BUILD SUCCEEDED" fails the same way;
#   4. a failing xcodegen says so, exits 1, and xcodebuild never runs;
#   5. a successful build returns, having said "building Release…";
#   6. install_app runs the Debug hook check first: a built app that names a hook is NOT INSTALLED
#      before any install command runs, and a clean one goes on to ditto (the copy to staging), the first
#      of them;
#   7. a running Corc the Cyborg or CommandOS (the exact binary path in the process list) is refused, and
#      nothing changes;
#   8. a good install: staged, checked, backed up (zip of the old app, data folder, settings) BEFORE the
#      first move, swapped, stamped with the source commit, and summarized;
#   9. a failing backup stops the install with the old app intact;
#  10. a staged app with no helper, the wrong bundle id, or a failing sign or verify is NOT INSTALLED
#      with the old app intact and no backup made;
#  11. a failing copy to staging leaves the old app intact;
#  12. a failing second move puts the old app back;
#  13. the stamp reads back, with "-dirty" on a dirty tree; an app with no stamp reads
#      "unknown (no stamp)"; no app reads "not installed";
#  14. a first install (no old app, no data folder, no settings) works and says what it skipped;
#  48. the staged app is signed with the first valid Apple Development identity in the keychain (a stand-in
#      keychain, never the real one), ad hoc when there is none or COMMANDOS_SIGN_IDENTITY is "-", with the
#      override's identity when it names one, and a failing sign says codesign's error and the ways out;
#  49. while Scripts/install-freeze exists, main refuses without --rename, before any change (--installed
#      still reports); with --rename the install runs as today; with no marker it is unchanged;
#      the refusal is pinned on the real marker path, with CDPATH set, and before heal_half_swap; over this
#      install's own half swap it says the half state and the --rename line that finishes it;
#  50. (RN2) the rename: the first CommandOS -> Corc the Cyborg install runs only with --rename and replaces
#      CommandOS.app; Corc -> Corc needs no flag; either app running is refused; a run killed between the two app
#      moves is finished by the next; two data folders, a foreign or dangling link, a file and two apps stop the
#      install before any change; the rename's go-back puts back the old app, data and settings, moves the new
#      ones aside and DELETES the link (present, dangling, half moved); older backups are marked, and the
#      rename's go-back removes exactly those marks; the rehearsal: install, first start, go-back.
#
# Every world is a rename world unless it says "update": the old app is CommandOS.app with its data in
# support/CommandOS, as on the Mac at the rename install. An update world holds Corc the Cyborg.app, its data in
# support/corc-the-cyborg and the app's link at support/CommandOS, as after it. run_world passes --rename's
# IS_RENAME=1 unless a prelude says otherwise.

set -euo pipefail
# A hook started from a linked worktree sets GIT_DIR, and GIT_DIR wins over `git -C`: the world's git calls would
# commit into the checked-out branch.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
install="$repo_root/Scripts/install.sh"

work_dir="$(mktemp -d /private/tmp/test-install.XXXXXX)"
trap 'rm -rf "$work_dir"' EXIT

failures=0

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  failures=$((failures + 1))
}

# fakes <xcodegen exit> <xcodebuild exit> <xcodebuild output>: a folder of fake tools; prints its path.
# The fake xcodebuild leaves a mark when it runs.
fakes() {
  local bin
  bin="$(mktemp -d "$work_dir/case.XXXXXX")"
  printf '#!/bin/sh\necho "fake xcodegen" >&2\nexit %s\n' "$1" >"$bin/xcodegen"
  printf '#!/bin/sh\ntouch "%s/xcodebuild-ran"\nprintf "%%s\\n" "%s"\nexit %s\n' "$bin" "$3" "$2" >"$bin/xcodebuild"
  chmod +x "$bin/xcodegen" "$bin/xcodebuild"
  printf '%s\n' "$bin"
}

# run_in <bin> <script>: sources install.sh in a new bash with <bin> first on PATH and the install
# commands stood in for, then runs <script>; sets rc and out (stdout and stderr). Each stand-in that
# runs writes its name to <bin>/install-steps (install.sh hides codesign's output) and stops the run.
run_in() {
  set +e
  out="$(PATH="$1:$PATH" bash -c '
    steps="$2/install-steps"
    rm() { echo rm >>"$steps"; echo "INSTALL STEP RAN: rm"; exit 99; }
    ditto() { echo ditto >>"$steps"; echo "INSTALL STEP RAN: ditto"; exit 99; }
    codesign() { echo codesign >>"$steps"; exit 99; }
    source "$1"
    LOG="$2/build.log"
    DD="$2/dd"
    DEST="$2/Applications/Corc the Cyborg.app"
    OLD_DEST="$2/Applications/CommandOS.app"
    DATA_OLD="$2/support/CommandOS"
    DATA_NEW="$2/support/corc-the-cyborg"
    IS_RENAME=1
    eval "$3"
  ' _ "$install" "$1" "$2" 2>&1)"
  rc=$?
  set -e
}

has() { [[ "$out" == *"$1"* ]]; }

# built_app <bin> <text>: a fake Release app in <bin>'s build folder whose executable holds <text>.
built_app() {
  local macos="$1/dd/Build/Products/Release/Corc the Cyborg.app/Contents/MacOS"
  mkdir -p "$macos"
  printf '#include <stdio.h>\nint main(void) { puts("%s"); return 0; }\n' "$2" >"$1/source.c"
  xcrun clang "$1/source.c" -o "$macos/Corc the Cyborg"
}

# CASE 1: sourcing runs no step. A broken guard would run the build, which these fakes stop at once.
bin="$(fakes 1 1 "error: fake")"
run_in "$bin" 'echo sourced'
if [[ "$rc" != 0 || "$out" != "sourced" ]]; then
  fail "sourcing: expected only \"sourced\" and exit 0, got $rc: $out"
else
  printf 'PASS: sourcing install.sh runs no step\n'
fi

# CASE 1b: the build folder and its log are in a folder only this user can open, not in a shared one.
private_parent="$(bash -c 'source "$1"; [[ "${DD%/*}" == "${LOG%/*}" ]] && printf "%s" "${DD%/*}"' _ "$install")"
if [[ -z "$private_parent" || "$(stat -f '%Lp %u' "$private_parent")" != "700 $(id -u)" ]]; then
  fail "build folder: expected a folder of this user's with mode 700, got: $private_parent"
else
  printf 'PASS: the build goes to a folder only this user can open\n'
fi

# CASE 2: a failing xcodebuild is reported with the log's end.
bin="$(fakes 0 1 "error: fake compile error in Widget.swift")"
run_in "$bin" 'build_release; echo "BUILD STEP RETURNED"'
if [[ "$rc" != 1 ]]; then
  fail "failing xcodebuild: expected exit 1, got $rc: $out"
elif ! has "BUILD FAILED — see $bin/build.log" || ! has "error: fake compile error in Widget.swift"; then
  fail "failing xcodebuild: expected the message and the log's end, got: $out"
elif has "BUILD STEP RETURNED" || has "INSTALL STEP RAN"; then
  fail "failing xcodebuild: the run went on: $out"
else
  printf 'PASS: a failing xcodebuild says BUILD FAILED and shows the log\n'
fi

# CASE 3: a log without "BUILD SUCCEEDED" fails too.
bin="$(fakes 0 0 "** BUILD INTERRUPTED **")"
run_in "$bin" 'build_release; echo "BUILD STEP RETURNED"'
if [[ "$rc" != 1 ]] || ! has "BUILD FAILED — see $bin/build.log" || ! has "BUILD INTERRUPTED" || has "BUILD STEP RETURNED"; then
  fail "no BUILD SUCCEEDED: expected the message and exit 1, got $rc: $out"
else
  printf 'PASS: a log without BUILD SUCCEEDED fails\n'
fi

# CASE 4: a failing xcodegen is reported, and xcodebuild never runs.
bin="$(fakes 1 0 "** BUILD SUCCEEDED **")"
run_in "$bin" 'build_release; echo "BUILD STEP RETURNED"'
if [[ "$rc" != 1 ]] || ! has "XCODEGEN FAILED" || has "BUILD STEP RETURNED" || [[ -e "$bin/xcodebuild-ran" ]]; then
  fail "failing xcodegen: expected XCODEGEN FAILED, exit 1 and no xcodebuild, got $rc: $out"
else
  printf 'PASS: a failing xcodegen says so and stops\n'
fi

# CASE 5: a successful build returns.
bin="$(fakes 0 0 "** BUILD SUCCEEDED **")"
run_in "$bin" 'build_release; echo "BUILD STEP RETURNED"'
if [[ "$rc" != 0 ]] || ! has "building Release…" || ! has "BUILD STEP RETURNED" || has "BUILD FAILED" || has "INSTALL STEP RAN"; then
  fail "successful build: expected it to return, got $rc: $out"
else
  printf 'PASS: a successful build returns\n'
fi

# install_steps <bin>: the stand-ins that ran, in order, on one line.
install_steps() { if [[ -f "$1/install-steps" ]]; then tr '\n' ' ' <"$1/install-steps"; fi; }

# CASE 6a: a built app that names a Debug hook is not installed, and no install command runs.
bin="$(fakes 0 0 "** BUILD SUCCEEDED **")"
built_app "$bin" "SignalSimulation"
run_in "$bin" 'install_app; echo "INSTALL STEP RETURNED"'
if [[ "$rc" != 1 ]] || ! has "Contents/MacOS/Corc the Cyborg: SignalSimulation" || ! has "NOT INSTALLED: the Debug hook check failed"; then
  fail "hook in the app: expected the listing, NOT INSTALLED and exit 1, got $rc: $out"
elif [[ -n "$(install_steps "$bin")" ]] || has "INSTALL STEP RETURNED"; then
  fail "hook in the app: an install command ran: $(install_steps "$bin")"
else
  printf 'PASS: an app that names a Debug hook is not installed\n'
fi

# CASE 6b: a clean app passes the check, then reaches codesign, the first install command.
bin="$(fakes 0 0 "** BUILD SUCCEEDED **")"
built_app "$bin" "Corc"
run_in "$bin" 'install_app; echo "INSTALL STEP RETURNED"'
if [[ "$rc" != 99 ]] || ! has "no Debug hook names in the 1 Mach-O files"; then
  fail "clean app: expected the check to pass and a stand-in to stop the run, got $rc: $out"
elif [[ "$(install_steps "$bin")" != "ditto " ]]; then
  fail "clean app: expected ditto alone to run, got: $(install_steps "$bin")"
else
  printf 'PASS: a clean app is checked before any install command runs\n'
fi

# ---- Cases 7-14: the real steps, on temporary folders, with stand-in tools first on PATH. ----

# world [stamp|nostamp|none] [parent] [rename|update]: a temporary world; prints its path. Holds an old app
# (Applications/), a data folder (support/), a built app (dd/...), a git checkout (repo/) and a bin/ of stand-ins
# that log to log: ditto and mv pass through to the real tools after logging; codesign and defaults obey marker
# files (sign-fails, verify-fails, domain-empty, ditto-zip-fails, ditto-all-fails, defaults-export-fails,
# mv-stage-fails). The old app's marker file says "old"; the built app's says "new". A rename world (the default)
# has CommandOS.app and its data in support/CommandOS; an update world has Corc the Cyborg.app, its data in
# support/corc-the-cyborg and the app's relative link at support/CommandOS.
world() {
  local w old new exec kind="${3:-rename}"
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX
  local parent="$work_dir"
  if [[ -n "${2:-}" ]]; then
    parent="$work_dir/$2"
    mkdir -p "$parent"
  fi
  w="$(mktemp -d "$parent/world.XXXXXX")"
  mkdir -p "$w/bin" "$w/Applications" "$w/support"
  if [[ "$kind" == update ]]; then
    old="$w/Applications/Corc the Cyborg.app"
    exec="Corc the Cyborg"
    mkdir -p "$w/support/corc-the-cyborg"
    ln -s corc-the-cyborg "$w/support/CommandOS"
  else
    old="$w/Applications/CommandOS.app"
    exec=CommandOS
    mkdir -p "$w/support/CommandOS"
  fi
  if [[ "${1:-stamp}" != none ]]; then
    mkdir -p "$old/Contents/MacOS" "$old/Contents/Helpers" "$old/Contents/Resources"
    plutil -create xml1 "$old/Contents/Info.plist"
    plutil -insert CFBundleIdentifier -string dev.commandos.app "$old/Contents/Info.plist"
    if [[ "${1:-stamp}" == stamp ]]; then
      plutil -insert CommandOSSourceCommit -string abcdef1234567890abcdef1234567890abcdef12 "$old/Contents/Info.plist"
    fi
    printf '#!/bin/sh\n' >"$old/Contents/MacOS/$exec"
    chmod +x "$old/Contents/MacOS/$exec"
    printf '#!/bin/sh\n' >"$old/Contents/Helpers/commandos-agent"
    chmod +x "$old/Contents/Helpers/commandos-agent"
    printf 'old' >"$old/Contents/Resources/marker"
  fi
  printf 'saved sessions' >"$w/support/CommandOS/sessions.json"
  built_app "$w" "Corc"
  new="$w/dd/Build/Products/Release/Corc the Cyborg.app"
  mkdir -p "$new/Contents/Helpers" "$new/Contents/Resources"
  plutil -create xml1 "$new/Contents/Info.plist"
  plutil -insert CFBundleIdentifier -string dev.commandos.app "$new/Contents/Info.plist"
  printf '#!/bin/sh\n' >"$new/Contents/Helpers/commandos-agent"
  chmod +x "$new/Contents/Helpers/commandos-agent"
  printf 'new' >"$new/Contents/Resources/marker"
  mkdir -p "$w/repo"
  git -C "$w/repo" init -q
  printf 'x' >"$w/repo/file"
  git -C "$w/repo" add file
  git -C "$w/repo" -c user.name=t -c user.email=t@example.invalid commit -q -m first
  cat >"$w/bin/codesign" <<STANDIN
#!/bin/sh
echo "codesign \$*" >>"$w/log"
case "\$*" in
  *--verify*) [ -e "$w/verify-fails" ] && exit 1
    [ -e "$w/verify-fails-live" ] && case "\$*" in *"/Applications/CommandOS.app"|*"/Applications/Corc the Cyborg.app") exit 1 ;; esac ;;
  *--sign*) [ -e "$w/sign-fails" ] && { echo "error: test sign failure" >&2; exit 1; } ;;
esac
exit 0
STANDIN
  cat >"$w/bin/defaults" <<STANDIN
#!/bin/sh
echo "defaults \$*" >>"$w/log"
case "\$1" in
  read) [ -e "$w/domain-empty" ] && exit 1; echo "{ a = 1; }"; exit 0 ;;
  export) [ -e "$w/defaults-export-fails" ] && exit 1; for last; do :; done
    n=\$(cat "$w/exports" 2>/dev/null || echo 0); n=\$((n + 1)); echo "\$n" >"$w/exports"; echo "export-\$n" >"\$last"; exit 0 ;;
  import) [ -e "$w/defaults-import-fails" ] && exit 1; exit 0 ;;
esac
exit 0
STANDIN
  cat >"$w/bin/ditto" <<STANDIN
#!/bin/sh
echo "ditto \$*" >>"$w/log"
[ -e "$w/ditto-all-fails" ] && exit 1
[ "\$1" = "-c" ] && [ -e "$w/ditto-zip-fails" ] && exit 1
[ -e "$w/ditto-fail-on" ] && case "\$*" in *"\$(cat "$w/ditto-fail-on")"*) exit 1 ;; esac
/usr/bin/ditto "\$@" || exit \$?
# What Applications lists (hidden names left out, as the Dock and Finder do) just after each copy.
/bin/ls "$w/Applications" >>"$w/apps-seen" 2>/dev/null
exit 0
STANDIN
  cat >"$w/bin/mv" <<STANDIN
#!/bin/sh
echo "mv \$*" >>"$w/log"
for last; do :; done
[ -e "$w/mv-fail-on" ] && case "\$*" in *"\$(cat "$w/mv-fail-on")"*) exit 1 ;; esac
case "\$1" in *.new) [ -e "$w/mv-stage-fails" ] && [ "\$last" = "$w/Applications/Corc the Cyborg.app" ] && exit 1 ;; esac
exec /bin/mv "\$@"
STANDIN
  cat >"$w/bin/cp" <<STANDIN
#!/bin/sh
echo "cp \$*" >>"$w/log"
[ -e "$w/cp-fails" ] && exit 1
exec /bin/cp "\$@"
STANDIN
  cat >"$w/bin/touch" <<STANDIN
#!/bin/sh
[ -e "$w/touch-fails" ] && case "\$*" in *go-back-done*) exit 1 ;; esac
exec /usr/bin/touch "\$@"
STANDIN
  chmod +x "$w/bin/touch"
  cat >"$w/bin/ps" <<STANDIN
#!/bin/sh
echo /usr/bin/other
[ -e "$w/ps-running" ] && cat "$w/ps-running"
exit 0
STANDIN
  chmod +x "$w/bin/ps"
  # The keychain's signing identities: the lines in the world's identities file, or none. The real keychain of
  # the Mac that runs the tests never counts.
  cat >"$w/bin/security" <<STANDIN
#!/bin/sh
echo "security \$*" >>"$w/log"
if [ -e "$w/identities" ]; then cat "$w/identities"; else echo "     0 valid identities found"; fi
exit 0
STANDIN
  chmod +x "$w/bin/security"
  chmod +x "$w/bin/codesign" "$w/bin/defaults" "$w/bin/ditto" "$w/bin/mv" "$w/bin/cp"
  printf '%s\n' "$w"
}

# run_world <world> <script> [prelude]: sources install.sh, points it at the world, runs the prelude then
# the script; sets rc and out. The process list holds one unrelated process unless the prelude says otherwise.
run_world() {
  set +e
  out="$(PATH="$1/bin:$PATH" bash -c '
    unset COMMANDOS_SIGN_IDENTITY
    source "$1"
    w="$2"
    DD="$w/dd"
    LOG="$w/build.log"
    DEST="$w/Applications/Corc the Cyborg.app"
    OLD_DEST="$w/Applications/CommandOS.app"
    DATA_OLD="$w/support/CommandOS"
    DATA_NEW="$w/support/corc-the-cyborg"
    BACKUPS="$w/Backups"
    OLD_BACKUPS="$w/OldBackups"
    IS_RENAME=1
    DOMAIN=test.commandos.fake
    REPO="$w/repo"
    FREEZE_MARKER="$w/no-freeze-marker"
    running_commands() { echo /usr/bin/other; }
    eval "$3"
    eval "$4"
  ' _ "$install" "$1" "${3:-:}" "$2" 2>&1)"
  rc=$?
  set -e
}

# marker <world>: the marker of the app in Applications (Corc the Cyborg's, else CommandOS's); BOTH when both
# are there, MISSING when neither is.
marker() {
  local new="$1/Applications/Corc the Cyborg.app" old="$1/Applications/CommandOS.app"
  if [[ -e "$new" && -e "$old" ]]; then printf 'BOTH'; return; fi
  if [[ -e "$new" ]]; then cat "$new/Contents/Resources/marker" 2>/dev/null || printf 'MISSING'; return; fi
  cat "$old/Contents/Resources/marker" 2>/dev/null || printf 'MISSING'
}
# sessions <world>: the saved-sessions file through the old data name (the app's link after the move).
sessions() { cat "$1/support/CommandOS/sessions.json" 2>/dev/null || printf 'MISSING'; }
logged() { /usr/bin/grep -c "$2" "$1/log" 2>/dev/null || true; }
# moves <world>: the mv calls that are not the backup folder's final rename.
moves() { { /usr/bin/grep '^mv ' "$1/log" 2>/dev/null || true; } | { /usr/bin/grep -vc '\.partial' || true; }; }
backup_dir() { { /bin/ls -d "$1"/Backups/*/ 2>/dev/null || true; } | { /usr/bin/grep -v '\.partial' || true; } | head -n 1; }

# CASE 7 (RN2): a running app of either name (exact binary path) is refused and nothing changes, in a rename
# world and in an update world.
for running in "rename|\$OLD_DEST/Contents/MacOS/CommandOS --some-arg|CommandOS" \
  "rename|\$DEST/Contents/MacOS/Corc the Cyborg|Corc the Cyborg" \
  "update|\$DEST/Contents/MacOS/Corc the Cyborg -psn_0_1|Corc the Cyborg" \
  "update|\$OLD_DEST/Contents/MacOS/CommandOS|CommandOS"; do
  IFS='|' read -r kind line name <<<"$running"
  w="$(world stamp "" "$kind")"
  run_world "$w" 'install_app; echo "RETURNED"' "running_commands() { printf '%s\\n' /usr/bin/other \"$line\"; }"
  if [[ "$rc" != 1 ]] || ! has "NOT INSTALLED: $name is running — quit it, then run this again."; then
    fail "running $name ($kind): expected the refusal and exit 1, got $rc: $out"
  elif [[ "$(marker "$w")" != old ]] || [[ -e "$w/Applications/.Corc the Cyborg.app.new" ]] || [[ -e "$w/Backups" ]] || [[ -s "$w/log" ]]; then
    fail "running $name ($kind): something changed: marker $(marker "$w"), log: $(cat "$w/log" 2>/dev/null)"
  else
    printf 'PASS: a running %s is refused in a %s world and nothing changes\n' "$name" "$kind"
  fi
done

# CASE 7b: other processes with similar paths do not count as running.
w="$(world)"
run_world "$w" 'install_app; echo "RETURNED"' 'running_commands() { printf "%s\n" "$OLD_DEST/Contents/MacOS/CommandOS-helper" "$DEST/Contents/MacOS/Corc the Cyborg-helper" "$DEST/Contents/MacOS/Corc" "$DEST/Contents/Helpers/commandos-agent" "/other/CommandOS.app/Contents/MacOS/CommandOS" "/other/Corc the Cyborg.app/Contents/MacOS/Corc the Cyborg"; }'
if [[ "$rc" != 0 ]] || [[ "$(marker "$w")" != new ]]; then
  fail "similar paths: expected the install to go on, got $rc, marker $(marker "$w"): $out"
else
  printf 'PASS: a process with a similar path is not a running app\n'
fi

# CASE 8: a good install, over an old stamped app with a data folder and settings.
w="$(world)"
mkdir -p "$w/Applications/.Corc the Cyborg.app.new"
printf 'junk' >"$w/Applications/.Corc the Cyborg.app.new/stale"
run_world "$w" 'install_app; echo "RETURNED"'
head_sha="$(git -C "$w/repo" rev-parse HEAD)"
bdir="$(backup_dir "$w")"
first_mv="$(/usr/bin/grep -n '^mv ' "$w/log" | /usr/bin/grep -v '\.partial' | head -n 1 | cut -d: -f1)"
last_backup="$(/usr/bin/grep -n '^ditto -c\|^cp \|^defaults export' "$w/log" | tail -n 1 | cut -d: -f1)"
if [[ "$rc" != 0 ]] || ! has "RETURNED"; then
  fail "good install: expected exit 0, got $rc: $out"
elif [[ "$(marker "$w")" != new ]] || [[ -e "$w/Applications/.Corc the Cyborg.app.new" ]] || [[ -e "$w/Applications/CommandOS.app.old" ]] || [[ -e "$w/Applications/Corc the Cyborg.app/stale" ]] || [[ -e "$w/Applications/CommandOS.app" ]]; then
  fail "good install: expected the new app alone, marker $(marker "$w")"
elif [[ ! -s "$w/apps-seen" ]] || /usr/bin/grep -qv '\.app$' "$w/apps-seen"; then
  fail "good install: while the new app was copied, Applications listed more than apps: $(/usr/bin/sort -u "$w/apps-seen" 2>/dev/null | /usr/bin/tr '\n' ' ')"
elif [[ "$(plutil -extract CommandOSSourceCommit raw -o - "$w/Applications/Corc the Cyborg.app/Contents/Info.plist")" != "$head_sha" ]]; then
  fail "good install: the stamp is not $head_sha"
elif ! has "installed ${head_sha:0:8} to $w/Applications/Corc the Cyborg.app"; then
  fail "good install: expected the 'installed <sha8> to <dest>' line, got: $out"
elif [[ "$bdir" != *-abcdef12/ ]] || [[ ! -s "${bdir}CommandOS.app.zip" ]] || [[ ! -s "${bdir}data/sessions.json" ]] || [[ ! -s "${bdir}dev.commandos.app.plist" ]]; then
  fail "good install: the backup is not complete in $bdir: $(/bin/ls "$bdir" 2>&1)"
elif [[ -z "$first_mv" || -z "$last_backup" ]] || ((last_backup > first_mv)); then
  fail "good install: the backup was not complete before the first move (backup line $last_backup, move line $first_mv)"
elif ! has "backup: ${bdir%/}" || ! has "1 backup" || ! has "To go back: quit Corc the Cyborg, then run this one line"; then
  fail "good install: the summary is missing the backup path, count or way back: $out"
elif [[ "$(/usr/bin/unzip -p "${bdir}CommandOS.app.zip" CommandOS.app/Contents/Resources/marker)" != old ]]; then
  fail "good install: the zip does not hold the old app"
elif ! /usr/bin/grep -q '^ditto -c -k --norsrc --noextattr --keepParent ' "$w/log"; then
  fail "good install: the zip was not made with --norsrc --noextattr: $(/usr/bin/grep '^ditto -c' "$w/log")"
elif [[ ! -s "${bdir}GO-BACK.txt" ]] || ! has "(the same words are in ${bdir%/}/GO-BACK.txt)"; then
  fail "good install: no GO-BACK.txt in the backup"
elif ! /usr/bin/grep -qxF "  bash \"${bdir%/}/go-back.sh\"" "${bdir}GO-BACK.txt" || [[ ! -x "${bdir}go-back.sh" ]]; then
  fail "good install: GO-BACK.txt lacks the one go-back line, or go-back.sh is not executable: $(cat "${bdir}GO-BACK.txt")"
elif ! /usr/bin/grep -q 'already done' "${bdir}GO-BACK.txt" || [[ -e "${bdir}NOT-INSTALLED.txt" ]]; then
  fail "good install: GO-BACK.txt lacks the already-done sentence, or the finished install is marked NOT-INSTALLED"
elif ! /usr/bin/grep -q 'refuses it until the backup.s copy is back' "${bdir}GO-BACK.txt"; then
  fail "good install: GO-BACK.txt does not say why the data folder goes back"
elif ! /usr/bin/grep -q -- '--force --sign - ' "$w/log" || /usr/bin/grep -q -- '--deep --sign\|--force --deep' "$w/log" || ! /usr/bin/grep -q -- '--verify --deep --strict' "$w/log"; then
  fail "good install: expected a sign without --deep and a verify with --deep --strict: $(/usr/bin/grep '^codesign' "$w/log")"
elif ! has "signing ad hoc: no valid Apple Development identity in the keychain, so macOS asks its folder questions again"; then
  fail "good install: with no identity in the keychain, expected the ad hoc line: $out"
else
  printf 'PASS: a good install stages, backs up, then swaps, stamps and summarizes\n'
fi

# CASE 9: a failing backup stops the install with the old app intact.
for broken in ditto-zip-fails defaults-export-fails cp-fails; do
  w="$(world)"
  : >"$w/$broken"
  run_world "$w" 'install_app; echo "RETURNED"'
  if [[ "$rc" != 1 ]] || ! has "NOT INSTALLED: the backup failed" || has "RETURNED"; then
    fail "$broken: expected NOT INSTALLED: the backup failed and exit 1, got $rc: $out"
  elif [[ "$(marker "$w")" != old ]] || [[ "$(moves "$w")" != 0 ]] || [[ -e "$w/Applications/CommandOS.app.old" ]]; then
    fail "$broken: the old app was touched: marker $(marker "$w"), moves $(moves "$w")"
  elif [[ -e "$w/Applications/.Corc the Cyborg.app.new" ]]; then
    fail "$broken: the staged app was left behind"
  elif [[ -n "$(backup_dir "$w")" ]] || ! /bin/ls -d "$w"/Backups/*.partial >/dev/null 2>&1; then
    fail "$broken: expected only a .partial backup folder, got: $(/bin/ls "$w/Backups")"
  else
    printf 'PASS: %s stops the install with the old app intact\n' "$broken"
  fi
done

# CASE 10: a staged app that fails its check is NOT INSTALLED, old app intact, no backup made.
for broken in no-helper wrong-id verify-fails sign-fails; do
  w="$(world)"
  new="$w/dd/Build/Products/Release/Corc the Cyborg.app"
  case "$broken" in
    no-helper) rm "$new/Contents/Helpers/commandos-agent" ;;
    wrong-id) plutil -replace CFBundleIdentifier -string dev.other.app "$new/Contents/Info.plist" ;;
    verify-fails) : >"$w/verify-fails" ;;
    sign-fails) : >"$w/sign-fails" ;;
  esac
  run_world "$w" 'install_app; echo "RETURNED"'
  if [[ "$rc" != 1 ]] || ! has "NOT INSTALLED" || has "RETURNED"; then
    fail "$broken: expected NOT INSTALLED and exit 1, got $rc: $out"
  elif [[ "$(marker "$w")" != old ]] || [[ "$(moves "$w")" != 0 ]] || [[ -e "$w/Backups" ]]; then
    fail "$broken: the old app was touched or a backup was made: marker $(marker "$w")"
  elif [[ -e "$w/Applications/.Corc the Cyborg.app.new" ]]; then
    fail "$broken: the staged app was left behind"
  else
    printf 'PASS: a staged app with %s is NOT INSTALLED, old app intact\n' "$broken"
  fi
done

# CASE 11: a failing copy to staging leaves the old app intact.
w="$(world)"
: >"$w/ditto-all-fails"
run_world "$w" 'install_app; echo "RETURNED"'
if [[ "$rc" != 1 ]] || ! has "NOT INSTALLED: could not copy the app to" || has "RETURNED"; then
  fail "staging copy fails: expected NOT INSTALLED and exit 1, got $rc: $out"
elif [[ "$(marker "$w")" != old ]] || [[ "$(moves "$w")" != 0 ]]; then
  fail "staging copy fails: the old app was touched"
else
  printf 'PASS: a failing copy to staging leaves the old app intact\n'
fi

# CASE 12: a failing second move puts the old app back.
w="$(world)"
: >"$w/mv-stage-fails"
run_world "$w" 'install_app; echo "RETURNED"'
if [[ "$rc" != 1 ]] || ! has "NOT INSTALLED: could not move the new app into place" || ! has "the old app is back" || has "RETURNED"; then
  fail "second move fails: expected NOT INSTALLED, 'the old app is back' and exit 1, got $rc: $out"
elif [[ "$(marker "$w")" != old ]] || [[ -e "$w/Applications/CommandOS.app.old" ]]; then
  fail "second move fails: the old app is not back in place: marker $(marker "$w")"
else
  printf 'PASS: a failing second move puts the old app back\n'
fi

# CASE 13: the stamp reads back; "-dirty" on a dirty tree; no stamp; not installed.
w="$(world)"
printf 'dirt' >"$w/repo/untracked"
run_world "$w" 'install_app >/dev/null; main --installed'
head_sha="$(git -C "$w/repo" rev-parse HEAD)"
if [[ "$rc" != 0 || "$out" != "$head_sha-dirty" ]]; then
  fail "dirty stamp: expected $head_sha-dirty, got $rc: $out"
else
  printf 'PASS: a dirty tree stamps -dirty and --installed reads it back\n'
fi
w="$(world)"
run_world "$w" 'install_app >/dev/null; main --installed'
if [[ "$rc" != 0 || "$out" != "$(git -C "$w/repo" rev-parse HEAD)" ]]; then
  fail "clean stamp: expected the bare commit, got $rc: $out"
else
  printf 'PASS: a clean tree stamps the bare commit\n'
fi
w="$(world nostamp)"
run_world "$w" 'main --installed'
if [[ "$rc" != 0 || "$out" != "unknown (no stamp)" ]]; then
  fail "no stamp: expected 'unknown (no stamp)', got $rc: $out"
else
  printf 'PASS: an app with no stamp reads unknown (no stamp)\n'
fi
w="$(world none)"
run_world "$w" 'main --installed'
if [[ "$rc" != 0 || "$out" != "not installed" ]]; then
  fail "no app: expected 'not installed', got $rc: $out"
else
  printf 'PASS: no app reads not installed\n'
fi

# CASE 14: a first install: no old app, no data folder, no settings.
w="$(world none)"
rm -r "$w/support/CommandOS"
: >"$w/domain-empty"
run_world "$w" 'install_app; echo "RETURNED"'
if [[ "$rc" != 0 ]] || ! has "RETURNED"; then
  fail "first install: expected exit 0, got $rc: $out"
elif [[ "$(marker "$w")" != new ]] || [[ -e "$w/Backups" ]]; then
  fail "first install: expected the new app and no backup, marker $(marker "$w")"
elif ! has "no old app" || ! has "no backup step" || ! has "nothing to back up"; then
  fail "first install: expected the notes on what was skipped, got: $out"
else
  printf 'PASS: a first install works and says what it skipped\n'
fi

# CASE 14b: an old app but no data folder and no settings: the backup holds the zip and says what it skipped.
w="$(world)"
rm -r "$w/support/CommandOS"
: >"$w/domain-empty"
run_world "$w" 'install_app; echo "RETURNED"'
bdir="$(backup_dir "$w")"
if [[ "$rc" != 0 ]] || ! has "no data folder at $w/support/corc-the-cyborg or $w/support/CommandOS: not backed up" || ! has "no settings in test.commandos.fake: not backed up"; then
  fail "no data, no settings: expected the notes and exit 0, got $rc: $out"
elif [[ ! -s "${bdir}CommandOS.app.zip" ]] || [[ -e "${bdir}data" ]] || [[ -e "${bdir}dev.commandos.app.plist" ]]; then
  fail "no data, no settings: expected the zip alone in $bdir: $(/bin/ls "$bdir")"
else
  printf 'PASS: a missing data folder and settings are skipped with a note\n'
fi

# CASE 15 (S5a, S2): a half-finished swap (.old, no app) is healed first, then the install goes on; the
# healed old app is what the backup holds.
w="$(world none)"
mkdir -p "$w/Applications/CommandOS.app.old/Contents/Resources"
printf 'old' >"$w/Applications/CommandOS.app.old/Contents/Resources/marker"
plutil -create xml1 "$w/Applications/CommandOS.app.old/Contents/Info.plist"
run_world "$w" 'install_app; echo "RETURNED"'
bdir="$(backup_dir "$w")"
if [[ "$rc" != 0 ]] || ! has "an earlier run stopped half way; the old app is back at"; then
  fail "half swap: expected the heal note and exit 0, got $rc: $out"
elif [[ "$(marker "$w")" != new ]] || [[ -e "$w/Applications/CommandOS.app.old" ]]; then
  fail "half swap: expected the new app and no .old, marker $(marker "$w")"
elif [[ "$(/usr/bin/unzip -p "${bdir}CommandOS.app.zip" CommandOS.app/Contents/Resources/marker 2>&1)" != old ]]; then
  fail "half swap: the backup does not hold the healed old app"
else
  printf 'PASS: a half-finished swap is healed, then backed up and replaced\n'
fi

# CASE 15b (S2): main heals before the build: a build that fails still leaves the old app in place.
w="$(world none)"
mkdir -p "$w/Applications/CommandOS.app.old/Contents/Resources"
printf 'old' >"$w/Applications/CommandOS.app.old/Contents/Resources/marker"
printf '#!/bin/sh\nexit 0\n' >"$w/bin/xcodegen"
printf '#!/bin/sh\necho "error: fake"\nexit 1\n' >"$w/bin/xcodebuild"
chmod +x "$w/bin/xcodegen" "$w/bin/xcodebuild"
run_world "$w" 'main --rename'
if [[ "$rc" != 1 ]] || ! has "BUILD FAILED" || [[ "$(marker "$w")" != old ]] || [[ -e "$w/Applications/CommandOS.app.old" ]]; then
  fail "heal before build: expected BUILD FAILED with the old app back, got $rc, marker $(marker "$w"): $out"
else
  printf 'PASS: main heals a half-finished swap before the build\n'
fi

# CASE 16 (S5b): a stale .old beside a real app is removed and the install goes on.
w="$(world)"
mkdir -p "$w/Applications/CommandOS.app.old"
printf 'stale' >"$w/Applications/CommandOS.app.old/stale"
run_world "$w" 'install_app; echo "RETURNED"'
if [[ "$rc" != 0 ]] || [[ "$(marker "$w")" != new ]] || [[ -e "$w/Applications/CommandOS.app.old" ]]; then
  fail "stale .old: expected the install to finish with no .old, got $rc, marker $(marker "$w"): $out"
else
  printf 'PASS: a stale .old beside the app is removed\n'
fi

# CASE 16b (S5b): with a stale .old a failing second move still puts the OLD APP itself back (not a folder
# holding it).
w="$(world)"
mkdir -p "$w/Applications/CommandOS.app.old"
printf 'stale' >"$w/Applications/CommandOS.app.old/stale"
: >"$w/mv-stage-fails"
run_world "$w" 'install_app; echo "RETURNED"'
if [[ "$rc" != 1 ]] || [[ "$(marker "$w")" != old ]]; then
  fail "stale .old and a failing move: the old app is not back in place, got $rc, marker $(marker "$w"): $out"
else
  printf 'PASS: a stale .old does not break the undo of a failed move\n'
fi

# CASE 17 (S5d): an old app with NO stamp (the owner's real case) is still backed up, "-unknown".
w="$(world nostamp)"
run_world "$w" 'install_app; echo "RETURNED"'
bdir="$(backup_dir "$w")"
if [[ "$rc" != 0 ]] || [[ "$bdir" != *-unknown/ ]] || [[ ! -s "${bdir}CommandOS.app.zip" ]] || [[ ! -s "${bdir}data/sessions.json" ]] || [[ ! -s "${bdir}dev.commandos.app.plist" ]]; then
  fail "unstamped old app: expected a complete -unknown backup, got $rc, $bdir: $out"
else
  printf 'PASS: an unstamped old app is backed up as -unknown\n'
fi

# CASE 18 (S3): a leftover socket in the data folder does not block the backup and is not copied.
w="$(world)"
mkdir -p "$w/support/CommandOS/run"
python3 -I -c 'import socket,sys; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' "$w/support/CommandOS/run/agent.sock"
run_world "$w" 'install_app; echo "RETURNED"'
bdir="$(backup_dir "$w")"
if [[ "$rc" != 0 ]] || [[ "$(marker "$w")" != new ]] || [[ ! -s "${bdir}data/sessions.json" ]]; then
  fail "socket in data: expected a finished install and backup, got $rc: $out"
else
  printf 'PASS: a socket in the data folder does not block the backup\n'
fi

# CASE 19 (L1): the summary keeps "-dirty".
w="$(world)"
printf 'dirt' >"$w/repo/untracked"
run_world "$w" 'install_app'
head_sha="$(git -C "$w/repo" rev-parse HEAD)"
if ! has "installed ${head_sha:0:8}-dirty to"; then
  fail "dirty summary: expected 'installed ${head_sha:0:8}-dirty to', got: $out"
else
  printf 'PASS: the summary keeps -dirty\n'
fi

# CASE 20 (L2): no old app but a data folder and settings: both are backed up ("-unknown").
w="$(world none)"
run_world "$w" 'install_app; echo "RETURNED"'
bdir="$(backup_dir "$w")"
if [[ "$rc" != 0 ]] || [[ "$bdir" != *-unknown/ ]] || [[ ! -s "${bdir}data/sessions.json" ]] || [[ ! -s "${bdir}dev.commandos.app.plist" ]] || [[ -e "${bdir}CommandOS.app.zip" ]]; then
  fail "no old app, data present: expected data and settings in an -unknown backup, got $rc, $bdir: $out"
else
  printf 'PASS: data and settings are backed up when there is no old app\n'
fi

# CASE 21 (L3): an empty process list stops the install; so does an app that starts after staging.
w="$(world)"
run_world "$w" 'install_app; echo "RETURNED"' 'running_commands() { :; }'
if [[ "$rc" != 1 ]] || ! has "NOT INSTALLED: the process list is empty" || [[ "$(marker "$w")" != old ]] || [[ -s "$w/log" ]]; then
  fail "empty process list: expected NOT INSTALLED and nothing changed, got $rc: $out"
else
  printf 'PASS: an empty process list stops the install\n'
fi
w="$(world)"
run_world "$w" 'install_app; echo "RETURNED"' 'running_commands() { local n; n="$(cat "$w/n" 2>/dev/null || echo 0)"; echo $((n + 1)) >"$w/n"; if ((n >= 1)); then echo "$OLD_DEST/Contents/MacOS/CommandOS"; else echo /usr/bin/other; fi; }'
if [[ "$rc" != 1 ]] || ! has "NOT INSTALLED: CommandOS is running" || [[ "$(marker "$w")" != old ]] || [[ -e "$w/Applications/.Corc the Cyborg.app.new" ]] || [[ "$(moves "$w")" != 0 ]]; then
  fail "starts before the swap: expected a refusal with the old app intact, got $rc, marker $(marker "$w"): $out"
else
  printf 'PASS: the app started before the swap stops the install\n'
fi

# CASE 22 (L5): a failing move with no old app does not say "the old app is back".
w="$(world none)"
rm -r "$w/support/CommandOS"
: >"$w/domain-empty"
printf '#!/bin/sh\nexit 1\n' >"$w/bin/mv"
run_world "$w" 'install_app; echo "RETURNED"'
if [[ "$rc" != 1 ]] || ! has "NOT INSTALLED: could not move the new app into place" || has "old app is back"; then
  fail "first-install move fails: expected the plain message, got $rc: $out"
else
  printf 'PASS: a failing first install does not claim an old app is back\n'
fi

# CASE 23 (S6): an unknown argument prints the usage, exits 2, and builds nothing.
for arg in --instaled --help --dry-run; do
  w="$(world)"
  printf '#!/bin/sh\ntouch "%s/xcodegen-ran"\n' "$w" >"$w/bin/xcodegen"
  chmod +x "$w/bin/xcodegen"
  run_world "$w" "main $arg"
  if [[ "$rc" != 2 ]] || ! has "usage: install.sh [--installed]" || [[ -e "$w/xcodegen-ran" ]] || [[ "$(marker "$w")" != old ]]; then
    fail "argument $arg: expected usage and exit 2 with nothing built, got $rc: $out"
  else
    printf 'PASS: the argument %s prints the usage and builds nothing\n' "$arg"
  fi
done

# CASE 24 (S4): the commit is taken before the build; a checkout that moves during the build stops the
# install, and one that does not is stamped with the commit it built from.
w="$(world)"
printf '#!/bin/sh\nexit 0\n' >"$w/bin/xcodegen"
printf '#!/bin/sh\necho "** BUILD SUCCEEDED **"\ngit -C "%s/repo" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m moved\n' "$w" >"$w/bin/xcodebuild"
chmod +x "$w/bin/xcodegen" "$w/bin/xcodebuild"
run_world "$w" 'main --rename'
if [[ "$rc" != 1 ]] || ! has "NOT INSTALLED: the checkout changed while the build ran" || [[ "$(marker "$w")" != old ]]; then
  fail "checkout moves in the build: expected NOT INSTALLED, got $rc, marker $(marker "$w"): $out"
else
  printf 'PASS: a checkout that moves during the build stops the install\n'
fi
w="$(world)"
printf '#!/bin/sh\nexit 0\n' >"$w/bin/xcodegen"
printf '#!/bin/sh\necho "** BUILD SUCCEEDED **"\n' >"$w/bin/xcodebuild"
chmod +x "$w/bin/xcodegen" "$w/bin/xcodebuild"
run_world "$w" 'main --rename'
if [[ "$rc" != 0 ]] || [[ "$(marker "$w")" != new ]] || ! has "installed $(git -C "$w/repo" rev-parse HEAD | cut -c1-8) to"; then
  fail "main end to end: expected an install of the built commit, got $rc: $out"
else
  printf 'PASS: main builds, installs and stamps the commit it took first\n'
fi

# CASE 49 (F0): the freeze marker. While it exists, main refuses without --rename, before any change.
# run_world points FREEZE_MARKER at a file that does not exist; these cases create it.
freeze_world() {
  local w
  w="$(world stamp "" "${1:-rename}")"
  printf '#!/bin/sh\ntouch "%s/xcodegen-ran"\nexit 0\n' "$w" >"$w/bin/xcodegen"
  printf '#!/bin/sh\necho "** BUILD SUCCEEDED **"\n' >"$w/bin/xcodebuild"
  chmod +x "$w/bin/xcodegen" "$w/bin/xcodebuild"
  printf '%s\n' "$w"
}

w="$(freeze_world)"
run_world "$w" 'main' 'FREEZE_MARKER="$w/freeze"; : >"$FREEZE_MARKER"'
if [[ "$rc" != 1 ]] || ! has "NOT INSTALLED: Step 6 is being built on main. Install from release/commandos, or wait for the rename install."; then
  fail "freeze, no flag: expected the refusal and exit 1, got $rc: $out"
elif [[ "$(marker "$w")" != old ]] || [[ -e "$w/xcodegen-ran" ]] || [[ -e "$w/Applications/.Corc the Cyborg.app.new" ]] || [[ -e "$w/Backups" ]]; then
  fail "freeze, no flag: something changed: marker $(marker "$w")"
else
  printf 'PASS: with the freeze marker, install.sh refuses without --rename and changes nothing\n'
fi

w="$(freeze_world)"
run_world "$w" 'main --rename' 'FREEZE_MARKER="$w/freeze"; : >"$FREEZE_MARKER"'
if [[ "$rc" != 0 ]] || [[ "$(marker "$w")" != new ]] || has "Step 6 is being built"; then
  fail "freeze, --rename: expected the install to run as today, got $rc, marker $(marker "$w"): $out"
else
  printf 'PASS: with the freeze marker, --rename runs the install as today\n'
fi

w="$(freeze_world update)"
run_world "$w" 'main'
if [[ "$rc" != 0 ]] || [[ "$(marker "$w")" != new ]] || has "Step 6 is being built"; then
  fail "no marker: expected the install to run as today, got $rc, marker $(marker "$w"): $out"
else
  printf 'PASS: with no freeze marker, an update install runs as before, with no flag\n'
fi

w="$(freeze_world)"
run_world "$w" 'main --installed' 'FREEZE_MARKER="$w/freeze"; : >"$FREEZE_MARKER"'
if [[ "$rc" != 0 ]] || has "Step 6 is being built"; then
  fail "freeze, --installed: the read-only report was refused: $rc: $out"
else
  printf 'PASS: with the freeze marker, --installed still reports\n'
fi

# CASE 49b (F0, S1 + L1): the REAL marker path. A copy of install.sh in <w>/Scripts, with Scripts/install-freeze
# beside it and no FREEZE_MARKER override, refuses; so does a run with CDPATH set (an exported CDPATH made
# SCRIPTS two lines). While the marker is tracked, a sourced install.sh points at <repo root>/Scripts/install-freeze.
w="$(freeze_world)"
mkdir -p "$w/Scripts"
cp "$install" "$w/Scripts/install.sh"
: >"$w/Scripts/install-freeze"
set +e
out="$(PATH="$w/bin:$PATH" bash "$w/Scripts/install.sh" 2>&1)"; rc=$?
set -e
if [[ "$rc" != 1 ]] || ! has "NOT INSTALLED: Step 6 is being built on main." || [[ -e "$w/xcodegen-ran" ]]; then
  fail "real marker path: expected the refusal, got $rc: $out"
else
  printf 'PASS: the real Scripts/install-freeze beside install.sh refuses, with no override\n'
fi
set +e
out="$(cd "$w" && CDPATH="$w" PATH="$w/bin:$PATH" bash Scripts/install.sh 2>&1)"; rc=$?
set -e
if [[ "$rc" != 1 ]] || ! has "NOT INSTALLED: Step 6 is being built on main." || [[ -e "$w/xcodegen-ran" ]]; then
  fail "CDPATH set: expected the refusal, got $rc: $out"
else
  printf 'PASS: the freeze refuses with CDPATH set\n'
fi
if [[ -e "$repo_root/Scripts/install-freeze" ]]; then
  got="$(bash -c 'source "$1"; printf "%s" "$FREEZE_MARKER"' _ "$install")"
  if [[ "$got" != "$repo_root/Scripts/install-freeze" ]]; then
    fail "sourced FREEZE_MARKER is \"$got\", not $repo_root/Scripts/install-freeze"
  else
    printf 'PASS: a sourced install.sh points FREEZE_MARKER at Scripts/install-freeze\n'
  fi
fi

# CASE 49c (F0, S2): the refusal comes before heal_half_swap. A left-over $DEST.old with no $DEST stays as it is.
w="$(freeze_world)"
run_world "$w" 'main' 'FREEZE_MARKER="$w/freeze"; : >"$FREEZE_MARKER"; mv "$OLD_DEST" "$OLD_DEST.old"'
if [[ "$rc" != 1 ]] || ! has "NOT INSTALLED: Step 6 is being built on main."; then
  fail "freeze before heal: expected the refusal, got $rc: $out"
elif [[ -e "$w/Applications/CommandOS.app" ]] || [[ ! -e "$w/Applications/CommandOS.app.old" ]] || has "an earlier run stopped half way"; then
  fail "freeze before heal: the half swap was healed before the refusal: $out"
else
  printf 'PASS: the freeze refuses before a half swap is healed\n'
fi

# CASE 49d (review-rn2 L7): a rename killed between its two app moves (CommandOS.app.old, this install's staged
# .Corc the Cyborg.app.new, no app in Applications), then a run WITHOUT --rename under the freeze: the refusal says
# the half state first, with the exact line that finishes it, and changes nothing. That line finishes the install.
w="$(freeze_world)"
run_world "$w" 'main' 'FREEZE_MARKER="$w/freeze"; : >"$FREEZE_MARKER"; mv "$OLD_DEST" "$OLD_DEST.old"; mkdir -p "$(stage_path)"'
half="NOT INSTALLED: an earlier run of this install stopped half way: no app is in Applications, and $w/Applications/CommandOS.app.old is left. Run it again with --rename to finish it: bash \"$repo_root/Scripts/install.sh\" --rename"
if [[ "$rc" != 1 ]] || [[ "$out" != "$half" ]]; then
  fail "freeze over a half swap: expected only the half state and the rerun line, got $rc: $out"
elif [[ -e "$w/Applications/CommandOS.app" ]] || [[ ! -e "$w/Applications/CommandOS.app.old" ]] \
  || [[ ! -e "$w/Applications/.Corc the Cyborg.app.new" ]] || [[ -e "$w/xcodegen-ran" ]] || [[ -e "$w/Backups" ]]; then
  fail "freeze over a half swap: something changed before the refusal: $(/bin/ls "$w/Applications")"
else
  run_world "$w" 'main --rename; echo "RETURNED"' 'FREEZE_MARKER="$w/freeze"; : >"$FREEZE_MARKER"'
  if [[ "$rc" != 0 ]] || [[ "$(marker "$w")" != new ]] || [[ -e "$w/Applications/CommandOS.app.old" ]]; then
    fail "freeze over a half swap: the rerun line did not finish the install, got $rc, marker $(marker "$w"): $out"
  else
    printf 'PASS: the freeze over a half swap says the half state and the line that finishes it, which does\n'
  fi
fi

# runback <backup folder>: runs the backup's go-back.sh, as the printed line does.
RUNBACK='runback() { bash "$1/go-back.sh"; }'

# CASE 25 (N1): three installs, each followed by its own go-back, leave the old app whole and the data back.
w="$(world)"
run_world "$w" '
  for round in 1 2 3; do
    install_app >/dev/null || { echo "INSTALL ROUND $round FAILED"; exit 1; }
    echo "session-$round" >"$DATA/sessions.json"
    runback "$BACKUP_DIR" >/dev/null || { echo "GO-BACK ROUND $round FAILED"; exit 1; }
    [[ "$(cat "$OLD_DEST/Contents/Resources/marker")" == old && ! -e "$OLD_DEST/CommandOS.app" && ! -e "$OLD_DEST/Contents/Resources/CommandOS.app" && ! -e "$DEST" ]] || { echo "APP NOT OLD AFTER ROUND $round"; exit 1; }
    [[ "$(cat "$DATA/sessions.json")" == "saved sessions" ]] || { echo "DATA NOT BACK AFTER ROUND $round"; exit 1; }
    echo "round $round ok"
  done' "$RUNBACK"
if [[ "$rc" != 0 ]] || ! has "round 3 ok"; then
  fail "three installs and go-backs: expected three clean rounds, got $rc: $out"
else
  printf 'PASS: the go-back of three installs in a row restores the old app and data each time\n'
fi

# CASE 26 (N1): one backup's go-back run three times, a session saved in between: runs 2 and 3 say "already
# done" and change nothing.
w="$(world)"
run_world "$w" '
  install_app >/dev/null || exit 1
  bash "$BACKUP_DIR/go-back.sh" | tail -1 || exit 1
  echo "session-after-1" >"$DATA/sessions.json"
  bash "$BACKUP_DIR/go-back.sh"; echo "second run rc $?"
  [[ "$(cat "$DATA/sessions.json")" == "session-after-1" ]] || { echo "SESSION LOST"; exit 1; }
  echo "session-after-2" >"$DATA/sessions.json"
  bash "$BACKUP_DIR/go-back.sh"; echo "third run rc $?"
  [[ "$(cat "$DATA/sessions.json")" == "session-after-2" ]] || { echo "SESSION LOST"; exit 1; }
  [[ "$(cat "$OLD_DEST/Contents/Resources/marker")" == old && ! -e "$DEST" ]] || { echo "APP CHANGED"; exit 1; }
  [[ "$(cat "$BACKUP_DIR/newer-data/sessions.json")" == "saved sessions" ]] || { echo "ASIDE COPY CHANGED"; exit 1; }
  [[ "$(cat "$BACKUP_DIR/newer-Corc the Cyborg.app-aside/Contents/Resources/marker")" == new ]] || { echo "ASIDE APP CHANGED"; exit 1; }
  echo "kept"' ""
if [[ "$rc" != 0 ]] || ! has "the old app, data and settings are back" || ! has "already done" || ! has "second run rc 0" || ! has "third run rc 0" || ! has "kept" || has "SESSION LOST"; then
  fail "go-back three times: expected 'already done' and nothing lost, got $rc: $out"
else
  printf 'PASS: the same go-back run three times says already done and loses nothing\n'
fi

# CASE 34: go-back.sh refuses while CommandOS runs, and for a backup marked NOT-INSTALLED; nothing changes.
w="$(world)"
run_world "$w" 'install_app >/dev/null; echo "$BACKUP_DIR" >"$w/bdir"'
b="$(cat "$w/bdir")"
printf '%s\n' "$w/Applications/Corc the Cyborg.app/Contents/MacOS/Corc the Cyborg --x" >"$w/ps-running"
set +e; out="$(PATH="$w/bin:$PATH" bash "$b/go-back.sh" 2>&1)"; rc=$?; set -e
rm "${w:?}/ps-running"
if [[ "$rc" != 1 ]] || ! has "stopped: Corc the Cyborg is running — quit Corc the Cyborg, then run this again" || has "run this again — run this again" || [[ "$(marker "$w")" != new ]] || [[ -e "$b/newer-Corc the Cyborg.app-aside" ]]; then
  fail "go-back with Corc the Cyborg running: expected a stop and no change, got $rc: $out"
else
  printf 'PASS: go-back.sh refuses while Corc the Cyborg runs\n'
fi
: >"$b/NOT-INSTALLED.txt"
set +e; out="$(PATH="$w/bin:$PATH" bash "$b/go-back.sh" 2>&1)"; rc=$?; set -e
if [[ "$rc" != 1 ]] || ! has "this backup belongs to an install that did not happen — do not use it. Nothing was changed." || has "run this again" || [[ "$(marker "$w")" != new ]]; then
  fail "go-back of a NOT-INSTALLED backup: expected a stop, got $rc: $out"
else
  printf 'PASS: go-back.sh refuses a backup marked NOT-INSTALLED\n'
fi

# CASE 35: the unpacked old app is checked before the live app is touched.
w="$(world)"
run_world "$w" 'install_app >/dev/null; echo "$BACKUP_DIR" >"$w/bdir"'
b="$(cat "$w/bdir")"
: >"$w/verify-fails"
set +e; out="$(PATH="$w/bin:$PATH" bash "$b/go-back.sh" 2>&1)"; rc=$?; set -e
if [[ "$rc" != 1 ]] || ! has "stopped: the unpacked old app fails codesign --verify, so it will not be put back" || has "run this again" || [[ "$(marker "$w")" != new ]] || [[ -e "$b/newer-Corc the Cyborg.app-aside" ]]; then
  fail "go-back with a bad unpacked app: expected a stop before any move, got $rc: $out"
else
  printf 'PASS: go-back.sh checks the unpacked old app before touching the live app\n'
fi

# CASE 36: a stale partial stage in the backup folder is cleared, not unpacked over.
w="$(world)"
run_world "$w" 'install_app >/dev/null; echo "$BACKUP_DIR" >"$w/bdir"'
b="$(cat "$w/bdir")"
mkdir -p "$b/old-app/CommandOS.app" "$b/old-data"
printf 'x' >"$b/old-app/CommandOS.app/stale"
printf 'x' >"$b/old-data/stale"
set +e; out="$(PATH="$w/bin:$PATH" bash "$b/go-back.sh" 2>&1)"; rc=$?; set -e
if [[ "$rc" != 0 ]] || [[ -e "$w/Applications/CommandOS.app/stale" ]] || [[ -e "$w/support/CommandOS/stale" ]]; then
  fail "go-back with stale stages: expected them cleared, got $rc: $out"
else
  printf 'PASS: go-back.sh clears a stale partial stage first\n'
fi

# CASES 37a-f: a go-back CUT at each step stops with "run this again", and one more run ends whole.
# name | marker file | content
cuts='unzip-fails|ditto-fail-on|-x -k
move-aside-fails|mv-fail-on|newer-Corc the Cyborg.app
move-into-place-fails|mv-fail-on|old-app/CommandOS.app
data-staging-fails|ditto-fail-on|old-data
data-into-place-fails|mv-fail-on|old-data
settings-import-fails|defaults-import-fails|x'
while IFS='|' read -r cut_name cut_file cut_text; do
  w="$(world)"
  run_world "$w" 'install_app >/dev/null; echo "$BACKUP_DIR" >"$w/bdir"'
  b="$(cat "$w/bdir")"
  printf '%s' "$cut_text" >"$w/$cut_file"
  set +e; out1="$(PATH="$w/bin:$PATH" bash "$b/go-back.sh" 2>&1)"; rc1=$?; set -e
  first_export="$(cat "$b/newer-settings.plist" 2>/dev/null || true)"
  rm "${w:?}/${cut_file:?}"
  set +e; out="$(PATH="$w/bin:$PATH" bash "$b/go-back.sh" 2>&1)"; rc=$?; set -e
  if [[ "$rc1" != 1 ]] || [[ "$out1" != *"stopped: "*"run this again"* ]]; then
    fail "cut $cut_name: the cut run should stop with 'run this again', got $rc1: $out1"
  elif [[ "$rc" != 0 ]] || [[ "$out" != *"the old app, data and settings are back"* ]]; then
    fail "cut $cut_name: one more run should end whole, got $rc: $out"
  elif [[ "$(marker "$w")" != old ]] || [[ "$(sessions "$w")" != "saved sessions" ]]     || [[ "$(logged "$w" '^defaults import')" -lt 1 ]] || [[ ! -e "$b/go-back-done" ]] || [[ ! -e "$b/settings-back" ]]; then
    fail "cut $cut_name: after the second run: marker $(marker "$w"), data $(sessions "$w")"
  elif [[ -n "$first_export" && "$(cat "$b/newer-settings.plist")" != "$first_export" ]]; then
    fail "cut $cut_name: the newer settings were exported a second time over the first export"
  else
    printf 'PASS: a go-back cut at %s is finished by one more run\n' "$cut_name"
  fi
done <<<"$cuts"

# CASE 38 (G1): with GIT_DIR in the environment the world's git calls do not touch that repository.
gd="$work_dir/gitdir-probe"
mkdir -p "$gd"
git -C "$gd" init -q
printf 'seed' >"$gd/seed"
git -C "$gd" add seed
git -C "$gd" -c user.name=t -c user.email=t@example.invalid commit -q -m seed
before="$(git -C "$gd" rev-parse HEAD)"
( export GIT_DIR="$gd/.git"; world >/dev/null )
after="$(git -C "$gd" rev-parse HEAD)"
dirty="$(git -C "$gd" status --porcelain)"
if [[ "$before" != "$after" || -n "$dirty" ]]; then
  fail "GIT_DIR set: the probe repository changed (HEAD $before -> $after, status: $dirty)"
else
  printf 'PASS: a GIT_DIR in the environment does not reach the world'"'"'s git calls\n'
fi

# CASE 39 (N8): an inherited BACKUP_DIR is never used: a refusal writes no NOT-INSTALLED.txt there.
w="$(world)"
mkdir -p "$w/inherited"
set +e
out="$(BACKUP_DIR="$w/inherited" PATH="$w/bin:$PATH" bash -c '
  source "$1"
  OLD_DEST="$2/Applications/CommandOS.app"
  running_commands() { printf "%s\n" "$OLD_DEST/Contents/MacOS/CommandOS"; }
  check_not_running' _ "$install" "$w" 2>&1)"
rc=$?
set -e
if [[ "$rc" != 1 ]] || [[ -e "$w/inherited/NOT-INSTALLED.txt" ]]; then
  fail "inherited BACKUP_DIR: a marker was written into it ($rc): $out"
else
  printf 'PASS: an inherited BACKUP_DIR is ignored\n'
fi

# CASE 27 (N2 X1): with the app in place, no heal runs and the backup holds no .old inside the app.
w="$(world)"
mkdir -p "$w/Applications/CommandOS.app.old"
printf 'stale' >"$w/Applications/CommandOS.app.old/stale"
run_world "$w" 'install_app; echo "RETURNED"'
bdir="$(backup_dir "$w")"
if has "an earlier run stopped half way" || /usr/bin/unzip -l "${bdir}CommandOS.app.zip" | /usr/bin/grep -q 'CommandOS.app.old'; then
  fail "heal with the app in place: a heal ran, or the backup holds an .old: $out"
else
  printf 'PASS: no heal runs while the app is in place\n'
fi

# CASE 28 (N2 X2): main stops on a running app BEFORE xcodegen runs.
w="$(world)"
printf '#!/bin/sh\ntouch "%s/xcodegen-ran"\n' "$w" >"$w/bin/xcodegen"
chmod +x "$w/bin/xcodegen"
run_world "$w" 'main --rename' 'running_commands() { printf "%s\n" "$OLD_DEST/Contents/MacOS/CommandOS"; }'
if [[ "$rc" != 1 ]] || ! has "NOT INSTALLED: CommandOS is running" || [[ -e "$w/xcodegen-ran" ]]; then
  fail "main with a running app: expected a refusal before the build, got $rc: $out"
else
  printf 'PASS: main refuses a running app before the build starts\n'
fi

# CASE 29 (N2 X8): a process listing that prints a line and returns 1 stops the install.
w="$(world)"
run_world "$w" 'install_app; echo "RETURNED"' 'running_commands() { echo /usr/bin/other; return 1; }'
if [[ "$rc" != 1 ]] || ! has "could not read the process list" || [[ "$(marker "$w")" != old ]]; then
  fail "failing ps: expected NOT INSTALLED, got $rc: $out"
else
  printf 'PASS: a failing process listing stops the install\n'
fi

# CASE 30 (N2 X9): .partial folders are not counted, after a failing copy and after a good run.
w="$(world)"
: >"$w/cp-fails"
run_world "$w" 'install_app'
rm "$w/cp-fails"
run_world "$w" 'install_app'
if [[ "$rc" != 0 ]] || ! has "(1 backup(s) in "; then
  fail "count after a failed and a good run: expected 1 backup(s), got $rc: $out"
else
  printf 'PASS: a .partial folder is not counted as a backup\n'
fi

# CASE 31 (N4): a backup whose install did not finish is marked NOT-INSTALLED.txt.
w="$(world)"
run_world "$w" 'install_app' 'running_commands() { local n; n="$(cat "$w/n" 2>/dev/null || echo 0)"; echo $((n + 1)) >"$w/n"; if ((n >= 1)); then echo "$OLD_DEST/Contents/MacOS/CommandOS"; else echo /usr/bin/other; fi; }'
bdir="$(backup_dir "$w")"
if [[ "$rc" != 1 ]] || [[ ! -s "${bdir}NOT-INSTALLED.txt" ]] || ! /usr/bin/grep -q 'did not finish' "${bdir}NOT-INSTALLED.txt"; then
  fail "stopped after the backup: expected NOT-INSTALLED.txt in $bdir, got $rc: $out"
else
  printf 'PASS: a backup whose install stopped is marked NOT-INSTALLED.txt\n'
fi

# CASE 32 (N6): no data folder, no "put the data folder back" sentence; a half-swap says so in --installed.
w="$(world)"
rm -r "$w/support/CommandOS"
run_world "$w" 'install_app'
if [[ "$rc" != 0 ]] || has "The data folder goes back too"; then
  fail "no data folder: expected no data sentence, got $rc: $out"
else
  printf 'PASS: the data sentence is printed only when a data folder was backed up\n'
fi
w="$(world none)"
mkdir -p "$w/Applications/CommandOS.app.old"
run_world "$w" 'main --installed'
if [[ "$out" != "not installed — an earlier run stopped half way; run the install again" ]]; then
  fail "half-swap --installed: got: $out"
else
  printf 'PASS: --installed names a half-finished swap\n'
fi

# CASE 33 (N5): swap_in alone, with only .old and a staged app: it stops and keeps .old (the old app).
w="$(world none)"
mkdir -p "$w/Applications/CommandOS.app.old/Contents/Resources" "$w/Applications/.Corc the Cyborg.app.new"
printf 'old' >"$w/Applications/CommandOS.app.old/Contents/Resources/marker"
run_world "$w" 'swap_in; echo "RETURNED"'
if [[ "$rc" != 1 ]] || ! has "run the install again" || [[ ! -e "$w/Applications/CommandOS.app.old/Contents/Resources/marker" ]] || [[ -e "$w/Applications/CommandOS.app" ]]; then
  fail "swap_in with only .old: expected a stop that keeps .old, got $rc: $out"
else
  printf 'PASS: swap_in stops and keeps .old when there is no app\n'
fi

# ---- Round 4: what go-back.sh says is true. ----

# gb <world> <backup>: runs the backup's go-back.sh with the world's stand-ins first on PATH; sets rc, out.
gb() {
  set +e
  out="$(PATH="$1/bin:$PATH" bash "$2/go-back.sh" 2>&1)"
  rc=$?
  set -e
}
# installed_world [kind] [parent]: a world with one finished install; prints "<world>|<backup>".
installed_world() {
  local iw ib
  iw="$(world "${1:-stamp}" "${2:-}")"
  run_world "$iw" 'install_app >/dev/null; echo "$BACKUP_DIR" >"$w/bdir"'
  ib="$(cat "$iw/bdir")"
  printf '%s|%s\n' "$iw" "$ib"
}

# CASE 40 (N10): a backup folder that was moved or renamed still goes back: B is the script's own place.
IFS='|' read -r w b <<<"$(installed_world)"
/bin/mv "$b" "$w/Backups/renamed-backup"
gb "$w" "$w/Backups/renamed-backup"
if [[ "$rc" != 0 ]] || [[ "$out" != *"the old app, data and settings are back"* ]] || [[ "$(marker "$w")" != old ]] || [[ "$(sessions "$w")" != "saved sessions" ]]; then
  fail "renamed backup: expected a full go-back, got $rc, marker $(marker "$w"): $out"
else
  printf 'PASS: a renamed backup folder still goes back\n'
fi

# CASE 41 (N10): a part the backup should hold is missing: stop with a plain sentence, change nothing.
for gone in "CommandOS.app.zip|the backup's app zip is missing" "data|the backup's data folder is missing" "dev.commandos.app.plist|the backup's settings file is missing"; do
  IFS='|' read -r gone_file gone_text <<<"$gone"
  IFS='|' read -r w b <<<"$(installed_world)"
  rm -r "${b:?}/${gone_file:?}"
  echo "session-now" >"$w/support/CommandOS/sessions.json"
  gb "$w" "$b"
  if [[ "$rc" != 1 ]] || [[ "$out" != *"stopped: $gone_text"* ]] || [[ "$out" != *"cannot be put back from this backup. Nothing was changed."* ]] || [[ "$out" == *"run this again"* ]] || [[ "$out" == *"are back"* ]] || [[ "$(marker "$w")" != new ]] \
    || [[ "$(sessions "$w")" != "session-now" ]] || [[ -e "$b/go-back-done" ]]; then
    fail "missing $gone_file: expected a stop with nothing changed, got $rc: $out"
  else
    printf 'PASS: a backup missing %s stops with a plain sentence and changes nothing\n' "$gone_file"
  fi
done

# CASE 42 (N10): a backup that never held an app puts the data and settings back, leaves the app alone, and
# says so in the last line.
IFS='|' read -r w b <<<"$(installed_world none)"
echo "session-now" >"$w/support/CommandOS/sessions.json"
gb "$w" "$b"
last="${out##*$'\n'}"
if [[ "$rc" != 0 ]] || [[ "$last" != "the old data and settings are back; this backup held no app" ]] || [[ "$(marker "$w")" != new ]] \
  || [[ "$(sessions "$w")" != "saved sessions" ]]; then
  fail "first-install backup: expected data and settings back with the app alone, got $rc, marker $(marker "$w"): $out"
else
  printf 'PASS: a first-install backup puts back only what it held and says so\n'
fi

# CASE 43 (N10): a done-marker that cannot be written is a stop, not a success.
IFS='|' read -r w b <<<"$(installed_world)"
: >"$w/touch-fails"
gb "$w" "$b"
if [[ "$rc" != 1 ]] || [[ "$out" != *"stopped: could not write the done marker"* ]] || [[ "$out" == *"are back"* ]]; then
  fail "done marker fails: expected a stop, got $rc: $out"
else
  printf 'PASS: a done marker that cannot be written is a stop\n'
fi

# CASE 44 (N11): an old app that did not pass the signature check at backup time is put back as it was.
w="$(world)"
: >"$w/verify-fails-live"
run_world "$w" 'install_app >/dev/null; echo "$BACKUP_DIR" >"$w/bdir"'
b="$(cat "$w/bdir")"
: >"$w/verify-fails"
gb "$w" "$b"
if [[ "$rc" != 0 ]] || [[ "$out" != *"did not pass the signature check before the install either; putting it back as it was"* ]] || [[ "$(marker "$w")" != old ]]; then
  fail "unsigned old app: expected it put back with a note, got $rc, marker $(marker "$w"): $out"
else
  printf 'PASS: an old app that failed the signature check before is put back as it was\n'
fi

# CASE 45 (N12): the first line names the backup; "already done" says nothing was changed and which backup to use.
IFS='|' read -r w b <<<"$(installed_world)"
gb "$w" "$b"
first="${out%%$'\n'*}"
if [[ "$first" != "restoring backup $(basename "$b")" ]]; then
  fail "first line: expected 'restoring backup $(basename "$b")', got: $first"
fi
gb "$w" "$b"
if [[ "$rc" != 0 ]] || [[ "$out" != *"this backup's go-back already ran; nothing was changed. After a later install, use that install's backup."* ]]; then
  fail "already done: expected the new words, got $rc: $out"
else
  printf 'PASS: go-back names its backup first, and "already done" says nothing was changed\n'
fi

# CASE 46 (N12): the newer app is kept under a name that does not end in .app; a copy an older script moved
# aside as newer-CommandOS.app still counts on a resumed run.
IFS='|' read -r w b <<<"$(installed_world)"
gb "$w" "$b"
if [[ ! -d "$b/newer-Corc the Cyborg.app-aside" ]] || [[ -e "$b/newer-Corc the Cyborg.app" ]] || [[ -e "$b/newer-CommandOS.app" ]]; then
  fail "aside name: expected newer-Corc the Cyborg.app-aside only, got: $(/bin/ls "$b")"
else
  printf 'PASS: the newer app is moved aside under a name that does not end in .app\n'
fi
IFS='|' read -r w b <<<"$(installed_world)"
/usr/bin/ditto -x -k "$b/CommandOS.app.zip" "$b/old-app"
/bin/mv "$w/Applications/Corc the Cyborg.app" "$b/newer-Corc the Cyborg.app"
gb "$w" "$b"
if [[ "$rc" != 0 ]] || [[ "$(marker "$w")" != old ]] || [[ -e "$b/newer-Corc the Cyborg.app-aside" ]]; then
  fail "resume from the old aside name: expected the app filled in with no new aside, got $rc, marker $(marker "$w"): $out"
else
  printf 'PASS: a resumed run finds a copy an older script moved aside under the old name\n'
fi

# CASE 47 (T1): a world folder with a space AND an apostrophe goes through the install and go-back.
IFS='|' read -r w b <<<"$(installed_world stamp "my dir's folder")"
gb "$w" "$b"
if [[ "$w" != *"my dir's folder"* ]] || [[ "$rc" != 0 ]] || [[ "$out" != *"the old app, data and settings are back"* ]] \
  || [[ "$(marker "$w")" != old ]] || [[ "$(sessions "$w")" != "saved sessions" ]]; then
  fail "path with a space and an apostrophe: expected a full go-back, got $rc, marker $(marker "$w"): $out"
else
  printf 'PASS: a path with a space and an apostrophe goes through the install and go-back\n'
fi

# CASES 48a-d: the staged app is signed with the first valid Apple Development identity, by its hash; a line
# that is not one (another kind, no hash) is skipped, and a second valid one never wins. COMMANDOS_SIGN_IDENTITY
# wins without a keychain look, and "-" signs ad hoc.
dev_hash=0123456789ABCDEF0123456789ABCDEF01234567
second_hash=89ABCDEF0123456789ABCDEF0123456789ABCDEF
identities() {
  printf '%s\n' \
    "  1) FEDCBA9876543210FEDCBA9876543210FEDCBA98 \"Developer ID Application: Someone Else (OTHER12345)\"" \
    "  2) not-a-hash \"Apple Development: Broken Line (BROKEN1234)\"" \
    "  3) $dev_hash \"Apple Development: Test Person (TEAM123456)\"" \
    "  4) $second_hash \"Apple Development: Second Person (TEAM654321)\"" \
    "     4 valid identities found" >"$1/identities"
}
w="$(world)"
identities "$w"
run_world "$w" 'install_app; echo "RETURNED"'
if [[ "$rc" != 0 ]] || [[ "$(marker "$w")" != new ]]; then
  fail "identity: expected the install to go on, got $rc, marker $(marker "$w"): $out"
elif ! /usr/bin/grep -q -- "^codesign --force --sign $dev_hash " "$w/log" || /usr/bin/grep -q -- "--force --sign - \|--deep --sign\|--force --deep\|$second_hash" "$w/log"; then
  fail "identity: expected one sign by the Apple Development hash, without --deep: $(/usr/bin/grep '^codesign' "$w/log")"
elif ! has "signing with Apple Development: Test Person (TEAM123456)" || has "signing ad hoc"; then
  fail "identity: expected the 'signing with <name>' line: $out"
else
  printf 'PASS: the staged app is signed with the first valid Apple Development identity\n'
fi

w="$(world)"
identities "$w"
run_world "$w" 'install_app; echo "RETURNED"' 'export COMMANDOS_SIGN_IDENTITY=-'
if [[ "$rc" != 0 ]] || ! /usr/bin/grep -q -- '^codesign --force --sign - ' "$w/log" || /usr/bin/grep -q -- "$dev_hash" "$w/log"; then
  fail "override -: expected an ad hoc sign, got $rc: $(/usr/bin/grep '^codesign' "$w/log")"
elif ! has "signing ad hoc (COMMANDOS_SIGN_IDENTITY is -)"; then
  fail "override -: expected the override's ad hoc line: $out"
else
  printf 'PASS: COMMANDOS_SIGN_IDENTITY=- signs ad hoc even with an identity in the keychain\n'
fi

w="$(world)"
identities "$w"
run_world "$w" 'install_app; echo "RETURNED"' "export COMMANDOS_SIGN_IDENTITY=$second_hash"
if [[ "$rc" != 0 ]] || ! /usr/bin/grep -q -- "^codesign --force --sign $second_hash " "$w/log" \
  || /usr/bin/grep -q -- "--force --sign - \|$dev_hash" "$w/log" || /usr/bin/grep -q '^security ' "$w/log"; then
  fail "override identity: expected a sign by the override alone and no keychain look, got $rc: $(/usr/bin/grep '^codesign\|^security' "$w/log")"
elif ! has "signing with $second_hash"; then
  fail "override identity: expected the 'signing with <override>' line: $out"
else
  printf 'PASS: COMMANDOS_SIGN_IDENTITY set to an identity signs with it, without a keychain look\n'
fi

w="$(world)"
identities "$w"
: >"$w/sign-fails"
run_world "$w" 'install_app; echo "RETURNED"'
if [[ "$rc" != 1 ]] || has "RETURNED" \
  || ! has "NOT INSTALLED: the sign with Apple Development: Test Person (TEAM123456) failed (error: test sign failure). If macOS asked to use a key in your keychain, enter your Mac password and click Always Allow, then run this again; or run it with COMMANDOS_SIGN_IDENTITY=- to sign ad hoc"; then
  fail "identity sign fails: expected NOT INSTALLED with codesign's error and the keychain words, got $rc: $out"
elif [[ "$(marker "$w")" != old ]] || [[ "$(moves "$w")" != 0 ]] || [[ -e "$w/Backups" ]] || [[ -e "$w/Applications/.Corc the Cyborg.app.new" ]]; then
  fail "identity sign fails: the old app was touched, a backup was made or the stage was left: marker $(marker "$w")"
else
  printf 'PASS: a failing sign with an identity is NOT INSTALLED with the keychain words, old app intact\n'
fi

# ---- CASES 50: the rename (RN2, plan §4.3). ----

# nothing_changed <world> <old marker>: the app in place, no stage, no backup, no stand-in ran.
nothing_changed() {
  [[ "$(marker "$1")" == "$2" && ! -e "$1/Applications/.Corc the Cyborg.app.new" && ! -e "$1/Backups" && ! -s "$1/log" ]]
}
# place_of <path>: link, folder, other or absent, by lstat.
place_of() {
  if [[ -L "$1" ]]; then echo link; elif [[ -d "$1" ]]; then echo folder; elif [[ -e "$1" ]]; then echo other; else echo absent; fi
}
# links_in <folder>: every symbolic link under the folder, one per line.
links_in() { /usr/bin/find "$1" -type l 2>/dev/null || true; }
# first_start <world>: what the app's first start does on a rename world (R1's DataFolderMigration): the move
# record into the old folder, ONE rename, then the relative link at the old name.
first_start() {
  local support="$1/support"
  mkdir -p "$support/CommandOS/migration"
  printf '{"from":"%s","themeSwitched":false,"to":"%s"}' "$support/CommandOS" "$support/corc-the-cyborg" \
    >"$support/CommandOS/migration/rename-2026.json"
  /bin/mv "$support/CommandOS" "$support/corc-the-cyborg"
  /bin/ln -s corc-the-cyborg "$support/CommandOS"
}

# CASE 50a: the first CommandOS -> Corc the Cyborg install is refused without --rename, before any change: with
# the old app, and with only the old data folder; through main too, before the build and before a heal.
rename_refusal="NOT INSTALLED: This install renames CommandOS to Corc the Cyborg and moves its data folder. Run it with --rename when you are ready."
w="$(world)"
run_world "$w" 'install_app; echo "RETURNED"' 'IS_RENAME=0'
if [[ "$rc" != 1 ]] || ! has "$rename_refusal" || has "RETURNED" || ! nothing_changed "$w" old; then
  fail "rename without --rename: expected the refusal with nothing changed, got $rc, marker $(marker "$w"): $out"
else
  printf 'PASS: the rename install without --rename is refused and changes nothing\n'
fi
w="$(world none)"
run_world "$w" 'install_app; echo "RETURNED"' 'IS_RENAME=0'
if [[ "$rc" != 1 ]] || ! has "$rename_refusal" || [[ -e "$w/Applications/Corc the Cyborg.app" ]] || [[ "$(sessions "$w")" != "saved sessions" ]]; then
  fail "old data folder alone without --rename: expected the refusal, got $rc: $out"
else
  printf 'PASS: an old data folder alone also needs --rename\n'
fi
w="$(freeze_world)"
run_world "$w" 'main' 'mv "$OLD_DEST" "$OLD_DEST.old"'
if [[ "$rc" != 1 ]] || ! has "$rename_refusal" || [[ -e "$w/xcodegen-ran" ]] || [[ -e "$w/Applications/CommandOS.app" ]] || has "an earlier run stopped half way"; then
  fail "main without --rename: expected the refusal before the build and the heal, got $rc: $out"
else
  printf 'PASS: main refuses the rename without --rename before it builds or heals\n'
fi

# CASE 50b: with --rename the install replaces CommandOS.app with Corc the Cyborg.app; the backup holds the old app,
# the old data folder and the settings; the data folder itself is left for the app's first start to move.
w="$(freeze_world)"
run_world "$w" 'main --rename; echo "RETURNED"'
bdir="$(backup_dir "$w")"
if [[ "$rc" != 0 ]] || ! has "RETURNED"; then
  fail "rename install: expected exit 0, got $rc: $out"
elif [[ "$(marker "$w")" != new ]] || [[ -e "$w/Applications/CommandOS.app" ]] || [[ -e "$w/Applications/CommandOS.app.old" ]] || [[ -e "$w/Applications/Corc the Cyborg.app.old" ]]; then
  fail "rename install: expected Corc the Cyborg alone in Applications, marker $(marker "$w"): $(/bin/ls "$w/Applications")"
elif [[ "$(/usr/bin/unzip -p "${bdir}CommandOS.app.zip" CommandOS.app/Contents/Resources/marker)" != old ]] || [[ "$(cat "${bdir}data/sessions.json")" != "saved sessions" ]] || [[ ! -s "${bdir}dev.commandos.app.plist" ]]; then
  fail "rename install: the backup does not hold the old app, data and settings: $(/bin/ls "$bdir")"
elif [[ ! -d "$w/support/CommandOS" || -L "$w/support/CommandOS" || -e "$w/support/corc-the-cyborg" ]]; then
  fail "rename install: install.sh moved the data folder; the app's first start does that"
elif ! has "Corc the Cyborg replaced CommandOS. The Dock icon of CommandOS points at the old app: remove it, then add Corc the Cyborg to the Dock." \
  || ! has "The first start of Corc the Cyborg moves its data folder from CommandOS to corc-the-cyborg, and switches to the Corc theme once." \
  || ! has "For this install it puts CommandOS back in place of Corc the Cyborg." \
  || ! has "It puts the data folder back under its old name, CommandOS, and deletes the link that Corc the Cyborg left there."; then
  fail "rename install: the summary is missing the rename lines: $out"
elif [[ "$(/usr/bin/grep -cE '^(RESTORES_OLD_APP|UNDO_RENAME)=1$' "${bdir}go-back.sh")" != 2 ]]; then
  fail "rename install: the go-back does not know it undoes a rename: $(/usr/bin/grep '^[A-Z_]*=' "${bdir}go-back.sh")"
else
  printf 'PASS: with --rename the install replaces CommandOS.app and backs up the old app, data and settings\n'
fi

# CASE 50c: Corc the Cyborg -> Corc the Cyborg needs no flag; the backup holds the Corc app and the renamed data
# folder; the app's link at the old name is left as it is; no rename words.
w="$(world stamp "" update)"
run_world "$w" 'install_app; echo "RETURNED"' 'IS_RENAME=0'
bdir="$(backup_dir "$w")"
if [[ "$rc" != 0 ]] || [[ "$(marker "$w")" != new ]] || [[ -e "$w/Applications/CommandOS.app" ]]; then
  fail "update install: expected the new app with no flag, got $rc, marker $(marker "$w"): $out"
elif [[ "$(/usr/bin/unzip -p "${bdir}Corc the Cyborg.app.zip" "Corc the Cyborg.app/Contents/Resources/marker")" != old ]] || [[ "$(cat "${bdir}data/sessions.json")" != "saved sessions" ]]; then
  fail "update install: the backup does not hold the Corc app and the renamed data folder: $(/bin/ls "$bdir")"
elif [[ "$(readlink "$w/support/CommandOS")" != corc-the-cyborg ]] || [[ -L "$w/support/corc-the-cyborg" ]]; then
  fail "update install: the link or the data folder changed"
elif has "replaced CommandOS" || has "moves its data folder" || has "puts CommandOS back"; then
  fail "update install: rename words in an update: $out"
elif [[ "$(/usr/bin/grep -cE '^(RESTORES_OLD_APP|UNDO_RENAME)=0$' "${bdir}go-back.sh")" != 2 ]]; then
  fail "update install: the go-back thinks it undoes a rename"
else
  printf 'PASS: an update install needs no flag and leaves the link alone\n'
fi

# CASE 50d: a rename install killed between the two app moves (CommandOS.app.old, no app in Applications) is
# finished by the next run: the old app comes back, is backed up, then replaced.
w="$(freeze_world)"
/bin/mv "$w/Applications/CommandOS.app" "$w/Applications/CommandOS.app.old"
run_world "$w" 'main --installed'
installed_then="$out"
run_world "$w" 'main --rename; echo "RETURNED"'
bdir="$(backup_dir "$w")"
if [[ "$installed_then" != "not installed — an earlier run stopped half way; run the install again" ]]; then
  fail "killed rename, --installed: got $installed_then"
elif [[ "$rc" != 0 ]] || ! has "an earlier run stopped half way; the old app is back at $w/Applications/CommandOS.app"; then
  fail "killed rename: expected the heal and exit 0, got $rc: $out"
elif [[ "$(marker "$w")" != new ]] || [[ -e "$w/Applications/CommandOS.app" ]] || [[ -e "$w/Applications/CommandOS.app.old" ]]; then
  fail "killed rename: expected Corc the Cyborg alone, marker $(marker "$w"): $(/bin/ls "$w/Applications")"
elif [[ "$(/usr/bin/unzip -p "${bdir}CommandOS.app.zip" CommandOS.app/Contents/Resources/marker)" != old ]]; then
  fail "killed rename: the backup does not hold the healed old app"
else
  printf 'PASS: a rename install killed between the two app moves is finished by the next run\n'
fi
# A run killed after both moves leaves CommandOS.app.old beside the new app: the next (update) install removes it.
w="$(world stamp "" update)"
mkdir -p "$w/Applications/CommandOS.app.old"
run_world "$w" 'install_app; echo "RETURNED"' 'IS_RENAME=0'
if [[ "$rc" != 0 ]] || [[ "$(marker "$w")" != new ]] || [[ -e "$w/Applications/CommandOS.app.old" ]]; then
  fail "stale CommandOS.app.old beside Corc: expected an update that removes it, got $rc: $out"
else
  printf 'PASS: a stale CommandOS.app.old beside Corc the Cyborg needs no flag and is removed\n'
fi

# CASE 50e: states the install does not repair stop it before any change, and name what is wrong.
# name | setup (in the world) | expected words
states='two data folders|mkdir "$w/support/corc-the-cyborg"; printf x >"$w/support/corc-the-cyborg/f"|NOT INSTALLED: two data folders: $w/support/CommandOS and $w/support/corc-the-cyborg. Keep the one that holds your data (Help ▸ Troubleshooting), then run this again.
an empty new folder|mkdir "$w/support/corc-the-cyborg"|NOT INSTALLED: two data folders: $w/support/CommandOS and $w/support/corc-the-cyborg.
a file at the new name|printf x >"$w/support/corc-the-cyborg"|NOT INSTALLED: $w/support/corc-the-cyborg is not a folder — move it out of the way, then run this again.
a foreign link|/bin/mv "$w/support/CommandOS" "$w/elsewhere"; ln -s "$w/elsewhere" "$w/support/CommandOS"|NOT INSTALLED: $w/support/CommandOS is a link that Corc did not make — move it out of the way; if your data is where it points, put that folder back at CommandOS, then run this again.
a dangling link|/bin/mv "$w/support/CommandOS" "$w/gone"; ln -s corc-the-cyborg "$w/support/CommandOS"|NOT INSTALLED: $w/support/CommandOS is a link to corc-the-cyborg, but $w/support/corc-the-cyborg is not a folder — see Help ▸ Troubleshooting, then run this again.
a file at the old name|/bin/mv "$w/support/CommandOS" "$w/gone"; printf x >"$w/support/CommandOS"|NOT INSTALLED: $w/support/CommandOS is not a folder — move it out of the way, then run this again.
a link at the new name|/bin/mv "$w/support/CommandOS" "$w/real"; ln -s "$w/real" "$w/support/corc-the-cyborg"|NOT INSTALLED: $w/support/corc-the-cyborg is a link that Corc did not make — move it out of the way; if your data is where it points, put that folder at corc-the-cyborg in its place, then run this again.
a link at the new name beside the old folder|mkdir "$w/real"; ln -s "$w/real" "$w/support/corc-the-cyborg"|NOT INSTALLED: $w/support/corc-the-cyborg is not a folder — move it out of the way, then run this again.
two apps|mkdir -p "$w/Applications/Corc the Cyborg.app/Contents/Resources"; printf other >"$w/Applications/Corc the Cyborg.app/Contents/Resources/marker"|NOT INSTALLED: both $w/Applications/CommandOS.app and $w/Applications/Corc the Cyborg.app are installed — keep one: move the other out of Applications, then run this again.'
while IFS='|' read -r state_name state_setup state_words; do
  w="$(freeze_world)"
  eval "$state_setup"
  before="$(cd "$w" && /usr/bin/find Applications support -print | LC_ALL=C sort)"
  run_world "$w" 'main --rename; echo "RETURNED"'
  after="$(cd "$w" && /usr/bin/find Applications support -print | LC_ALL=C sort)"
  if [[ "$rc" != 1 ]] || ! has "$(eval "printf '%s' \"$state_words\"")" || has "RETURNED"; then
    fail "$state_name: expected the stop with its words, got $rc: $out"
  elif [[ "$before" != "$after" ]] || [[ -e "$w/xcodegen-ran" ]] || [[ -e "$w/Backups" ]] || [[ -s "$w/log" ]]; then
    fail "$state_name: something changed before the stop"
  else
    printf 'PASS: %s stops the install before any change\n' "$state_name"
  fi
done <<<"$states"

# rename_installed [parent]: a rename world after the rename install; prints "<world>|<backup>".
rename_installed() {
  local iw ib
  iw="$(world stamp "${1:-}")"
  run_world "$iw" 'install_app >/dev/null; echo "$BACKUP_DIR" >"$w/bdir"'
  ib="$(cat "$iw/bdir")"
  printf '%s|%s\n' "$iw" "$ib"
}
# undone <world> <backup>: the go-back of the rename ended whole: CommandOS.app back alone, Corc the Cyborg aside
# under a name that does not end in .app, the old data folder back as a real folder with the backup's bytes, no
# corc-the-cyborg, no link at the old name or anywhere in the backup, the settings imported.
undone() {
  [[ "$(marker "$1")" == old && ! -e "$1/Applications/Corc the Cyborg.app" ]] \
    && [[ -d "$2/newer-Corc the Cyborg.app-aside" && ! -e "$2/newer-Corc the Cyborg.app" ]] \
    && [[ -d "$1/support/CommandOS" && ! -L "$1/support/CommandOS" && "$(sessions "$1")" == "saved sessions" ]] \
    && [[ ! -e "$1/support/corc-the-cyborg" && ! -L "$1/support/corc-the-cyborg" ]] \
    && [[ -z "$(links_in "$1/support")" && -z "$(links_in "$2")" ]] \
    && [[ "$(logged "$1" '^defaults import')" -ge 1 && -e "$2/go-back-done" ]]
}

# CASE 50f: the go-back of the rename, after the app's first start moved the data and a session was saved: the
# old app, data and settings come back, the newer data folder goes aside whole, and the link is DELETED.
IFS='|' read -r w b <<<"$(rename_installed)"
first_start "$w"
printf 'saved after the move' >"$w/support/corc-the-cyborg/sessions.json"
gb "$w" "$b"
if [[ "$rc" != 0 ]] || [[ "$out" != *"the old app, data and settings are back"* ]] || ! undone "$w" "$b"; then
  fail "rename go-back: expected the old app, data and settings back and no link, got $rc, marker $(marker "$w"), links: $(links_in "$w/support") $(links_in "$b"): $out"
elif [[ "$(cat "$b/newer-data/sessions.json")" != "saved after the move" ]] || [[ ! -e "$b/newer-data/migration/rename-2026.json" ]]; then
  fail "rename go-back: the newer data folder is not aside whole: $(/bin/ls -R "$b/newer-data")"
elif [[ "$out" != *"data: deleting the link $w/support/CommandOS"* ]]; then
  fail "rename go-back: expected the link's deletion said: $out"
else
  printf 'PASS: the rename go-back puts the old app, data and settings back and deletes the link\n'
fi
gb "$w" "$b"
if [[ "$rc" != 0 ]] || [[ "$out" != *"already done"* ]] || ! undone "$w" "$b"; then
  fail "rename go-back twice: expected already done with nothing changed, got $rc: $out"
else
  printf 'PASS: a second rename go-back says already done\n'
fi

# CASE 50g: the go-back before the app ever started (the data still in CommandOS): that folder goes aside.
IFS='|' read -r w b <<<"$(rename_installed)"
printf 'saved before any start' >"$w/support/CommandOS/sessions.json"
gb "$w" "$b"
if [[ "$rc" != 0 ]] || ! undone "$w" "$b" || [[ "$(cat "$b/newer-data/sessions.json")" != "saved before any start" ]]; then
  fail "rename go-back before a start: expected the old folder aside and the backup's back, got $rc: $out"
else
  printf 'PASS: the rename go-back before the first start puts the old data folder aside and the backup back\n'
fi

# CASE 50h: the link dangling, and half-moved runs: each is finished.
IFS='|' read -r w b <<<"$(rename_installed)"
first_start "$w"
/bin/mv "$w/support/corc-the-cyborg" "$w/gone-by-hand"
gb "$w" "$b"
if [[ "$rc" != 0 ]] || ! undone "$w" "$b"; then
  fail "dangling link: expected the go-back to delete it and put the data back, got $rc: $out"
else
  printf 'PASS: the rename go-back handles a dangling link\n'
fi
# cut at the link (rm fails), then at the data's move into place: one more run each finishes.
for cut in "rm-link|rm" "data-into-place|old-data"; do
  IFS='|' read -r cut_name cut_text <<<"$cut"
  IFS='|' read -r w b <<<"$(rename_installed)"
  first_start "$w"
  if [[ "$cut_name" == rm-link ]]; then
    printf '#!/bin/sh\nfor last; do :; done\ncase "$last" in */support/CommandOS) [ -e "%s/rm-fails" ] && exit 1 ;; esac\nexec /bin/rm "$@"\n' "$w" >"$w/bin/rm"
    chmod +x "$w/bin/rm"
    : >"$w/rm-fails"
  else
    printf '%s' "$cut_text" >"$w/mv-fail-on"
  fi
  gb "$w" "$b"
  first_rc="$rc" first_out="$out"
  half_link="$(place_of "$w/support/CommandOS")"
  /bin/rm -f "$w/rm-fails" "$w/mv-fail-on"
  gb "$w" "$b"
  if [[ "$first_rc" != 1 ]] || [[ "$first_out" != *"run this again"* ]]; then
    fail "cut at $cut_name: the cut run should stop with run this again, got $first_rc: $first_out"
  elif [[ "$cut_name" == rm-link && "$half_link" != link ]] || [[ "$cut_name" == data-into-place && "$half_link" != absent ]]; then
    fail "cut at $cut_name: the half-moved state is not the one meant: $half_link"
  elif [[ "$rc" != 0 ]] || ! undone "$w" "$b"; then
    fail "cut at $cut_name: one more run should end whole, got $rc: $out"
  else
    printf 'PASS: a rename go-back cut at %s is finished by one more run\n' "$cut_name"
  fi
done

# CASE 50i: the go-back refuses while EITHER app runs; nothing changes.
for running in "Corc the Cyborg.app/Contents/MacOS/Corc the Cyborg|Corc the Cyborg" "CommandOS.app/Contents/MacOS/CommandOS|CommandOS"; do
  IFS='|' read -r running_path running_name <<<"$running"
  IFS='|' read -r w b <<<"$(rename_installed)"
  first_start "$w"
  printf '%s\n' "$w/Applications/$running_path -psn_0_42" >"$w/ps-running"
  gb "$w" "$b"
  /bin/rm "$w/ps-running"
  if [[ "$rc" != 1 ]] || [[ "$out" != *"stopped: $running_name is running — quit $running_name, then run this again"* ]] \
    || [[ "$(marker "$w")" != new ]] || [[ -e "$b/newer-Corc the Cyborg.app-aside" ]] || [[ "$(place_of "$w/support/CommandOS")" != link ]]; then
    fail "go-back with $running_name running: expected a stop and no change, got $rc: $out"
  else
    printf 'PASS: the rename go-back refuses while %s runs\n' "$running_name"
  fi
done

# CASE 50j: a data place the go-back did not expect stops it before any change: a link the app did not make, two
# data folders.
IFS='|' read -r w b <<<"$(rename_installed)"
/bin/mv "$w/support/CommandOS" "$w/elsewhere"
ln -s "$w/elsewhere" "$w/support/CommandOS"
gb "$w" "$b"
if [[ "$rc" != 1 ]] || [[ "$out" != *"stopped: $w/support/CommandOS is a link that Corc did not make; move it out of the way — run this again"* ]] \
  || [[ "$(marker "$w")" != new ]] || [[ -e "$b/newer-Corc the Cyborg.app-aside" ]] || [[ "$(readlink "$w/support/CommandOS")" != "$w/elsewhere" ]]; then
  fail "go-back over a foreign link: expected a stop before any change, got $rc: $out"
else
  printf 'PASS: the rename go-back stops at a link it did not make, before any change\n'
fi
IFS='|' read -r w b <<<"$(rename_installed)"
mkdir "$w/support/corc-the-cyborg"
gb "$w" "$b"
if [[ "$rc" != 1 ]] || [[ "$out" != *"are both data folders; keep the one that holds your data"* ]] || [[ "$(marker "$w")" != new ]] || [[ -e "$b/newer-data" ]]; then
  fail "go-back over two data folders: expected a stop before any change, got $rc: $out"
else
  printf 'PASS: the rename go-back stops at two data folders, before any change\n'
fi

# CASE 50k: older backups (made before the rename, in CommandOS Backups) are marked done by the rename install,
# with a note; one already done keeps its own marker unlisted. The rename's go-back removes exactly the marks it
# planted, so the older go-back works again; an update's go-back leaves them.
old_backup() {
  mkdir -p "$1"
  # As the older go-back.sh begins: a done marker stops it.
  printf '%s\n' '#!/usr/bin/env bash' 'B="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"' \
    'if [[ -e "$B/go-back-done" ]]; then echo "already done: this backup'"'"'s go-back already ran"; exit 0; fi' \
    'echo "older go-back ran"' >"$1/go-back.sh"
}
w="$(world)"
old_backup "$w/OldBackups/20261001-120000-aaaa1111"
old_backup "$w/OldBackups/20261002-120000-bbbb2222"
: >"$w/OldBackups/20261002-120000-bbbb2222/go-back-done"
mkdir -p "$w/OldBackups/20261003-120000-cccc3333.partial"
run_world "$w" 'install_app; echo "$BACKUP_DIR" >"$w/bdir"'
b="$(cat "$w/bdir")"
first="$w/OldBackups/20261001-120000-aaaa1111"
second="$w/OldBackups/20261002-120000-bbbb2222"
if [[ "$rc" != 0 ]] || [[ ! -e "$first/go-back-done" ]] || [[ ! -s "$first/RENAMED-READ-ME.txt" ]] || [[ ! -s "$second/RENAMED-READ-ME.txt" ]]; then
  fail "older backups: expected both marked with a note, got $rc: $(/bin/ls "$first" "$second")"
elif ! /usr/bin/grep -qF "  bash \"$b/go-back.sh\"" "$first/RENAMED-READ-ME.txt" || ! has "older backups: marked 1 in $w/OldBackups as done"; then
  fail "older backups: the note does not name the rename's go-back, or the summary misses the count: $(cat "$first/RENAMED-READ-ME.txt")"
elif [[ "$(cat "$b/planted-markers.txt")" != "$first/go-back-done"$'\n'"$first/RENAMED-READ-ME.txt"$'\n'"$second/RENAMED-READ-ME.txt" ]]; then
  fail "older backups: planted-markers.txt is not exactly what was planted: $(cat "$b/planted-markers.txt")"
elif [[ -e "$w/OldBackups/20261003-120000-cccc3333.partial/go-back-done" ]]; then
  fail "older backups: a .partial folder was marked"
else
  printf 'PASS: the rename install marks the older backups and lists exactly what it planted\n'
fi
gb "$w" "$first"
older_out="$out"
gb "$w" "$b"
if [[ "$older_out" != *"already done"* ]] || [[ "$older_out" == *"older go-back ran"* ]]; then
  fail "older backups: the marked older go-back ran: $older_out"
elif [[ "$rc" != 0 ]] || [[ -e "$first/go-back-done" ]] || [[ -e "$first/RENAMED-READ-ME.txt" ]] || [[ -e "$second/RENAMED-READ-ME.txt" ]] || [[ ! -e "$second/go-back-done" ]]; then
  fail "older backups: the rename go-back did not remove exactly its marks: $(/bin/ls "$first" "$second")"
elif [[ "$out" != *"older backups: the marks this install made are gone; their go-back works again"* ]]; then
  fail "older backups: the go-back did not say the marks are gone: $out"
else
  gb "$w" "$first"
  if [[ "$out" != *"older go-back ran"* ]]; then
    fail "older backups: the older go-back does not work again after the rename go-back: $out"
  else
    printf 'PASS: the rename go-back removes exactly its marks and the older go-back works again\n'
  fi
fi
w="$(world stamp "" update)"
old_backup "$w/OldBackups/20261001-120000-aaaa1111"
: >"$w/OldBackups/20261001-120000-aaaa1111/go-back-done"
run_world "$w" 'install_app >/dev/null; echo "$BACKUP_DIR" >"$w/bdir"' 'IS_RENAME=0'
b="$(cat "$w/bdir")"
gb "$w" "$b"
if [[ "$rc" != 0 ]] || [[ ! -e "$w/OldBackups/20261001-120000-aaaa1111/go-back-done" ]] || [[ ! -e "$w/OldBackups/20261001-120000-aaaa1111/RENAMED-READ-ME.txt" ]]; then
  fail "update go-back: the older backup's marks must stay while Corc the Cyborg is the app, got $rc: $out"
else
  printf 'PASS: an update go-back leaves the older backups marked\n'
fi

# CASE 50l: the go-back of an update keeps the app's link at the old name and puts the older Corc data back.
w="$(world stamp "" update)"
run_world "$w" 'install_app >/dev/null; echo "$BACKUP_DIR" >"$w/bdir"' 'IS_RENAME=0'
b="$(cat "$w/bdir")"
printf 'newer' >"$w/support/corc-the-cyborg/sessions.json"
gb "$w" "$b"
if [[ "$rc" != 0 ]] || [[ "$(marker "$w")" != old ]] || [[ "$(readlink "$w/support/CommandOS")" != corc-the-cyborg ]] || [[ "$(cat "$w/support/corc-the-cyborg/sessions.json")" != "saved sessions" ]] || [[ "$(cat "$b/newer-data/sessions.json")" != newer ]]; then
  fail "update go-back: expected the older Corc app and data back with the link kept, got $rc: $out"
else
  printf 'PASS: an update go-back keeps the link and puts the older data back\n'
fi

# CASE 50m: the rehearsal (RN2 #10): a §3.3-like data folder, the rename install, the app's first start (the move),
# a session, then the go-back: every byte of the old data folder as before the install, the old app and settings.
w="$(world stamp "")"
data="$w/support/CommandOS"
mkdir -p "$data/agents/a1/journal" "$data/agents/a1/handoffs" "$data/messages/0123456789abcdef" "$data/run" \
  "$data/playbooks/repo-1234abcd/nightly/runs/r1" "$data/usage-probe" "$data/debug/pty-tap"
printf 'lineage\n' >"$data/agents/a1/journal/lineage.log"
printf 'Read this file first: %s\n' "$data/agents/a1/handoffs/2-x.md" >"$data/agents/a1/handoffs/2-x-kickoff.md"
printf 'ledger\n' >"$data/messages/0123456789abcdef/ledger.log"
: >"$data/run/agent.lock"
printf '{}' >"$data/playbooks/state.json"
printf '{}' >"$data/playbooks/repo-1234abcd/nightly/runs/r1/run.json"
head -c 4096 /dev/urandom >"$data/debug/pty-tap/a1.tap"
printf '{"schema":5}' >"$data/agent-sessions.json"
/bin/chmod -R go-rwx "$data"
tree_before="$(cd "$data" && /usr/bin/find . -print0 | LC_ALL=C sort -z | xargs -0 /usr/bin/stat -f '%N %Sp' && /usr/bin/find . -type f -print0 | LC_ALL=C sort -z | xargs -0 /usr/bin/shasum)"
run_world "$w" 'install_app >/dev/null; echo "$BACKUP_DIR" >"$w/bdir"'
b="$(cat "$w/bdir")"
first_start "$w"
printf 'a session after the move' >"$w/support/corc-the-cyborg/agent-sessions.json"
gb "$w" "$b"
tree_after="$(cd "$data" 2>/dev/null && /usr/bin/find . -print0 | LC_ALL=C sort -z | xargs -0 /usr/bin/stat -f '%N %Sp' && /usr/bin/find . -type f -print0 | LC_ALL=C sort -z | xargs -0 /usr/bin/shasum)"
if [[ "$rc" != 0 ]] || ! undone "$w" "$b"; then
  fail "rehearsal: expected a whole go-back, got $rc: $out"
elif [[ "$tree_after" != "$tree_before" ]]; then
  fail "rehearsal: the old data folder is not byte for byte as before the install"
else
  printf 'PASS: the rehearsal goes back to every byte of the old data folder, the old app and settings\n'
fi

# CASE 50n: a data folder that others can read (an older build's 0755) is backed up private: the backup's data
# folder is 0700 whatever the live one's mode, and its files keep theirs.
w="$(world stamp "")"
/bin/chmod 755 "$w/support/CommandOS"
/bin/chmod 640 "$w/support/CommandOS/sessions.json"
run_world "$w" 'install_app >/dev/null; echo "$BACKUP_DIR" >"$w/bdir"'
b="$(cat "$w/bdir")"
if [[ "$rc" != 0 ]] || [[ ! -d "$b/data" ]]; then
  fail "private backup: expected an install with a data backup, got $rc: $out"
elif [[ "$(/usr/bin/stat -f '%Sp' "$b/data")" != drwx------ ]]; then
  fail "private backup: the backup's data folder is $(/usr/bin/stat -f '%Sp' "$b/data"), not drwx------"
elif [[ "$(/usr/bin/stat -f '%Sp' "$b/data/sessions.json")" != -rw-r----- ]]; then
  fail "private backup: a file in the backup lost its mode: $(/usr/bin/stat -f '%Sp' "$b/data/sessions.json")"
else
  printf 'PASS: a data folder others can read is backed up private\n'
fi

if [[ "$failures" -gt 0 ]]; then
  printf '%s case(s) failed.\n' "$failures" >&2
  exit 1
fi
printf 'All cases passed.\n'
