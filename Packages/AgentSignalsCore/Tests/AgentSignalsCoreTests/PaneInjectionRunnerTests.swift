import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// Core-three I1b #3 — the one automation writer, against a fake Claude pane (`FakeAgentPane`): the
/// drain before the paste and before the CR (A4 addendum), the guarded Enter (A3, I17), `limitBlocked`
/// and a permission prompt holding every write kind (A1, I18, R1), the write-ahead record (I11), the
/// 5 s breaker (§3.4).
final class PaneInjectionRunnerTests: XCTestCase {
  /// A pane at its prompt after one owner turn, quiet for 2 s.
  private func readyPane() async throws -> FakeAgentPane {
    let pane = try FakeAgentPane()
    try await pane.start()
    try await pane.ownerTurn()
    await pane.advance(2)
    return pane
  }

  private func run(_ write: AutomationWrite, _ pane: FakeAgentPane) async -> (AutomationWriteOutcome, [String]) {
    let ahead = RecordingWriteAhead(pane: pane)
    let outcome = await pane.runner().run(write, into: pane, writeAhead: ahead)
    return (outcome, await ahead.entries)
  }

  /// ⟲ A message goes in as the preface paste, the body paste, then one CR — recorded with both
  /// markers; "typing" is on record before the first byte and the outcome after the last.
  func testAMessageIsTypedAsTwoPastesAndOneGuardedEnter() async throws {
    let pane = try await readyPane()
    let write = try messageWrite()
    let (outcome, ahead) = await run(write, pane)
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    let body = try XCTUnwrap(write.injection.bodyWrite)
    let writes = await pane.writes
    XCTAssertEqual(writes, [write.injection.lineWrite, body, Data([0x0D])])
    XCTAssertEqual(ahead, ["typing after 0 writes", "finished after 3 writes"])
    let breakers = await pane.breakerReasons
    XCTAssertEqual(breakers, [])
  }

  func testAOneLineRequestIsOnePasteAndOneEnter() async throws {
    let pane = try await readyPane()
    let write = try lineWrite()
    let (outcome, _) = await run(write, pane)
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    let writes = await pane.writes
    XCTAssertEqual(writes, [write.injection.lineWrite, Data([0x0D])])
  }

  /// ⟲ A1, I18: a usage limit holds every write kind — Deliver Now and the handoff request included.
  /// Not one byte, and no "typing" record.
  func testALimitBlockedPaneGetsNoByteOfAnyKind() async throws {
    for kind in WriteKind.allCases {
      let pane = try await readyPane()
      try await pane.hook("StopFailure", ["error": "rate_limit", "last_assistant_message": "You've hit your limit"])
      await pane.advance(2)
      let (outcome, ahead) = await run(try messageWrite(kind: kind), pane)
      XCTAssertFalse(outcome.wroteBytes, "\(kind): \(outcome)")
      let writes = await pane.writes
      XCTAssertEqual(writes, [], "\(kind)")
      XCTAssertEqual(ahead, [], "\(kind)")
      guard case .notWritten(let reason) = outcome else { continue }
      XCTAssertTrue(reason.hasPrefix("Usage limit"), reason)
    }
  }

  /// ⟲ R1 (C0: an injected Enter APPROVES a permission prompt): with a permission prompt showing, no
  /// write of any kind types anything.
  func testAPermissionPromptGetsNoByteOfAnyKind() async throws {
    for kind in WriteKind.allCases {
      let pane = try await readyPane()
      try await pane.hook("PermissionRequest", ["tool_name": "Bash"])
      await pane.advance(2)
      let (outcome, _) = await run(try lineWrite(kind: kind), pane)
      XCTAssertEqual(outcome, .notWritten(InjectionHold.permissionPrompt.text), "\(kind)")
      let writes = await pane.writes
      XCTAssertEqual(writes, [], "\(kind)")
    }
  }

  /// ⟲ The drain right before the first paste: a permission prompt that shows while "typing" is being
  /// recorded (its hook line already on disk, not yet read) gets no byte.
  func testThePaneIsDrainedRightBeforeTheFirstPaste() async throws {
    let pane = try await readyPane()
    let ahead = RecordingWriteAhead(pane: pane)
    await ahead.set(duringTyping: { pane in try await pane.hook("PermissionRequest", ["tool_name": "Bash"]) })
    let outcome = await pane.runner().run(try messageWrite(), into: pane, writeAhead: ahead)
    XCTAssertEqual(outcome, .notWritten(InjectionHold.permissionPrompt.text))
    let writes = await pane.writes
    XCTAssertEqual(writes, [])
  }

