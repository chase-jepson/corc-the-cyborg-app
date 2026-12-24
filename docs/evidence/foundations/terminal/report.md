# Terminal renderer evaluation

This is the part of the terminal proof report that `TerminalAccessibilityTests` checks: SwiftTerm against libghostty-vt.
The rest of the report (process control and reattachment) is not in this release. "Task 9" and the ruling numbers are
planning labels.

### SwiftTerm 1.18.0 — verdict: accepted-with-constraint (renders; one macOS a11y gap)

Pinned EXACTLY to the spec's named 1.18.0 (tag `v1.18.0` = `7691f85b…`), the only version-drift-free pin.
The AppKit `TerminalView` builds and runs headless in the unsigned test host (instantiated in an offscreen
`NSWindow` for real first-responder semantics), and the checklist is walked with real XCTest + the
NSAccessibility protocol:

- **Render (the SAME frame stream — spec line 337)** — the test captures a real `TerminalFrame` stream
  from the 4a PTY substrate (the harness `emit-hex` mode → master-side reads → ordered frames, with a
  tiny read buffer so the payload splits across several frames), reassembles the frames in `sequence`
  order (the 4a frame contract), and feeds THOSE bytes to `terminal.feed`; `selection.getSelectedText`
  reads the rendered characters back. This is a VT-parse-and-readback proof — the headless CoreText/Metal
  DRAW path is not exercised (Task 9 ledger caveat).
- **Keyboard input** — the test drives `insertText` (the `NSTextInputClient` entry point) directly and
  asserts the bytes route through `send()` to the `TerminalViewDelegate`. The upstream
  `keyDown`→`interpretKeyEvents` path that feeds `insertText` in the live app is NOT exercised headless
  (Task 9 ledger caveat) — this proves the input-routing half, not hardware keystroke decoding.
- **Focus** — `acceptsFirstResponder` is true and the view becomes the window's `firstResponder`.
- **Selection + copy** — `selection.selectAll`/`getSelectedText` exposes rendered text; `copy()` places it
  on `NSPasteboard.general`. **Machine-state note:** this test writes the general pasteboard and restores
  only its prior `.string` contents (other pasteboard types are not preserved) — the one undeclared
  machine-state touch in the 4d battery.
- **Scalable font** — `font` is settable via the public API and `getOptimalFrameSize` scales with it.
- **VoiceOver-readable text semantics — GAP (the distinguishing finding).** SwiftTerm 1.18.0's macOS
  `TerminalView` exposes NO NSAccessibility text semantics: its `AccessibilityService` is a no-op stub and
  the view implements no NSAccessibility text overrides, so VoiceOver reads no terminal grid text. The
  executable probe confirms the rendered text is absent at the ELEMENT level and across the SUBVIEW tree
  (depth 2); VIRTUAL `NSAccessibilityElement` children are outside the probe's reach — that remainder is
  covered by the SOURCE reading (no-op `AccessibilityService`, zero NSAccessibility overrides). The gap
  conclusion rests on both together. By contrast the iOS `TerminalView` sets `isAccessibilityElement = true`
  and overrides `accessibilityScroll` — so this is a macOS-specific gap, a recorded constraint, not a
  substrate failure.

**Accessibility negative control (mandatory — Global Constraint 25).** The a11y check
(`terminalTextIsAccessible`) must be able to PASS and FAIL: a deliberately-inaccessible `NSView`
(`setAccessibilityElement(false)`) FAILS it (the negative control — proves the check can fail), and a
genuinely-accessible `NSView` — the SAME base type, made accessible with
`setAccessibilityElement(true)` + `.staticText` role + the text as its value — PASSES it (positive control;
same base type, so the pass/fail discrimination is attributable to accessibility alone, not element type).
The mutation seam is `// MUTATION POINT (4d-a11y-check)`; removing the guard (always "accessible") makes
the negative-control test go RED.

**Blocked (ladder idiom, not prose).** Driving VoiceOver itself is TCC-gated and cannot run unattended in
the unsigned host → `XCTSkip` + a recorded blocked note in the renderer manifest. The a11y text SEMANTICS
are proven in-process via the NSAccessibility protocol; only live VoiceOver driving is blocked.

### libghostty-vt 1.3.2 — verdict: blocked (build), C-ABI comparison completed from source

Re-cloned OUTSIDE the worktree (never committed): herdr at `624dfd4796559042ec13ccf4d4b54374902ab81d`
vendoring libghostty-vt VERSION `1.3.2-HEAD-+c5a21edfc` / ghostty `source_commit`
`c5a21edfcbc2d5b46540ad91b7980aca31f5f1f3`. **License: MIT, Copyright (c) 2024 Mitchell Hashimoto, Ghostty
contributors** — recorded BEFORE any header text was quoted; nothing from herdr/ghostty is committed to
this repo (plan-review I3).

