import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// Core-three I1b #1, #3 and review-i1b M1, M2, M5, B2–B5, B8, B9: the per-pane monitor, the registry
/// and the injector's pane over them, against `FakeTerminal` (real time, real spool files).
final class AgentPaneMonitorTests: XCTestCase {
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  private struct Pane {
    let folder: TempFolder
    let terminal: FakeTerminal
    let monitors: AgentPaneMonitors
    let monitor: AgentPaneMonitor
    let paneID: UUID
  }

  private func configuration(_ folder: TempFolder, generation: UInt64 = 1) -> AgentPaneSignals.Configuration {
    .init(
      agent: testAgent, generation: generation, subscription: testAccount, spoolPath: folder.path("signals.jsonl"),
      launchedAt: Date().addingTimeInterval(-60), launchVersion: "2.1.293", expectsStatusLine: false)
  }

  /// A watched pane at its prompt after one past owner turn, its output quiet.
  private func readyPane(
    monitors: AgentPaneMonitors = AgentPaneMonitors(), paneID: UUID = UUID(), spoolCap: UInt64 = 8 * 1024 * 1024
  ) throws -> Pane {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    let terminal = FakeTerminal(spoolPath: folder.path("signals.jsonl"))
    terminal.showPrompt()
    try terminal.pastTurn()
    let monitor = monitors.watch(
      paneID: paneID, configuration: configuration(folder), source: terminal,
      rolledSpoolPath: folder.path("signals.1.jsonl"), spoolCapBytes: spoolCap)
    return Pane(folder: folder, terminal: terminal, monitors: monitors, monitor: monitor, paneID: paneID)
  }

  private func injectionPane(_ pane: Pane) -> MonitorInjectionPane {
    MonitorInjectionPane(monitor: pane.monitor, writer: pane.terminal, support: { SignalSupport() }, arbiter: { .granted })
  }

  private func inject(_ write: AutomationWrite, _ pane: Pane) async -> AutomationWriteOutcome {
    await PaneInjectionRunner(sleep: { try await Task.sleep(for: .seconds($0)) })
      .run(write, into: injectionPane(pane), writeAhead: NoWriteAhead())
  }

  private func verdict(_ pane: Pane, _ kind: WriteKind = .message) async -> InjectionVerdict {
    await injectionPane(pane).drain().signals.machine.injectionVerdict(
      for: kind, now: Date(), context: await injectionPane(pane).drain().context)
  }

  // MARK: The glue, end to end

  /// A message through the monitor-backed pane: two pastes, one CR, recorded.
  func testAMessageGoesInThroughTheMonitor() async throws {
    let pane = try readyPane()
    let write = try messageWrite()
    let outcome = await inject(write, pane)
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(pane.terminal.writes.count, 3)
  }

  /// ⟲ review-anyver F3 (M1b): a pane whose own self-check found a change gets no byte through the monitor's write path
  /// — its drain's gate is the pane's own, never the version's alone — and the write says why, in the pause's words.
  func testAChangedContractGetsNoByteThroughTheMonitor() async throws {
    let pane = try readyPane()
    try pane.terminal.statusLine(version: nil)
    let outcome = await inject(try messageWrite(), pane)
    XCTAssertEqual(
      outcome,
      .notWritten("Automation paused: Claude changed in a way Corc can't read. Claude's status-line data has no version."))
    XCTAssertEqual(pane.terminal.writes, [])
  }

  // MARK: M1 — the injector's drains lose nothing

  /// ⟲ (M1) What a drain for a write reads reaches the next poll: a turn end the injector read is still
  /// handed to the services.
  func testEventsReadByAWriteDrainReachTheNextPoll() async throws {
    let pane = try readyPane()
    _ = pane.monitor.poll()
    try pane.terminal.hook("UserPromptSubmit", ["prompt_id": "p1", "prompt": "x"])
    try pane.terminal.hook("Stop", ["prompt_id": "p1", "last_assistant_message": "ok", "background_tasks": []])
    let drained = await pane.monitor.drainForWrite()
    guard case .atPrompt = drained.signals.machine.state else { return XCTFail("\(drained.signals.machine.state)") }
    let events = pane.monitor.poll().events
    XCTAssertTrue(events.contains { if case .signal(let signal) = $0, case .turnEnded = signal.kind { true } else { false } },
      "the turn end the write drain read never reached the services")
    XCTAssertTrue(events.contains { if case .prompt = $0 { true } else { false } })
  }