  /// ⟲ The drain right before the CR: a permission prompt that shows after the body paste stops the
  /// Enter; the write is uncertain and the breaker opens.
  func testThePaneIsDrainedRightBeforeTheEnter() async throws {
    let pane = try await readyPane()
    await pane.setAfterWrite { pane, index in
      if index == 1 { try? await pane.hook("PermissionRequest", ["tool_name": "Bash"]) }
    }
    let write = try messageWrite()
    let (outcome, _) = await run(write, pane)
    guard case .uncertain(_, let enterSent, _) = outcome else { return XCTFail("\(outcome)") }
    XCTAssertFalse(enterSent)
    let writes = await pane.writes
    XCTAssertFalse(writes.contains(Data([0x0D])), "a CR went into a permission prompt")
    let breakers = await pane.breakerReasons
    XCTAssertEqual(breakers.count, 1)
  }

  /// ⟲ The drain right before the CR, after the Enter delay: a permission prompt that shows during the
  /// 400 ms between the body's echo and the CR stops the Enter.
  func testAPermissionPromptDuringTheEnterDelayStopsTheEnter() async throws {
    let pane = try await readyPane()
    await pane.setAfterWrite { pane, index in
      if index == 1 { await pane.schedule("PermissionRequest", in: 0.2, ["tool_name": "Bash"]) }
    }
    let (outcome, _) = await run(try messageWrite(), pane)
    XCTAssertEqual(outcome, .uncertain(InjectionHold.permissionPrompt.text, enterSent: false))
    let writes = await pane.writes
    XCTAssertFalse(writes.contains(Data([0x0D])), "a CR went into a permission prompt")
  }

  /// ⟲ (review-i1b M3, I17) The same for a one-line write (the handoff request): it has no body echo to
  /// wait for, so only the drain after the Enter delay can see the dialog.
  func testADialogDuringTheEnterDelayStopsTheEnterOfAOneLineWrite() async throws {
    let pane = try await readyPane()
    await pane.setAfterWrite { pane, index in
      if index == 0 { await pane.schedule("PermissionRequest", in: 0.2, ["tool_name": "Bash"]) }
    }
    let (outcome, _) = await run(try lineWrite(), pane)
    XCTAssertEqual(outcome, .uncertain(InjectionHold.permissionPrompt.text, enterSent: false))
    let writes = await pane.writes
    XCTAssertFalse(writes.contains(Data([0x0D])), "a CR went into a permission prompt")
  }

  /// ⟲ (review-i1b M4) A write that threw may have put part of its bytes in: never "not written". The
  /// line, the body and the CR each: uncertain, the breaker open, nothing written after.
  func testAThrownWriteIsUncertainAndOpensTheBreaker() async throws {
    for (failing, enterSent) in [(0, false), (1, false), (2, true)] {
      let inner = try await readyPane()
      let pane = ThrowingPane(inner: inner, failingWrite: failing)
      let outcome = await inner.runner().run(try messageWrite(), into: pane, writeAhead: RecordingWriteAhead(pane: inner))
      guard case .uncertain(_, let sent, _) = outcome else { XCTFail("write \(failing): \(outcome)"); continue }
      XCTAssertEqual(sent, enterSent, "write \(failing)")
      let isOpen = await inner.signals.machine.isBreakerOpen
      XCTAssertTrue(isOpen, "write \(failing): the breaker stayed closed")
      let writes = await inner.writes
      XCTAssertEqual(writes.count, failing + 1, "write \(failing): something was written after the throw")
    }
  }

  /// ⟲ (review-i1b B8) The CR goes only through the locked Enter write, with the time of the drain
  /// `EnterGuard` decided on — never as a plain write.
  func testTheCRIsWrittenUnderTheTapsLockWithItsDecisionTime() async throws {
    let pane = try await readyPane()
    let (outcome, _) = await run(try messageWrite(), pane)
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    let decisions = await pane.enterDecisions
    XCTAssertEqual(decisions.count, 1, "the CR did not go through the locked Enter write")
  }

