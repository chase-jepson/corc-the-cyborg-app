#!/usr/bin/env bash

# Regression harness for Scripts/codex-test-home-guard.sh (Codex automation plan CX0, A10), on temporary folders only:
# a fake owner home (CODEX_GUARD_OWNER_HOME and HOME) under /private/tmp with a fake .codex. The owner's real Codex home
# is never a target here; the guard only reads its identity (stat), as it does on every run. It proves:
#   1. a good home passes (the marker, mode 700, a real folder, no link in);
#   2. refused (exit 1): the owner's .codex itself; a link to it; a folder inside it; a folder reached through a link
#      in a parent step; the same folder spelled in other letter case; an owner .codex that is itself a link (the
#      home is its target); the owner's .codex-work; a home that holds the owner's .codex;
#   3. refused: no marker; a marker that is a link; not mode 700; a link inside that leads into the owner's .codex, or
#      to nothing there yet; two links to nothing in a row that end in the owner's .codex; a link to an outside folder
#      that holds a link in; a link to the owner's home or to /; a link that follows itself round; a file with a second
#      name (a hard link); a missing folder; a relative path. Passes: a link that leads outside every owner home, and a
#      link to nothing outside them (Codex's own tmp/arg0 links after a Codex update);
#   4. check-new: nothing is made under an owner home, through a link too; a path outside passes; one that exists is
#      refused;
#   5. the record: not inside an owner home, not inside the home, not a link, one that exists (exit 2);
#   6. the tripwire: before + after with nothing changed passes; each of config.toml (time), history.jsonl (an append),
#      auth.json (a new file: only the inode and ctime differ), a same-size rewrite with the old mtime (only ctime
#      differs), a write through a config.toml that is a link, a NEW rollout deep in sessions/YYYY/MM/DD/ and a write
#      to tmp/arg0, through a sessions that is a link and through a .codex that is a link, fails after, naming it; a
#      link planted in the home during the run fails after;
#   7. a tool that fails is "could not check" (exit 2), never "refused" (1), and shows no tool's error text;
#   8. no output names a file under the fake sessions folder (times only);
#   9. a `.` or `..` step in a home or a record is refused, also where the kernel's answer differs from the spelling's
#      (through a link, past a missing part), and in the missing part of a link's target; nothing is written there;
#  10. check-work: a working folder with an owner Codex home above it, or that is the owner's home, is refused;
#  11. the tree: each field (ctime alone; inode, mtime and size, each with ctime) and whatever a link in it leads to (a
#      file, a folder; a folder that holds the home can't be walked); the record is for one home and one owner; a
#      record that is a link or inside a home is refused by `after` too;
#  12. the fake owner: only under this harness's own prefix, an existing folder, no `.` or `..` step; an owner home that
#      can't be searched is "could not check"; the real owner is the account database's, not $HOME; an owner .codex
#      that is a link to nothing is refused; the home's owner (uid) is checked.

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
guard="$repo_root/Scripts/codex-test-home-guard.sh"
marker=".corc-codex-test-home"

work_dir="$(mktemp -d /private/tmp/test-codex-test-home-guard.XXXXXX)"
trap 'chmod -R u+rwx "$work_dir" 2>/dev/null || true; rm -rf "$work_dir"' EXIT

# A case in a ( subshell ) can fail too: every failure also goes to this file, which the end reads.
failed_file="$work_dir/failed"
: >"$failed_file"
fail() {
  printf 'FAIL: %s\n' "$1" >&2
  printf '%s\n' "$1" >>"$failed_file"
}

owner="$work_dir/owner"
export CODEX_GUARD_OWNER_HOME="$owner"
export HOME="$owner"