  /// ⟲ (m12) A write drain reads the spool to its end, not only the output.
  func testAWriteDrainReadsTheSpool() async throws {
    let pane = try readyPane()
    try pane.terminal.hook("PermissionRequest", ["tool_name": "Bash"])
    let drained = await pane.monitor.drainForWrite()
    XCTAssertEqual(drained.signals.machine.state, .awaitingPermission)
  }

  // MARK: M2, B3 — the spool roll

  /// ⟲ (M2) A roll that does not finish in time leaves the write drain undrained: no verdict on a
  /// stale state.
  func testAWriteDrainDuringAStuckRollIsUndrained() async throws {
    let pane = try readyPane(spoolCap: 10)
    let release = DispatchSemaphore(value: 0)
    let rolled = expectation(description: "rolled")
    DispatchQueue.global().async {
      pane.monitors.rollSpools { release.wait() }
      rolled.fulfill()
    }
    while !pane.monitor.spool.state.isRolling { try await Task.sleep(for: .milliseconds(5)) }
    let drained = await pane.monitor.drainForWrite(waitingUpTo: 0.05)
    XCTAssertEqual(drained.undrained, AgentPaneMonitor.undrainedReason)
    release.signal()
    await fulfillment(of: [rolled], timeout: 5)
    let after = await pane.monitor.drainForWrite()
    XCTAssertNil(after.undrained)
  }

  /// ⟲ (M2, the A4 addendum) A roll during the Enter's drain: a permission prompt whose hook line lands
  /// in the new spool while the roll settles is seen before the CR. No CR.
  func testARollDuringTheEnterDrainStillSeesTheDialog() async throws {
    let pane = try readyPane(spoolCap: 10)
    let rollDone = expectation(description: "rolled")
    pane.terminal.afterWrite = { index in
      guard index == 0 else { return }
      DispatchQueue.global().async {
        pane.monitors.rollSpools {
          try? pane.terminal.hook("PermissionRequest", ["tool_name": "Bash"])
          Thread.sleep(forTimeInterval: 0.8)
        }
        rollDone.fulfill()
      }
    }
    let outcome = await inject(try lineWrite(), pane)
    await fulfillment(of: [rollDone], timeout: 5)
    XCTAssertFalse(pane.terminal.writes.contains(Data([0x0D])), "a CR went into a permission prompt: \(outcome)")
    XCTAssertEqual(outcome, .uncertain(InjectionHold.permissionPrompt.text, enterSent: false), "the drain gave up on the roll")
  }

  /// ⟲ (B3) Two monitors of one agent (a predecessor and its hidden successor) share the spool: after a
  /// roll each reads the old file's tail and the new file, and neither loses lines to the other's roll.
  func testTwoMonitorsOfOneAgentEachFinishTheRoll() async throws {
    let monitors = AgentPaneMonitors()
    let predecessor = try readyPane(monitors: monitors, spoolCap: 10)
    let successorID = UUID()
    let successor = monitors.watch(
      paneID: successorID, configuration: configuration(predecessor.folder, generation: 2),
      source: predecessor.terminal, rolledSpoolPath: predecessor.folder.path("signals.1.jsonl"), spoolCapBytes: 10)
    _ = predecessor.monitor.poll()
    _ = successor.poll()
    XCTAssertTrue(predecessor.monitor.spool === successor.spool, "one spool per agent")
    // A line of each generation lands just before the roll, and one more after it.
    let terminal2 = FakeTerminal(spoolPath: predecessor.folder.path("signals.jsonl"), generation: 2)
    try terminal2.hook("SessionStart", ["source": "startup"])
    try predecessor.terminal.hook("UserPromptSubmit", ["prompt_id": "p1", "prompt": "x"])
    monitors.rollSpools {}
    try predecessor.terminal.hook("Stop", ["prompt_id": "p1", "last_assistant_message": "ok", "background_tasks": []])
    let first = predecessor.monitor.poll()
    XCTAssertEqual(first.signals.machine.lastPromptSubmittedAt != nil, true)
    let prompts = first.events.filter { if case .prompt = $0 { true } else { false } }
    XCTAssertEqual(prompts.count, 1, "the old file's tail was read twice")
    guard case .atPrompt = predecessor.monitor.poll().signals.machine.state else {
      return XCTFail("the predecessor lost a line: \(predecessor.monitor.current.signals.machine.state)")
    }
    guard case .atPrompt = successor.poll().signals.machine.state else {
      return XCTFail("the successor lost its start: \(successor.current.signals.machine.state)")
    }
  }

