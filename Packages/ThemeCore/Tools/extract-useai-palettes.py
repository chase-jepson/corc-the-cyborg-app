#!/usr/bin/env python3
"""Extract UseAI's three theme palettes into the ThemeCore test fixture (themes plan A13).

Reads UseAI's own source, read-only: the default theme ("claude-dark") is the `:root` block of
frontend/style.css; the others are the THEMES table in frontend/main.js. Writes
Tests/ThemeCoreTests/Fixtures/useai-palettes.json with the source commit, so the palette test compares
ThemeCore's table with UseAI's source, not with a copy of itself.

Usage: extract-useai-palettes.py [path-to-use-ai]   (default: ~/projects/use-ai)
"""
import json
import os
import re
import subprocess
import sys

ROLES = ["bg", "card", "card-border", "text", "muted", "accent", "ok", "warning", "critical", "track",
         "overlay", "accent-contrast"]


def root_block(css):
    block = re.search(r":root\s*\{(.*?)\}", css, re.S).group(1)
    return {m.group(1): m.group(2).strip() for m in re.finditer(r"--([a-z-]+)\s*:\s*([^;]+);", block)}


def themes_table(js):
    table = re.search(r"const THEMES = \{(.*?)\n\};", js, re.S).group(1)
    themes = {}
    for name, body in re.findall(r'"([a-z-]+)":\s*\{(.*?)\n\s*\}', table, re.S):
        themes[name] = {m.group(1): m.group(2) for m in re.finditer(r'"--([a-z-]+)":\s*"([^"]+)"', body)}
    return themes


def main():
    repo = os.path.expanduser(sys.argv[1] if len(sys.argv) > 1 else "~/projects/use-ai")
    css = open(os.path.join(repo, "frontend/style.css")).read()
    js = open(os.path.join(repo, "frontend/main.js")).read()
    themes = {"claude-dark": root_block(css)}
    themes.update(themes_table(js))
    out = {}
    # Every theme UseAI defines, so a theme added there shows up here (and fails the palette test).
    for name in sorted(themes):
        missing = [role for role in ROLES if role not in themes[name]]
        if missing:
            sys.exit(f"{name}: missing {missing}")
        out[name] = {role: themes[name][role] for role in ROLES}
    commit = subprocess.run(["git", "-C", repo, "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
    dirty = subprocess.run(["git", "-C", repo, "status", "--porcelain", "frontend"], capture_output=True,
                           text=True).stdout.strip()
    fixture = {
        "source": "~/projects/use-ai: frontend/style.css (:root) and frontend/main.js (THEMES)",
        "commit": commit + (" (frontend dirty)" if dirty else ""),
        "themes": out,
    }
    here = os.path.dirname(os.path.abspath(__file__))
    path = os.path.join(here, "..", "Tests", "ThemeCoreTests", "Fixtures", "useai-palettes.json")
    with open(path, "w") as f:
        json.dump(fixture, f, indent=2)
        f.write("\n")
    print(f"wrote {os.path.relpath(path, here)} from {commit}")


main()
