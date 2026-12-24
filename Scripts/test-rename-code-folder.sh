#!/usr/bin/env bash
# Harness for Scripts/rename-code-folder.sh (step 6 plan MV1 #7). Every case runs the script in a world of its own
# under /private/tmp: a fake HOME (its ~/.claude and ~/.codex, its app data folder), a fake repo with two worktrees
# and a local bare remote behind a GitHub-looking URL, a fake gh (it keeps the repo's name on "GitHub" in a file)
# and a fake app re-key command that keeps MV2's contract (its first line, a record that a stopped --go goes on
# from). PATH holds the fakes and the system folders only, so the real gh can't be reached; GH_CONFIG_DIR is an
# empty folder besides. The sentinel: the only gh on that PATH is the fake, every gh call lands in the world's
# call log, and the script names no gh path. No case reads or writes the real HOME, the real repo or GitHub.
# Set ONLY=<word> to run the cases whose name has it, and SHOW=1 to print what the script printed.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script="$repo_root/Scripts/rename-code-folder.sh"
for name in $(env | sed -n 's/^\(GIT_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$name"; done
work="$(mktemp -d /private/tmp/corc-rename-test.XXXXXX)"
work="$(cd "$work" && pwd -P)"
system_path="/usr/bin:/bin:/usr/sbin:/sbin"
jq_path="$(command -v jq || true)"
[ -n "$jq_path" ] || { printf 'test-rename-code-folder.sh needs jq on PATH.\n' >&2; exit 1; }
command -v cc >/dev/null 2>&1 || { printf 'test-rename-code-folder.sh needs cc (the Command Line Tools).\n' >&2; exit 1; }
helpers=""
# Ends the helper processes of a case (a held lock, a fake app, a busy shell) before the next case starts.
stop_helpers() {
  local pid
  for pid in $helpers; do
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  done
  helpers=""
}
cleanup() {
  stop_helpers
  chmod -R u+w "$work" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT
failures=0
cases=0

enc() { printf '%s' "$1" | sed 's/[^A-Za-z0-9]/-/g'; }
want() { [[ -z "${ONLY:-}" || "$1" == *"$ONLY"* ]]; }
pass() { cases=$((cases + 1)); printf 'PASS: %s\n' "$1"; }
fail() { cases=$((cases + 1)); failures=$((failures + 1)); printf 'FAIL: %s\n' "$1" >&2; }

# Git for the fixtures: the world's HOME, no system config, a fixed author.
wgit() { env -i HOME="$H" PATH="$system_path" GIT_CONFIG_NOSYSTEM=1 LC_ALL=C git -c user.name=Test -c user.email=test@example.invalid "$@"; }

write_fakes() {
  cat >"$BIN/gh" <<'EOF'
#!/bin/bash
# The fake gh: the repo's name on "GitHub" is in $w/github-name.
w="$(cd "$(dirname "$0")/.." && pwd)"
echo "gh $1 ${2:-} ${3:-}" >>"$w/calls.log"
if [ -e "$w/flags/gh-unreachable" ] && [ "$1 ${2:-}" != "auth token" ]; then
  echo "error connecting to api.github.com" >&2
  exit 1
fi
current="$(cat "$w/github-name")"
case "$1 ${2:-}" in
  "auth token")
    [ ! -e "$w/flags/gh-signed-out" ] || { echo "no oauth token found for github.com" >&2; exit 1; }
    echo fake-token
    ;;
  "repo view")
    repo="$3"
    if [ "${repo#*/}" = "$current" ]; then
      permission=ADMIN
      [ ! -e "$w/flags/gh-no-admin" ] || permission=WRITE
      printf '{"nameWithOwner":"%s","viewerPermission":"%s"}\n' "$repo" "$permission"
    elif [ "${repo#*/}" = corc-the-cyborg ] && [ -e "$w/flags/gh-new-taken" ]; then
      printf '{"nameWithOwner":"%s","viewerPermission":"READ"}\n' "$repo"
    else
      echo "GraphQL: Could not resolve to a Repository with the name '$repo'. (repository)" >&2
      exit 1
    fi
    ;;
  "repo rename")
    [ ! -e "$w/flags/gh-rename-fails" ] || { echo "HTTP 502: Bad Gateway" >&2; exit 1; }
    printf '%s\n' "$3" >"$w/github-name"
    if [ -e "$w/flags/gh-rename-slow" ]; then : >"$w/flags/gh-rename-started"; sleep 3; fi
    [ ! -e "$w/flags/gh-rename-locks-remote" ] || chmod a-w "$w/fakehome/Projects/corc-the-cyborg/.git"
    ;;
  *) exit 64 ;;
esac
EOF
  cat >"$BIN/fake-app" <<'EOF'
#!/bin/bash
# The app's re-key mode (MV2's contract): --corc-move-project <old> <new> --save-plan <file> | --go <file>. Its
# store is store.txt; its records, migration/move-*.json in the core's format, say how far a --go got: a stopped
# one goes on. A --go that refuses before its first change writes no record, as the core does.
set -eu
w="$(cd "$(dirname "$0")/.." && pwd)"
data="$HOME/Library/Application Support/corc-the-cyborg"
store="$data/store.txt"
[ "$1" = --corc-move-project ] || exit 64
[ -e "$w/flags/app-no-marker" ] && echo "Corc the Cyborg 1.0" || echo "corc-move-project: format 2"
old="$2"; new="$3"; mode="$4"; file="$5"
digest() { { cat "$store"; printf '%s\n%s\n' "$old" "$new"; } | shasum -a 256 | cut -d ' ' -f 1; }
record_of() {
  local r
  for r in "$data/migration"/move-*.json; do
    [ -f "$r" ] && jq -e --arg s "$1" '.format == "corc-project-move-record" and .planSHA256 == $s' "$r" >/dev/null && { echo "$r"; return; }
  done
  return 0
}
set_record() { jq "$2" "$1" >"$1.new" && mv "$1.new" "$1"; }
has_part() { jq -e --arg p "$2" '.parts | index($p) != null' "$1" >/dev/null; }
case "$mode" in
  --save-plan)
    for record in "$data/migration"/move-*.json; do
      if [ -f "$record" ] && [ "$(jq -r .result "$record")" != done ]; then echo "An earlier re-key stopped part way (its record: $record)."; exit 2; fi
    done
    if [ ! -d "$old" ] || [ -e "$new" ] || [ -e "$file" ]; then echo "fake app: not a dry-run state"; exit 2; fi
    [ ! -e "$w/flags/app-dry-hangs" ] || exec sleep 30
    if [ -e "$w/flags/app-bad-sha" ]; then printf '{"format":"corc-project-move-plan","sha256":null}\n' >"$file"; exit 0; fi
    printf '{"format":"corc-project-move-plan","sha256":"%s"}\n' "$(digest)" >"$file"
    echo "app dry-run" >>"$w/calls.log"
    echo "Corc the Cyborg re-keys 1 saved item (fake)."
    ;;
  --go)
    echo $$ >"$w/flags/app-pid"
    [ ! -e "$w/flags/app-go-hangs" ] || exec sleep 30
    sha="$(jq -r .sha256 "$file")"
    record="$(record_of "$sha")"
    if [ -n "$record" ] && [ "$(jq -r .result "$record")" = done ]; then echo "app go: done before" >>"$w/calls.log"; echo "Already done."; exit 0; fi
    # A wrong build: MV2's first line and exit 0, but no re-key and no record.
    if [ -e "$w/flags/app-go-lies" ]; then echo "app go: lies" >>"$w/calls.log"; echo "Done (fake)."; exit 0; fi
    if [ -e "$old" ] || [ ! -d "$new" ]; then echo "fake app: the code folder has not moved"; exit 2; fi
    if [ -z "$record" ]; then
      [ "$sha" = "$(digest)" ] || { echo "The stored data changed since the dry run. Nothing was changed. Run the dry run again."; exit 2; }
      if [ -e "$w/flags/app-nothing" ]; then echo "app go: nothing" >>"$w/calls.log"; echo "corc-move-project: nothing to change"; exit 0; fi
      mkdir -p "$data/migration"
      record="$data/migration/move-$(date -u +%Y%m%d-%H%M%S).json"
      printf '{"format":"corc-project-move-record","planSHA256":"%s","result":"running","parts":[]}\n' "$sha" >"$record"
      echo "app go" >>"$w/calls.log"
    else
      echo "app go: goes on" >>"$w/calls.log"
    fi
    # Each part looks at the store first (as the core's steps look at what is there): a kill between the store's
    # line and the record's never writes the line twice.
    has_part "$record" 1 || { grep -qxF "re-keyed part 1 to $new" "$store" || echo "re-keyed part 1 to $new" >>"$store"; set_record "$record" '.parts += ["1"]'; }
    if [ -e "$w/flags/app-go-fails-midway" ]; then set_record "$record" '.result = "failed"'; echo "fake app: the re-key stopped part way"; exit 1; fi
    if [ -e "$w/flags/app-go-slow" ]; then : >"$w/flags/app-go-started"; sleep 3; fi
    has_part "$record" 2 || { grep -qxF "re-keyed part 2 to $new" "$store" || echo "re-keyed part 2 to $new" >>"$store"; set_record "$record" '.parts += ["2"]'; }
    set_record "$record" '.result = "done"'
    [ ! -e "$w/flags/app-dirties-worktree" ] || : >"$new.worktrees/fix-1/stray.txt"
    echo "Corc the Cyborg re-keyed 1 saved item (fake)."
    ;;
  *) exit 64 ;;
esac
EOF
  # An app build without the mode: it would open its windows.
  cat >"$BIN/gui-app" <<'EOF'
#!/bin/bash
echo "a window opens" >>"$(cd "$(dirname "$0")/.." && pwd)/calls.log"
exec sleep 30
EOF
  chmod +x "$BIN/gh" "$BIN/fake-app" "$BIN/gui-app"
}

# world <name>: a new world; sets W, H (its HOME), P (the folder above the repo), R (the repo), N (the new
# folder), DATA, BIN.
world() {
  W="$work/$1"
  H="$W/fakehome"
  P="$H/Projects"
  R="$P/command-os"
  N="$P/corc-the-cyborg"
  DATA="$H/Library/Application Support/corc-the-cyborg"
  BIN="$W/bin"
  mkdir -p "$W/flags" "$W/tmp" "$W/gh-config" "$BIN" "$P" "$DATA/run" "$W/remote"
  : >"$W/calls.log"
  printf 'command-os\n' >"$W/github-name"
  printf 'saved session: %s\n' "$R" >"$DATA/store.txt"
  ln -s "$jq_path" "$BIN/jq"
  write_fakes
  wgit init -q --bare "$W/remote/command-os.git"
  wgit init -q -b main "$R"
  mkdir -p "$R/Scripts"
  cp "$script" "$R/Scripts/rename-code-folder.sh"
  printf 'x\n' >"$R/README.md"
  wgit -C "$R" add -A
  wgit -C "$R" commit -q -m first
  wgit -C "$R" config remote.origin.url https://github.com/chase-jepson/command-os.git
  wgit -C "$R" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
  wgit -C "$R" config url."$W/remote/command-os.git".insteadOf https://github.com/chase-jepson/command-os.git
  wgit -C "$R" push -q origin main
  wgit -C "$R" worktree add -q -b cos/fix-1 "$P/command-os.worktrees/fix-1" main
  wgit -C "$R" worktree add -q -b lane "$P/command-os-lanes/lane-wt" main
  wgit -C "$P/command-os-lanes/lane-wt" push -q origin lane
  # Claude's folders: the main one under the older lowercase ~/projects spelling (the same folder on this
  # volume), the copy's, and a lane's (left as it is).
  mkdir -p "$H/.claude/projects/$(enc "$H/projects/command-os")" \
    "$H/.claude/projects/$(enc "$P/command-os.worktrees/fix-1")" \
    "$H/.claude/projects/$(enc "$P/command-os-lanes/lane-wt")" \
    "$H/.claude/skills/rotate" "$H/.claude/rules/projects"
  printf 'memory\n' >"$H/.claude/projects/$(enc "$H/projects/command-os")/notes.md"
  cat >"$H/.claude/settings.json" <<EOF
{
  "permissions": {
    "additionalDirectories": [
      "$P/command-os",
      "$P/command-os-lanes",
      "$P/command-os-other"
    ]
  },
  "note": "leave $P/command-osx alone"
}
EOF
  printf 'Tools: ~/Projects/command-os/docs/handoffs/orc-tools/\nLanes: ~/projects/command-os-lanes/scratch\n' \
    >"$H/.claude/skills/rotate/SKILL.md"
  printf -- '- Replaced by CommandOS (`~/projects/command-os`, working name).\n' \
    >"$H/.claude/rules/projects/personal-projects.md"
}

