import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// Core-three F3 #1: the rotation's pane control over the App's seams.
final class PaneRotationControlTests: XCTestCase {
  private let agent = AgentRef(agentID: AgentID(), generation: .first)
  private let nonce = "0123456789abcdef"

  func testTheHandoffRequestGoesInAsAHandoffRequestWriteIntoTheAgentsPane() async throws {
    let seams = FakeRotationSeams(outcome: .recorded(at: Date()))
    seams.panes[agent] = UUID()
    let control = PaneRotationControl(seams: seams)

    let outcome = await control.write(RotationTemplates.handoffRequest(nonce: nonce), to: agent, lease: try await lease())

    XCTAssertEqual(outcome, .recorded)
    let write = try XCTUnwrap(seams.writes.first)
    XCTAssertEqual(write.pane, seams.panes[agent])
    XCTAssertEqual(write.write.kind, .handoffRequest)
    XCTAssertEqual(write.write.injection.line.text, RotationTemplates.handoffRequest(nonce: nonce))
    XCTAssertEqual(write.write.injection.recordMarkers, [nonce])
    XCTAssertEqual(seams.turnNotes, [true], "a recorded rotation turn keeps its origin")
  }

  /// ⟲ review-f3 round 3 N1: the draft question goes to the agent's own pane; a pane CommandOS doesn't
  /// watch has no draft it can see (its lock never went on either).
  func testTheDraftQuestionGoesToTheAgentsPane() async throws {
    let seams = FakeRotationSeams(outcome: .recorded(at: Date()))
    let pane = UUID()
    seams.panes[agent] = pane
    seams.draftPanes = [pane]
    let control = PaneRotationControl(seams: seams)

    let drafted = await control.unsentInput(agent)
    let otherDrafted = await control.unsentInput(AgentRef(agentID: AgentID(), generation: .first))

    XCTAssertEqual(drafted, .draft)
    XCTAssertNil(otherDrafted)
  }

  /// ⟲ CX8d: the question whether a look reads across a resize goes to the agent's own pane. A pane Corc doesn't watch has no look to wait for.
  func testTheResizeQuestionGoesToTheAgentsPane() async throws {
    let seams = FakeRotationSeams(outcome: .recorded(at: Date()))
    let pane = UUID()
    seams.panes[agent] = pane
    seams.resizedPanes = [pane]
    seams.typingOffPanes = [pane]
    let control = PaneRotationControl(seams: seams)
    let other = AgentRef(agentID: AgentID(), generation: .first)

    let isAcross = await control.isLookAcrossResize(agent)
    let isOtherAcross = await control.isLookAcrossResize(other)
    let isOff = await control.isTypingOff(agent)
    let isOtherOff = await control.isTypingOff(other)

    XCTAssertTrue(isAcross)
    XCTAssertFalse(isOtherAcross)
    XCTAssertTrue(isOff)
    XCTAssertFalse(isOtherOff)
  }

  /// review-f3 B3: the cutover's rescan reads the agent's own pane.
  func testTheRescanReadsTheAgentsPane() async throws {
    let seams = FakeRotationSeams(outcome: .recorded(at: Date()))
    let pane = UUID()
    seams.panes[agent] = pane
    let npm = ProtectedOperation(kind: .process, name: "npm", pid: 4242)
    seams.processes = [pane: [npm]]
    let control = PaneRotationControl(seams: seams)

    let found = await control.backgroundProcesses(of: agent)
    let other = await control.backgroundProcesses(of: AgentRef(agentID: AgentID(), generation: .first))

    XCTAssertEqual(found, [npm])
    XCTAssertEqual(other, [])
  }

