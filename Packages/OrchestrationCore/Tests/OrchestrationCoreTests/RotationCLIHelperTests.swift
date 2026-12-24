import AgentSignalsCore
import AgentStateCore
import Darwin
import Foundation
import SessionPaneCore
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// headed-89 U6, headed-mark H1-H2, end to end over fake CLIs on real PTYs: the owner's Claude Stop hook starts at the handoff turn's end as `node` → a nested `claude` → an MCP
/// server, a direct child of the CLI. Claude 2.1.318 starts it as the leader of a session of its own, just as it starts the Bash tool's shell, so only when it was born tells the two
/// apart (lane-mark6 item 1): what the CLI starts outside the agent's turns is its own. No banner names it, nothing holds on it, the mark never stops it, and the rotation waits for it
/// to end before the fresh session starts. The fake's `sid-hook` child has that shape (three `perl`s, the top one leading its own session), `hook` the older one (in the fake's own
/// group), and its `exec` child is a job leading its own session, as the Bash tool's is. Each fake's turn is 0.2 s long, so the harness tells them apart by 0.1 s
/// (`RotationFakeCLIHarness.fakeTurnEndLag`). Every child is bounded and ended by `close()`.
final class RotationCLIHelperTests: XCTestCase {
  private var harness: RotationFakeCLIHarness!
  private static let nonces = ["1111111111111111", "2222222222222222", "3333333333333333", "4444444444444444"]
  /// The hook's tree runs until this file exists (60 s at most).
  private static let hookEnd = "a-hook.end"

  override func setUpWithError() throws {
    harness = try RotationFakeCLIHarness()
    harness.nonceList = Self.nonces
  }

  override func tearDown() {
    harness.close()
  }

  // MARK: Scripts

  private func request(_ run: Int) -> String { RotationTemplates.handoffRequest(nonce: Self.nonces[2 * (run - 1)]) }