  // MARK: B2, B10 — holds live in one place

  /// ⟲ (B2) A hold set before the pane is watched holds once it is; a monitor made again keeps it.
  func testHoldsSetBeforeWatchingAndKeptAcrossMonitors() async throws {
    let monitors = AgentPaneMonitors()
    let paneID = UUID()
    monitors.holds.setInputLock(true, pane: paneID)
    monitors.holds.setRotationHold(true, pane: paneID)
    let pane = try readyPane(monitors: monitors, paneID: paneID)
    let drained = await pane.monitor.drainForWrite()
    XCTAssertTrue(drained.isInputLocked)
    XCTAssertTrue(drained.isRotationHold)
    monitors.unwatch(paneID)
    let again = monitors.watch(
      paneID: paneID, configuration: configuration(pane.folder), source: pane.terminal,
      rolledSpoolPath: pane.folder.path("signals.1.jsonl"), spoolCapBytes: 8 * 1024 * 1024)
    let againDrained = await again.drainForWrite()
    XCTAssertTrue(againDrained.isInputLocked, "a monitor made again started unlocked")
  }

  /// ⟲ (B10) A lock set while a write is in progress stops it: the CR's drain reads the lock.
  func testALockSetDuringAWriteStopsTheEnter() async throws {
    let pane = try readyPane()
    pane.terminal.afterWrite = { index in
      if index == 0 { pane.monitors.holds.setInputLock(true, pane: pane.paneID) }
    }
    let outcome = await inject(try lineWrite(), pane)
    XCTAssertEqual(outcome, .uncertain(InjectionHold.inputLocked.text, enterSent: false))
    XCTAssertFalse(pane.terminal.writes.contains(Data([0x0D])))
  }

  // MARK: The keystroke tap (m13, m15, B4, B5)

  /// ⟲ (m13) The tap's input reaches the pane's machine: the owner's key holds the next write.
  func testTheTapsInputReachesThePanesMachine() async throws {
    let pane = try readyPane()
    _ = pane.monitor.poll()
    XCTAssertNotNil(pane.monitors.recordUserInput(pane: pane.paneID, isSubmitKey: false))
    let held = await verdict(pane)
    XCTAssertEqual(held.holds, [.userTyping])
  }

  /// ⟲ (B5) Keys typed before the pane's monitor existed are not lost: the monitor made next applies them.
  func testKeysTypedBeforeTheMonitorExistsAreApplied() async throws {
    let monitors = AgentPaneMonitors()
    let paneID = UUID()
    XCTAssertNil(monitors.recordUserInput(pane: paneID, isSubmitKey: false), "kept for the monitor to come")
    let pane = try readyPane(monitors: monitors, paneID: paneID)
    XCTAssertNotNil(pane.monitor.current.signals.machine.lastUserInputAt)
  }