# A fresh fake owner home: .codex with the tripwire entries (fake contents) and a .codex-work.
fresh_owner() {
  chmod -R u+rwx "$owner" 2>/dev/null || true
  rm -rf "$owner"
  mkdir -p "$owner/.codex/sessions/2026/11/01" "$owner/.codex/tmp/arg0" "$owner/.codex/logs" "$owner/.codex-work"
  chmod 700 "$owner" "$owner/.codex" "$owner/.codex-work"
  printf 'old log\n' >"$owner/.codex/logs/app.log"
  printf 'model = "fake"\n' >"$owner/.codex/config.toml"
  printf '{"fake":1}\n' >"$owner/.codex/history.jsonl"
  printf '{"fake":"not a sign-in"}\n' >"$owner/.codex/auth.json"
  printf '{"fake":"rollout"}\n' >"$owner/.codex/sessions/2026/11/01/rollout-old-cx0guardmarker.jsonl"
}

# A fresh good home (the marker, mode 700) at $work_dir/<name>; prints its path.
fresh_home() {
  local home="$work_dir/$1"
  chmod -R u+rwx "$home" 2>/dev/null || true
  rm -rf "$home"
  mkdir -p "$home"
  chmod 700 "$home"
  : >"$home/$marker"
  printf '%s' "$home"
}

# expect <code> <case> <guard args…>: the guard exits <code>; its output is kept in $work_dir/out.
expect() {
  local code="$1" name="$2" status=0
  shift 2
  bash "$guard" "$@" >"$work_dir/out" 2>&1 || status=$?
  if [ "$status" -ne "$code" ]; then
    fail "$name: exit $status, expected $code: $(tr '\n' ' ' <"$work_dir/out")"
  fi
  if grep -q 'cx0guardmarker' "$work_dir/out"; then
    fail "$name: the output names a file under sessions/"
  fi
}

# expect_says <code> <text> <case> <guard args…>: as expect, and the output holds <text>.
expect_says() {
  local code="$1" text="$2" name="$3"
  shift 3
  expect "$code" "$name" "$@"
  if ! grep -qF -e "$text" "$work_dir/out"; then
    fail "$name: the output does not say \"$text\": $(tr '\n' ' ' <"$work_dir/out")"
  fi
}

fresh_owner

# 1. A good home passes.
good="$(fresh_home good)"
expect 0 "a good home" check "$good"

# 2. Owner Codex homes, however they are reached.
expect 1 "the owner's .codex" check "$owner/.codex"
ln -s "$owner/.codex" "$work_dir/link-to-codex"
expect 1 "a link to the owner's .codex" check "$work_dir/link-to-codex"
mkdir "$owner/.codex/inside"
chmod 700 "$owner/.codex/inside"
: >"$owner/.codex/inside/$marker"
expect 1 "a folder inside the owner's .codex" check "$owner/.codex/inside"
ln -s "$owner/.codex" "$work_dir/via"
expect 1 "a folder reached through a link in a parent step" check "$work_dir/via/inside"
upper="$(printf '%s' "$owner" | tr '[:lower:]' '[:upper:]')"
if [ -d "$upper/.CODEX/inside" ]; then
  expect 1 "the owner's .codex in other letter case" check "$upper/.CODEX/inside"
else
  echo "note: this volume is case-sensitive; the letter-case case is skipped"
fi
: >"$owner/.codex-work/$marker"
expect 1 "the owner's .codex-work" check "$owner/.codex-work"
: >"$owner/$marker"
expect 1 "a home that holds the owner's .codex" check "$owner"

# The owner's .codex is itself a link: its target is the owner's Codex home too.
fresh_owner
mv "$owner/.codex" "$owner/codex-target"
ln -s "$owner/codex-target" "$owner/.codex"
: >"$owner/codex-target/$marker"
expect 1 "the target of an owner .codex that is a link" check "$owner/codex-target"
fresh_owner