# The script's environment: only the world's.
script_env() {
  env -i HOME="$H" PATH="$BIN:$system_path" TMPDIR="$W/tmp/" LC_ALL=C GH_CONFIG_DIR="$W/gh-config" \
    CORC_REKEY_APP="${APP_UNDER_TEST:-$BIN/fake-app}" CORC_APP_NAMES="corcfake$$" ${EXTRA_ENV:-} "$@"
}
# run_script [args]: runs the repo's script from the folder above it; sets OUT and RC. EXTRA_ENV adds NAME=value
# words to its environment.
run_script() { run_script_at "$R/Scripts/rename-code-folder.sh" "$@"; }
run_script_at() {
  local path="$1"
  shift
  set +e
  OUT="$(cd "$P" && script_env bash "$path" "$@" 2>&1)"
  RC=$?
  set -e
  [ -z "${SHOW:-}" ] || printf '%s\n[exit %s]\n' "$OUT" "$RC"
}
# Runs the indented lines after the line $1 in OUT, as Chase pastes them, from the folder above the repo, with
# the world's environment; sets OUT and RC to what they printed.
paste_lines() {
  local lines
  lines="$(printf '%s\n' "$OUT" | sed -n "/^$1/,\$p" | sed '1d' | sed -n '/^  /!q;s/^  //p')"
  set +e
  OUT="$(cd "$P" && script_env bash -c "$lines" 2>&1)"
  RC=$?
  set -e
  [ -z "${SHOW:-}" ] || printf '%s\n[exit %s]\n' "$OUT" "$RC"
}

has() { printf '%s' "$OUT" | grep -qF -- "$1"; }
# The number of the first line of OUT that matches the pattern $1, or nothing (never a stop of the harness).
line_no() { { printf '%s\n' "$OUT" | grep -n -- "$1" || true; } | head -n 1 | cut -d: -f1; }
# Runs --go <plan> in a process group of its own, sends INT to the whole group (a Ctrl-C in the terminal) once the
# marker $2 is there, and sets OUT and RC. A background job starts with INT ignored (and a shell can't trap a signal
# ignored at its start), so the job gets INT's default back first, as a terminal's foreground run has it.
ctrl_c_at() { signal_at "$1" "$2" INT group; }
# signal_at <plan> <marker> <signal> <group|app>: the same, sending <signal> to the whole group, or to the fake app
# alone (its pid is in flags/app-pid).
signal_at() {
  local pid target
  (cd "$P" && exec env -i HOME="$H" PATH="$BIN:$system_path" TMPDIR="$W/tmp/" LC_ALL=C GH_CONFIG_DIR="$W/gh-config" \
    CORC_REKEY_APP="$BIN/fake-app" CORC_APP_NAMES="corcfake$$" \
    perl -e '$SIG{INT} = "DEFAULT"; setpgrp(0, 0); exec @ARGV' bash "$R/Scripts/rename-code-folder.sh" --go "$1") >"$W/bg.out" 2>&1 &
  pid=$!
  for _ in $(seq 200); do [ -e "$W/flags/$2" ] && break; sleep 0.05; done
  if [ "$4" = app ]; then target="$(cat "$W/flags/app-pid")"; else target="-$pid"; fi
  kill -"$3" -- "$target" 2>/dev/null || true
  set +e
  wait "$pid"
  RC=$?
  set -e
  OUT="$(cat "$W/bg.out")"
  [ -z "${SHOW:-}" ] || printf '%s\n[exit %s]\n' "$OUT" "$RC"
}
calls() { paste -sd '|' "$W/calls.log"; }
plan_dir() { { find "$DATA/migration" -maxdepth 1 -name 'code-folder-move-*' -type d 2>/dev/null || true; } | sort | tail -n 1; }

# Every file and folder of the world, with what it is, but the call log, the saved plans and the temp folder
# (and the backups an undo leaves beside each file, with UNDONE=1).
snapshot() {
  (cd "$W" && find . \( -path ./tmp -o -path ./calls.log -o -path ./bg.out -o -path './fakehome/Library/Application Support/corc-the-cyborg/migration' \) -prune \
    -o -print | LC_ALL=C sort | while IFS= read -r path; do
      if [ -n "${UNDONE:-}" ]; then case "$path" in *.before-move-*) continue ;; esac; fi
      if [ -L "$path" ]; then printf '%s link\n' "$path"
      elif [ -f "$path" ]; then printf '%s %s\n' "$path" "$(shasum -a 256 "$path" | cut -c1-16)"
      else printf '%s %s\n' "$path" "$(stat -f %i "$path")"; fi
    done)
}
# The same, the saved plans included (a stop that made a plan folder removes it).
full_snapshot() {
  (cd "$W" && find . \( -path ./tmp -o -path ./calls.log \) -prune -o -print | LC_ALL=C sort | while IFS= read -r path; do
    if [ -L "$path" ]; then printf '%s link\n' "$path"
    elif [ -f "$path" ]; then printf '%s %s\n' "$path" "$(shasum -a 256 "$path" | cut -c1-16)"
    else printf '%s %s\n' "$path" "$(stat -f %i "$path")"; fi
  done)
}

# expect_refusal <case> <message part>: the script stops with exit 2 before any change, and gh renames nothing.
expect_refusal() {
  if [ "$RC" != 2 ] || ! has "$2" || ! has "Nothing was changed."; then
    fail "$1: expected exit 2 with \"$2\", got $RC: $OUT"
  elif [ "$(snapshot)" != "$BEFORE" ]; then
    fail "$1: something changed: $(diff <(printf '%s\n' "$BEFORE") <(snapshot) | head -5)"
  elif grep -q 'repo rename' "$W/calls.log" || grep -q '^app go' "$W/calls.log"; then
    fail "$1: the app or GitHub was asked to change: $(calls)"
  else
    pass "$1"
  fi
}

# expect_go_refusal <case> <message part>: as expect_refusal, for a refusal that may follow another run's changes:
# it ends "This --go changed nothing.", never "Nothing was changed.".
expect_go_refusal() {
  if [ "$RC" != 2 ] || ! has "$2" || ! has "This --go changed nothing." || has "Nothing was changed."; then
    fail "$1: expected exit 2 with \"$2\" and \"This --go changed nothing.\", got $RC: $OUT"
  elif [ "$(snapshot)" != "$BEFORE" ]; then
    fail "$1: something changed: $(diff <(printf '%s\n' "$BEFORE") <(snapshot) | head -5)"
  elif grep -q 'repo rename' "$W/calls.log" || grep -q '^app go' "$W/calls.log"; then
    fail "$1: the app or GitHub was asked to change: $(calls)"
  else
    pass "$1"
  fi
}

# A stop after the app's re-key started: no undo of a folder, the record named, the lines that finish the run.
expect_finish_text() {
  has "GitHub was not changed." && has "Corc the Cyborg's re-key ran, or started" && has "Do not move the folders back." \
    && has "Its record: $DATA/migration/move-" && has "paste these two lines:" \
    && has "bash $N/Scripts/rename-code-folder.sh --go" && ! has "To undo" && ! printf '%s' "$OUT" | grep -q '&& mv '
}