  /// A Claude 2.1.293 turn (C0 R-C6: it queues a prompt typed while busy) with an Enter typed in it before the
  /// machine read it; the queued prompt's own turn ends after. `reports`: the pane's status line named 2.1.293.
  private func queuedEnterVerdict(reports: Bool) async throws -> InjectionVerdict {
    let pane = try readyPane()
    if reports { try pane.terminal.statusLine(version: "2.1.293") }
    _ = pane.monitor.poll()
    try pane.terminal.hook("UserPromptSubmit", ["prompt_id": "p1", "prompt": "work"])
    pane.monitors.recordUserInput(pane: pane.paneID, isSubmitKey: false)
    pane.monitors.recordUserInput(pane: pane.paneID, isSubmitKey: true)
    try await Task.sleep(for: .seconds(2.2))
    try pane.terminal.hook("Stop", ["prompt_id": "p1", "last_assistant_message": "ok", "background_tasks": []])
    try pane.terminal.hook("UserPromptSubmit", ["prompt_id": "p2", "prompt": "the queued one"])
    try pane.terminal.hook("Stop", ["prompt_id": "p2", "last_assistant_message": "ok", "background_tasks": []])
    return await verdict(pane)
  }

  /// ⟲ (m15) An Enter typed during a turn the machine has not read yet is a queued prompt: the tap
  /// drains the spool first, so the queued prompt's later submission takes it and nothing stays held.
  func testAnEnterDuringAnUnreadTurnIsQueuedNotADud() async throws {
    let verdict = try await queuedEnterVerdict(reports: true)
    XCTAssertTrue(verdict.isAllowed, "the queued Enter read as a dud draft: \(verdict.reason)")
  }

  /// ⟲ corc's A2, mutant "stale cache → queueing": only the version the pane itself reported queues a mid-turn
  /// Enter. A launch cache that says 2.1.293 (a Claude update leaves it stale) takes the strict path: the Enter
  /// waits for its own prompt, and holds.
  func testOnlyTheReportedVersionQueuesAnEnter() async throws {
    let verdict = try await queuedEnterVerdict(reports: false)
    XCTAssertFalse(verdict.isAllowed)
  }

  /// ⟲ (B4) The tap's spool drain before an Enter, on the main thread, reads one chunk only.
  func testTheTapsEnterDrainIsBounded() throws {
    let folder = try TempFolder()
    folders.append(folder)
    let stdin = try JSONSerialization.data(withJSONObject: ["hook_event_name": "PreToolUse", "tool_name": "Bash"])
    let filler = String(decoding: ClaudeHookProjection.line(stdin: stdin, event: "PreToolUse", agent: testAgent, generation: 9, at: Date()), as: UTF8.self)
    try folder.write("signals.jsonl", String(repeating: filler, count: 1_500_000 / filler.utf8.count))
    let terminal = FakeTerminal(spoolPath: folder.path("signals.jsonl"))
    try terminal.hook("SessionStart", ["source": "startup"])
    let monitors = AgentPaneMonitors()
    let paneID = UUID()
    let monitor = monitors.watch(
      paneID: paneID, configuration: configuration(folder), source: terminal,
      rolledSpoolPath: folder.path("signals.1.jsonl"), spoolCapBytes: 8 * 1024 * 1024)
    monitors.recordUserInput(pane: paneID, isSubmitKey: true)
    XCTAssertEqual(monitor.current.signals.machine.state, .starting, "the Enter's drain read past one chunk")
    XCTAssertNotEqual(monitor.poll().signals.machine.state, .starting)
  }

  // MARK: Round 2 (review-i1b's delta review)

  /// ⟲ (N2) A paste's deadline grows with its size.
  func testThePasteDeadlineScalesWithSize() {
    XCTAssertEqual(MonitorInjectionPane.pasteDeadline(bytes: 0), 1, accuracy: 0.001)
    XCTAssertEqual(MonitorInjectionPane.pasteDeadline(bytes: 64 * 1024), 7.4, accuracy: 0.001)
  }

  /// A writer that runs out of time after `written` bytes of its first write, then takes every write.
  private final class TimingOutWriter: PaneByteWriter, @unchecked Sendable {
    let written: Int
    private let lock = NSLock()
    private(set) var calls: [(bytes: Data, within: TimeInterval)] = []

    init(written: Int) { self.written = written }

    func write(_ bytes: Data, within seconds: TimeInterval) throws {
      let isFirst = lock.withLock {
        calls.append((bytes, seconds))
        return calls.count == 1
      }
      if isFirst { throw PaneWriteTimedOut(written: written) }
    }
  }

