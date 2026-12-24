import AgentStateCore
import Foundation
import XCTest
@testable import SessionRotation

/// S3 #7, I8, A23, Review Focus 3 — launch recovery from the journal.
final class RotationRecoveryTests: XCTestCase {
  func testAQuitBeforeCutoverIsRolledBackAndTheSuccessorEnded() async throws {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setFirst(.waitForRelease)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    await expectTrue(await fixture.turnEnds.entered.wait())  // the app "quits" here, mid-awaitingReady

    let control = FakeControl(log: EventLog())
    let outcome = await RotationRecovery(store: fixture.store, control: control, clock: fixture.clock).recover()
    guard case .recovered(let agent) = outcome else { return XCTFail("expected recovered, got \(outcome)") }
    XCTAssertTrue(agent.rolledBackRotation)
    XCTAssertEqual(agent.active?.generation, .first)
    XCTAssertEqual(agent.active?.conversation, ConversationID("conv-1"))
    XCTAssertEqual(agent.ended, [fixture.second.generation])
    let ended = await control.endedProcesses
    XCTAssertEqual(ended, [AgentProcessIdentity(pid: 1_002, startMicroseconds: 2)])
    XCTAssertNil(agent.lineage.rotation)

    await fixture.coordinator.interrupt(.cancelled)  // end the abandoned run
  }

  func testAPredecessorThatWillNotEndStaysForTheNextLaunch() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.setEndsSucceed(false)
    await fixture.rotateFully()
    let control = FakeControl(log: EventLog())
    await control.setEndsSucceed(false)
    let outcome = await RotationRecovery(store: fixture.store, control: control, clock: fixture.clock).recover()
    guard case .recovered(let agent) = outcome else { return XCTFail("expected recovered") }
    XCTAssertEqual(agent.stillRunning, [.first])
    XCTAssertEqual(agent.ended, [])
    XCTAssertEqual(agent.lineage.awaitingRetirement.map(\.generation), [.first])
  }

  func testAFinishedRotationNeedsNoRecovery() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.rotateFully()
    let control = FakeControl(log: EventLog())
    guard case .recovered(let agent) = await RotationRecovery(store: fixture.store, control: control).recover() else {
      return XCTFail("expected recovered")
    }
    XCTAssertFalse(agent.rolledBackRotation)
    XCTAssertEqual(agent.ended, [])
    XCTAssertEqual(agent.active?.conversation, ConversationID("conv-2"))
    let ended = await control.endedProcesses
    XCTAssertEqual(ended, [])
  }

  func testAMissingJournalTurnsAutomationOffAndKeepsTheAgent() async {
    let store = LineageStore(journal: InMemoryEventJournal())
    let outcome = await RotationRecovery(store: store, control: FakeControl(log: EventLog())).recover(expectingHistory: true)
    XCTAssertEqual(outcome, .automationOff(.missing))
    let fresh = await RotationRecovery(store: store, control: FakeControl(log: EventLog())).recover()
    XCTAssertEqual(fresh, .fresh)
  }

  func testACorruptJournalTurnsAutomationOff() async throws {
    let journal = InMemoryEventJournal()
    try await journal.append(stream: .lineage, expectedRevision: 0, commandID: UUID(), events: [Data("{\"v\":1}".utf8)])
    let outcome = await RotationRecovery(store: LineageStore(journal: journal), control: FakeControl(log: EventLog())).recover()
    guard case .automationOff(let problem) = outcome else { return XCTFail("expected automation off") }
    XCTAssertTrue(problem.description.contains("automation is off"))
  }

  // MARK: lane-docs6 — an error that is neither the journal's nor the lineage fold's

  /// ⟲ An error with no words of its own is said plainly, never by its case name (as RotationRun's, f3a).
  func testAnErrorWithNoWordsIsSaidPlainly() async throws {
    let problem = try await recoveryProblem(throwing: StrangeError.writeRefused)
    XCTAssertEqual(problem, .other(RotationRecovery.unknownError))
    XCTAssertEqual(
      problem.description,
      "Corc can't read this agent's history (an error Corc can't describe). The agent stays, but automation is off for it.")
  }

  /// ⟲ An error's own words go inside the sentence's parenthesis, without their last period.
  func testAnErrorsOwnWordsAreKept() async throws {
    let worded = try await recoveryProblem(throwing: WordedError())
    XCTAssertEqual(worded, .other("The disk is full"))
    let system = try await recoveryProblem(throwing: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)))
    XCTAssertFalse(system.description.contains("Error Domain"), system.description)
    XCTAssertFalse(system.description.contains(".)"), system.description)
  }

  /// Launch recovery of an agent the app "quit" in mid-awaitingReady, over a journal whose appends throw
  /// `error`: the problem it turns automation off with.
  private func recoveryProblem(throwing error: any Error & Sendable) async throws -> LineageProblem {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setFirst(.waitForRelease)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    await expectTrue(await fixture.turnEnds.entered.wait())
    let store = LineageStore(journal: ThrowingAppendJournal(inner: fixture.journal, error: error))
    let outcome = await RotationRecovery(store: store, control: FakeControl(log: EventLog()), clock: fixture.clock).recover()
    await fixture.coordinator.interrupt(.cancelled)  // end the abandoned run
    guard case .automationOff(let problem) = outcome else {
      XCTFail("expected automation off, got \(outcome)")
      return .missing
    }
    return problem
  }
}

private enum StrangeError: Error {
  case writeRefused
}

private struct WordedError: LocalizedError {
  var errorDescription: String? { "The disk is full." }
}

/// Reads through to `inner`; every append throws `error`.
private struct ThrowingAppendJournal: EventJournal {
  let inner: any EventJournal
  let error: any Error & Sendable

  func append(stream: JournalStream, expectedRevision: UInt64, commandID: UUID, events: [Data]) async throws
    -> ClosedRange<UInt64>
  {
    throw error
  }

  func read(stream: JournalStream, after revision: UInt64) async throws -> [EventRecord] {
    try await inner.read(stream: stream, after: revision)
  }

  func head(of stream: JournalStream) async throws -> UInt64 { try await inner.head(of: stream) }
}