  /// ⟲ (B8) A key the owner types in the last instant, after the Enter decision: no CR.
  func testAKeyTypedAfterTheEnterDecisionStopsTheCR() async throws {
    let pane = try await readyPane()
    await pane.set { pane in
      pane.beforeEnterWrite = { pane in
        await pane.advance(0.01)
        try? await pane.type("x")
      }
    }
    let (outcome, _) = await run(try messageWrite(), pane)
    XCTAssertEqual(outcome, .uncertain(PaneInjectionRunner.typedBeforeTheEnter, enterSent: false))
    let writes = await pane.writes
    XCTAssertFalse(writes.contains(Data([0x0D])))
  }

  /// ⟲ (review-i1b M2) A drain that could not read a source to its end (a spool roll stuck) never lets
  /// the next byte through: here from the body paste on — no body, no CR.
  func testAnUndrainedStateWritesNothingMore() async throws {
    let pane = try await readyPane()
    await pane.set { $0.undrainedFromWrite = 1 }
    let write = try messageWrite()
    let (outcome, _) = await run(write, pane)
    XCTAssertEqual(outcome, .uncertain("The signal file was being rolled.", enterSent: false))
    let writes = await pane.writes
    XCTAssertEqual(writes, [write.injection.lineWrite])
    let fresh = try await readyPane()
    await fresh.set { $0.undrainedFromWrite = 0 }
    let (none, _) = await run(write, fresh)
    XCTAssertEqual(none, .notWritten("The signal file was being rolled."))
  }

  /// ⟲ A paste the CLI swallowed (no echo): no body, no CR, the breaker opens.
  func testNoEchoMeansNoBodyAndNoEnter() async throws {
    let pane = try await readyPane()
    await pane.set { $0.echoesPastes = false }
    let write = try messageWrite()
    let (outcome, ahead) = await run(write, pane)
    XCTAssertEqual(outcome, .uncertain("The pasted line did not show in the session.", enterSent: false))
    let writes = await pane.writes
    XCTAssertEqual(writes, [write.injection.lineWrite])
    XCTAssertEqual(ahead.last, "finished after 1 writes")
    let isOpen = await pane.signals.machine.isBreakerOpen
    XCTAssertTrue(isOpen)
  }

  /// ⟲ Typing during the Enter delay: the owner's key wins, no CR.
  func testTheOwnerTypingDuringTheEnterDelayStopsTheEnter() async throws {
    let pane = try await readyPane()
    await pane.setAfterWrite { pane, index in
      if index == 1 { try? await pane.type("x") }
    }
    let (outcome, _) = await run(try messageWrite(), pane)
    guard case .uncertain(let reason, let enterSent, _) = outcome else { return XCTFail("\(outcome)") }
    XCTAssertTrue(reason.hasPrefix("You typed in this session"), reason)
    XCTAssertFalse(enterSent)
    let writes = await pane.writes
    XCTAssertFalse(writes.contains(Data([0x0D])))
  }

  /// ⟲ §3.4 breaker: no record of the prompt within 5 s → uncertain, breaker open; the next write holds
  /// until the pane's next clean turn end.
  func testNoRecordWithinFiveSecondsOpensTheBreaker() async throws {
    let pane = try await readyPane()
    await pane.set { $0.recordsPrompts = false }
    let (outcome, _) = await run(try messageWrite(), pane)
    XCTAssertEqual(outcome, .uncertain(PaneInjectionRunner.unconfirmed, enterSent: true))
    await pane.set { $0.recordsPrompts = true }
    await pane.advance(2)
    let (next, _) = await run(try messageWrite(id: "2b2b2b2b2b2b2b2b"), pane)
    guard case .notWritten(let reason) = next else { return XCTFail("\(next)") }
    XCTAssertTrue(reason.hasPrefix("Corc couldn't confirm its last input"), reason)
  }

  /// ⟲ I11: when "typing" cannot be recorded, nothing is typed.
  func testAFailedTypingRecordTypesNothing() async throws {
    let pane = try await readyPane()
    let ahead = RecordingWriteAhead(pane: pane)
    await ahead.set(failsTyping: true)
    let outcome = await pane.runner().run(try messageWrite(), into: pane, writeAhead: ahead)
    XCTAssertFalse(outcome.wroteBytes)
    let writes = await pane.writes
    XCTAssertEqual(writes, [])
  }

