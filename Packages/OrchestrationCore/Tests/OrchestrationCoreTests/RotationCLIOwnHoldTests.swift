import AgentSignalsCore
import AgentStateCore
import CommandOSShell
import Darwin
import Foundation
import SessionPaneCore
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// lane-mark11 items 2 and 3, end to end over fake CLIs on real PTYs: what the CLI started for itself between the agent's turns holds the safe point before any request, and what
/// left the CLI's tree keeps the class of the tree it came from, read off the fake's tracked tree (`FakeCLIPanes.tree(of:)`) as the App reads its launcher's. Every child is bounded
/// and ended by `close()`.
final class RotationCLIOwnHoldTests: XCTestCase {
  private var harness: RotationFakeCLIHarness!
  private static let nonces = ["1111111111111111", "2222222222222222", "3333333333333333", "4444444444444444"]

  override func setUpWithError() throws {
    harness = try RotationFakeCLIHarness()
    harness.nonceList = Self.nonces
  }

  override func tearDown() {
    harness.close()
  }

  /// The fake's startup grace for a server it restarts between turns: shorter than the 1.5 s after its start lines at which `-idle.spawn` starts it, so that server is past the
  /// CLI's startup, as one restarted later in a real session is. Inside the CLI's first 15 s it is part of its start (lane-mark13 item 8a).
  private static let pastTheIdleSpawn: TimeInterval = 1

  // MARK: Scripts

