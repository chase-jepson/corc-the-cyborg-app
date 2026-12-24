#!/usr/bin/env bash
# The isolation guard for live Codex runs (Codex automation plan 2026-11-01, CX0, A9 and A10). Every live Codex run
# (the cx harness, any lane's probe, a Debug app run) calls it BY ABSOLUTE PATH with the folder it gives Codex as
# CODEX_HOME: `before` ahead of the run, `after` once every Codex process of the run has ended.
#
#   codex-test-home-guard.sh check     <home>             the rules below; writes nothing
#   codex-test-home-guard.sh check-new <home>             before making a home: nothing there yet, and not under an owner home
#   codex-test-home-guard.sh check-work <folder>          Codex's working folder: no folder from it up to / holds an owner home
#   codex-test-home-guard.sh before    <home> <record>    check, then the tripwire into a new <record>
#   codex-test-home-guard.sh after     <home> <record>    check again, then the tripwire against <record>
#
# Every path argument must be full, with no `.` or `..` step: the kernel follows a link before a `..`, a spelling-based
# walk does not (`<F>/nothing/../owner/.codex/x` looks fine to anything that walks up by name).
#
# check refuses <home> when:
#   1. it is not a full path, or no folder is there;
#   2. it is, links to, or is inside an owner Codex home (<owner>/.codex, <owner>/.codex-work), or holds one. Every link
#      is resolved first (`pwd -P`, for the home and for each owner home), then each folder from the home up to / is
#      compared with the owner homes by device and inode, never by spelling (this Mac's volume ignores case, and a link
#      can hide in any step of a path);
#   3. it has no marker file, .corc-codex-test-home: a regular file the setup step made (this closes wrong folders
#      such as ~/.claude, which no owner rule names);
#   4. it is not mode 700, or not this user's;
#   5. a link inside it lands in an owner Codex home or in a folder that holds one (~, /), or follows itself round.
#      Each link is followed one readlink at a time (32 at most), so a chain of links to nothing is followed to its
#      end; where that end is missing, the deepest part that exists is the landing: a write creates below it, and a
#      `.` or `..` step in the missing part is a refusal (nothing can say where it would land). A link that lands in a
#      folder outside the home counts that folder's links too (16 folders at most);
#   6. a file inside it has a second name (a hard link): a write through one name changes the other.
#   The owners are the account database's home, always (a run under a scratch HOME still guards the real one), and
#   CODEX_GUARD_OWNER_HOME when it is set: only the guard's tests may, on a folder under
#   /private/tmp/test-codex-test-home-guard.*. Nothing inside the home is listed until rule 2 passes, so an owner home is
#   refused before anything in it is looked at.
#
# check-work refuses a folder when any folder from it up to / holds a `.codex` that is an owner Codex home: Codex can
# read that home's config.toml as a project layer (a read leaves no trace the tripwire can see). More than Codex's own
# walk: fail closed.
#
# before and after refuse a <record> inside an owner Codex home or inside the home, or one that is a link. The record
# holds the home's identity: `after` on another home can't check.
#
# The tripwire. The owner is CODEX_GUARD_OWNER_HOME when set, else the account database's home. STAT ONLY: no file's
# contents are read, and no name or count leaves it.
#   - <owner>/.codex's config.toml, history.jsonl, auth.json: size, mtime, ctime, inode, through a link (`stat -L`: a
#     linked entry's writes land in its target);
#   - `tree`: ONE shasum over every entry under <owner>/.codex (inode, size, mtime, ctime), and over what each link in
#     it leads to: a linked file's stat, a linked folder's whole tree (16 folders at most; a link to a folder that holds
#     the home can't be walked: could not check). It sees what the named files can't: tmp/arg0, the log and sqlite
#     stores, a new rollout in sessions/YYYY/MM/DD/ (which changes no time on sessions/ itself).
# after names each entry that changed. A change means the run wrote there OR the owner's own Codex use (any Codex
# pane, the installed Corc's usage poll) touched the tree meanwhile: either way the run proves nothing and is void.
#
# Exit 0: passed. Exit 1: refused, or an owner file changed. Exit 2: could not check (usage, a tool failed). A tool's
# own error text is never shown: it could name a file under sessions/.
set -Eeuo pipefail
# Any step that fails is "could not check", never set -e's 1, which reads as "refused". -E: functions too.
trap 'echo "codex-test-home-guard: a step failed at line $LINENO" >&2; exit 2' ERR