- **C ABI / Swift import (source-verified).** `include/ghostty.h` is a C ABI umbrella (`extern "C"`,
  `GHOSTTY_STATIC` static-build macro) over 27 top-level `include/ghostty/vt/*.h` headers (33 headers
  total under `include/`, including the `key/` and `mouse/` encoder subdirs) — terminal, screen,
  selection, osc, sgr, key, mouse, paste, unicode, formatter, render, allocator among them.
  `include/module.modulemap` declares `module GhosttyKit { umbrella header "ghostty.h"; export * }` —
  importable from Swift with no hand-written shim. The link-time Swift import is blocked by the build (below).
- **Build: BLOCKED on this macOS 26.5 host (Task 9 adoption finding).** Two bounded attempts (Zig install
  granted by R1): (1) Zig 0.16.0 (Homebrew latest) is REJECTED by the vendored `build.zig`
  (`requireZig("0.15.2")` errors on 0.16.0); (2) Zig 0.15.2 (exact, from ziglang.org) fails linking Zig's
  own build-runner (`undefined symbol: _dispatch_time/_fork/_malloc/_waitpid/...`). **Root cause proven by
  an executable probe**: a trivial Zig-0.15.2 hello-world fails identically (`undefined symbol:
  __availability_version_check/_abort/_bzero/_getenv`) on macOS 26.5.1 / SDK 26.5 — so the Zig 0.15.2
  prebuilt cannot link against the macOS 26 SDK libSystem, independent of libghostty. No prebuilt lib is
  vendored (dist/ has only CMake templates). This is Global Constraint 26 "blocked, not failed" — and a
  FIRST-CLASS Task 9 adoption finding: **libghostty-vt's exact-toolchain pinning means it can be
  UNBUILDABLE on a current macOS until upstream re-pins Zig.** This upgrades the herdr research prediction
  ("the Zig toolchain becomes a build-time dependency — the main cost vs SwiftTerm") from prediction to
  proven.
- **Negative control.** The plan's engine-level malformed-input parse control is BLOCKED-BY-BUILD (no
  linkable lib to feed). The ABI-level executable substitute is recorded below (clang `-fsyntax-only`
  parses `ghostty.h` clean; a deliberately-malformed header fails the parse) — honestly scoped to ABI
  well-formedness/importability, NOT runtime VT parsing.

### Recorded renderer comparison table

| Checklist item | SwiftTerm 1.18.0 | libghostty-vt 1.3.2 |
|---|---|---|
| Render recorded frame stream | verified | source-only (build blocked) |
| Keyboard input | verified | source-only (build blocked) |
| Focus | verified | n/a (headless VT engine, no view) |
| Selection + copy | verified | n/a (headless VT engine, no view) |
| Scalable font | verified | n/a (headless VT engine, no view) |
| VoiceOver-readable text semantics | gap (macOS: no a11y text) | n/a (headless VT engine, no view) |
| Build prerequisite | Metal Toolchain (installed) | Zig 0.15.2 exact-pin (unbuildable on macOS 26) |

The `TerminalAccessibilityTests.testRendererComparisonTableIsConsistentWithRecordedVerdicts` test pins
these rows: it fails if any row is altered in this report, or if a SwiftTerm `verified` row lacks a passed
assertion of the same name in `manifest-renderer.json` (the mutation control for the table).

### Retained probes (run OUTSIDE the repo; reproduced here — program doctrine)

```
# libghostty-vt build attempt 1 — Zig 0.16.0 (Homebrew) rejected by the exact-version gate:
src/build/zig.zig:13:9: error: Your Zig version v0.16.0 does not meet the required build version of v0.15.2

# libghostty-vt build attempt 2 — Zig 0.15.2 (exact) fails linking its own build-runner:
error: undefined symbol: _dispatch_time / _fork / _malloc / _waitpid / _sigaction (build_zcu.o)

# Root-cause isolation probe — trivial Zig 0.15.2 hello-world on macOS 26.5.1:
error: undefined symbol: __availability_version_check / _abort / _bzero / _getenv
# → the Zig 0.15.2 prebuilt cannot link the macOS 26 SDK libSystem; the failure is the toolchain/host, not libghostty.
```

ArgumentParser resolved-but-not-linked:

```
# otool -L on the built TerminalProofTests.xctest product → no ArgumentParser image.
# nm symbol count in the same product binary:
SwiftTerm symbols:        14228   (SwiftTerm IS linked — statically into the xctest binary)
ArgumentParser symbols:       0   (ArgumentParser is NOT linked into anything we build)
```

libghostty-vt C-ABI parse probe (the leg's executable negative control, ABI-scoped):

```
# POSITIVE: clang -fsyntax-only -I include  (good.c: #define GHOSTTY_STATIC; #include "ghostty.h")
PARSE OK (exit 0)                     # the C ABI umbrella is well-formed and includable
# NEGATIVE CONTROL: a deliberately-malformed header variant
bad.c:3:1: error: unknown type name 'this'   (nonzero exit → the parse check correctly detects failure)
```
