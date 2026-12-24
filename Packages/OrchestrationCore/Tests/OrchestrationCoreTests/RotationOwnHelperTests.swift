import AgentSignalsCore
import AgentStateCore
import Darwin
import Foundation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// lane-proc, end to end over fake CLIs on real PTYs (headed QA 2026-10-11, a real Claude 2.1.296): the pane
/// showed "Waiting for 4 background processes: caffeinate, node, node, node", and after Rotate Anyway the
/// rotation rolled back for "background processes started during the handoff: caffeinate", then typed a new
/// handoff request by itself — four in 102 s, three fresh sessions started and retired, until Cancel.
///
/// R2: the CLI's own helpers are not the session's work — the `caffeinate` it starts for itself at every turn,
/// and what it started at launch. R1: a rollback the run retries by itself holds after the second in a row.
/// The fakes run the real `/usr/bin/caffeinate`; every child is bounded and ended by `close()`.
final class RotationOwnHelperTests: XCTestCase {
  private var harness: RotationFakeCLIHarness!
  /// One nonce per handoff and per readiness, for three runs.
  private static let nonces = [
    "1111111111111111", "2222222222222222", "3333333333333333", "4444444444444444", "5555555555555555",
    "6666666666666666",
  ]
  /// The fake CLI's own sleep inhibitor, as Claude starts one (a shorter time).
  private static let inhibitor = "own /usr/bin/caffeinate -i -t 20"

  override func setUpWithError() throws {
    harness = try RotationFakeCLIHarness()
    harness.nonceList = Self.nonces
  }

  override func tearDown() {
    harness.close()
  }

  // MARK: Scripts

  private func request(_ run: Int) -> String { RotationTemplates.handoffRequest(nonce: Self.nonces[2 * (run - 1)]) }

  private func handoffReply(_ run: Int) -> String {
    let nonce = Self.nonces[2 * (run - 1)]
    return [
      RotationTemplates.handoffBegin(nonce), "Goal: fix the parser.", "Next: step two.", "STATUS: done",
      RotationTemplates.handoffEnd(nonce),
    ].joined(separator: "\n")
  }

