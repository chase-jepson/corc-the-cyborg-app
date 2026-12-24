import Foundation
import XCTest

/// review-pp5 LOW-B: the App has no test target, so pin that `UsageStore` hands CommandOS becoming
/// active to the wake gate (`SignInWakeGate.appDidBecomeActive`, whose tests cover the rule) — a
/// fallback for an unlock path that never posts the unlock notification. A pin of the source text
/// only; line comments are removed first. Whether macOS posts each notification is headed-only.
final class SignInWakeWiringSourceTests: XCTestCase {
  private static let usageStore = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // UsageCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // UsageCore
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources/Usage/UsageStore.swift")

  private func code() throws -> String {
    try String(contentsOf: Self.usageStore, encoding: .utf8)
      .components(separatedBy: "\n")
      .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
      .joined(separator: "\n")
  }

  /// ⟲ Becoming active asks the gate, with the screen's lock state, and checks only when it says so;
  /// `stop()` stops listening.
  func testBecomingActiveReleasesAWaitingWakeCheck() throws {
    let code = try code()
    XCTAssertTrue(
      code.contains(
        "activeObserver = NotificationCenter.default.addObserver(\n"
          + "      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main"))
    XCTAssertTrue(
      code.contains(
        "guard let self, self.wakeGate.appDidBecomeActive(isScreenLocked: Self.isScreenLocked()) else { return }\n"
          + "        self.checkSignIn()"))
    XCTAssertTrue(code.contains("if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }"))
  }
}