# 3. The home itself.
nomarker="$(fresh_home nomarker)"
rm "$nomarker/$marker"
expect 1 "a home with no marker" check "$nomarker"
linkedmarker="$(fresh_home linkedmarker)"
rm "$linkedmarker/$marker"
: >"$work_dir/a-marker-elsewhere"
ln -s "$work_dir/a-marker-elsewhere" "$linkedmarker/$marker"
expect 1 "a marker that is a link" check "$linkedmarker"
loose="$(fresh_home loose)"
chmod 755 "$loose"
expect 1 "a home that is not mode 700" check "$loose"
linked="$(fresh_home linked)"
ln -s "$owner/.codex/sessions" "$linked/sessions"
expect 1 "a link inside that leads into the owner's .codex" check "$linked"
dangling="$(fresh_home dangling)"
ln -s "$owner/.codex/not-there-yet/rollout.jsonl" "$dangling/sessions"
expect 1 "a link to nothing inside the owner's .codex" check "$dangling"
twostep="$(fresh_home twostep)"
ln -s "$owner/.codex/new-file" "$work_dir/hop"
ln -s "$work_dir/hop" "$twostep/x"
expect 1 "two links to nothing in a row that end in the owner's .codex" check "$twostep"
holder="$(fresh_home holder)"
mkdir "$work_dir/outside-with-a-link"
ln -s "$owner/.codex" "$work_dir/outside-with-a-link/in"
ln -s "$work_dir/outside-with-a-link" "$holder/x"
expect 1 "a link to an outside folder that holds a link in" check "$holder"
tohome="$(fresh_home tohome)"
ln -s "$owner" "$tohome/x"
expect 1 "a link to the owner's home" check "$tohome"
toroot="$(fresh_home toroot)"
ln -s / "$toroot/x"
expect 1 "a link to /" check "$toroot"
round="$(fresh_home round)"
ln -s "$round/b" "$round/a"
ln -s "$round/a" "$round/b"
expect 1 "a link that follows itself round" check "$round"
outward="$(fresh_home outward)"
ln -s /bin/sh "$outward/apply_patch"
expect 0 "a link inside that leads outside every owner home" check "$outward"
stale="$(fresh_home stale)"
mkdir -p "$stale/tmp/arg0" "$work_dir/caskroom"
ln -s "$work_dir/caskroom/removed-version/bin/codex" "$stale/tmp/arg0/apply_patch"
expect 0 "a link to nothing outside every owner home (Codex's arg0 links after an update)" check "$stale"
hard="$(fresh_home hard)"
printf 'x\n' >"$work_dir/elsewhere"
ln "$work_dir/elsewhere" "$hard/history.jsonl"
expect 1 "a file with a second name" check "$hard"
expect 1 "a missing folder" check "$work_dir/missing"
expect 1 "a relative path" check "relative/home"
expect 2 "no argument" check

# 4. check-new.
expect 0 "check-new: a path outside" check-new "$work_dir/a-new-home"
expect 1 "check-new: under the owner's .codex" check-new "$owner/.codex/a-new-home/deeper"
ln -s "$owner/.codex" "$work_dir/via-new"
expect 1 "check-new: under a link to the owner's .codex" check-new "$work_dir/via-new/a-new-home"
ln -s "$owner/.codex/not-there-yet" "$work_dir/via-nothing"
expect 1 "check-new: under a link to nothing in the owner's .codex" check-new "$work_dir/via-nothing/a-new-home"
expect 1 "check-new: something is there" check-new "$good"
expect 1 "check-new: a relative path" check-new "relative/home"

# 5. The record.
expect 1 "a record inside the owner's .codex" before "$good" "$owner/.codex/record"
ln -s "$owner/.codex" "$work_dir/via-record"
expect 1 "a record through a link into the owner's .codex" before "$good" "$work_dir/via-record/record"
expect 1 "a record inside the home" before "$good" "$good/record"
expect 2 "a record in no folder" before "$good" "$work_dir/no-such-folder/record"
ln -s "$work_dir/nothing-here" "$work_dir/record-link"
expect 2 "a record that is a link" before "$good" "$work_dir/record-link"

