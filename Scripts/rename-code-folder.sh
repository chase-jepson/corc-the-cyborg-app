#!/usr/bin/env bash
# Renames the code folder command-os to corc-the-cyborg, with everything that follows its path, and then the
# GitHub repo (step 6 plan §4.12, MV1 #6, RN3). Chase runs it himself, from the folder above the repo, after
# his OK; no session runs it for real. Two lines, each pasted as it is:
#
#   cd ~/Projects
#   bash command-os/Scripts/rename-code-folder.sh                    the dry run: changes nothing, saves the plan
#   bash command-os/Scripts/rename-code-folder.sh --go <saved plan>  runs that plan
#
# The dry run checks the preconditions, computes the whole plan (the folder moves, Claude's project folders,
# every home-config edit as a diff, the app's re-key plan from its own dry run), saves it with its SHA-256 in the
# app's data folder and prints it. --go checks again, recomputes the plan and refuses if its hash differs, then
# makes the LOCAL steps in this order: the folder moves, the worktree repair, Claude's folders, the renamed files
# and folders of the home config, the home-config edits (each of these has an exact undo), and last the app's
# re-key (no undo: it goes on from its own record).
# It checks every local step, and only then renames the repo on GitHub and points the remote at the new name.
#
# Each step is checked before it is made: still to do, already done (skipped), or neither (a stop). The steps
# done are kept in the plan folder (steps.txt), so a --go that stopped part way, run again (from the moved
# folder too), goes on from where it stopped, GitHub still last. A stop before the app's re-key prints the lines
# that undo what was done; a stop after it has started prints the lines that finish the run instead (an app
# that refused before its first change keeps no record of the plan: the undo stays). One --go of a plan runs at
# a time (run.lock), and a plan is refused while another saved plan has a run under way.
#
# It copies itself to a temporary file and runs from there (moving the repo cannot cut it off), and works from the
# folder above the repo. It uses $HOME, never a written-out home path. Test seams (never needed for the real run):
# CORC_REKEY_APP (the app's re-key command), CORC_APP_NAMES (the app's process names, | between them) and
# CORC_APP_TIME_LIMIT (seconds the app's mode may take).
set -euo pipefail

OLD_NAME="command-os"
NEW_NAME="corc-the-cyborg"
LIST_LIMIT=60
APP_TIME_LIMIT="${CORC_APP_TIME_LIMIT:-900}"
APP_MODE_FLAG="--corc-move-project"
# MV2's mode prints this first, and this line when a --go found nothing to change (it then keeps no record);
# its records are JSON files of this format in its data folder's migration/ (Packages/ProjectMoveCore/README.md,
# "MV2's contract"; ProjectMoveHeadless holds the same lines).
APP_FIRST_LINE="corc-move-project: format 2"
APP_NOTHING_LINE="corc-move-project: nothing to change"
APP_RECORD_FORMAT="corc-project-move-record"
# Part of the words of the core's planChanged refusal (its store changed since the dry run).
APP_DATA_CHANGED="changed since the dry run"
EDIT_SIZE_LIMIT=1048576
# The saved plan's first line: --go refuses a plan another version of this script saved.
PLAN_FORMAT="corc-code-folder-move-3"
RENAMED_NAMES=""
CLAUDE_NAMES=""

# Runs from a temporary copy. Only that copy, named by the run that made it, is removed at the end: a
# CORC_RENAME_COPY from the caller's environment never makes the repo's own script look like the copy.
case "${0##*/}" in corc-rename-code-folder.??????) is_copy=1 ;; *) is_copy="" ;; esac
if [ -z "$is_copy" ] || [ "${CORC_RENAME_COPY:-}" != "$0" ]; then
  from="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
  copy="$(mktemp "${TMPDIR:-/private/tmp}/corc-rename-code-folder.XXXXXX")"
  cp "${BASH_SOURCE[0]}" "$copy"
  CORC_RENAME_COPY="$copy" CORC_RENAME_FROM="$from" exec bash "$copy" "$@"
fi

# An ambient GIT_DIR (a hook, a worktree session) would point every git command at another repository.
for name in $(env | sed -n 's/^\(GIT_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$name"; done

# --- Words and stops ------------------------------------------------------------------------------------------
say() { printf '%s\n' "$*"; }
# Set once a stop's words are printed; STARTED once this run (or an earlier run of its plan) changed something.
TOLD=""
STARTED=""
DIR=""
# Folders this run made before its first change, newest first: a stop removes them (and what is in them).
MADE=""
made() { MADE="$1"$'\n'"$MADE"; }
tidy() {
  local folder
  while IFS= read -r folder; do
    [ -n "$folder" ] && [ -d "$folder" ] || continue
    find "$folder" -mindepth 1 \( -type f -o -type l \) -delete 2>/dev/null || true
    find "$folder" -depth -type d -empty -delete 2>/dev/null || true
  done <<<"$MADE"
  MADE=""
}
# A refusal before the first change: nothing was changed. Once a run of this plan changed something, a refusal
# is a stop of that run (fail).
stop() {
  [ -z "$STARTED" ] || fail "$@"
  TOLD=1
  printf 'Stopped: %s\n' "$*" >&2
  tidy
  printf 'Nothing was changed.\n' >&2
  exit 2
}
# A refusal of this --go before its own first change, at a time when another run may have changed things (a lock
# held, a re-key still running, another plan under way): "This --go changed nothing.", never "Nothing was changed."
refuse() {
  TOLD=1
  printf 'Stopped: %s\n' "$*" >&2
  tidy
  printf 'This --go changed nothing.\n' >&2
  exit 2
}
on_exit() {
  local code=$?
  if [ "$code" != 0 ] && [ -z "$TOLD" ]; then
    printf 'Stopped: an unexpected error (exit %s).\n' "$code" >&2
    if [ -n "$STARTED" ]; then stop_text >&2; else tidy; printf 'Nothing was changed.\n' >&2; fi
  fi
  if [ -n "$RUN_LOCK" ] && [ "$(cat "$RUN_LOCK" 2>/dev/null)" = "$$" ]; then rm -f "$RUN_LOCK"; fi
  rm -f "$CORC_RENAME_COPY"
}
RUN_LOCK=""
trap on_exit EXIT

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
# The SHA-256 of a file; nothing when it is not there or can't be read.
sha() {
  local out
  out="$(shasum -a 256 "$1" 2>/dev/null)" || return 0
  printf '%s' "${out%% *}"
}
# A file's device and inode, not following a link; nothing when it is not there.
file_id() { stat -f '%d:%i' "$1" 2>/dev/null || true; }
exists() { [ -e "$1" ] || [ -L "$1" ]; }
stamp() { date -u '+%Y%m%d-%H%M%S'; }
is_sha() { [ "${#1}" = 64 ] && [ -z "${1//[0-9a-f]/}" ]; }
# Claude's folder name for a path: every Unicode character but an ASCII letter or digit becomes "-" (the owner,
# AuditMemoryStores.claudeProjectKey; a test keeps the two the same). One line: the test reads it.
claude_name() { perl -e 'my $s = shift; utf8::decode($s); $s =~ s/[^A-Za-z0-9]/-/g; utf8::encode($s); print $s' -- "$1"; }
# $1 is $2 or inside it, by whole components, always ignoring case: the Mac's volume ignores case, so a path in
# any spelling names the same folder. (ProjectMoveCore asks the volume instead; here only folder names on this
# Mac are compared.)
is_inside() {
  local path root
  path="$(lower "$1")"
  root="$(lower "$2")"
  [ "$path" = "$root" ] || [ "${path#"$root"/}" != "$path" ]
}

# --- Where it runs -------------------------------------------------------------------------------------------
from="${CORC_RENAME_FROM:?}"
common="$(git -C "$from" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" \
  || stop "$from is not inside a git repo."
main="$(cd "$(dirname "$common")" && pwd -P)"
HERE="$(basename "$main")"
[ "$HERE" = "$OLD_NAME" ] || [ "$HERE" = "$NEW_NAME" ] || stop "this script renames $OLD_NAME, but its repo is $main."
PARENT="$(dirname "$main")"
case "$PARENT$HOME" in *$'\t'* | *$'\n'*) printf 'Stopped: the folder above the repo, or HOME, holds a tab or a line break.\nNothing was changed.\n' >&2; TOLD=1; exit 2 ;; esac
cd "$PARENT"
OLD="$PARENT/$OLD_NAME"
NEW="$PARENT/$NEW_NAME"
OLD_WT="$OLD.worktrees"
NEW_WT="$NEW.worktrees"
OLD_LANES="$OLD-lanes"
NEW_LANES="$NEW-lanes"
PROJECTS="$HOME/.claude/projects"
APP="${CORC_REKEY_APP:-/Applications/Corc the Cyborg.app/Contents/MacOS/Corc the Cyborg}"
SUPPORT="$HOME/Library/Application Support"
if [ -d "$SUPPORT/$NEW_NAME" ] && [ ! -L "$SUPPORT/$NEW_NAME" ]; then
  if [ -d "$SUPPORT/CommandOS" ] && [ ! -L "$SUPPORT/CommandOS" ]; then
    stop "two data folders of Corc the Cyborg are there: $SUPPORT/$NEW_NAME and $SUPPORT/CommandOS."
  fi
  DATA="$SUPPORT/$NEW_NAME"
elif [ -d "$SUPPORT/CommandOS" ] && [ ! -L "$SUPPORT/CommandOS" ]; then
  DATA="$SUPPORT/CommandOS"
else
  stop "Corc the Cyborg's data folder is not in $SUPPORT."
fi

# The new path of $1: the same place in the new folder when it is in a moved folder, else $1.
moved_path() {
  local path="$1" pair old new
  for pair in "$OLD_WT|$NEW_WT" "$OLD_LANES|$NEW_LANES" "$OLD|$NEW"; do
    old="${pair%%|*}"
    new="${pair#*|}"
    if is_inside "$path" "$old"; then
      printf '%s%s\n' "$new" "${path:${#old}}"
      return
    fi
  done
  printf '%s\n' "$path"
}