  /// The predecessor answers its Nth Enter (run N's handoff request) with run N's handoff.
  private func setUpHandoffTurn(_ run: Int) throws {
    try harness.write(
      try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "req\(run)", "prompt": request(run)], generation: 1),
      to: "a-enter\(run).lines")
    try harness.write(
      try harness.hook(
        ["hook_event_name": "Stop", "prompt_id": "req\(run)", "last_assistant_message": handoffReply(run), "background_tasks": []],
        generation: 1),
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

  /// A predecessor with a helper from launch: its session start, then `children` 0.8 s later (past a startup
  /// grace as short as `lateLaunchGrace`, as behind the folder trust dialog), and its first prompt and turn
  /// only when the test lets them through.
  private func setUpLaunchHelper(_ children: String) throws {
    harness.scanStartupGrace = RotationFakeCLIHarness.lateLaunchGrace
    try harness.write(try harness.hook(["hook_event_name": "SessionStart", "source": "startup"], generation: 1), to: "a-launch.lines")
    try harness.write(children, to: "a-launch.spawn")
    try harness.write(
      [
        try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "p1", "prompt": "fix the bug"], generation: 1),
        try harness.hook(
          ["hook_event_name": "Stop", "prompt_id": "p1", "last_assistant_message": "Done.", "background_tasks": []], generation: 1),
      ].joined(), to: "a-start.lines")
  }

  private var status: RotationStatus { harness.statuses.last ?? .nominal }

  private func describe() async -> String {
    "phases: \(await harness.coordinator.phaseHistory); status: \(status); looks: \(harness.looks); "
      + "rollbacks: \(await harness.rollbackReasons()); writes: \(harness.writeOutcomes)"
  }

  private func banner() -> PaneAutomationBanner? {
    RotationBanners.display(status, facts: RotationBannerFacts(percent: nil, mode: .automatic), time: { _ in "" }).banner
  }

  /// The handoff requests typed into the predecessor so far: each is one paste.
  private var requestsTyped: Int { harness.read("a-stdin.log").components(separatedBy: "\u{1B}[200~").count - 1 }

  private var predecessorPane: UUID? { harness.pane(of: harness.predecessor)?.pane.id }

  /// Starts the predecessor with its launch helper, reads its tree before its first prompt, then lets the first
  /// turn through.
  private func startWithALaunchHelper() async throws {
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    let pane = try XCTUnwrap(predecessorPane)
    let isNoted = await harness.tick(until: { self.harness.launchProcesses.value(of: pane).count == 1 }, within: 15)
    XCTAssertTrue(isNoted, "the helper from launch was never read before the first prompt")
    try harness.write("", to: "a-launch.go")
  }

  // MARK: R2 — the CLI's own helpers hold nothing

  /// ⟲ A CLI with a helper from launch that starts a `caffeinate` for itself at every turn, as Claude does:
  /// Rotate Now shows no process banner for either, the handoff turn's new `caffeinate` rolls nothing back, and
  /// the rotation finishes on ONE handoff request. Both processes were alive in every look.
  func testTheCLIsOwnCaffeinateAndItsLaunchHelperHoldNoRotation() async throws {
    try setUpLaunchHelper("own /bin/sleep 45")
    try harness.write(Self.inhibitor, to: "a-every-enter.spawn")
    try setUpHandoffTurn(1)
    try setUpSuccessor(1)
    try await startWithALaunchHelper()
    await harness.tick(owner: .rotateNow)

    let didRotate = await harness.tick(until: { self.status.phase == .rotated }, within: 40)

    let note = await describe()
    XCTAssertTrue(didRotate, note)
    let reasons = await harness.rollbackReasons()
    XCTAssertEqual(reasons, [], "the CLI's own helper rolled the rotation back")
    XCTAssertEqual(requestsTyped, 1, "one handoff request")
    XCTAssertEqual(harness.kickoffs.count, 1, "one fresh session")
    XCTAssertFalse(
      harness.statuses.contains { if case .backgroundProcesses = $0.wait { true } else { false } },
      "a process banner showed for the CLI's own helpers: \(note)")
    XCTAssertFalse(harness.looks.isEmpty, "the cutover never looked")
    for look in harness.looks {
      XCTAssertEqual(look.tree, ["caffeinate", "sleep"], "both helpers ran at the look: \(note)")
      XCTAssertEqual(look.holding, [], note)
    }
    let load = await harness.store.load()
    XCTAssertEqual(load.lineage?.activeGeneration, harness.successor.generation)
  }

  /// ⟲ The exemptions are narrow. In the handoff turn the agent runs a `caffeinate` under a Bash-tool shell,
  /// one its shell `exec`ed, and a process named like the launch helper, each in a group of its own: all of
  /// them hold, and the rollback names them. The CLI's own `caffeinate` and its launch helper, in the same
  /// tree, are not named.
  func testACaffeinateTheAgentRanAndALateProcessNamedLikeAHelperStillHold() async throws {
    try setUpLaunchHelper("own /bin/sleep 45")
    try harness.write(Self.inhibitor, to: "a-every-enter.spawn")
    try setUpHandoffTurn(1)
    try harness.write(
      ["shell /usr/bin/caffeinate -i -t 20", "exec /usr/bin/caffeinate -i -t 20", "exec /bin/sleep 46"].joined(separator: "\n"),
      to: "a-enter1.spawn")
    try setUpSuccessor(1)
    try await startWithALaunchHelper()
    await harness.tick(owner: .rotateNow)

    let isNamed = await harness.tick(
      until: {
        guard case .backgroundProcesses(let named)? = self.status.wait else { return false }
        return named.count == 4
      }, within: 40)

    let note = await describe()
    XCTAssertTrue(isNamed, note)
    guard case .backgroundProcesses(let named)? = status.wait else { return XCTFail(note) }
    XCTAssertEqual(named.map(\.name).sorted(), ["bash", "caffeinate", "caffeinate", "sleep"], note)
    let last = try XCTUnwrap(harness.looks.last, note)
    XCTAssertEqual(
      last.tree, ["bash", "caffeinate", "caffeinate", "caffeinate", "sleep", "sleep"],
      "the CLI's own caffeinate and its launch helper ran beside them: \(note)")
    XCTAssertEqual(harness.adopted, 0)
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    XCTAssertNil(predecessor.pane.activity.snapshot().exit, "the predecessor was retired with the agent's processes")
    let reasons = await harness.rollbackReasons()
    XCTAssertEqual(reasons.count, 1, note)
    XCTAssertTrue(reasons.first?.hasPrefix("background processes started during the handoff: ") == true, note)
  }

  // MARK: R1 — no retry without bound

  /// ⟲ A process that is not the CLI's own starts in every handoff turn and ends by itself. The run goes back
  /// and tries again once; after the second rollback it holds with Try Again and Not Now. Counted: exactly two
  /// handoff requests are typed, however long the pane is watched after the process is gone, and Try Again
  /// types exactly one more. Without the bound the third request is typed by itself.
  func testAProcessBornInEveryHandoffHoldsAfterTwoRollbacksAndTryAgainTypesOneMore() async throws {
    harness.successorLimit = 3
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    for run in 1...3 {
      try setUpHandoffTurn(run)
      try setUpSuccessor(run)
    }
    try harness.write("wait a-born1.end", to: "a-enter1.spawn")
    try harness.write("wait a-born2.end", to: "a-enter2.spawn")
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    await harness.tick(owner: .rotateNow)

    // Run 1 rolls back for the process born in its handoff turn; the banner names it.
    let didRollBackOnce = await harness.tick(until: { await self.harness.rollbackReasons().count == 1 }, within: 40)
    let first = await describe()
    XCTAssertTrue(didRollBackOnce, first)
    await expectReasons(["background processes started during the handoff: perl"])
    // It ends: the run tries again by itself, and rolls back for the next one.
    try harness.write("", to: "a-born1.end")
    let didRollBackTwice = await harness.tick(until: { await self.harness.rollbackReasons().count == 2 }, within: 40)
    let second = await describe()
    XCTAssertTrue(didRollBackTwice, second)
    XCTAssertEqual(requestsTyped, 2, second)

    // That one ends too. Nothing holds the safe point any more — and no third request is typed.
    try harness.write("", to: "a-born2.end")
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    let isGone = await harness.tick(until: { await self.harness.backgroundProcesses(of: predecessor.pane).isEmpty }, within: 15)
    XCTAssertTrue(isGone, "the second process never ended")
    for _ in 0..<60 {
      await harness.tick()
      try? await Task.sleep(nanoseconds: 50_000_000)
    }

    let held = await describe()
    XCTAssertEqual(requestsTyped, 2, "a third handoff request with no Try Again: \(held)")
    XCTAssertEqual(harness.kickoffs.count, 2, "a third fresh session with no Try Again: \(held)")
    XCTAssertEqual(status.phase, .pending, held)
    guard case .processesKeepStarting(let named)? = status.wait else { return XCTFail("no hold: \(held)") }
    XCTAssertEqual(named.map(\.name), ["perl"])
    XCTAssertEqual(
      banner()?.text,
      "Background processes keep starting during the handoff (perl), so rotation is paused. Click Try Again when they are done.")
    XCTAssertEqual(banner()?.buttons.map(\.title), ["Try Again", "Not Now"])
    XCTAssertNil(predecessor.pane.activity.snapshot().exit, "the predecessor was retired")
    XCTAssertFalse(predecessor.monitor.current.isRotationHold, "the hold lifted")
    XCTAssertFalse(predecessor.monitor.current.isInputLocked, "the input lock lifted")

    // Try Again: one more request, and with no process this time the rotation finishes.
    await harness.tick(owner: .tryAgain)
    let didRotate = await harness.tick(until: { self.status.phase == .rotated }, within: 40)
    let done = await describe()
    XCTAssertTrue(didRotate, done)
    XCTAssertEqual(requestsTyped, 3, done)
    let load = await harness.store.load()
    XCTAssertEqual(load.lineage?.activeGeneration, Generation(rawValue: 4))
  }

  // MARK: The 90 % mark

  /// ⟲ Chase, 2026-11-05, with headed-89 U6's rule, end to end on a real process tree. The handoff turn starts a job in a group of its own, as the Bash tool does, so Rotate Now goes back to
  /// its banner, which names it. Then the reading
  /// passes the mark: the next run began with that process running, so it is that run's to stop. No click: the fresh session takes the cell, the old session's retire stops the process with its
  /// tree, by the path Rotate Anyway uses, and the kickoff and the owner's line name it.
  func testAtTheMarkTheNextRunStopsWhatItBeganWith() async throws {
    harness.successorLimit = 2
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    for run in 1...2 {
      try setUpHandoffTurn(run)
      try setUpSuccessor(run)
    }
    try harness.write("exec /bin/sleep 60", to: "a-enter1.spawn")
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    await harness.tick(owner: .rotateNow)

    let didRollBack = await harness.tick(until: { await self.harness.rollbackReasons().count == 1 }, within: 40)
    let first = await describe()
    XCTAssertTrue(didRollBack, first)
    await expectReasons(["background processes started during the handoff: sleep"])
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    let found = await harness.backgroundProcesses(of: predecessor.pane)
    let pid = try XCTUnwrap(found.first?.pid, first)

    harness.setReadingFraction(0.95)
    let didRotate = await harness.tick(until: { self.status.phase == .rotated }, within: 40)
    let done = await describe()
    XCTAssertTrue(didRotate, done)
    XCTAssertEqual(requestsTyped, 2, done)
    XCTAssertEqual(status.stoppedNote, "Rotated at 95%. Corc stopped sleep.", done)
    XCTAssertTrue(harness.kickoffs.last?.contains("background process was still running: sleep.") ?? false, harness.kickoffs.last ?? "")
    XCTAssertNotNil(predecessor.pane.activity.snapshot().exit, "the predecessor still runs")
    let isGone = await harness.tick(until: { kill(pid, 0) != 0 }, within: 10)
    XCTAssertTrue(isGone, "the background process outlived the rotation")
  }

  private func expectReasons(_ expected: [String], file: StaticString = #filePath, line: UInt = #line) async {
    let reasons = await harness.rollbackReasons()
    XCTAssertEqual(reasons, expected, file: file, line: line)
  }
}
