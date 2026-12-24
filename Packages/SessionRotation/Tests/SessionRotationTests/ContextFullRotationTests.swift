import AgentStateCore
import Foundation
import XCTest
@testable import SessionRotation

/// S3 #10, fold B, I30 — a full context: no write into the pane, the CommandOS-built handoff on the same
/// account and model, through the arbiter; it always asks first, on every Rotation setting, and starts only
/// at the owner's Start Fresh Session (PF17, Chase's Q115 of 2026-10-12); and the crossings.
final class ContextFullRotationTests: XCTestCase {
  private let transcript = HandoffBuilderInput(entries: [
    TranscriptEntry(kind: .userPrompt, text: "Port the parser"),
    TranscriptEntry(kind: .assistantReply, text: "Half the parser is ported.", model: "claude-opus"),
    TranscriptEntry(kind: .assistantReply, text: "Prompt is too long", isAPIErrorMessage: true, model: "<synthetic>"),
  ])

  private func fixture() async throws -> RotationFixture {
    try await RotationFixture.make(collected: transcript)
  }

  func testAFullContextRotatesFromTheBuiltHandoffOnTheSameAccountAndModel() async throws {
    let fixture = try await fixture()
    await fixture.coordinator.observe(fixture.observation(input: .contextExhausted))
    await fixture.coordinator.observe(fixture.observation(input: .contextExhausted, owner: .startFreshSession))
    let status = await fixture.coordinator.waitForRun()
    XCTAssertEqual(status.phase, .rotated)
    let launch = try await unwrap(await fixture.launcher.requests.first)
    XCTAssertEqual(launch.target, RotationTarget(account: RotationFixture.account, model: RotationFixture.model))
    let saved = try await unwrap(await fixture.archive.handoffs.first)
    XCTAssertTrue(saved.hasPrefix(CommandOSHandoffBuilder.label))
    XCTAssertTrue(saved.contains("Half the parser is ported."))
    XCTAssertFalse(saved.contains("Prompt is too long"))
    let intoPredecessor = await fixture.control.writes.filter { $0.1 == fixture.first }
    XCTAssertTrue(intoPredecessor.isEmpty, "nothing is typed into a full context (I30)")
    let reasonRecorded = await fixture.log.contains("journal:phase.reason.contextFull")
    XCTAssertTrue(reasonRecorded)
    // The owner's click, never an automatic start: the hourly cap does not count it.
    await expectEqual(await fixture.coordinator.guards.automaticStarts.count, 0)
  }

  /// ⟲ Q115: on Automatic, a full context waits at the banner — however long — and types nothing, launches nothing.
  func testOnAutomaticAFullContextWaitsForStartFreshSession() async throws {
    let fixture = try await fixture()
    let automatic = RotationTrigger(minimumNotice: 120, mode: .automatic)
    let asked = await fixture.coordinator.observe(fixture.observation(input: .contextExhausted, settings: automatic))
    XCTAssertEqual(asked.phase, .pending)
    XCTAssertEqual(asked.wait, .askFirst)
    XCTAssertTrue(asked.isContextFull)
    fixture.clock.advance(by: 3600)
    let later = await fixture.coordinator.observe(fixture.observation(input: .contextExhausted, settings: automatic))
    XCTAssertEqual(later.phase, .pending)
    XCTAssertEqual(later.wait, .askFirst)
    await fixture.coordinator.waitForRun()
    let launches = await fixture.launcher.requests.count
    XCTAssertEqual(launches, 0, "nothing starts on its own")
    let writes = await fixture.control.writes.count
    XCTAssertEqual(writes, 0)
  }

  func testAFullContextGoesThroughTheArbiter() async throws {
    let fixture = try await fixture()
    guard case .granted(let delivery) = await fixture.arbiter.acquire(.delivery) else { return XCTFail("expected grant") }
    let waiting = await fixture.coordinator.observe(fixture.observation(input: .contextExhausted, owner: .startFreshSession))
    XCTAssertEqual(waiting.wait, .otherAutomation(.busy(.delivery)))
    XCTAssertTrue(waiting.isContextFull)
    await fixture.arbiter.release(delivery)
    await fixture.coordinator.observe(fixture.observation(input: .contextExhausted))
    let status = await fixture.coordinator.waitForRun()
    XCTAssertEqual(status.phase, .rotated)
  }

  func testAskFirstOffersStartFreshSessionInsteadOfRotating() async throws {  // PF17
    let fixture = try await fixture()
    let askFirst = RotationTrigger(minimumNotice: 0, mode: .askFirst)
    let offered = await fixture.coordinator.observe(fixture.observation(input: .contextExhausted, settings: askFirst))
    XCTAssertEqual(offered.phase, .pending)
    XCTAssertEqual(offered.wait, .askFirst)
    XCTAssertTrue(offered.isContextFull)
    let launches = await fixture.launcher.requests.count
    XCTAssertEqual(launches, 0)

    await fixture.coordinator.observe(fixture.observation(input: .contextExhausted, owner: .startFreshSession, settings: askFirst))
    let status = await fixture.coordinator.waitForRun()
    XCTAssertEqual(status.phase, .rotated)
    let saved = try await unwrap(await fixture.archive.handoffs.first)
    XCTAssertTrue(saved.hasPrefix(CommandOSHandoffBuilder.label))
  }