# 6. The tripwire.
run=0
# tripwire_case <case> <entry> <change command> [<setup command>]: before, the change, after: after must exit 1 and
# name <entry>.
tripwire_case() {
  local name="$1" entry="$2" change="$3" setup="${4:-:}" record
  run=$((run + 1))
  fresh_owner
  eval "$setup"
  record="$work_dir/record-$run"
  expect 0 "$name: before" before "$good" "$record"
  sleep 0.05
  eval "$change"
  expect 1 "$name: after" after "$good" "$record"
  if ! grep -q "changed: $entry\$" "$work_dir/out"; then
    fail "$name: after does not name $entry: $(tr '\n' ' ' <"$work_dir/out")"
  fi
}

fresh_owner
expect 0 "nothing changed: before" before "$good" "$work_dir/record-none"
expect 0 "nothing changed: after" after "$good" "$work_dir/record-none"
expect 2 "a record that exists" before "$good" "$work_dir/record-none"

tripwire_case "config.toml touched" config.toml 'touch "$owner/.codex/config.toml"'
tripwire_case "history.jsonl appended" history.jsonl 'printf "{}\n" >>"$owner/.codex/history.jsonl"'
# Only the inode and ctime differ: the same bytes, the same mtime, another file.
tripwire_case "auth.json replaced" auth.json \
  'cp "$owner/.codex/auth.json" "$work_dir/auth.new"; touch -r "$owner/.codex/auth.json" "$work_dir/auth.new"; mv "$work_dir/auth.new" "$owner/.codex/auth.json"'
# Only ctime differs: the same file, the same size, the old mtime put back.
tripwire_case "config.toml rewritten with its old time" config.toml \
  'touch -r "$owner/.codex/config.toml" "$work_dir/config.time"; printf "model = \"FAKE\"\n" >"$owner/.codex/config.toml"; touch -r "$work_dir/config.time" "$owner/.codex/config.toml"'
tripwire_case "a write through a config.toml that is a link" config.toml \
  'printf "more\n" >>"$work_dir/config-target"' \
  'printf "model = \"fake\"\n" >"$work_dir/config-target"; rm "$owner/.codex/config.toml"; ln -s "$work_dir/config-target" "$owner/.codex/config.toml"'
tripwire_case "a new rollout deep in sessions" tree \
  'printf "{}\n" >"$owner/.codex/sessions/2026/11/01/rollout-new-cx0guardmarker.jsonl"'
tripwire_case "a write to tmp/arg0" tree 'mkdir "$owner/.codex/tmp/arg0/codex-arg0x"'
tripwire_case "a write through a sessions that is a link" tree \
  'printf "{}\n" >"$work_dir/sessions-target/rollout-new-cx0guardmarker.jsonl"' \
  'rm -rf "$work_dir/sessions-target"; mkdir "$work_dir/sessions-target"; rm -rf "$owner/.codex/sessions"; ln -s "$work_dir/sessions-target" "$owner/.codex/sessions"'
tripwire_case "a write under a .codex that is a link" tree \
  'printf "{}\n" >"$work_dir/codex-target/sessions/rollout-new-cx0guardmarker.jsonl"' \
  'rm -rf "$work_dir/codex-target"; mv "$owner/.codex" "$work_dir/codex-target"; ln -s "$work_dir/codex-target" "$owner/.codex"'

fresh_owner
expect 0 "a link planted during the run: before" before "$good" "$work_dir/record-plant"
ln -s "$owner/.codex" "$good/planted"
expect 1 "a link planted during the run: after" after "$good" "$work_dir/record-plant"
rm "$good/planted"

# 9. A `.` or `..` step. Each of the first three passed before the rule: the spelling walks one way, the kernel another.
fresh_owner
mkdir "$owner/.codex/inside" "$owner/.codex/x"
chmod 700 "$owner/.codex/inside" "$owner/.codex/x"
: >"$owner/.codex/x/$marker"
ln -s "$owner/.codex/inside" "$work_dir/l"
expect 1 "a home through a link and a .. step" check "$work_dir/l/../x"
expect 1 "check-new past a missing part and a .. step" check-new "$work_dir/nothing/../owner/.codex/new-home"
expect 1 "a record through a link and a .. step" before "$good" "$work_dir/l/../rec"
if [ -e "$owner/.codex/rec" ]; then
  fail "a record through a link and a .. step: the record was written into the owner's .codex"
