import Foundation
import XCTest

@testable import SessionPaneCore

/// Bytes captured 2026-09-28 from real idle TUIs in a headless PTY (xterm-256color, 100x30): Codex
/// 0.157.1 (`-m gpt-6-sol`), Claude Code (`--model haiku`), and `zsh -l`. Each is one PTY read.
enum CapturedFrames {
  /// Idle Codex's whole answer to a focus-in or focus-out report (`ESC[I` / `ESC[O`): 30 bytes,
  /// identical every time.
  static let codexFocusRedraw = "\u{1B}[?2026h\u{1B}[39m\u{1B}[49m\u{1B}[0m\u{1B}[?2026l"
  /// Codex startup: re-enables paste mode and kitty keyboard flags, then asks for the colors.
  static let codexStartupModes = "\u{1B}[?2004h\u{1B}[>4;0m\u{1B}[>7u\u{1B}[?1004h"
  static let codexStartupQueries = "\u{1B}[6n\u{1B}]10;?\u{1B}\\\u{1B}]11;?\u{1B}\\\u{1B}[?u\u{1B}[c"
  /// Codex's repeated cursor park between draws.
  static let codexCursorPark =
    "\u{1B}[?2026h\u{1B}[39m\u{1B}[49m\u{1B}[0m\u{1B}[27;3H\u{1B}[?25h\u{1B}[?2026l"
  /// Idle Claude's answers to two focus-in reports.
  static let claudeFocusIn = "\u{1B}(B\u{0F}\u{1B}[?2004h"
  static let claudeFocusInColorReset = "\u{1B}]104;255\u{07}"
  /// zsh has no binding for a focus report and rings the bell.
  static let zshBell = "\u{07}"
  /// zsh drawing its first prompt.
  static let zshPrompt =
    "\r\u{1B}[0m\u{1B}[27m\u{1B}[24m\u{1B}[J\r\n\u{1B}[1;36mtmp/claude-501/polish-probe-shell\u{1B}[0m \r\n"
    + "\u{1B}[1;32m\u{276F}\u{1B}[0m \u{1B}[K\u{1B}[?2004h"
  /// Codex drawing its composer placeholder.
  static let codexComposer = "\u{1B}[2m\u{203A}\u{1B}[22m   \u{1B}[2mAsk Codex to do anything\u{1B}[22m"
  /// Codex clearing the screen before a full redraw.
  static let codexClear = "\u{1B}[1;1H\u{1B}[J"
  /// Captured 2026-09-29, Claude Code 2.1.284 (`--model haiku`), idle, with an image on the clipboard:
  /// 1.02 s after a focus-in it draws this hint, and 8.0 s later it erases it. One read each.
  static let claudeClipboardHint =
    "\u{1B}[?2026h\u{1B}[?25l\u{1B}[H\r\u{1B}[62C\u{1B}[24B\u{1B}[38;2;153;153;153mImage in clipboard \u{B7} ctrl+v to paste"
    + "\u{1B}[39m\u{1B}[30;1H\u{1B}[27;3H\u{1B}[?25h\u{1B}[?2026l"
  static let claudeClipboardHintClear =
    "\u{1B}[?2026h\u{1B}[?25l\u{1B}[H\r\u{1B}[62C\u{1B}[24B\u{1B}[K\u{1B}[30;1H\u{1B}[27;3H\u{1B}[?25h\u{1B}[?2026l"
  /// One frame of busy Claude's spinner (same capture); it draws one every 100–120 ms while working.
  static let claudeSpinner =
    "\u{1B}[?2026h\u{1B}[?25l\u{1B}[H\r\u{1B}[23B\u{1B}[38;2;215;119;87m\u{2733}\u{1B}[39m\u{1B}[30;1H\u{1B}[27;3H\u{1B}[?25h"
    + "\u{1B}[?2026l"
  /// Captured 2026-09-30, Claude Code 2.1.285, idle: its whole echo of a typed `e` — one read, 1.3–26 ms
  /// after the key.
  static let claudeEcho =
    "\u{1B}[?2026h\u{1B}[?25l\u{1B}[H\r\u{1B}[3C\u{1B}[25Be\u{1B}[30;1H\u{1B}[26;5H\u{1B}[?25h\u{1B}[?2026l"
  /// Captured 2026-09-30, codex-cli 0.157.1, idle: its echo of a typed `e`, 21–26 ms after the key. A
  /// larger redraw (the `/` menu) arrives as several reads within a millisecond.
  static let codexEcho =
    "\u{1B}[?2026h\u{1B}[?25l\u{1B}[11;4H\u{1B}[39;48;2;30;30;30me\u{1B}[39m\u{1B}[49m\u{1B}[0m\u{1B}[11;5H\u{1B}[?25h"
    + "\u{1B}[?2026l"
}

