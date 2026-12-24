import ThemeCore
import XCTest

@testable import SettingsCore

final class ThemeSwitchOnceTests: XCTestCase {
  func testAFalseRecordSetsCorcAndAsksForTheRecordToBeWritten() {
    let decision = ThemeSwitchOnce.decide(themeSwitched: false, storedTheme: .harborLight)
    XCTAssertEqual(decision.setTheme, .corc)
    XCTAssertTrue(decision.writeThemeSwitched)
    XCTAssertEqual(decision.replacedTheme, .harborLight)
  }

  func testAnyStoredThemeIsReplaced() {
    for stored in ThemeID.allCases {
      let decision = ThemeSwitchOnce.decide(themeSwitched: false, storedTheme: stored)
      XCTAssertEqual(decision.setTheme, .corc, "\(stored)")
      XCTAssertTrue(decision.writeThemeSwitched, "\(stored)")
    }
    let none = ThemeSwitchOnce.decide(themeSwitched: false, storedTheme: nil)
    XCTAssertEqual(none.setTheme, .corc)
    XCTAssertNil(none.replacedTheme)
    XCTAssertNil(ThemeSwitchOnce.decide(themeSwitched: false, storedTheme: .corc).replacedTheme)
  }

  func testATrueRecordChangesNothing() {
    for stored in [nil] + ThemeID.allCases.map(Optional.some) {
      let decision = ThemeSwitchOnce.decide(themeSwitched: true, storedTheme: stored)
      XCTAssertNil(decision.setTheme, "\(String(describing: stored))")
      XCTAssertFalse(decision.writeThemeSwitched)
    }
  }

  func testNoRecordChangesNothing() {
    for stored in [nil] + ThemeID.allCases.map(Optional.some) {
      let decision = ThemeSwitchOnce.decide(themeSwitched: nil, storedTheme: stored)
      XCTAssertNil(decision.setTheme, "\(String(describing: stored))")
      XCTAssertFalse(decision.writeThemeSwitched)
    }
  }

  /// Launch twice: the record the first launch writes stops the second one.
  func testTheSwitchRunsOnce() {
    var record: Bool? = false
    var stored: ThemeID? = .claudeDark
    var switches = 0
    for _ in 0..<2 {
      let decision = ThemeSwitchOnce.decide(themeSwitched: record, storedTheme: stored)
      if let theme = decision.setTheme {
        stored = theme
        switches += 1
      }
      record = decision.themeSwitchedAfter(record)
      stored = stored == .corc ? .auroraDark : stored  // Chase picks another theme after the switch.
    }
    XCTAssertEqual(switches, 1)
    XCTAssertEqual(stored, .auroraDark, "the second launch did not put Corc back")
    XCTAssertEqual(record, true)
  }

  func testNoRecordStaysNoRecordAfterwards() {
    let decision = ThemeSwitchOnce.decide(themeSwitched: nil, storedTheme: .system)
    XCTAssertNil(decision.themeSwitchedAfter(nil))
  }
}