# --- The app's re-key mode (MV2) -------------------------------------------------------------------------------
APP_PID=""
SIGNALLED=""
# Set when the app's mode was stopped at its time limit: the stop says how to give it longer.
TIMED_OUT=""
longer_words() { printf 'To give it longer, put CORC_APP_TIME_LIMIT=%s before bash in the line below.' "$((APP_TIME_LIMIT * 2))"; }
APP_PID_FILE=""
# Runs the app's mode with $@, its output in $OUT_FILE, with HUP, INT and TERM ignored, so a Ctrl-C, a closed
# terminal or a TERM to the group never stops a step of the re-key midway (the stop comes right after it). A perl
# parent starts it and waits for it: at the time limit it kills the app (exit 142); an app ended by a signal
# exits 128 + the signal. So the job itself never dies by a signal, and bash prints no job line. With
# APP_PID_FILE set, the parent's pid is kept there while it runs. Returns the mode's exit status.
run_app() {
  local code=0
  ( trap '' HUP INT TERM
    exec perl -e '
      my $limit = shift;
      my $pid = fork;
      defined $pid or die "could not start $ARGV[0]: $!\n";
      if (!$pid) { exec { $ARGV[0] } @ARGV; print STDERR "could not start $ARGV[0]: $!\n"; exit 127 }
      $SIG{ALRM} = sub { kill "KILL", $pid; waitpid($pid, 0); exit 142 };
      alarm $limit;
      waitpid($pid, 0);
      exit(($? & 127) ? 128 + ($? & 127) : $? >> 8)' \
      "$APP_TIME_LIMIT" "$APP" "$APP_MODE_FLAG" "$@" ) >"$OUT_FILE" 2>&1 &
  APP_PID=$!
  [ -z "$APP_PID_FILE" ] || printf '%s\n' "$APP_PID" >"$APP_PID_FILE" || true
  while :; do
    code=0
    wait "$APP_PID" || code=$?
    # A trapped signal ends the wait early; the app goes on, and is waited for again.
    if [ "$code" -gt 128 ] && kill -0 "$APP_PID" 2>/dev/null; then continue; fi
    break
  done
  APP_PID=""
  [ -z "$APP_PID_FILE" ] || rm -f "$APP_PID_FILE"
  return "$code"
}

# The words for an app run that did not go as MV2's mode does; nothing when it did.
app_problem() {
  local code="$1" first
  first="$(head -n 1 "$OUT_FILE" 2>/dev/null || true)"
  if [ "$code" = 142 ]; then
    printf 'did not end within %s seconds, so it was stopped' "$APP_TIME_LIMIT"
  elif [ "$code" -gt 128 ] && [ "$first" = "$APP_FIRST_LINE" ]; then printf 'was stopped by a signal (exit %s)' "$code"
  elif [ "$first" != "$APP_FIRST_LINE" ]; then printf 'did not answer as its re-key mode does (exit %s; its first line: %s)' "$code" "${first:-nothing}"
  elif [ "$code" != 0 ]; then printf 'stopped (exit %s); its words are above' "$code"
  fi
}
show_app_output() { sed 1d "$OUT_FILE" 2>/dev/null | sed 's/^/      /' || true; }

on_signal() {
  SIGNALLED="$1"
  [ -n "$APP_PID" ] && return 0
  fail "the run was interrupted ($1)."
}
arm_signals() {
  trap 'on_signal INT' INT
  trap 'on_signal HUP' HUP
  trap 'on_signal TERM' TERM
}

# --- Preconditions -------------------------------------------------------------------------------------------
# A path or name with a tab or a line break can't be held in the plan's lines: the dry run stops and names it.
shown_name() { printf '%s' "$1" | perl -pe 's/\t/<tab>/g; s/\n/<line break>/g'; }
check_plain() {
  case "$1" in *$'\t'* | *$'\n'*) stop "a name holds a tab or a line break, which this script can't plan: $(shown_name "$1")" ;; esac
}

WORKTREES=()
# The worktrees of the repo, read NUL-separated (a path may hold any character).
read_worktrees() {
  local field path="" prunable="" listing
  WORKTREES=()
  listing="$(mktemp "${TMPDIR:-/private/tmp}/corc-rename-worktrees.XXXXXX")" || stop "a temporary file could not be made."
  git -C "$OLD" worktree list --porcelain -z >"$listing" || { rm -f "$listing"; stop "git could not list the worktrees of $OLD."; }
  while IFS= read -r -d '' field; do
    case "$field" in
      "worktree "*) path="${field#worktree }"; prunable="" ;;
      prunable*) prunable=1 ;;
      "")
        [ -n "$prunable" ] && { rm -f "$listing"; stop "the worktree $path is missing. Bring it back or run: git -C \"$OLD\" worktree prune"; }
        if [ -n "$path" ]; then check_plain "$path"; WORKTREES+=("$path"); fi
        path=""
        ;;
    esac
  done < <(cat "$listing"; printf '\0')
  rm -f "$listing"
}

# What runs: one of the app's names, or "lock" when something holds its data folder's lock. Fails when nothing.
app_running() {
  local names="${CORC_APP_NAMES:-Corc the Cyborg|CommandOS}" name IFS='|'
  for name in $names; do
    if pgrep -x "$name" >/dev/null 2>&1; then printf '%s\n' "$name"; return 0; fi
  done
  # The running app holds its data folder's run/agent.lock.
  if ! perl -MFcntl=:flock -e 'open(my $f, "<", $ARGV[0]) or exit 0; flock($f, LOCK_EX | LOCK_NB) or exit 1; exit 0' \
    "$DATA/run/agent.lock"; then
    printf 'lock\n'
    return 0
  fi
  return 1
}

check_app_quit() {
  local running
  if running="$(app_running)"; then
    case "$running" in
      lock) stop "Corc the Cyborg holds its data folder's lock ($DATA/run/agent.lock): Corc the Cyborg or CommandOS is running. Quit it, then run this again." ;;
      *) stop "$running is running. Quit it, then run this again." ;;
    esac
  fi
}

# Every process of this user whose working folder is in one of the folders $@. Fails when the list of running
# programs can't be read.
busy_processes() {
  local listing roots="" root
  for root in "$@"; do roots="$roots$(lower "$root")"$'\n'; done
  listing="$(mktemp "${TMPDIR:-/private/tmp}/corc-rename-lsof.XXXXXX")" || return 1
  if ! perl -e "alarm $LIST_LIMIT; exec @ARGV" lsof -w -b -a -d cwd -u "$(id -u)" -Fpcn >"$listing" 2>/dev/null; then
    [ -s "$listing" ] || { rm -f "$listing"; return 1; }
  fi
  CORC_ROOTS="$roots" awk -v me="$$" '
    BEGIN { n = split(ENVIRON["CORC_ROOTS"], r, "\n") }
    function inside(p,   i) { for (i = 1; i <= n; i++) if (r[i] != "" && (p == r[i] || index(p, r[i] "/") == 1)) return 1; return 0 }
    /^p/ { pid = substr($0, 2) }
    /^c/ { cmd = substr($0, 2) }
    /^n/ { if (pid != me && inside(tolower(substr($0, 2)))) print "  " pid " " cmd " in " substr($0, 2) }
  ' "$listing" || { rm -f "$listing"; return 1; }
  rm -f "$listing"
}
BUSY_WORDS="these programs work inside the code folder, its .worktrees folder or its -lanes folder"

# gh: signed in (no network), the old repo there with the admin right a rename needs, the new name free.
GH_OUT=""
GH_ERR=""
GH_CODE=0
gh_view() {
  local errors
  errors="$(mktemp "${TMPDIR:-/private/tmp}/corc-rename-gh.XXXXXX")"
  GH_CODE=0
  GH_OUT="$(gh repo view "$1" --json nameWithOwner,viewerPermission 2>"$errors")" || GH_CODE=$?
  GH_ERR="$(cat "$errors")"
  rm -f "$errors"
}
gh_not_found() { case "$GH_ERR" in *"Could not resolve to a Repository"*) return 0 ;; esac; return 1; }
gh_problem() {
  if [ "$GH_CODE" = 4 ]; then
    printf "gh's sign-in does not work. Run gh auth login, then run this again."
  else
    printf 'GitHub could not be reached, or it would not show %s. gh said: %s' "$1" "$(printf '%s' "$GH_ERR" | head -n 1)"
  fi
}
gh_field() { printf '%s' "$GH_OUT" | jq -r ".$1 // empty" 2>/dev/null || true; }
check_signed_in() { gh auth token >/dev/null 2>&1 || stop "gh is not signed in. Run gh auth login, then run this again."; }
check_github() {
  local name permission
  check_signed_in
  gh_view "$OWNER/$OLD_NAME"
  [ "$GH_CODE" = 0 ] || stop "$(gh_problem "$OWNER/$OLD_NAME")"
  name="$(gh_field nameWithOwner)"
  permission="$(gh_field viewerPermission)"
  [ "$name" = "$OWNER/$OLD_NAME" ] || stop "GitHub shows $OWNER/$OLD_NAME as ${name:-something else}: it may be renamed already."
  [ "$permission" = ADMIN ] \
    || stop "gh's account can't rename $OWNER/$OLD_NAME: a rename needs the admin right, and it has ${permission:-none}."
  gh_view "$OWNER/$NEW_NAME"
  [ "$GH_CODE" != 0 ] || stop "the name $OWNER/$NEW_NAME is already taken on GitHub."
  gh_not_found || stop "$(gh_problem "$OWNER/$NEW_NAME")"
}

check_tools() {
  local tool
  for tool in git jq perl shasum lsof pgrep gh; do
    command -v "$tool" >/dev/null 2>&1 || stop "$tool is not installed."
  done
  [ -x "$APP" ] || stop "Corc the Cyborg's re-key command is not there: $APP"
  # A build without the mode would start the whole app (its windows) on the mode's flag: never start one.
  LC_ALL=C grep -q -a -F -- "$APP_MODE_FLAG" "$APP" \
    || stop "Corc the Cyborg at $APP has no re-key mode ($APP_MODE_FLAG): install the build that has it."
}

# $1: dry (busy programs are a warning), go (they refuse).
check_preconditions() {
  local mode="$1" path busy
  check_tools
  for path in "$NEW" "$NEW_WT" "$NEW_LANES"; do
    if exists "$path"; then stop "$path is already there."; fi
  done
  check_app_quit
  busy="$(busy_processes "$OLD" "$OLD_WT" "$OLD_LANES")" || stop "the list of running programs could not be read."
  if [ -n "$busy" ]; then
    [ "$mode" = dry ] || stop "$BUSY_WORDS. Close them (or cd out of them), then run this again:
$busy"
    WARNINGS="Before --go: $BUSY_WORDS. Close them (or cd out of them):
$busy"
  fi
  read_worktrees
  for path in "${WORKTREES[@]}"; do
    [ -z "$(git --no-optional-locks -C "$path" status --porcelain)" ] || stop "$path has changes that are not committed."
    [ -n "$(git -C "$path" branch -r --contains HEAD 2>/dev/null)" ] || stop "$path has commits that are not pushed."
  done
  URL="$(git -C "$OLD" config --get remote.origin.url)" || stop "the repo has no remote named origin."
  local base="${URL%.git}"
  SUFFIX="${URL#"$base"}"
  case "$base" in
    https://github.com/*/"$OLD_NAME" | git@github.com:*/"$OLD_NAME") ;;
    *) stop "origin is not a GitHub repo named $OLD_NAME: $URL" ;;
  esac
  OWNER_PATH="${base%/"$OLD_NAME"}"
  OWNER="${OWNER_PATH##*[/:]}"
  NEW_URL="$OWNER_PATH/$NEW_NAME$SUFFIX"
  check_github
}
WARNINGS=""