  /// ⟲ (N2) A paste that ran out of time after its start marker went in is closed with `ESC[201~`, best
  /// effort, so the owner's next keys are not pasted text; one that never got its marker in is not.
  func testATimedOutPasteIsClosed() throws {
    let paste = PromptInjection.pasteStart + Data(repeating: 0x61, count: 1_000) + PromptInjection.pasteEnd
    let late = TimingOutWriter(written: 300)
    XCTAssertThrowsError(try MonitorInjectionPane.paste(paste, with: late)) { XCTAssertEqual($0 as? PaneWriteTimedOut, PaneWriteTimedOut(written: 300)) }
    XCTAssertEqual(late.calls.map(\.bytes), [paste, PromptInjection.pasteEnd])
    XCTAssertEqual(late.calls[0].within, MonitorInjectionPane.pasteDeadline(bytes: paste.count), accuracy: 0.001)
    let early = TimingOutWriter(written: 3)
    XCTAssertThrowsError(try MonitorInjectionPane.paste(paste, with: early))
    XCTAssertEqual(early.calls.count, 1, "a closer for a paste whose start marker never went in")
  }

  /// ⟲ (N3) The tap's Enter hands back what an earlier write drain found first, then its own: a
  /// UserPromptSubmit before the Stop that followed it — and nothing twice.
  func testTheTapsEventsComeAfterThoseAWriteDrainFound() async throws {
    let pane = try readyPane()
    _ = pane.monitor.poll()
    try pane.terminal.hook("UserPromptSubmit", ["prompt_id": "p1", "prompt": "x"])
    _ = await pane.monitor.drainForWrite()
    try pane.terminal.hook("Stop", ["prompt_id": "p1", "last_assistant_message": "ok", "background_tasks": []])
    let events = pane.monitors.recordUserInput(pane: pane.paneID, isSubmitKey: true)?.events ?? []
    let kinds = events.compactMap { event -> String? in
      guard case .signal(let signal) = event else { return nil }
      switch signal.kind {
      case .promptSubmitted: return "prompt"
      case .turnEnded: return "stop"
      default: return nil
      }
    }
    XCTAssertEqual(kinds, ["prompt", "stop"])
    XCTAssertEqual(pane.monitor.poll().events, [], "an event came twice")
  }

  /// ⟲ (N5) A spool read in progress holds the roll's rename back: no read sees the file replaced halfway.
  func testARollWaitsForASpoolReadInProgress() throws {
    let pane = try readyPane(spoolCap: 10)
    let path = pane.folder.path("signals.jsonl")
    let inode = { (try? FileManager.default.attributesOfItem(atPath: path))?[.systemFileNumber] as? UInt64 }
    let before = inode()
    let reading = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let readDone = expectation(description: "read")
    DispatchQueue.global().async {
      pane.monitor.spool.reading { _, _ in
        reading.signal()
        release.wait()
      }
      readDone.fulfill()
    }
    reading.wait()
    let rolled = expectation(description: "rolled")
    DispatchQueue.global().async {
      pane.monitors.rollSpools {}
      rolled.fulfill()
    }
    Thread.sleep(forTimeInterval: 0.2)
    XCTAssertEqual(inode(), before, "the spool was renamed under a read")
    release.signal()
    wait(for: [readDone, rolled], timeout: 5)
    XCTAssertNotEqual(inode(), before)
  }

