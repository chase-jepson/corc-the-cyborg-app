#!/usr/bin/env bash
# Builds Vendor/SwiftTerm, the SwiftTerm the app and every package build (Vendor/SwiftTerm/README.md):
# upstream's `Sources/SwiftTerm` and `LICENSE` at one tag, trailing blanks stripped (the publication scan
# fails on them; SwiftTerm has no multi-line string literal, so no string changes), then each
# `Vendor/SwiftTerm/patches/*.patch` in name order. `Package.swift`, `README.md` and `patches/` are ours
# and kept as they are.
#
#   vendor-swiftterm.sh import <tag>   replace the vendored sources with <tag>'s, patched; record the tag
#                                      and commit in Vendor/SwiftTerm/UPSTREAM
#   vendor-swiftterm.sh verify         rebuild from UPSTREAM's tag and the patches in a temporary folder,
#                                      and fail on any difference from Vendor/SwiftTerm
#
# Both clone upstream from GitHub (network), so the offline gate does not run them: run `verify` on each
# bump and in review. A patch that no longer applies fails the run.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
vendor="$repo_root/Vendor/SwiftTerm"
upstream_url='https://github.com/migueldeicaza/SwiftTerm'

usage() {
  echo "usage: $0 import <tag> | verify" >&2
  exit 2
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# build <tag> <dest>: upstream's sources at <tag>, normalized and patched, into <dest>; prints the commit.
build() {
  local tag="$1" dest="$2" patch
  git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$tag" "$upstream_url" "$work/upstream" >&2
  mkdir -p "$dest/Sources"
  cp -R "$work/upstream/Sources/SwiftTerm" "$dest/Sources/"
  cp "$work/upstream/LICENSE" "$dest/LICENSE"
  find "$dest" -type f -exec perl -pi -e 's/[ \t]+$//' {} +
  for patch in "$vendor"/patches/*.patch; do
    [ -e "$patch" ] || continue
    ( cd "$dest" && git apply -p1 "$patch" ) || { echo "patch does not apply: ${patch#"$repo_root"/}" >&2; exit 1; }
  done
  git -C "$work/upstream" rev-parse HEAD
}

case "${1:-}" in
  import)
    [ -n "${2:-}" ] || usage
    tag="$2"
    commit="$(build "$tag" "$work/built")"
    rm -rf "$vendor/Sources" "$vendor/LICENSE"
    mkdir -p "$vendor"
    mv "$work/built/Sources" "$vendor/Sources"
    mv "$work/built/LICENSE" "$vendor/LICENSE"
    printf 'tag %s\ncommit %s\n' "$tag" "$commit" > "$vendor/UPSTREAM"
    echo "Vendor/SwiftTerm: $tag ($commit), $(find "$vendor/Sources" -type f | wc -l | tr -d ' ') files"
    ;;
  verify)
    tag="$(awk '$1 == "tag" {print $2}' "$vendor/UPSTREAM")"
    recorded="$(awk '$1 == "commit" {print $2}' "$vendor/UPSTREAM")"
    [ -n "$tag" ] && [ -n "$recorded" ] || { echo "Vendor/SwiftTerm/UPSTREAM names no tag and commit" >&2; exit 1; }
    commit="$(build "$tag" "$work/built")"
    [ "$commit" = "$recorded" ] || { echo "upstream $tag is now $commit, UPSTREAM records $recorded" >&2; exit 1; }
    diff -r "$work/built/Sources" "$vendor/Sources"
    diff "$work/built/LICENSE" "$vendor/LICENSE"
    echo "Vendor/SwiftTerm matches upstream $tag ($commit) with its patches"
    ;;
  *)
    usage
    ;;
esac