# --- The plan ------------------------------------------------------------------------------------------------
# One Claude folder per path, by inode: each spelling of its name (as the path spells it now, and every name in
# $PROJECTS that matches it ignoring case, such as an older lowercase ~/projects one) is the same folder on this
# volume, and is moved once.
claude_plan() {
  local path="$1" new_path want entry name id ids="" source="" target
  new_path="$(moved_path "$path")"
  want="$(lower "$(claude_name "$path")")"
  target="$(claude_name "$new_path")"
  for entry in "$PROJECTS"/* "$PROJECTS/$(claude_name "$path")"; do
    [ -d "$entry" ] && [ ! -L "$entry" ] || continue
    name="${entry##*/}"
    [ "$(lower "$name")" = "$want" ] || continue
    id="$(file_id "$entry")"
    [ -n "$id" ] || stop "Claude's folder $entry can't be read."
    case " $ids " in *" $id "*) continue ;; esac
    [ -z "$ids" ] || stop "two Claude folders name $path: ${source} and $name."
    ids="$id"
    source="$name"
  done
  for entry in "$PROJECTS"/*; do
    if exists "$entry" && [ "$(lower "${entry##*/}")" = "$(lower "$target")" ]; then
      stop "Claude already has a folder for $new_path: $entry"
    fi
  done
  if [ -n "$source" ]; then
    # The folder's name on disk, its new name, its inode, and the name as the path spells it (the same folder).
    printf 'claude\t%s\t%s\t%s\t%s\n' "$source" "$target" "$ids" "$(claude_name "$path")"
  else
    printf 'claude-missing\t%s\n' "$path"
  fi
}