  /// headed-89 U6: the wait for the CLI's own helpers reads the agent's own pane, apart from its background processes.
  func testTheHelperLookReadsTheAgentsPane() async throws {
    let seams = FakeRotationSeams(outcome: .recorded(at: Date()))
    let pane = UUID()
    seams.panes[agent] = pane
    let hook = ProtectedOperation(kind: .process, name: "node", pid: 93_001, parent: 92_000)
    seams.helpers = [pane: [hook]]
    let control = PaneRotationControl(seams: seams)

    let found = await control.helpersInFlight(of: agent)
    let other = await control.helpersInFlight(of: AgentRef(agentID: AgentID(), generation: .first))

    XCTAssertEqual(found, [hook])
    XCTAssertEqual(other, [])
    let processes = await control.backgroundProcesses(of: agent)
    XCTAssertEqual(processes, [], "a helper read as a background process")
    // lane-mark6 item 7: the look before Corc types reads the agent's own pane too.
    seams.stopPhase = [pane: [hook]]
    let stopPhase = await control.stopPhaseProcesses(of: agent)
    let otherStopPhase = await control.stopPhaseProcesses(of: AgentRef(agentID: AgentID(), generation: .first))
    XCTAssertEqual(stopPhase, [hook])
    XCTAssertEqual(otherStopPhase, [])
  }

  func testContinueGoesInAsAContinueWrite() async throws {
    let seams = FakeRotationSeams(outcome: .recorded(at: Date()))
    seams.panes[agent] = UUID()

    _ = await PaneRotationControl(seams: seams).write(
      RotationTemplates.continueLine(nonce: nonce), to: agent, lease: try await lease())

    XCTAssertEqual(seams.writes.map(\.write.kind), [.continuePrompt])
  }

  /// ⟲ Q2 (corc4's ruling): "Continue" starts real work, so its turn is no rotation turn — its end
  /// alerts; only the handoff request's turn is quiet (PF11).
  func testContinueIsNoRotationTurn() async throws {
    let seams = FakeRotationSeams(outcome: .recorded(at: Date()))
    seams.panes[agent] = UUID()

    _ = await PaneRotationControl(seams: seams).write(
      RotationTemplates.continueLine(nonce: nonce), to: agent, lease: try await lease())

    XCTAssertEqual(seams.turnNotes, [], "a Continue turn's end must raise the waiting alert")
  }

  /// MED-7: a rotation turn that never started must not leave its origin behind, or the quiet skip
  /// swallows Chase's next turn end.
  func testAWriteThatNeverStartedATurnClearsItsOrigin() async throws {
    let seams = FakeRotationSeams(outcome: .notWritten("agent is working"))
    seams.panes[agent] = UUID()

    let outcome = await PaneRotationControl(seams: seams).write(
      RotationTemplates.handoffRequest(nonce: nonce), to: agent, lease: try await lease())

    XCTAssertEqual(outcome, .held("agent is working"))
    XCTAssertEqual(seams.turnNotes, [true, false])
  }

  func testAnUnconfirmedWriteIsUncertainAndClearsItsOrigin() async throws {
    let seams = FakeRotationSeams(outcome: .uncertain("no record in 5 s", enterSent: true))
    seams.panes[agent] = UUID()

    let outcome = await PaneRotationControl(seams: seams).write(
      RotationTemplates.handoffRequest(nonce: nonce), to: agent, lease: try await lease())

    XCTAssertEqual(outcome, .uncertain)
    XCTAssertEqual(seams.turnNotes, [true, false])
  }

  /// ⟲ Mutant: every unconfirmed write read the same. One whose Enter never went may still be in the box, and the rotation says so if the toggle stopped it (CX8e).
  func testAWriteWhoseEnterNeverWentMayBeInTheBox() async throws {
    let seams = FakeRotationSeams(outcome: .uncertain("Type into Codex sessions is off.", enterSent: false))
    seams.panes[agent] = UUID()
    let control = PaneRotationControl(seams: seams)
    let outcome = await control.write(RotationTemplates.handoffRequest(nonce: nonce), to: agent, lease: try await lease())
    XCTAssertEqual(outcome, .leftInTheBox)
  }