  /// The predecessor answers its `enter`th Enter, run `run`'s handoff request, with that run's handoff.
  private func setUpHandoffTurn(_ run: Int, enter: Int) throws {
    let nonce = Self.nonces[2 * (run - 1)]
    let reply = [RotationTemplates.handoffBegin(nonce), "Goal: x.", "STATUS: done", RotationTemplates.handoffEnd(nonce)].joined(separator: "\n")
    try harness.write(
      try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "req\(run)", "prompt": RotationTemplates.handoffRequest(nonce: nonce)], generation: 1),
      to: "a-enter\(enter).lines")
    try harness.write(
      try harness.hook(["hook_event_name": "Stop", "prompt_id": "req\(run)", "last_assistant_message": reply, "background_tasks": []], generation: 1),
      to: "a-enter\(enter)-reply.lines")
  }

  /// Run `run`'s fresh session: its kickoff turn starts at once, and it confirms the handoff.
  private func setUpSuccessor(_ run: Int) throws {
    let generation = UInt64(run + 1)
    let name = RotationFakeCLIHarness.fakeName(of: try XCTUnwrap(Generation(rawValue: generation)))
    try harness.write(
      [
        try harness.hook(["hook_event_name": "SessionStart", "source": "startup"], generation: generation),
        try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "kick", "prompt": "Corc handoff: you are a fresh session"], generation: generation),
      ].joined(), to: "\(name)-start.lines")
    try harness.write(
      try harness.hook(
        ["hook_event_name": "Stop", "prompt_id": "kick", "last_assistant_message": RotationTemplates.readyLine(Self.nonces[2 * (run - 1) + 1]), "background_tasks": []],
        generation: generation),
      to: "\(name)-after-start.lines")
  }

  private var status: RotationStatus { harness.statuses.last ?? .nominal }

  private func describe() async -> String {
    var tree = ""
    if let predecessor = harness.pane(of: harness.predecessor) {
      let root = predecessor.pane.session.childPID
      tree = "; tree: \(ProtectedOperationScan.snapshot(root: root).map { "\($0.name)@\($0.pid)" }); orphans: \(harness.orphans(of: predecessor.pane))"
    }
    return "phases: \(await harness.coordinator.phaseHistory); status: \(status); looks: \(harness.looks); helpers: \(harness.helperLooks); "
      + "stop phase: \(harness.stopPhaseLooks); rollbacks: \(await harness.rollbackReasons()); writes: \(harness.writeOutcomes)" + tree
  }

  /// Whether any status so far shows a process banner naming `name`.
  private func isNamed(_ name: String) -> Bool {
    harness.statuses.contains { status in
      if case .backgroundProcesses(let named)? = status.wait { named.contains { $0.name == name } } else { false }
    }
  }

  // MARK: Item 3: a process from between turns holds before the request

  /// ⟲ lane-mark11 item 3 (review-mark3 S2), mutant "it holds only after a run went back": the CLI restarts a server between the agent's turns (born 1.5 s after the last turn's
  /// end, outside every turn and stamp), and it never ends. Rotate Now below the mark types no request: the banner holds in the hook's words with Rotate Anyway, tick after tick. Before,
  /// each episode typed its request, spent the handoff turn and 5 minutes, then went back. Rotate Anyway passes it: the rotation goes, and retire ends it with the old session.
  func testAServerRestartedBetweenTurnsHoldsBeforeTheRequestUntilRotateAnyway() async throws {
    harness.scanStartupGrace = Self.pastTheIdleSpawn
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    try harness.write("wait a-server.end", to: "a-idle.spawn")
    try setUpHandoffTurn(1, enter: 1)
    try setUpSuccessor(1)
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    var server: Int32?
    let isRunning = await harness.tick(
      until: {
        server = await self.harness.helpersInFlight(of: predecessor.pane).first { $0.cliOwn == .betweenTurns }?.pid
        return server != nil
      }, within: 15)
    let started = await describe()
    XCTAssertTrue(isRunning, "the server never started between turns: \(started)")
    let pid = try XCTUnwrap(server, started)
    // Two sightings 2 s apart before it holds (lane-mark12 item 12), as the agent's work.
    let seenTwice = Date().addingTimeInterval(ProtectedOperation.heldAfter + 0.5)
    _ = await harness.tick(until: { Date() >= seenTwice }, within: 5)

    await harness.tick(owner: .rotateNow)
    for _ in 0..<20 {
      await harness.tick()
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    let held = await describe()
    XCTAssertEqual(status.phase, .awaitingSafePoint, held)
    XCTAssertEqual(status.wait?.description, "Your CLI is still running perl. Corc rotates once it ends. Rotate Anyway goes on now and ends it with this session.", held)
    XCTAssertEqual(harness.writeOutcomes, [], "a handoff request typed while the server ran: \(held)")
    XCTAssertEqual(harness.helperLooks, [], "a run started: \(held)")
    XCTAssertFalse(isNamed("perl"), "named as the agent's work: \(held)")
    let banner = RotationBanners.display(status, facts: RotationBannerFacts(percent: nil, mode: .automatic), time: { _ in "" }).banner
    XCTAssertEqual(banner?.buttons.map(\.title), ["Rotate Anyway", "Cancel"], held)

    await harness.tick(owner: .rotateAnyway)
    let didRotate = await harness.tick(until: { self.status.phase == .rotated }, within: 40)
    let note = await describe()
    XCTAssertTrue(didRotate, note)
    let isGone = await harness.tick(until: { kill(pid, 0) != 0 }, within: 10)
    XCTAssertTrue(isGone, "Rotate Anyway passed it, and retire never ended it: \(note)")
  }

  /// ⟲ lane-mark13 item 1 (review-mark4 F1 at retire, from lane-mark4: a passed process's `git` born after the run's last look died at retire), mutant "retire signals git": the
  /// CLI restarts a server between the agent's turns, Rotate Now holds on it, and Rotate Anyway passes it. Right before retire, after the run's last look, the server starts `git`.
  /// Retire, through the App's own end (`AgentPaneProcesses.end(_:sparing:neverGit: .eachChild)`), leaves the server's whole tree running and its `git` unsignalled: a leak, never a
  /// kill. The old CLI itself waits for that `git` (lane-mark14 item 3), and ends once it is gone.
  func testRetireNeverSignalsAGitBornUnderAPassedProcessAfterTheLastLook() async throws {
    harness.scanStartupGrace = Self.pastTheIdleSpawn
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    try harness.write("git-wait a-git.go", to: "a-idle.spawn")
    try setUpHandoffTurn(1, enter: 1)
    try setUpSuccessor(1)
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    var server: Int32?
    let isRunning = await harness.tick(
      until: {
        server = await self.harness.helpersInFlight(of: predecessor.pane).first { $0.cliOwn == .betweenTurns }?.pid
        return server != nil
      }, within: 15)
    let started = await describe()
    XCTAssertTrue(isRunning, "the server never started between turns: \(started)")
    let pid = try XCTUnwrap(server, started)
    let seenTwice = Date().addingTimeInterval(ProtectedOperation.heldAfter + 0.5)
    _ = await harness.tick(until: { Date() >= seenTwice }, within: 5)
    await harness.tick(owner: .rotateNow)
    let isHeld = await harness.tick(until: { self.status.wait?.description.hasPrefix("Your CLI is still running perl.") == true }, within: 15)
    let held = await describe()
    XCTAssertTrue(isHeld, "Rotate Now never held on the server: \(held)")

    let harness = self.harness!
    let found = GitFound()
    harness.beforeRetire = {
      try? harness.write("", to: "a-git.go")
      for _ in 0..<250 {
        if let git = ProtectedOperationScan.snapshot(root: pid).first(where: { $0.name == "git" }) {
          found.set(ProcessStartIdentity.read(pid: git.pid))
          return
        }
        try? await Task.sleep(nanoseconds: 20_000_000)
      }
    }
    await harness.tick(owner: .rotateAnyway)
    let didRotate = await harness.tick(until: { self.status.phase == .rotated }, within: 40)
    let note = await describe()
    XCTAssertTrue(didRotate, note)
    let git = try XCTUnwrap(found.value, "the server never started git before retire: \(note)")
    XCTAssertTrue(git.isStillPresent, "retire killed the git born under the passed server: \(note)")
    XCTAssertEqual(kill(pid, 0), 0, "retire signalled the passed server while its git ran: \(note)")
    // lane-mark14 item 3: that git runs in the old CLI's tree, so retire leaves the CLI itself running while it does (its end could end that git). The App's close of the
    // replaced pane ends it once the git is gone (`AgentPaneProcesses.endKeepingGit`).
    let paneID = predecessor.pane.id
    XCTAssertTrue(harness.processes.isRootRunning(ofPane: paneID), "retire ended the old CLI while git ran in its tree: \(note)")
    let closed = Task { await harness.processes.endKeepingGit(paneID) }
    kill(git.pid, SIGKILL)
    let isRootEnded = await harness.tick(until: { harness.processes.root(of: harness.predecessor) == nil }, within: 15)
    _ = await closed.value
    XCTAssertTrue(isRootEnded, "the old CLI outlived its git: \(note)")
  }

  /// What `beforeRetire` found, read after the run.
  private final class GitFound: @unchecked Sendable {
    private let lock = NSLock()
    private var found: ProcessStartIdentity?
    var value: ProcessStartIdentity? { lock.withLock { found } }
    func set(_ value: ProcessStartIdentity?) { lock.withLock { found = value } }
  }

  // MARK: Item 2: what left the CLI's tree keeps the class of the tree it came from

  /// The owner's prompt (the predecessor's first Enter) and its turn's end.
  private func setUpOwnersTurn(_ prompt: String) throws {
    try harness.write(
      try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "own", "prompt": prompt], generation: 1), to: "a-enter1.lines")
    try harness.write(
      try harness.hook(["hook_event_name": "Stop", "prompt_id": "own", "last_assistant_message": "Started.", "background_tasks": []], generation: 1),
      to: "a-enter1-reply.lines")
  }

  /// ⟲ lane-mark11 item 2 (review-mark3 R4-4), mutant "an orphan of the agent's work is nobody's": the agent's Bash call starts a dev server under a wrapper that ends a second later,
  /// so launchd takes the server (`orphan-job`), off the tracked tree. It keeps the work rules: Rotate Now below the mark holds on it and names it, and types nothing. When the
  /// reading passes the mark, the run begins with it and stops it with the old session: "Corc stopped sleep.", and the kickoff names it. Unlisted, nothing held, and retire ended it
  /// unnamed.
  func testAnOrphanOfTheAgentsWorkHoldsAndStopsOnlyFromTheBeginList() async throws {
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    try setUpOwnersTurn("start the dev server")
    try harness.write("orphan-job", to: "a-enter1.spawn")
    try setUpHandoffTurn(1, enter: 2)
    try setUpSuccessor(1)
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    let root = predecessor.pane.session.childPID
    try predecessor.pane.write(Data("start the dev server\r".utf8))
    var job: Int32?
    let isOrphaned = await harness.tick(
      until: {
        job = self.harness.orphans(of: predecessor.pane).first?.process.pid
        let turns = await self.harness.turns(of: predecessor.pane)
        return job != nil && turns.windows.count >= 2 && !turns.isOpen && !ProtectedOperationScan.snapshot(root: root).contains { $0.parent == root && $0.name == "perl" }
      }, within: 20)
    let started = await describe()
    XCTAssertTrue(isOrphaned, "the job never left the tree: \(started)")
    let pid = try XCTUnwrap(job, started)

    await harness.tick(owner: .rotateNow)
    let isHeld = await harness.tick(until: { self.isNamed("sleep") }, within: 15)
    let held = await describe()
    XCTAssertTrue(isHeld, "Rotate Now never held on the orphaned job: \(held)")
    XCTAssertEqual(status.wait?.description, "Waiting for 1 background process.", held)
    XCTAssertEqual(harness.writeOutcomes, [], "a handoff request typed over the job: \(held)")
    let helpers = await harness.helpersInFlight(of: predecessor.pane)
    XCTAssertFalse(helpers.contains { $0.pid == pid }, "held as the CLI's own: \(held)")

    harness.setReadingFraction(0.95)
    let didRotate = await harness.tick(until: { self.status.phase == .rotated }, within: 40)
    let note = await describe()
    XCTAssertTrue(didRotate, note)
    XCTAssertEqual(status.stoppedNote, "Rotated at 95%. Corc stopped sleep.", note)
    XCTAssertTrue(harness.kickoffs.last?.contains("background process was still running: sleep.") ?? false, harness.kickoffs.last ?? "")
    let isGone = await harness.tick(until: { kill(pid, 0) != 0 }, within: 10)
    XCTAssertTrue(isGone, "the job outlived the rotation: \(note)")
  }

  /// ⟲ lane-mark12 item 2 (replaces lane-mark11's wait; headed-mark2 finding 5), mutants "a Stop hook's orphan is the agent's work" and "retire ends it": the owner's Stop hook at
  /// the turn's end runs a tree (hook → child → grandchild) that ends after a second and a half, but its grandchild runs on, off the tracked tree (`orphan-hook`). Retire spares it
  /// always, so nothing waits for it: Rotate Now goes with one request, no look and no banner names it, and the grandchild still runs after retire, unsignalled.
  func testAnOrphanOfTheOwnersStopHookIsNeverWaitedForAndOutlivesTheRotation() async throws {
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    try setUpOwnersTurn("run the tests")
    try harness.write("orphan-hook a-hook.end", to: "a-enter1-end.spawn")
    try setUpHandoffTurn(1, enter: 2)
    try setUpSuccessor(1)
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    let root = predecessor.pane.session.childPID
    try predecessor.pane.write(Data("run the tests\r".utf8))
    var leaf: Int32?
    let isOrphaned = await harness.tick(
      until: {
        leaf = self.harness.orphans(of: predecessor.pane).first?.process.pid
        return leaf != nil && !ProtectedOperationScan.snapshot(root: root).contains { $0.parent == root && $0.name == "perl" }
      }, within: 20)
    let started = await describe()
    XCTAssertTrue(isOrphaned, "the hook's last process never left the tree: \(started)")
    let pid = try XCTUnwrap(leaf, started)
    XCTAssertEqual(harness.writeOutcomes, [], started)

    await harness.tick(owner: .rotateNow)
    let didRotate = await harness.tick(until: { self.status.phase == .rotated }, within: 40)
    let note = await describe()
    XCTAssertTrue(didRotate, note)
    XCTAssertEqual(harness.writeOutcomes.count, 1, "one handoff request: \(note)")
    XCTAssertFalse(harness.stopPhaseLooks.contains { $0.contains("perl") }, "the Stop phase waited for the orphan: \(note)")
    XCTAssertFalse(harness.helperLooks.contains { $0.contains("perl") }, "the run waited for the orphan: \(note)")
    XCTAssertFalse(isNamed("perl"), "named as the agent's work: \(note)")
    XCTAssertFalse(harness.statuses.contains { $0.runWait != nil }, "a wait's words: \(note)")
    XCTAssertEqual(kill(pid, 0), 0, "retire ended the owner's orphaned hook: \(note)")
    XCTAssertNotNil(ProcessStartIdentity.read(pid: pid, parent: 1), "the orphan is no longer launchd's: \(note)")
  }

  /// ⟲ lane-mark12 items 1 and 7, mutant "a failed look spares nothing": on a live tree, through the harness's retire, which is now the App's (`RetireSparing`, then
  /// `AgentPaneProcesses.end(_:sparing:)`). The agent's orphaned job is in the mark run's begin list, and retire ends it when its look reads (the test above). When retire's look
  /// can't read, every recorded orphan is spared: the job outlives retire. Nothing is stopped unread: a leak, never a kill unasked.
  func testARetireLookThatCantReadSparesEveryOrphan() async throws {
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    try setUpOwnersTurn("start the dev server")
    try harness.write("orphan-job", to: "a-enter1.spawn")
    try setUpHandoffTurn(1, enter: 2)
    try setUpSuccessor(1)
    harness.retireLook = .fails
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    let root = predecessor.pane.session.childPID
    try predecessor.pane.write(Data("start the dev server\r".utf8))
    var job: Int32?
    let isOrphaned = await harness.tick(
      until: {
        job = self.harness.orphans(of: predecessor.pane).first?.process.pid
        let turns = await self.harness.turns(of: predecessor.pane)
        return job != nil && turns.windows.count >= 2 && !turns.isOpen && !ProtectedOperationScan.snapshot(root: root).contains { $0.parent == root && $0.name == "perl" }
      }, within: 20)
    let started = await describe()
    XCTAssertTrue(isOrphaned, "the job never left the tree: \(started)")
    let pid = try XCTUnwrap(job, started)

    harness.setReadingFraction(0.95)
    let didRotate = await harness.tick(until: { self.status.phase == .rotated }, within: 40)
    let note = await describe()
    XCTAssertTrue(didRotate, note)
    XCTAssertEqual(kill(pid, 0), 0, "retire ended an orphan its look never read: \(note)")
  }

  // MARK: lane-mark12 item 8: the Stop-phase wait ends quietly

  /// ⟲ lane-mark12 item 8 (headed-mark3 N2 and N5), mutant "the request goes at once": Rotate Now while the owner's Stop hook from the last turn's end runs. The run waits in its
  /// Stop-phase words, types nothing, and the hook ends; then the CLI prints for 2 s, as Claude does as its Stop phase ends. The request waits for the pane's quiet in the same run:
  /// held writes type nothing, no rollback, and one request goes. Live, the quiet rule held the request ("The session is still printing."), the run rolled back, and its retry typed
  /// the request 1-2 s later.
  func testTheRequestWaitsForThePanesQuietAfterTheStopHookEnds() async throws {
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    try setUpOwnersTurn("run the tests")
    try harness.write("sid-hook a-hook.end", to: "a-enter1-end.spawn")
    try harness.write("a-hook.end 2", to: "a.prints")
    try setUpHandoffTurn(1, enter: 2)
    try setUpSuccessor(1)
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    try predecessor.pane.write(Data("run the tests\r".utf8))
    let isRunning = await harness.tick(
      until: {
        let turns = await self.harness.turns(of: predecessor.pane)
        let tree = ProtectedOperationScan.snapshot(root: predecessor.pane.session.childPID)
        return turns.windows.count >= 2 && !turns.isOpen && !self.harness.observedStopPhase(in: tree, of: predecessor.pane, turns: turns).isEmpty
      }, within: 20)
    let started = await describe()
    XCTAssertTrue(isRunning, "the Stop hook never ran: \(started)")

    await harness.tick(owner: .rotateNow)
    let isWaiting = await harness.tick(until: { self.harness.stopPhaseLooks.filter { $0.contains("perl") }.count >= 2 }, within: 15)
    let waiting = await describe()
    XCTAssertTrue(isWaiting, "Rotate Now never waited for the Stop hook: \(waiting)")
    XCTAssertEqual(harness.writeOutcomes, [], "typed into the Stop phase: \(waiting)")

    try harness.write("", to: "a-hook.end")
    let didRotate = await harness.tick(until: { self.status.phase == .rotated }, within: 40)
    let note = await describe()
    XCTAssertTrue(didRotate, note)
    let reasons = await harness.rollbackReasons()
    XCTAssertEqual(reasons, [], note)
    XCTAssertEqual(harness.writeOutcomes.filter { $0.hasPrefix("recorded") }.count, 1, "one handoff request: \(note)")
    XCTAssertTrue(harness.writeOutcomes.contains { $0.contains("still printing") }, "the request never met the print: \(note)")
  }
}
