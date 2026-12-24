import CommandOSShell
import Foundation
import PlaybookCore
import XCTest

@testable import PlaybookRunner

/// How the CLI's end becomes the run's outcome (plan §3.3; PB2a review LOW-2): the outcome from WHY
/// it ended, the breach from the watcher — never "a result arrived, so it succeeded".
final class AgentVerdictTests: XCTestCase {
  private let success = ClaudeRunResult(subtype: "success", isError: false, report: "R", deniedTools: [], turns: 1)

  private func run(
    termination: BoundedProcessTermination? = .exited(0), stop: BoundedProcessStop? = nil,
    violation: ClaudeStreamViolation? = nil, result: ClaudeRunResult?
  ) -> AgentRunResult {
    AgentRunResult(
      identity: ProcessStartIdentity(pid: 7, processGroupID: 7, startMicroseconds: 1), termination: termination,
      stop: stop, violation: violation, result: result, log: Data())
  }

  /// ⟲ A successful result after the deadline (a SIGTERM trap) is a timeout.
  func testResultAfterTheDeadlineIsATimeout() {
    let end = AgentVerdict.end(of: run(termination: .exited(0), stop: .deadline, result: success), stopReason: nil)
    XCTAssertEqual(end, .ended(PlaybookRunOutcome(.timedOut)))
  }

  /// ⟲ A result after Stop is `stopped`; after the usage stop it is `stoppedForUsage`.
  func testResultAfterAStopIsTheStop() {
    let stopped = run(termination: .exited(0), stop: .stopRequested, result: success)
    XCTAssertEqual(AgentVerdict.end(of: stopped, stopReason: .byOwner), .ended(PlaybookRunOutcome(.stopped)))
    XCTAssertEqual(AgentVerdict.end(of: stopped, stopReason: .forUsage), .ended(PlaybookRunOutcome(.stoppedForUsage)))
    let killed = run(termination: .signaled(9), stop: .killRequested, result: nil)
    XCTAssertEqual(AgentVerdict.end(of: killed, stopReason: .quit), .ended(PlaybookRunOutcome(.stopped)))
  }

  /// ⟲ A violation is a breach even when `stop` is nil (the kill raced the CLI's own exit).
  func testViolationWithoutAStopIsStillABreach() {
    let raced = run(termination: .exited(0), stop: nil, violation: .unattestedToolUse("Bash"), result: success)
    guard case .ended(let outcome) = AgentVerdict.end(of: raced, stopReason: nil) else { return XCTFail() }
    XCTAssertTrue(outcome.isFenceBreach)
    guard case .failed(let reason) = outcome.result else { return XCTFail("\(outcome)") }
    XCTAssertEqual(reason, "The agent called Bash, a tool it was not given.")
  }

  /// A first event that is not a turn (an error result) fails the run without a breach.
  func testNonTurnEventBeforeInitFailsWithoutABreach() {
    let early = run(stop: .hookKilled, violation: .eventBeforeInit("result/error_during_execution"), result: nil)
    guard case .ended(let outcome) = AgentVerdict.end(of: early, stopReason: nil) else { return XCTFail() }
    XCTAssertFalse(outcome.isFenceBreach)
  }

  func testCleanExitWithASuccessfulReportIsTheReport() {
    XCTAssertEqual(AgentVerdict.end(of: run(result: success), stopReason: nil), .report(success))
  }

  /// A stop that came while the CLI was already exiting on its own (`stop` nil) keeps its own end.
  func testOwnExitWinsOverALateStopRequest() {
    XCTAssertEqual(AgentVerdict.end(of: run(result: success), stopReason: .byOwner), .report(success))
  }

  func testMaxTurnsWithoutAReportFails() {
    let capped = ClaudeRunResult(subtype: "error_max_turns", isError: true, report: nil, deniedTools: [], turns: 300)
    XCTAssertEqual(
      AgentVerdict.end(of: run(result: capped), stopReason: nil),
      .ended(PlaybookRunOutcome(.failed(reason: "The audit ended without a report (error_max_turns)."))))
  }

  func testNonZeroExitFails() {
    XCTAssertEqual(
      AgentVerdict.end(of: run(termination: .exited(3), result: nil), stopReason: nil),
      .ended(PlaybookRunOutcome(.failed(reason: "The audit CLI exited with status 3."))))
  }

  func testNeverStartedIsAFailureOrTheStopThatPreventedIt() {
    let never = run(termination: nil, result: nil)
    XCTAssertEqual(
      AgentVerdict.end(of: never, stopReason: nil),
      .ended(PlaybookRunOutcome(.failed(reason: "The audit CLI did not start."))))
    XCTAssertEqual(AgentVerdict.end(of: never, stopReason: .forUsage), .ended(PlaybookRunOutcome(.stoppedForUsage)))
  }
}