fi
# Harmless spellings are refused too: the rule is the step, not what it resolves to.
expect_says 1 "step" "a home with a .. step that lands on a good home" check "$work_dir/good/../good"
expect_says 1 "step" "a home with a . step" check "$work_dir/./good"
expect_says 1 "step" "a record with a . step" before "$good" "$work_dir/./record-dot"
expect_says 1 "step" "after: a record with a . step" after "$good" "$work_dir/./record-dot"
expect_says 1 "step" "check-work with a .. step" check-work "$work_dir/good/../good"
dotlink="$(fresh_home dotlink)"
ln -s "$work_dir/nothing/../owner/.codex/new" "$dotlink/x"
expect_says 1 "step" "a link with a .. step in a part that is not there" check "$dotlink"
fresh_owner

# 10. check-work.
expect 0 "check-work: a folder with no owner home above it" check-work "$good"
mkdir -p "$owner/Projects/repo"
expect_says 1 "project layer" "check-work: a folder under the owner's home" check-work "$owner/Projects/repo"
expect_says 1 "project layer" "check-work: the owner's home itself" check-work "$owner"
ln -s "$owner/Projects/repo" "$work_dir/link-to-repo"
expect_says 1 "project layer" "check-work: a link to a folder under the owner's home" check-work "$work_dir/link-to-repo"
expect 1 "check-work: a missing folder" check-work "$work_dir/no-such-folder"
fresh_owner

# 11. The tree, field by field. Any change moves ctime, so a field other than ctime shows only with ctime gone (the
# mutants drop the pair); each case changes only what its name says.
log='$owner/.codex/logs/app.log'
tripwire_case "tree: only ctime moves" tree \
  "touch -r \"$log\" \"\$work_dir/log.time\"; printf 'OLD LOG\\n' >\"$log\"; touch -r \"\$work_dir/log.time\" \"$log\""
tripwire_case "tree: only the inode and ctime move" tree \
  "touch -r \"\$owner/.codex/logs\" \"\$work_dir/dir.time\"; cp \"$log\" \"\$work_dir/log.new\"; touch -r \"$log\" \"\$work_dir/log.new\"; mv \"\$work_dir/log.new\" \"$log\"; touch -r \"\$work_dir/dir.time\" \"\$owner/.codex/logs\""
tripwire_case "tree: only mtime and ctime move" tree "touch \"$log\""
tripwire_case "tree: only the size and ctime move" tree \
  "touch -r \"$log\" \"\$work_dir/log.time\"; printf 'x' >>\"$log\"; touch -r \"\$work_dir/log.time\" \"$log\""
# What a link in the tree leads to: a folder, a file.
tripwire_case "tree: a write in a folder a link leads to" tree \
  'printf "{}\n" >"$work_dir/log-target/new.log"' \
  'rm -rf "$work_dir/log-target"; mkdir "$work_dir/log-target"; ln -s "$work_dir/log-target" "$owner/.codex/log"'
tripwire_case "tree: a write to a file a link leads to" tree \
  'printf "more\n" >>"$work_dir/linked-file"' \
  'printf "a\n" >"$work_dir/linked-file"; ln -s "$work_dir/linked-file" "$owner/.codex/linked"'
fresh_owner
ln -s "$owner/.codex" "$owner/.codex/tmp/loop"
expect 0 "tree: a link to the home itself is not walked twice: before" before "$good" "$work_dir/record-loop"
fresh_owner
ln -s "$owner" "$owner/.codex/up"
expect_says 2 "holds it" "tree: a link to a folder that holds the home" before "$good" "$work_dir/record-up"
fresh_owner
for number in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16; do
  mkdir -p "$work_dir/many/$number"
  ln -s "$work_dir/many/$number" "$owner/.codex/link-$number"
