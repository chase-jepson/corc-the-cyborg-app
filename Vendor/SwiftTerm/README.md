# SwiftTerm, vendored

The terminal engine and view of every CommandOS pane. The app (`App/project.yml`), TerminalTheming and
SwiftTermContract build this copy by path, so they all run one SwiftTerm. `Scripts/gate.sh` checks that
(`Scripts/check-swiftterm-pin.sh`).

- Upstream: <https://github.com/migueldeicaza/SwiftTerm>, the tag and commit in `UPSTREAM`.
- Licence: MIT, `LICENSE` (upstream's, unchanged).
- What is here: upstream's `Sources/SwiftTerm` and `LICENSE`, with trailing blanks stripped (the publication
  scan fails on them; SwiftTerm has no multi-line string literal, so no string changes), then each patch in
  `patches/`, in name order. `Package.swift` is ours: upstream's `SwiftTerm` library target as its manifest
  declares it, without the executables, tests and benchmarks.
- Why vendored (2026-10-22): the owner ruled to fix a SwiftTerm bug in CommandOS, not upstream. A patched
  copy in this repository keeps each change a visible diff, with no fork to keep in step.

## Patches

- `0001-emoji-modifier-standalone.patch` (2026-10-22), in `Terminal.handlePrint`: an emoji modifier (a skin
  tone, U+1F3FB–1F3FF) joins only an emoji modifier base right before it; alone it is a color swatch two cells
  wide. 1.18.0 joined a lone tone to whatever cell stood left of the cursor and kept that cell's width, or
  dropped it where no cell stood: behind Claude it went into the no-break space after the prompt mark, the view
  kept a stale swatch in column 1, and the cursor stood two columns short of Claude's
  (`docs/evidence/v1r-claude-message-graphemes-2026-10-18.md`, "SwiftTerm patch 0001"). Guards: SwiftTermContract
  `EmojiModifierCellsTests`, `EmojiModifierSwatchPixelTests`, `ClaudeLiveGraphemeRowsTests`. Upstream has the same
  rule since v1.99.0: d87c046 ("Baseline: fitz rendering fixes", 2026-08-30) introduced it, and 9c0233b refactored
  it the same day. Drop this patch on a bump to 1.99.0 or later.
- `0002-implicit-filename.patch` detects bounded, whole filename tokens such as `main.swift:12`,
  `.gitignore`, `LICENSE:12`, `O'Brien.txt`, and quoted `release notes.md` without a directory prefix.
  It scans the clicked logical line after the existing URL and slash-path regex; filenames never participate
  in the heuristic that joins separate terminal rows. In VT200/SGR mouse mode, a reported press receives
  its release before a Cmd-clicked link opens; X10 reports only a press, as its protocol requires. Drags
  do not open links. Corc resolves the detected name against the pane's
  working folder at click time. `TerminalFilenameLinkTests` covers the real terminal cell lookup, path
  routing, hard versus wrapped rows, and a mouse gesture on `TerminalView`.

## Bump or check

- `Scripts/vendor-swiftterm.sh import <tag>` replaces the sources with the tag's and applies the patches. A
  patch that no longer applies, or that upstream already carries, fails the run: drop or remake it.
- `Scripts/vendor-swiftterm.sh verify` rebuilds from `UPSTREAM` and the patches, and fails on any difference.
- Both need the network. Run `verify` in review of any change here, then every package suite and the Debug
  app build.
