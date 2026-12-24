import Foundation
import TerminalCore
import XCTest

/// Mode 2031 (color-scheme reports, themes plan §7 and the TH4a probe): a program turns it on with
/// `CSI ? 2031 h` (Claude Code sends it with other modes when it starts, and again after re-entering raw
/// mode) and off with `CSI ? 2031 l`. While it is on, CommandOS sends `CSI ? 997 ; 1 n` (dark) or
/// `; 2 n` (light) when the theme changes. The scanner reads the output stream only.
final class ColorSchemeReportModeTests: XCTestCase {
  private func scan(_ chunks: [String], from start: ColorSchemeReportMode = ColorSchemeReportMode())
    -> ColorSchemeReportMode
  {
    var mode = start
    for chunk in chunks { mode.consume(Data(chunk.utf8)) }
    return mode
  }

  func testOffUntilTheProgramAsks() {
    XCTAssertFalse(ColorSchemeReportMode().isEnabled)
    XCTAssertFalse(scan(["plain output \u{1B}[?1004h\u{1B}[?2004h"]).isEnabled)
  }

  func testOnAndOff() {
    let on = scan(["\u{1B}[?2031h"])
    XCTAssertTrue(on.isEnabled)
    XCTAssertFalse(scan(["\u{1B}[?2031l"], from: on).isEnabled)
  }

  /// Claude Code 2.1.285 at start (TH4a evidence): 2031 and 1004 together, then its queries.
  func testInAListOfModesAndAmongOtherSequences() {
    XCTAssertTrue(scan(["\u{1B}[?1004;2031h\u{1B}]11;?\u{1B}\\\u{1B}[c"]).isEnabled)
    XCTAssertTrue(scan(["\u{1B}[?2031h\u{1B}[?1004h\u{1B}]11;?\u{1B}\\\u{1B}[c\u{1B}[>0q"]).isEnabled)
    XCTAssertFalse(scan(["\u{1B}[?2031h", "\u{1B}[?25;2031l"]).isEnabled)
  }

  func testASequenceSplitAcrossReads() {
    XCTAssertTrue(scan(["text \u{1B}", "[?20", "31", "h more"]).isEnabled)
  }

  /// A full reset (`ESC c`) turns every mode off.
  func testAFullResetTurnsItOff() {
    XCTAssertFalse(scan(["\u{1B}[?2031h", "\u{1B}c"]).isEnabled)
  }

  /// Not DEC private mode 2031: ANSI mode 2031, a different number, another final byte, an overlong list.
  func testLookalikesDoNotCount() {
    XCTAssertFalse(scan(["\u{1B}[2031h"]).isEnabled)
    XCTAssertFalse(scan(["\u{1B}[?20310h", "\u{1B}[?203h", "\u{1B}[?2031$p", "\u{1B}[?2031m"]).isEnabled)
    let overlong = "\u{1B}[?" + String(repeating: "1;", count: 100) + "2031h"
    XCTAssertFalse(scan([overlong]).isEnabled)
    XCTAssertTrue(scan([overlong, "\u{1B}[?2031h"]).isEnabled, "the next sequence still counts")
  }

  /// Each `?2031h` counts, even while the mode is already on: a second program can ask after a first
  /// that never said `l`.
  func testEveryEnableIsCounted() {
    let mode = scan(["\u{1B}[?2031h", "text", "\u{1B}[?2031h", "\u{1B}[?2031l", "\u{1B}[?2031h"])
    XCTAssertEqual(mode.enableCount, 3)
    XCTAssertTrue(mode.isEnabled)
  }

  func testTheReportBytes() {
    XCTAssertEqual(ColorSchemeReportMode.report(isDark: true), Data("\u{1B}[?997;1n".utf8))
    XCTAssertEqual(ColorSchemeReportMode.report(isDark: false), Data("\u{1B}[?997;2n".utf8))
  }
}
