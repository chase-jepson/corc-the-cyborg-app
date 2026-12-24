import Foundation
import XCTest

@testable import MessagingPrototype

/// Sub-task 5c (offline): the A1-1 managed-hook template is DECISION-NEUTRAL fail-open, and the drop
/// parser is tolerant of malformed records. Both are proven by RUNNING the real script (executable
/// probe, not reasoning) — the #1 recurring finding class is unverified OS/CLI-behavior claims.
final class HookScriptTests: XCTestCase {
  private func scriptPath() -> String {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Fixtures/hooks/commandos-boundary-hook.sh").path
  }

  /// Runs the hook script with a fake hook payload on stdin and a scratch drop file. Returns the exit
  /// code, captured stdout, captured stderr, and the drop-file contents.
  private func runHook(
    event: String, session: String
  ) throws -> (code: Int32, stdout: String, stderr: String, drop: String) {
    let dropURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("hook-drop-\(UUID().uuidString).tsv")
    addTeardownBlock { try? FileManager.default.removeItem(at: dropURL) }
    FileManager.default.createFile(atPath: dropURL.path, contents: Data())

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [scriptPath()]
    process.environment = ["COMMANDOS_HOOK_DROP": dropURL.path, "PATH": "/usr/bin:/bin"]

    let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = stderr
    try process.run()
    let payload = "{\"hook_event_name\":\"\(event)\",\"session_id\":\"\(session)\",\"cwd\":\"/x\"}"
    stdin.fileHandleForWriting.write(Data(payload.utf8))
    stdin.fileHandleForWriting.closeFile()
    let outData = stdout.fileHandleForReading.readDataToEndOfFile()
    let errData = stderr.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()

    let drop = (try? String(contentsOf: dropURL, encoding: .utf8)) ?? ""
    return (
      process.terminationStatus,
      String(data: outData, encoding: .utf8) ?? "",
      String(data: errData, encoding: .utf8) ?? "",
      drop)
  }

  // MARK: - Mutation 11: the seeded hook script is decision-neutral fail-open.

  func testHookScriptIsDecisionNeutralFailOpen() throws {
    let result = try runHook(event: "Stop", session: "sess-42")

    // Decision-neutral: exit 0, and NOTHING on stdout/stderr (a non-zero exit or stray output can alter
    // Stop behavior and corrupt every boundary observation).
    XCTAssertEqual(result.code, 0, "the hook must exit 0 unconditionally (decision-neutral)")
    XCTAssertEqual(result.stdout, "", "the hook must write nothing to stdout")
    XCTAssertEqual(result.stderr, "", "the hook must write nothing to stderr")

    // It DID record the boundary signal to the drop file (append-only side channel).
    let signals = HookDropParser.parse(result.drop)
    XCTAssertEqual(signals.count, 1)
    XCTAssertEqual(signals.first?.event, .stop)
    XCTAssertEqual(signals.first?.sessionID, "sess-42")
  }

  // MARK: - A malformed drop record degrades gracefully (fail-open) — the parser never crashes.

  func testHookDropParserSkipsMalformedRecordsAndKeepsValidOnes() {
    let text = [
      "Stop\tsess-1\t2026-08-21T10:00:00Z",  // valid
      "garbage line with no tabs",  // malformed → skipped
      "NotAnEvent\tsess-2\t2026-08-21T10:00:01Z",  // unknown event → skipped
      "Stop\t\t2026-08-21T10:00:02Z",  // empty session → skipped
      "SessionStart\tsess-3\tnot-a-date",  // bad timestamp → skipped
      "SessionStart\tsess-4\t2026-08-21T10:00:03Z",  // valid
    ].joined(separator: "\n")

    let signals = HookDropParser.parse(text)
    XCTAssertEqual(signals.count, 2, "malformed records are skipped, valid ones kept — never a crash")
    XCTAssertEqual(signals.map(\.sessionID), ["sess-1", "sess-4"])
  }
}