# The home-config edit (Chase, 2026-10-28: "fix everything, CommandOS is no more"), case-sensitive, whole names:
# - command-os → corc-the-cyborg where it is a whole name: not after a letter, digit, "_", "." or "-", and not
#   before one (or "-"), except "-lanes" (the sibling command-os-lanes). So every path form (~/, $HOME/,
#   ${HOME}/, written out), the GitHub path chase-jepson/command-os, a name before ".", ",", ")", "`", a quote
#   or the end of a line, and JSON keys; never command-os-old or my-command-os. A whole name with a dotted part
#   after it (command-os.md) is a file name: changed only for command-os.worktrees (the sibling folder),
#   command-os.git (the GitHub repo) and the names of the files and folders this script renames; any other
#   file keeps its name, so a mention of it is left as it is.
# - CommandOS → Corc only in prose (corc, 2026-10-28): in a Markdown file (.md), outside `code spans` and fenced
#   code blocks, where it is a word: not after or before a letter, digit or "_" (CommandOSShell stays;
#   CommandOS's → Corc's). Left as it is where it names something §4.1 does not rename to Corc: next to "/" (a
#   path part), before "." and a letter or digit (a file name), after "." (an id), or after "-scheme ",
#   "-target " or "import ". In JSON, TOML, scripts and code it never changes (in code or a config value).
# - The name of a Claude project folder this run renames (as on disk, and as its path spells it, ignoring case:
#   the volume does) becomes the new name where it is a whole token, inside a path too
#   (~/.claude/projects/<it>/memory/); any other Claude folder's name stays (part of a longer name).
# - A file or folder in rules/, skills/, agents/ or commands/ whose name holds command-os as a whole name gets
#   the new name (references/command-os.md → references/corc-the-cyborg.md); a link, a backup or a temporary
#   keeps its name. CommandOS in a name stays: in a path it is a path part.
# Every mention of the old names left after the edit is listed, with why. The text is edited in place (a JSON
# file keeps its layout, escapes and numbers: the names hold no quote or backslash, so a change stays inside
# its string). CORC_RENAMED holds the dotted names of the files and folders this script renames, CORC_CLAUDE
# each renamed Claude folder name and its new name (a tab between).
EDIT_RULES='
  our $WHOLE = qr/(?<![A-Za-z0-9_.-])(command-os(?:-lanes)?)(?![A-Za-z0-9_-])((?:\.[A-Za-z0-9][A-Za-z0-9_-]*)*)/;
  our $WORD = qr/(?<![A-Za-z0-9_.\/])(?<!-scheme )(?<!-target )(?<!import )CommandOS(?![A-Za-z0-9_\/])(?!\.[A-Za-z0-9])/;
  our %RENAMED = map { $_ => 1 } grep { length } split /\n/, ($ENV{CORC_RENAMED} // "");
  our %CLAUDE = map { my ($old, $new) = split /\t/, $_, 2; (lc $old, $new) } grep { /\t/ } split /\n/, ($ENV{CORC_CLAUDE} // "");
  our @CLAUDE_OLD = sort { length($b) <=> length($a) || $a cmp $b } keys %CLAUDE;
  our $CLAUDE_NAME = @CLAUDE_OLD
    ? do { my $any = join("|", map { quotemeta } @CLAUDE_OLD); qr/(?<![A-Za-z0-9_-])(?:$any)(?![A-Za-z0-9_-])/i } : undef;
  # For Markdown: a string as long as $1, "p" over each line that is surely prose, "c" over every other line
  # (corc, round 3: when unsure, leave it). A line is prose when it holds no backtick, no <code, <pre, <kbd or
  # <samp (any case), is not indented 4 spaces or a tab, and is not in a fence (a line of 3 or more backticks or
  # tildes at any indentation, with only an info string after it, closed by a run of the same mark at least as
  # long) or in a <pre> block. A fence line itself, and a <pre> block from its opening line to its closing one,
  # are not prose.
  sub prose_mask { my $t = shift; my ($mask, $fence, $in_pre) = ("", "", 0);
    for my $line (split /(?<=\n)/, $t) {
      my $kind = "c";
      if ($fence ne "") {
        my $mark = quotemeta substr($fence, 0, 1);
        $fence = "" if $line =~ /\A[ \t]*($mark+)[ \t]*\r?\n?\z/ && length($1) >= length($fence);
      } elsif ($in_pre) {
        $in_pre = 0 if $line =~ m{</pre\s*>}i;
      } elsif ($line =~ /\A[ \t]*(`{3,})[^`]*\z/ || $line =~ /\A[ \t]*(~{3,})/) {
        $fence = $1;
      } else {
        if ($line =~ /<pre\b/i) { (my $rest = $line) =~ s/\A.*?<pre\b//is; $in_pre = 1 unless $rest =~ m{</pre\s*>}i }
        $kind = "p" unless $line =~ /`/ || $line =~ /<(?:code|pre|kbd|samp)\b/i || $line =~ /\A(?: {4}| {0,3}\t)/;
      }
      $mask .= $kind x length($line);
    }
    $mask }
  sub new_of { my $n = shift; $n =~ s/^command-os/corc-the-cyborg/; $n }
  sub is_kept_file { my ($n, $d) = @_; $d ne "" && "$n$d" ne "command-os.worktrees" && "$n$d" ne "command-os.git" && !$RENAMED{"$n$d"} }
  # $2: the text is Markdown.
  sub edit_text { my ($t, $is_markdown) = @_;
    # A Claude folder this run renames, as a whole token (also inside a path such as ~/.claude/projects/<it>/memory/).
    $t =~ s{$CLAUDE_NAME}{$CLAUDE{lc $&}}g if defined $CLAUDE_NAME;
    $t =~ s{$WHOLE}{is_kept_file($1, $2) ? "$1$2" : new_of($1) . $2}ge;
    return $t unless $is_markdown;
    my $mask = prose_mask($t);
    $t =~ s{$WORD}{substr($mask, $-[0], 1) eq "p" ? "Corc" : $&}ge;
    $t }
  sub is_own { $_[0] =~ /\.before-move-/ || $_[0] =~ /^\..*\.move-/ }
  sub edit_name { my $t = shift; return $t if is_own($t); $t =~ s{$WHOLE}{new_of($1) . $2}ge; $t }
  # The path $2 once every folder and file in it below $1 has its new name.
  sub final_path { my ($root, $path) = @_; return $path unless index($path, "$root/") == 0;
    join("/", $root, map { edit_name($_) } split(m{/}, substr($path, length($root) + 1), -1)) }
  # Why each mention of an old name (any case) in $1 (a line after the edit, or a name with $2 set) is left;
  # $3 is the prose mask of the line (Markdown), none for a file that is not Markdown.
  sub why_left { my ($t, $is_name, $mask) = @_; my (@why, %seen);
    while ($t =~ /command-os|commandos/gi) {
      my ($m, $start, $end) = ($&, $-[0], $+[0]);
      my ($before, $after) = (substr($t, 0, $start), substr($t, $end));
      my $why = "another spelling";
      if ($m eq "CommandOS") {
        $why = $before =~ /[A-Za-z0-9_]\z/ || $after =~ /\A[A-Za-z0-9_]/ ? "part of a longer name"
          : $before =~ m{/\z} || $after =~ m{\A/} ? "a path part"
          : $after =~ /\A\.[A-Za-z0-9]/ ? "a file name"
          : $before =~ /\.\z/ ? "an id"
          : $before =~ /(?:-scheme|-target|import) \z/ ? "a build target"
          : $is_name ? "CommandOS in a name"
          : !defined $mask || substr($mask, $start, 1) ne "p" ? "in code or a config value" : "a word the rules keep";
      } elsif ($m eq "command-os") {
        my $copy = $t; pos($copy) = $start;
        $why = $copy =~ /\G$WHOLE/ ? "a file this script does not rename" : "part of a longer name";
      }
      push @why, $why unless $seen{$why}++;
    }
    @why }
'
# "1" for a Markdown file (.md, any case), else nothing.
is_markdown() { case "$(lower "${1##*/}")" in *.md) printf 1 ;; esac; }
edited_copy() {
  CORC_RENAMED="$RENAMED_NAMES" CORC_CLAUDE="$CLAUDE_NAMES" CORC_MARKDOWN="$(is_markdown "$1")" perl -e "$EDIT_RULES" \
    -e 'local $/; my $t = <STDIN>; print edit_text($t, $ENV{CORC_MARKDOWN})' <"$1" >"$2"
}

# The folders of the home-config edit that are read whole: rules/, skills/, agents/ and commands/ in ~/.claude.
edit_trees() { local tree; for tree in rules skills agents commands; do printf '%s\n' "$HOME/.claude/$tree"; done; }
# A folder in them that is not read: a cache, history, session, todo or snapshot folder, .git or node_modules.
# Each is named in the dry run (a skill folder such as git-history-tools is one too).
SKIPPED=(-type d \( -iname '*cache*' -o -iname '*history*' -o -iname '*snapshot*' -o -iname 'session' -o -iname 'sessions' \
  -o -iname 'session-*' -o -iname 'todo' -o -iname 'todos' -o -iname 'todo-*' -o -name '.git' -o -name 'node_modules' \) -prune)
# Every entry of the edited trees, as "<kind><tab><path>": f a file, d a folder, l a link (listed, never
# followed), s a folder that is not read, o anything else, x a name with a tab or a line break (shown with
# <tab> and <line break>). Read NUL-separated. Fails when a folder in them can't be read.
tree_entries() {
  local tree failed=""
  while IFS= read -r tree; do
    [ -d "$tree" ] && [ ! -L "$tree" ] || continue
    find "$tree" -mindepth 1 \( "${SKIPPED[@]}" -exec printf 's\t%s\0' {} + \) -o -print0 \
      | perl -0 -ne 'chomp;
          my ($kind, $path) = /\As\t(.*)\z/s ? ("s", $1) : ("", $_);
          if ($path =~ /[\t\n]/) { $path =~ s/\t/<tab>/g; $path =~ s/\n/<line break>/g; print "x\t$path\n"; next }
          $kind ||= -l $path ? "l" : -d _ ? "d" : -f _ ? "f" : "o";
          print "$kind\t$path\n"' || failed=1
  done < <(edit_trees)
  [ -z "$failed" ]
}
ENTRIES=""

# The files of the home-config edit, one per line: in ~/.claude, CLAUDE.md, settings.json, settings.local.json
# and every file and link in the edited trees (a tree that is a link is listed itself); and ~/.codex/AGENTS.md
# and config.toml.
edit_files() {
  local name tree
  for name in CLAUDE.md settings.json settings.local.json; do printf '%s\n' "$HOME/.claude/$name"; done
  while IFS= read -r tree; do [ ! -L "$tree" ] || printf '%s\n' "$tree"; done < <(edit_trees)
  printf '%s\n' "$ENTRIES" | awk -F '\t' '$1 == "f" || $1 == "l" { print $2 }' | LC_ALL=C sort
  printf '%s\n' "$HOME/.codex/AGENTS.md" "$HOME/.codex/config.toml"
}

# The renames, shallowest first, as "rename<tab><path at its turn><tab><new path><tab><path now>" (a folder is
# renamed before what is in it, so the path at its turn names its folder's new name), then the names left as
# they are, as "left-name<tab><path><tab><why>".
name_plan() {
  local roots=() tree
  while IFS= read -r tree; do roots+=("$tree"); done < <(edit_trees)
  printf '%s\n' "$ENTRIES" | perl -e "$EDIT_RULES" -e '
    my (@renames, @lefts);
    while (my $line = <STDIN>) {
      chomp $line;
      my ($kind, $path) = split /\t/, $line, 2;
      next unless defined $path && $kind =~ /\A[fdl]\z/;
      my ($root) = grep { index($path, "$_/") == 0 } @ARGV;
      my ($folder, $name) = $path =~ m{\A(.*)/([^/]*)\z};
      next unless defined $root && $name =~ /command-os|commandos/i && !is_own($name);
      my $new = $kind eq "l" ? $name : edit_name($name);
      if ($new ne $name) {
        my $at = final_path($root, $folder);
        push @renames, [($path =~ tr{/}{}), "rename\t$at/$name\t$at/$new\t$path"];
      } else {
        push @lefts, "left-name\t$path\t" . join(", ", $kind eq "l" ? ("a link: rename it by hand") : why_left($name, 1));
      }
    }
    print "$_->[1]\n" for sort { $a->[0] <=> $b->[0] || $a->[1] cmp $b->[1] } @renames;
    print "$_\n" for sort @lefts;
  ' -- "${roots[@]}"
}

# The dotted names (command-os.md) of the renames in the plan lines read: a mention of one is changed.
renamed_names() {
  awk -F '\t' '$1 == "rename" { print $5 }' | perl -e "$EDIT_RULES" -e '
    while (my $path = <STDIN>) { chomp $path; (my $name = $path) =~ s{.*/}{}; while ($name =~ /$WHOLE/g) { print "$1$2\n" if length $2 } }'
}

# The path of $1 once the renames are made.
final_of() {
  local roots=() tree
  while IFS= read -r tree; do roots+=("$tree"); done < <(edit_trees)
  perl -e "$EDIT_RULES" -e 'my $path = shift; my ($root) = grep { index($path, "$_/") == 0 } @ARGV; print defined $root ? final_path($root, $path) : $path' -- "$1" "${roots[@]}"
}

# Text: no NUL byte, and valid UTF-8.
is_text() {
  perl -e 'local $/; open(my $f, "<", $ARGV[0]) or exit 2; my $d = <$f>; exit 1 if $d =~ /\0/; exit(utf8::decode($d) ? 0 : 1)' "$1"
}

# Every line of $2 (the file $1 after the edit) that still mentions an old name, ignoring case, with why.
leftovers() {
  CORC_RENAMED="$RENAMED_NAMES" CORC_MARKDOWN="$(is_markdown "$1")" perl -e "$EDIT_RULES" -e '
    my $shown = shift;
    local $/;
    my $all = <STDIN> // "";
    my $mask = $ENV{CORC_MARKDOWN} ? prose_mask($all) : undef;
    my ($number, $at) = (0, 0);
    for my $line (split /(?<=\n)/, $all) {
      my $line_mask = defined $mask ? substr($mask, $at, length $line) : undef;
      $number++;
      $at += length $line;
      next unless $line =~ /command-os|commandos/i;
      $line =~ s/\r?\n\z//;
      my $why = join(", ", why_left($line, 0, $line_mask));
      (my $text = $line) =~ tr/\t/ /;
      $text =~ tr/\r//d;
      $text =~ s/\A +//;
      utf8::decode($text);
      my $cut = length($text) > 200;
      $text = substr($text, 0, 200) if $cut;
      utf8::encode($text);
      print join("\t", "left", $shown, $number, $text . ($cut ? "…" : ""), $why), "\n";
    }' -- "$1" <"$2"
}

# A link whose target is in a folder that moves (or is renamed): it points at nothing after the move.
link_note() {
  local link="$1" target place moved
  target="$(readlink "$link")" || return 0
  case "$target" in /*) place="$target" ;; *) place="$(dirname "$link")/$target" ;; esac
  place="$(perl -e 'my @out; for (split m{/}, shift) { next if $_ eq "" || $_ eq "."; if ($_ eq "..") { pop @out } else { push @out, $_ } } print "/", join("/", @out)' -- "$place")" \
    || return 0
  moved="$(moved_path "$(final_of "$place")")" || return 0
  [ "$moved" = "$place" ] || printf 'link-dangles\t%s\t%s\t%s\n' "$link" "$target" "$moved"
}

# The [table] headers of the TOML file $1, one per line, each key's parts with their quotes taken off ("…" and
# '…' name the same key as a bare one) and joined by \037. A repeated [[array]] header is not a table: not listed.
toml_tables() {
  perl -ne '
    my $rest = $_;
    next unless $rest =~ s/\A\s*\[(?!\[)//;
    my (@parts, $is_header);
    while (1) {
      $rest =~ s/\A[ \t]+//;
      if ($rest =~ s/\A"((?:[^"\\]|\\.)*)"//) { (my $part = $1) =~ s/\\(.)/$1/g; push @parts, $part }
      elsif ($rest =~ s/\A\x27([^\x27]*)\x27//) { push @parts, $1 }
      elsif ($rest =~ s/\A([A-Za-z0-9_-]+)//) { push @parts, $1 }
      else { last }
      $rest =~ s/\A[ \t]+//;
      next if $rest =~ s/\A\.//;
      $is_header = $rest =~ /\A\]/;
      last;
    }
    print join("\037", @parts), "\n" if $is_header;' "$1"
}

edit_plan() {
  local file="$1" dir="$2" n="$3" new size before after final paths_before paths_after links
  new="$dir/edits/$n.new"
  if [ -L "$file" ]; then printf 'edit-link\t%s\n' "$file"; link_note "$file"; return; fi
  if [ ! -e "$file" ]; then printf 'edit-missing\t%s\n' "$file"; return; fi
  [ -f "$file" ] || { printf 'skip-other\t%s\n' "$file"; return; }
  size="$(stat -f %z "$file")" || stop "$file can't be read."
  [ "$size" -le "$EDIT_SIZE_LIMIT" ] || { printf 'skip-large\t%s\n' "$file"; return; }
  is_text "$file" || { printf 'skip-binary\t%s\n' "$file"; return; }
  # Its other names by a hard link (not this script's own backups beside it) keep the old text: the edit writes
  # a new file in its place.
  links="$(stat -f %l "$file")" || stop "$file can't be read."
  if [ "$links" -gt 1 ]; then
    # (A renamed file's backup is beside it under the new name, after an undo too: any backup with its inode.)
    local backup
    for backup in "$(dirname "$file")"/*.before-move-*; do
      [ "$(file_id "$backup")" != "$(file_id "$file")" ] || links=$((links - 1))
    done
    [ "$links" -le 1 ] || printf 'hard-links\t%s\t%s\n' "$file" "$((links - 1))"
  fi
  final="$(final_of "$file")" || stop "the new name of $file could not be made (perl stopped)."
  edited_copy "$file" "$new" || stop "the edit of $file could not be made (perl stopped)."
  case "$file" in
    *.json)
      if jq . "$file" >/dev/null 2>&1; then
        jq . "$new" >/dev/null 2>&1 || stop "the edit of $file would not be valid JSON."
        # A key renamed onto another key of its object: jq keeps one of the two, so the count of paths drops.
        paths_before="$(jq '[paths] | length' "$file")" || stop "$file can't be read as JSON."
        paths_after="$(jq '[paths] | length' "$new")" || stop "the edit of $file can't be read as JSON."
        [ "$paths_before" = "$paths_after" ] || stop "the edit of $file would give two keys of one object the same name."
      fi
      ;;
    *.toml)
      local twice twice_before
      twice="$(toml_tables "$new" | LC_ALL=C sort | uniq -d)" || stop "the edit of $file can't be read as TOML."
      twice_before="$(toml_tables "$file" | LC_ALL=C sort | uniq -d)" || stop "$file can't be read as TOML."
      twice="$(LC_ALL=C comm -23 <(printf '%s\n' "$twice") <(printf '%s\n' "$twice_before") | tr '\037' '.' | paste -sd ',' -)"
      [ -z "$twice" ] || stop "the edit of $file would name a table twice: $twice"
      ;;
  esac
  if cmp -s "$file" "$new"; then
    rm -f "$new"
    printf 'edit-same\t%s\n' "$final"
    leftovers "$final" "$file" || stop "the mentions left in $file could not be listed."
    return
  fi
  diff -u -L "$file" -L "$final, after the move" "$file" "$new" >"$dir/edits/$n.diff" || true
  before="$(sha "$file")"
  after="$(sha "$new")"
  is_sha "$before" && is_sha "$after" || stop "$file can't be read."
  # The file is changed where the renames put it ($final); $file is where it is now.
  printf 'edit\t%s\t%s\t%s\t%s\t%s\n' "$final" "$before" "$after" "$n" "$file"
  leftovers "$final" "$new" || stop "the mentions left in $file could not be listed."
}

# The rename lines of the plan, each with its file's device and inode; stops when a new name is taken.
rename_plan() {
  local kind at new now id
  while IFS=$'\t' read -r kind at new now; do
    case "$kind" in
      rename)
        if exists "$(dirname "$now")/${new##*/}"; then stop "$(dirname "$now")/${new##*/} is already there."; fi
        id="$(file_id "$now")"
        [ -n "$id" ] || stop "$now can't be read."
        printf 'rename\t%s\t%s\t%s\t%s\n' "$at" "$new" "$id" "$now"
        ;;
      left-name) printf 'left-name\t%s\t%s\n' "$at" "$new" ;;
    esac
  done <<<"$1"
}

# Writes the plan into $1 (plan.txt and its parts) and the app's dry run output into $1/app-dry-run.txt.
compute_plan() {
  local dir="$1" pair old new path n=0 file entry id code problem app_sha names
  mkdir -p "$dir/edits"
  ENTRIES="$(tree_entries)" || stop "a folder in $HOME/.claude can't be read (see above)."
  local bad
  bad="$(printf '%s\n' "$ENTRIES" | awk -F '\t' '$1 == "x" { print $2 }' | head -n 1)"
  [ -z "$bad" ] || stop "a name holds a tab or a line break, which this script can't plan: $bad"
  names="$(name_plan)" || stop "the new names in $HOME/.claude could not be made (perl stopped)."
  {
    printf 'format\t%s\n' "$PLAN_FORMAT"
    printf 'folders\t%s\t%s\n' "$OLD" "$NEW"
    for pair in "$OLD|$NEW" "$OLD_WT|$NEW_WT" "$OLD_LANES|$NEW_LANES"; do
      old="${pair%%|*}"
      new="${pair#*|}"
      [ -d "$old" ] || continue
      id="$(file_id "$old")"
      [ -n "$id" ] || stop "$old can't be read."
      printf 'folder\t%s\t%s\t%s\n' "$old" "$new" "$id"
    done
    for path in "${WORKTREES[@]}"; do
      [ "$path" = "$OLD" ] || printf 'worktree\t%s\t%s\n' "$path" "$(moved_path "$path")"
    done
    {
      claude_plan "$OLD"
      for path in "${WORKTREES[@]}"; do
        if is_inside "$path" "$OLD_WT"; then claude_plan "$path"; fi
      done
    } >"$dir/claude.part"
    cat "$dir/claude.part"
    # Each name of a Claude folder this run renames (on disk, and as its path spells it), with its new name.
    CLAUDE_NAMES="$(awk -F '\t' '$1 == "claude" { print $2 "\t" $3; if ($5 != "" && $5 != $2) print $5 "\t" $3 }' "$dir/claude.part")" \
      || stop "Claude's folder names could not be listed."
    rm -f "$dir/claude.part"
    for entry in "$PROJECTS"/*; do
      exists "$entry" || continue
      case "$(lower "${entry##*/}")" in
        "$(lower "$(claude_name "$OLD")")"-*) check_plain "$entry"; printf 'claude-left\t%s\n' "${entry##*/}" ;;
      esac
    done
    printf '%s\n' "$ENTRIES" | awk -F '\t' '$1 == "s" { print "skip-folder\t" $2 }' | LC_ALL=C sort
    rename_plan "$names" >"$dir/renames.part"
    cat "$dir/renames.part"
    RENAMED_NAMES="$(renamed_names <"$dir/renames.part")" || stop "the renamed names could not be listed (perl stopped)."
    rm -f "$dir/renames.part"
    while IFS= read -r file; do
      case "${file##*/}" in *.before-move-* | .*.move-*) continue ;; esac
      n=$((n + 1))
      edit_plan "$file" "$dir" "$n"
    done < <(edit_files)
    OUT_FILE="$dir/app-dry-run.txt"
    code=0
    run_app "$OLD" "$NEW" --save-plan "$dir/app-plan.json" || code=$?
    problem="$(app_problem "$code")"
    if [ "$code" = 142 ]; then
      stop "Corc the Cyborg's dry run $problem.
$(longer_words)
  cd $(printf '%q' "$PARENT")
  bash $(printf '%q' "$OLD/Scripts/rename-code-folder.sh")"
    fi
    [ -z "$problem" ] || stop "Corc the Cyborg's dry run $problem:
$(sed 's/^/  /' "$OUT_FILE")"
    app_sha="$(jq -r '.sha256 // empty' "$dir/app-plan.json" 2>/dev/null)" || app_sha=""
    is_sha "$app_sha" || stop "Corc the Cyborg's dry run saved no plan hash in $dir/app-plan.json."
    printf 'app-plan\t%s\n' "$app_sha"
    printf 'github\t%s/%s\t%s/%s\n' "$OWNER" "$OLD_NAME" "$OWNER" "$NEW_NAME"
    printf 'remote\t%s\t%s\n' "$URL" "$NEW_URL"
  } >"$dir/plan.part"
  # A Claude folder that moves is not also "left as it is".
  awk -F '\t' '$1 == "claude" { moved[$2] = 1 } { lines[NR] = $0; kind[NR] = $1; name[NR] = $2 }
    END { for (i = 1; i <= NR; i++) if (!(kind[i] == "claude-left" && moved[name[i]])) print lines[i] }' \
    "$dir/plan.part" >"$dir/plan.txt"
  rm -f "$dir/plan.part"
}

show_plan() {
  local dir="$1" kind a b c d e count lefts
  count="$(awk -F '\t' '$1 == "worktree"' "$dir/plan.txt" | wc -l | tr -d ' ')"
  say "What --go does, in this order (each step is checked first; a step already done is skipped):"
  while IFS=$'\t' read -r kind a b c d e; do
    [ "$kind" != folder ] || say "  Move $a to $b"
  done <"$dir/plan.txt"
  [ "$count" = 0 ] || say "  Repair the links of $count worktree(s) to the moved repo"
  while IFS=$'\t' read -r kind a b c d e; do
    case "$kind" in
      claude) say "  Rename Claude's folder $a to $b" ;;
      claude-missing) say "  (No Claude folder for $a.)" ;;
      claude-left) say "  (Claude's folder $a stays as it is.)" ;;
      rename) say "  Rename $d to $b" ;;
      edit)
        if [ "$a" = "$e" ]; then say "  Change $a (a backup is kept beside it):"; else say "  Change $e, renamed to $a above (a backup is kept beside it):"; fi
        sed 's/^/      /' "$dir/edits/$d.diff"
        ;;
      edit-same) say "  (No change needed in $a.)" ;;
      edit-missing) say "  (Not found, so not changed: $a.)" ;;
      edit-link) say "  (A link, so not changed; edit it by hand: $a.)" ;;
      skip-large) say "  (Over 1 MB, so not read or changed: $a.)" ;;
      skip-binary) say "  (Not a text file, so not read or changed: $a.)" ;;
      skip-other) say "  (Not a file, so not changed: $a.)" ;;
      skip-folder) say "  (A cache, history, session, todo or snapshot folder, .git or node_modules, so not read: $a.)" ;;
      link-dangles) say "  (A link into a folder that moves: $a -> $b. After the move it points at nothing; point it at $c by hand.)" ;;
      hard-links) say "  ($a has $b other name(s) by a hard link: they keep the old text.)" ;;
      app-plan)
        say "  Last of the local steps: Corc the Cyborg re-keys its saved state (its plan: ${a:0:12}):"
        show_app_output_of "$dir/app-dry-run.txt"
        ;;
      github) say "  Then, only when every step above worked: rename the repo on GitHub, $a to $b" ;;
      remote) say "  Point the remote at $b" ;;
    esac
  done <"$dir/plan.txt"
  lefts="$(awk -F '\t' '$1 == "left" { print "  Left as it is: " $2 ":" $3 ": " $4 " (" $5 ")" }
    $1 == "left-name" { print "  Left as it is: the name " $2 " (" $3 ")" }' "$dir/plan.txt")"
  if [ -n "$lefts" ]; then
    say "Mentions of the old names that the edit leaves as they are:"
    say "$lefts"
  fi
  say "Also: Claude keeps its own settings for the old path in ~/.claude.json. They stay behind (this script does not"
  say "edit that file), and Claude asks once to trust the new folder."
}
show_app_output_of() { sed 1d "$1" 2>/dev/null | sed 's/^/      /' || true; }

# --- The dry run ---------------------------------------------------------------------------------------------
dry_run() {
  local dir
  say "Renaming the code folder: the dry run. It changes nothing."
  [ "$HERE" = "$OLD_NAME" ] || already_moved
  check_preconditions dry
  [ -z "$WARNINGS" ] || printf 'Warning: %s\n' "$WARNINGS"
  dir="$DATA/migration/code-folder-move-$(stamp)"
  [ ! -e "$dir" ] || stop "$dir is already there. Wait a second and run this again."
  if [ ! -d "$DATA/migration" ]; then
    mkdir -m 700 "$DATA/migration" || stop "$DATA/migration could not be made."
    made "$DATA/migration"
  fi
  mkdir -m 700 "$dir" || stop "$dir could not be made."
  made "$dir"
  compute_plan "$dir"
  sha "$dir/plan.txt" >"$dir/plan.sha256"
  printf '%s\n' "$0" >"$dir/ran-from.txt"
  MADE=""
  show_plan "$dir"
  say ""
  say "The plan is saved in $dir"
  say "Its SHA-256: $(cat "$dir/plan.sha256")"
  say "To run it: quit Corc the Cyborg, then paste these two lines:"
  say "  cd $(printf '%q' "$PARENT")"
  say "  bash $(printf '%q' "$OLD/Scripts/rename-code-folder.sh") --go $(printf '%q' "$dir")"
  say "$KEEP_QUIT"
}

# The dry run, from the moved folder: an earlier --go moved it. Says what is left, or that it is done.
already_moved() {
  local steps dir at finished="" unfinished="" unfinished_at=""
  # A plan that ran to the end tells. Else the run that began last: an older one was undone before it began.
  for steps in "$DATA"/migration/code-folder-move-*/steps.txt; do
    [ -f "$steps" ] || continue
    dir="${steps%/steps.txt}"
    if grep -qxF finished "$steps"; then finished="$dir"; continue; fi
    at="$(started_at "$dir")"
    [ -n "$at" ] || continue
    if [ -z "$unfinished_at" ] || later "$at" "$unfinished_at"; then unfinished="$dir"; unfinished_at="$at"; fi
  done
  if [ -n "$unfinished" ] && [ -z "$finished" ]; then
    DIR="$unfinished"
    load_plan_lines
    TOLD=1
    {
      printf 'Stopped: an earlier --go of the plan in %s stopped part way.\n' "$DIR"
      left_to_do
      printf '%s\n' "$KEEP_QUIT"
      finish_lines
    } >&2
    exit 2
  fi
  if [ -n "$finished" ]; then
    TOLD=1
    say "Nothing to do: the code folder is already $main, and its saved plan ran to the end ($finished)."
    exit 0
  fi
  stop "the code folder is already $main, but no run of this script is recorded in $DATA/migration."
}

# --- Runs of saved plans -------------------------------------------------------------------------------------
# A --go notes "started <time>" in its plan's steps.txt right before its first change.
now_time() { perl -MTime::HiRes=time -e 'printf "%.6f\n", time'; }
started_at() { { sed -n 's/^started //p' "$1/steps.txt" 2>/dev/null || true; } | tail -n 1; }
later() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a + 0 > b + 0) }'; }
# A run of the saved plan in $1 is under way: it got as far as the app or GitHub, or a local step of it is done.
run_under_way() (
  DIR="$1"
  load_plan_lines
  if grep -qxE 'app-started|app-done|app-nothing|github-started|github-done|remote-done' "$STEPS_FILE" 2>/dev/null; then
    exit 0
  fi
  ran_in_part
)
# Another saved plan ran to the end, or has a run under way that began after this plan's last run: refused. (A
# run under way that began before this plan's last run was undone before it: this plan's run checked it.)
check_other_runs() {
  local steps other mine at
  mine="$(started_at "$DIR")"
  for steps in "$DATA"/migration/code-folder-move-*/steps.txt; do
    [ -f "$steps" ] || continue
    other="${steps%/steps.txt}"
    [ "$other" != "$DIR" ] || continue
    if grep -qxF finished "$steps"; then refuse "the rename already ran to the end, with the saved plan in $other."; fi
    at="$(started_at "$other")"
    [ -n "$at" ] || continue
    [ -z "$mine" ] || later "$at" "$mine" || continue
    run_under_way "$other" || continue
    refuse "the saved plan in $other has a run under way: finish that one, not this one.
$KEEP_QUIT
$(finish_lines "$other")"
  done
}
# One --go at a time, whatever its plan: the lock is a file in the data folder's migration/, made with this run's
# pid in it at once (a temporary file holding the pid is linked to the lock's name: the link fails when the
# lock is there). A lock whose run ended without letting go (a kill) is taken over.
take_run_lock() {
  local lock="$DATA/migration/code-folder-move.lock" mine pid state
  [ -d "$DATA/migration" ] || stop "$DATA/migration is not there: the dry run makes it."
  mine="$(mktemp "$DATA/migration/.code-folder-move.lock.XXXXXX")" || stop "$DATA/migration can't be written."
  printf '%s\n' "$$" >"$mine" || { rm -f "$mine"; stop "$mine could not be written."; }
  if ! ln "$mine" "$lock" 2>/dev/null; then
    pid="$(cat "$lock" 2>/dev/null || true)"
    if [ -n "$pid" ] && ps -p "$pid" -o command= 2>/dev/null | grep -qF rename-code-folder; then
      rm -f "$mine"
      state="$(ps -p "$pid" -o state= 2>/dev/null || true)"
      case "$state" in
        *T*) refuse "another --go is paused (pid $pid): type fg in its terminal, or end it, then run this again." ;;
        *) refuse "another --go is running (pid $pid). Wait for it to end, then run this again." ;;
      esac
    fi
    rm -f "$lock"
    ln "$mine" "$lock" 2>/dev/null || { rm -f "$mine"; refuse "another --go started just now. Wait for it to end, then run this again."; }
  fi
  rm -f "$mine"
  RUN_LOCK="$lock"
}
# The app's re-key of an earlier run that was killed may still run.
check_app_still_running() {
  local pid
  pid="$(cat "$DIR/app.pid" 2>/dev/null || true)"
  [ -n "$pid" ] || return 0
  if ps -p "$pid" -o command= 2>/dev/null | grep -qF -- "$APP_MODE_FLAG"; then
    refuse "Corc the Cyborg's re-key from the earlier run is still running (pid $pid): wait for it to end, then run this again."
  fi
  rm -f "$DIR/app.pid"
}

# --- --go: the steps -----------------------------------------------------------------------------------------
STEPS_FILE=""
STAMP=""
has_step() { [ -n "$STEPS_FILE" ] && [ -f "$STEPS_FILE" ] && grep -qxF -- "$1" "$STEPS_FILE"; }
note_step() { printf '%s\n' "$1" >>"$STEPS_FILE" || fail "$STEPS_FILE could not be written."; }

# The saved plan's lines, by kind (tab-separated fields).
PLAN_LINES=()
load_plan_lines() {
  local line
  PLAN_LINES=()
  while IFS= read -r line; do PLAN_LINES+=("$line"); done <"$DIR/plan.txt"
  STEPS_FILE="$DIR/steps.txt"
  STAMP="$({ sed -n 's/^stamp //p' "$STEPS_FILE" 2>/dev/null || true; } | head -n 1)"
  URL="$(awk -F '\t' '$1 == "remote" { print $2 }' "$DIR/plan.txt")"
  NEW_URL="$(awk -F '\t' '$1 == "remote" { print $3 }' "$DIR/plan.txt")"
  GITHUB_FROM="$(awk -F '\t' '$1 == "github" { print $2 }' "$DIR/plan.txt")"
  GITHUB_TO="$(awk -F '\t' '$1 == "github" { print $3 }' "$DIR/plan.txt")"
}
field() { printf '%s' "$1" | cut -f "$2"; }

# A folder move (the code folders, Claude's): done, to-do, or unknown (neither is the planned folder alone).
move_state() {
  local old="$1" new="$2" id="$3"
  if ! exists "$old" && [ "$(file_id "$new")" = "$id" ]; then echo done
  elif [ "$(file_id "$old")" = "$id" ] && ! exists "$new"; then echo to-do
  else echo unknown; fi
}
# Every planned worktree, at its new place, points at the moved repo.
repair_state() {
  local line path
  for line in ${PLAN_LINES[@]+"${PLAN_LINES[@]}"}; do
    [ "$(field "$line" 1)" = worktree ] || continue
    path="$(field "$line" 3)"
    [ "$(git -C "$path" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" = "$NEW/.git" ] || { echo to-do; return; }
  done
  echo done
}
# A rename in the home config: done, to-do (at its turn, or before its folder's own rename), or unknown. Done:
# what was at $from is at $to, or is the backup of $to (the edit of a renamed file writes a new file, and keeps
# the old one, by a hard link, as its backup).
rename_state() {
  local from="$1" to="$2" id="$3" now="$4"
  if ! exists "$from" && exists "$to" \
    && { [ "$(file_id "$to")" = "$id" ] || { [ -n "$STAMP" ] && [ "$(file_id "$to.before-move-$STAMP")" = "$id" ]; }; }; then
    echo done
  elif ! exists "$to" && { [ "$(file_id "$from")" = "$id" ] || [ "$(file_id "$now")" = "$id" ]; }; then echo to-do
  else echo unknown; fi
}
# An edit of $1 (where the renames put the file; $4 is where it was planned): done (the planned bytes after,
# its backup the planned bytes before), to-do, or unknown.
# Where the file planned at $1 is now: the deepest rename done of it, or of a folder above it, says (a rename's
# new path already holds its folders' new names: they are renamed first).
now_path() {
  local planned="$1" found="$1" line from
  for line in "${PLAN_LINES[@]}"; do
    [ "$(field "$line" 1)" = rename ] || continue
    from="$(field "$line" 5)"
    case "$planned" in "$from" | "$from"/*) ;; *) continue ;; esac
    [ "$(line_state "$line")" = done ] || continue
    found="$(field "$line" 3)${planned:${#from}}"
  done
  printf '%s' "$found"
}
edit_state() {
  local file="$1" before="$2" after="$3" planned="$4" current
  if exists "$file"; then
    current="$(sha "$file")"
    if [ "$current" = "$after" ] && [ -n "$STAMP" ] && [ "$(sha "$file.before-move-$STAMP")" = "$before" ]; then
      echo done
      return
    fi
  else
    current="$(sha "$(now_path "$planned")")"
  fi
  if [ "$current" = "$before" ]; then echo to-do; else echo unknown; fi
}
# The state of plan line $1 (a local step), or nothing for a line that is not a step.
line_state() {
  local line="$1"
  case "$(field "$line" 1)" in
    folder) move_state "$(field "$line" 2)" "$(field "$line" 3)" "$(field "$line" 4)" ;;
    claude) move_state "$PROJECTS/$(field "$line" 2)" "$PROJECTS/$(field "$line" 3)" "$(field "$line" 4)" ;;
    rename) rename_state "$(field "$line" 2)" "$(field "$line" 3)" "$(field "$line" 4)" "$(field "$line" 5)" ;;
    edit) edit_state "$(field "$line" 2)" "$(field "$line" 3)" "$(field "$line" 4)" "$(field "$line" 6)" ;;
  esac
}
# Every planned copy of an edited file still holds the bytes the plan names: checked before the first change.
check_planned_copies() {
  local line copy
  for line in "${PLAN_LINES[@]}"; do
    [ "$(field "$line" 1)" = edit ] || continue
    copy="$DIR/edits/$(field "$line" 5).new"
    [ "$(sha "$copy")" = "$(field "$line" 4)" ] || stop "the planned copy of $(field "$line" 2) changed after the plan was saved: $copy"
  done
}

# Some local step is done (or the app's re-key started): the plan already ran in part.
ran_in_part() {
  local line
  has_step app-started && return 0
  for line in "${PLAN_LINES[@]}"; do
    [ "$(line_state "$line")" != done ] || return 0
  done
  return 1
}

# What is left of the saved plan, for the words of a stop.
left_to_do() {
  local line kind state
  printf 'Left to do:\n'
  for line in "${PLAN_LINES[@]}"; do
    kind="$(field "$line" 1)"
    state="$(line_state "$line")"
    [ "$state" != done ] || continue
    case "$kind" in
      folder) printf '  Move %s to %s\n' "$(field "$line" 2)" "$(field "$line" 3)" ;;
      claude) printf "  Rename Claude's folder %s to %s\n" "$(field "$line" 2)" "$(field "$line" 3)" ;;
      rename) printf '  Rename %s to %s\n' "$(field "$line" 5)" "$(field "$line" 3)" ;;
      edit) printf '  Change %s\n' "$(field "$line" 2)" ;;
    esac
    [ "$state" != unknown ] || printf '    (neither as planned nor done: check it first)\n'
  done
  [ "$(repair_state)" = done ] || printf '  Repair the links of the worktrees to the moved repo\n'
  if ! has_step app-done; then
    if has_step app-started; then printf "  Corc the Cyborg's re-key (it goes on from its own record)\n"; else printf "  Corc the Cyborg's re-key\n"; fi
  fi
  has_step github-done || printf '  Rename the repo on GitHub, %s to %s\n' "$GITHUB_FROM" "$GITHUB_TO"
  has_step remote-done || printf '  Point the remote at %s\n' "$NEW_URL"
}

# The lines that undo the local steps done so far, newest first (only before the app's re-key started).
undo_lines() {
  local i line kind olds="" moved=""
  for ((i = ${#PLAN_LINES[@]} - 1; i >= 0; i--)); do
    line="${PLAN_LINES[$i]}"
    kind="$(field "$line" 1)"
    [ "$(line_state "$line")" = done ] || continue
    case "$kind" in
      edit) printf 'ln -f %q %q\n' "$(field "$line" 2).before-move-$STAMP" "$(field "$line" 2)" ;;
      claude) printf '[ ! -e %q ] && mv %q %q\n' "$PROJECTS/$(field "$line" 2)" "$PROJECTS/$(field "$line" 3)" "$PROJECTS/$(field "$line" 2)" ;;
      rename) printf '[ ! -e %q ] && mv %q %q\n' "$(field "$line" 2)" "$(field "$line" 3)" "$(field "$line" 2)" ;;
      folder)
        printf '[ ! -e %q ] && mv %q %q\n' "$(field "$line" 2)" "$(field "$line" 3)" "$(field "$line" 2)"
        moved=1
        ;;
    esac
  done
  for line in "${PLAN_LINES[@]}"; do
    [ "$(field "$line" 1)" != worktree ] || olds="$olds $(printf '%q' "$(field "$line" 2)")"
  done
  # Undone last, after every folder is back: the worktree links to the old paths.
  [ -z "$moved" ] || [ -z "$olds" ] || printf 'git -C %q worktree repair%s\n' "$OLD" "$olds"
}

# The two lines that go on with this plan, from wherever the repo is now.
finish_lines() {
  local home="$OLD" dir="${1:-$DIR}"
  [ -d "$OLD" ] || home="$NEW"
  printf 'To go on from where it stopped once the cause is fixed, paste these two lines:\n'
  printf '  cd %q\n' "$PARENT"
  printf '  bash %q --go %q\n' "$home/Scripts/rename-code-folder.sh" "$dir"
}
KEEP_QUIT="Keep Corc the Cyborg quit until this run is done."

# The newest record of the app's re-key in its data folder.
app_record() {
  local record sha found=""
  sha="$(awk -F '\t' '$1 == "app-plan" { print $2 }' "$DIR/plan.txt" 2>/dev/null)" || sha=""
  is_sha "$sha" || return 0
  for record in "$DATA/migration"/move-*.json; do
    [ -f "$record" ] || continue
    if jq -e --arg sha "$sha" --arg format "$APP_RECORD_FORMAT" '.format == $format and .planSHA256 == $sha' \
      "$record" >/dev/null 2>&1; then found="$record"; fi
  done
  printf '%s' "$found"
}
# The app's record of this plan says its re-key ran to the end.
app_record_done() {
  local record
  record="$(app_record)"
  [ -n "$record" ] && [ "$(jq -r '.result // empty' "$record" 2>/dev/null)" = done ]
}
APP_UNCHANGED=""

# The words after "Stopped: …" once something changed: what was done, and the lines that undo it (before the
# app's re-key started) or that finish the run (after).
stop_text() {
  local undo record
  if [ "$GITHUB_STATE" = done ] || has_step github-done; then printf 'The repo on GitHub is renamed to %s.\n' "$GITHUB_TO"
  elif [ "$GITHUB_STATE" = asked ]; then printf 'The rename on GitHub was asked for, and may have happened.\n'
  else printf 'GitHub was not changed.\n'; fi
  [ -n "$DIR" ] || { printf '%s\n' "$KEEP_QUIT"; return 0; }
  if has_step app-started; then
    printf "Corc the Cyborg's re-key ran, or started: Corc the Cyborg's saved state may already name %s. Do not move the folders back.\n" "$NEW"
    record="$(app_record)"
    [ -z "$record" ] || printf "Its record: %s (the next --go goes on from it)\n" "$record"
  else
    if [ -n "$APP_UNCHANGED" ]; then
      if grep -qF -- "$APP_DATA_CHANGED" "$OUT_FILE" 2>/dev/null; then
        # Going on can only fail the same way: the undo alone, then the dry run again.
        printf "Corc the Cyborg's re-key changed nothing: its data changed since the dry run. Undo with the lines below, then run the dry run again.\n"
        printf 'To undo what was done, paste these lines in this order:\n'
        undo_lines | sed 's/^/  /'
        printf '%s\n' "$KEEP_QUIT"
        return 0
      fi
      printf "Corc the Cyborg's re-key changed nothing (it keeps no record of this plan); its words above say why.\n"
    fi
    undo="$(undo_lines)"
    if [ -n "$undo" ]; then
      printf 'To undo what was done, paste these lines in this order:\n'
      printf '%s\n' "$undo" | sed 's/^/  /'
      printf 'Or, instead of the undo:\n'
    else
      printf 'Nothing was moved or edited.\n'
    fi
  fi
  printf '%s\n' "$KEEP_QUIT"
  [ -z "$TIMED_OUT" ] || longer_words
  [ -z "$TIMED_OUT" ] || printf '\n'
  finish_lines
}
# A stop after the first change.
fail() {
  TOLD=1
  printf 'Stopped: %s\n' "$*" >&2
  stop_text >&2
  exit 1
}

move_step() {
  local old="$1" new="$2" id="$3"
  case "$(move_state "$old" "$new" "$id")" in
    done) say "(Already moved: $old to $new.)"; return ;;
    unknown) fail "neither $old nor $new is the planned folder alone." ;;
  esac
  mv -- "$old" "$new" || fail "$old could not be moved to $new."
  [ "$(move_state "$old" "$new" "$id")" = done ] || fail "$new is not the folder that was at $old."
  say "Moved $old to $new"
}

repair_step() {
  local line paths=()
  [ "$(repair_state)" != done ] || return 0
  for line in "${PLAN_LINES[@]}"; do
    [ "$(field "$line" 1)" != worktree ] || paths+=("$(field "$line" 3)")
  done
  [ "${#paths[@]}" -gt 0 ] || return 0
  git -C "$NEW" worktree repair "${paths[@]}" >/dev/null 2>&1 || fail "git worktree repair failed."
  [ "$(repair_state)" = done ] || fail "a worktree does not point at $NEW after the repair."
  say "Repaired the links of ${#paths[@]} worktree(s)."
}

# A file or folder of the home config gets its new name; what is in a folder goes with it.
rename_step() {
  local from="$1" to="$2" id="$3" now="$4"
  case "$(rename_state "$from" "$to" "$id" "$now")" in
    done) say "(Already renamed: $now to $to.)"; return ;;
    unknown) fail "neither $now nor $to is the planned file or folder alone." ;;
  esac
  [ "$(file_id "$from")" = "$id" ] || fail "$from is not there to be renamed."
  mv -- "$from" "$to" || fail "$from could not be renamed to $to."
  [ "$(rename_state "$from" "$to" "$id" "$now")" = done ] || fail "$to is not what was at $from."
  say "Renamed $now to $to"
}

edit_step() {
  local file="$1" before="$2" after="$3" new="$DIR/edits/$4.new" planned="$5" backup temporary
  [ "$(sha "$new")" = "$after" ] || fail "the planned copy of $file ($new) changed after the plan was saved."
  case "$(edit_state "$file" "$before" "$after" "$planned")" in
    done) say "(Already changed: $file.)"; return ;;
    unknown) fail "$file changed after the plan was checked." ;;
  esac
  exists "$file" || fail "$file is not there: its rename did not happen."
  backup="$file.before-move-$STAMP"
  # A backup of this run's stamp that does not hold the file is this run's own, cut short: made again.
  if exists "$backup" && [ "$(sha "$backup")" != "$before" ]; then rm -f -- "$backup"; fi
  # The backup is the file itself, by a hard link: the edit writes a new file in its place, so the backup keeps
  # the file's bytes, modes and inode (a renamed file is known by its inode).
  exists "$backup" || ln -- "$file" "$backup" || fail "$file could not be backed up."
  [ "$(sha "$backup")" = "$before" ] || fail "the backup $backup does not hold $file as it was."
  temporary="$(dirname "$file")/.$(basename "$file").move-$STAMP"
  if ! { cp -p "$file" "$temporary" && cat "$new" >"$temporary" && mv -f "$temporary" "$file"; }; then
    rm -f -- "$temporary"
    fail "$file could not be written."
  fi
  [ "$(sha "$file")" = "$after" ] || fail "$file does not hold the planned change."
  say "Changed $file (backup: $backup)"
}

# Takes the line $1 out of the steps file.
take_back() {
  { grep -vxF -- "$1" "$STEPS_FILE" || true; } >"$STEPS_FILE.new" && mv -f "$STEPS_FILE.new" "$STEPS_FILE" \
    || fail "$STEPS_FILE could not be written."
}

app_step() {
  local code=0 problem record
  if has_step app-done || has_step app-nothing; then say "(Corc the Cyborg's re-key is already done.)"; return; fi
  has_step app-started || note_step app-started
  say "Corc the Cyborg re-keys its saved state:"
  OUT_FILE="$DIR/app-go-$(stamp).txt"
  APP_PID_FILE="$DIR/app.pid"
  run_app "$OLD" "$NEW" --go "$DIR/app-plan.json" || code=$?
  APP_PID_FILE=""
  show_app_output
  problem="$(app_problem "$code")"
  [ "$code" != 142 ] || TIMED_OUT=1
  record="$(app_record)"
  if [ -z "$problem" ]; then
    # Exit 0 is not enough: the app's record of this plan says done, or the app said there was nothing to change.
    if app_record_done; then note_step app-done
    elif grep -qxF -- "$APP_NOTHING_LINE" "$OUT_FILE"; then note_step app-nothing
    else
      problem="ended (exit 0), but keeps no record that it re-keyed this plan (in $DATA/migration), and did not say there was nothing to change"
    fi
  elif [ -z "$record" ]; then
    # A refusal before its first change: it keeps no record of this plan. The step did not start; the undo holds.
    take_back app-started
    APP_UNCHANGED=1
  fi
  if [ -n "$SIGNALLED" ]; then
    if [ "$code" -gt 128 ] && [ "$code" != 142 ]; then
      fail "the run was interrupted ($SIGNALLED), and Corc the Cyborg's re-key was stopped too (exit $code)."
    fi
    fail "the run was interrupted ($SIGNALLED); Corc the Cyborg's step was let finish first."
  fi
  [ -z "$problem" ] || fail "Corc the Cyborg's re-key $problem."
  say "Corc the Cyborg re-keyed its saved state."
}

# Every local step, checked again before the one step outside this Mac; every worktree clean and pushed.
check_done() {
  local line path paths=("$NEW")
  for line in "${PLAN_LINES[@]}"; do
    case "$(field "$line" 1)" in
      folder) [ "$(line_state "$line")" = done ] || fail "$(field "$line" 3) is not where the plan put it." ;;
      claude) [ "$(line_state "$line")" = done ] || fail "Claude's folder $(field "$line" 3) is not where the plan put it." ;;
      rename) [ "$(line_state "$line")" = done ] || fail "$(field "$line" 3) is not where the plan put it." ;;
      edit) [ "$(line_state "$line")" = done ] || fail "$(field "$line" 2) does not hold the planned change." ;;
      worktree) paths+=("$(field "$line" 3)") ;;
    esac
  done
  [ "$(repair_state)" = done ] || fail "a worktree does not point at $NEW."
  has_step app-nothing || app_record_done \
    || fail "Corc the Cyborg keeps no record that its re-key of this plan ran to the end (in $DATA/migration)."
  for path in "${paths[@]}"; do
    [ -z "$(git --no-optional-locks -C "$path" status --porcelain 2>&1)" ] || fail "$path has changes that are not committed."
    [ -n "$(git -C "$path" branch -r --contains HEAD 2>/dev/null)" ] || fail "$path has commits that are not pushed."
  done
}

GITHUB_STATE=""
github_stop() {
  TOLD=1
  {
    printf 'Stopped: the rename on GitHub failed: %s\n' "$1"
    printf 'Every local step is done.\n'
    printf '%s\n' "$KEEP_QUIT"
    finish_lines
  } >&2
  exit 1
}
github_step() {
  local to_name="${GITHUB_TO#*/}"
  if has_step github-done; then say "(The repo on GitHub is already $GITHUB_TO.)"; return; fi
  gh auth token >/dev/null 2>&1 || github_stop "gh is not signed in. Run gh auth login first."
  gh_view "$GITHUB_TO"
  if [ "$GH_CODE" = 0 ]; then
    has_step github-started || fail "the name $GITHUB_TO is taken on GitHub."
    note_step github-done
    say "(The repo on GitHub is already $GITHUB_TO.)"
    return
  fi
  gh_not_found || github_stop "$(gh_problem "$GITHUB_TO")"
  has_step github-started || note_step github-started
  GITHUB_STATE=asked
  gh repo rename "$to_name" --repo "$GITHUB_FROM" --yes >/dev/null 2>&1 || github_stop "gh repo rename did not work."
  GITHUB_STATE=done
  note_step github-done
  say "Renamed the repo on GitHub: $GITHUB_FROM is now $GITHUB_TO"
}

remote_stop() {
  TOLD=1
  {
    printf 'Stopped: %s The repo on GitHub is renamed.\n' "$1"
    printf '%s\n' "$KEEP_QUIT"
    printf 'Paste this line:\n'
    printf '  git -C %q remote set-url origin %q\n' "$NEW" "$NEW_URL"
  } >&2
  exit 1
}
remote_step() {
  local current
  current="$(git -C "$NEW" config --get remote.origin.url 2>/dev/null || true)"
  if [ "$current" != "$NEW_URL" ]; then
    [ "$current" = "$URL" ] || remote_stop "the remote is ${current:-not set}, not $URL."
    git -C "$NEW" remote set-url origin "$NEW_URL" >/dev/null 2>&1 || remote_stop "the remote could not be set."
    [ "$(git -C "$NEW" config --get remote.origin.url 2>/dev/null || true)" = "$NEW_URL" ] \
      || remote_stop "the remote could not be set."
  fi
  note_step remote-done
  say "The remote now points at $NEW_URL"
}

go() {
  local saved recheck line kind busy started
  DIR="$1"
  say "Renaming the code folder: running the saved plan."
  take_run_lock
  [ -f "$DIR/plan.txt" ] && [ -f "$DIR/plan.sha256" ] && [ -f "$DIR/app-plan.json" ] || stop "$DIR is not a saved plan."
  saved="$(cat "$DIR/plan.sha256")"
  [ "$(sha "$DIR/plan.txt")" = "$saved" ] || stop "the saved plan was changed after it was saved."
  [ "$(head -n 1 "$DIR/plan.txt")" = "$(printf 'format\t%s' "$PLAN_FORMAT")" ] || stop "the saved plan was made by another version of this script. Run the dry run again."
  grep -qxF -- "$(printf 'folders\t%s\t%s' "$OLD" "$NEW")" "$DIR/plan.txt" || stop "the saved plan is for other folders than $OLD."
  load_plan_lines
  if has_step finished; then
    [ "$HERE" = "$NEW_NAME" ] || stop "the saved plan in $DIR ran to the end, but the code folder is $OLD again."
    TOLD=1
    say "Nothing to do: the saved plan in $DIR already ran to the end."
    exit 0
  fi
  check_other_runs
  check_app_still_running
  if ran_in_part; then
    [ -n "$(started_at "$DIR")" ] \
      || stop "the folders are already as this plan would make them, but no run of this plan made them (another saved plan's run did)."
    STARTED=1
  fi
  check_planned_copies
  if [ -n "$STARTED" ]; then
    say "An earlier --go of this plan stopped part way: going on from where it stopped."
    check_tools
    check_app_quit
    busy="$(busy_processes "$OLD" "$OLD_WT" "$OLD_LANES" "$NEW" "$NEW_WT" "$NEW_LANES")" \
      || fail "the list of running programs could not be read."
    [ -z "$busy" ] || fail "$BUSY_WORDS. Close them (or cd out of them), then run this again:
$busy"
    has_step github-done || check_signed_in
  else
    [ "$HERE" = "$OLD_NAME" ] || stop "the code folder is already $main, but the plan in $DIR never ran."
    check_preconditions go
    recheck="$DIR/check-$(stamp)"
    mkdir -m 700 "$recheck" || stop "$recheck could not be made."
    made "$recheck"
    compute_plan "$recheck"
    [ "$(sha "$recheck/plan.txt")" = "$saved" ] \
      || stop "something changed since the dry run, so the plan is not the one you read. Run the dry run again."
    tidy
    say "The checks passed, and the plan is the one the dry run saved."
  fi
  if [ -z "$STAMP" ]; then
    STAMP="$(stamp)"
    printf 'stamp %s\n' "$STAMP" >>"$STEPS_FILE" || stop "$STEPS_FILE could not be written."
  fi
  printf '%s\n' "$0" >>"$DIR/ran-from.txt"
  started="$(now_time)" || stop "the time could not be read."
  printf 'started %s\n' "$started" >>"$STEPS_FILE" || stop "$STEPS_FILE could not be written."
  arm_signals
  STARTED=1
  for line in "${PLAN_LINES[@]}"; do
    [ "$(field "$line" 1)" != folder ] || move_step "$(field "$line" 2)" "$(field "$line" 3)" "$(field "$line" 4)"
  done
  repair_step
  for line in "${PLAN_LINES[@]}"; do
    kind="$(field "$line" 1)"
    case "$kind" in
      claude) move_step "$PROJECTS/$(field "$line" 2)" "$PROJECTS/$(field "$line" 3)" "$(field "$line" 4)" ;;
      rename) rename_step "$(field "$line" 2)" "$(field "$line" 3)" "$(field "$line" 4)" "$(field "$line" 5)" ;;
      edit) edit_step "$(field "$line" 2)" "$(field "$line" 3)" "$(field "$line" 4)" "$(field "$line" 5)" "$(field "$line" 6)" ;;
    esac
  done
  app_step
  check_done
  say "Every local step is done and checked."
  github_step
  remote_step
  note_step finished
  say "Done. Start new sessions from $NEW"
}

case "${1:-}" in
  "") dry_run ;;
  --go)
    [ -n "${2:-}" ] || stop "--go needs the saved plan's folder."
    go "$2"
    ;;
  *) stop "unknown option $1. Run it with no option for the dry run, or with --go <saved plan>." ;;
esac
