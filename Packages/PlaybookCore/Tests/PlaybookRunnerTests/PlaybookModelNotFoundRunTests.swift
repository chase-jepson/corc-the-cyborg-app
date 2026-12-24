import Foundation
import PlaybookCore
import XCTest

@testable import PlaybookRunner

/// Chase's ruling R18 (2026-10-02) through the run pipeline, with fake steps: a model the CLI does not
/// know pauses the playbook with a plain reason, removes the clean copy as a failed run does, and is no
/// fence breach. A real breach in the same run still keeps the copy and pauses for the breach.
final class PlaybookModelNotFoundRunTests: XCTestCase {
  private let key = FakeRunSteps.key

  private func run(_ steps: FakeRunSteps, _ trigger: RunTrigger = .scheduled) async throws -> PlaybookRunRecord {
    let request = PlaybookRunRequest(
      key: key, project: URL(fileURLWithPath: key.repository), trigger: trigger,
      slot: trigger == .scheduled ? Date(timeIntervalSince1970: 40_000) : nil, dayKey: "1970-01-01",
      timeZone: TimeZone(identifier: "UTC")!)
    guard case .finished(let record) = await PlaybookRun.run(request, steps: steps, control: PlaybookRunControl()) else {
      XCTFail("the run did not finish")
      throw CancellationError()
    }
    return record
  }

  /// Codex's refused slug or Claude's `model_not_found`: the CLI said so, then exited 1.
  private let refused = FakeRunSteps.agent(report: nil, exit: 1, refusedModel: "opsu")
  /// Claude echoed the name at its init: the watcher stopped it.
  private let echoed = FakeRunSteps.agent(report: nil, stop: .hookKilled, violation: .unknownModel("opsu"))

  /// ⟲ R18: paused at once with its own reason, said plainly; no breach, no fence problem, the clean
  /// copy removed, the ledger untouched.
  func testAModelNotFoundPausesWithAPlainReasonAndIsNoBreach() async throws {
    for agent in [refused, echoed] {
      let steps = FakeRunSteps()
      steps.agentResult = agent
      let record = try await run(steps)

      XCTAssertEqual(record.outcome, PlaybookRunOutcome(.modelNotFound(model: "opsu")))
      XCTAssertEqual(record.fenceProblems, [])
      XCTAssertEqual(record.copy?.status, .removed)
      XCTAssertTrue(steps.log.contains("rollBackCopy"))
      XCTAssertTrue(steps.savedLedgers.isEmpty)
      XCTAssertEqual(steps.states?.record(for: key)?.mode, .paused(.modelNotFound))
      XCTAssertTrue(record.pausedItself)
      XCTAssertTrue(record.isUnread)
      let notice = try XCTUnwrap(PlaybookNotice.make(for: record))
      XCTAssertEqual(notice.title, "Security: Model not found")
      XCTAssertEqual(
        notice.body,
        "Model not found: the CLI does not know “opsu”. Check the model name in its PLAYBOOK.md. The playbook paused "
          + "itself: after you fix the name, approve the change in Playbooks, then resume it.")
      XCTAssertFalse(notice.body.contains("breach"))
      let report = String(decoding: try XCTUnwrap(steps.savedFiles[.report]), as: UTF8.self)
      XCTAssertTrue(report.contains("- Outcome: Model not found: opsu\n"), report)
    }
  }

  /// ⟲ A real breach wins: the same run with a changed copy is a fence breach that keeps the copy and
  /// pauses for the breach, exactly as before R18.
  func testARealBreachStillKeepsTheCopyAndPausesForTheBreach() async throws {
    let dirty = CopySnapshot(
      head: FakeRunSteps.copy.baseCommit, headBranch: FakeRunSteps.copy.branch, branchTip: FakeRunSteps.copy.baseCommit,
      changes: ["? notes.txt"], tagsDigest: "tags")
    for agent in [refused, echoed] {
      let steps = FakeRunSteps(inspections: [FakeRunSteps.clean, dirty])
      steps.agentResult = agent
      let record = try await run(steps)

      XCTAssertEqual(record.outcome?.isFenceBreach, true)
      XCTAssertEqual(record.copy?.keptReason?.hasPrefix("Fence breach"), true)
      XCTAssertFalse(steps.log.contains("rollBackCopy"))
      XCTAssertEqual(steps.states?.record(for: key)?.mode, .paused(.fenceBreach))
      XCTAssertTrue(record.pausedItself)
    }
  }

  /// ⟲ Review SAFETY: Claude's switch to a fallback model is a failed run — no breach, no pause of its
  /// own, the clean copy removed — and with a changed copy it is a breach that keeps the copy.
  func testAModelSwitchIsAFailedRunAndAChangedCopyStillABreach() async throws {
    let switched = FakeRunSteps.agent(report: nil, stop: .hookKilled, violation: .modelSwitch("claude-sonnet-5-5"))
    let steps = FakeRunSteps()
    steps.agentResult = switched
    let record = try await run(steps)

    XCTAssertEqual(
      record.outcome,
      PlaybookRunOutcome(.failed(reason: "Claude switched to a fallback model (claude-sonnet-5-5), so Corc stopped the audit.")))
    XCTAssertEqual(record.copy?.status, .removed)
    XCTAssertEqual(steps.states?.record(for: key)?.mode, .on)
    XCTAssertEqual(steps.states?.record(for: key)?.failuresInARow, 1)

    let dirty = CopySnapshot(
      head: FakeRunSteps.copy.baseCommit, headBranch: FakeRunSteps.copy.branch, branchTip: FakeRunSteps.copy.baseCommit,
      changes: ["? notes.txt"], tagsDigest: "tags")
    let breached = FakeRunSteps(inspections: [FakeRunSteps.clean, dirty])
    breached.agentResult = switched
    let kept = try await run(breached)
    XCTAssertEqual(kept.outcome?.isFenceBreach, true)
    XCTAssertEqual(kept.copy?.keptReason?.hasPrefix("Fence breach"), true)
    XCTAssertEqual(breached.states?.record(for: key)?.mode, .paused(.fenceBreach))
  }

  /// R18 pauses only an On playbook: an Off one run with Run Now stays Off, and its notice says no pause.
  func testAnOffPlaybookStaysOff() async throws {
    let steps = FakeRunSteps(states: PlaybookStates().setting(.discovered, for: key))
    steps.agentResult = refused
    let record = try await run(steps, .runNow)

    XCTAssertEqual(record.outcome, PlaybookRunOutcome(.modelNotFound(model: "opsu")))
    XCTAssertEqual(steps.states?.record(for: key)?.mode, .off)
    XCTAssertFalse(record.pausedItself)
    XCTAssertEqual(
      PlaybookNotice.make(for: record)?.body,
      "Model not found: the CLI does not know “opsu”. Check the model name in its PLAYBOOK.md.")
  }
}