done
expect_says 2 "too many" "tree: links to too many folders" before "$good" "$work_dir/record-many"
fresh_owner

# The record is for one home and one owner.
other="$(fresh_home other)"
expect 0 "a record for another home: before" before "$good" "$work_dir/record-other"
expect_says 2 "another" "a record for another home: after" after "$other" "$work_dir/record-other"
expect 0 "a record for another owner: before" before "$good" "$work_dir/record-owner"
sed -i '' '1s/.*/owner \/private\/tmp\/someone-else/' "$work_dir/record-owner"
expect_says 2 "another" "a record for another owner: after" after "$good" "$work_dir/record-owner"
# `after` refuses a record as `before` does: inside the home, through a link.
expect 0 "after's record rules: before" before "$good" "$work_dir/record-rules"
cp "$work_dir/record-rules" "$good/record-inside"
expect_says 1 "is inside" "after: a record inside the home" after "$good" "$good/record-inside"
rm "$good/record-inside"
ln -s "$work_dir/record-rules" "$work_dir/record-rules-link"
expect_says 1 "is a link" "after: a record that is a link" after "$good" "$work_dir/record-rules-link"
expect 2 "after: no record" after "$good" "$work_dir/no-such-record"

# 12. The fake owner, the real owner, the home's owner.
( export CODEX_GUARD_OWNER_HOME=/private/tmp/not-this-harness/owner
  expect_says 2 "only for this guard" "the fake owner outside this harness's prefix" check "$good" )
( export CODEX_GUARD_OWNER_HOME="$work_dir/no-such-owner"
  expect_says 2 "no folder" "a fake owner folder that is missing" check "$good" )
( export CODEX_GUARD_OWNER_HOME="$work_dir/good/../owner"
  expect_says 2 "step" "a fake owner with a .. step" check "$good" )
fresh_owner
chmod 000 "$owner"
expect_says 2 "can't be searched" "an owner home that can't be searched" before "$good" "$work_dir/record-unsearchable"
chmod 700 "$owner"
fresh_owner
rm -rf "$owner/.codex"
ln -s "$work_dir/gone" "$owner/.codex"
expect_says 1 "leads nowhere" "an owner .codex that is a link to nothing" check "$good"
fresh_owner
# The real owner is the account database's, whatever $HOME says: check-new only stats, and nothing is made.
account="$(/usr/bin/perl -e 'print((getpwuid($<))[7])')"
if [ -d "$account/.codex" ]; then
  ( unset CODEX_GUARD_OWNER_HOME
    expect_says 1 "owner Codex home" "the real owner, under another HOME" check-new "$account/.codex/test-guard-never-made" )
else
  echo "note: no real .codex on this Mac; the real-owner case is skipped"
fi
expect_says 1 "not this user's" "a folder of another user's" check /usr/bin

# 7. A tool that fails: a folder the walk can't read.
fresh_owner
mkdir "$owner/.codex/sessions/locked-cx0guardmarker"
chmod 000 "$owner/.codex/sessions/locked-cx0guardmarker"
expect 2 "a tripwire folder that can't be read" before "$good" "$work_dir/record-locked"
chmod 700 "$owner/.codex/sessions/locked-cx0guardmarker"
lockedhome="$(fresh_home lockedhome)"
mkdir "$lockedhome/locked"
chmod 000 "$lockedhome/locked"
expect 2 "a home with a folder that can't be read" check "$lockedhome"
chmod 700 "$lockedhome/locked"

if [ -s "$failed_file" ]; then
  echo "test-codex-test-home-guard: $(wc -l <"$failed_file" | tr -d ' ') failure(s)" >&2
  exit 1
fi
echo "test-codex-test-home-guard: all cases pass"
