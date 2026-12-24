#!/usr/bin/env bash
# Build Corc the Cyborg (Release) and install it to /Applications so it can be opened normally.
# The install refuses while Corc the Cyborg or CommandOS (its old name) runs, stages and checks the new app,
# backs up the old app, the data folder and the settings, then swaps; a failure never leaves no app where
# there was one.
# It signs with the first valid Apple Development identity in the keychain, or ad hoc when there is none;
# COMMANDOS_SIGN_IDENTITY overrides that ("-" signs ad hoc).
# `install.sh --installed` prints the source commit stamped into the installed app.
# While Scripts/install-freeze exists (step 6 is built on main), the install refuses without `--rename`.
# The first install of Corc the Cyborg over CommandOS (the old app is in Applications, or the old data folder
# is a real folder) also runs only with `--rename` (step 6, RN2): it replaces /Applications/CommandOS.app with
# /Applications/Corc the Cyborg.app, and the app's first start then renames the data folder. `--rename` is not
# in the usage line.
# Any other argument prints the usage and exits 2.
# Sourced, it only defines the steps: test-install.sh runs them with a fake xcodebuild, a fake build
# folder and stand-ins for the install commands.
set -euo pipefail
SCRIPTS="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# In this user's own temporary folder (mode 700), so no other account on the Mac can put files there first.
BUILD_ROOT="$(getconf DARWIN_USER_TEMP_DIR)"
DD="${BUILD_ROOT%/}/commandos-install-dd"
LOG="${BUILD_ROOT%/}/commandos-install-build.log"
# The app's name and its executable's (PRODUCT_NAME), and the old app's.
APP_EXEC="Corc the Cyborg"
OLD_EXEC=CommandOS
DEST="/Applications/$APP_EXEC.app"
OLD_DEST="/Applications/$OLD_EXEC.app"
# The staged copy of the new app: hidden (a leading ".") in DEST's folder, so the Dock and Finder never list a
# half-made app. The Dock's Applications stack listed a visible "<app>.new" as a folder and kept that after the
# move: Corc showed as a folder until the Dock restarted (2026-10-31).
stage_path() { printf '%s/.%s.new' "${DEST%/*}" "${DEST##*/}"; }
# Never inherited from the environment: not_installed marks BACKUP_DIR, and removes the staged app only when STAGED.
BACKUP_DIR=""
STAGED=0
REPO="$SCRIPTS/.."
SUPPORT="$HOME/Library/Application Support"
# The data folder by its new and its old name (CommandOSDataFolder): after the first start of Corc the Cyborg the
# old name is a relative link to the new one. DATA is the one that holds the data (check_places).
DATA_NEW="$SUPPORT/corc-the-cyborg"
DATA_OLD="$SUPPORT/CommandOS"
DATA=""
# The link's target as the app makes it (CommandOSDataFolder.renamedFolderName).
LINK_TARGET=corc-the-cyborg
DOMAIN=dev.commandos.app
BACKUPS="${COMMANDOS_BACKUPS:-$SUPPORT/corc-the-cyborg-backups}"
# Backups made before the rename: their go-back.sh knows only the old names (the rename install marks them).
OLD_BACKUPS="$SUPPORT/CommandOS Backups"
BUNDLE_ID=dev.commandos.app
# Set by main from --rename; 1 lets the first CommandOS -> Corc the Cyborg install run.
IS_RENAME=0
# Set by check_places: 1 when this install replaces CommandOS (its app or its data folder).
RENAMING=0
# Set by backup_old: the app this install replaces (live_app).
LIVE_APP=""
STAMP_KEY=CommandOSSourceCommit
# While this file exists, main refuses to install without --rename. Not read from the environment: no bypass.
FREEZE_MARKER="$SCRIPTS/install-freeze"

# Says the build failed, shows the end of its log, and stops.
build_failed() {
  echo "BUILD FAILED — see $LOG"
  tail -n 40 "$LOG"
  exit 1
}

# Generates the project and builds Release into $DD. Each step that fails says so: xcodebuild's output
# goes to $LOG, so under set -e a failure would otherwise stop the script with no word.
build_release() {
  cd "$SCRIPTS/../App"
  if ! xcodegen generate >/dev/null; then
    echo "XCODEGEN FAILED: the project was not generated"
    exit 1
  fi
  echo "building Release…"
  if ! xcodebuild -project CommandOS.xcodeproj -scheme CommandOS -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DD" build >"$LOG" 2>&1; then
    build_failed
  fi
  grep -q "BUILD SUCCEEDED" "$LOG" || build_failed
}

# Says why nothing was installed, takes the staged app away, and stops.
not_installed() {
  echo "NOT INSTALLED: $1"
  if [[ -n "${BACKUP_DIR:-}" && -d "$BACKUP_DIR" ]]; then
    echo "NOT INSTALLED: $1 — this backup was made, but the install after it did not finish; do not use GO-BACK.txt for it." \
      >"$BACKUP_DIR/NOT-INSTALLED.txt" || true
  fi
  if [[ "${STAGED:-}" == 1 && -e "$(stage_path)" ]]; then
    rm -rf "$(stage_path)" || true
  fi
  exit 1
}

