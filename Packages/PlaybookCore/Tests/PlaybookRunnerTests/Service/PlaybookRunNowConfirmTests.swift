import Foundation
import PlaybookCore
import XCTest

@testable import PlaybookRunner

/// Review L4: Run Now's confirm shows the last scan, but the run reads PLAYBOOK.md again at start. An
/// edit of a spend line in between must not run unseen: the run skips, spending nothing.
@MainActor
final class PlaybookRunNowConfirmTests: XCTestCase {
  private var fixture: ServiceFixture!

  override func setUp() async throws {
    executionTimeAllowance = 60
    fixture = try ServiceFixture()
  }

  override func tearDown() async throws {
    fixture?.remove()
  }

  /// ⟲ The confirm showed opus; `model: sonnet` saved before the run starts → skipped with the reason,
  /// no CLI, no model on the record. The same confirm with the file untouched runs.
  func testAnEditAfterTheConfirmIsRefusedWithNoSpend() async throws {
    let project = try fixture.project("app", playbooks: ["a": "manual"])
    let a = fixture.key("a", in: project)
    let engine = fixture.makeEngine()
    await engine.start()

    let shownFacts = await engine.runNowFacts(for: a)
    let shown = try XCTUnwrap(shownFacts)
    XCTAssertEqual(shown.model, "opus")
    try fixture.writePlaybook("a", schedule: "manual", in: project, extra: "model: sonnet\n")
    // Each run starts a minute later: runs that start together sort by their random run ids.
    fixture.clock.set(ServiceFixture.monday7am.plus(minutes: 1))
    try await engine.runNow(a, confirmedSpendLinesHash: shown.spendLinesHash)
    await engine.waitUntilIdle()

    let refused = try XCTUnwrap(fixture.runs(a).last)
    XCTAssertEqual(refused.outcome?.result, .skipped(reason: SkipReason.changedSinceConfirmed.description))
    XCTAssertNil(refused.model, "no model was chosen, so nothing ran")
    XCTAssertTrue(fixture.notices.isEmpty, "a refused Run Now is quiet")

    await engine.scanNow()
    let currentFacts = await engine.runNowFacts(for: a)
    let current = try XCTUnwrap(currentFacts)
    XCTAssertEqual(current.model, "sonnet")
    fixture.clock.set(ServiceFixture.monday7am.plus(minutes: 2))
    try await engine.runNow(a, confirmedSpendLinesHash: current.spendLinesHash)
    await engine.waitUntilIdle()
    XCTAssertEqual(fixture.runs(a).count, 2)
    let ran = try XCTUnwrap(fixture.runs(a).last)
    XCTAssertEqual(ran.model, "sonnet")
    guard case .completed = ran.outcome?.result else { return XCTFail("\(String(describing: ran.outcome))") }
  }

  /// ⟲ QA pass 5 B8: Run Now's facts carry the playbook's time limit, so its confirm can name it.
  func testRunNowFactsCarryTheTimeLimit() async throws {
    let project = try fixture.project("app", playbooks: ["a": "manual", "b": "manual"])
    try fixture.writePlaybook("b", schedule: "manual", in: project, extra: "time-limit: 45m\n")
    let engine = fixture.makeEngine()
    await engine.start()

    let a = await engine.runNowFacts(for: fixture.key("a", in: project))
    let b = await engine.runNowFacts(for: fixture.key("b", in: project))
    XCTAssertEqual(a?.timeLimitMinutes, PlaybookTunables.defaultTimeLimitMinutes)
    XCTAssertEqual(b?.timeLimitMinutes, 45)
  }

  /// ⟲ Re-review MED-A: Turn On and Approve save the spend lines as the file wrote them, which is what
  /// lets Needs review say "its file did not change" only when it did not.
  func testTurnOnAndApproveSaveTheWrittenSpendLines() async throws {
    let project = try fixture.project("app", playbooks: ["a": "daily 08:00"])
    let a = fixture.key("a", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    let written = try PlaybookParser.parse(id: "a", text: "---\nrole: Reviewer\nschedule: daily 08:00\n---\nRead the code.\n")

    try await engine.turnOn(a)
    XCTAssertEqual(fixture.record(a)?.approvedUnresolvedSpendHash, written.unresolvedSpendLinesHash)

    try fixture.writePlaybook("a", schedule: "daily 08:00", in: project, extra: "model: sonnet\n")
    await engine.scanNow()
    XCTAssertEqual(fixture.record(a)?.mode, .needsReview)
    try await engine.approveChanges(a)
    let edited = try PlaybookParser.parse(
      id: "a", text: "---\nrole: Reviewer\nschedule: daily 08:00\nmodel: sonnet\n---\nRead the code.\n")
    XCTAssertEqual(fixture.record(a)?.approvedUnresolvedSpendHash, edited.unresolvedSpendLinesHash)
  }
}