final class VisibleOutputScannerTests: XCTestCase {
  private func isVisible(_ frames: String...) -> [Bool] {
    var scanner = VisibleOutputScanner()
    return frames.map { scanner.changesVisibleText(Data($0.utf8)) }
  }

  func testIdleTUIFocusRedrawsAreNotVisible() {
    XCTAssertEqual(
      isVisible(
        CapturedFrames.codexFocusRedraw, CapturedFrames.codexStartupModes, CapturedFrames.codexStartupQueries,
        CapturedFrames.codexCursorPark, CapturedFrames.claudeFocusIn, CapturedFrames.claudeFocusInColorReset,
        CapturedFrames.zshBell),
      [false, false, false, false, false, false, false])
  }

  func testTextAndErasesAreVisible() {
    XCTAssertEqual(
      isVisible(CapturedFrames.zshPrompt, CapturedFrames.codexComposer, CapturedFrames.codexClear),
      [true, true, true])
  }

  func testLineFeedAloneIsVisibleBecauseItCanScroll() {
    XCTAssertEqual(isVisible("\n", "\r", "\u{08}\t"), [true, false, false])
  }

  /// A sequence split across two reads must not leak its tail (`39m`) as text.
  func testASequenceSplitAcrossFramesStaysInvisible() {
    let frame = CapturedFrames.codexFocusRedraw
    let cut = frame.index(frame.startIndex, offsetBy: 11)  // inside `ESC[39m`
    XCTAssertEqual(isVisible(String(frame[..<cut]), String(frame[cut...])), [false, false])
  }

  func testAnOSCTitleSplitAcrossFramesStaysInvisible() {
    XCTAssertEqual(isVisible("\u{1B}]0;build ru", "nning\u{1B}", "\\"), [false, false, false])
  }

  func testTextAfterAnInvisibleSequenceInTheSameFrameIsVisible() {
    XCTAssertEqual(isVisible(CapturedFrames.codexFocusRedraw + "x"), [true])
  }

  func testCancelAbortsASequence() {
    XCTAssertEqual(isVisible("\u{1B}[3\u{18}x"), [true])
  }

  func testScreenChangingEscapesAreVisible() {
    XCTAssertEqual(isVisible("\u{1B}M", "\u{1B}c", "\u{1B}#8", "\u{1B}7\u{1B}8", "\u{1B}[2S", "\u{1B}[3X"),
      [true, true, true, false, true, true])
  }
}

/// Parser edges found in review (2026-09-28), each checked against how the terminal would draw it.
final class VisibleOutputScannerEdgeTests: XCTestCase {
  private func isVisible(_ frames: String...) -> [Bool] {
    var scanner = VisibleOutputScanner()
    return frames.map { scanner.changesVisibleText(Data($0.utf8)) }
  }

  /// An unterminated OSC must not hide later output forever.
  func testAnUnterminatedStringStopsHidingOutputPastItsLimit() {
    let longTail = String(repeating: "x", count: 9_000)
    XCTAssertEqual(isVisible("\u{1B}]0;title", longTail, "Working (5s)"), [false, true, true])
  }

