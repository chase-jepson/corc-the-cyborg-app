#!/usr/bin/env python3
"""Extract the token colors of the two syntax themes the editor uses (xcode, github-dark) from a
HighlighterSwift checkout into the ThemeCore test fixture (themes plan §8).

Usage: extract-syntax-tokens.py <HighlighterSwift checkout>
  e.g. an Xcode DerivedData folder's SourcePackages/checkouts/HighlighterSwift (the app pins 3.1.0).
"""
import json
import os
import re
import subprocess
import sys

THEMES = ["xcode", "github-dark"]


def tokens(css):
    out = []
    for selectors, body in re.findall(r"([^{}]+)\{([^}]*)\}", css):
        selectors = " ".join(selectors.split())
        if selectors.startswith("/*") or selectors == ".hljs":
            continue
        match = re.search(r"(?<![-\w])color:\s*(#[0-9a-fA-F]{6}|#[0-9a-fA-F]{3})\b", body)
        if not match:
            continue
        color = match.group(1).lower()
        if len(color) == 4:
            color = "#" + "".join(ch * 2 for ch in color[1:])
        out.append({"selectors": selectors, "color": color})
    return out


def main():
    checkout = sys.argv[1]
    version = subprocess.run(["git", "-C", checkout, "describe", "--tags"], capture_output=True,
                             text=True).stdout.strip()
    styles = os.path.join(checkout, "Sources", "Assets", "styles")
    fixture = {"source": f"HighlighterSwift {version}: Sources/Assets/styles", "themes": {}}
    for theme in THEMES:
        css = re.sub(r"/\*.*?\*/", "", open(os.path.join(styles, theme + ".css")).read(), flags=re.S)
        fixture["themes"][theme] = tokens(css)
    here = os.path.dirname(os.path.abspath(__file__))
    path = os.path.join(here, "..", "Tests", "ThemeCoreTests", "Fixtures", "syntax-tokens.json")
    with open(path, "w") as f:
        json.dump(fixture, f, indent=2)
        f.write("\n")
    print(f"wrote {os.path.relpath(path, here)} from HighlighterSwift {version}")


main()