  /// ⟲ (N6) A cancelled write stops waiting for a stuck roll at once: no spin until the deadline. The fixture's first
  /// wait lasts until the test has cancelled the task, so how soon the task starts — under load, before or after the
  /// cancel — changes nothing (K4: it spun 57 times in 2 of ~21 loaded runs while the cancel was still on its way).
  func testACancelledWriteDoesNotSpinOnARoll() async throws {
    let pane = try readyPane(spoolCap: 10)
    let release = DispatchSemaphore(value: 0)
    let rolled = expectation(description: "rolled")
    DispatchQueue.global().async {
      pane.monitors.rollSpools { release.wait() }
      rolled.fulfill()
    }
    let rolling = Date().addingTimeInterval(5)
    while !pane.monitor.spool.state.isRolling, Date() < rolling { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertTrue(pane.monitor.spool.state.isRolling, "the roll never started")
    let sleeps = SleepCounter()
    let cancelled = OpenGate()
    let task = Task {
      await pane.monitor.drainForWrite(waitingUpTo: 1) { _ in
        if sleeps.count() == 1 { await cancelled.passed() }
        try Task.checkCancellation()
      }
    }
    task.cancel()
    cancelled.open()
    let drained = await task.value
    XCTAssertEqual(drained.undrained, AgentPaneMonitor.undrainedReason)
    XCTAssertLessThanOrEqual(sleeps.value, 1, "the wait spun on a cancelled task")
    release.signal()
    await fulfillment(of: [rolled], timeout: 5)
  }

  private final class SleepCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    /// The calls so far, this one included.
    @discardableResult
    func count() -> Int { lock.withLock { calls += 1; return calls } }
    var value: Int { lock.withLock { calls } }
  }

  /// A one-way gate: `passed()` returns once `open()` was called, at once after it.
  private final class OpenGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func open() {
      let resumed = lock.withLock {
        isOpen = true
        defer { waiting = [] }
        return waiting
      }
      resumed.forEach { $0.resume() }
    }

    func passed() async {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let isAlreadyOpen = lock.withLock {
          if !isOpen { waiting.append(continuation) }
          return isOpen
        }
        if isAlreadyOpen { continuation.resume() }
      }
    }
  }

  // MARK: B8, B9

  /// ⟲ (B8) The CR is written under the lock only if nothing was typed since the decision.
  func testTheEnterIsRefusedAfterInputSinceTheDecision() throws {
    let pane = try readyPane()
    let decidedAt = Date()
    Thread.sleep(forTimeInterval: 0.01)
    pane.monitors.recordUserInput(pane: pane.paneID, isSubmitKey: false)
    var wrote = false
    XCTAssertFalse(pane.monitor.writeEnter(decidedAt: decidedAt) { wrote = true })
    XCTAssertFalse(wrote)
    XCTAssertTrue(pane.monitor.writeEnter(decidedAt: Date()) { wrote = true })
    XCTAssertTrue(wrote)
  }

  /// ⟲ cl5b, review-cl5b MUST-2: the monitor hands each frame's number to the terminal tracker — a cursor-only frame as
  /// much as text — so the region rule compares the view's last frame drawn with the last frame READ.
  func testTheMonitorKeepsTheNumberOfTheLastFrameItRead() throws {
    let pane = try readyPane()
    XCTAssertEqual(pane.monitor.poll().signals.terminal.lastFrameSequence, 0, "the prompt's frame")
    pane.terminal.print("\u{1B}[40;1H\u{1B}[34;3H")
    XCTAssertEqual(pane.monitor.poll().signals.terminal.lastFrameSequence, 1, "a cursor-only frame")
    pane.terminal.print("12s · ↓ 67.6k tokens")
    pane.terminal.print("13s · ↓ 67.6k tokens")
    XCTAssertEqual(pane.monitor.poll().signals.terminal.lastFrameSequence, 3)
    XCTAssertEqual(pane.monitor.current.signals.terminal.lastFrameSequence, 3)
  }

  /// ⟲ (B9) The pane's process exited with no `SessionEnd`: the session has ended.
  func testAnExitedProcessEndsTheSession() async throws {
    let pane = try readyPane()
    pane.terminal.exitProcess()
    let step = pane.monitor.poll()
    XCTAssertEqual(step.signals.machine.state, .exited)
    XCTAssertFalse(step.events.contains { if case .processExited = $0 { true } else { false } },
                   "a fake end without positive child-reap proof is not N3 evidence")
    let ended = await verdict(pane, .deliverNow)
    XCTAssertEqual(ended.holds, [.sessionEnded])
  }
}

private struct NoWriteAhead: AutomationWriteAhead {
  func typing(_ write: AutomationWrite) async throws {}
  func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async {}
}