# The process list, one command line per line. The tests replace it.
running_commands() {
  ps -axo command=
}

# Stops when a process runs from the exact binary of $DEST or of $OLD_DEST (a short pattern would match other
# apps). An empty or unreadable process list also stops: it cannot prove both are quit.
check_not_running() {
  local line listing name binary
  listing="$(running_commands)" \
    || not_installed "could not read the process list — cannot tell if $APP_EXEC or $OLD_EXEC is running."
  [[ -n "$listing" ]] || not_installed "the process list is empty — cannot tell if $APP_EXEC or $OLD_EXEC is running."
  while IFS= read -r line; do
    for name in "$APP_EXEC" "$OLD_EXEC"; do
      if [[ "$name" == "$APP_EXEC" ]]; then binary="$DEST/Contents/MacOS/$APP_EXEC"; else binary="$OLD_DEST/Contents/MacOS/$OLD_EXEC"; fi
      if [[ "$line" == "$binary" || "$line" == "$binary "* ]]; then
        not_installed "$name is running — quit it, then run this again."
      fi
    done
  done <<<"$listing"
}

# What is at a data place, by lstat: "ourlink" (the app's relative link), "link" (any other link, a dangling one
# too), "folder", "other" or "absent". -L comes first: -e and -d follow links.
place_kind() {
  if [[ -L "$1" ]]; then
    if [[ "$(readlink "$1")" == "$LINK_TARGET" ]]; then echo ourlink; else echo link; fi
  elif [[ -d "$1" ]]; then
    echo folder
  elif [[ -e "$1" ]]; then
    echo other
  else
    echo absent
  fi
}

