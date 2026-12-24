import Foundation
import XCTest

/// Review-pp4 M2: the draft outlives every project's Sessions view, but its "is the form open" state
/// must not. A project switch (⌃⌘1–9) while the New Session popover shows tears the view down with no
/// `onChange`, so the next opening returned early: a "this session only" switch leaked into the next
/// session. The app has no test target, so pin the wiring in the source.
final class NewSessionDraftWiringSourceTests: XCTestCase {
  private static let sessionsLane = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // SettingsCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // SettingsCore
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources/Sessions/SessionsLane.swift")

  /// ⟲ The Sessions view closes the draft's form when it goes away, and every showing of the popover
  /// starts from a closed form.
  func testTheSessionsViewClosesTheDraftsFormWhenItGoesAway() throws {
    let source = try String(contentsOf: Self.sessionsLane, encoding: .utf8)

    XCTAssertTrue(source.contains(".onDisappear { draft.closed() }"), "a torn-down view must close the form")
    XCTAssertTrue(
      source.contains("if isShowing {\n        // A new showing starts closed"),
      "a new showing must close a form a torn-down view left open")
  }
}