# Everything where the plan puts it, GitHub renamed, the remote set.
fully_moved() {
  [ ! -e "$R" ] && [ -d "$N/.git" ] && [ -d "$P/corc-the-cyborg.worktrees/fix-1" ] && [ -d "$P/corc-the-cyborg-lanes/lane-wt" ] \
    && [ "$(wgit -C "$P/corc-the-cyborg.worktrees/fix-1" rev-parse --path-format=absolute --git-common-dir)" = "$N/.git" ] \
    && [ -f "$H/.claude/projects/$(enc "$N")/notes.md" ] && [ "$(cat "$W/github-name")" = corc-the-cyborg ] \
    && [ "$(wgit -C "$N" config --get remote.origin.url)" = https://github.com/chase-jepson/corc-the-cyborg.git ] \
    && [ "$(grep -c 're-keyed part 1' "$DATA/store.txt")" = 1 ] && [ "$(grep -c 're-keyed part 2' "$DATA/store.txt")" = 1 ]
}

# --- The sentinel: the real gh is out of reach -----------------------------------------------------------------
if want sentinel; then
  world sentinel
  found="$(env -i PATH="$BIN:$system_path" bash -c 'type -a gh' 2>&1)"
  if [ "$found" = "gh is $BIN/gh" ] && ! grep -nE '(/[A-Za-z0-9._-]+)+/gh([[:space:]]|$)' "$script" >/dev/null \
    && ! grep -q '/''Users/' "$script"; then
    pass "sentinel: the only gh on the script's PATH is the fake, and the script names no gh path and no home path"
  else
    fail "sentinel: gh resolves to [$found], or the script names a gh path or a home path"
  fi
fi

# --- The dry run, then --go, then --go again --------------------------------------------------------------------
if want main; then
  world main
  BEFORE="$(snapshot)"
  run_script
  dir="$(plan_dir)"
  if [ "$RC" != 0 ] || ! has "It changes nothing." || ! has "Move $R to $N" \
    || ! has "Rename Claude's folder $(enc "$H/projects/command-os") to $(enc "$N")" \
    || ! has "(Claude's folder $(enc "$P/command-os-lanes/lane-wt") stays as it is.)" \
    || ! has "Repair the links of 2 worktree(s)" || ! has "Corc the Cyborg re-keys 1 saved item (fake)." \
    || ! has "Last of the local steps: Corc the Cyborg re-keys its saved state" \
    || ! has "+      \"$N\"," || ! has "rename the repo on GitHub, chase-jepson/command-os to chase-jepson/corc-the-cyborg" \
    || ! has "Left as it is: $H/.claude/settings.json:6: \"$P/command-os-other\"" \
    || ! has "Claude keeps its own settings for the old path in ~/.claude.json" || has "corc-move-project: format" \
    || ! has "Keep Corc the Cyborg quit until this run is done."; then
    fail "dry run: exit $RC, or a plan line is missing: $OUT"
  elif [ "$(snapshot)" != "$BEFORE" ] \
    || [ "$(calls)" != "gh auth token |gh repo view chase-jepson/command-os|gh repo view chase-jepson/corc-the-cyborg|app dry-run" ]; then
    fail "dry run: it changed something, or called [$(calls)]"
  elif [ -z "$dir" ] || [ "$(shasum -a 256 "$dir/plan.txt" | cut -d ' ' -f 1)" != "$(cat "$dir/plan.sha256")" ] \
    || [ "$(grep -c '^claude	' "$dir/plan.txt")" != 2 ]; then
    fail "dry run: no plan saved with its SHA-256, or not one Claude move per folder: $(cat "$dir/plan.txt" 2>/dev/null)"
  else
    pass "dry run: checks, prints the whole plan (Corc the Cyborg's re-key last), saves it with its SHA-256 and changes nothing"
  fi
  # MV1 #3: the main Claude folder is spelled two ways (the path's and the older lowercase name on disk): one folder
  # by inode, moved once.
  if [ "$(grep -c "^claude	$(enc "$H/projects/command-os")	" "$dir/plan.txt")" = 1 ]; then
    pass "inode: two spellings of one Claude folder are one move"
  else
    fail "inode: the main Claude folder is not exactly one move: $(grep '^claude' "$dir/plan.txt")"
  fi
  ran="$(head -1 "$dir/ran-from.txt" 2>/dev/null || true)"
  case "$ran" in
    "$W/tmp/"*) if [ -e "$ran" ]; then fail "temp copy: $ran was left behind"; else pass "temp copy: the dry run ran from a copy outside the repo, removed after"; fi ;;
    *) fail "temp copy: the dry run ran from $ran" ;;
  esac

  : >"$W/calls.log"
  run_script --go "$dir"
  settings="$H/.claude/settings.json"
  moved_line="$(line_no "^Moved $R to")"
  changed_line="$(line_no "^Changed $settings")"
  app_line="$(line_no "^Corc the Cyborg re-keyed its saved state.")"
  if [ "$RC" != 0 ] || ! has "Every local step is done and checked." || ! has "Done. Start new sessions from $N"; then
    fail "go: exit $RC: $OUT"
  elif ! fully_moved || wgit -C "$N" worktree list --porcelain | grep -q prunable \
    || [ ! -d "$H/.claude/projects/$(enc "$P/command-os-lanes/lane-wt")" ] || [ -e "$P/command-os.worktrees" ]; then
    fail "go: the folders, links, Claude's folders, the store or GitHub are not as planned: $OUT"
  elif ! jq -e --arg p "$P" '.permissions.additionalDirectories == [$p + "/corc-the-cyborg", $p + "/corc-the-cyborg-lanes", $p + "/command-os-other"] and .note == "leave " + $p + "/command-osx alone"' "$settings" >/dev/null \
    || ! grep -q "$P/command-os\"" "$(ls "$settings".before-move-* | head -1)" \
    || [ "$(cat "$H/.claude/skills/rotate/SKILL.md")" != "$(printf 'Tools: ~/Projects/corc-the-cyborg/docs/handoffs/orc-tools/\nLanes: ~/projects/corc-the-cyborg-lanes/scratch')" ] \
    || [ "$(cat "$H/.claude/rules/projects/personal-projects.md")" != '- Replaced by CommandOS (`~/projects/corc-the-cyborg`, working name).' ]; then
    fail "go: the home-config edits or their backups are not as planned: $(cat "$settings")"
  elif [ -z "$moved_line" ] || [ -z "$changed_line" ] || [ -z "$app_line" ] || [ "$moved_line" -ge "$changed_line" ] \
    || [ "$changed_line" -ge "$app_line" ]; then
    fail "go: the local steps are not in order (folders, edits, then Corc the Cyborg's re-key last): $OUT"
  elif [ "$(grep -E '^(app go|gh repo rename)' "$W/calls.log" | paste -sd '|' -)" != "app go|gh repo rename corc-the-cyborg" ]; then
    fail "go: the calls are not in order (local steps, then GitHub): $(calls)"
  else
    pass "go: moves, repairs, renames Claude's folders, edits the home config with backups, re-keys the app last, then GitHub"
  fi

  AFTER="$(snapshot)"
  : >"$W/calls.log"
  run_script_at "$N/Scripts/rename-code-folder.sh" --go "$dir"
  if [ "$RC" = 0 ] && has "Nothing to do: the saved plan in $dir already ran to the end." && [ "$(snapshot)" = "$AFTER" ] \
    && [ ! -s "$W/calls.log" ]; then
    pass "go twice: the second run changes nothing and calls nothing"
  else
    fail "go twice: exit $RC, or something changed: $OUT"
  fi
  run_script_at "$N/Scripts/rename-code-folder.sh"
  if [ "$RC" = 0 ] && has "Nothing to do: the code folder is already $N, and its saved plan ran to the end"; then
    pass "dry run after the run: says the rename is done"
  else
    fail "dry run after the run: exit $RC: $OUT"
  fi
fi

# --- --go refuses a store that changed after the dry run ----------------------------------------------------------
if want changed; then
  world changed
  run_script
  dir="$(plan_dir)"
  printf 'saved session: another\n' >>"$DATA/store.txt"
  BEFORE="$(snapshot)"
  run_script --go "$dir"
  expect_refusal "changed store: --go refuses before any change" "something changed since the dry run"
fi

if want tampered; then
  world tampered
  run_script
  dir="$(plan_dir)"
  printf 'folder\t/private/tmp/x\t/private/tmp/y\t1:1\n' >>"$dir/plan.txt"
  BEFORE="$(snapshot)"
  run_script --go "$dir"
  expect_refusal "tampered plan: --go refuses a plan edited after it was saved" "the saved plan was changed after it was saved"
fi

# --- A precondition that fails stops before the first change ------------------------------------------------------
if want dirty; then
  world dirty
  printf 'wip\n' >"$P/command-os.worktrees/fix-1/wip.txt"
  BEFORE="$(snapshot)"
  run_script
  expect_refusal "dirty worktree: the dry run stops" "command-os.worktrees/fix-1 has changes that are not committed"
fi

if want unpushed; then
  world unpushed
  run_script
  dir="$(plan_dir)"
  wgit -C "$P/command-os-lanes/lane-wt" commit -q --allow-empty -m "not pushed"
  BEFORE="$(snapshot)"
  run_script --go "$dir"
  expect_refusal "unpushed commit: --go stops" "command-os-lanes/lane-wt has commits that are not pushed"
fi

if want signed-out; then
  world signed-out
  : >"$W/flags/gh-signed-out"
  BEFORE="$(snapshot)"
  run_script
  expect_refusal "gh signed out: the dry run stops" "gh is not signed in. Run gh auth login"
fi

# L-12: GitHub out of reach is not "not signed in".
if want unreachable; then
  world unreachable
  : >"$W/flags/gh-unreachable"
  BEFORE="$(snapshot)"
  run_script
  if has "gh is not signed in"; then
    fail "GitHub out of reach: told as \"not signed in\": $OUT"
  else
    expect_refusal "GitHub out of reach: the dry run stops, and says so" "GitHub could not be reached, or it would not show chase-jepson/command-os. gh said: error connecting to api.github.com"
  fi
fi

# L-10: a taken new name, and an account without the admin right, show in the dry run.
if want new-taken; then
  world new-taken
  : >"$W/flags/gh-new-taken"
  BEFORE="$(snapshot)"
  run_script
  expect_refusal "the new name taken on GitHub: the dry run stops" "the name chase-jepson/corc-the-cyborg is already taken on GitHub."
fi

if want no-admin; then
  world no-admin
  : >"$W/flags/gh-no-admin"
  BEFORE="$(snapshot)"
  run_script
  expect_refusal "no admin right on GitHub: the dry run stops" "a rename needs the admin right, and it has WRITE."
fi

if want app-lock; then
  world app-lock
  touch "$DATA/run/agent.lock"
  perl -MFcntl=:flock -e 'open(my $f, "<", $ARGV[0]) or die; flock($f, LOCK_EX) or die; open(my $r, ">", $ARGV[1]); close $r; sleep 60' \
    "$DATA/run/agent.lock" "$W/flags/locked" &
  helpers="$helpers $!"
  for _ in $(seq 100); do [ -e "$W/flags/locked" ] && break; sleep 0.05; done
  BEFORE="$(snapshot)"
  run_script
  expect_refusal "app running (its data lock held): the dry run stops" "Corc the Cyborg holds its data folder's lock"
  stop_helpers
fi

# The process found is named (L-5: never "Corc the Cyborg" for another name).
if want app-name; then
  world app-name
  # A copied system binary is killed by macOS, so a small one is built (its process name is its file name).
  printf '#include <unistd.h>\nint main(void) { sleep(60); return 0; }\n' >"$W/fake-app.c"
  cc -o "$W/corcfake$$" "$W/fake-app.c"
  "$W/corcfake$$" &
  helpers="$helpers $!"
  BEFORE="$(snapshot)"
  run_script
  expect_refusal "app running (by name): the dry run stops, naming it" "corcfake$$ is running. Quit it"
  stop_helpers
fi

# S-3: a program inside the code folder is a warning in the dry run (the plan is saved), and stops --go.
if want busy; then
  world busy
  # Ready only once it is in the folder (the marker comes after the cd).
  (cd "$P/command-os-lanes/lane-wt" && : >"$W/flags/busy-ready" && exec sleep 60) &
  helpers="$helpers $!"
  for _ in $(seq 200); do [ -e "$W/flags/busy-ready" ] && break; sleep 0.05; done
  run_script
  dir="$(plan_dir)"
  if [ "$RC" = 0 ] && has "Warning: Before --go: these programs work inside the code folder, its .worktrees folder or its -lanes folder" \
    && has "sleep in $P/command-os-lanes/lane-wt" && [ -n "$dir" ] && [ -f "$dir/plan.sha256" ]; then
    pass "a program inside the code folder: the dry run warns and still saves the plan"
  else
    fail "a program inside the code folder: the dry run: exit $RC: $OUT"
  fi
  BEFORE="$(snapshot)"
  run_script --go "$dir"
  expect_refusal "a program inside the code folder: --go stops" "these programs work inside the code folder"
  stop_helpers
fi

if want new-there; then
  world new-there
  mkdir -p "$P/corc-the-cyborg-lanes"
  BEFORE="$(snapshot)"
  run_script
  expect_refusal "a new folder already there: the dry run stops" "$P/corc-the-cyborg-lanes is already there."
fi

if want claude-target; then
  world claude-target
  mkdir -p "$H/.claude/projects/$(enc "$N")"
  BEFORE="$(snapshot)"
  run_script
  expect_refusal "Claude already has the new folder: the dry run stops" "Claude already has a folder for $N"
fi

if want two-data; then
  world two-data
  mkdir -p "$H/Library/Application Support/CommandOS"
  BEFORE="$(snapshot)"
  run_script
  expect_refusal "two app data folders: the dry run stops" "two data folders of Corc the Cyborg are there"
fi

if want origin; then
  world origin
  wgit -C "$R" config remote.origin.url https://example.invalid/chase-jepson/command-os.git
  BEFORE="$(snapshot)"
  run_script
  expect_refusal "an origin that is not on GitHub: the dry run stops" "origin is not a GitHub repo named command-os"
fi

if want prunable; then
  world prunable
  rm -rf "$P/command-os-lanes/lane-wt"
  BEFORE="$(snapshot)"
  run_script
  expect_refusal "a missing worktree: the dry run stops" "the worktree $P/command-os-lanes/lane-wt is missing"
fi

# S-4: the app's mode, checked and time-bounded. A build without the mode is never started.
if want wrong-app; then
  world wrong-app
  APP_UNDER_TEST="$BIN/gui-app"
  BEFORE="$(snapshot)"
  run_script
  APP_UNDER_TEST=""
  if grep -q 'a window opens' "$W/calls.log"; then
    fail "an app without the re-key mode: it was started: $(calls)"
  else
    expect_refusal "an app without the re-key mode: the dry run stops without starting it" "has no re-key mode (--corc-move-project)"
  fi