  /// The rotation hold lets the handoff request through and holds every other kind; an input lock and
  /// a busy arbiter hold everything; a paused version holds everything.
  func testHoldsOutsideTheSignals() async throws {
    let pane = try await readyPane()
    await pane.set { $0.isRotationHold = true }
    let (held, _) = await run(try messageWrite(), pane)
    XCTAssertEqual(held, .notWritten(InjectionHold.rotationHold.text))
    let (request, _) = await run(try lineWrite(kind: .handoffRequest), pane)
    guard case .recorded = request else { return XCTFail("\(request)") }

    let locked = try await readyPane()
    await locked.set { $0.isInputLocked = true }
    let busy = try await readyPane()
    await busy.set { $0.arbiter = .busy("rotation in progress") }
    let paused = try await readyPane()
    await paused.set { $0.gate = .paused(.versionUnknown(.claude)) }
    for pane in [locked, busy, paused] {
      let (outcome, _) = await run(try lineWrite(kind: .handoffRequest), pane)
      XCTAssertFalse(outcome.wroteBytes, "\(outcome)")
    }
  }

  /// ⟲ A4 (CX6), mutants "a write that stopped before its first byte uses up the one write" and "the first write's allowance
  /// not cleared": only a write that got bytes in tells the pane.
  func testOnlyAWriteWithBytesInUsesUpTheOneWrite() async throws {
    let held = try await readyPane()
    await held.set { $0.isInputLocked = true }
    let (stopped, _) = await run(try lineWrite(kind: .message), held)
    XCTAssertFalse(stopped.wroteBytes, "\(stopped)")
    let afterStop = await held.bytesWentIn
    XCTAssertEqual(afterStop, 0)
    let ready = try await readyPane()
    let (done, _) = await run(try lineWrite(kind: .message), ready)
    XCTAssertTrue(done.wroteBytes, "\(done)")
    let afterDone = await ready.bytesWentIn
    XCTAssertEqual(afterDone, 1)
  }

  /// ⟲ M2, mutant "only a recorded write spends": a write stopped partway still put its bytes in the box. It spends too.
  func testAPartialWriteUsesUpTheOneWriteToo() async throws {
    let pane = try await readyPane()
    await pane.setAfterWrite { pane, index in
      if index == 1 { try? await pane.hook("PermissionRequest", ["tool_name": "Bash"]) }
    }
    let (outcome, _) = await run(try messageWrite(), pane)
    guard case .uncertain = outcome else { return XCTFail("\(outcome)") }
    let count = await pane.bytesWentIn
    XCTAssertEqual(count, 1)
  }

  /// I25: a pane before any turn end or fresh start gets nothing.
  func testAPaneThatHasNotStartedGetsNothing() async throws {
    let pane = try FakeAgentPane()
    await pane.output("\u{1B}[?2004h❯ ")
    await pane.advance(3)
    let (outcome, _) = await run(try lineWrite(), pane)
    XCTAssertEqual(outcome, .notWritten(InjectionHold.firstTurnPending.text))
  }
}

/// A pane whose write number `failingWrite` puts half its bytes in, then throws (a PTY that failed
/// mid-write); every other write goes through.
private actor ThrowingPane: InjectionPane {
  let inner: FakeAgentPane
  let failingWrite: Int
  private var count = 0

  init(inner: FakeAgentPane, failingWrite: Int) {
    self.inner = inner
    self.failingWrite = failingWrite
  }

  func drain() async -> InjectionPaneState { await inner.drain() }

  func write(_ bytes: Data) async throws {
    defer { count += 1 }
    guard count == failingWrite else { return try await inner.write(bytes) }
    try await inner.write(Data(bytes.prefix(max(1, bytes.count / 2))))
    throw CocoaError(.fileWriteUnknown)
  }

  func writeEnter(_ bytes: Data, decidedAt: Date) async throws -> Bool {
    try await write(bytes)
    return true
  }

  func noteAutomationWrite(at time: Date) async { await inner.noteAutomationWrite(at: time) }
  func noteBytesWentIn() async { await inner.noteBytesWentIn() }
  func openBreaker(at time: Date, reason: String) async { await inner.openBreaker(at: time, reason: reason) }
  func watchRecord(_ id: UUID, markers: [String], since: Date) async {
    await inner.watchRecord(id, markers: markers, since: since)
  }
  func endWatch(_ id: UUID) async { await inner.endWatch(id) }
}