  /// The predecessor answers its Nth Enter (run N's handoff request) with run N's handoff.
  private func setUpHandoffTurn(_ run: Int) throws {
    let nonce = Self.nonces[2 * (run - 1)]
    let reply = [
      RotationTemplates.handoffBegin(nonce), "Goal: fix the parser.", "Next: step two.", "STATUS: done", RotationTemplates.handoffEnd(nonce),
    ].joined(separator: "\n")
    try harness.write(
      try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "req\(run)", "prompt": request(run)], generation: 1),
      to: "a-enter\(run).lines")
    try harness.write(
      try harness.hook(
        ["hook_event_name": "Stop", "prompt_id": "req\(run)", "last_assistant_message": reply, "background_tasks": []], generation: 1),
      to: "a-enter\(run)-reply.lines")
  }

  /// Run N's fresh session (generation N + 1): its kickoff turn starts at once, and it confirms the handoff.
  private func setUpSuccessor(_ run: Int) throws {
    let generation = UInt64(run + 1)
    let name = RotationFakeCLIHarness.fakeName(of: try XCTUnwrap(Generation(rawValue: generation)))
    try harness.write(
      [
        try harness.hook(["hook_event_name": "SessionStart", "source": "startup"], generation: generation),
        try harness.hook(
          ["hook_event_name": "UserPromptSubmit", "prompt_id": "kick", "prompt": "Corc handoff: you are a fresh session"],
          generation: generation),
      ].joined(), to: "\(name)-start.lines")
    try harness.write(
      try harness.hook(
        ["hook_event_name": "Stop", "prompt_id": "kick",
         "last_assistant_message": RotationTemplates.readyLine(Self.nonces[2 * (run - 1) + 1]), "background_tasks": []],
        generation: generation),
      to: "\(name)-after-start.lines")
  }

  /// A shebang hook, as `/bin/sh -c <script>` runs one: `/bin/bash hook.sh` (review-mark P1), until `hookEnd` exists (60 s at most).
  private func writeShebangHook() throws -> String {
    let script = harness.file("hook.sh")
    let end = harness.file(Self.hookEnd).path
    try "#!/bin/bash\nfor i in $(/usr/bin/seq 1 600); do [ -e '\(end)' ] && exit 0; /bin/sleep 0.1; done\n".write(
      to: script, atomically: true, encoding: .utf8)
    XCTAssertEqual(chmod(script.path, 0o755), 0)
    return script.path
  }

  private var status: RotationStatus { harness.statuses.last ?? .nominal }

  private func describe() async -> String {
    var tree = ""
    if let predecessor = harness.pane(of: harness.predecessor) {
      let root = predecessor.pane.session.childPID
      tree = "; tree: \(ProtectedOperationScan.snapshot(root: root).map { "\($0.name)@\($0.startMicroseconds)" }); "
        + "turns: \(await harness.turns(of: predecessor.pane).windows)"
    }
    return "phases: \(await harness.coordinator.phaseHistory); status: \(status); looks: \(harness.looks); helpers: \(harness.helperLooks); "
      + "rollbacks: \(await harness.rollbackReasons()); writes: \(harness.writeOutcomes)" + tree
  }

  /// Whether any status so far shows a process banner, or one that keeps starting, naming `name`.
  private func isNamed(_ name: String) -> Bool {
    harness.statuses.contains { status in
      switch status.wait {
      case .backgroundProcesses(let named)?, .processesKeepStarting(let named)?: named.contains { $0.name == name }
      default: false
      }
    }
  }

  /// The hook's top process while it runs: the CLI's own direct child the wait looks at.
  private func hookTop(named name: String, of pane: SessionPane) async -> Int32? {
    await harness.helpersInFlight(of: pane).first { $0.name == name }?.pid
  }

  /// What a run that waited for a hook did while it ran.
  private struct Waited {
    let didRotate: Bool
    /// Fresh sessions launched, and cells taken, while the hook still ran: none, when the run waited before its launch.
    let launchedWhileItRan: Int
    let adoptedWhileItRan: Int
    let hook: Int32?
    /// The hook still ran when it was told to end: nothing had stopped it.
    let ranUntilTold: Bool
  }

  /// The run's looks so far that found a process named `name`: at what the CLI started for itself, and, with `isStopPhase`, before it types (lane-mark6 item 7).
  private func looks(at name: String, isStopPhase: Bool = false) -> Int {
    (harness.helperLooks + (isStopPhase ? harness.stopPhaseLooks : [])).filter { $0.contains(name) }.count
  }

  /// Ticks until the rotation is done. Once the run has looked at the hook `looks` times, the hook ends by itself.
  private func rotateEndingTheHook(
    named name: String = "perl", after looks: Int, isStopPhase: Bool = false, pane: SessionPane, within seconds: TimeInterval = 40
  ) async throws -> Waited {
    var hook: Int32?
    var launchedWhileItRan = 0
    var adoptedWhileItRan = 0
    var ranUntilTold = false
    var isTold = false
    let didRotate = await harness.tick(
      until: {
        if hook == nil { hook = await self.hookTop(named: name, of: pane) }
        if let hook, kill(hook, 0) == 0 {
          launchedWhileItRan = max(launchedWhileItRan, self.harness.kickoffs.count)
          adoptedWhileItRan = max(adoptedWhileItRan, self.harness.adopted)
        }
        if !isTold, self.looks(at: name, isStopPhase: isStopPhase) >= looks {
          ranUntilTold = hook.map { kill($0, 0) == 0 } ?? false
          try? self.harness.write("", to: Self.hookEnd)
          isTold = true
        }
        return self.status.phase == .rotated
      }, within: seconds)
    return Waited(
      didRotate: didRotate, launchedWhileItRan: launchedWhileItRan, adoptedWhileItRan: adoptedWhileItRan, hook: hook, ranUntilTold: ranUntilTold)
  }

  // MARK: Below the mark

  /// ⟲ (a), (b), H2. Mutants "no wait before the launch" and "the group makes the helper". Rotate Now below the mark, and a hook starts at the handoff turn's end: as Claude 2.1.318
  /// starts one (its own session), as older Claude did (the CLI's group), and a shebang script `/bin/sh -c` ran (`/bin/bash hook.sh`). No banner names it and nothing rolls back: the
  /// run waits for it before the fresh session starts, and launches only once it has ended by itself. Every look at the background processes holds nothing.
  func testBelowTheMarkTheCLIsHookHoldsNothingAndTheRotationWaitsForIt() async throws {
    for shape in ["sid-hook", "hook", "bash"] {
      harness.close()
      harness = try RotationFakeCLIHarness()
      harness.nonceList = Self.nonces
      let spawn = shape == "bash" ? "own /bin/bash \(try writeShebangHook())" : "\(shape) \(Self.hookEnd)"
      let name = shape == "bash" ? "bash" : "perl"
      try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
      try setUpHandoffTurn(1)
      try harness.write(spawn, to: "a-enter1-end.spawn")
      try setUpSuccessor(1)
      try await harness.startPredecessor()
      harness.makeCoordinator()
      await harness.coordinator.load()
      let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
      await harness.tick(owner: .rotateNow)

      let ended = try await rotateEndingTheHook(named: name, after: 2, pane: predecessor.pane)

      let note = "\(shape): \(await describe())"
      XCTAssertTrue(ended.didRotate, note)
      XCTAssertNotNil(ended.hook, "the hook never ran: \(note)")
      XCTAssertTrue(ended.ranUntilTold, "the hook had ended before the run waited for it: \(note)")
      XCTAssertEqual(ended.launchedWhileItRan, 0, "a fresh session launched while the hook ran: \(note)")
      XCTAssertEqual(ended.adoptedWhileItRan, 0, "the fresh session took the cell while the hook ran: \(note)")
      let reasons = await harness.rollbackReasons()
      XCTAssertEqual(reasons, [], note)
      XCTAssertFalse(isNamed(name), "a banner named the CLI's own hook: \(note)")
      XCTAssertFalse(harness.looks.isEmpty, "the cutover never looked")
      XCTAssertTrue(harness.looks.allSatisfy { $0.holding.isEmpty }, note)
      XCTAssertGreaterThanOrEqual(harness.helperLooks.filter { $0.contains(name) }.count, 2, "the run never waited: \(note)")
      XCTAssertEqual(harness.helperLooks.last, [], "the run went on while the hook ran: \(note)")
      XCTAssertEqual(harness.kickoffs.count, 1)
      XCTAssertFalse(harness.kickoffs.last?.contains("still running") ?? true, harness.kickoffs.last ?? "")
      XCTAssertNil(status.stoppedNote)
    }
  }

  /// ⟲ (a) Both on one real tree, each leading its own session: the handoff turn starts a job mid-turn, and the CLI's hook starts at that turn's end. The job holds and its banner
  /// names it; the hook is named nowhere, and the run waited for it before its launch. Mutant "every direct child is the CLI's": the job no longer holds.
  func testAJobBornMidTurnStillHoldsBesideTheCLIsHook() async throws {
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    try setUpHandoffTurn(1)
    try harness.write("exec /bin/sleep 60", to: "a-enter1.spawn")
    try harness.write("sid-hook \(Self.hookEnd)", to: "a-enter1-end.spawn")
    try setUpSuccessor(1)
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    await harness.tick(owner: .rotateNow)

    let didRollBack = await harness.tick(
      until: {
        if self.harness.helperLooks.filter({ $0.contains("perl") }).count >= 2 { try? self.harness.write("", to: Self.hookEnd) }
        return await self.harness.rollbackReasons().count == 1
      }, within: 40)

    let note = await describe()
    XCTAssertTrue(didRollBack, note)
    let reasons = await harness.rollbackReasons()
    XCTAssertEqual(reasons, ["background processes started during the handoff: sleep"], note)
    guard case .backgroundProcesses(let named)? = status.wait else { return XCTFail(note) }
    XCTAssertEqual(named.map(\.name), ["sleep"], note)
    XCTAssertFalse(isNamed("perl"), note)
    XCTAssertGreaterThanOrEqual(harness.helperLooks.filter { $0 == ["perl"] }.count, 2, "the run never waited for the hook: \(note)")
    XCTAssertEqual(harness.adopted, 0)
  }

  /// ⟲ (e), mutant "a lazy server is the CLI's": a server the agent's turn starts, in the CLI's own group, is the agent's work, as on main. It holds below the mark, and its banner
  /// names it.
  func testALazyServerBornMidTurnIsWork() async throws {
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    try setUpHandoffTurn(1)
    try harness.write("own /bin/sleep 60", to: "a-enter1.spawn")
    try setUpSuccessor(1)
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    await harness.tick(owner: .rotateNow)

    let didRollBack = await harness.tick(until: { await self.harness.rollbackReasons().count == 1 }, within: 40)

    let note = await describe()
    XCTAssertTrue(didRollBack, note)
    let reasons = await harness.rollbackReasons()
    XCTAssertEqual(reasons, ["background processes started during the handoff: sleep"], note)
    XCTAssertTrue(isNamed("sleep"), note)
    XCTAssertTrue(harness.helperLooks.allSatisfy { !$0.contains("sleep") }, "the run waited for the server as the CLI's: \(note)")
  }

  // MARK: At the mark

  /// ⟲ U6's own run, at the mark, and (d) a second mark run after a rollback. Rotate Now goes back for a job the handoff turn started, which its banner names. Then the reading passes
  /// the mark: the next run began with that job, so it is that run's to stop. The 2.1.318 hook starts at that run's handoff turn's end. The run waits for it before its launch, and the
  /// mark never stops it: it still runs when told to end. The job stops with the old session, and the kickoff and the owner's line name it alone. Mutant "the group makes the helper":
  /// the hook is a late process, held after two looks, and the run goes back.
  func testAtTheMarkTheBeginListStopsTheJobAndTheRunWaitsForTheHook() async throws {
    harness.successorLimit = 2
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    for run in 1...2 {
      try setUpHandoffTurn(run)
      try setUpSuccessor(run)
    }
    try harness.write("exec /bin/sleep 60", to: "a-enter1.spawn")
    try harness.write("sid-hook \(Self.hookEnd)", to: "a-enter2-end.spawn")
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    await harness.tick(owner: .rotateNow)
    let didRollBack = await harness.tick(until: { await self.harness.rollbackReasons().count == 1 }, within: 40)
    let first = await describe()
    XCTAssertTrue(didRollBack, first)
    let found = await harness.backgroundProcesses(of: predecessor.pane)
    let job = try XCTUnwrap(found.first { $0.name == "sleep" }?.pid, first)

    harness.setReadingFraction(0.95)
    let ended = try await rotateEndingTheHook(after: 2, pane: predecessor.pane)

    let note = await describe()
    XCTAssertTrue(ended.didRotate, note)
    XCTAssertNotNil(ended.hook, "the hook never ran: \(note)")
    XCTAssertTrue(ended.ranUntilTold, "the mark stopped the hook, or it never waited: \(note)")
    XCTAssertEqual(ended.launchedWhileItRan, 1, "a fresh session launched while the hook ran: \(note)")
    XCTAssertEqual(ended.adoptedWhileItRan, 0, "the fresh session took the cell while the hook ran: \(note)")
    XCTAssertEqual(status.stoppedNote, "Rotated at 95%. Corc stopped sleep.", note)
    let kickoff = harness.kickoffs.last ?? ""
    XCTAssertTrue(kickoff.contains("background process was still running: sleep."), kickoff)
    XCTAssertFalse(kickoff.contains("perl"), kickoff)
    XCTAssertFalse(isNamed("perl"), note)
    let reasons = await harness.rollbackReasons()
    XCTAssertEqual(reasons, ["background processes started during the handoff: sleep"], note)
    let isGone = await harness.tick(until: { kill(job, 0) != 0 }, within: 10)
    XCTAssertTrue(isGone, "the job outlived the rotation")
  }

  /// ⟲ lane-mark7 item 2, mutant "no tool calls": the App's own margin on Claude (2 s), and a handoff turn whose Bash call starts a job in the background and returns, 0.25 s before
  /// the turn's `Stop`: in the turn's last 2 s, but inside the call (`PreToolUse` before the job, `PostToolUse` after it). It is the agent's work. Below the mark it holds: the run goes
  /// back, and the banner names it. At the mark the next run begins with it, and stops it with the old session. The 2.1.318 hook at that run's turn end is the CLI's own: the run
  /// waits for it, and the mark never stops it. With no tool rule the job would be the CLI's own, so the first run would wait for it, never go back, and the mark could never stop it.
  func testAJobBornInsideTheHandoffTurnsBashCallIsWorkInItsLastTwoSeconds() async throws {
    harness.turnEndLag = nil
    harness.successorLimit = 2
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    for run in 1...2 {
      try setUpHandoffTurn(run)
      try setUpSuccessor(run)
    }
    try harness.write(
      [
        try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "req1", "prompt": request(1)], generation: 1),
        try harness.hook(["hook_event_name": "PreToolUse", "tool_name": "Bash", "prompt_id": "req1"], generation: 1),
      ].joined(), to: "a-enter1.lines")
    try harness.write(try harness.hook(["hook_event_name": "PostToolUse", "tool_name": "Bash", "prompt_id": "req1"], generation: 1), to: "a-enter1-tool.lines")
    try harness.write("exec /bin/sleep 60", to: "a-enter1.spawn")
    try harness.write("sid-hook \(Self.hookEnd)", to: "a-enter2-end.spawn")
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    await harness.tick(owner: .rotateNow)
    let didRollBack = await harness.tick(until: { await self.harness.rollbackReasons().count == 1 }, within: 40)
    let first = await describe()
    XCTAssertTrue(didRollBack, first)
    let turns = await harness.turns(of: predecessor.pane)
    let call = try XCTUnwrap(turns.windows.last?.toolCalls.first, first)
    let end = try XCTUnwrap(turns.windows.last?.end, first)
    XCTAssertLessThan(end.timeIntervalSince(call.end), ProtectedOperationScan.claudeTurnEndLag, "the call ended in the turn's last 2 s: \(first)")
    XCTAssertEqual(turns.provider, .claude)
    XCTAssertTrue(isNamed("sleep"), first)
    let found = await harness.backgroundProcesses(of: predecessor.pane)
    let job = try XCTUnwrap(found.first { $0.name == "sleep" }?.pid, first)

    harness.setReadingFraction(0.95)
    let ended = try await rotateEndingTheHook(after: 2, pane: predecessor.pane)

    let note = await describe()
    XCTAssertTrue(ended.didRotate, note)
    XCTAssertNotNil(ended.hook, "the hook never ran: \(note)")
    XCTAssertTrue(ended.ranUntilTold, "the mark stopped the hook, or it never waited: \(note)")
    XCTAssertEqual(status.stoppedNote, "Rotated at 95%. Corc stopped sleep.", note)
    XCTAssertFalse(isNamed("perl"), note)
    let reasons = await harness.rollbackReasons()
    XCTAssertEqual(reasons, ["background processes started during the handoff: sleep"], note)
    let isGone = await harness.tick(until: { kill(job, 0) != 0 }, within: 10)
    XCTAssertTrue(isGone, "the job outlived the rotation")
  }

  /// ⟲ lane-mark9 items 1 and 6, on a live tree at the App's own margins (`useTheAppsMargins`: 2 s Stop phase, a second's hook reach, every line with its helper's birth, turns of
  /// about 3 s). The handoff turn's agent first tries a `Write` that the owner's PreToolUse hook denies (its `PreToolUse`, never a `PostToolUse`), then runs a background job in a
  /// Bash call of its own (`tool_use_id`) 1.5 s before its `Stop`, outside every stamp's reach. The job is the agent's work: below the mark Rotate Now goes back for it and names
  /// it. At the mark the next run begins with it and stops it with the old session; the 2.1.318 hook at that run's turn end is the CLI's own, waited for, never stopped. Before
  /// lane-mark9 the denied call's stretch was dropped at `Stop`, the job read as born between turns, no run held for it, and retire ended it unasked.
  func testADeniedCallThenAJobBeforeStopIsWorkOnALiveTree() async throws {
    harness.useTheAppsMargins(spawnAfter: 1.5, replyAfter: 1.5)
    harness.successorLimit = 2
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    for run in 1...2 {
      try setUpHandoffTurn(run)
      try setUpSuccessor(run)
    }
    try harness.write(
      [
        try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "req1", "prompt": request(1)], generation: 1),
        try harness.hook(
          ["hook_event_name": "PreToolUse", "tool_name": "Write", "prompt_id": "req1", "tool_use_id": "toolu_FAKE_DENIED"], generation: 1),
      ].joined(), to: "a-enter1.lines")
    try harness.write("exec /bin/sleep 60", to: "a-enter1.spawn")
    try harness.write("sid-hook \(Self.hookEnd)", to: "a-enter2-end.spawn")
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    // In the CLI's first 15 s, after its first prompt: what the handoff turn starts is placed by the windows (lane-mark11 item 1).
    await harness.tick(owner: .rotateNow)
    let didRollBack = await harness.tick(until: { await self.harness.rollbackReasons().count == 1 }, within: 40)
    let first = await describe()
    XCTAssertTrue(didRollBack, first)
    let turns = await harness.turns(of: predecessor.pane)
    let end = try XCTUnwrap(turns.windows.last?.end, first)
    let tree = ProtectedOperationScan.snapshot(root: predecessor.pane.session.childPID)
    let born = try XCTUnwrap(tree.first { $0.name == "sleep" }, first)
    let before = end.timeIntervalSince(ProtectedOperationScan.birth(of: born))
    XCTAssertGreaterThan(before, 1.1, "the job is outside the Stop stamp's reach: \(first)")
    XCTAssertLessThan(before, ProtectedOperationScan.claudeTurnEndLag, "the job is in the turn's last 2 s: \(first)")
    XCTAssertTrue(
      turns.windows.last?.toolCalls.contains { $0.end == end.addingTimeInterval(-AgentTurnWindows.toolCallEndMargin) } ?? false,
      "the denied call runs to the turn's end: \(first)")
    XCTAssertTrue(isNamed("sleep"), first)
    let found = await harness.backgroundProcesses(of: predecessor.pane)
    let job = try XCTUnwrap(found.first { $0.name == "sleep" }?.pid, first)

    harness.setReadingFraction(0.95)
    let ended = try await rotateEndingTheHook(after: 2, pane: predecessor.pane, within: 60)

    let note = await describe()
    XCTAssertTrue(ended.didRotate, note)
    XCTAssertNotNil(ended.hook, "the hook never ran: \(note)")
    XCTAssertTrue(ended.ranUntilTold, "the mark stopped the hook, or it never waited: \(note)")
    XCTAssertEqual(status.stoppedNote, "Rotated at 95%. Corc stopped sleep.", note)
    XCTAssertFalse(isNamed("perl"), note)
    let reasons = await harness.rollbackReasons()
    XCTAssertEqual(reasons, ["background processes started during the handoff: sleep"], note)
    let isGone = await harness.tick(until: { kill(job, 0) != 0 }, within: 10)
    XCTAssertTrue(isGone, "the job outlived the rotation")
  }

  /// ⟲ lane-mark10 item 1, headed-mark2 M7's live kill, on a live tree at the App's own margins: the agent's `Bash` with `run_in_background` ends its call (`PostToolUse`), and its
  /// shell is born a moment AFTER that end, outside every call; the agent's one-line reply ends the turn 1.7 s later. The job (bash → sleep) is the agent's work by its turn: Rotate
  /// Now below the mark holds on it and names it ("Waiting for 1 background process", sleep). At the mark the run begins with it and stops it with the old session. Live on f8089200
  /// it was the CLI's own between turns: the launch waited 60 s for "zsh", and retire ended it unnamed.
  func testABackgroundJobBornJustAfterItsCallIsWorkOnALiveTree() async throws {
    harness.useTheAppsMargins(spawnAfter: 1.5, replyAfter: 1.7)
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    let call: [String: Any] = ["tool_name": "Bash", "prompt_id": "own", "tool_use_id": "toolu_M7_BACKGROUND"]
    try harness.write(
      [
        try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "own", "prompt": "start sleep 200 in the background"], generation: 1),
        try harness.hook(call.merging(["hook_event_name": "PreToolUse"]) { $1 }, generation: 1),
      ].joined(), to: "a-enter1.lines")
    try harness.write(try harness.hook(call.merging(["hook_event_name": "PostToolUse"]) { $1 }, generation: 1), to: "a-enter1-before.lines")
    try harness.write("shell /bin/sleep 60", to: "a-enter1.spawn")
    try harness.write(
      try harness.hook(["hook_event_name": "Stop", "prompt_id": "own", "last_assistant_message": "Started sleep.", "background_tasks": []], generation: 1),
      to: "a-enter1-reply.lines")
    let nonce = Self.nonces[0]
    let reply = [RotationTemplates.handoffBegin(nonce), "Goal: x.", "STATUS: done", RotationTemplates.handoffEnd(nonce)].joined(separator: "\n")
    try harness.write(
      try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "req", "prompt": RotationTemplates.handoffRequest(nonce: nonce)], generation: 1),
      to: "a-enter2.lines")
    try harness.write(
      try harness.hook(["hook_event_name": "Stop", "prompt_id": "req", "last_assistant_message": reply, "background_tasks": []], generation: 1),
      to: "a-enter2-reply.lines")
    try setUpSuccessor(1)
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    // In the CLI's first 15 s, after its first prompt: what the owner's turn starts is placed by the windows (lane-mark11 item 1).
    try predecessor.pane.write(Data("start sleep 200 in the background\r".utf8))
    let isOver = await harness.tick(
      until: {
        let turns = await self.harness.turns(of: predecessor.pane)
        return turns.windows.count >= 2 && !turns.isOpen
      },
      within: 15)
    let started = await describe()
    XCTAssertTrue(isOver, started)
    let turns = await harness.turns(of: predecessor.pane)
    let turn = try XCTUnwrap(turns.windows.last, started)
    let end = try XCTUnwrap(turn.end, started)
    let callEnd = try XCTUnwrap(turn.toolCalls.last?.end, started)
    let tree = ProtectedOperationScan.snapshot(root: predecessor.pane.session.childPID)
    let shell = try XCTUnwrap(tree.first { $0.name == "bash" && $0.parent == predecessor.pane.session.childPID }, started)
    let born = ProtectedOperationScan.birth(of: shell)
    XCTAssertGreaterThan(born, callEnd, "the shell is born after its call's PostToolUse: \(started)")
    // lane-mark11 item 4b: the live M7 order, a child born moments after its PostToolUse's birth. The fake's line is born 50 ms before it is written and its children start after
    // the write, so here that is 50 ms and a fork, where live it was 5 ms: the same order, and inside a born stamp's reach of it (no PostToolUse is a stamp).
    XCTAssertLessThan(born.timeIntervalSince(callEnd), AgentTurnWindows.claudeHookReach.bornAfter, "moments after its PostToolUse's birth: \(started)")
    XCTAssertGreaterThan(end.timeIntervalSince(born), 1.2, "the shell is born more than a second before Stop: \(started)")
    XCTAssertTrue(turn.isEndBorn, "the Stop line carries its helper's birth: \(started)")
    let cli = try XCTUnwrap(tree.first { $0.pid == predecessor.pane.session.childPID }, started)
    XCTAssertLessThan(born.timeIntervalSince(ProtectedOperationScan.birth(of: cli)), ProtectedOperationScan.startupGrace, "in the CLI's first 15 s: \(started)")

    await harness.tick(owner: .rotateNow)
    let isHeld = await harness.tick(until: { self.isNamed("sleep") }, within: 15)
    let held = await describe()
    XCTAssertTrue(isHeld, "Rotate Now never held on the job: \(held)")
    XCTAssertEqual(harness.kickoffs.count, 0, held)
    let found = await harness.backgroundProcesses(of: predecessor.pane)
    let job = try XCTUnwrap(found.first { $0.name == "sleep" }?.pid, held)
    let helpers = await harness.helpersInFlight(of: predecessor.pane)
    XCTAssertEqual(helpers, [], "the job read as the CLI's own: \(held)")

    harness.setReadingFraction(0.95)
    let didRotate = await harness.tick(until: { self.status.phase == .rotated }, within: 40)

    let note = await describe()
    XCTAssertTrue(didRotate, note)
    XCTAssertEqual(status.stoppedNote, "Rotated at 95%. Corc stopped sleep.", note)
    XCTAssertTrue(harness.kickoffs.last?.contains("sleep") ?? false, "the kickoff never named the job: \(note)")
    let isGone = await harness.tick(until: { kill(job, 0) != 0 }, within: 10)
    XCTAssertTrue(isGone, "the job outlived the rotation")
  }

  /// ⟲ lane-mark10 item 2, headed-mark2 M1b, on a live tree at the App's own margins and its 15 s startup grace. A rotation's fresh session (generation 2) gets its kickoff as its
  /// first prompt at once, and the owner's long Stop hook starts at that kickoff turn's end, under a second after its launch. Rotate Now on that session waits for it before it
  /// types: "Waiting for your CLI to finish perl. Corc asks for a handoff after.", with nothing typed, until the hook ends by itself. Live on f8089200 the hook read as a startup
  /// child: the run went straight to its request, and only the injection guard caught it ("The session is still printing.").
  func testAFreshSessionsKickoffStopHookHoldsRotateNowsRequest() async throws {
    harness.useTheAppsMargins(spawnAfter: 1.5, replyAfter: 1.5)
    harness.successorLimit = 2
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    try setUpHandoffTurn(1)
    try setUpSuccessor(1)
    try harness.write("sid-hook \(Self.hookEnd)", to: "b-after-start.spawn")
    let nonce = Self.nonces[2]
    let reply = [RotationTemplates.handoffBegin(nonce), "Goal: x.", "STATUS: done", RotationTemplates.handoffEnd(nonce)].joined(separator: "\n")
    try harness.write(
      try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "req2", "prompt": request(2)], generation: 2), to: "b-enter1.lines")
    try harness.write(
      try harness.hook(["hook_event_name": "Stop", "prompt_id": "req2", "last_assistant_message": reply, "background_tasks": []], generation: 2),
      to: "b-enter1-reply.lines")
    try setUpSuccessor(2)
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    await harness.tick(owner: .rotateNow)
    let didRotate = await harness.tick(until: { self.status.phase == .rotated && self.harness.kickoffs.count == 1 }, within: 40)
    let first = await describe()
    XCTAssertTrue(didRotate, first)
    let fresh = try XCTUnwrap(harness.pane(of: harness.successor), first)
    let root = fresh.pane.session.childPID
    var hook: Int32?
    let isRunning = await harness.tick(
      until: {
        hook = ProtectedOperationScan.snapshot(root: root).first { $0.parent == root && $0.name == "perl" }?.pid
        guard hook != nil else { return false }
        return await self.harness.turns(of: fresh.pane).lastEnd != nil
      }, within: 10)
    XCTAssertTrue(isRunning, "the kickoff's Stop hook never ran: \(first)")
    let top = try XCTUnwrap(hook)
    let hookEntry = try XCTUnwrap(ProtectedOperationScan.snapshot(root: root).first { $0.pid == top })
    let launchEntry = try XCTUnwrap(ProtectedOperationScan.snapshot(root: root).first { $0.pid == root })
    let sinceLaunch = Double(hookEntry.startMicroseconds - launchEntry.startMicroseconds) / 1_000_000
    XCTAssertLessThan(sinceLaunch, ProtectedOperationScan.startupGrace, "the hook is inside the startup grace")
    let written = harness.writeOutcomes.count

    await harness.tick(owner: .rotateNow)
    let isWaiting = await harness.tick(until: { self.harness.stopPhaseLooks.filter { $0.contains("perl") }.count >= 2 }, within: 15)
    let waiting = await describe()
    XCTAssertTrue(isWaiting, "Rotate Now never waited for the kickoff's Stop hook: \(waiting)")
    XCTAssertEqual(harness.writeOutcomes.count, written, "typed into the fresh session's Stop phase: \(waiting)")
    XCTAssertEqual(status.runWait?.description, "Waiting for your CLI to finish perl. Corc asks for a handoff after.", waiting)
    XCTAssertEqual(kill(top, 0), 0, "the hook ended before it was told")

    try harness.write("", to: Self.hookEnd)
    let didRotateAgain = await harness.tick(until: { self.status.phase == .rotated && self.harness.kickoffs.count == 2 }, within: 40)
    let note = await describe()
    XCTAssertTrue(didRotateAgain, note)
    XCTAssertEqual(harness.writeOutcomes.count, written + 1, note)
  }

  /// ⟲ lane-mark11 item 1 (review-mark3 R4-1, a kill that predates), on a live tree at the App's own margins and its startup rule, mutant "the startup grace is 15 s whatever ran":
  /// a rotation's handoff says `STATUS: working`, so the fresh session gets its kickoff at once and Continue right after. In the Continue turn the agent restarts its dev server in
  /// a background Bash call, about 5 s after its CLI started. It is the agent's work: Rotate Now on the fresh session holds on it and names it, and types nothing. As a startup
  /// child it was never held or named, and the next retire ended it.
  func testAFreshSessionsContinueTurnJobIsWorkOnALiveTree() async throws {
    harness.useTheAppsMargins(spawnAfter: 3.5, replyAfter: 1.5)
    harness.successorLimit = 2
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    let nonce = Self.nonces[0]
    let reply = [RotationTemplates.handoffBegin(nonce), "Goal: x.", "Next: restart the dev server.", "STATUS: working", RotationTemplates.handoffEnd(nonce)]
      .joined(separator: "\n")
    try harness.write(
      try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "req1", "prompt": request(1)], generation: 1), to: "a-enter1.lines")
    try harness.write(
      try harness.hook(["hook_event_name": "Stop", "prompt_id": "req1", "last_assistant_message": reply, "background_tasks": []], generation: 1),
      to: "a-enter1-reply.lines")
    try setUpSuccessor(1)
    let continued = RotationTemplates.continueLine(nonce: Self.nonces[2])
    try harness.write(
      try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "p2", "prompt": continued], generation: 2), to: "b-enter1.lines")
    try harness.write("shell /bin/sleep 60", to: "b-enter1.spawn")
    try harness.write(
      try harness.hook(["hook_event_name": "Stop", "prompt_id": "p2", "last_assistant_message": "Restarted.", "background_tasks": []], generation: 2),
      to: "b-enter1-reply.lines")
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    await harness.tick(owner: .rotateNow)
    let didRotate = await harness.tick(until: { self.status.phase == .rotated }, within: 40)
    let rotated = await describe()
    XCTAssertTrue(didRotate, rotated)
    let fresh = try XCTUnwrap(harness.pane(of: harness.successor), rotated)
    let root = fresh.pane.session.childPID
    let isOver = await harness.tick(
      until: {
        let turns = await self.harness.turns(of: fresh.pane)
        guard turns.windows.count >= 2, !turns.isOpen else { return false }
        return ProtectedOperationScan.snapshot(root: root).contains { $0.name == "sleep" }
      }, within: 30)
    let continuedTurn = await describe()
    XCTAssertTrue(isOver, "the Continue turn never ran its job: \(continuedTurn)")
    let tree = ProtectedOperationScan.snapshot(root: root)
    let cli = try XCTUnwrap(tree.first { $0.pid == root }, continuedTurn)
    let shell = try XCTUnwrap(tree.first { $0.parent == root && $0.name == "bash" }, continuedTurn)
    let sinceLaunch = ProtectedOperationScan.birth(of: shell).timeIntervalSince(ProtectedOperationScan.birth(of: cli))
    XCTAssertGreaterThan(sinceLaunch, 3, "born seconds after its CLI: \(continuedTurn)")
    XCTAssertLessThan(sinceLaunch, ProtectedOperationScan.startupGrace, "inside the CLI's first 15 s: \(continuedTurn)")
    let turns = await harness.turns(of: fresh.pane)
    let first = try XCTUnwrap(turns.firstActivity, continuedTurn)
    XCTAssertLessThan(first, ProtectedOperationScan.birth(of: shell), "born after the session's first prompt: \(continuedTurn)")
    let written = harness.writeOutcomes.count

    await harness.tick(owner: .rotateNow)
    let isHeld = await harness.tick(until: { self.isNamed("sleep") }, within: 15)
    let held = await describe()
    XCTAssertTrue(isHeld, "Rotate Now never held on the fresh session's job: \(held)")
    guard case .backgroundProcesses(let named)? = status.wait else { return XCTFail(held) }
    XCTAssertEqual(ProtectedOperation.shown(named).map(\.name), ["sleep"], held)
    XCTAssertEqual(status.wait?.description, "Waiting for 1 background process.", held)
    XCTAssertEqual(harness.writeOutcomes.count, written, "a handoff request typed over the job: \(held)")
    XCTAssertEqual(harness.kickoffs.count, 1, held)
  }

  /// ⟲ lane-mark13 item 8a on a live tree with the App's margins (headed-mark4: a stall in every rotated session with an MCP server), mutant "the startup ends at the first activity,
  /// less its reach": the fresh session's MCP launcher is born 0.2 s before its kickoff prompt's line (0.15 s before that line's helper; live, 0.152 to 0.182 s). Rotate Now on that
  /// session rotates again with no hold: no wait at the launch, no rollback, and no look or banner names the launcher. Before, it was the kickoff prompt's hook: the launch waited 5
  /// minutes, rolled back, and held until Rotate Anyway, every rotation.
  func testAFreshSessionsMCPLauncherHoldsNoRotation() async throws {
    harness.useTheAppsMargins(spawnAfter: 0.35, replyAfter: 0.2)
    harness.successorLimit = 2
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    try setUpHandoffTurn(1)
    try setUpSuccessor(1)
    try harness.write("wait b-mcp.end", to: "b-before-start.spawn")
    let nonce = Self.nonces[2]
    let reply = [RotationTemplates.handoffBegin(nonce), "Goal: x.", "STATUS: done", RotationTemplates.handoffEnd(nonce)].joined(separator: "\n")
    try harness.write(
      try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "req2", "prompt": request(2)], generation: 2), to: "b-enter1.lines")
    try harness.write(
      try harness.hook(["hook_event_name": "Stop", "prompt_id": "req2", "last_assistant_message": reply, "background_tasks": []], generation: 2),
      to: "b-enter1-reply.lines")
    try setUpSuccessor(2)
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    await harness.tick(owner: .rotateNow)
    let didRotate = await harness.tick(until: { self.status.phase == .rotated }, within: 40)
    let first = await describe()
    XCTAssertTrue(didRotate, first)
    let fresh = try XCTUnwrap(harness.pane(of: harness.successor), first)
    let root = fresh.pane.session.childPID
    let launcher = ProtectedOperationScan.snapshot(root: root).first { $0.parent == root && $0.name == "perl" }
    XCTAssertNotNil(launcher, "the fresh session's launcher never started: \(first)")
    let settled = Date().addingTimeInterval(3)
    _ = await harness.tick(until: { Date() >= settled }, within: 5)

    await harness.tick(owner: .rotateNow)
    let didRotateAgain = await harness.tick(until: { await self.harness.coordinator.phaseHistory.filter { $0 == .rotated }.count >= 2 }, within: 40)
    let second = await describe()
    XCTAssertTrue(didRotateAgain, "the fresh session never rotated again: \(second)")
    let reasons = await harness.rollbackReasons()
    XCTAssertEqual(reasons, [], second)
    XCTAssertFalse(harness.helperLooks.contains { $0.contains("perl") }, "the run waited for the launcher: \(second)")
    XCTAssertFalse(harness.stopPhaseLooks.contains { $0.contains("perl") }, "the Stop phase held on the launcher: \(second)")
    XCTAssertFalse(isNamed("perl"), "named as the agent's work: \(second)")
    XCTAssertFalse(harness.statuses.contains { $0.wait?.description.contains("perl") == true || $0.runWait != nil }, "a wait's words: \(second)")
  }

  /// ⟲ lane-mark10 item 3 on a live tree (headed-mark: the below-the-mark banner gone for 1.2 s), mutant "a busy pane hides the processes": the agent's job holds Rotate Now
  /// below the mark, and the pane then prints (the fake's ticker, every 0.5 s, as Claude's spinner does), so some ticks read it busy. The banner keeps naming the job, with Rotate
  /// Anyway, on every tick: never "Rotating when the agent pauses." while it runs.
  func testTheProcessBannerStaysWhileThePanePrints() async throws {
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    try harness.write(
      try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "own", "prompt": "start the dev server"], generation: 1), to: "a-enter1.lines")
    try harness.write(
      try harness.hook(["hook_event_name": "Stop", "prompt_id": "own", "last_assistant_message": "Started.", "background_tasks": []], generation: 1),
      to: "a-enter1-reply.lines")
    try harness.write("exec /bin/sleep 60", to: "a-enter1.spawn")
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    try await Task.sleep(nanoseconds: 1_000_000_000)
    try predecessor.pane.write(Data("start the dev server\r".utf8))
    let isRunning = await harness.tick(
      until: {
        let turns = await self.harness.turns(of: predecessor.pane)
        guard turns.windows.count >= 2, !turns.isOpen else { return false }
        return await self.harness.backgroundProcesses(of: predecessor.pane).contains { $0.name == "sleep" }
      }, within: 15)
    let started = await describe()
    XCTAssertTrue(isRunning, started)
    await harness.tick(owner: .rotateNow)
    let isHeld = await harness.tick(until: { self.isNamed("sleep") }, within: 15)
    let held = await describe()
    XCTAssertTrue(isHeld, held)

    try harness.write("", to: "a.tick")
    let shownBefore = harness.statuses.count
    for _ in 0..<40 {
      await harness.tick()
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    let shown = harness.statuses.dropFirst(shownBefore)
    let note = await describe()
    XCTAssertFalse(shown.isEmpty, note)
    XCTAssertTrue(
      shown.allSatisfy { if case .backgroundProcesses(let named)? = $0.wait { named.contains { $0.name == "sleep" } } else { false } },
      "the banner left the job: \(shown.map { String(describing: $0.wait) }); \(note)")
    XCTAssertEqual(harness.writeOutcomes, [], note)
  }

  /// ⟲ (c) and (d), review-mark P6, and lane-mark6 item 7. The owner's prompt starts a job mid-turn, and the 2.1.318 hook starts at that turn's end. At the mark, a run begins with the
  /// job and never with the hook, which was born at the end of the turn before its request. It types no request while the hook runs: Claude would queue it. Cancel while it waits:
  /// nothing ends, nothing was typed, and no fresh session started. The mark's next run begins with the job again, waits again before it types, and the hook still runs when told to end.
  /// The mark stops the job alone. Mutant "every direct child is work": the hook is in the begin list, and the mark stops it.
  func testAHookFromTheTurnBeforeTheRequestIsNeverInTheBeginList() async throws {
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    // Enter 1 is the owner's own prompt. The first run types nothing; Enter 2 is the second run's request (nonce 1), and its fresh session (b) confirms nonce 2.
    try harness.write(
      try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "own", "prompt": "start the dev server"], generation: 1), to: "a-enter1.lines")
    try harness.write(
      try harness.hook(["hook_event_name": "Stop", "prompt_id": "own", "last_assistant_message": "Started.", "background_tasks": []], generation: 1),
      to: "a-enter1-reply.lines")
    try harness.write("exec /bin/sleep 60", to: "a-enter1.spawn")
    try harness.write("sid-hook \(Self.hookEnd)", to: "a-enter1-end.spawn")
    let nonce = Self.nonces[0]
    let reply = [RotationTemplates.handoffBegin(nonce), "Goal: x.", "STATUS: done", RotationTemplates.handoffEnd(nonce)].joined(separator: "\n")
    try harness.write(
      try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "req", "prompt": RotationTemplates.handoffRequest(nonce: nonce)], generation: 1),
      to: "a-enter2.lines")
    try harness.write(
      try harness.hook(["hook_event_name": "Stop", "prompt_id": "req", "last_assistant_message": reply, "background_tasks": []], generation: 1),
      to: "a-enter2-reply.lines")
    try setUpSuccessor(1)
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    // In the CLI's first 15 s, after its first prompt: what the owner's turn starts is placed by the windows (lane-mark11 item 1).
    try predecessor.pane.write(Data("start the dev server\r".utf8))
    var hook: Int32?
    let isRunning = await harness.tick(
      until: {
        if hook == nil { hook = await self.hookTop(named: "perl", of: predecessor.pane) }
        return hook != nil
      }, within: 15)
    let started = await describe()
    XCTAssertTrue(isRunning, started)
    let found = await harness.backgroundProcesses(of: predecessor.pane)
    let job = try XCTUnwrap(found.first { $0.name == "sleep" }?.pid, started)

    harness.setReadingFraction(0.95)
    let isWaiting = await harness.tick(until: { self.looks(at: "perl", isStopPhase: true) >= 2 }, within: 20)
    let waiting = await describe()
    XCTAssertTrue(isWaiting, waiting)
    XCTAssertEqual(harness.writeOutcomes, [], "typed into the Stop phase: \(waiting)")
    await harness.tick(owner: .cancel)
    let didCancel = await harness.tick(until: { await self.harness.rollbackReasons().count == 1 }, within: 20)
    let cancelled = await describe()
    XCTAssertTrue(didCancel, cancelled)
    XCTAssertEqual(hook.map { kill($0, 0) == 0 }, true, "Cancel ended the hook")
    XCTAssertEqual(harness.kickoffs.count, 0, "a fresh session for a run that waited")

    let looked = looks(at: "perl", isStopPhase: true)
    let ended = try await rotateEndingTheHook(after: looked + 2, isStopPhase: true, pane: predecessor.pane)

    let note = await describe()
    XCTAssertTrue(ended.didRotate, note)
    XCTAssertTrue(ended.ranUntilTold, "the mark stopped the hook from the turn before: \(note)")
    XCTAssertEqual(ended.launchedWhileItRan, 0, "a fresh session launched while the hook ran: \(note)")
    XCTAssertEqual(status.stoppedNote, "Rotated at 95%. Corc stopped sleep.", note)
    XCTAssertFalse(harness.kickoffs.last?.contains("perl") ?? true, note)
    let isGone = await harness.tick(until: { kill(job, 0) != 0 }, within: 10)
    XCTAssertTrue(isGone, "the job outlived the rotation")
  }

  /// ⟲ (f), mutant "an unplaced birth is work", and lane-mark11 item 3 (review-mark3 S2), mutant "it holds only after a run went back": a process the CLI started at launch past
  /// its startup grace, before the session's first turn and never noted as one from launch, can't be placed in a turn: it is the CLI's own from between turns. At the mark it is
  /// never in a begin list and never stopped. It holds the safe point before any request, in the hook's words with Rotate Anyway: no request is typed while it runs, tick after
  /// tick. Before, the run typed its request, spent the handoff turn, then waited for it. Once it ends by itself, the rotation goes.
  func testABirthCorcCantPlaceIsNeverStopped() async throws {
    harness.scanStartupGrace = RotationFakeCLIHarness.lateLaunchGrace
    try harness.write(try harness.hook(["hook_event_name": "SessionStart", "source": "startup"], generation: 1), to: "a-launch.lines")
    try harness.write("wait a-server.end", to: "a-launch.spawn")
    try harness.write(
      [
        try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "p1", "prompt": "fix the bug"], generation: 1),
        try harness.hook(
          ["hook_event_name": "Stop", "prompt_id": "p1", "last_assistant_message": "Done.", "background_tasks": []], generation: 1),
      ].joined(), to: "a-start.lines")
    try setUpHandoffTurn(1)
    try setUpSuccessor(1)
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    // The server starts 0.8 s in; the first turn comes a second later, and no tick reads the tree before it.
    try await Task.sleep(nanoseconds: 1_800_000_000)
    try harness.write("", to: "a-launch.go")
    try await Task.sleep(nanoseconds: 1_000_000_000)
    let top = await hookTop(named: "perl", of: predecessor.pane)
    let before = await describe()
    let server = try XCTUnwrap(top, before)
    // The tick reads it as the App's does, every tick, before the reading reaches the mark: it holds on two sightings 2 s apart (lane-mark12 item 12).
    let seenTwice = Date().addingTimeInterval(ProtectedOperation.heldAfter + 0.5)
    _ = await harness.tick(until: { Date() >= seenTwice }, within: 5)
    harness.setReadingFraction(0.95)

    let isHeld = await harness.tick(until: { if case .cliHelpersRunning? = self.status.wait { true } else { false } }, within: 15)
    for _ in 0..<20 {
      await harness.tick()
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    let held = await describe()
    XCTAssertTrue(isHeld, held)
    XCTAssertEqual(status.wait?.description, "Your CLI is still running perl. Corc rotates once it ends. Rotate Anyway goes on now and ends it with this session.", held)
    XCTAssertEqual(harness.writeOutcomes, [], "a handoff request typed while it ran: \(held)")
    XCTAssertEqual(harness.helperLooks, [], "a run started: \(held)")
    XCTAssertEqual(kill(server, 0), 0, "the mark stopped what Corc couldn't place: \(held)")

    try harness.write("", to: "a-server.end")
    let didRotate = await harness.tick(until: { self.status.phase == .rotated }, within: 40)

    let note = await describe()
    XCTAssertTrue(didRotate, note)
    XCTAssertEqual(harness.launchProcesses.value(of: predecessor.pane.id).count, 0, "the server was noted at launch: \(note)")
    XCTAssertNil(status.stoppedNote, note)
    XCTAssertFalse(isNamed("perl"), note)
  }

  /// ⟲ lane-mark12 item 6 (review-mark3 R5-5), mutant "an open call's work is a background process", on a live tree: mid-turn, the agent's Bash call runs its `npm test` (a child in a
  /// session of its own, born inside the open call), and Rotate Now waits for the agent to pause. For 3 s of ticks, past the two sightings 2 s apart, no banner names it, so no
  /// floating ask either: it is the call's own foreground work. Once the call ends with it still running, it is a background process, named as before.
  func testAMidTurnCallsOwnWorkRaisesNoProcessBanner() async throws {
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    try harness.write(
      [
        try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "own", "prompt": "run the tests"], generation: 1),
        try harness.hook(["hook_event_name": "PreToolUse", "prompt_id": "own", "tool_name": "Bash"], generation: 1),
      ].joined(), to: "a-enter1.lines")
    try harness.write("", to: "a-enter1-before.lines")
    try harness.write("wait a-npm.end", to: "a-enter1.spawn")
    try harness.write("", to: "a-enter1.hold")
    try harness.write(
      [
        try harness.hook(["hook_event_name": "PostToolUse", "prompt_id": "own", "tool_name": "Bash"], generation: 1),
        try harness.hook(["hook_event_name": "Stop", "prompt_id": "own", "last_assistant_message": "Tests ran.", "background_tasks": []], generation: 1),
      ].joined(), to: "a-enter1-reply.lines")
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    let root = predecessor.pane.session.childPID
    try predecessor.pane.write(Data("run the tests\r".utf8))
    let isRunning = await harness.tick(
      until: { ProtectedOperationScan.snapshot(root: root).contains { $0.parent == root && $0.name == "perl" } }, within: 15)
    XCTAssertTrue(isRunning, "the call's work never started: \(harness.looks)")

    await harness.tick(owner: .rotateNow)
    let until = Date().addingTimeInterval(3)
    while Date() < until {
      await harness.tick()
      if case .backgroundProcesses? = harness.statuses.last?.wait {
        XCTFail("the open call's own work was named: \(String(describing: harness.statuses.last))")
        break
      }
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    XCTAssertEqual(harness.writeOutcomes, [], "typed mid-turn")

    try harness.write("", to: "a-enter1.go")
    let isNamed = await harness.tick(
      until: {
        if case .backgroundProcesses(let named)? = self.harness.statuses.last?.wait { return named.contains { $0.name == "perl" } }
        return false
      }, within: 15)
    XCTAssertTrue(isNamed, "once its call ended, it was never named: \(String(describing: harness.statuses.last))")
    try harness.write("", to: "a-npm.end")
  }
}