fi

if want wrong-line; then
  world wrong-line
  : >"$W/flags/app-no-marker"
  BEFORE="$(full_snapshot)"
  run_script
  if [ "$RC" = 2 ] && has "Corc the Cyborg's dry run did not answer as its re-key mode does (exit 0; its first line: Corc the Cyborg 1.0)" \
    && [ "$(full_snapshot)" = "$BEFORE" ]; then
    pass "an app whose first line is not the mode's: the dry run stops, and removes the plan folder it made"
  else
    fail "an app whose first line is not the mode's: exit $RC: $OUT"
  fi
fi

if want hang; then
  world hang
  : >"$W/flags/app-dry-hangs"
  BEFORE="$(full_snapshot)"
  EXTRA_ENV="CORC_APP_TIME_LIMIT=2"
  started="$(date +%s)"
  run_script
  EXTRA_ENV=""
  if [ "$RC" = 2 ] && has "Stopped: Corc the Cyborg's dry run did not end within 2 seconds, so it was stopped." \
    && has "To give it longer, put CORC_APP_TIME_LIMIT=4 before bash in the line below." \
    && has "  bash $R/Scripts/rename-code-folder.sh" \
    && ! has "Alarm clock" && ! has "Killed" \
    && [ "$(($(date +%s) - started))" -lt 20 ] && [ "$(full_snapshot)" = "$BEFORE" ] && has "Nothing was changed."; then
    pass "an app that hangs: stopped at its time limit; the dry run stops, and removes the plan folder it made"
  else
    fail "an app that hangs: exit $RC: $OUT"
  fi
fi

if want bad-sha; then
  world bad-sha
  : >"$W/flags/app-bad-sha"
  BEFORE="$(full_snapshot)"
  run_script
  if [ "$RC" = 2 ] && has "Corc the Cyborg's dry run saved no plan hash" && [ "$(full_snapshot)" = "$BEFORE" ]; then
    pass "an app plan without a hash: the dry run stops (never \"null\" in the plan), and removes the plan folder"
  else
    fail "an app plan without a hash: exit $RC: $OUT"
  fi
fi

# L-2: a planned copy of an edited file that changed after the dry run stops --go before the first change.
if want planned-copy; then
  world planned-copy
  run_script
  dir="$(plan_dir)"
  n="$(awk -F '\t' -v f="$H/.claude/settings.json" '$1 == "edit" && $2 == f { print $5 }' "$dir/plan.txt" 2>/dev/null || true)"
  printf 'more\n' >>"$dir/edits/$n.new"
  BEFORE="$(snapshot)"
  run_script --go "$dir"
  expect_refusal "a planned copy changed after the dry run: --go stops before the first change" \
    "the planned copy of $H/.claude/settings.json changed after the plan was saved"
fi

# An ambient GIT_DIR (a hook, another session) never points the script at another repo.
if want git-dir; then
  world git-dir
  EXTRA_ENV="GIT_DIR=$W/remote/command-os.git"
  run_script
  EXTRA_ENV=""
  if [ "$RC" = 0 ] && has "Move $R to $N"; then
    pass "an ambient GIT_DIR: the script still plans its own repo"
  else
    fail "an ambient GIT_DIR: exit $RC: $OUT"
  fi
fi

# L-3: a CORC_RENAME_COPY from the caller never makes the repo's own script the copy that is removed.
if want copy-env; then
  world copy-env
  EXTRA_ENV="CORC_RENAME_COPY=1"
  run_script
  EXTRA_ENV=""
  if [ "$RC" = 0 ] && [ -f "$R/Scripts/rename-code-folder.sh" ] && [ -z "$(ls "$W/tmp")" ]; then
    pass "CORC_RENAME_COPY from the caller: the repo's script stays, and only the temp copy is removed"
  else
    fail "CORC_RENAME_COPY from the caller: exit $RC, script there: $([ -f "$R/Scripts/rename-code-folder.sh" ] && echo yes || echo no): $OUT"
  fi
fi

# A home-config file that is a link is listed for a hand edit, never replaced.
if want link; then
  world link
  mv "$H/.claude/settings.json" "$W/settings-elsewhere.json"
  ln -s "$W/settings-elsewhere.json" "$H/.claude/settings.json"
  run_script
  dir="$(plan_dir)"
  run_script --go "$dir"
  if [ "$RC" = 0 ] && [ -L "$H/.claude/settings.json" ] && grep -q "$P/command-os\"" "$W/settings-elsewhere.json" \
    && grep -q '^edit-link	' "$dir/plan.txt"; then
    pass "a linked settings file: listed for a hand edit and left as it is"
  else
    fail "a linked settings file: exit $RC: $OUT"
  fi
fi

# --- Chase's answer: every form of the old names in the home config ---------------------------------------------
if want forms; then
  world forms
  c="$H/.claude"
  mkdir -p "$c/skills/rotate/cache" "$c/skills/rotate/.git" "$c/agents" "$c/commands" "$c/plugins/p" "$H/.codex"
  # @P@ is the world's Projects folder; $HOME and ${HOME} stay as written.
  cat >"$W/claude-md.in" <<'EOF'
# Global
- Code: ~/Projects/command-os and $HOME/Projects/command-os/App and ${HOME}/Projects/command-os.
- Full: @P@/command-os/docs
- Lanes: ~/Projects/command-os-lanes/scratch; copies: ~/Projects/command-os.worktrees/fix-1
- Repo: https://github.com/chase-jepson/command-os.git and chase-jepson/command-os
- Prose: see command-os. Also (command-os), `command-os`, "command-os", 'command-os', command-os, end
- Name at the end of a line: command-os
- CommandOS is the app. CommandOS's menu. The CommandOS orchestrator. Built CommandOS.
- Keep: CommandOSShell, command-os-old, my-command-os, command-osx, command-os_backup, Command-OS, COMMANDOS, commandos.settings.theme
- Keep: App/CommandOS.xcodeproj, -scheme CommandOS, -target CommandOS, import CommandOS, Application Support/CommandOS/, CommandOS.app, dev.CommandOS
EOF
  cat >"$W/claude-md.want" <<'EOF'
# Global
- Code: ~/Projects/corc-the-cyborg and $HOME/Projects/corc-the-cyborg/App and ${HOME}/Projects/corc-the-cyborg.
- Full: @P@/corc-the-cyborg/docs
- Lanes: ~/Projects/corc-the-cyborg-lanes/scratch; copies: ~/Projects/corc-the-cyborg.worktrees/fix-1
- Repo: https://github.com/chase-jepson/corc-the-cyborg.git and chase-jepson/corc-the-cyborg
- Prose: see corc-the-cyborg. Also (corc-the-cyborg), `corc-the-cyborg`, "corc-the-cyborg", 'corc-the-cyborg', corc-the-cyborg, end
- Name at the end of a line: corc-the-cyborg
- Corc is the app. Corc's menu. The Corc orchestrator. Built Corc.
- Keep: CommandOSShell, command-os-old, my-command-os, command-osx, command-os_backup, Command-OS, COMMANDOS, commandos.settings.theme
- Keep: App/CommandOS.xcodeproj, -scheme CommandOS, -target CommandOS, import CommandOS, Application Support/CommandOS/, CommandOS.app, dev.CommandOS
EOF
  sed "s#@P@#$P#g" "$W/claude-md.in" >"$c/CLAUDE.md"
  sed "s#@P@#$P#g" "$W/claude-md.want" >"$W/claude-md.expected"
  cat >"$c/settings.json" <<EOF
{
  "permissions": {
    "allow": ["Bash(cd $P/command-os && git status)"],
    "additionalDirectories": ["$P/command-os", "$P/command-os-lanes", "$P/command-os-other"]
  },
  "projects": { "$P/command-os": { "trusted": true } },
  "note": "leave $P/command-osx alone",
  "n": 1.50
}
EOF
  sed "s#$P/command-os\([\" ]\)#$P/corc-the-cyborg\1#g; s#$P/command-os-lanes#$P/corc-the-cyborg-lanes#" "$c/settings.json" >"$W/settings.expected"
  printf '{"env": {"ROOT": "~/Projects/command-os"}}\n' >"$c/settings.local.json"
  printf 'Read ~/Projects/command-os/docs/ROADMAP.md. The project is command-os.\n' >"$c/rules/read.md"
  printf 'Tools: ~/Projects/command-os/docs/handoffs/orc-tools/\n' >"$c/skills/rotate/SKILL.md"
  printf 'old command-os\n' >"$c/skills/rotate/SKILL.md.before-move-20260101-000000"
  printf 'old command-os\n' >"$c/skills/rotate/.SKILL.md.move-20260101-000000"
  printf 'cached command-os\n' >"$c/skills/rotate/cache/notes.md"
  printf 'url = https://github.com/chase-jepson/command-os\n' >"$c/skills/rotate/.git/config"
  perl -e 'print "command-os\n" x 100000' >"$c/skills/big.md"
  printf 'command-os\0binary\n' >"$c/skills/bin.dat"
  printf 'outside command-os\n' >"$W/outside.md"
  ln -s "$W/outside.md" "$c/skills/linked.md"
  printf 'The CommandOS agent works in ~/Projects/command-os.\n' >"$c/agents/a.md"
  printf 'cd ~/Projects/command-os\n' >"$c/commands/c.md"
  printf 'plugin command-os\n' >"$c/plugins/p/README.md"
  printf 'lane memory command-os\n' >"$c/projects/$(enc "$P/command-os-lanes/lane-wt")/memory.md"
  printf '{"projects": {"%s": {}}}\n' "$P/command-os" >"$H/.claude.json"
  printf 'Repo: ~/Projects/command-os (CommandOS).\n' >"$H/.codex/AGENTS.md"
  printf '[projects."%s"]\ntrust_level = "trusted"\n' "$P/command-os" >"$H/.codex/config.toml"
  untouched="$c/skills/rotate/SKILL.md.before-move-20260101-000000 $c/skills/rotate/.SKILL.md.move-20260101-000000 $c/skills/rotate/cache/notes.md $c/skills/rotate/.git/config $c/skills/big.md $c/skills/bin.dat $W/outside.md $c/plugins/p/README.md $c/projects/$(enc "$P/command-os-lanes/lane-wt")/memory.md $H/.claude.json"
  sums_before="$(for f in $untouched; do shasum -a 256 "$f"; done)"
  run_script
  dir="$(plan_dir)"
  if [ "$RC" != 0 ] || ! has "Change $c/CLAUDE.md (a backup is kept beside it):" \
    || ! has "+- Corc is the app. Corc's menu. The Corc orchestrator. Built Corc." \
    || ! has "Left as it is: $c/CLAUDE.md:9: - Keep: CommandOSShell, command-os-old, my-command-os, command-osx, command-os_backup, Command-OS, COMMANDOS, commandos.settings.theme (part of a longer name, another spelling)" \
    || ! has "Left as it is: $c/CLAUDE.md:10: - Keep: App/CommandOS.xcodeproj, -scheme CommandOS, -target CommandOS, import CommandOS, Application Support/CommandOS/, CommandOS.app, dev.CommandOS (a path part, a build target, a file name, an id)" \
    || ! has "(Over 1 MB, so not read or changed: $c/skills/big.md.)" \
    || ! has "(Not a text file, so not read or changed: $c/skills/bin.dat.)" \
    || ! has "(A link, so not changed; edit it by hand: $c/skills/linked.md.)" \
    || has "SKILL.md.before-move" || has ".SKILL.md.move-" || has "cache/notes.md" || has ".git/config" || has "plugins/p" \
    || has "$c/projects/" || has "$H/.claude.json:"; then
    fail "home-config forms: the dry run's diff, skips or leftover list are not as planned: exit $RC: $OUT"
  else
    pass "home-config forms: the dry run shows each file's diff, what it does not read, and what it leaves, with why"
  fi
  run_script --go "$dir"
  if [ "$RC" != 0 ]; then
    fail "home-config forms: --go: exit $RC: $OUT"
  elif ! cmp -s "$c/CLAUDE.md" "$W/claude-md.expected"; then
    fail "home-config forms: CLAUDE.md: $(diff "$W/claude-md.expected" "$c/CLAUDE.md")"
  elif ! cmp -s "$c/settings.json" "$W/settings.expected"; then
    fail "home-config forms: settings.json is not edited in place: $(diff "$W/settings.expected" "$c/settings.json")"
  elif [ "$(cat "$c/settings.local.json")" != '{"env": {"ROOT": "~/Projects/corc-the-cyborg"}}' ] \
    || [ "$(cat "$c/rules/read.md")" != 'Read ~/Projects/corc-the-cyborg/docs/ROADMAP.md. The project is corc-the-cyborg.' ] \
    || [ "$(cat "$c/skills/rotate/SKILL.md")" != 'Tools: ~/Projects/corc-the-cyborg/docs/handoffs/orc-tools/' ] \
    || [ "$(cat "$c/agents/a.md")" != 'The Corc agent works in ~/Projects/corc-the-cyborg.' ] \
    || [ "$(cat "$c/commands/c.md")" != 'cd ~/Projects/corc-the-cyborg' ] \
    || [ "$(cat "$H/.codex/AGENTS.md")" != 'Repo: ~/Projects/corc-the-cyborg (Corc).' ] \
    || [ "$(cat "$H/.codex/config.toml")" != "$(printf '[projects."%s"]\ntrust_level = "trusted"' "$N")" ]; then
    fail "home-config forms: a file in the set is not as planned"
  elif [ "$(for f in $untouched; do shasum -a 256 "$f"; done)" != "$sums_before" ]; then
    fail "home-config forms: a file outside the set (a backup, a temporary, a cache, .git, over 1 MB, binary, a link's target, plugins, projects, ~/.claude.json) changed"
  else
    pass "home-config forms: every whole-name form changed, every must-not-change case left, settings.json edited in place"
  fi