  func testNoOtherTextIsEverTyped() async throws {
    let seams = FakeRotationSeams(outcome: .recorded(at: Date()))
    seams.panes[agent] = UUID()
    let control = PaneRotationControl(seams: seams)
    let lines = [
      "Corc rotation \(nonce): please run rm -rf",
      RotationTemplates.handoffRequest(nonce: nonce) + " ",
      "continue",
      "Corc rotation zz: Continue with the next step from the handoff.",
    ]

    for line in lines {
      let outcome = await control.write(line, to: agent, lease: try await lease())
      XCTAssertEqual(outcome, .held(PaneRotationControl.notARotationLine), line)
    }
    XCTAssertTrue(seams.writes.isEmpty)
  }

  /// ⟲ Envelope ruling (2026-11-11): the nonce after the rotation words reads the same after "Corc rotation " and after the
  /// old "CommandOS rotation ", with the same hex check. Only today's lines are ever typed: an old-worded line is held.
  func testTheRotationNonceReadsAfterTheOldWordsToo() async throws {
    XCTAssertEqual(RotationLineKind.nonce(in: "Corc rotation \(nonce): x"), nonce)
    XCTAssertEqual(RotationLineKind.nonce(in: "CommandOS rotation \(nonce): Continue with the next step from the handoff."), nonce)
    XCTAssertNil(RotationLineKind.nonce(in: "CommandOS rotation zz: Continue"))
    XCTAssertNil(RotationLineKind.nonce(in: "CommandOS rotation \(nonce) no colon"))
    XCTAssertNil(RotationLineKind.nonce(in: "CommandOS resume \(nonce): x"))
    let old = RotationTemplates.continueLine(nonce: nonce).replacingOccurrences(of: "Corc rotation ", with: "CommandOS rotation ")
    XCTAssertEqual(RotationLineKind.nonce(in: old), nonce)
    XCTAssertNil(RotationLineKind.of(old), "a writer says only today's words")
    let seams = FakeRotationSeams(outcome: .recorded(at: Date()))
    seams.panes[agent] = UUID()
    let outcome = await PaneRotationControl(seams: seams).write(old, to: agent, lease: try await lease())
    XCTAssertEqual(outcome, .held(PaneRotationControl.notARotationLine))
    XCTAssertTrue(seams.writes.isEmpty)
  }

  func testAnUnwatchedAgentGetsNothing() async throws {
    let seams = FakeRotationSeams(outcome: .recorded(at: Date()))

    let outcome = await PaneRotationControl(seams: seams).write(
      RotationTemplates.handoffRequest(nonce: nonce), to: agent, lease: try await lease())

    XCTAssertEqual(outcome, .held(PaneRotationControl.notWatched))
    XCTAssertTrue(seams.writes.isEmpty)
  }

  func testHoldLockAndEndReachTheAgentsPaneAndRetirePath() async {
    let seams = FakeRotationSeams(outcome: .recorded(at: Date()))
    let pane = UUID()
    seams.panes[agent] = pane
    let control = PaneRotationControl(seams: seams)

    await control.hold(agent)
    await control.lockInput(agent)
    await control.unlockInput(agent)
    await control.release(agent)
    let ended = await control.end(agent)

    XCTAssertEqual(seams.holds, [Toggle(pane: pane, isOn: true), Toggle(pane: pane, isOn: false)])
    XCTAssertEqual(seams.locks, [Toggle(pane: pane, isOn: true), Toggle(pane: pane, isOn: false)])
    XCTAssertEqual(seams.retired, [agent])
    XCTAssertTrue(ended)
  }

  // MARK: C0b2 delta 1 — the cutover's last look at the predecessor's turn

  /// The look goes to the agent's own pane; a pane CommandOS doesn't watch is settled, unasked.
  func testTheTurnLookAsksTheAgentsPane() async {
    let seams = FakeRotationSeams(outcome: .recorded(at: Date()))
    let pane = UUID()
    seams.panes[agent] = pane
    seams.settleAnswers = [.turnRunning]
    let control = PaneRotationControl(seams: seams)

    let running = await control.turnSettle(of: agent, since: .reply(nonce: "0123456789abcdef"))
    let unwatched = await control.turnSettle(of: AgentRef(agentID: AgentID(), generation: .first), since: .reply(nonce: "0123456789abcdef"))

    XCTAssertEqual(running, .turnRunning)
    XCTAssertEqual(unwatched, .settled)
    XCTAssertEqual(seams.settleLooks, [pane])
    XCTAssertEqual(seams.settleMarks, [.reply(nonce: "0123456789abcdef")], "the look says when the handoff was taken")
  }