# Sets DATA (the folder that holds the data, or "" when there is none) and RENAMING. Stops, before any change,
# on a state the install does not repair: both apps in Applications (macOS would see two apps with one bundle
# id), two data folders (CONFLICT), or a data place that is a link the app did not make, a dangling link or a
# file. The app's first start resolves the same states the same way (CommandOSShell's DataFolderResolution).
check_places() {
  local old_kind new_kind
  if [[ -e "$DEST" || -L "$DEST" ]] && [[ -e "$OLD_DEST" || -L "$OLD_DEST" ]]; then
    not_installed "both $OLD_DEST and $DEST are installed — keep one: move the other out of Applications, then run this again."
  fi
  old_kind="$(place_kind "$DATA_OLD")"
  new_kind="$(place_kind "$DATA_NEW")"
  case "$old_kind/$new_kind" in
    absent/absent) DATA="" ;;
    folder/absent) DATA="$DATA_OLD" ;;
    absent/folder | ourlink/folder) DATA="$DATA_NEW" ;;
    folder/folder) not_installed "two data folders: $DATA_OLD and $DATA_NEW. Keep the one that holds your data (Help ▸ Troubleshooting), then run this again." ;;
    ourlink/*) not_installed "$DATA_OLD is a link to $LINK_TARGET, but $DATA_NEW is not a folder — see Help ▸ Troubleshooting, then run this again." ;;
    link/*) not_installed "$DATA_OLD is a link that Corc did not make — move it out of the way; if your data is where it points, put that folder back at CommandOS, then run this again." ;;
    other/*) not_installed "$DATA_OLD is not a folder — move it out of the way, then run this again." ;;
    # Only the new name, as a link the app never makes there: the data may be behind it (review-rn2b LOW-1).
    absent/link) not_installed "$DATA_NEW is a link that Corc did not make — move it out of the way; if your data is where it points, put that folder at corc-the-cyborg in its place, then run this again." ;;
    *) not_installed "$DATA_NEW is not a folder — move it out of the way, then run this again." ;;
  esac
  RENAMING=0
  if [[ -e "$OLD_DEST" || "$old_kind" == folder ]] || [[ -e "$OLD_DEST.old" && ! -e "$DEST" ]]; then RENAMING=1; fi
}

# Stops, before any change, when this install renames CommandOS and --rename was not given.
check_rename_flag() {
  [[ "$RENAMING" == 1 && "$IS_RENAME" != 1 ]] || return 0
  not_installed "This install renames CommandOS to Corc the Cyborg and moves its data folder. Run it with --rename when you are ready."
}

# A run killed between the two moves leaves <app>.old and no app in Applications: put the old app back first.
# Only when no app is in place: a heal never makes two apps with one bundle id.
heal_half_swap() {
  local live
  if [[ -e "$DEST" || -e "$OLD_DEST" ]]; then return 0; fi
  if [[ -e "$DEST.old" && -e "$OLD_DEST.old" ]]; then
    not_installed "both $DEST.old and $OLD_DEST.old are left from earlier runs — move one back by hand"
  fi
  for live in "$DEST" "$OLD_DEST"; do
    if [[ -e "$live.old" ]]; then
      mv "$live.old" "$live" || not_installed "$live.old is left from an earlier run — move it back by hand"
      echo "note: an earlier run stopped half way; the old app is back at $live"
    fi
  done
}

# The app this install replaces: the one in place — Corc the Cyborg, else CommandOS (the rename) — else the one
# a killed run left half moved, else none: then the new name.
live_app() {
  if [[ -e "$DEST" ]]; then
    echo "$DEST"
  elif [[ -e "$OLD_DEST" ]]; then
    echo "$OLD_DEST"
  elif [[ -e "$OLD_DEST.old" && ! -e "$DEST.old" ]]; then
    echo "$OLD_DEST"
  else
    echo "$DEST"
  fi
}

# The source commit stamped into the app at $1, or nothing when it has none.
read_stamp() {
  plutil -extract "$STAMP_KEY" raw -o - "$1/Contents/Info.plist" 2>/dev/null || true
}

# The full commit of the checkout this script sits in, with "-dirty" when the tree has changes.
source_commit() {
  local sha status
  sha="$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git -C "$REPO" rev-parse HEAD 2>/dev/null)" || sha=""
  [[ -n "$sha" ]] || { echo "unknown"; return; }
  status="$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git -C "$REPO" status --porcelain 2>/dev/null)" || status="?"
  if [[ -n "$status" ]]; then echo "$sha-dirty"; else echo "$sha"; fi
}

# Short form of a stamp: 8 characters, "-dirty" kept; "unknown" for none.
stamp_label() {
  local stamp="$1"
  if [[ -z "$stamp" || "$stamp" == unknown* ]]; then echo unknown; return; fi
  if [[ "$stamp" == *-dirty ]]; then echo "${stamp:0:8}-dirty"; else echo "${stamp:0:8}"; fi
}

# Prints the stamp of $DEST (else of $OLD_DEST), "unknown (no stamp)" for an app from before stamping, or "not
# installed".
show_installed() {
  local stamp app
  for app in "$DEST" "$OLD_DEST"; do
    [[ -d "$app" ]] || continue
    stamp="$(read_stamp "$app")"
    if [[ -n "$stamp" ]]; then echo "$stamp"; else echo "unknown (no stamp)"; fi
    return
  done
  if [[ -e "$DEST.old" || -e "$OLD_DEST.old" ]]; then
    echo "not installed — an earlier run stopped half way; run the install again"
  else
    echo "not installed"
  fi
}

# Sets SIGN_ID and SIGN_NAME, the identity the staged app is signed with: COMMANDOS_SIGN_IDENTITY when set and
# not empty ("-" is ad hoc), else the first valid Apple Development identity in the keychain, else ad hoc. An ad hoc
# app's designated requirement is its own hash, so macOS takes each build for a new app and asks its folder
# questions again; an Apple Development identity keeps one requirement across builds.
pick_sign_identity() {
  local line hash
  SIGN_ID="-"
  SIGN_NAME="ad hoc"
  if [[ -n "${COMMANDOS_SIGN_IDENTITY:-}" ]]; then
    SIGN_ID="$COMMANDOS_SIGN_IDENTITY"
    [[ "$SIGN_ID" == - ]] || SIGN_NAME="$SIGN_ID"
    return
  fi
  while IFS= read -r line; do
    [[ "$line" == *'"Apple Development: '* ]] || continue
    hash="$(awk '{print $2}' <<<"$line")"
    [[ "$hash" =~ ^[0-9A-F]{40}$ ]] || continue
    SIGN_ID="$hash"
    SIGN_NAME="${line#*\"}"
    SIGN_NAME="${SIGN_NAME%\"*}"
    return
  done < <(security find-identity -v -p codesigning 2>/dev/null || true)
}

# Says which identity signs the staged app, and what an ad hoc sign costs.
say_sign_identity() {
  if [[ "$SIGN_ID" != - ]]; then
    echo "signing with $SIGN_NAME"
  elif [[ -n "${COMMANDOS_SIGN_IDENTITY:-}" ]]; then
    echo "signing ad hoc (COMMANDOS_SIGN_IDENTITY is -): macOS asks its folder questions again after this install"
  else
    echo "signing ad hoc: no valid Apple Development identity in the keychain, so macOS asks its folder questions again after this install"
  fi
}

# Copies the built app $1 to the hidden stage (stage_path), stamps it with $COMMIT, signs it (pick_sign_identity),
# and checks it.
# Stops (the old app untouched, the staged app taken away) when any step fails.
stage_app() {
  local app="$1" stage="$(stage_path)" id sign_err
  if [[ -e "$stage" ]]; then
    rm -rf "$stage" || not_installed "could not remove the stale $stage"
  fi
  STAGED=1
  ditto "$app" "$stage" || not_installed "could not copy the app to $stage"
  plutil -replace "$STAMP_KEY" -string "$COMMIT" "$stage/Contents/Info.plist" \
    || not_installed "could not stamp the source commit into the staged app"
  pick_sign_identity
  say_sign_identity
  # No --deep: it would re-sign the helper and change its identifier; --verify --deep --strict below still
  # proves the whole bundle.
  # codesign's own error goes into the message: a typo in the override or a locked keychain is not a prompt.
  if ! sign_err="$(codesign --force --sign "$SIGN_ID" "$stage" 2>&1 >/dev/null)"; then
    sign_err="${sign_err//$'\n'/; }"
    [[ "$SIGN_ID" == - ]] && not_installed "the ad hoc sign of the staged app failed${sign_err:+ ($sign_err)}"
    not_installed "the sign with $SIGN_NAME failed${sign_err:+ ($sign_err)}. If macOS asked to use a key in your keychain, enter your Mac password and click Always Allow, then run this again; or run it with COMMANDOS_SIGN_IDENTITY=- to sign ad hoc"
  fi
  codesign --verify --deep --strict "$stage" >/dev/null 2>&1 || not_installed "the staged app fails codesign --verify"
  [[ -x "$stage/Contents/MacOS/$APP_EXEC" ]] || not_installed "the staged app has no executable Contents/MacOS/$APP_EXEC"
  [[ -x "$stage/Contents/Helpers/commandos-agent" ]] \
    || not_installed "the staged app has no executable Contents/Helpers/commandos-agent"
  id="$(plutil -extract CFBundleIdentifier raw -o - "$stage/Contents/Info.plist" 2>/dev/null || true)"
  [[ "$id" == "$BUNDLE_ID" ]] || not_installed "the staged app's bundle id is \"$id\", not $BUNDLE_ID"
}

# Stops with the backup failure; the half-made folder stays (named .partial) so nothing is hidden.
backup_failed() {
  not_installed "the backup failed ($1) — nothing was replaced; look in ${partial:-$BACKUPS}"
}

# Prints the plain words for the backup at $1: the one line that goes back.
go_back_text() {
  local final="$1"
  echo "To go back: quit $APP_EXEC, then run this one line in Terminal."
  echo "  bash \"$final/go-back.sh\""
  echo "The script puts the old app, data folder and settings back, one step at a time, and says what it did."
  if [[ "$HAVE_APP" == 1 && "$LIVE_APP" == "$OLD_DEST" ]]; then
    echo "For this install it puts CommandOS back in place of $APP_EXEC."
  fi
  if [[ "$HAVE_DATA" == 1 && "$DATA" == "$DATA_OLD" ]]; then
    echo "It puts the data folder back under its old name, CommandOS, and deletes the link that $APP_EXEC left there."
  fi
  echo "It keeps the newer copies in this folder (newer-*). If a run stops, fix the cause and run it again: it finishes the job."
  echo "After a complete go-back, a run says \"already done\" and changes nothing."
  if [[ "$HAVE_DATA" == 1 ]]; then
    echo "The data folder goes back too: the new build rewrites the saved-sessions file in a newer format, and the old build refuses it until the backup's copy is back."
  fi
}

# Writes go-back.sh for the backup at $1 to stdout: a standalone script (no repo needed) with every path
# baked in. Each step runs whenever its live place is empty, so a run that was cut is finished by the next.
go_back_script() {
  local final="$1"
  local undo_rename=0 restores_old_app=0
  if [[ "$HAVE_DATA" == 1 && "$DATA" == "$DATA_OLD" ]]; then undo_rename=1; fi
  if [[ "$HAVE_APP" == 1 && "$LIVE_APP" == "$OLD_DEST" ]]; then restores_old_app=1; fi
  echo '#!/usr/bin/env bash'
  echo '# Written by install.sh. Puts the old app, data folder and settings from this backup back. It knows both'
  echo '# names: Corc the Cyborg, and CommandOS from before the rename.'
  echo '# Safe to run again: a run that was cut is finished by the next run.'
  echo 'set -uo pipefail'
  # B is this script's own place, so a backup folder that was renamed or moved still works.
  echo 'B="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"'
  # DEST: where the backup's app goes back (the app this install replaced). NEW_APP: the app this install put
  # in. DATA: where the backup's data goes back. UNDO_RENAME: the data came from the old name, so the newer
  # data is in DATA_NEW and the app's link is at DATA. RESTORES_OLD_APP: this go-back puts CommandOS back, so
  # the markers this install planted in the older backups come out.
  printf 'LABEL=%q\nDEST=%q\nNEW_APP=%q\nAPP_ZIP=%q\nDATA=%q\nDATA_NEW=%q\nLINK_TARGET=%q\nOLD_BACKUPS=%q\n' \
    "$(basename "$final")" "$LIVE_APP" "$DEST" "$(basename "$LIVE_APP").zip" "$DATA" "$DATA_NEW" "$LINK_TARGET" \
    "$OLD_BACKUPS"
  printf 'BINARIES=(%q %q)\nAPP_NAMES=(%q %q)\n' \
    "$DEST/Contents/MacOS/$APP_EXEC" "$OLD_DEST/Contents/MacOS/$OLD_EXEC" "$APP_EXEC" "$OLD_EXEC"
  printf 'DOMAIN=%q\nHAVE_APP=%q\nHAVE_DATA=%q\nHAVE_SETTINGS=%q\nAPP_SIG_OK=%q\nUNDO_RENAME=%q\nRESTORES_OLD_APP=%q\n' \
    "$DOMAIN" "$HAVE_APP" "$HAVE_DATA" "$HAVE_SETTINGS" "$APP_SIG_OK" "$undo_rename" "$restores_old_app"
  cat <<'GOBACK'
# A stop that one more run finishes (a failed step, an app running): the cause is outside this backup.
stop() {
  echo "stopped: $1 — run this again"
  exit 1
}
# A stop that a re-run cannot fix (the backup itself cannot do the job): nothing was changed.
stop_final() {
  echo "stopped: $1. Nothing was changed."
  exit 1
}

echo "restoring backup $LABEL"

if [[ -e "$B/NOT-INSTALLED.txt" ]]; then
  stop_final "this backup belongs to an install that did not happen — do not use it"
fi
if [[ -e "$B/go-back-done" ]]; then
  echo "already done: this backup's go-back already ran; nothing was changed. After a later install, use that install's backup."
  exit 0
fi

# The parts this backup should hold must be there; a missing one is a stop, not a silent skip.
if [[ "$HAVE_APP" == 1 && ! -f "$B/$APP_ZIP" ]]; then
  stop_final "the backup's app zip is missing — the old app cannot be put back from this backup"
fi
if [[ "$HAVE_DATA" == 1 && ! -d "$B/data" ]]; then
  stop_final "the backup's data folder is missing — the old data cannot be put back from this backup"
fi
if [[ "$HAVE_SETTINGS" == 1 && ! -f "$B/dev.commandos.app.plist" ]]; then
  stop_final "the backup's settings file is missing — the old settings cannot be put back from this backup"
fi

listing="$(ps -axo command=)" || stop "could not read the process list"
[[ -n "$listing" ]] || stop "the process list is empty — cannot tell if ${APP_NAMES[0]} or ${APP_NAMES[1]} is running"
while IFS= read -r line; do
  for index in 0 1; do
    binary="${BINARIES[$index]}"
    if [[ "$line" == "$binary" || "$line" == "$binary "* ]]; then
      echo "stopped: ${APP_NAMES[$index]} is running — quit ${APP_NAMES[$index]}, then run this again"
      exit 1
    fi
  done
done <<<"$listing"

# What is at a data place, by lstat: "ourlink" (the app's relative link), "link" (any other link, a dangling one
# too), "folder", "other" or "absent". -L comes first: -e and -d follow links.
kind_of() {
  if [[ -L "$1" ]]; then
    if [[ "$(readlink "$1")" == "$LINK_TARGET" ]]; then echo ourlink; else echo link; fi
  elif [[ -d "$1" ]]; then
    echo folder
  elif [[ -e "$1" ]]; then
    echo other
  else
    echo absent
  fi
}

# Before any change: the data places must be ones this script can put back. A link it did not make, a file, or
# two data folders is a stop that a fix by hand and one more run get past.
if [[ "$HAVE_DATA" == 1 ]]; then
  new_kind="$(kind_of "$DATA_NEW")"
  case "$new_kind" in
    absent | folder) ;;
    *) stop "$DATA_NEW is not a folder; move it out of the way" ;;
  esac
  if [[ "$UNDO_RENAME" == 1 ]]; then
    case "$(kind_of "$DATA")" in
      link) stop "$DATA is a link that Corc did not make; move it out of the way" ;;
      other) stop "$DATA is not a folder; move it out of the way" ;;
      folder)
        if [[ "$new_kind" == folder && ! -e "$B/newer-data" ]]; then
          stop "$DATA and $DATA_NEW are both data folders; keep the one that holds your data (Help ▸ Troubleshooting)"
        fi ;;
    esac
  fi
fi

# The newer app is kept under a name that does not end in .app, so macOS never offers a second app with the
# same bundle id. A copy that an older run moved aside as newer-<app>.app still counts.
ASIDE="$B/newer-$(basename "$NEW_APP")-aside"
aside_made() { [[ -e "$ASIDE" || -e "$B/newer-$(basename "$NEW_APP")" ]]; }

if [[ "$HAVE_APP" == 1 ]]; then
  if ! aside_made; then
    echo "app: unpacking the old app into the backup folder"
    rm -rf "$B/old-app"
    ditto -x -k "$B/$APP_ZIP" "$B/old-app" || stop "the unzip of the old app failed"
    if [[ "$APP_SIG_OK" == 1 ]]; then
      codesign --verify --deep --strict "$B/old-app/$(basename "$DEST")" >/dev/null 2>&1 || stop_final "the unpacked old app fails codesign --verify, so it will not be put back (the live app was not touched)"
    else
      echo "app: the old app did not pass the signature check before the install either; putting it back as it was"
    fi
    if [[ -e "$NEW_APP" ]]; then
      echo "app: moving the newer app aside to $ASIDE"
      mv "$NEW_APP" "$ASIDE" || stop "could not move the newer app aside"
    else
      mkdir "$ASIDE" || stop "could not mark the app step"
    fi
  fi
  if [[ ! -e "$DEST" ]]; then
    echo "app: putting the old app in place"
    mv "$B/old-app/$(basename "$DEST")" "$DEST" || stop "could not move the old app into place"
  fi
fi

# The data: the newer folder goes aside (the renamed one, or the old name's when the app never moved it), the
# app's link at the old name is DELETED, never moved (a moved link would still lead to live data), then the
# backup's copy goes in place. Each step runs whenever its place says it has not run yet.
if [[ "$HAVE_DATA" == 1 ]]; then
  if [[ ! -e "$B/newer-data" ]]; then
    echo "data: copying the backup's data folder next to the backup"
    rm -rf "$B/old-data"
    ditto "$B/data" "$B/old-data" || stop "the copy of the data folder failed"
    if [[ "$(kind_of "$DATA_NEW")" == folder ]]; then
      echo "data: moving the newer data folder aside to $B/newer-data"
      mv "$DATA_NEW" "$B/newer-data" || stop "could not move the newer data folder aside"
    elif [[ "$UNDO_RENAME" == 1 && "$(kind_of "$DATA")" == folder ]]; then
      echo "data: moving the newer data folder aside to $B/newer-data"
      mv "$DATA" "$B/newer-data" || stop "could not move the newer data folder aside"
    else
      mkdir "$B/newer-data" || stop "could not mark the data step"
    fi
  fi
  if [[ "$UNDO_RENAME" == 1 && "$(kind_of "$DATA")" == ourlink ]]; then
    echo "data: deleting the link $DATA (the folder it pointed to is aside)"
    rm -f "$DATA" || stop "could not delete the link $DATA"
  fi
  if [[ "$(kind_of "$DATA")" == absent ]]; then
    echo "data: putting the old data folder in place"
    mv "$B/old-data" "$DATA" || stop "could not move the old data folder into place"
  fi
fi

if [[ "$HAVE_SETTINGS" == 1 && ! -e "$B/settings-back" ]]; then
  if [[ ! -e "$B/newer-settings.plist" ]]; then
    echo "settings: saving the newer settings to $B/newer-settings.plist"
    defaults export "$DOMAIN" "$B/newer-settings.plist" || stop "could not save the newer settings"
  fi
  echo "settings: importing the old settings"
  defaults delete "$DOMAIN" >/dev/null 2>&1
  defaults import "$DOMAIN" "$B/dev.commandos.app.plist" || stop "the import of the old settings failed"
  touch "$B/settings-back" || stop "could not write the settings marker"
fi

# The older backups this install marked work again, once CommandOS is back: only the files it planted go.
if [[ "$RESTORES_OLD_APP" == 1 && -f "$B/planted-markers.txt" ]]; then
  while IFS= read -r planted; do
    [[ -n "$planted" ]] || continue
    case "$(basename "$planted")" in
      go-back-done | RENAMED-READ-ME.txt) ;;
      *) stop "planted-markers.txt names $planted, which is not a marker" ;;
    esac
    if [[ "$(dirname "$(dirname "$planted")")" != "$OLD_BACKUPS" || "$planted" == *"/../"* ]]; then
      stop "planted-markers.txt names $planted, which is not in $OLD_BACKUPS"
    fi
    if [[ -e "$planted" || -L "$planted" ]]; then
      rm -f "$planted" || stop "could not remove the marker $planted"
    fi
  done <"$B/planted-markers.txt"
  echo "older backups: the marks this install made are gone; their go-back works again"
fi

touch "$B/go-back-done" || stop "could not write the done marker"

# The last line names only what this backup held.
held=()
missing=()
if [[ "$HAVE_APP" == 1 ]]; then held+=("app"); else missing+=("app"); fi
if [[ "$HAVE_DATA" == 1 ]]; then held+=("data"); else missing+=("data"); fi
if [[ "$HAVE_SETTINGS" == 1 ]]; then held+=("settings"); else missing+=("settings"); fi
case "${#held[@]}" in
  1) what="the old ${held[0]} is" ;;
  2) what="the old ${held[0]} and ${held[1]} are" ;;
  *) what="the old ${held[0]}, ${held[1]} and ${held[2]} are" ;;
esac
line="$what back"
if [[ "${#missing[@]}" -gt 0 ]]; then
  miss=""
  for m in "${missing[@]}"; do miss="${miss:+$miss, }$m"; done
  line="$line; this backup held no $miss"
fi
echo "$line"
GOBACK
}

# Writes the backup of the old app (zip), the data folder and the settings, whichever exist, into a
# .partial folder, and renames it last. The old app is the one this install replaces (live_app): Corc the
# Cyborg, or CommandOS at the rename. The data folder is the one that holds the data (check_places): the old
# name before the first start of Corc the Cyborg moved it, else the new one. Sets BACKUP_DIR and LIVE_APP;
# leaves BACKUP_DIR empty when nothing exists. Never deletes a backup.
backup_old() {
  BACKUP_DIR=""
  HAVE_APP=0 HAVE_DATA=0 HAVE_SETTINGS=0
  APP_SIG_OK=1
  LIVE_APP="$(live_app)"
  if [[ -d "$LIVE_APP" ]]; then HAVE_APP=1; else echo "no old app at $LIVE_APP: not backed up"; fi
  if [[ -n "$DATA" && -d "$DATA" && ! -L "$DATA" ]]; then
    HAVE_DATA=1
  else
    echo "no data folder at $DATA_NEW or $DATA_OLD: not backed up"
  fi
  if defaults read "$DOMAIN" >/dev/null 2>&1; then HAVE_SETTINGS=1; else echo "no settings in $DOMAIN: not backed up"; fi
  if ((HAVE_APP + HAVE_DATA + HAVE_SETTINGS == 0)); then
    echo "nothing to back up: no backup step"
    return
  fi
  local label stamp final partial n=0
  stamp=""
  if [[ "$HAVE_APP" == 1 ]]; then stamp="$(read_stamp "$LIVE_APP")"; fi
  label="$(stamp_label "$stamp")"
  final="$BACKUPS/$(date +%Y%m%d-%H%M%S)-$label"
  while [[ -e "$final" || -e "$final.partial" ]]; do
    n=$((n + 1))
    final="$BACKUPS/$(date +%Y%m%d-%H%M%S)-$label-$n"
  done
  partial="$final.partial"
  mkdir -p "$partial" || backup_failed "could not make $partial"
  if [[ "$HAVE_APP" == 1 ]]; then
    local zip
    zip="$partial/$(basename "$LIVE_APP").zip"
    # --norsrc --noextattr: no AppleDouble "._*" files in the zip, so an unzipped app passes codesign.
    ditto -c -k --norsrc --noextattr --keepParent "$LIVE_APP" "$zip" || backup_failed "could not zip the old app"
    [[ -s "$zip" ]] || backup_failed "the zip of the old app is empty"
    # Does the old app pass the signature check now? go-back enforces it only if it did.
    if ! codesign --verify --deep --strict "$LIVE_APP" >/dev/null 2>&1; then APP_SIG_OK=0; fi
  fi
  if [[ "$HAVE_DATA" == 1 ]]; then
    # cp -Rp, not ditto: ditto fails on a leftover socket (run/agent.sock after a crash); cp skips it.
    mkdir -p "$partial/data" || backup_failed "could not make the data folder in the backup"
    cp -Rp "$DATA/" "$partial/data/" || backup_failed "could not copy the data folder"
    # Only the user reads the copy, as the app keeps the folder (0700): a go-back puts back this mode too.
    chmod 700 "$partial/data" || backup_failed "could not make the data folder in the backup private"
  fi
  if [[ "$HAVE_SETTINGS" == 1 ]]; then
    defaults export "$DOMAIN" "$partial/dev.commandos.app.plist" || backup_failed "could not export the settings"
  fi
  go_back_text "$final" >"$partial/GO-BACK.txt" || backup_failed "could not write GO-BACK.txt"
  go_back_script "$final" >"$partial/go-back.sh" || backup_failed "could not write go-back.sh"
  chmod 755 "$partial/go-back.sh" || backup_failed "could not make go-back.sh executable"
  mv "$partial" "$final" || backup_failed "could not finish the backup folder"
  BACKUP_DIR="$final"
}

# Moves the staged app into place as $DEST. The app it replaces (live_app: Corc the Cyborg, or CommandOS at the
# rename) goes aside first, as <app>.old, and comes back if the second move fails. So a run killed between the two
# moves leaves no app in place, never two apps with one bundle id; the next run heals it (heal_half_swap).
swap_in() {
  local stage="$(stage_path)" live old
  live="$(live_app)"
  old="$live.old"
  if [[ -e "$old" && ! -e "$live" ]]; then
    not_installed "$old is left and there is no $live — run the install again"
  fi
  if [[ "$live" != "$DEST" && ( -e "$DEST" || -L "$DEST" ) ]]; then
    not_installed "both $live and $DEST are installed — keep one: move the other out of Applications, then run this again."
  fi
  if [[ -e "$old" && -e "$live" ]]; then
    rm -rf "$old" || not_installed "could not remove the stale $old"
  fi
  if [[ -e "$live" ]]; then
    mv "$live" "$old" || not_installed "could not move the old app aside"
  fi
  if ! mv "$stage" "$DEST"; then
    if [[ -e "$old" ]]; then
      mv "$old" "$live" || not_installed "could not move the new app into place, and the old app is at $old — move it back by hand"
      not_installed "could not move the new app into place — the old app is back"
    fi
    not_installed "could not move the new app into place"
  fi
  STAGED=0
  if [[ -e "$old" ]]; then
    rm -rf "$old" || echo "note: could not remove $old; remove it by hand"
  fi
  # An aside of the other name, left by an earlier run killed after its two moves: that run's backup holds it.
  for old in "$DEST.old" "$OLD_DEST.old"; do
    if [[ -e "$old" ]]; then
      rm -rf "$old" || echo "note: could not remove $old; remove it by hand"
    fi
  done
}

# The note planted in an older backup by mark_old_backups.
renamed_note() {
  echo "CommandOS was renamed $APP_EXEC on $(date +%Y-%m-%d). This backup's go-back.sh knows only the old name:"
  echo "it would not see $APP_EXEC running, and could leave two apps with one bundle id. So it is marked done"
  echo "(go-back-done). To go back, use the newest backup instead:"
  echo "  bash \"$BACKUP_DIR/go-back.sh\""
  echo "The go-back of the rename install's backup removes this note and the mark, so this backup works again after it."
}

# Marks each backup in $OLD_BACKUPS, made before the rename, as done (its existing go-back-done marker) and
# plants RENAMED-READ-ME.txt beside it (plan §4.3). Only what is not there yet; each path goes into
# $BACKUP_DIR/planted-markers.txt BEFORE the file is made, so the rename's go-back removes exactly what this
# planted. Runs after the swap: before it, CommandOS is still the app and the old backups still fit it.
mark_old_backups() {
  local backup marked=0 list
  [[ -n "$BACKUP_DIR" && -d "$OLD_BACKUPS" ]] || return 0
  list="$BACKUP_DIR/planted-markers.txt"
  for backup in "$OLD_BACKUPS"/*; do
    [[ -d "$backup" && ! -L "$backup" && -f "$backup/go-back.sh" && "$backup" != *.partial ]] || continue
    if [[ ! -e "$backup/go-back-done" ]]; then
      echo "$backup/go-back-done" >>"$list" && : >"$backup/go-back-done" && marked=$((marked + 1)) \
        || echo "note: could not mark $backup as done"
    fi
    if [[ ! -e "$backup/RENAMED-READ-ME.txt" ]]; then
      echo "$backup/RENAMED-READ-ME.txt" >>"$list" && renamed_note >"$backup/RENAMED-READ-ME.txt" \
        || echo "note: could not write $backup/RENAMED-READ-ME.txt"
    fi
  done
  if ((marked > 0)); then
    echo "older backups: marked $marked in $OLD_BACKUPS as done — their go-back knows only the old name (RENAMED-READ-ME.txt says which backup to use)"
  fi
}

# Prints the end summary: the installed commit, the backup and the way back.
print_summary() {
  local count
  echo "installed $(stamp_label "$(read_stamp "$DEST")") to $DEST"
  if [[ -n "$BACKUP_DIR" ]]; then
    count="$(find "$BACKUPS" -mindepth 1 -maxdepth 1 -type d ! -name '*.partial' | wc -l | tr -d ' ')"
    echo "backup: $BACKUP_DIR ($count backup(s) in $BACKUPS)"
    cat "$BACKUP_DIR/GO-BACK.txt"
    echo "(the same words are in $BACKUP_DIR/GO-BACK.txt)"
  else
    echo "no backup was made (nothing to back up)"
  fi
  if [[ "$LIVE_APP" == "$OLD_DEST" ]]; then
    echo "$APP_EXEC replaced CommandOS. The Dock icon of CommandOS points at the old app: remove it, then add $APP_EXEC to the Dock."
  fi
  if [[ "$DATA" == "$DATA_OLD" ]]; then
    echo "The first start of $APP_EXEC moves its data folder from CommandOS to corc-the-cyborg, and switches to the Corc theme once."
  fi
}

# Checks the places (before any change) and the rename flag, heals a half swap, checks the built app for Debug
# hooks, refuses while either app runs, stages and checks the new app, backs up the old one, refuses again while
# either app runs, swaps, marks the older backups, then prints the summary. COMMIT is the commit stamped in (main
# takes it before the build).
install_app() {
  local app="$DD/Build/Products/Release/$APP_EXEC.app"
  STAGED=0
  BACKUP_DIR=""
  COMMIT="${COMMIT:-$(source_commit)}"
  check_places
  check_rename_flag
  heal_half_swap
  # A Release build has none of the Debug test hooks (DebugHooksSourceTests pins the sources; this, the binary).
  "$SCRIPTS/check-debug-hooks.sh" "$app" || not_installed "the Debug hook check failed (above)"
  check_not_running
  stage_app "$app"
  backup_old
  check_not_running
  swap_in
  mark_old_backups
  print_summary
}

# Stops, before any change, when the freeze marker exists and --rename was not given. A run of this install killed
# between its two app moves (no app in place, <app>.old left, and this install's staged app still there) is said
# first, with the line that finishes it: under the freeze only --rename runs, and its heal_half_swap puts the old
# app back first (review-rn2 L7). Any other .old is not this install's: the freeze's own words stand.
check_freeze() {
  local is_rename="$1" left
  [[ -e "$FREEZE_MARKER" && "$is_rename" != 1 ]] || return 0
  if [[ ! -e "$DEST" && ! -e "$OLD_DEST" && -e "$(stage_path)" ]]; then
    for left in "$DEST.old" "$OLD_DEST.old"; do
      [[ -e "$left" ]] || continue
      not_installed "an earlier run of this install stopped half way: no app is in Applications, and $left is left. Run it again with --rename to finish it: bash \"$SCRIPTS/install.sh\" --rename"
    done
  fi
  not_installed "Step 6 is being built on main. Install from release/commandos, or wait for the rename install."
}

usage() {
  echo "usage: install.sh [--installed]"
}

main() {
  local is_rename=0
  case "${1:-}" in
    "") ;;
    --installed) show_installed; return ;;
    --rename) is_rename=1 ;;
    *) usage; exit 2 ;;
  esac
  IS_RENAME="$is_rename"
  check_freeze "$is_rename"
  check_places
  check_rename_flag
  heal_half_swap
  check_not_running
  COMMIT="$(source_commit)"
  build_release
  [[ "$(source_commit)" == "$COMMIT" ]] || not_installed "the checkout changed while the build ran — run this again."
  install_app
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