fi

# corc's L12 call: CommandOS → Corc only in Markdown prose; never in a code span, a fenced block, JSON, TOML or a
# script (listed). Also: a CR at a line's end (L2), a hard link (L4), the folders not read (L8), a link into the
# moved folder (L9).
if want code-config; then
  world code-config
  c="$H/.claude"
  mkdir -p "$c/skills/rotate/cache" "$c/skills/git-history-tools" "$H/.codex"
  printf '%s\n' '# Global' '- CommandOS is the app.' '- Start it: `open -a CommandOS`, or ``CommandOS `x` `` here.' \
    '```bash' 'open -a CommandOS' '```' '- After the block, CommandOS again.' >"$c/CLAUDE.md"
  printf '%s\n' '# Global' '- Corc is the app.' '- Start it: `open -a CommandOS`, or ``CommandOS `x` `` here.' \
    '```bash' 'open -a CommandOS' '```' '- After the block, Corc again.' >"$W/claude-md.expected"
  # SHOULD-1's probes (corc's conservative rule): only a line that is surely prose changes.
  probes() {
    printf '%s\n' '1. Numbered:' '    ```' 'CommandOS run inside' '    open -a CommandOS' '    ```' "2. Then $1 works." \
      '    open -a CommandOS' '```inline``` code, then prose' "- After the inline: $1." \
      'A span over two lines: `open -a' 'CommandOS` ends here.' 'Use <code>open -a CommandOS</code> to start.' \
      '<PRE class="x">' 'open -a CommandOS' '</pre>' '<kbd>CommandOS</kbd> and <samp>CommandOS</samp>' \
      '``inline`` CommandOS at a line start.' "- Prose after it: $1." '~~~' 'CommandOS in tildes' '~~~' \
      '	tabbed CommandOS' "- The end: $1."
  }
  probes CommandOS >>"$c/CLAUDE.md"
  probes Corc >>"$W/claude-md.expected"
  printf '{"CommandOS": {"allow": ["Bash(open -a CommandOS)"]}}\n' >"$c/settings.json"
  printf 'app = "CommandOS"\n' >"$H/.codex/config.toml"
  printf 'echo CommandOS\n' >"$c/skills/rotate/run.sh"
  printf 'keep command-os-old\r\n' >"$c/rules/crlf.md"
  printf 'see ~/Projects/command-os\n' >"$c/rules/hl.md"
  ln "$c/rules/hl.md" "$W/hl-other.md"
  printf 'the history tools of command-os\n' >"$c/skills/git-history-tools/SKILL.md"
  printf 'cached\n' >"$c/skills/rotate/cache/notes.md"
  ln -s "$R/README.md" "$c/skills/repo-readme.md"
  run_script
  dir="$(plan_dir)"
  if [ "$RC" != 0 ] || ! has "+- Corc is the app." || ! has "+- After the block, Corc again." \
    || ! has "Left as it is: $c/CLAUDE.md:3: - Start it: \`open -a CommandOS\`, or \`\`CommandOS \`x\` \`\` here. (in code or a config value)" \
    || ! has "Left as it is: $c/CLAUDE.md:5: open -a CommandOS (in code or a config value)" \
    || [ "$(printf '%s\n' "$OUT" | grep -c "Left as it is: $c/CLAUDE.md:.*(in code or a config value)$")" != 12 ] \
    || has "+    open -a Corc" || has "+open -a Corc" || has "+CommandOS\` ends" || has "Corc</code>" || has "+Corc in tildes" \
    || ! has "Left as it is: $c/settings.json:1: {\"CommandOS\": {\"allow\": [\"Bash(open -a CommandOS)\"]}} (in code or a config value)" \
    || ! has "Left as it is: $H/.codex/config.toml:1: app = \"CommandOS\" (in code or a config value)" \
    || ! has "Left as it is: $c/skills/rotate/run.sh:1: echo CommandOS (in code or a config value)" \
    || ! has "Left as it is: $c/rules/crlf.md:1: keep command-os-old (part of a longer name)" \
    || ! has "($c/rules/hl.md has 1 other name(s) by a hard link: they keep the old text.)" \
    || ! has "(A cache, history, session, todo or snapshot folder, .git or node_modules, so not read: $c/skills/git-history-tools.)" \
    || ! has "(A cache, history, session, todo or snapshot folder, .git or node_modules, so not read: $c/skills/rotate/cache.)" \
    || ! has "(A link into a folder that moves: $c/skills/repo-readme.md -> $R/README.md. After the move it points at nothing; point it at $N/README.md by hand.)"; then
    fail "code and config: the dry run's diff, notes or list are not as planned: exit $RC: $OUT"
  else
    pass "code and config: CommandOS changes only in prose; code, JSON, TOML and scripts are listed; CR, hard links, skipped folders and links into the move are said"
  fi
  run_script --go "$dir"
  if [ "$RC" = 0 ] && cmp -s "$c/CLAUDE.md" "$W/claude-md.expected" \
    && [ "$(cat "$c/settings.json")" = '{"CommandOS": {"allow": ["Bash(open -a CommandOS)"]}}' ] \
    && [ "$(cat "$H/.codex/config.toml")" = 'app = "CommandOS"' ] && [ "$(cat "$c/skills/rotate/run.sh")" = 'echo CommandOS' ] \
    && [ "$(cat "$c/rules/hl.md")" = 'see ~/Projects/corc-the-cyborg' ] && [ "$(cat "$W/hl-other.md")" = 'see ~/Projects/command-os' ]; then
    pass "code and config: --go changes the prose and nothing in code or config"
  else
    fail "code and config: --go: exit $RC: $OUT / $(diff "$W/claude-md.expected" "$c/CLAUDE.md")"
  fi
fi