  func testBELEndsOnlyAnOSC() {
    XCTAssertEqual(isVisible("\u{1B}]0;t\u{07}", "\u{1B}Pabc\u{07}def"), [false, false])
  }

  func testGraphicsStringsAreVisible() {
    XCTAssertEqual(isVisible("\u{1B}Pq#0;2;0;0;0~-\u{1B}\\", "\u{1B}_Ga=T;AAAA\u{1B}\\"), [true, true])
  }

  func testScreenSwitchesAndRectangleEditsAreVisible() {
    XCTAssertEqual(
      isVisible("\u{1B}[?1049h", "\u{1B}[?5h", "\u{1B}[65;1;1;5;5$x", "\u{1B}[2'}", "\u{1B}[2 A", "\u{1B}[?2026h"),
      [true, true, true, true, true, false])
  }

  func testAControlInsideASequenceRunsAndTheSequenceGoesOn() {
    XCTAssertEqual(isVisible("\u{1B}[1\nm", "\u{1B}[1\rm"), [true, false])
  }

  func testCANInsideAnOSCEndsItSoLaterTextIsVisible() {
    XCTAssertEqual(isVisible("\u{1B}]0;title\u{18}", "hello"), [false, true])
  }

  func testADoubledEscapeIsOneEscape() {
    XCTAssertEqual(isVisible("\u{1B}\u{1B}[0m", "\u{1B}\u{1B}M"), [false, true])
  }

  /// A multi-byte character split across reads: each part is visible (the renderer draws it), and
  /// the split never leaves the scanner inside a sequence.
  func testAUTF8CharacterSplitAcrossReadsIsVisible() {
    let spinner = Array("\u{280B}".utf8)  // a braille spinner frame, E2 A0 8B
    var scanner = VisibleOutputScanner()
    XCTAssertTrue(scanner.changesVisibleText(spinner[..<1]))
    XCTAssertTrue(scanner.changesVisibleText(spinner[1...]))
    XCTAssertFalse(scanner.changesVisibleText(Data("\u{1B}[0m".utf8)))
  }

  func testADCSQuerySplitAcrossReadsStaysOneString() {
    XCTAssertEqual(isVisible("\u{1B}P+q544e", "\u{1B}\\", "\u{1B}[0m"), [false, true, false])
  }

  func testAnEscapeInsideASequenceStartsANewOne() {
    XCTAssertEqual(isVisible("\u{1B}(\u{1B}[0m", "\u{1B}[\u{1B}D"), [false, true])
  }

  /// SwiftTerm ends an APC (kitty graphics) on BEL as well as ST; text after it must not hide inside.
  func testAnAPCEndsOnBellAndCountsAsVisible() {
    XCTAssertEqual(isVisible("\u{1B}_Gi=1;AAAA\u{07}", "\u{1B}[0m", "hi"), [true, false, true])
  }

  /// The 8-bit ST (0x9C) ends an OSC, as in SwiftTerm, so the text after it counts.
  func testAnOSCEndsOnAn8BitStringTerminator() {
    var scanner = VisibleOutputScanner()
    XCTAssertFalse(scanner.changesVisibleText(Array("\u{1B}]0;title".utf8) + [0x9C]))
    XCTAssertTrue(scanner.changesVisibleText(Array("hi".utf8)))
  }

  /// Claude's idle title glyph ✳ is E2 9C B3: that 0x9C is a UTF-8 continuation byte, not ST.
  func testATitleWhoseGlyphContains0x9CStaysInvisible() {
    XCTAssertEqual(isVisible("\u{1B}]0;\u{2733} Claude Code\u{07}", "\u{1B}[0m"), [false, false])
  }

  func testATitleGlyphSplitAcrossReadsStaysInvisible() {
    let title = Array("\u{1B}]0;\u{2733} Claude Code\u{07}".utf8)
    let split = title.firstIndex(of: 0x9C)!
    var scanner = VisibleOutputScanner()
    XCTAssertFalse(scanner.changesVisibleText(title[..<split]))
    XCTAssertFalse(scanner.changesVisibleText(title[split...]))
    XCTAssertFalse(scanner.changesVisibleText(Data(CapturedFrames.codexFocusRedraw.utf8)))
  }

