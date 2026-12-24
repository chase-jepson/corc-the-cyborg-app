import Foundation
import XCTest

/// The App has no test target: pins of the signals glue, the keystroke tap, the input lock, replay at
/// adopt and the one automation writer (core-three I1b #1–#6). The logic is tested in its packages
/// (AgentSignalsCore, SessionPaneCore, SwiftTermContract); these pin that the App uses it. Comments are
/// removed before anything is matched, so a comment can neither trip a pin nor satisfy one.
final class AgentSignalsWiringSourceTests: XCTestCase {
  private static let app = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App")

  private static let store = "Sources/Sessions/TerminalViewStore.swift"
  private static let injector = "Sources/Orchestration/Signals/PaneInjector.swift"
  private static let service = "Sources/Orchestration/Signals/AgentSignalsService.swift"

  private static func code(_ path: String) throws -> String {
    ToolbarSourcePin.withoutComments(try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8))
  }

  /// The body of the first `marker` in `code`, from its `{` to the matching `}`.
  private static func body(after marker: String, in code: String) throws -> String {
    let start = try XCTUnwrap(code.range(of: marker), "no \(marker)")
    let open = try XCTUnwrap(code.range(of: "{", range: start.lowerBound..<code.endIndex))
    var depth = 0
    var index = open.lowerBound
    while index < code.endIndex {
      if code[index] == "{" { depth += 1 }
      if code[index] == "}" {
        depth -= 1
        if depth == 0 { return String(code[open.upperBound..<index]) }
      }
      index = code.index(after: index)
    }
    throw XCTSkip("unbalanced braces after \(marker)")
  }

  /// Every App source file, relative to `App/`, with its code.
  private static func appSources() throws -> [(path: String, code: String)] {
    let sources = app.appendingPathComponent("Sources")
    let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
    return try files.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.map { url in
      let path = String(url.path.dropFirst(app.path.count + 1))
      return (path, try code(path))
    }
  }

  /// Writes that are not to a pane: standard error and output (the snapshot run's `stream` is one of
  /// them), and files.
  private static let fileWrites = ["standardError.write(", "stream.write(", ".write(to:"]

  /// The places in `code` that may write bytes to a pane or a PTY: every `.write(` call but a file
  /// write. A new file write trips this too, on purpose: someone looks at it.
  private static func paneWrites(in code: String) -> [String] {
    code.components(separatedBy: "\n").filter { line in
      line.contains(".write(") && !fileWrites.contains { line.contains($0) }
    }
  }

  // MARK: #3 — the only automation writer

  /// ⟲ Only two App files write to a pane: the terminal view's coordinator (the user's own input) and
  /// `PaneInjector` (automation). No App file reaches the PTY directly or writes a pasted line, a body
  /// or a CR itself: those bytes are AgentSignalsCore's, handed out by its guards to the runner.
  func testNoOtherAppFileWritesToAPane() throws {
    for (path, code) in try Self.appSources() {
      let writes = Self.paneWrites(in: code)
      if path == Self.store || path == Self.injector {
        XCTAssertFalse(writes.isEmpty, "\(path) no longer writes: re-pin")
      } else {
        XCTAssertEqual(writes, [], "\(path) writes to a pane")
      }
      XCTAssertFalse(code.contains("session.write("), "\(path) writes to the PTY past SessionPane")
      for name in ["lineWrite", "bodyWrite", "BodyGuard", "EnterGuard", "carriageReturn", "pasteStart", "pasteEnd"] {
        XCTAssertFalse(code.contains(name), "\(path) handles the injection's bytes itself (\(name))")
      }
      if path != Self.injector {
        XCTAssertFalse(code.contains("PaneInjectionRunner"), "\(path) runs the write path")
        XCTAssertFalse(code.contains("InjectionPane"), "\(path) is a second injection target")
        XCTAssertFalse(code.contains("PaneByteWriter"), "\(path) is a second automation writer")
      }
    }
  }

  /// ⟲ review-i1b on c6c35589 (corc4's ruling): the pane's one other way in — its cursor-position report,
  /// which the pane builds from two numbers, never from bytes — is called from one App file only: the
  /// staged successor's headless terminal in `AgentLauncher+Successor`. With the pin above, no App file
  /// but the view's coordinator and `PaneInjector` writes bytes to a pane.
  func testOnlyTheStagedTerminalAnswersACursorReport() throws {
    let successor = "Sources/Orchestration/AgentLauncher+Successor.swift"
    for (path, code) in try Self.appSources() {
      let calls = code.components(separatedBy: "answerCursorPosition(").count - 1
      XCTAssertEqual(calls, path == successor ? 1 : 0, "\(path) answers a cursor report")
    }
    XCTAssertTrue(try Self.code(successor).contains("answerCursorPosition(row: row, column: column, within:"))
  }

  /// ⟲ The injector runs AgentSignalsCore's runner over the pane's monitor (`MonitorInjectionPane`, its
  /// drains and holds tested there), grants only the current lease holder, and writes through the pane's
  /// bounded write — past the keystroke tap (review-i1b B1, M5).
  func testTheInjectorRunsOverTheMonitorWithTheLeaseAndABoundedWrite() throws {
    let code = try Self.code(Self.injector)
    let inject = try Self.body(after: "func inject(", in: code)
    XCTAssertTrue(inject.contains("monitor: monitor, writer: SessionPaneWriter(pane: session)"))
    XCTAssertTrue(inject.contains("arbiter: { await arbiter.holds(lease) ? .granted : .busy(Self.notTheHolder) },"))
    XCTAssertTrue(inject.contains(".run(write, into: target, writeAhead: writeAhead)"))
    let write = try Self.body(after: "func write(_ bytes: Data, within seconds: TimeInterval) throws", in: code)
    XCTAssertTrue(write.contains("try pane.write(bytes, within: seconds)"))
    XCTAssertTrue(
      write.contains("catch PTYSessionError.writeTimedOut(let written) {\n      throw PaneWriteTimedOut(written: written)"),
      "a timeout is reported as one, so a paste cut short gets its closing marker (N2)")
    XCTAssertFalse(write.contains("try pane.write(bytes)\n"), "an unbounded write")
  }

  // MARK: #2, #4, #6 — the coordinator

  /// ⟲ Every write from the view goes through the router; only an admitted write reaches the pane, and
  /// the user's own input is reported before it is written (A10).
  func testTheCoordinatorRoutesEveryWriteAndTapsUserInputFirst() throws {
    let code = try Self.code(Self.store)
    let send = try Self.body(after: "func send(source: TerminalView, data: ArraySlice<UInt8>)", in: code)
    XCTAssertEqual(
      send.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
      ["let bytes = Data(data)", "if let kind = admitted(bytes), let whole = coalesced(bytes, kind: kind) { try? pane.write(whole) }"])
    let admits = try Self.body(after: "private func admitted(_ bytes: Data) -> PaneInputKind?", in: code)
    XCTAssertTrue(admits.contains("guard case .forward(let kind) = input.route(bytes) else { return nil }"))
    XCTAssertTrue(admits.contains("if kind.isUserInput { MainActor.assumeIsolated { onUserInput(kind) } }"))
  }

  /// ⟲ (review-i1b round 2, N4) A user paste goes to the PTY as one write: the coalescer holds its parts
  /// while the paste is open, and a paste with no end is let out at the end of the turn.
  func testAUserPasteIsOneWrite() throws {
    let code = try Self.code(Self.store)
    let coalesce = try Self.body(after: "private func coalesced(_ bytes: Data, kind: PaneInputKind) -> Data?", in: code)
    XCTAssertTrue(coalesce.contains("let whole = pastes.take(bytes, kind: kind, isInPasteAfter: input.isInPaste)"))
    XCTAssertTrue(coalesce.contains("guard let self, let rest = pastes.flush() else { return }"))
    XCTAssertTrue(coalesce.contains("try? pane.write(rest)"))
  }

  /// ⟲ (I28) Every frame is fed through the router's brackets; an adopted successor's frame is tagged
  /// when its sink runs (on the attaching thread, inside `attaching`), not when it is fed — a live frame
  /// delivered while the attach still runs is answered (I1c's rule) — and by its sequence against the
  /// headless terminal's bound (corc4's ruling).
  func testEveryFeedIsBracketedAndReplayIsTaggedAtTheSink() throws {
    let code = try Self.code(Self.store)
    let attach = try Self.body(after: "func attach(to view: TerminalView, answeredThrough: UInt64? = nil)", in: code)
    XCTAssertTrue(attach.contains("let replay = answeredThrough.map(FirstAttachReplay.init(answeredThrough:))"))
    XCTAssertFalse(attach.contains("feed(byteArray:"), "the sink feeds the view past the router")
    let tag = try XCTUnwrap(attach.range(of: "let isAnswered = replay?.isAnswered(frame.sequence) ?? false")).lowerBound
    let hop = try XCTUnwrap(attach.range(of: "DispatchQueue.main.async")).lowerBound
    XCTAssertTrue(tag < hop, "the replay tag is read after the hop to the main queue")
    XCTAssertTrue(attach.contains("self?.feed(bytes, isAnswered: isAnswered)"))
    XCTAssertTrue(attach.contains("if let replay { replay.attaching(focus) } else { focus() }"))
    let feed = try Self.body(after: "private func feed(_ bytes: ArraySlice<UInt8>, isAnswered: Bool)", in: code)
    let order = ["input.willFeed(isAnswered: isAnswered)", "terminalView.feed(byteArray: bytes)", "input.didFeed()"]
    let positions = try order.map { try XCTUnwrap(feed.range(of: $0), "no \($0)").lowerBound }
    XCTAssertEqual(positions, positions.sorted())
  }

  /// ⟲ A pane's lock applies before its view attaches, and an adopted successor's first attach drops
  /// its replay's answers; adopt's call (off the main actor) only marks the pane.
  func testTheLockAndReplayApplyBeforeTheViewAttaches() throws {
    let code = try Self.code(Self.store)
    let make = try Self.body(after: "private func makeView(for pane: SessionPane, cells: (columns: Int, rows: Int)?) -> TerminalView", in: code)
    let attach = try XCTUnwrap(make.range(of: "coordinator.attach(to: view, answeredThrough: firstReplays.take(pane.id))"))
    let lock = try XCTUnwrap(make.range(of: "coordinator.setInputLocked(lockedPanes.contains(pane.id))"))
    XCTAssertTrue(lock.lowerBound < attach.lowerBound, "the lock comes after the attach")
    XCTAssertTrue(make.contains("self?.inputObserver?.pane(pane.id, willReceive: input)"))
    let mark = try Self.body(
      after: "nonisolated func dropQueryAnswersInFirstReplay(of id: UUID, throughSequence sequence: UInt64)", in: code)
    XCTAssertEqual(mark.trimmingCharacters(in: .whitespacesAndNewlines), "firstReplays.insert(id, answeredThrough: sequence)")
  }

  // MARK: #1, #4, #5 — the signals service

  /// ⟲ The service is the keystroke tap's listener and the hub starts it.
  func testTheServiceListensToTheTapAndTheHubStartsIt() throws {
    let start = try Self.body(after: "func start()", in: Self.code(Self.service))
    XCTAssertTrue(start.contains("TerminalViewStore.shared.inputObserver = self"))
    let hub = try Self.body(after: "func start()", in: Self.code("Sources/Orchestration/Automation/AgentAutomationHub.swift"))
    XCTAssertTrue(hub.contains("signals.start()"))
  }

  /// ⟲ (I7) The input lock locks the pane's view and the injector's verdict, and the pane says why.
  func testTheInputLockLocksTheViewAndSaysWhy() throws {
    let lock = try Self.body(after: "func setInputLock(_ isLocked: Bool, pane: UUID)", in: Self.code(Self.service))
    XCTAssertTrue(lock.contains("TerminalViewStore.shared.setInputLocked(isLocked, pane: pane)"))
    XCTAssertTrue(lock.contains("monitors.holds.setInputLock(isLocked, pane: pane)"))
    XCTAssertTrue(lock.contains("hub.board.publish(Self.inputLockBanner, pane: pane)"))
    XCTAssertTrue(lock.contains("hub.board.clear(.inputLock, pane: pane)"))
  }

  /// ⟲ (review-i1b m14) Locking a pane locks its live view's coordinator too, not only views made later.
  func testLockingAPaneLocksItsLiveView() throws {
    let code = try Self.code(Self.store)
    let lock = try Self.body(after: "func setInputLocked(_ isLocked: Bool, pane id: UUID)", in: code)
    XCTAssertEqual(
      lock.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
      ["if isLocked { lockedPanes.insert(id) } else { lockedPanes.remove(id) }", "entries[id]?.coordinator.setInputLocked(isLocked)"])
  }

  /// ⟲ (review-i1b m13) The tap hands the user's own input to the monitors — recorded there, or kept
  /// for the pane's monitor to come (B5, tested in AgentSignalsCore) — with whether it only typed or erased
  /// text (lane-rsafe, review-rsafe MUST-1: an arrow, Esc or Tab never lets an empty box clear a draft), and whether
  /// it is Claude's send-now chord (lane-sendnow: an Enter in a Claude pane, a key in a Codex one) or Ctrl-X, a chord
  /// prefix that is no typed key to the owner's proof (review-sendnow MUST-2), and a Codex pane's screen as it goes in (CX3, D1).
  func testTheTapRecordsTheUsersInput() throws {
    let tap = try Self.body(after: "func pane(_ id: UUID, willReceive input: PaneInputKind)", in: Self.code(Self.service))
    XCTAssertEqual(
      tap.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
      [
        "guard input.isUserInput else { return }",
        "let codexLook = monitors.monitor(of: id)?.isCodex == true ? CodexOverlayLook(on: screen(of: id)) : nil",
        "guard let recorded = monitors.recordUserInput(pane: id, isSubmitKey: input == .enter, isSendNow: input == .sendNow, isChordPrefix: input == .chordPrefix, isTextEdit: input.isTextEdit, codexLook: codexLook) else { return }",
        "noteOwnerWaits(in: recorded.events, pane: id)",
        "deliver(recorded.events, pane: id, producedBy: recorded.monitor)",
      ])
  }

  /// ⟲ (review-i1a N1, MED-7) A permission or elicitation folded in a drain tells the turn ledger first,
  /// before the pane's snapshot or events go out (OrchestrationCore's OwnerWaitOrderTests show why).
  func testOwnerWaitsReachTheTurnLedgerBeforeAnythingIsPublished() throws {
    let service = try Self.code(Self.service)
    let finish = try Self.body(after: "private func finishPoll(", in: service)
    let steps = ["noteOwnerWaits(in: step.events, pane: pane)", "publishSnapshot(of: pane, signals: step.signals)", "deliver(step.events, pane: pane, producedBy: monitor)"]
    let positions = try steps.map { try XCTUnwrap(finish.range(of: $0), "no \($0)").lowerBound }
    XCTAssertEqual(positions, positions.sorted(), "the ledger hears of the wait after the pane was published")
    let note = try Self.body(after: "private func noteOwnerWaits(in events: [PaneSignalEvent], pane: UUID)", in: service)
    XCTAssertEqual(
      note.trimmingCharacters(in: .whitespacesAndNewlines),
      "if events.contains(where: \\.asksOwner) { hub.turnOrigins.waitsOnOwner(pane: pane) }")
  }

  func testAReplacedMonitorStillDeliversItsPollWithItsProducerIdentity() throws {
    let service = try Self.code(Self.service)
    let tick = try Self.body(after: "private func tick()", in: service)
    XCTAssertTrue(tick.contains("(monitor: monitor, step: monitor.poll("),
      "the result carries the exact monitor that performed the poll")
    let finish = try Self.body(after: "private func finishPoll(", in: service)
    XCTAssertTrue(finish.contains("guard monitors.monitor(of: pane) != nil else { continue }"))
    XCTAssertTrue(finish.contains("noteOwnerWaits(in: step.events, pane: pane)"))
    XCTAssertTrue(finish.contains("publishSnapshot(of: pane, signals: step.signals)"))
    XCTAssertTrue(finish.contains("deliver(step.events, pane: pane, producedBy: monitor)"))
    XCTAssertFalse(finish.contains("=== monitor else { continue }"))
  }

  /// ⟲ The hub stops the signals at quit, and the injector refuses an agent whose automation has reads
  /// only or none (review-i1a MED-6), whatever its own signals say.
  func testTheHubStopsTheSignalsAndTheInjectorAsksTheAgentsUse() throws {
    let hub = try Self.code("Sources/Orchestration/Automation/AgentAutomationHub.swift")
    XCTAssertEqual(try Self.body(after: "func stop()", in: hub).trimmingCharacters(in: .whitespacesAndNewlines), "signals.stop()")
    XCTAssertTrue(hub.contains("PaneInjector(signals: signals, registry: registry) { [unowned self] agent in"))
    let inject = try Self.body(after: "func inject(", in: Self.code(Self.injector))
    let refuse = try XCTUnwrap(inject.range(of: "if let refused = await automationUse(agent).reason { return .notWritten(refused) }"))
    let run = try XCTUnwrap(inject.range(of: ".run(write, into: target, writeAhead: writeAhead)"))
    XCTAssertTrue(refuse.lowerBound < run.lowerBound)
  }

  /// ⟲ (review-i1b B3, M2) The timer rolls the spools through the registry, before it polls.
  func testTheTimerRollsTheSharedSpoolsBeforeItPolls() throws {
    let tick = try Self.body(after: "private func tick()", in: Self.code(Self.service))
    let roll = try XCTUnwrap(tick.range(of: "monitors.rollSpools { Thread.sleep(forTimeInterval: SharedSpool.settleSeconds) }"))
    let poll = try XCTUnwrap(tick.range(of: "let results = watched.map { monitor in"))
    XCTAssertTrue(tick.contains("step: monitor.poll(readsCodexSubAgents: typedInto.contains(monitor.paneID))"))
    XCTAssertTrue(roll.lowerBound < poll.lowerBound)
  }

  /// ⟲ (I1b #5) The "Automation paused" banner goes through the board. Once the gate allows a version its launch left
  /// the writes out for, the same slot says a Relaunch uses it (lane-f6): `PausedVersionBanner`'s words, tested in
  /// OrchestrationCore.
  /// ⟲ review-anyver F3 (M1b): the service's verdict reads the pane's own write gate — its version's, then its
  /// self-check's (a changed contract) — never the version lists alone; the injector's drain does too (tested in
  /// AgentSignalsCore, `MonitorInjectionPane`).
  func testTheServicesVerdictReadsThePanesOwnGate() throws {
    let verdict = try Self.body(after: "func verdict(pane: UUID, kind: WriteKind", in: try Self.code(Self.service))
    XCTAssertTrue(verdict.contains("writeGate: current.signals.writeGate(signalSupport), terminal: current.signals.terminal,"))
    XCTAssertFalse(verdict.contains("signalSupport.writeGate("), "a gate that skips the pane's self-check")
  }

  /// ⟲ review-anyver LOW-2: the pane's signals take the launch's own team-hook fact — the parts its launch got — never
  /// the `--version` cache read again at watch time.
  func testTheWatchTakesTheLaunchsTeamHookFact() throws {
    let watch = try Self.body(after: "private func startWatching(", in: try Self.code(Self.service))
    XCTAssertTrue(watch.contains("hasTeamHooks: hub.planner.launchHasTeamHooks(agent))"))
    let planner = try Self.code("Sources/Orchestration/Automation/AgentAutomationLaunchPlanner.swift")
    let prepare = try Self.body(after: "func prepareLaunch(", in: planner)
    XCTAssertTrue(prepare.contains("hasTeamHooks: parts.teamHooks, cliVersion: version)"))
    XCTAssertTrue(
      try Self.body(after: "func launchHasTeamHooks(_ agent: AgentRef) -> Bool", in: planner)
        .contains("lock.withLock { launches[agent]?.hasTeamHooks ?? false }"))
  }

  func testThePausedBannerGoesThroughTheBoard() throws {
    let service = try Self.code(Self.service)
    let banner = try Self.body(after: "private func updatePausedBanner(", in: service)
    XCTAssertTrue(banner.contains("let hooksOff = agents[pane].flatMap { hub.planner.hooksOffNote($0) }"))
    XCTAssertTrue(
      banner.contains("guard let banner = PausedVersionBanner.banner(notice: notice, needsRelaunch: hub.needsRelaunch(pane: pane), hooksOff: hooksOff, provider: provider, hasConversation: hasConversation(pane: pane)) else {"))
    XCTAssertTrue(banner.contains("return hub.board.clear(.pausedVersion, pane: pane)"))
    XCTAssertTrue(banner.contains("hub.board.publish(banner, pane: pane)"))
    let publish = try Self.body(after: "private func publishSnapshot(", in: service)
    XCTAssertTrue(publish.contains("PausedVersionNotice(folded.noticeGate(signalSupport, now: Date()), provider: provider)"))
    XCTAssertTrue(publish.contains("let offer = provider == .codex && hub.needsRelaunch(pane: pane)"), "#87 gap 3: only Codex's banner re-checks on its own")
    XCTAssertTrue(publish.contains("? VersionRelaunch.words(for: provider, hasConversation: hasConversation(pane: pane)) : nil"))
    XCTAssertTrue(publish.contains("if snapshots[pane]?.pausedNotice != notice || relaunchOffers[pane] != offer {"))
    XCTAssertTrue(publish.contains("updatePausedBanner(notice, pane: pane)"))
    XCTAssertTrue(try Self.body(after: "private func leave(", in: service).contains("relaunchOffers[id] = nil"))
    XCTAssertTrue(service.contains("monitors.monitor(of: pane)?.current.signals.codexThread.hasConversation ?? false"), "#87: no pane, no proof")
    // V1h delta 4: a launch whose hooks the user's Claude settings turned off drains no signal, so its
    // note shows when the pane is first watched; the planner keeps it from the launch lookups.
    let watch = try Self.body(after: "private func startWatching(", in: service)
    XCTAssertTrue(watch.contains("if hub.planner.hooksOffNote(agent) != nil { updatePausedBanner(nil, pane: pane.id) }"))
    let planner = try Self.code("Sources/Orchestration/Automation/AgentAutomationLaunchPlanner.swift")
    let prepare = try Self.body(after: "func prepareLaunch(", in: planner)
    XCTAssertTrue(
      prepare.contains(
        "parts.hooks ? claudeHooks(subscription: subscription, launchDirectory: launchDirectory, waitingUpTo: wait).note : nil"))
    XCTAssertTrue(prepare.contains("lock.withLock { hooksNotes[agent] = hooksNote }"))
    XCTAssertFalse(service.contains("SignalSupport("), "the gate's lists are built in one place")
    XCTAssertTrue(service.contains("hub.planner.currentSettings.signalSupport"))
    let hub = try Self.code("Sources/Orchestration/Automation/AgentAutomationHub.swift")
    let relaunch = try Self.body(after: "func needsRelaunch(pane: UUID)", in: hub)
    XCTAssertTrue(
      relaunch.contains(
        "let reported = launcher?.subscription(of: pane).flatMap { signals.reportedVersion(pane: pane, provider: $0.provider) }"),
      "the generation's own version, for the pane's own CLI")
    XCTAssertTrue(relaunch.contains("return planner.needsRelaunch(of: agent, reported: reported)"))
    let reported = try Self.body(after: "func reportedVersion(pane: UUID, provider: Provider)", in: service)
    XCTAssertTrue(reported.contains("signals.provider == provider"), "a report never speaks for another CLI")
  }

  /// ⟲ (review-pol2 LOW-3) The drain looks for each Codex pane's rollout on the signals queue — again once
  /// one is followed, so a thread switch inside the CLI is followed too (`CodexRolloutFinder`, tested in
  /// OrchestrationCore) — and forgets the panes no longer watched. No App code picks a rollout itself. The
  /// finder reads each account's `thread_unload_delay_secs` from the CODEX_HOME its panes launch with
  /// (review-cx4, cx6 delta).
  func testTheDrainLooksForEachCodexPanesRollout() throws {
    let service = try Self.code(Self.service)
    XCTAssertTrue(
      service.contains(
        "private let rollouts = CodexRolloutFinder(\n"
          + "    codexHomes: AgentToolchainConfiguration.current.codexHomeByWorkspace,\n"
          + "    layerSkip: AgentToolchainConfiguration.current.codexLayerSkip)\n"))
    let drain = try Self.body(after: "queue.async", in: try Self.body(after: "private func tick()", in: service))
    XCTAssertTrue(
      drain.contains("rollouts.look(monitor, childPID: pid, isCurrent: isCurrent)"), drain)
    XCTAssertTrue(service.contains("codexRolloutLiveness(pane: pane, agent: agent, childPID: pid)"))
    let launcher = try Self.code("Sources/Orchestration/AgentLauncher+CodexConversation.swift")
    XCTAssertTrue(launcher.contains("processes.isRootRunning(ofPane: pane, agent: agent, root: root)"))
    XCTAssertTrue(drain.contains("rollouts.keep(Set(watched.map(\\.paneID)))"), drain)
    XCTAssertFalse(service.contains("pathsOfOpenRollouts"), "the App lists open rollouts itself")
    XCTAssertFalse(service.contains("followCLIFile("), "the App follows a file itself")
  }

  /// ⟲ CX8e: a Relaunch of a Codex session passes its effort from its rollout, with typing on only, and nothing about permissions. History's Resume carries nothing. The rule is `CodexRelaunchCarry`'s, in
  /// OrchestrationCore.
  func testARelaunchCarriesEffortOnly() throws {
    let launcher = try Self.code("Sources/Orchestration/AgentLauncher.swift")
    let effort = "isRelaunch && isCodex && automationArguments?.parts.writes == true ? codexRelaunchEffort(launch, subscription: subscription, model: model) : nil"
    XCTAssertTrue(launcher.contains(effort), "only a Relaunch, only a Codex pane, only with typing on")
    XCTAssertTrue(launcher.contains("automation: automationArguments, codexEffort: effort)"), "it goes on the launch")
    XCTAssertFalse(launcher.contains("codexPermissions"), "no permission word on a Relaunch or a Resume")
    XCTAssertTrue(launcher.contains("replacesCell: replacesCell, isRelaunch: !asNewAgent)"), "History's Resume is not a Relaunch")
  }

  /// ⟲ CX8e: the toggle going off reaches the pane's coordinator, each pane once, on the service's tick. With it off nothing observes the pane, so this is the only word it gets. The rule is `TypingOffWatch`'s and `RotationCoordinator.typingWentOff`'s.
  func testTheToggleGoingOffReachesTheCoordinator() throws {
    let rotation = try Self.code("Sources/Orchestration/Rotation/RotationService.swift")
    let tick = try Self.body(after: "private func tick()", in: rotation)
    XCTAssertTrue(tick.contains("typingOffWatch.update(off: Set(panes.map(\\.paneID).filter { hub.signals.isCodexTypingOff(pane: $0) }))"), tick)
    XCTAssertTrue(tick.contains("for pane in panes where wentOff.contains(pane.paneID) { agents[pane.agent.agentID]?.send(.typingWentOff) }"), tick)
    let agent = try Self.code("Sources/Orchestration/Rotation/RotationAgent.swift")
    XCTAssertTrue(agent.contains("case .typingWentOff: await coordinator.typingWentOff()"), "the agent's pipeline passes it on")
  }

  /// ⟲ CX8d: every look a rotation stands on can answer an unseen Enter for good, and the view says when a look reads across its own size change. The logic is in AgentSignalsCore and
  /// SessionRotation; these pin that the App uses it.
  func testTheLooksAreNotedAndTheViewReportsItsSizeChange() throws {
    let service = try Self.code(Self.service)
    let verdict = try Self.body(after: "func verdict(pane: UUID", in: service)
    XCTAssertTrue(verdict.contains("monitor.noteBoxLook(box)"), verdict)
    let unsent = try Self.body(after: "func unsentInput(pane: UUID)", in: service)
    XCTAssertTrue(unsent.contains("monitor.noteBoxLook(look)"), unsent)
    let across = try Self.body(after: "func isLookAcrossResize(pane: UUID)", in: service)
    XCTAssertTrue(across.contains("screen(of: pane)?.view?.isAcrossResize"), across)
    let store = try Self.code(Self.store)
    let sized = try Self.body(after: "func sizeChanged(source: TerminalView", in: store)
    XCTAssertTrue(sized.contains("lastSizeChange = ProcessInfo.processInfo.systemUptime"), sized)
    let facts = try Self.body(after: "func viewFacts(of view: TerminalView)", in: store)
    XCTAssertTrue(facts.contains("secondsSinceSizeChange: lastSizeChange.map"), facts)
    let adapter = try Self.code("Sources/Orchestration/Rotation/RotationPaneSeamsAdapter.swift")
    XCTAssertTrue(adapter.contains("await hub.signals.isLookAcrossResize(pane: pane)"), "the seam reaches the service")
    XCTAssertTrue(adapter.contains("await hub.signals.isCodexTypingOff(pane: pane)"), "the toggle's seam reaches the service")
    let off = try Self.body(after: "func isCodexTypingOff(pane: UUID)", in: service)
    XCTAssertTrue(off.contains("!signalSupport.isCodexWriteEnabled"), off)
    let plan = try Self.body(after: "func isCodexPlanModeShown(pane: UUID)", in: service)
    XCTAssertTrue(plan.contains("monitor.isCodex"), plan)
    XCTAssertTrue(plan.contains("CodexScreenReader.showsPlanMode(screen(of: pane), threadName: monitor.current.signals.codexThread.threadName)"), plan)
  }
}