# Addendum 1: a file or folder in the edited trees whose name is a whole old name gets the new name, and a mention
# of it is changed to match; a mention of a file the script does not rename is left, and says why.
names_tree() {
  c="$H/.claude"
  mkdir -p "$c/skills/rotate/references" "$c/skills/command-os" "$c/commands"
  printf '%s\n' 'Load references/<repo-dir-name>.md: today references/command-os.md.' \
    'Old: references/command-os.json and notes/command-os.txt.' 'Folder: skills/command-os/command-os.md' \
    >"$c/skills/rotate/SKILL.md"
  # The Claude folder names: the main one as on disk (the older lowercase ~/projects) and as its path spells it,
  # both renamed by this run; the lane's is not, and a longer name that holds the main one is not either.
  disk_name="$(enc "$H/projects/command-os")"
  path_name="$(enc "$P/command-os")"
  lane_name="$(enc "$P/command-os-lanes/lane-wt")"
  new_name="$(enc "$N")"
  upper_name="$(printf '%s' "$disk_name" | tr '[:lower:]' '[:upper:]')"
  printf '%s\n' 'The command-os repo (CommandOS).' "Memory dir: \`~/.claude/projects/$disk_name/memory/\`" \
    "Also: $path_name/memory" "Keep: $lane_name/memory, $path_name-backup and x$disk_name" "Upper: $upper_name/memory" \
    >"$c/skills/rotate/references/command-os.md"
  printf 'old\n' >"$c/skills/rotate/references/command-os.md.before-move-20260101-000000"
  printf 'older notes\n' >"$c/skills/rotate/references/command-os-old.md"
  printf 'app notes\n' >"$c/skills/rotate/references/CommandOS.md"
  printf 'nested command-os\n' >"$c/skills/command-os/command-os.md"
  printf 'plain\n' >"$c/skills/command-os/plain.md"
  printf 'outside\n' >"$W/outside.md"
  ln -s "$W/outside.md" "$c/commands/command-os.md"
}
# The renamed tree after a --go: every new name, the text that names them, and what keeps its name.
names_done() {
  local r="$c/skills/rotate/references"
  [ ! -e "$r/command-os.md" ] \
    && [ "$(cat "$r/corc-the-cyborg.md")" = "$(printf '%s\n' 'The corc-the-cyborg repo (Corc).' \
      "Memory dir: \`~/.claude/projects/$new_name/memory/\`" "Also: $new_name/memory" \
      "Keep: $lane_name/memory, $path_name-backup and x$disk_name" "Upper: $new_name/memory")" ] \
    && [ "$(head -n 1 "$(ls "$r"/corc-the-cyborg.md.before-move-* | head -n 1)")" = 'The command-os repo (CommandOS).' ] \
    && [ "$(cat "$c/skills/rotate/SKILL.md")" = "$(printf '%s\n' 'Load references/<repo-dir-name>.md: today references/corc-the-cyborg.md.' \
      'Old: references/command-os.json and notes/command-os.txt.' 'Folder: skills/corc-the-cyborg/corc-the-cyborg.md')" ] \
    && [ ! -e "$c/skills/command-os" ] && [ "$(cat "$c/skills/corc-the-cyborg/corc-the-cyborg.md")" = 'nested corc-the-cyborg' ] \
    && [ "$(cat "$c/skills/corc-the-cyborg/plain.md")" = plain ] && [ -f "$r/command-os-old.md" ] && [ -f "$r/CommandOS.md" ] \
    && [ -f "$r/command-os.md.before-move-20260101-000000" ] && [ -L "$c/commands/command-os.md" ] \
    && [ ! -e "$c/commands/corc-the-cyborg.md" ]
}
if want names; then
  world names
  names_tree
  BEFORE="$(snapshot)"
  run_script
  dir="$(plan_dir)"
  folder_line="$(line_no "^  Rename $c/skills/command-os to $c/skills/corc-the-cyborg\$")"
  nested_line="$(line_no "^  Rename $c/skills/command-os/command-os.md to $c/skills/corc-the-cyborg/corc-the-cyborg.md\$")"
  if [ "$RC" != 0 ] || [ -z "$folder_line" ] || [ -z "$nested_line" ] || [ "$folder_line" -ge "$nested_line" ] \
    || ! has "  Rename $c/skills/rotate/references/command-os.md to $c/skills/rotate/references/corc-the-cyborg.md" \
    || ! has "  Change $c/skills/rotate/references/command-os.md, renamed to $c/skills/rotate/references/corc-the-cyborg.md above (a backup is kept beside it):" \
    || ! has "+Load references/<repo-dir-name>.md: today references/corc-the-cyborg.md." \
    || ! has "+Memory dir: \`~/.claude/projects/$new_name/memory/\`" || ! has "+Also: $new_name/memory" \
    || ! has "+Upper: $new_name/memory" \
    || ! printf '%s\n' "$OUT" | grep -F "Left as it is: $c/skills/rotate/references/corc-the-cyborg.md:4: Keep: $lane_name/memory," \
      | grep -q '(part of a longer name)$' \
    || ! has "Left as it is: $c/skills/rotate/SKILL.md:2: Old: references/command-os.json and notes/command-os.txt. (a file this script does not rename)" \
    || ! has "Left as it is: the name $c/skills/rotate/references/command-os-old.md (part of a longer name)" \
    || ! has "Left as it is: the name $c/skills/rotate/references/CommandOS.md (a file name)" \
    || ! has "Left as it is: the name $c/commands/command-os.md (a link: rename it by hand)" \
    || has "command-os.md.before-move-20260101-000000" || has "Rename $c/commands/" || [ "$(snapshot)" != "$BEFORE" ]; then
    fail "names: the dry run's renames, diff or names left are not as planned: exit $RC: $OUT"
  else
    pass "names: the dry run plans each rename (a folder before what is in it), the diff that names them, and what keeps its name"
  fi
  # A stop before the renames (a Claude folder can't move): what is left reads each rename and change as still to do.
  chmod 555 "$H/.claude/projects"
  run_script --go "$dir"
  chmod 755 "$H/.claude/projects"
  # As a stop between the folder's rename and its file's leaves it (L1): the folder is renamed, the file not yet.
  mv "$c/skills/command-os" "$c/skills/corc-the-cyborg"
  run_script_at "$N/Scripts/rename-code-folder.sh"
  if [ "$RC" != 2 ] || ! has "Left to do:" \
    || ! has "  Rename $c/skills/command-os/command-os.md to $c/skills/corc-the-cyborg/corc-the-cyborg.md" \
    || ! has "  Change $c/skills/rotate/references/corc-the-cyborg.md" || has "(neither as planned nor done"; then
    fail "names: after a stop between the renames, what is left: exit $RC: $OUT"
  else
    pass "names: after a stop between a folder's rename and its file's, each rename and change left is still to do"
  fi
  run_script_at "$N/Scripts/rename-code-folder.sh" --go "$dir"
  if [ "$RC" = 0 ] && fully_moved && names_done \
    && has "Renamed $c/skills/command-os/command-os.md to $c/skills/corc-the-cyborg/corc-the-cyborg.md" \
    && has "Changed $c/skills/rotate/references/corc-the-cyborg.md"; then
    pass "names: --go renames them, changes the text to match, and leaves the rest"
  else
    fail "names: --go: exit $RC: $OUT"
  fi
fi

# The undo lines put a renamed file and folder back, after the edits they hold.
if want names-undo; then
  world names-undo
  names_tree
  # The last file of the edit: the stop comes after every rename and every other edit (L5).
  mkdir -p "$H/.codex"
  printf 'Repo: ~/Projects/command-os\n' >"$H/.codex/AGENTS.md"
  BEFORE="$(UNDONE=1 snapshot)"
  run_script
  dir="$(plan_dir)"
  chmod 555 "$H/.codex"
  run_script --go "$dir"
  chmod 755 "$H/.codex"
  if [ "$RC" != 1 ] || ! has "[ ! -e $c/skills/command-os ] && mv $c/skills/corc-the-cyborg $c/skills/command-os" \
    || ! has "[ ! -e $c/skills/rotate/references/command-os.md ] && mv $c/skills/rotate/references/corc-the-cyborg.md $c/skills/rotate/references/command-os.md"; then
    fail "names: a stop after the renames: expected their undo lines: exit $RC: $OUT"
  else
    paste_lines "To undo what was done"
    if [ "$(UNDONE=1 snapshot | grep -v '/flags/')" = "$(printf '%s\n' "$BEFORE" | grep -v '/flags/')" ]; then
      pass "names: the undo lines put each renamed file and folder back, with the text it held"
    else
      fail "names: the undo lines did not put things back: $OUT / $(diff <(printf '%s\n' "$BEFORE") <(UNDONE=1 snapshot) | head -5)"
    fi
    # The undo gives each edited file its own inode back, so the same plan runs again (a renamed file is known by it).
    run_script --go "$dir"
    if [ "$RC" = 0 ] && fully_moved && names_done && [ "$(cat "$H/.codex/AGENTS.md")" = 'Repo: ~/Projects/corc-the-cyborg' ]; then
      pass "names: after the undo, --go of the same plan renames and edits again and finishes"
    else
      fail "names: after the undo, --go of the same plan: exit $RC: $OUT"
    fi
  fi
fi

# A new name that is already taken stops the dry run.
if want names-taken; then
  world names-taken
  names_tree
  printf 'already\n' >"$c/skills/rotate/references/corc-the-cyborg.md"
  BEFORE="$(snapshot)"
  run_script
  expect_refusal "a new name already taken in the home config: the dry run stops" "$c/skills/rotate/references/corc-the-cyborg.md is already there."
fi

# A folder of the edited trees that can't be read stops the dry run (its files would be missed).
if want unreadable-tree; then
  world unreadable-tree
  mkdir -p "$H/.claude/skills/locked"
  printf 'Read ~/Projects/command-os.\n' >"$H/.claude/skills/locked/SKILL.md"
  BEFORE="$(snapshot)"
  chmod 000 "$H/.claude/skills/locked"
  run_script
  chmod 755 "$H/.claude/skills/locked"
  expect_refusal "a folder of the home config that can't be read: the dry run stops" "a folder in $H/.claude can't be read (see above)."
fi

# A JSON key that the edit would rename onto another key of its object stops the dry run (jq would keep one).
if want json-keys; then
  world json-keys
  printf '{"projects": {"%s": {"a": 1}, "%s": {"b": 2}}}\n' "$P/command-os" "$P/corc-the-cyborg" >"$H/.claude/settings.json"
  BEFORE="$(snapshot)"
  run_script
  expect_refusal "a JSON key renamed onto another: the dry run stops" "the edit of $H/.claude/settings.json would give two keys of one object the same name."
fi

# A plan saved by another version of the script is refused.
if want format; then
  world format
  run_script
  dir="$(plan_dir)"
  sed -i '' '1s/.*/format	corc-code-folder-move-2/' "$dir/plan.txt"
  shasum -a 256 "$dir/plan.txt" | cut -d ' ' -f 1 | tr -d '\n' >"$dir/plan.sha256"
  BEFORE="$(snapshot)"
  run_script --go "$dir"
  expect_refusal "a plan from another version of the script: --go refuses it" "the saved plan was made by another version of this script."
fi

# --- A local step that fails before the app's re-key: the exact undo, or going on --------------------------------
if want undo; then
  world undo
  BEFORE="$(UNDONE=1 snapshot)"
  run_script
  dir="$(plan_dir)"
  chmod 555 "$H/.claude/rules/projects"
  run_script --go "$dir"
  if [ "$RC" != 1 ] || ! has "Stopped: $H/.claude/rules/projects/personal-projects.md could not be backed up." \
    || ! has "GitHub was not changed." || ! has "To undo what was done, paste these lines in this order:" \
    || ! has "[ ! -e $R ] && mv $N $R" || ! has "Or, instead of the undo:" || has "Corc the Cyborg's re-key ran" \
    || grep -q 'repo rename' "$W/calls.log" || grep -q '^app go' "$W/calls.log" || [ -e "$R" ]; then
    fail "a stop before the app: expected the undo lines and no app or GitHub call: exit $RC: $OUT / $(calls)"
  else
    pass "a stop before Corc the Cyborg's re-key: it prints the exact undo and the lines that go on; the app and GitHub untouched"
    chmod 755 "$H/.claude/rules/projects"
    paste_lines "To undo what was done"
    if [ "$(UNDONE=1 snapshot | grep -v '/flags/')" = "$(printf '%s\n' "$BEFORE" | grep -v '/flags/')" ] \
      && [ "$(wgit -C "$P/command-os.worktrees/fix-1" rev-parse --path-format=absolute --git-common-dir)" = "$R/.git" ]; then
      pass "the undo lines put every folder, link and edited file back"
    else
      fail "the undo lines did not put things back: $OUT / $(diff <(printf '%s\n' "$BEFORE") <(UNDONE=1 snapshot) | head -5)"
    fi
    run_script --go "$dir"
    if [ "$RC" = 0 ] && has "The checks passed, and the plan is the one the dry run saved." && fully_moved; then
      pass "after the undo, --go of the same plan runs from the start and finishes"
    else
      fail "after the undo, --go: exit $RC: $OUT"
    fi
  fi
fi

# An older plan that stopped and was undone does not hide a newer plan that ran to the end.
if want older-plan; then
  world older-plan
  run_script
  first="$(plan_dir)"
  chmod 555 "$H/.claude/rules/projects"
  run_script --go "$first"
  chmod 755 "$H/.claude/rules/projects"
  paste_lines "To undo what was done"
  sleep 1
  run_script
  second="$(plan_dir)"
  run_script --go "$second"
  run_script_at "$N/Scripts/rename-code-folder.sh"
  if [ "$first" != "$second" ] && [ "$RC" = 0 ] && has "Nothing to do: the code folder is already $N, and its saved plan ran to the end ($second)."; then
    pass "an older plan that stopped and was undone: the dry run from the moved folder goes by the newest plan"
  else
    fail "an older plan that stopped and was undone: exit $RC: $OUT"
  fi
fi

# MUST-2c: a --go that stopped part way, run again from the moved folder, says what is left and finishes.
if want resume; then
  world resume
  run_script
  dir="$(plan_dir)"
  chmod 555 "$H/.claude/rules/projects"
  run_script --go "$dir"
  chmod 755 "$H/.claude/rules/projects"
  BEFORE="$(snapshot)"
  run_script_at "$N/Scripts/rename-code-folder.sh"
  if [ "$RC" != 2 ] || has "Nothing to do" || ! has "Stopped: an earlier --go of the plan in $dir stopped part way." \
    || ! has "Left to do:" || ! has "  Change $H/.claude/rules/projects/personal-projects.md" \
    || ! has "  Corc the Cyborg's re-key" || ! has "bash $N/Scripts/rename-code-folder.sh --go $(printf '%q' "$dir")" \
    || [ "$(snapshot)" != "$BEFORE" ]; then
    fail "the dry run from the moved folder: expected what is left, not \"Nothing to do\": exit $RC: $OUT"
  else
    pass "the dry run from the moved folder, after a stop: says what is left and how to finish, changes nothing"
  fi
  : >"$W/calls.log"
  run_script_at "$N/Scripts/rename-code-folder.sh" --go "$dir"
  if [ "$RC" = 0 ] && has "An earlier --go of this plan stopped part way: going on from where it stopped." \
    && has "(Already moved: $R to $N.)" && has "(Already changed: $H/.claude/settings.json.)" \
    && has "Changed $H/.claude/rules/projects/personal-projects.md" && fully_moved \
    && [ "$(grep -c '^app dry-run' "$W/calls.log")" = 0 ]; then
    pass "--go again from the moved folder: skips the done steps, makes the rest, GitHub last"
  else
    fail "--go again from the moved folder: exit $RC: $OUT / $(calls)"
  fi
fi

# --- MUST-1: once the app's re-key started, no folder undo; the lines that finish the run -------------------------
if want app-midway; then
  world app-midway
  run_script
  dir="$(plan_dir)"
  : >"$W/flags/app-go-fails-midway"
  run_script --go "$dir"
  if [ "$RC" != 1 ] || ! has "Stopped: Corc the Cyborg's re-key stopped (exit 1); its words are above." || ! expect_finish_text \
    || ! grep -q 're-keyed part 1' "$DATA/store.txt" || grep -q 'repo rename' "$W/calls.log"; then
    fail "Corc the Cyborg's re-key stopped part way: expected no undo, its record and the finish lines: exit $RC: $OUT"
  else
    pass "Corc the Cyborg's re-key stopped part way: no folder undo, its record named, the lines that finish the run"
    rm -f "$W/flags/app-go-fails-midway"
    paste_lines "To go on from where it stopped"
    if [ "$RC" = 0 ] && has "Done. Start new sessions from $N" && fully_moved && grep -q '^app go: goes on' "$W/calls.log"; then
      pass "the finish lines: Corc the Cyborg's re-key goes on from its record, then GitHub"
    else
      fail "the finish lines after the app stopped: exit $RC: $OUT / $(calls)"
    fi
  fi
fi

if want app-then-stop; then
  world app-then-stop
  run_script
  dir="$(plan_dir)"
  : >"$W/flags/app-dirties-worktree"
  run_script --go "$dir"
  if [ "$RC" != 1 ] || ! has "Stopped: $P/corc-the-cyborg.worktrees/fix-1 has changes that are not committed." \
    || ! expect_finish_text || grep -q 'repo rename' "$W/calls.log"; then
    fail "a stop after Corc the Cyborg's re-key worked: expected no undo and the finish lines: exit $RC: $OUT"
  else
    pass "a stop after Corc the Cyborg's re-key worked: no folder undo, the lines that finish the run"
    rm -f "$W/flags/app-dirties-worktree" "$P/corc-the-cyborg.worktrees/fix-1/stray.txt"
    : >"$W/calls.log"
    paste_lines "To go on from where it stopped"
    if [ "$RC" = 0 ] && fully_moved && has "(Corc the Cyborg's re-key is already done.)" && ! grep -q '^app go' "$W/calls.log"; then
      pass "the finish lines: the done re-key is skipped, then GitHub"
    else
      fail "the finish lines after a later stop: exit $RC: $OUT / $(calls)"
    fi
  fi
fi

# S-2: a Ctrl-C (INT to the whole process group) while the app re-keys: the app's step goes on to its end, then the
# truthful stop.
if want signal; then
  world signal
  run_script
  dir="$(plan_dir)"
  : >"$W/flags/app-go-slow"
  ctrl_c_at "$dir" app-go-started
  rm -f "$W/flags/app-go-slow"
  if [ "$RC" != 1 ] || ! has "Stopped: the run was interrupted (INT); Corc the Cyborg's step was let finish first." \
    || ! expect_finish_text || ! grep -q 're-keyed part 2' "$DATA/store.txt" || grep -q 'repo rename' "$W/calls.log"; then
    fail "Ctrl-C while Corc the Cyborg re-keys: expected its step to finish, then the stop: exit $RC: $OUT"
  else
    pass "Ctrl-C while Corc the Cyborg re-keys: the app ignores it and ends its step; the stop text is the truthful one"
    : >"$W/calls.log"
    paste_lines "To go on from where it stopped"
    if [ "$RC" = 0 ] && fully_moved && ! grep -q '^app go' "$W/calls.log"; then
      pass "after the Ctrl-C: the finish lines skip the done re-key and finish"
    else
      fail "after the Ctrl-C: exit $RC: $OUT"
    fi
  fi
fi

# A Ctrl-C while gh renames the repo: the stop does not claim GitHub is unchanged.
if want signal-github; then
  world signal-github
  run_script
  dir="$(plan_dir)"
  : >"$W/flags/gh-rename-slow"
  ctrl_c_at "$dir" gh-rename-started
  rm -f "$W/flags/gh-rename-slow"
  if [ "$RC" != 1 ] || ! has "Stopped: the run was interrupted (INT)." \
    || ! has "The rename on GitHub was asked for, and may have happened." || has "GitHub was not changed."; then
    fail "Ctrl-C while gh renames: expected a stop that says the rename may have happened: exit $RC: $OUT"
  else
    pass "Ctrl-C while gh renames: the stop says the rename may have happened, never that GitHub was not changed"
    paste_lines "To go on from where it stopped"
    if [ "$RC" = 0 ] && fully_moved && has "(The repo on GitHub is already chase-jepson/corc-the-cyborg.)"; then
      pass "after the Ctrl-C at GitHub: the finish lines find the rename done and set the remote"
    else
      fail "after the Ctrl-C at GitHub: exit $RC: $OUT"
    fi
  fi
fi

# SHOULD-1: a TERM to the whole group while the app re-keys: the app ignores it too and ends its step.
if want signal-term; then
  world signal-term
  run_script
  dir="$(plan_dir)"
  : >"$W/flags/app-go-slow"
  signal_at "$dir" app-go-started TERM group
  rm -f "$W/flags/app-go-slow"
  if [ "$RC" != 1 ] || ! has "Stopped: the run was interrupted (TERM); Corc the Cyborg's step was let finish first." \
    || ! expect_finish_text || ! grep -q 're-keyed part 2' "$DATA/store.txt"; then
    fail "TERM while Corc the Cyborg re-keys: expected its step to finish, then the stop: exit $RC: $OUT"
  else
    pass "TERM while Corc the Cyborg re-keys: the app ignores it and ends its step; the stop text is the truthful one"
  fi
fi

# SHOULD-1: the app killed part way: the stop says so, and the next --go goes on from its record.
if want app-killed; then
  world app-killed
  run_script
  dir="$(plan_dir)"
  : >"$W/flags/app-go-slow"
  signal_at "$dir" app-go-started KILL app
  rm -f "$W/flags/app-go-slow"
  if [ "$RC" != 1 ] || ! has "Stopped: Corc the Cyborg's re-key was stopped by a signal (exit 137)." || ! expect_finish_text \
    || ! has "(the next --go goes on from it)" || grep -q 're-keyed part 2' "$DATA/store.txt"; then
    fail "the app killed part way: expected the stop that says so: exit $RC: $OUT"
  else
    pass "the app killed part way: the stop says it was stopped, names its record, and gives the lines that go on"
    paste_lines "To go on from where it stopped"
    if [ "$RC" = 0 ] && fully_moved; then
      pass "after the app was killed: the finish lines go on from its record and finish"
    else
      fail "after the app was killed: exit $RC: $OUT"
    fi
  fi
fi

# MUST-1: a stop before the app's step; the app is opened (its launch writes its store); the finish lines: the app
# refuses before its first change. The undo is given back, and why; never "do not move the folders back".
if want app-refuses; then
  world app-refuses
  BEFORE="$(UNDONE=1 snapshot | grep -v '/store.txt ')"
  run_script
  first="$(plan_dir)"
  chmod 555 "$H/.claude/rules/projects"
  run_script --go "$first"
  chmod 755 "$H/.claude/rules/projects"
  printf 'opened\n' >>"$DATA/store.txt"
  : >"$W/calls.log"
  paste_lines "To go on from where it stopped"
  if [ "$RC" != 1 ] || ! has "Stopped: Corc the Cyborg's re-key stopped (exit 2); its words are above." \
    || ! has "Corc the Cyborg's re-key changed nothing: its data changed since the dry run. Undo with the lines below, then run the dry run again." \
    || ! has "To undo what was done, paste these lines in this order:" || ! has "[ ! -e $R ] && mv $N $R" \
    || has "Do not move the folders back." || has "Its record:" || ! has "Keep Corc the Cyborg quit until this run is done." \
    || has "Or, instead of the undo:" || has "To go on from where it stopped" \
    || grep -qx app-started "$first/steps.txt" || grep -q 'repo rename' "$W/calls.log"; then
    fail "an app refusal that changed nothing: expected the undo and why: exit $RC: $OUT"
  else
    pass "an app refusal that changed nothing (its data changed after a stop): the undo alone comes back, and why"
    paste_lines "To undo what was done"
    if [ "$(UNDONE=1 snapshot | grep -v '/store.txt ' | grep -v '/flags/')" = "$(printf '%s\n' "$BEFORE" | grep -v '/flags/')" ]; then
      pass "after the app's refusal: the undo lines put everything back"
    else
      fail "after the app's refusal: the undo lines did not put things back: $OUT"
    fi
    sleep 1
    run_script
    second="$(plan_dir)"
    run_script --go "$second"
    if [ "$first" != "$second" ] && [ "$RC" = 0 ] && fully_moved; then
      pass "after the app's refusal and the undo: the dry run again, and its --go finishes"
    else
      fail "after the app's refusal and the undo, the new plan: exit $RC: $OUT"
    fi
  fi
fi

# MUST-2: two saved plans. Once one has a run under way, the other is refused, and points at it; once it ran to
# the end, the other says so.
if want two-plans; then
  world two-plans
  run_script
  a="$(plan_dir)"
  sleep 1
  run_script
  b="$(plan_dir)"
  : >"$W/flags/app-go-fails-midway"
  run_script --go "$a"
  rm -f "$W/flags/app-go-fails-midway"
  BEFORE="$(snapshot)"
  : >"$W/calls.log"
  run_script_at "$N/Scripts/rename-code-folder.sh" --go "$b"
  if [ "$a" = "$b" ] || [ "$RC" != 2 ] || ! has "Stopped: the saved plan in $a has a run under way: finish that one, not this one." \
    || ! has "bash $N/Scripts/rename-code-folder.sh --go $(printf '%q' "$a")" || ! has "This --go changed nothing." \
    || has "Nothing was changed." \
    || has "GitHub was not changed." || [ "$(snapshot)" != "$BEFORE" ] || [ -s "$W/calls.log" ]; then
    fail "two plans: the second, while the first has a run under way: exit $RC: $OUT / $(calls)"
  else
    pass "two plans: the second is refused while the first has a run under way, and points at it"
    paste_lines "To go on from where it stopped"
    run_script_at "$N/Scripts/rename-code-folder.sh" --go "$b"
    if fully_moved && [ "$RC" = 2 ] && has "Stopped: the rename already ran to the end, with the saved plan in $a." \
      && has "This --go changed nothing."; then
      pass "two plans: once the first ran to the end, the second says so"
    else
      fail "two plans: after the first finished, the second: exit $RC: $OUT"
    fi
  fi
fi

# MUST-2: a plan whose steps another plan's run made (that plan's folder is gone): refused, never taken as its own.
if want foreign-steps; then
  world foreign-steps
  run_script
  a="$(plan_dir)"
  sleep 1
  run_script
  b="$(plan_dir)"
  : >"$W/flags/app-go-fails-midway"
  run_script --go "$a"
  rm -f "$W/flags/app-go-fails-midway"
  mv "$a" "$W/plan-a-aside"
  : >"$W/calls.log"
  BEFORE="$(snapshot)"
  run_script_at "$N/Scripts/rename-code-folder.sh" --go "$b"
  expect_refusal "a plan whose steps another plan made: refused" \
    "the folders are already as this plan would make them, but no run of this plan made them (another saved plan's run did)."
fi

# SHOULD-2: exit 0 is not enough before GitHub: the app's record of this plan says done, or it said nothing to change.
if want app-lies; then
  world app-lies
  run_script
  dir="$(plan_dir)"
  : >"$W/flags/app-go-lies"
  : >"$W/calls.log"
  run_script --go "$dir"
  if [ "$RC" = 1 ] && has "Stopped: Corc the Cyborg's re-key ended (exit 0), but keeps no record that it re-keyed this plan (in $DATA/migration), and did not say there was nothing to change." \
    && ! grep -q 'repo rename' "$W/calls.log" && [ "$(cat "$W/github-name")" = command-os ] \
    && has "Do not move the folders back." && ! has "Its record:"; then
    pass "an app that exits 0 without its record: a stop before GitHub, naming no record"
  else
    fail "an app that exits 0 without its record: exit $RC: $OUT / $(calls)"
  fi
fi

if want app-nothing; then
  world app-nothing
  run_script
  dir="$(plan_dir)"
  : >"$W/flags/app-nothing"
  run_script --go "$dir"
  if [ "$RC" = 0 ] && has "Done. Start new sessions from $N" && [ "$(cat "$W/github-name")" = corc-the-cyborg ] \
    && grep -qx app-nothing "$dir/steps.txt"; then
    pass "an app with nothing to change says so in MV2's line: the run goes on to GitHub"
  else
    fail "an app with nothing to change: exit $RC: $OUT"
  fi
fi

# SHOULD-2: a stop after the app's step, then its record gone: the next --go stops before GitHub.
if want record-gone; then
  world record-gone
  run_script
  dir="$(plan_dir)"
  : >"$W/flags/app-dirties-worktree"
  run_script --go "$dir"
  rm -f "$W/flags/app-dirties-worktree" "$P/corc-the-cyborg.worktrees/fix-1/stray.txt" "$DATA"/migration/move-*.json
  : >"$W/calls.log"
  paste_lines "To go on from where it stopped"
  if [ "$RC" = 1 ] && has "Stopped: Corc the Cyborg keeps no record that its re-key of this plan ran to the end (in $DATA/migration)." \
    && ! grep -q 'repo rename' "$W/calls.log"; then
    pass "the app's record gone after its step: the next --go stops before GitHub"
  else
    fail "the app's record gone after its step: exit $RC: $OUT"
  fi
fi

# L7: TOML tables named with quotes ("…" and '…' are one key), beside a repeated [[array]] header.
if want toml-tables; then
  world toml-tables
  mkdir -p "$H/.codex"
  printf '%s\n' '[[mcp_servers]]' 'name = "a"' '[[mcp_servers]]' 'name = "b"' "[projects.\"$P/command-os\"]" 'trust_level = "trusted"' \
    "[projects.'$P/corc-the-cyborg']" 'trust_level = "trusted"' >"$H/.codex/config.toml"
  BEFORE="$(snapshot)"
  run_script
  expect_refusal "a TOML table named twice once edited (quotes, beside [[arrays]]): the dry run stops" \
    "the edit of $H/.codex/config.toml would name a table twice: projects.$P/corc-the-cyborg"
fi

# L10: the app's re-key of an earlier run, killed with it, still running.
if want app-still-running; then
  world app-still-running
  run_script
  dir="$(plan_dir)"
  perl -e 'sleep 60' -- --corc-move-project &
  app_pid=$!
  helpers="$helpers $app_pid"
  printf '%s\n' "$app_pid" >"$dir/app.pid"
  BEFORE="$(snapshot)"
  run_script --go "$dir"
  : >"$W/calls.log"
  expect_go_refusal "Corc the Cyborg's re-key of an earlier run still running: --go waits for it" \
    "Corc the Cyborg's re-key from the earlier run is still running (pid $app_pid): wait for it to end, then run this again."
  stop_helpers
fi

# L13: one --go of a plan at a time; a lock left by a run that ended is taken over.
if want run-lock; then
  world run-lock
  run_script
  dir="$(plan_dir)"
  lock="$DATA/migration/code-folder-move.lock"
  perl -e 'sleep 60' -- rename-code-folder &
  lock_pid=$!
  helpers="$helpers $lock_pid"
  printf '%s\n' "$lock_pid" >"$lock"
  BEFORE="$(snapshot)"
  : >"$W/calls.log"
  run_script --go "$dir"
  expect_go_refusal "a --go while another runs (one lock for every plan): refused" \
    "another --go is running (pid $lock_pid). Wait for it to end, then run this again."
  # Ld: a run that is paused (Ctrl-Z) says so.
  kill -STOP "$lock_pid"
  run_script --go "$dir"
  expect_go_refusal "a --go while another is paused: refused, and says how to go on" \
    "another --go is paused (pid $lock_pid): type fg in its terminal, or end it, then run this again."
  kill -CONT "$lock_pid"
  stop_helpers
  run_script --go "$dir"
  if [ "$RC" = 0 ] && fully_moved && [ ! -e "$lock" ] && [ -z "$(find "$DATA/migration" -name '.code-folder-move.lock.*')" ]; then
    pass "a lock left by a run that ended: taken over, and let go at the end"
  else
    fail "a lock left by a run that ended: exit $RC: $OUT"
  fi
fi

# SHOULD-2: two saved plans' --go at the same moment: exactly one runs; the other refuses before any change.
if want same-moment; then
  world same-moment
  run_script
  a="$(plan_dir)"
  sleep 1
  run_script
  b="$(plan_dir)"
  : >"$W/flags/app-go-slow"
  for plan in "$a" "$b"; do
    (set +e; cd "$P" && script_env bash "$R/Scripts/rename-code-folder.sh" --go "$plan" >"$plan.out" 2>&1; echo $? >"$plan.rc") &
  done
  wait
  rm -f "$W/flags/app-go-slow"
  ran=0
  refused=0
  for plan in "$a" "$b"; do
    if [ "$(cat "$plan.rc")" = 0 ] && grep -q "Done. Start new sessions from $N" "$plan.out"; then ran=$((ran + 1)); fi
    if [ "$(cat "$plan.rc")" = 2 ] && grep -q "This --go changed nothing." "$plan.out" && ! grep -q "Moved " "$plan.out"; then
      refused=$((refused + 1))
    fi
  done
  if [ "$ran" = 1 ] && [ "$refused" = 1 ] && fully_moved; then
    pass "two plans' --go at the same moment: exactly one runs, the other refuses before any change"
  else
    fail "two plans' --go at the same moment: ran $ran, refused $refused (exits $(cat "$a.rc" "$b.rc" 2>&1 | paste -sd ' ' -)): $(cat "$a.out" "$b.out")"
  fi
fi

# Lc: --go's app at its time limit: the stop says how to give it longer, and the line below takes the prefix.
if want go-hang; then
  world go-hang
  run_script
  dir="$(plan_dir)"
  : >"$W/flags/app-go-hangs"
  EXTRA_ENV="CORC_APP_TIME_LIMIT=2"
  run_script --go "$dir"
  EXTRA_ENV=""
  rm -f "$W/flags/app-go-hangs"
  if [ "$RC" != 1 ] || ! has "Stopped: Corc the Cyborg's re-key did not end within 2 seconds, so it was stopped." \
    || ! has "To give it longer, put CORC_APP_TIME_LIMIT=4 before bash in the line below." || has "Alarm clock"; then
    fail "--go's app at its time limit: exit $RC: $OUT"
  else
    pass "--go's app at its time limit: the stop says how to give it longer"
    OUT="$(printf '%s\n' "$OUT" | sed 's/^  bash /  CORC_APP_TIME_LIMIT=4 bash /')"
    paste_lines "To go on from where it stopped"
    if [ "$RC" = 0 ] && fully_moved; then
      pass "--go's app at its time limit: the finish line, with the prefix, finishes"
    else
      fail "--go's app at its time limit, the finish line with the prefix: exit $RC: $OUT"
    fi
  fi
fi

# NEW: a name with a tab or a line break, in the edited trees or a moved path: the dry run stops and names it.
if want odd-names; then
  world odd-names
  printf 'x\n' >"$H/.claude/skills/rotate/odd	name.md"
  BEFORE="$(snapshot)"
  run_script
  expect_refusal "a file name with a tab in the home config: the dry run stops" \
    "a name holds a tab or a line break, which this script can't plan: $H/.claude/skills/rotate/odd<tab>name.md"
  world odd-worktree
  wgit -C "$R" worktree add -q -b odd "$P/command-os-lanes/odd
name" main
  BEFORE="$(snapshot)"
  run_script
  expect_refusal "a worktree path with a line break: the dry run stops" \
    "a name holds a tab or a line break, which this script can't plan: $P/command-os-lanes/odd<line break>name"
fi

# --- After every local step: GitHub, then the remote ---------------------------------------------------------------
if want github-fails; then
  world github-fails
  run_script
  dir="$(plan_dir)"
  : >"$W/flags/gh-rename-fails"
  run_script --go "$dir"
  if [ "$RC" != 1 ] || ! has "Stopped: the rename on GitHub failed: gh repo rename did not work." || ! has "Every local step is done." \
    || ! has "bash $N/Scripts/rename-code-folder.sh --go $(printf '%q' "$dir")" || [ "$(cat "$W/github-name")" != command-os ]; then
    fail "the rename on GitHub fails: exit $RC: $OUT"
  else
    rm -f "$W/flags/gh-rename-fails"
    paste_lines "To go on from where it stopped"
    if [ "$RC" = 0 ] && fully_moved; then
      pass "the rename on GitHub fails: it says every local step is done; the finish lines rename it and set the remote"
    else
      fail "the rename on GitHub fails, then the finish lines: exit $RC: $OUT"
    fi
  fi
fi

# S-1: the remote can't be set after GitHub was renamed: a stop with the line to paste (not git's error and exit).
if want remote; then
  world remote
  run_script
  dir="$(plan_dir)"
  : >"$W/flags/gh-rename-locks-remote"
  run_script --go "$dir"
  chmod u+w "$N/.git"
  if [ "$RC" != 1 ] || ! has "Stopped: the remote could not be set. The repo on GitHub is renamed." \
    || ! has "git -C $N remote set-url origin https://github.com/chase-jepson/corc-the-cyborg.git"; then
    fail "the remote can't be set: exit $RC: $OUT"
  else
    paste_lines "Paste this line"
    if [ "$RC" = 0 ] && [ "$(wgit -C "$N" config --get remote.origin.url)" = https://github.com/chase-jepson/corc-the-cyborg.git ]; then
      pass "the remote can't be set after GitHub: a stop with the line to paste, and the line works"
    else
      fail "the remote's paste line: exit $RC: $OUT"
    fi
  fi
fi

if [ "$failures" -gt 0 ]; then
  printf '%s of %s case(s) failed.\n' "$failures" "$cases" >&2
  exit 1
fi
printf 'rename-code-folder harness: all %s cases passed.\n' "$cases"