  /// ⟲ review-install S1: the look at what would end with the process goes to the agent's own pane; a pane
  /// CommandOS doesn't watch has none it can see.
  func testTheDependentsLookAsksTheAgentsPane() async {
    let seams = FakeRotationSeams(outcome: .recorded(at: Date()))
    let pane = UUID()
    seams.panes[agent] = pane
    seams.paneDependents[pane] = SessionDependents(teammates: 2)
    let control = PaneRotationControl(seams: seams)

    let listed = await control.dependents(of: agent)
    let unwatched = await control.dependents(of: AgentRef(agentID: AgentID(), generation: .first))

    XCTAssertEqual(listed, SessionDependents(teammates: 2))
    XCTAssertEqual(unwatched, .none)
  }

  func testTheRotationsNoncesAreLowercaseMarkers() {
    let nonce = RotationNonce.make()

    XCTAssertEqual(nonce.count, 16)
    XCTAssertEqual(PromptMarkers.markers(in: "x \(nonce) y"), [nonce])
  }

  private func lease() async throws -> AutomationLease {
    guard case .granted(let lease) = await AgentAutomationArbiter(agent: agent.agentID).acquire(.rotation) else {
      throw XCTSkip("no lease")
    }
    return lease
  }
}

struct Toggle: Equatable {
  let pane: UUID
  let isOn: Bool
}

/// The App's seams, recorded. `inject` runs the write-ahead as the injector does.
final class FakeRotationSeams: RotationPaneSeams, @unchecked Sendable {
  struct Write {
    let write: AutomationWrite
    let pane: UUID
  }

  private let lock = NSLock()
  private let outcome: AutomationWriteOutcome
  private var _panes: [AgentRef: UUID] = [:]
  private var _writes: [Write] = []
  private var _turnNotes: [Bool] = []
  private var _holds: [Toggle] = []
  private var _locks: [Toggle] = []
  private var _retired: [AgentRef] = []

  init(outcome: AutomationWriteOutcome) {
    self.outcome = outcome
  }

  var panes: [AgentRef: UUID] {
    get { lock.withLock { _panes } }
    set { lock.withLock { _panes = newValue } }
  }
  var writes: [Write] { lock.withLock { _writes } }
  var turnNotes: [Bool] { lock.withLock { _turnNotes } }
  var holds: [Toggle] { lock.withLock { _holds } }
  var locks: [Toggle] { lock.withLock { _locks } }
  var retired: [AgentRef] { lock.withLock { _retired } }

  func pane(of agent: AgentRef) async -> UUID? { panes[agent] }

  func inject(
    _ write: AutomationWrite, into pane: UUID, lease: AutomationLease, writeAhead: any AutomationWriteAhead
  ) async -> AutomationWriteOutcome {
    lock.withLock { _writes.append(Write(write: write, pane: pane)) }
    try? await writeAhead.typing(write)
    await writeAhead.finished(write, outcome: outcome)
    return outcome
  }

  func setRotationHold(_ isHeld: Bool, pane: UUID) async {
    lock.withLock { _holds.append(Toggle(pane: pane, isOn: isHeld)) }
  }

  func setPlanModeWait(_ isWaiting: Bool, pane: UUID) async {}

  func setInputLock(_ isLocked: Bool, pane: UUID) async {
    lock.withLock { _locks.append(Toggle(pane: pane, isOn: isLocked)) }
  }

  func noteRotationTurn(_ isStarting: Bool, pane: UUID) async {
    lock.withLock { _turnNotes.append(isStarting) }
  }

  /// The panes `unsentInput` says hold a draft.
  var draftPanes: Set<UUID> {
    get { lock.withLock { _draftPanes } }
    set { lock.withLock { _draftPanes = newValue } }
  }
  private var _draftPanes: Set<UUID> = []