  /// ⟲ Q115: on Automatic too, a handoff request that hits "Prompt is too long" builds nothing and launches
  /// nothing: it rolls back, and the full context asks for Start Fresh Session.
  func testOnAutomaticAPromptTooLongRequestRollsBackAndAsks() async throws {
    let fixture = try await fixture()
    fixture.turnEnds.setHandoff(.failure(.contextFull))
    let status = await fixture.rotateFully()
    XCTAssertEqual(status.lastRollback, .contextFull)
    let requests = await fixture.control.writes.filter { $0.1 == fixture.first }.count
    XCTAssertEqual(requests, 1)  // the one request; nothing after it failed
    let launches = await fixture.launcher.requests.count
    XCTAssertEqual(launches, 0)
    let saved = await fixture.archive.handoffs.count
    XCTAssertEqual(saved, 0, "no handoff is built before the owner asks")
    let asked = await fixture.coordinator.observe(fixture.observation(input: .contextExhausted))
    XCTAssertEqual(asked.wait, .askFirst)
    XCTAssertTrue(asked.isContextFull)
  }

  func testWithAskFirstAPromptTooLongRequestRollsBackAndOffersStartFresh() async throws {
    let fixture = try await fixture()
    let askFirst = RotationTrigger(minimumNotice: 0, mode: .askFirst)
    fixture.turnEnds.setHandoff(.failure(.contextFull))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, owner: .rotateNow, settings: askFirst))
    let stopped = await fixture.coordinator.waitForRun()
    XCTAssertEqual(stopped.lastRollback, .contextFull)
    let launches = await fixture.launcher.requests.count
    XCTAssertEqual(launches, 0)
    let offered = await fixture.coordinator.observe(fixture.observation(input: .contextExhausted, settings: askFirst))
    XCTAssertTrue(offered.isContextFull)
    XCTAssertEqual(offered.wait, .askFirst)
  }

  func testAnExactOverWindowReadingSkipsTheHandoffRequest() async throws {  // 1M → 200K drop
    let fixture = try await fixture()
    let full = RotationReading(
      generation: .first, fraction: 1.2, usedTokens: 240_000, windowTokens: 200_000, confidence: .exact,
      source: .statusLine, isAfterLastTurnEnd: true)
    await fixture.coordinator.observe(fixture.observation(owner: .startFreshSession, reading: full))
    let status = await fixture.coordinator.waitForRun()
    XCTAssertEqual(status.phase, .rotated)
    let intoPredecessor = await fixture.control.writes.filter { $0.1 == fixture.first }.count
    XCTAssertEqual(intoPredecessor, 0)
  }

  func testAStaleOverWindowReadingRequestsAHandoffAsANormalForcedRotation() async throws {
    let fixture = try await fixture()
    let stale = RotationReading(
      generation: .first, fraction: 1.2, usedTokens: 240_000, windowTokens: 200_000, confidence: .stale,
      source: .statusLine, isAfterLastTurnEnd: true)
    let estimated = RotationReading(
      generation: .first, fraction: 1.2, usedTokens: 240_000, windowTokens: 200_000, confidence: .estimated,
      source: .compaction, isAfterLastTurnEnd: true)
    await expectEqual(await fixture.coordinator.observe(fixture.observation(reading: stale)).phase, .nominal)
    await fixture.coordinator.observe(fixture.observation(reading: estimated))
    await fixture.coordinator.waitForRun()
    let request = try await unwrap(await fixture.log.index(of: "write#1"))
    let launch = try await unwrap(await fixture.log.index(of: "launch#2"))
    XCTAssertLessThan(request, launch)  // asked the agent first
    let saved = try await unwrap(await fixture.archive.handoffs.first)
    XCTAssertFalse(saved.hasPrefix(CommandOSHandoffBuilder.label))
  }

  func testARolledBackBuiltRotationKeepsTheDeadPaneWithABanner() async throws {
    let fixture = try await fixture()
    fixture.turnEnds.setFirst(.reply("Hello"))
    await fixture.coordinator.observe(fixture.observation(input: .contextExhausted, owner: .startFreshSession))
    let status = await fixture.coordinator.waitForRun()
    XCTAssertEqual(status.phase, .rolledBack)
    XCTAssertTrue(status.isContextFull)
    XCTAssertEqual(status.lastRollback, .successorNotConfirmed)
    let predecessorEnded = await fixture.log.contains("end#1")
    XCTAssertFalse(predecessorEnded)
    try await expectEqual(try await fixture.lineage().activeGeneration, .first)
  }
}
