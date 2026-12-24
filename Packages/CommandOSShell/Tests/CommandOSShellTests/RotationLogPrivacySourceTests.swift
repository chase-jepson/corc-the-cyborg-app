import Foundation
import XCTest

/// #89 follow-ups (5) and (8): rotation's post-mortem lines go through `Logger`, safe fields `.public`, so
/// `log show` can read them. Comments are removed before anything is matched.
final class RotationLogPrivacySourceTests: XCTestCase {
  private static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root

  private static func code(_ path: String) throws -> String {
    ToolbarSourcePin.withoutComments(
      try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8))
  }

  private static var successor: String { get throws { try code("App/Sources/Orchestration/AgentLauncher+Successor.swift") } }
  private static var ownCopyLock: String { get throws { try code("App/Sources/Orchestration/AgentLauncher+OwnCopyLock.swift") } }
  private static var paneProcesses: String {
    get throws { try code("Packages/OrchestrationCore/Sources/OrchestrationCore/AgentPaneProcesses.swift") }
  }

  /// The text from `marker` to the end of its line's statement block: the next 12 lines.
  private static func lines(after marker: String, in code: String, count: Int = 12) throws -> String {
    let all = code.split(separator: "\n", omittingEmptySubsequences: false)
    let at = try XCTUnwrap(all.firstIndex { $0.contains(marker) }, "no \(marker)")
    return all[at..<min(all.count, at + count)].joined(separator: "\n")
  }

  /// ⟲ No rotation site keeps `NSLog` (its text prints as `<private>` in `log show`).
  func testNoRotationSiteUsesNSLog() throws {
    for (name, text) in [("successor", try Self.successor), ("ownCopyLock", try Self.ownCopyLock), ("paneProcesses", try Self.paneProcesses)] {
      XCTAssertFalse(text.contains("NSLog"), "\(name) still uses NSLog")
    }
  }

  /// ⟲ Retire's "left the old CLI running" line and the close wait's line mark the git names and pids `.public`.
  func testRetireAndCloseWaitLinesAreReadable() throws {
    let retire = try Self.lines(after: "retire left the old CLI", in: try Self.successor, count: 3)
    XCTAssertTrue(retire.contains("\\(gits, privacy: .public)"), retire)
    XCTAssertTrue(retire.contains("agent, privacy: .private"), "the agent id stays private")
    let wait = try Self.paneProcesses
    XCTAssertTrue(wait.contains("Logger(subsystem: \"dev.commandos.app\", category: \"rotation\")"))
    XCTAssertTrue(wait.contains("\\($0, privacy: .public)"))
  }

  /// ⟲ `discard(_:sparing:)` logs what it ended and spared; paths, errors and argv stay out.
  func testDiscardLogsWhatItEndedAndSpared() throws {
    let discard = try Self.lines(after: "public func discard(_ paneID: UUID, sparing:", in: try Self.successor, count: 20)
    XCTAssertTrue(discard.contains("rotationLog.notice("), discard)
    XCTAssertTrue(discard.contains("\\(isGone, privacy: .public)"))
    XCTAssertTrue(discard.contains("\\(sparing.count, privacy: .public)"))
  }

  /// ⟲ The Own-copy closure logs through `Logger`, private (core's text can carry git error text).
  func testOwnCopyLockLogClosureUsesLogger() throws {
    XCTAssertTrue(try Self.ownCopyLock.contains("log: { AgentLauncher.rotationLog.error(\"\\($0, privacy: .private)\") })"))
  }
}