  func unsentInput(pane: UUID) async -> UnsentInput? { draftPanes.contains(pane) ? .draft : nil }
  /// The panes whose terminal just changed size.
  var resizedPanes: Set<UUID> {
    get { lock.withLock { _resizedPanes } }
    set { lock.withLock { _resizedPanes = newValue } }
  }
  private var _resizedPanes: Set<UUID> = []

  func isLookAcrossResize(pane: UUID) async -> Bool { resizedPanes.contains(pane) }

  /// The panes whose typing is off.
  var typingOffPanes: Set<UUID> {
    get { lock.withLock { _typingOffPanes } }
    set { lock.withLock { _typingOffPanes = newValue } }
  }
  private var _typingOffPanes: Set<UUID> = []

  func isTypingOff(pane: UUID) async -> Bool { typingOffPanes.contains(pane) }

  /// What `backgroundProcesses` answers, by pane.
  var processes: [UUID: [ProtectedOperation]] {
    get { lock.withLock { _processes } }
    set { lock.withLock { _processes = newValue } }
  }
  private var _processes: [UUID: [ProtectedOperation]] = [:]

  func backgroundProcesses(pane: UUID) async -> [ProtectedOperation] { processes[pane] ?? [] }

  var helpers: [UUID: [ProtectedOperation]] {
    get { lock.withLock { _helpers } }
    set { lock.withLock { _helpers = newValue } }
  }
  private var _helpers: [UUID: [ProtectedOperation]] = [:]

  func helpersInFlight(pane: UUID) async -> [ProtectedOperation] { helpers[pane] ?? [] }

  /// What `stopPhaseProcesses` answers, by pane (lane-mark6 item 7).
  var stopPhase: [UUID: [ProtectedOperation]] {
    get { lock.withLock { _stopPhase } }
    set { lock.withLock { _stopPhase = newValue } }
  }
  private var _stopPhase: [UUID: [ProtectedOperation]] = [:]

  func stopPhaseProcesses(pane: UUID) async -> [ProtectedOperation] { stopPhase[pane] ?? [] }

  /// What each `turnSettle` look answers, in order; then `.settled`.
  var settleAnswers: [TurnSettle] {
    get { lock.withLock { _settleAnswers } }
    set { lock.withLock { _settleAnswers = newValue } }
  }
  private var _settleAnswers: [TurnSettle] = []
  var settleLooks: [UUID] { lock.withLock { _settleLooks } }
  private var _settleLooks: [UUID] = []

  /// What the pane's session still has, by pane.
  var paneDependents: [UUID: SessionDependents] {
    get { lock.withLock { _paneDependents } }
    set { lock.withLock { _paneDependents = newValue } }
  }
  private var _paneDependents: [UUID: SessionDependents] = [:]

  func dependents(pane: UUID) async -> SessionDependents { paneDependents[pane] ?? .none }

  var settleMarks: [HandoffMark] { lock.withLock { _settleMarks } }
  private var _settleMarks: [HandoffMark] = []

  func turnSettle(pane: UUID, since handoff: HandoffMark) async -> TurnSettle {
    lock.withLock {
      _settleLooks.append(pane)
      _settleMarks.append(handoff)
      return _settleAnswers.isEmpty ? .settled : _settleAnswers.removeFirst()
    }
  }

  func retire(_ agent: AgentRef) async -> Bool {
    lock.withLock { _retired.append(agent) }
    return true
  }

  /// What retire leaves running for a `git` (lane-mark14 item 5); nil: the seams' default, `retire`'s answer with nothing left.
  var retireLeftForGit: Set<Int32>? {
    get { lock.withLock { _retireLeftForGit } }
    set { lock.withLock { _retireLeftForGit = newValue } }
  }
  private var _retireLeftForGit: Set<Int32>?

  func retireOutcome(_ agent: AgentRef) async -> RetireOutcome {
    guard let left = retireLeftForGit else { return RetireOutcome(isEnded: await retire(agent)) }
    lock.withLock { _retired.append(agent) }
    return RetireOutcome(isEnded: false, leftForGit: left)
  }

  func end(process: AgentProcessIdentity) async -> Bool { true }
}

