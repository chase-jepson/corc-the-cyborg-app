import Foundation
import XCTest

@testable import OrchestrationCore

/// The probe runs fake `codex` scripts: `--help` and `resume --help` answer like a real CLI, or not.
final class CodexCLIProbeTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-probe-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: folder)
  }

  /// A fake CLI; every run appends a line to `runs`, so tests can count probes.
  private func fakeCodex(_ body: String) throws -> String {
    let script = folder.appendingPathComponent("codex")
    let runs = folder.appendingPathComponent("runs").path
    try "#!/bin/zsh -f\necho run >> '\(runs)'\n\(body)\n".write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    return script.path
  }

  private var runCount: Int {
    let text = (try? String(contentsOf: folder.appendingPathComponent("runs"), encoding: .utf8)) ?? ""
    return text.split(separator: "\n").count
  }

  func testCurrentCLIOffersNoDaemonOnLaunchAndResume() throws {
    let codex = try fakeCodex(#"print -- "      --no-daemon\n          Run without the shared background server""#)
    XCTAssertEqual(
      CodexCLIProbe().options(executablePath: codex),
      CodexCLIOptions(launchOffersNoDaemon: true, resumeOffersNoDaemon: true))
  }

  /// L4: the flag is checked on `codex resume --help` separately.
  func testResumeHelpIsCheckedOnItsOwn() throws {
    let codex = try fakeCodex(
      #"if [[ $1 == resume ]]; then print -- "      --last"; else print -- "      --no-daemon"; fi"#)
    XCTAssertEqual(
      CodexCLIProbe().options(executablePath: codex),
      CodexCLIOptions(launchOffersNoDaemon: true, resumeOffersNoDaemon: false))
  }

  func testOldCLIOffersNothing() throws {
    let codex = try fakeCodex(#"print -- "      --no-alt-screen""#)
    XCTAssertEqual(
      CodexCLIProbe().options(executablePath: codex),
      CodexCLIOptions(launchOffersNoDaemon: false, resumeOffersNoDaemon: false))
  }

  /// M3: a wrapper whose leftover child keeps the output pipe open must not block the launch.
  func testAHungCLIIsGivenUpOnAtTheDeadline() throws {
    let codex = try fakeCodex("print -- '      --no-daemon'\nsleep 3 &\nexit 0")
    let started = Date()
    XCTAssertNil(CodexCLIProbe(timeout: 0.5).options(executablePath: codex))
    XCTAssertLessThan(Date().timeIntervalSince(started), 2)
  }

  func testAFailingCLIIsUnknown() throws {
    let codex = try fakeCodex("exit 2")
    XCTAssertNil(CodexCLIProbe().options(executablePath: codex))
  }

  /// M3: a failed probe is remembered for that binary too — not re-run on every launch.
  func testAFailedProbeIsNotRepeatedForTheSameBinary() throws {
    let codex = try fakeCodex("exit 2")
    let probe = CodexCLIProbe()
    XCTAssertNil(probe.options(executablePath: codex))
    let runsAfterFirst = runCount
    XCTAssertNil(probe.options(executablePath: codex))
    XCTAssertEqual(runCount, runsAfterFirst)
  }

  /// A failure is not the binary's answer: after `failedProbeRetryInterval` it is asked again
  /// (e.g. a slow first run right after an auto-update).
  func testAFailedProbeIsRetriedAfterTheRetryInterval() throws {
    // The same binary fails until `ready` exists — no change to the binary itself.
    let ready = folder.appendingPathComponent("ready").path
    let codex = try fakeCodex("[[ -e '\(ready)' ]] || exit 2\nprint -- '      --no-daemon'")
    let clock = TestClock(Date(timeIntervalSince1970: 2_000_000))
    let probe = CodexCLIProbe(now: { clock.now })
    XCTAssertNil(probe.options(executablePath: codex))
    FileManager.default.createFile(atPath: ready, contents: Data())
    clock.advance(CodexCLIProbe.failedProbeRetryInterval - 1)
    XCTAssertNil(probe.options(executablePath: codex))
    clock.advance(2)
    XCTAssertEqual(probe.options(executablePath: codex)?.launchOffersNoDaemon, true)
  }

  /// Codex updates itself: a changed binary is asked again.
  func testAChangedBinaryIsProbedAgain() throws {
    let codex = try fakeCodex(#"print -- "      --no-alt-screen""#)
    let probe = CodexCLIProbe()
    XCTAssertEqual(probe.options(executablePath: codex)?.launchOffersNoDaemon, false)
    _ = try fakeCodex(#"print -- "      --no-daemon""#)
    try FileManager.default.setAttributes(
      [.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: codex)
    XCTAssertEqual(probe.options(executablePath: codex)?.launchOffersNoDaemon, true)
  }
}

private final class TestClock: @unchecked Sendable {
  private let lock = NSLock()
  private var current: Date

  init(_ start: Date) { current = start }

  var now: Date { lock.withLock { current } }
  func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
}