  /// A lone 0x9C (no lead byte before it) still ends every string kind.
  func testALone0x9CEndsDCSAndAPC() {
    var scanner = VisibleOutputScanner()
    XCTAssertTrue(scanner.changesVisibleText(Array("\u{1B}P+q544e".utf8) + [0x9C]))
    XCTAssertTrue(scanner.changesVisibleText(Array("\u{1B}_Gi=1".utf8) + [0x9C]))
    XCTAssertFalse(scanner.changesVisibleText(Data(CapturedFrames.codexFocusRedraw.utf8)))
  }

  /// DECCOLM (`CSI ? 3 h/l`) switches 80/132 columns and clears the screen.
  func testColumnModeSwitchIsVisible() {
    XCTAssertEqual(isVisible("\u{1B}[?3h", "\u{1B}[?3l"), [true, true])
  }
}

final class PaneActivityVisibleOutputTests: XCTestCase {
  /// The bug: an idle Codex pane read as Working because its focus-report redraw counted as output.
  func testFocusRedrawFromIdleCodexLeavesThePaneWaiting() {
    let activity = PaneActivity(launchedAtNanos: 0)
    activity.recordOutput(Data(CapturedFrames.codexComposer.utf8), atNanos: 1_000)
    let focusAt = 20_000_000_000 as UInt64
    activity.recordOutput(Data(CapturedFrames.codexFocusRedraw.utf8), atNanos: focusAt)
    XCTAssertEqual(activity.snapshot().lastOutputAtNanos, 1_000)
    XCTAssertEqual(
      PaneStatusClassifier.classify(activity.snapshot(), kind: .agent, nowNanos: focusAt + 1),
      .waiting(sinceNanos: 1_000))
  }

  /// CX3, D6: a Codex approval overlay's title blinks once a second for as long as it shows (0.164.0, measured: 33 bytes each, nothing
  /// else). That is no output: a pane that drew the overlay a moment ago still goes quiet, and reads Waiting, in orange, with its
  /// notification, as a Claude pane at its prompt does. Read as output, it would read Working for as long as the overlay waits.
  func testAnOverlaysBlinkingTitleLeavesThePaneWaiting() {
    let activity = PaneActivity(launchedAtNanos: 0)
    let drawn = 1_000_000_000 as UInt64
    activity.recordOutput(Data(CapturedFrames.codexComposer.utf8), atNanos: drawn)
    for second in 2...9 as ClosedRange<UInt64> {
      let title = second % 2 == 0 ? "\u{1B}]0;[ ! ] Action Required | repo\u{07}" : "\u{1B}]0;[ . ] Action Required | repo\u{07}"
      activity.recordOutput(Data(title.utf8), atNanos: second * 1_000_000_000)
    }
    XCTAssertEqual(activity.snapshot().lastOutputAtNanos, drawn)
    XCTAssertEqual(
      PaneStatusClassifier.classify(activity.snapshot(), kind: .agent, nowNanos: 10_000_000_000), .waiting(sinceNanos: drawn))
  }

  /// Real output still wakes a quiet pane — once it is sustained (see `PaneActivitySustainTests`).
  func testSustainedVisibleOutputStillMarksThePaneWorking() {
    let activity = PaneActivity(launchedAtNanos: 0)
    let at = 20_000_000_000 as UInt64
    let frames = [at, at + 250_000_000, at + 500_000_000]
    for frame in frames {
      activity.recordOutput(Data(CapturedFrames.zshPrompt.utf8), atNanos: frame)
    }
    XCTAssertEqual(
      PaneStatusClassifier.classify(activity.snapshot(), kind: .shell, nowNanos: frames[2] + 1), .working)
  }
}