marker=".corc-codex-test-home"
max_link_steps=32
max_scanned_folders=16
test_owner_prefix="/private/tmp/test-codex-test-home-guard."

usage() {
  echo "usage: $0 check <home> | check-new <home> | check-work <folder> | before <home> <record> | after <home> <record>" >&2
  exit 2
}

refuse() {
  echo "codex-test-home-guard: refused: $1" >&2
  exit 1
}

cannot_check() {
  echo "codex-test-home-guard: could not check: $1" >&2
  exit 2
}

# A path argument is full, with no `.` or `..` step.
require_plain_path() {
  case "$1" in
    /*) ;;
    *) refuse "$1 is not a full path" ;;
  esac
  case "/$1/" in
    */./* | */../*) refuse "$1 has a . or .. step: pass the path itself" ;;
  esac
}

# A folder's path with every link resolved: -P, so a `..` is the kernel's, never the spelling's.
resolved() {
  (cd -P "$1" 2>/dev/null && pwd -P)
}

# "<device>:<inode>" of a resolved path (the entry itself: the path holds no link).
identity() {
  /usr/bin/stat -f '%d:%i' "$1" 2>/dev/null
}

# Whether the resolved `path`, or a folder above it, has one of the identities in the file `ids`. It runs inside
# `if`, where set -e does not apply, so each step that fails exits 2 itself: a failed step must never read as "no".
is_at_or_under() {
  local path="$1" ids="$2" id
  while :; do
    id="$(identity "$path")" || exit 2
    /usr/bin/grep -qxF -e "$id" "$ids" && return 0
    [ $? -eq 1 ] || exit 2
    [ "$path" != "/" ] || return 1
    path="$(/usr/bin/dirname "$path")" || exit 2
  done
}

# Where a write through `path` lands, resolved, on stdout: one readlink at a time; a part that is not there goes up
# one step (what a write would create sits below the deepest part that exists). Status 3: it follows itself round.
# Status 4: a `.` or `..` step in a part that is not there, so nothing can say where it lands. Status 2: a tool failed.
# It runs only in a command substitution, a subshell of its own: there it drops the ERR trap, which would turn every
# status into 2, and each step says its own status.
link_landing() {
  trap - ERR
  local path="$1" steps=0 target
  while :; do
    if [ -L "$path" ]; then
      steps=$((steps + 1))
      [ "$steps" -le "$max_link_steps" ] || return 3
      target="$(/usr/bin/readlink "$path" 2>/dev/null)" || return 2
      case "$target" in
        /*) path="$target" ;;
        *) path="$(/usr/bin/dirname "$path")/$target" ;;
      esac
    elif [ -e "$path" ]; then
      /bin/realpath "$path" 2>/dev/null || return 2
      return 0
    else
      [ "$path" != "/" ] || return 2
      case "$(/usr/bin/basename "$path")" in
        . | ..) return 4 ;;
      esac
      path="$(/usr/bin/dirname "$path")" || return 2
    fi
  done
}

# `path` with every link resolved, on stdout; nothing for a link to nothing. Only in a command substitution.
real_or_nothing() {
  trap - ERR
  /bin/realpath "$1" 2>/dev/null || true
}

# The owner Codex homes that exist, resolved, into $work/owner-codex, and their identities into $work/owner-ids.
load_owners() {
  local owner name
  : >"$work/owner-codex"
  while IFS= read -r owner; do
    # A home it can't search would read as having no Codex home at all, and `after` could never trip.
    [ -x "$owner" ] || cannot_check "the owner home $owner can't be searched"
    for name in .codex .codex-work; do
      if [ -e "$owner/$name" ]; then
        resolved "$owner/$name" >>"$work/owner-codex"
      elif [ -L "$owner/$name" ]; then
        refuse "$owner/$name is a link that leads nowhere: where the owner's Codex writes is unknown"
      fi
    done
  done <"$work/owner-homes"
  : >"$work/owner-ids"
  while IFS= read -r owner; do
    identity "$owner" >>"$work/owner-ids"
  done <"$work/owner-codex"
}

# The links inside the resolved home `real`, and inside any outside folder one of them lands in (rule 5).
check_links() {
  local real="$1" home="$2" index=0 folder link target status owner seen known
  local folders=("$real")
  while [ "$index" -lt "${#folders[@]}" ]; do
    folder="${folders[$index]}"
    index=$((index + 1))
    [ "$index" -le "$max_scanned_folders" ] || refuse "links in $home lead to more than $max_scanned_folders folders"
    /usr/bin/find -P "$folder" -type l -print0 2>/dev/null >"$work/links"
    while IFS= read -r -d '' link; do
      status=0
      target="$(link_landing "$link")" || status=$?
      case "$status" in
        0) ;;
        3) refuse "a link in $home follows itself round: ${link#"$real"/}" ;;
        4) refuse "a link in $home has a . or .. step in a part that is not there: ${link#"$real"/}" ;;
        *) cannot_check "a link in $home could not be followed" ;;
      esac
      if is_at_or_under "$target" "$work/owner-ids"; then
        refuse "a link in $home leads into an owner Codex home: ${link#"$real"/}"
      fi
      identity "$target" >"$work/target-id"
      while IFS= read -r owner; do
        if is_at_or_under "$owner" "$work/target-id"; then
          refuse "a link in $home leads to a folder that holds an owner Codex home: ${link#"$real"/}"
        fi
      done <"$work/owner-codex"
      if [ -d "$target" ] && ! is_at_or_under "$target" "$work/home-id"; then
        seen=0
        for known in "${folders[@]}"; do
          [ "$known" != "$target" ] || seen=1
        done
        [ "$seen" -eq 1 ] || folders+=("$target")
      fi
    done <"$work/links"
  done
}

# The check (rules 1 to 6). Sets `real`, the home's resolved path, and writes $work/home-id.
check() {
  local owner
  require_plain_path "$home"
  [ -d "$home" ] || refuse "no folder at $home"
  real="$(resolved "$home")"
  if is_at_or_under "$real" "$work/owner-ids"; then
    refuse "$home is, links to, or is inside an owner Codex home"
  fi
  identity "$real" >"$work/home-id"
  while IFS= read -r owner; do
    if is_at_or_under "$owner" "$work/home-id"; then
      refuse "$home holds an owner Codex home"
    fi
  done <"$work/owner-codex"
  [ "$(/usr/bin/stat -f '%u' "$real")" = "$(/usr/bin/id -u)" ] || refuse "$home is not this user's"
  if [ ! -f "$real/$marker" ] || [ -L "$real/$marker" ]; then
    refuse "$home has no $marker file: only a folder set up as a Codex test home may be one"
  fi
  [ "$(/usr/bin/stat -f '%Lp' "$real")" = "700" ] || refuse "$home is not mode 700"
  check_links "$real" "$home"
  /usr/bin/find -P "$real" -type f -links +1 2>/dev/null >"$work/hard"
  if [ -s "$work/hard" ]; then
    refuse "a file in $home has another name (a hard link): $(/usr/bin/head -1 "$work/hard")"
  fi
}

# Before anything is made at `home`: nothing is there, and what would be made is not under an owner Codex home.
check_new() {
  local landing status=0
  require_plain_path "$home"
  if [ -e "$home" ] || [ -L "$home" ]; then
    refuse "something is already at $home"
  fi
  landing="$(link_landing "$home")" || status=$?
  case "$status" in
    0) ;;
    3) refuse "$home follows a link round" ;;
    4) refuse "$home has a . or .. step in a part that is not there" ;;
    *) cannot_check "$home could not be followed" ;;
  esac
  if is_at_or_under "$landing" "$work/owner-ids"; then
    refuse "$home would be inside an owner Codex home"
  fi
}

# Codex's working folder `home`: no folder from it up to / holds a `.codex` that is an owner Codex home.
check_work() {
  local folder
  require_plain_path "$home"
  [ -d "$home" ] || refuse "no folder at $home"
  folder="$(resolved "$home")"
  while :; do
    if [ -d "$folder/.codex" ] && is_at_or_under "$(resolved "$folder/.codex")" "$work/owner-ids"; then
      refuse "$home is under $folder: Codex could read $folder/.codex, an owner Codex home, as a project layer"
    fi
    [ "$folder" != "/" ] || return 0
    folder="$(/usr/bin/dirname "$folder")"
  done
}

# The record is outside every owner Codex home and outside the home (`check` has run), in a folder that exists.
check_record() {
  local record="$1" folder
  if [ -L "$record" ]; then
    refuse "$record is a link"
  fi
  folder="$(resolved "$(/usr/bin/dirname "$record")")" || cannot_check "no folder for $record"
  if is_at_or_under "$folder" "$work/owner-ids"; then
    refuse "$record is inside an owner Codex home"
  fi
  if is_at_or_under "$folder" "$work/home-id"; then
    refuse "$record is inside $home"
  fi
}

# Into $work/tree-lines, one line per entry with no name: every entry under the Codex home `codex`, a linked file's
# stat, and the whole tree of each folder a link leads to (`max_scanned_folders` at most). A link to nothing counts
# as itself. A link to a folder that holds the home can't be walked: could not check. No tool's error text.
tree_lines() {
  local index=0 root link target seen known
  local roots
  roots=("$(resolved "$1")")
  : >"$work/tree-lines"
  printf '%s\n' "${roots[0]}" >"$work/codex-real"
  while [ "$index" -lt "${#roots[@]}" ]; do
    root="${roots[$index]}"
    index=$((index + 1))
    [ "$index" -le "$max_scanned_folders" ] || cannot_check "links in the owner's Codex home lead to too many folders"
    /usr/bin/find -P "$root" -exec /usr/bin/stat -f '%i %z %Fm %Fc' {} + 2>/dev/null >>"$work/tree-lines"
    /usr/bin/find -P "$root" -type l -print0 2>/dev/null >"$work/tree-links"
    while IFS= read -r -d '' link; do
      target="$(real_or_nothing "$link")"
      [ -n "$target" ] || continue
      if [ ! -d "$target" ]; then
        /usr/bin/stat -f '%i %z %Fm %Fc' "$target" 2>/dev/null >>"$work/tree-lines"
        continue
      fi
      identity "$target" >"$work/target-id"
      if is_at_or_under "$(/usr/bin/head -1 "$work/codex-real")" "$work/target-id"; then
        if [ "$target" = "$(/usr/bin/head -1 "$work/codex-real")" ]; then
          continue
        fi
        cannot_check "a link in the owner's Codex home leads to a folder that holds it"
      fi
      seen=0
      for known in "${roots[@]}"; do
        [ "$known" != "$target" ] || seen=1
      done
      [ "$seen" -eq 1 ] || roots+=("$target")
    done <"$work/tree-links"
  done
}

# The tripwire: one line per entry, stat only, no tool's error text. The second line is the home's identity.
tripwire() {
  local codex="$1/.codex" name line tree
  printf 'owner %s\n' "$1"
  printf 'home %s\n' "$(/usr/bin/head -1 "$work/home-id")"
  for name in config.toml history.jsonl auth.json; do
    if [ -e "$codex/$name" ]; then
      line="$(/usr/bin/stat -L -f '%z %Fm %Fc %i' "$codex/$name" 2>/dev/null)"
      printf '%s %s\n' "$name" "$line"
    elif [ -L "$codex/$name" ]; then
      line="$(/usr/bin/stat -f '%z %Fm %Fc %i' "$codex/$name" 2>/dev/null)"
      printf '%s link-to-nothing %s\n' "$name" "$line"
    else
      printf '%s missing\n' "$name"
    fi
  done
  if [ -e "$codex" ]; then
    tree_lines "$codex"
    # Times, sizes and inodes only: no name or count leaves this pipe.
    tree="$(/usr/bin/sort "$work/tree-lines" | /usr/bin/shasum -a 256 | /usr/bin/cut -d' ' -f1)"
    printf 'tree %s\n' "$tree"
  else
    printf 'tree missing\n'
  fi
}

[ $# -ge 2 ] || usage
command="$1"
home="$2"

work="$(/usr/bin/mktemp -d /private/tmp/codex-test-home-guard.XXXXXX)"
trap 'rm -rf "$work"' EXIT

# The account database's home folder for this user: never $HOME, which a harness may have pointed elsewhere.
account_home="$(/usr/bin/perl -e 'my $h = (getpwuid($<))[7]; defined $h && length $h or exit 2; print $h')"
[ -d "$account_home" ] || cannot_check "no account home at $account_home"
# The tests' fake owner moves the tripwire off the real tree, so only the tests' own folders may be one.
if [ -n "${CODEX_GUARD_OWNER_HOME:-}" ]; then
  case "/$CODEX_GUARD_OWNER_HOME/" in
    */./* | */../*) cannot_check "CODEX_GUARD_OWNER_HOME has a . or .. step" ;;
  esac
  case "$CODEX_GUARD_OWNER_HOME" in
    "$test_owner_prefix"*) ;;
    *) cannot_check "CODEX_GUARD_OWNER_HOME is only for this guard's tests, under $test_owner_prefix*" ;;
  esac
  [ -d "$CODEX_GUARD_OWNER_HOME" ] || cannot_check "no folder at CODEX_GUARD_OWNER_HOME"
fi
tripwire_owner="${CODEX_GUARD_OWNER_HOME:-$account_home}"
printf '%s\n' "$account_home" >"$work/owner-homes"
if [ -n "${CODEX_GUARD_OWNER_HOME:-}" ]; then
  printf '%s\n' "$CODEX_GUARD_OWNER_HOME" >>"$work/owner-homes"
fi
load_owners

case "$command" in
  check)
    [ $# -eq 2 ] || usage
    check
    echo "codex-test-home-guard: $home passes"
    ;;
  check-new)
    [ $# -eq 2 ] || usage
    check_new
    echo "codex-test-home-guard: $home may be made"
    ;;
  check-work)
    [ $# -eq 2 ] || usage
    check_work
    echo "codex-test-home-guard: $home is a working folder Codex may use"
    ;;
  before)
    [ $# -eq 3 ] || usage
    record="$3"
    require_plain_path "$record"
    if [ -e "$record" ] || [ -L "$record" ]; then
      echo "codex-test-home-guard: $record exists: give each run a new record" >&2
      exit 2
    fi
    check
    check_record "$record"
    tripwire "$tripwire_owner" >"$record"
    echo "codex-test-home-guard: $home passes; tripwire recorded"
    ;;
  after)
    [ $# -eq 3 ] || usage
    record="$3"
    require_plain_path "$record"
    check
    check_record "$record"
    if [ ! -f "$record" ]; then
      echo "codex-test-home-guard: no record at $record" >&2
      exit 2
    fi
    tripwire "$tripwire_owner" >"$work/now"
    # The first two lines say what the record is for: this owner, this home.
    if [ "$(/usr/bin/head -2 "$record")" != "$(/usr/bin/head -2 "$work/now")" ]; then
      echo "codex-test-home-guard: the record was taken for another owner home or another home" >&2
      exit 2
    fi
    status=0
    /usr/bin/cmp -s "$record" "$work/now" || status=$?
    case "$status" in
      0) echo "codex-test-home-guard: $home passes; no owner Codex file changed" ;;
      1)
        while IFS= read -r old <&3 && IFS= read -r new <&4; do
          [ "$old" = "$new" ] || echo "codex-test-home-guard: changed: ${new%% *}" >&2
        done 3<"$record" 4<"$work/now"
        echo "codex-test-home-guard: an owner Codex file changed during the run (the owner's own Codex use voids a run too)" >&2
        exit 1
        ;;
      *)
        echo "codex-test-home-guard: could not compare with $record" >&2
        exit 2
        ;;
    esac
    ;;
  *) usage ;;
esac
