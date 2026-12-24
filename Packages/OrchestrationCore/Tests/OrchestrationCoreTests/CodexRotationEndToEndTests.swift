@testable import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
@testable import SessionRotation
import XCTest
@testable import OrchestrationCore

/// CX8: a Codex session rotates as Claude's does, end to end on the fakes. Real `AgentPaneSignals` over real rollout files, in 0.164's record shapes (the
/// fixture `cx8-0164-rollout-turns.jsonl`); a real verdict, `RotationPaneFold`, `RotationTurnWatch`, `RotationObservationMaker` and `RotationCoordinator`.
/// `CodexPlay` stands in for the CLI: a line typed into a pane, or a launch, gets the records Codex would write.
final class CodexRotationEndToEndTests: XCTestCase {
  private var folder: URL!
  private var play: CodexPlay!
  private var coordinator: RotationCoordinator!
  private var store: LineageStore!
  private var environment: RotationEnvironment!
  private let agentID = AgentID()
  private var first: AgentRef { AgentRef(agentID: agentID, generation: .first) }
  private var second: AgentRef { AgentRef(agentID: agentID, generation: Generation(rawValue: 2)!) }
  private var third: AgentRef { AgentRef(agentID: agentID, generation: Generation(rawValue: 3)!) }

  override func setUp() async throws {
    folder = URL(fileURLWithPath: "/private/tmp/commandos-cx8e2e-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    store = LineageStore(journal: InMemoryEventJournal())
    let start = GenerationStart(
      generation: .first, reason: .launch, account: .codexPersonal, model: "gpt-6-luna", conversation: ConversationID("rollout-1"))
    _ = try await store.append([LineageEvent(at: Date(), change: .generationStarted(start))], onto: .empty, commandID: UUID())
    let watch = RotationTurnWatch()
    play = CodexPlay(folder: folder, watch: watch)
    environment = RotationEnvironment(
      store: store, arbiter: AgentAutomationArbiter(agent: agentID), control: play, launcher: play, turnEnds: watch,
      archive: CodexPlayArchive(), collector: RotationFakeCLIHarness.NoCollector(), messages: RotationFakeCLIHarness.NoMessages(),
      makeNonce: RotationNonce.make)
    coordinator = RotationCoordinator(agent: agentID, environment: environment)
    await coordinator.load()
    try play.open(first)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: folder)
  }

  /// One tick as `RotationService` makes it: the drains' activity, then an observation of the active generation. None while the pane can't follow through.
  private func tick(_ active: AgentRef, isOptedOut: Bool = false) async {
    for found in play.pump(active) { await coordinator.activity(found, of: active) }
    guard RotationAvailability.canFollowThrough(canLaunchSuccessor: true, use: play.use(of: active)) else { return }
    await coordinator.observe(play.observation(of: active))
  }

  /// Ticks until `done`, within a bound.
  private func tick(until done: @escaping () async -> Bool, within seconds: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line) async {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      let status = await coordinator.status
      let active = status.phase == .rotated || play.isOpen(second) && status.phase == .nominal ? second : first
      await tick(active)
      if play.isOpen(second) { _ = play.pump(second) }
      if await done() { return }
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
    let status = await coordinator.status
    XCTFail("no end in \(seconds) s: \(status)", file: file, line: line)
  }

  private func isRotated() async -> Bool { await coordinator.status.phase == .rotated }

  /// ⟲ The whole way: 90 % at a turn's end, the handoff request, its reply whole, the fresh session on the same model and effort, its readiness,
  /// the switch, the old process ended, and "Continue" typed through the verdict after the readiness turn.
  func testACodexSessionRotates() async throws {
    try play.turn(first, tokens: 232_560, reply: "M2-DONE")
    await tick(until: isRotated)

    let launch = try XCTUnwrap(play.launches.first)
    XCTAssertEqual(launch.effort, "high")
    XCTAssertEqual(launch.codexPermissions, CodexPermissions(approvalPolicy: "never", sandboxMode: "workspace-write"))
    XCTAssertEqual(launch.target.model, "gpt-6-luna")
    XCTAssertTrue(launch.keepsName)
    XCTAssertTrue(launch.kickoff.contains("Goal: ship it."), "the handoff the agent wrote goes in the kickoff")
    XCTAssertEqual(play.ended, [first])

    let load = await store.load()
    XCTAssertEqual(load.lineage?.activeGeneration, second.generation)

    await tick(until: { self.play.typed(into: self.second).count == 1 })
    XCTAssertTrue(try XCTUnwrap(play.typed(into: second).first).hasSuffix("Continue with the next step from the handoff."))
    let afterContinue = await coordinator.status
    XCTAssertFalse(afterContinue.isWaitingAfterPlanMode)
    XCTAssertFalse(play.holds(.message, of: second).contains(.planModeNotCarried), "a session not in Plan mode takes messages as it did")
    XCTAssertEqual(play.typed(into: first).count, 1, "one handoff request")
  }

  /// ⟲ A jump past 94 % at a turn's end: Codex compacts at the handoff request's own turn's start, before its prompt record (session M). The reply is still captured whole.
  func testAHandoffTurnThatCompactsAtItsStartStillGivesTheHandoff() async throws {
    try play.turn(first, tokens: 244_800, reply: "M3-DONE")
    play.compactsAtTheNextTurnsStart = true
    await tick(until: isRotated)
    XCTAssertTrue(try XCTUnwrap(play.launches.first).kickoff.contains("Goal: ship it."))
    XCTAssertEqual(play.typed(into: first).count, 1)
  }

  /// ⟲ F1, mutant: the last look has no Codex rule. A `/status`-style Enter, with no prompt record, then turns Corc drove: at 90 % a real handoff request is typed, and the
  /// rotation goes through, on the verdict's own rule. Before, the verdict let it start and the last look stopped it with "You typed".
  func testAnEnterWithNoRecordKillsNoRotation() async throws {
    play.ownerPressesEnter(first, at: Date().addingTimeInterval(-10))
    try play.turn(first, tokens: 100_000, reply: "M0-DONE")
    try play.turn(first, tokens: 232_560, reply: "M2-DONE")
    await tick(until: isRotated)
    XCTAssertEqual(play.typed(into: first).count, 1, "one handoff request")
    let status = await coordinator.status
    XCTAssertNil(status.lastRollback)
  }

  /// ⟲ F1: a real draft still holds: the box shows text, so nothing answers it. It waits, in the verdict's words, and nothing is typed.
  func testARealDraftHoldsTheRotation() async throws {
    try play.turn(first, tokens: 232_560, reply: "M2-DONE")
    _ = play.pump(first)
    play.ownerTypes(first, at: Date())
    try await Task.sleep(nanoseconds: 700_000_000)
    for _ in 0..<3 { await tick(first) }
    let status = await coordinator.status
    XCTAssertEqual(status.phase, .awaitingSafePoint)
    XCTAssertEqual(status.wait, .idleHold(RotationObservationMaker.draftInTheBox), "no turn runs, so it says what it waits for (CX8g)")
    XCTAssertTrue(play.typed(into: first).isEmpty)
    XCTAssertTrue(play.launches.isEmpty)
  }

  /// ⟲ F1: a draft typed just as the rotation starts: the last look stops it before anything is typed, in true words, and it waits for Try Again.
  func testADraftAtTheLastLookStopsTheRotationInTrueWords() async throws {
    try play.turn(first, tokens: 232_560, reply: "M2-DONE")
    _ = play.pump(first)
    try await Task.sleep(nanoseconds: 700_000_000)
    let atItsPrompt = play.observation(of: first)
    XCTAssertEqual(atItsPrompt.input, .atPrompt)
    play.ownerTypes(first, at: Date())
    await coordinator.observe(atItsPrompt)
    let status = await coordinator.waitForRun()
    XCTAssertEqual(status.lastRollback, .unsentDraft)
    XCTAssertEqual(
      RotationBanners.display(status, facts: RotationBannerFacts(percent: 90, mode: .automatic, provider: .codex), time: { _ in "" }).banner?.text,
      "You have text typed in this session that isn't sent, so it keeps working. Send it, then click Try Again.")
    XCTAssertTrue(play.typed(into: first).isEmpty)
    XCTAssertTrue(play.launches.isEmpty)
  }

  /// ⟲ Plan mode, the whole way: the session rotates, the fresh session stands ready, and nothing starts the work. It waits for the owner, the banner says why, and his key ends that.
  func testAPlanModeSessionRotatesAndWaitsForTheOwner() async throws {
    play.keepPlanMode(in: first)
    try play.turn(first, tokens: 232_560, reply: "M2-DONE")
    await tick(until: isRotated)
    XCTAssertEqual(play.typed(into: first).count, 1, "its handoff request")
    let ended = await coordinator.status
    XCTAssertTrue(ended.isWaitingAfterPlanMode)
    XCTAssertEqual(ended.launchNote, "Plan mode didn't carry over, so Corc didn't start the work. Set it again with /plan, or tell this session what to do.")
    _ = play.pump(second)
    try await Task.sleep(nanoseconds: 700_000_000)
    for _ in 0..<3 { await tick(second) }
    XCTAssertTrue(play.typed(into: second).isEmpty, "Continue went into a session that lost Plan mode")
    let pending = await coordinator.pendingContinue
    XCTAssertNil(pending)
    XCTAssertTrue(play.holds(.message, of: second).contains(.planModeNotCarried), "a message would start a turn in default mode")
    XCTAssertFalse(play.holds(.deliverNow, of: second).contains(.planModeNotCarried), "one click sends")
    // The turn a Deliver Now starts comes from Corc's typing, and its record is no key: the wait and the hold stand.
    try play.turn(second, prompt: "a message", tokens: 40_000, reply: "Noted.")
    await tick(second)
    let afterAMessage = await coordinator.status
    XCTAssertTrue(afterAMessage.isWaitingAfterPlanMode)
    XCTAssertTrue(play.holds(.message, of: second).contains(.planModeNotCarried))
    await coordinator.activity(.userInput, of: second)
    let typed = await coordinator.status
    XCTAssertFalse(typed.isWaitingAfterPlanMode)
    XCTAssertFalse(play.holds(.message, of: second).contains(.planModeNotCarried), "the same key ends the wait and the hold")
  }

  /// ⟲ R2, the whole way, mutant: the next run reading only its own turn. A session waiting after Plan mode rotates again on the owner's click. Its own turns ran in default mode, so
  /// nothing there says Plan mode. The next fresh session waits too: no Continue, the banner stands, and messages hold there.
  func testAPlanWaitGoesOnToTheNextFreshSession() async throws {
    let note = "Plan mode didn't carry over, so Corc didn't start the work. Set it again with /plan, or tell this session what to do."
    play.keepPlanMode(in: first)
    try play.turn(first, tokens: 232_560, reply: "M2-DONE")
    await tick(until: isRotated)
    _ = play.pump(second)
    XCTAssertFalse(play.observation(of: second).carried.isPlanMode, "the wait alone says it")
    await coordinator.observe(play.observation(of: second, owner: .rotateNow))
    let deadline = Date().addingTimeInterval(20)
    var ended = await coordinator.status
    while Date() < deadline, !(ended.phase == .rotated && play.isOpen(third)) {
      await tick(second)
      if play.isOpen(third) { _ = play.pump(third) }
      try await Task.sleep(nanoseconds: 20_000_000)
      ended = await coordinator.status
    }
    ended = await coordinator.waitForRun()
    XCTAssertEqual(ended.phase, .rotated)
    XCTAssertTrue(play.isOpen(third))
    XCTAssertTrue(ended.isWaitingAfterPlanMode)
    XCTAssertEqual(ended.launchNote, note)
    XCTAssertEqual(play.typed(into: second).count, 1, "its handoff request")
    try await Task.sleep(nanoseconds: 700_000_000)
    for _ in 0..<3 { await tick(third) }
    XCTAssertTrue(play.typed(into: third).isEmpty, "Continue started the work the owner kept in Plan mode")
    XCTAssertTrue(play.holds(.message, of: third).contains(.planModeNotCarried))
    XCTAssertFalse(play.holds(.message, of: second).contains(.planModeNotCarried), "the wait moved")
    let banner = try XCTUnwrap(RotationBanners.display(ended, facts: RotationBannerFacts(percent: 8, mode: .automatic, provider: .codex), time: { _ in "" }).banner)
    XCTAssertTrue(banner.text.hasSuffix(note), banner.text)
    XCTAssertNil(banner.expiresAt, "it stands until the owner types")
  }

  /// ⟲ R2, the whole way, mutants: a run's start ending the wait, and a rollback dropping it. A rotation of the waiting session that rolls back, with no key: the wait stands on it, a message still holds, and
  /// nothing started the work. Its failure says its own words first, and with those gone the wait's banner is back. The owner's key still ends it.
  func testAPlanWaitStandsWhenTheNextRotationRollsBack() async throws {
    let note = "Plan mode didn't carry over, so Corc didn't start the work. Set it again with /plan, or tell this session what to do."
    let facts = RotationBannerFacts(percent: 8, mode: .automatic, provider: .codex)
    play.keepPlanMode(in: first)
    try play.turn(first, tokens: 232_560, reply: "M2-DONE")
    await tick(until: isRotated)
    _ = play.pump(second)
    play.refusesLaunches = true
    // An automatic run, so Try Again below brings back only what the marks say (an owner's own plan it would start again, CX8d). Once it runs, rotation goes off: a tick after the rollback would start a
    // second run, and with rotation off the marks say nothing.
    play.settings = RotationTrigger(minimumNotice: 0)
    try play.turn(second, tokens: 232_560, reply: "M3-DONE")
    let deadline = Date().addingTimeInterval(20)
    var seen = await coordinator.status
    while Date() < deadline, !seen.phase.isRunning {
      await tick(second)
      try await Task.sleep(nanoseconds: 20_000_000)
      seen = await coordinator.status
    }
    play.settings = RotationTrigger(minimumNotice: 0, mode: .off)
    while Date() < deadline, seen.phase != .rolledBack {
      await tick(second)
      try await Task.sleep(nanoseconds: 20_000_000)
      seen = await coordinator.status
    }
    _ = await coordinator.waitForRun()
    try await Task.sleep(nanoseconds: 700_000_000)
    for _ in 0..<3 {
      await tick(second)
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    let ended = await coordinator.status
    XCTAssertEqual(ended.phase, .rolledBack)
    XCTAssertTrue(ended.isWaitingAfterPlanMode)
    XCTAssertEqual(ended.launchNote, note)
    XCTAssertTrue(play.holds(.message, of: second).contains(.planModeNotCarried), "a message would start a turn in default mode")
    XCTAssertFalse(play.holds(.deliverNow, of: second).contains(.planModeNotCarried))
    XCTAssertEqual(play.typed(into: second).count, 1, "its handoff request, and no Continue")
    XCTAssertNotEqual(RotationBanners.display(ended, facts: facts, time: { _ in "" }).banner?.text, note, "the failure's own words first")
    await coordinator.observe(play.observation(of: second, owner: .tryAgain))
    let afterTryAgain = await coordinator.status
    XCTAssertEqual(RotationBanners.display(afterTryAgain, facts: facts, time: { _ in "" }).banner?.text, note)
    await coordinator.activity(.userInput, of: second)
    let typed = await coordinator.status
    XCTAssertFalse(typed.isWaitingAfterPlanMode)
    XCTAssertFalse(play.holds(.message, of: second).contains(.planModeNotCarried))
    XCTAssertNil(RotationBanners.display(typed, facts: facts, time: { _ in "" }).banner, "the key ends the banner too")
  }

  /// ⟲ Relaunch, the whole way, mutant: the replacing coordinator knowing nothing of the wait. The App replaces an idle coordinator at a Relaunch. The new one holds the new pane's messages, the banner
  /// says why with no Done banner to lean on, and that pane's key ends both. No Continue goes.
  func testAPlanWaitFollowsARelaunch() async throws {
    let note = "Plan mode didn't carry over, so Corc didn't start the work. Set it again with /plan, or tell this session what to do."
    let facts = RotationBannerFacts(percent: 8, mode: .automatic, provider: .codex)
    play.keepPlanMode(in: first)
    try play.turn(first, tokens: 232_560, reply: "M2-DONE")
    await tick(until: isRotated)
    try play.open(third)
    let wasWaiting = await coordinator.isWaitingAfterPlanMode
    XCTAssertTrue(wasWaiting)
    let replacing = RotationCoordinator(agent: agentID, environment: environment)
    await replacing.waitAfterPlanMode(in: third)
    let waiting = await replacing.status
    XCTAssertEqual(RotationBanners.display(waiting, facts: facts, time: { _ in "" }).banner?.text, note)
    XCTAssertTrue(play.holds(.message, of: third).contains(.planModeNotCarried), "a message would start a turn in default mode")
    XCTAssertFalse(play.holds(.deliverNow, of: third).contains(.planModeNotCarried))
    XCTAssertTrue(play.typed(into: third).isEmpty)
    await replacing.activity(.userInput, of: third)
    let typed = await replacing.status
    XCTAssertFalse(typed.isWaitingAfterPlanMode)
    XCTAssertFalse(play.holds(.message, of: third).contains(.planModeNotCarried))
    XCTAssertNil(RotationBanners.display(typed, facts: facts, time: { _ in "" }).banner)
  }

  // MARK: An owner's Enter (R1)

  /// 73 %, 75 % and 30 % of a 258,400 window.
  private let at73 = 188_632, at75 = 193_800, at30 = 77_520

  /// The owner's prompt up to its turn's first count: an Enter, and a tick in the gap. `RotationService` reads the pause from the pane, as `CodexPlay` does now.
  private func ownerPressesEnterAndATickPasses() async throws {
    play.ownerPressesEnter(first, at: Date())
    try await Task.sleep(nanoseconds: 20_000_000)
    XCTAssertEqual(play.observation(of: first).readingPause, .enterSinceLastCount)
    await tick(first)
  }

  /// A pending banner at 73 %, and the owner's Not Now.
  private func heldByNotNow() async throws {
    play.settings = RotationTrigger(minimumNotice: 120)
    try play.turn(first, tokens: at73, reply: "M1-DONE")
    await tick(first)
    let pending = await coordinator.status
    guard case .notice? = pending.wait else { return XCTFail("\(pending)") }
    await coordinator.observe(play.observation(of: first, owner: .notNow))
    let held = await coordinator.status
    XCTAssertEqual(held.wait, .heldByOwner)
  }

  /// ⟲ R1, mutants: the pause ending the episode, and the pause taking the banner down. Not Now promises to hold until the forced mark, and the owner's next prompt is no news about it. The
  /// notice is 0 after the click, so only that hold can stop the handoff request at 75 %.
  func testNotNowSurvivesTheOwnersPrompt() async throws {
    try await heldByNotNow()
    play.settings = RotationTrigger(minimumNotice: 0)
    try await ownerPressesEnterAndATickPasses()
    let inTheGap = await coordinator.status
    XCTAssertEqual(inTheGap.wait, .heldByOwner, "the badge stays through the gap")
    try play.turn(first, tokens: at75, reply: "M2-DONE")
    await tick(first)
    let afterTheTurn = await coordinator.status
    XCTAssertEqual(afterTheTurn.wait, .heldByOwner)
    XCTAssertTrue(play.typed(into: first).isEmpty, "a handoff request went in at 75 %, under the 90 % Not Now holds until")
  }

  /// ⟲ Mutant: Not Now looking dead in a `/status` pause. The pane shows the click at once: the badge, in place of the banner and its buttons.
  func testNotNowInAStatusPauseShowsTheBadgeAtOnce() async throws {
    let facts = RotationBannerFacts(percent: 73, mode: .automatic, provider: .codex)
    play.settings = RotationTrigger(minimumNotice: 120)
    try play.turn(first, tokens: at73, reply: "M1-DONE")
    await tick(first)
    try await ownerPressesEnterAndATickPasses()
    let asked = await coordinator.status
    XCTAssertNotNil(RotationBanners.display(asked, facts: facts, time: { _ in "soon" }).banner)
    await coordinator.observe(play.observation(of: first, owner: .notNow))
    let clicked = await coordinator.status
    let display = RotationBanners.display(clicked, facts: facts, time: { _ in "soon" })
    XCTAssertNil(display.banner)
    XCTAssertNotNil(display.badge)
  }

  /// ⟲ R1, mutant: the pause ending the episode. The notice counts from when the banner first showed: an owner who prompts within it must not hold the rotation back for good, at 90 % too.
  func testTheNoticeDoesNotStartOverOnAnOwnersPrompt() async throws {
    play.settings = RotationTrigger(minimumNotice: 120)
    try play.turn(first, tokens: at73, reply: "M1-DONE")
    await tick(first)
    let first73 = await coordinator.status
    guard case .notice(let until)? = first73.wait else { return XCTFail("\(first73)") }
    for tokens in [at75, 232_560] {
      try await ownerPressesEnterAndATickPasses()
      try play.turn(first, tokens: tokens, reply: "M2-DONE")
      await tick(first)
      let later = await coordinator.status
      XCTAssertEqual(later.wait, .notice(until: until), "\(tokens)")
    }
  }

  /// ⟲ R1, mutant: the pause ending the episode. Rotate Anyway's pass stands through an Enter: the banner that named the sub-agent doesn't ask again. The sub-agent still holds the write itself (M3).
  func testRotateAnywaysPassSurvivesAnEnter() async throws {
    try play.turn(first, tokens: 232_560, reply: "M2-DONE")
    play.setSubAgent(.running, pane: first)
    await tick(first)
    let asked = await coordinator.status
    XCTAssertEqual(asked.wait, .subAgentsRunning(SessionDependents(subAgents: 1)))
    await coordinator.observe(play.observation(of: first, owner: .rotateAnyway))
    let passed = await coordinator.status
    guard case .idleHold? = passed.wait else { return XCTFail("\(passed)") }
    try await ownerPressesEnterAndATickPasses()
    try play.turn(first, tokens: 232_560, reply: "M3-DONE")
    await tick(first)
    let later = await coordinator.status
    guard case .idleHold? = later.wait else { return XCTFail("the banner asked again: \(later)") }
    XCTAssertTrue(play.typed(into: first).isEmpty)
  }

  /// ⟲ R1, mutant: the episode never closing on a Codex session. A real count below the marks is news: the episode ends with the owner's Not Now, and a later 75 % asks again.
  func testARealCountBelowTheMarksStillEndsTheEpisode() async throws {
    try await heldByNotNow()
    try await ownerPressesEnterAndATickPasses()
    try play.turn(first, tokens: at30, reply: "M2-DONE")
    await tick(first)
    let low = await coordinator.status
    XCTAssertEqual(low.phase, .nominal)
    XCTAssertNil(low.wait)
    try play.turn(first, tokens: at75, reply: "M3-DONE")
    await tick(first)
    let again = await coordinator.status
    guard case .notice? = again.wait else { return XCTFail("Not Now outlived its episode: \(again)") }
  }

  /// ⟲ R1's banner, mutants: an Enter taking the banner down, and a request going in on the old count. `/status` at 90 % on an idle pane is an Enter with no prompt: the pending banner stays as it was
  /// and nothing is typed, with the notice at 0 in the gap, so only the pause can stop it. The next turn's count carries on from the same notice.
  func testAStatusAt90KeepsTheBannerAndTheNextCountContinuesIt() async throws {
    let facts = RotationBannerFacts(percent: 90, mode: .automatic, provider: .codex)
    play.settings = RotationTrigger(minimumNotice: 120)
    try play.turn(first, tokens: 232_560, reply: "M2-DONE")
    await tick(first)
    let shown = await coordinator.status
    guard case .notice(let until)? = shown.wait else { return XCTFail("\(shown)") }
    let banner = try XCTUnwrap(RotationBanners.display(shown, facts: facts, time: { _ in "soon" }).banner)
    try await ownerPressesEnterAndATickPasses()
    play.settings = RotationTrigger(minimumNotice: 0)
    try await Task.sleep(nanoseconds: 700_000_000)
    for _ in 0..<3 { await tick(first) }
    let inThePause = await coordinator.status
    XCTAssertEqual(inThePause.wait, .notice(until: until))
    XCTAssertEqual(RotationBanners.display(inThePause, facts: facts, time: { _ in "soon" }).banner, banner)
    XCTAssertTrue(play.typed(into: first).isEmpty, "a request went in on the old count")
    XCTAssertTrue(play.launches.isEmpty)
    play.settings = RotationTrigger(minimumNotice: 120)
    try play.turn(first, tokens: 232_560, reply: "M3-DONE")
    await tick(first)
    let continued = await coordinator.status
    XCTAssertEqual(continued.wait, .notice(until: until))
    XCTAssertEqual(RotationBanners.display(continued, facts: facts, time: { _ in "soon" }).banner, banner)
    XCTAssertTrue(play.typed(into: first).isEmpty)
  }

  /// ⟲ A sub-agent that runs holds the request, and it goes by itself once the sub-agent ended (M3).
  func testASubAgentHoldsTheRequestUntilItEnds() async throws {
    try play.turn(first, tokens: 232_560, reply: "M2-DONE")
    play.setSubAgent(.running, pane: first)
    await tick(first)
    let held = await coordinator.status
    XCTAssertEqual(held.wait, .subAgentsRunning(SessionDependents(subAgents: 1)))
    XCTAssertTrue(play.typed(into: first).isEmpty)
    play.setSubAgent(.ended, pane: first)
    await tick(until: isRotated)
  }

  /// ⟲ A sub-agent Corc can't tell of: held, with its reason, and no write until the one click; then the request goes past that hold and only that.
  func testADoubtTakesTheOneClick() async throws {
    try play.turn(first, tokens: 232_560, reply: "M2-DONE")
    let unclear = SessionDependents(unclearSubAgents: 1)
    play.setSubAgent(.unread, pane: first, isDue: true)
    await tick(first)
    await tick(first)
    let held = await coordinator.status
    XCTAssertEqual(held.wait, .subAgentsRunning(unclear))
    XCTAssertTrue(play.typed(into: first).isEmpty)
    await coordinator.command(.rotateAnyway)
    await tick(until: isRotated)
    XCTAssertEqual(play.typed(into: first).count, 1)
  }

  /// The run with the kill switch going off once the cutover has won, right before Continue's write: ended, the write's verdict read.
  private func rotateWithTheKillSwitchOffAfterTheCutover() async throws {
    let play = self.play!
    await coordinator.setBeforeLeaseRelease { play.isTypingOn = false }
    try play.turn(first, tokens: 232_560, reply: "M2-DONE")
    await tick(until: isRotated)
    _ = await coordinator.waitForRun()
    XCTAssertFalse(play.isTypingOn)
    await coordinator.setBeforeLeaseRelease(nil)
  }

  /// ⟲ The kill switch between the launch and the switch (review-cx8d): no cutover. The fresh session ends, the old one keeps the pane, and it says why. Nothing is lost but the handoff turn.
  func testTheKillSwitchAfterTheLaunchStopsTheCutover() async throws {
    try play.turn(first, tokens: 232_560, reply: "M2-DONE")
    await tick(until: { self.play.launches.count == 1 })
    play.isTypingOn = false
    await tick(until: { await self.coordinator.status.lastRollback != nil })
    let status = await coordinator.status
    XCTAssertEqual(status.lastRollback, .typingTurnedOff)
    XCTAssertNotEqual(status.phase, .rotated)
    XCTAssertFalse(play.ended.contains(first), "the old session stays")
    XCTAssertTrue(play.typed(into: second).isEmpty)
    let active = await coordinator.lineage?.activeGeneration
    XCTAssertEqual(active, first.generation)
  }

  /// ⟲ A15: the kill switch between the cutover and "Continue". The cutover is done; the next write holds; the pane can't follow through, so no observation
  /// comes; the owner's own typing is free, and drops it. Nothing more is ever typed.
  func testTheKillSwitchStopsContinueAndTheOwnerCanType() async throws {
    try await rotateWithTheKillSwitchOffAfterTheCutover()
    XCTAssertTrue(play.typed(into: second).isEmpty, "the kill switch didn't stop Continue")
    let held = await coordinator.pendingContinue
    XCTAssertEqual(held, second)
    XCTAssertFalse(RotationAvailability.canFollowThrough(canLaunchSuccessor: true, use: play.use(of: second)))
    XCTAssertFalse(play.isInputLocked(second), "the owner can type")

    await coordinator.activity(.userInput, of: second)
    let dropped = await coordinator.pendingContinue
    XCTAssertNil(dropped)
    play.isTypingOn = true
    await tick(second)
    await tick(second)
    XCTAssertTrue(play.typed(into: second).isEmpty, "a dropped Continue came back")
  }

  /// ⟲ A15, mutant: the kill switch not stopping Continue. It goes off right after the pane read as at its prompt: the verdict at the write itself holds it.
  func testTheKillSwitchHoldsAContinueAlreadyOnItsWay() async throws {
    try await rotateWithTheKillSwitchOffAfterTheCutover()
    play.isTypingOn = true
    _ = play.pump(second)
    try await Task.sleep(nanoseconds: 700_000_000)
    let atItsPrompt = play.observation(of: second)
    XCTAssertEqual(atItsPrompt.input, .atPrompt)
    play.isTypingOn = false
    await coordinator.observe(atItsPrompt)
    XCTAssertTrue(play.typed(into: second).isEmpty, "typed with typing off")
    let held = await coordinator.pendingContinue
    XCTAssertEqual(held, second)
  }

  /// ⟲ On again before it was dropped: it goes.
  func testTheKillSwitchOnAgainLetsContinueGo() async throws {
    try await rotateWithTheKillSwitchOffAfterTheCutover()
    play.isTypingOn = true
    await tick(until: { self.play.typed(into: self.second).count == 1 })
  }

  /// ⟲ Nothing rotates with the toggle off. A pane launched off, at 96 %: no observation, no write.
  func testNothingRotatesWithTheToggleOff() async throws {
    try play.turn(first, tokens: 250_000, reply: "M2-DONE")
    play.isTypingOn = false
    for _ in 0..<5 { await tick(first) }
    XCTAssertTrue(play.typed(into: first).isEmpty)
    XCTAssertTrue(play.launches.isEmpty)
  }
}

struct CodexPlayArchive: HandoffArchive {
  func save(_ text: String, of agent: AgentRef, kind: HandoffKind) async throws -> URL {
    URL(fileURLWithPath: "/private/tmp/cx8-e2e-handoff.md")
  }
}

/// The CLI's side of `CodexRotationEndToEndTests`.
private enum CodexPlayError: Error { case launchRefused }

final class CodexPlay: RotationSessionControl, SuccessorLauncher, @unchecked Sendable {
  private struct Pane {
    let rollout: URL
    var signals: AgentPaneSignals
    var fold: RotationPaneFold
    var isDoubtDue = false
    var typed: [String] = []
    /// The box shows what the owner typed.
    var hasBoxText = false
  }

  private let lock = NSLock()
  private let folder: URL
  private let watch: RotationTurnWatch
  private var panes: [AgentRef: Pane] = [:]
  private var _launches: [SuccessorLaunchRequest] = []
  private var _ended: [AgentRef] = []
  private var _isTypingOn = true
  private var _compactsAtTheNextTurnsStart = false
  private var plans: Set<AgentRef> = []
  private var inputLocked: Set<AgentRef> = []
  private var doubtPasses: Set<AgentRef> = []
  private var planModeWaits: Set<AgentRef> = []
  private var _settings = RotationTrigger(minimumNotice: 0)
  private var _refusesLaunches = false
  /// When each pane's terminal last changed height (CX8d): the look can't read its box for `_redrawWindow` after, as a real pane can't until its CLI redraws.
  private var lastResize: [AgentRef: Date] = [:]
  private var _redrawWindow: TimeInterval = 0.25
  private var bannerChangesAtNextLook: Set<AgentRef> = []
  private var _resizesAtTheLock = false
  private var _readsNoMoreAtTheLock = false
  private var unreadable: Set<AgentRef> = []
  private var _typesDuringTheWait = false
  private var _typesAtTheLock = false
  private var _turnsTypingOffAtTheRequest = false
  private var _handoffStatusWord = "working"
  private var _leavesTheRequestInTheBox = false
  private var _readsItsScreen = false
  private var _wrapsItsBanner = false
  private var _sizeKeepsChanging = false
  private var _heldWrites: [String] = []
  private var _isViewAtStart = true
  private var shownPanes: Set<AgentRef> = []
  /// Successors launched and not adopted yet: hidden, with no view (a headless terminal answers them), as in the App.
  private var stagedPanes: Set<AgentRef> = []
  /// Those that were still staged when adopt came.
  private var adoptedFromStaging: Set<AgentRef> = []
  private var _makesViewAtAdopt = true

  init(folder: URL, watch: RotationTurnWatch) {
    self.folder = folder
    self.watch = watch
  }

  var launches: [SuccessorLaunchRequest] { lock.withLock { _launches } }
  var ended: [AgentRef] { lock.withLock { _ended } }
  func keepPlanMode(in agent: AgentRef) { _ = lock.withLock { plans.insert(agent) } }

  var settings: RotationTrigger {
    get { lock.withLock { _settings } }
    set { lock.withLock { _settings = newValue } }
  }
  var refusesLaunches: Bool {
    get { lock.withLock { _refusesLaunches } }
    set { lock.withLock { _refusesLaunches = newValue } }
  }
  var compactsAtTheNextTurnsStart: Bool {
    get { lock.withLock { _compactsAtTheNextTurnsStart } }
    set { lock.withLock { _compactsAtTheNextTurnsStart = newValue } }
  }
  var isTypingOn: Bool {
    get { lock.withLock { _isTypingOn } }
    set { lock.withLock { _isTypingOn = newValue } }
  }

  func isOpen(_ agent: AgentRef) -> Bool { lock.withLock { panes[agent] != nil } }
  func typed(into agent: AgentRef) -> [String] { lock.withLock { panes[agent]?.typed ?? [] } }
  func isInputLocked(_ agent: AgentRef) -> Bool { lock.withLock { inputLocked.contains(agent) } }

  func open(_ agent: AgentRef, launchedSecondsAgo: TimeInterval = 5) throws {
    let rollout = folder.appendingPathComponent("rollout-\(agent.generation.rawValue).jsonl")
    let spool = folder.appendingPathComponent("signals-\(agent.generation.rawValue).jsonl")
    try Data().write(to: spool)
    try Self.line(#""type":"session_meta","payload":{"id":"thread-\#(agent.generation.rawValue)","cli_version":"0.164.0"}"#).write(to: rollout)
    let thread = AgentPaneSignals(
      .init(
        agent: "agent-cx8", generation: agent.generation.rawValue, subscription: .codexPersonal, spoolPath: spool.path,
        launchedAt: Date().addingTimeInterval(-launchedSecondsAgo), launchVersion: "0.164.0", expectsStatusLine: false)
    ).followingCLIFile(rollout.path).feedingOutput(Data("\u{1B}[?2004h".utf8), at: Date().addingTimeInterval(-60))
    let watching = thread.codexThread
    let signals = thread.withCodexThread(watching.withHistory(ofFollow: watching.follow, hasSubAgent: false))
    lock.withLock { panes[agent] = Pane(rollout: rollout, signals: signals, fold: RotationPaneFold(provider: .codex)) }
  }

  private static func stamp(_ time: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: time)
  }

  private static func line(_ body: String, at time: Date = Date()) -> Data {
    Data(#"{"timestamp":"\#(stamp(time))",\#(body)}"#.utf8 + [0x0A])
  }

  private static func json(_ value: String) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: [value]), as: UTF8.self).dropFirst().dropLast().description
  }

  private func append(_ lines: [Data], to agent: AgentRef) throws {
    guard let url = lock.withLock({ panes[agent]?.rollout }) else { return }
    let handle = try FileHandle(forWritingTo: url)
    try handle.seekToEnd()
    for line in lines { try handle.write(contentsOf: line) }
    try handle.close()
  }

  /// One whole turn in 0.164's shapes (`Cx8Fixture`, session M).
  func turn(_ agent: AgentRef, prompt: String = "go on", tokens: Int, reply: String, at time: Date = Date()) throws {
    let id = UUID().uuidString.lowercased()
    let compacts = lock.withLock { () -> Bool in
      defer { _compactsAtTheNextTurnsStart = false }
      return _compactsAtTheNextTurnsStart
    }
    let mode = lock.withLock { plans.contains(agent) } ? "plan" : "default"
    try append(
      [
        Self.line(#""type":"event_msg","payload":{"type":"task_started","turn_id":"\#(id)","root_turn_id":"\#(id)","turn_attribution":{"turn_id":"\#(id)","turn_trigger":"user"},"model_context_window":258400}"#, at: time),
      ] + (compacts ? [Self.line(#""type":"compacted","payload":{"message":"summary"}"#, at: time)] : []) + [
        Self.line(#""type":"turn_context","payload":{"turn_id":"\#(id)","model":"gpt-6-luna","effort":"high","approval_policy":"never","sandbox_policy":{"type":"workspace-write","network_access":false,"exclude_tmpdir_env_var":false,"exclude_slash_tmp":false},"collaboration_mode":{"mode":"\#(mode)"}}"#, at: time),
        Self.line(#""type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":\#(Self.json(prompt))}],"internal_chat_message_metadata_passthrough":{"content_item_kinds":["user.text"]}}"#, at: time),
        Self.line(#""type":"event_msg","payload":{"type":"token_count","info":{"model_context_window":258400,"last_token_usage":{"total_tokens":\#(tokens)}},"rate_limits":null}"#, at: time),
        Self.line(#""type":"event_msg","payload":{"type":"task_complete","turn_id":"\#(id)","last_agent_message":\#(Self.json(reply))}"#, at: time),
      ], to: agent)
  }

  enum SubAgent { case running, unread, ended }

  /// What the pane's own reads of a sub-agent's file would find.
  func setSubAgent(_ state: SubAgent, pane: AgentRef, isDue: Bool = false) {
    let id = "00000000-0000-4000-8000-00000000c8a4"
    let now = Date()
    let started = #"{"timestamp":"\#(Self.stamp(Date()))","type":"event_msg","payload":{"type":"task_started","turn_id":"c","root_turn_id":"c"}}"#
    let open = CodexSubAgentTurns().noting(CodexRolloutRecordParser.parse(line: Data(started.utf8)))
    let ended = #"{"timestamp":"\#(Self.stamp(Date()))","type":"event_msg","payload":{"type":"task_complete","turn_id":"c","last_agent_message":"x"}}"#
    lock.withLock {
      guard let signals = panes[pane]?.signals else { return }
      var thread = signals.codexThread.notingSubAgent(.started(thread: id), at: now)
      switch state {
      case .running: thread = thread.withSubAgentFiles(CodexSubAgentFilesReport(reads: [id: .read(open)], nested: CodexSubAgentLedger()), at: now)
      case .unread: break
      case .ended:
        let done = open.noting(CodexRolloutRecordParser.parse(line: Data(ended.utf8)))
        thread = thread.withSubAgentFiles(CodexSubAgentFilesReport(reads: [id: .read(done)], nested: CodexSubAgentLedger()), at: now.addingTimeInterval(60))
      }
      panes[pane]?.signals = signals.withCodexThread(thread)
      panes[pane]?.isDoubtDue = isDue
    }
  }

  /// A drain, as the App's poll: the turn watch first, then the fold; what it found for the coordinator.
  func pump(_ agent: AgentRef) -> [AgentActivity] {
    let (events, found) = lock.withLock { () -> ([PaneSignalEvent], [AgentActivity]) in
      guard var pane = panes[agent] else { return ([], []) }
      let drained = pane.signals.draining(now: Date())
      pane.signals = drained.signals
      let step = pane.fold.applying(drained.events, lastPromptInputAt: drained.signals.machine.lastPromptInputAt)
      pane.fold = step.fold
      panes[agent] = pane
      return (drained.events, step.activity)
    }
    watch.feed(events, of: agent)
    return found
  }

  private var support: SignalSupport { SignalSupport(isCodexWriteEnabled: lock.withLock { _isTypingOn }) }

  /// The owner's Enter, with no prompt record: `/status`, a `/` command, a completion.
  func ownerPressesEnter(_ agent: AgentRef, at time: Date) {
    lock.withLock {
      guard let signals = panes[agent]?.signals else { return }
      panes[agent]?.signals = signals.recordingUserInput(isSubmitKey: false, isTextEdit: true, at: time.addingTimeInterval(-0.2))
        .recordingUserInput(isSubmitKey: true, at: time)
    }
  }

  /// The owner erases what the box shows: a key that is no text edit, ctrl-U. The box reads empty.
  func ownerErases(_ agent: AgentRef, at time: Date) {
    lock.withLock {
      guard let signals = panes[agent]?.signals else { return }
      panes[agent]?.signals = signals.recordingUserInput(isSubmitKey: false, at: time)
      panes[agent]?.hasBoxText = false
    }
  }

  /// The handoff request's Enter is withheld, as at 58x19 before CX8g: the text stays in the box, the breaker opens, and the write is `leftInTheBox`.
  var leavesTheRequestInTheBox: Bool {
    get { lock.withLock { _leavesTheRequestInTheBox } }
    set { lock.withLock { _leavesTheRequestInTheBox = newValue } }
  }

  /// The owner's keys, left unsent: the box shows them.
  func ownerTypes(_ agent: AgentRef, at time: Date) {
    lock.withLock {
      guard let signals = panes[agent]?.signals else { return }
      panes[agent]?.signals = signals.recordingUserInput(isSubmitKey: false, isTextEdit: true, at: time)
      panes[agent]?.hasBoxText = true
    }
  }

  /// A look at the pane's box, as `ClaudeBoxLook(codexOn:)` reads one: empty only when the box shows nothing.
  private func look(of pane: Pane?, agent: AgentRef) -> ClaudeBoxLook {
    let isAcross = lastResize[agent].map { Date().timeIntervalSince($0) < _redrawWindow } ?? false
    return ClaudeBoxLook(box: pane?.hasBoxText == true || isAcross || unreadable.contains(agent) ? .notSeen : .empty, at: Date())
  }

  /// The redraw takes this long after a change of height. Past `RotationCoordinator`'s wait, the look can't ever read in time.
  var redrawWindow: TimeInterval {
    get { lock.withLock { _redrawWindow } }
    set { lock.withLock { _redrawWindow = newValue } }
  }
  /// A banner changes the pane's height right before its next look, as Rotate Now's did live.
  func bannerChangesBeforeTheNextLook(_ agent: AgentRef) { _ = lock.withLock { bannerChangesAtNextLook.insert(agent) } }
  /// The input lock's banner changes the pane's height, as at the live `paused`.
  var resizesAtTheLock: Bool {
    get { lock.withLock { _resizesAtTheLock } }
    set { lock.withLock { _resizesAtTheLock = newValue } }
  }
  /// From the lock on, no look can read the box at all.
  var readsNoMoreAtTheLock: Bool {
    get { lock.withLock { _readsNoMoreAtTheLock } }
    set { lock.withLock { _readsNoMoreAtTheLock = newValue } }
  }
  /// The box can't be read, whatever the height did.
  func stopsReading(_ agent: AgentRef) { _ = lock.withLock { unreadable.insert(agent) } }
  /// The owner's key lands while the look waits for a redraw.
  var typesDuringTheWait: Bool {
    get { lock.withLock { _typesDuringTheWait } }
    set { lock.withLock { _typesDuringTheWait = newValue } }
  }
  /// The owner's key lands right before the lock.
  var typesAtTheLock: Bool {
    get { lock.withLock { _typesAtTheLock } }
    set { lock.withLock { _typesAtTheLock = newValue } }
  }

  /// The look reads a screen, by the real reader: Codex's idle box, whose rows a banner's change of height moves for `redrawWindow`, as a wrapping pane's did live (CX8f). A write waits as the real runner waits. Off: always the main conversation.
  var readsItsScreen: Bool {
    get { lock.withLock { _readsItsScreen } }
    set { lock.withLock { _readsItsScreen = newValue } }
  }
  /// The banner's buttons wrap to their own row: its change of height comes right before each first look (87 and 58 columns, live).
  var wrapsItsBanner: Bool {
    get { lock.withLock { _wrapsItsBanner } }
    set { lock.withLock { _wrapsItsBanner = newValue } }
  }
  /// The owner drags a divider: the size never settles.
  var sizeKeepsChanging: Bool {
    get { lock.withLock { _sizeKeepsChanging } }
    set { lock.withLock { _sizeKeepsChanging = newValue } }
  }
  /// #89: a pane has a view from its start. Off: its screen reads nothing until `show`, as every Codex pane's did before.
  var isViewAtStart: Bool {
    get { lock.withLock { _isViewAtStart } }
    set { lock.withLock { _isViewAtStart = newValue } }
  }
  /// The owner shows the pane: a view with no start of its own gets made here.
  func show(_ agent: AgentRef) { _ = lock.withLock { shownPanes.insert(agent) } }
  /// Adopt makes the successor's view, as `AgentLauncher.show` does with `makeViewAtStart`. Off: it doesn't, and only a Show does.
  var makesViewAtAdopt: Bool {
    get { lock.withLock { _makesViewAtAdopt } }
    set { lock.withLock { _makesViewAtAdopt = newValue } }
  }
  /// Each handoff request the verdict held at its write: the false first tries of a narrow pane.
  var heldWrites: [String] { lock.withLock { _heldWrites } }

  /// A pane's idle box as Codex draws it. Within `redrawWindow` of a change of height its rows sit one row off, so the reader finds no box, as live. Called under `lock`. The App's order (#89): a
  /// pane's view comes at its start, a staged successor's at adopt, and any pane's at a Show.
  private func screen(of agent: AgentRef) -> PaneScreen? {
    guard _isViewAtStart && !stagedPanes.contains(agent) || shownPanes.contains(agent) else { return nil }
    let since = _sizeKeepsChanging ? 0 : lastResize[agent].map { Date().timeIntervalSince($0) }
    let isMoved = _sizeKeepsChanging || since.map { $0 < _redrawWindow } ?? false
    let box = Array(repeating: "", count: 36) + ["› Ask Codex to do anything", "", "  GPT-6-Luna low · /private/tmp/x", "  ? for shortcuts"]
    let rows = isMoved ? box + [""] : box
    let facts = ViewFacts(
      columns: 87, rows: rows.count, ptyColumns: 87, ptyRows: rows.count, topVisibleRow: 0, bufferBase: 0, feed: ViewFeed().snapshot(at: 0),
      focus: .init(isFirstResponder: false, isWindowKey: false, isAppActive: false, isFocusReporting: false), secondsSinceSizeChange: since)
    return PaneScreen(rows: rows, cursorRow: 36, cursorColumn: 2, isCursorVisible: true, isAlternateScreen: true, view: facts)
  }

  /// The word the next handoff's STATUS line says.
  var handoffStatusWord: String {
    get { lock.withLock { _handoffStatusWord } }
    set { lock.withLock { _handoffStatusWord = newValue } }
  }

  /// The owner's toggle goes off right after the handoff request goes in, as in the live run.
  var turnsTypingOffAtTheRequest: Bool {
    get { lock.withLock { _turnsTypingOffAtTheRequest } }
    set { lock.withLock { _turnsTypingOffAtTheRequest = newValue } }
  }

  /// The CLI drew something `seconds` ago.
  func outputCame(_ agent: AgentRef, secondsAgo seconds: TimeInterval) {
    lock.withLock {
      guard let signals = panes[agent]?.signals else { return }
      panes[agent]?.signals = signals.feedingOutput(Data("x".utf8), at: Date().addingTimeInterval(-seconds))
    }
  }

  /// Corc types a turn into the pane, as the injector does: a message, say, with no Enter of the owner's.
  func corcTypesATurn(_ agent: AgentRef, tokens: Int, reply: String) throws {
    lock.withLock {
      guard let signals = panes[agent]?.signals else { return }
      panes[agent]?.signals = signals.notingAutomationWrite(at: Date().addingTimeInterval(-0.01))
    }
    try turn(agent, prompt: "A message from another agent.", tokens: tokens, reply: reply)
  }

  func use(of agent: AgentRef) -> AgentAutomationUse {
    let signals = lock.withLock { panes[agent]?.signals }
    let gate = signals?.writeGate(support)
    var pause: WritePause?
    if case .paused(let found)? = gate { pause = found }
    return .of(launch: AgentLaunchFacts(provider: .codex, writeGate: .allowed, lineage: .usable), offReason: nil, livePause: pause)
  }

  private func verdict(_ kind: WriteKind, of agent: AgentRef) -> InjectionVerdict? {
    lock.withLock {
      guard let signals = panes[agent]?.signals else { return nil }
      let shown = screen(of: agent)
      let reading: CodexScreenReading = _readsItsScreen ? CodexScreenReader.read(shown, hasHadSubAgent: false, threadName: nil) : .mainConversation
      let box = _readsItsScreen && panes[agent]?.hasBoxText != true ? ClaudeBoxLook(codexOn: shown, hasHadSubAgent: false, threadName: nil, at: Date()) : look(of: panes[agent], agent: agent)
      // As `AgentSignalsService.verdict`: every look is one that may answer an Enter.
      panes[agent]?.signals = signals.notingBoxLook(box)
      let context = VerdictContext(
        writeGate: signals.writeGate(SignalSupport(isCodexWriteEnabled: _isTypingOn)), terminal: signals.terminal,
        claudeBox: box, codexScreen: reading, isSubAgentDoubtPassed: doubtPasses.contains(agent),
        isPlanModeWait: planModeWaits.contains(agent))
      return panes[agent]?.signals.machine.injectionVerdict(for: kind, now: Date(), context: context)
    }
  }

  func holds(_ kind: WriteKind, of agent: AgentRef) -> [InjectionHold] { verdict(kind, of: agent)?.holds ?? [] }

  func observation(of agent: AgentRef, owner: OwnerCommand? = nil) -> RotationObservation {
    let holds = verdict(.handoffRequest, of: agent)?.holds
    return lock.withLock {
      let pane = panes[agent]!
      let now = Date()
      let reading = RotationPaneReading(
        agent: agent, provider: .codex, state: pane.signals.machine.state, holds: holds, reading: pane.signals.reading(now: now),
        lastCleanTurnEndAt: pane.signals.machine.lastCleanTurnEndAt, isTurnOpen: pane.signals.machine.isTurnOpen,
        dependents: pane.signals.machine.dependents, codexSession: pane.signals.codexSession, isSubAgentDoubtDue: pane.isDoubtDue,
        isGoalDriven: pane.signals.isCodexGoalDriven(now: now), isEnterAwaitingCount: pane.signals.isCodexEnterAwaitingCount)
      return RotationObservationMaker.observation(
        reading, work: pane.fold.work(now: now), protectedOperations: [], owner: owner, settings: _settings, isOptedOut: false)
    }
  }

  // MARK: RotationSessionControl

  func write(_ line: String, to agent: AgentRef, lease: AutomationLease) async -> RotationWriteOutcome {
    guard let kind = RotationLineKind.of(line) else { return .held("not a rotation line") }
    if readsItsScreen { _ = await PaneInjectionRunner { try await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }.drainPastSizeChange(of: PlayLook(play: self, agent: agent, kind: kind), for: kind) }
    if let hold = verdict(kind, of: agent)?.holds.first {
      if kind == .handoffRequest { lock.withLock { _heldWrites.append(hold.text) } }
      return .held(hold.text)
    }
    if kind == .handoffRequest, leavesTheRequestInTheBox {
      lock.withLock {
        panes[agent]?.typed.append(line)
        panes[agent]?.hasBoxText = true
        if let signals = panes[agent]?.signals {
          panes[agent]?.signals = signals.openingBreaker(at: Date(), reason: "held").notingWriteLeftInBox(.handoffRequest, at: Date())
        }
      }
      return .leftInTheBox
    }
    lock.withLock {
      panes[agent]?.typed.append(line)
      if let signals = panes[agent]?.signals { panes[agent]?.signals = signals.notingAutomationWrite(at: Date().addingTimeInterval(-0.01)) }
    }
    do {
      switch kind {
      case .handoffRequest:
        if turnsTypingOffAtTheRequest {
          turnsTypingOffAtTheRequest = false
          isTypingOn = false
        }
        let nonce = String(line.dropFirst("Corc rotation ".count).prefix { $0 != ":" })
        let reply = "\(RotationTemplates.handoffBegin(nonce))\nGoal: ship it.\nSTATUS: \(handoffStatusWord)\n\(RotationTemplates.handoffEnd(nonce))"
        try turn(agent, prompt: line, tokens: 233_000, reply: reply)
      default:
        try turn(agent, prompt: line, tokens: 40_000, reply: "Going on.")
      }
    } catch {
      return .uncertain
    }
    return .recorded
  }

  func hold(_ agent: AgentRef) async {}
  func release(_ agent: AgentRef) async { _ = lock.withLock { doubtPasses.remove(agent) } }
  func passSubAgentDoubt(_ agent: AgentRef) async { _ = lock.withLock { doubtPasses.insert(agent) } }
  func setPlanModeWait(_ isWaiting: Bool, of agent: AgentRef) async {
    lock.withLock {
      if isWaiting { planModeWaits.insert(agent) } else { planModeWaits.remove(agent) }
    }
  }
  func lockInput(_ agent: AgentRef) async {
    lock.withLock {
      inputLocked.insert(agent)
      if _resizesAtTheLock { lastResize[agent] = Date() }
      if _readsNoMoreAtTheLock { unreadable.insert(agent) }
    }
    // A key no tick read yet, as `turnSettle`'s own drain leaves it: the last look is what finds it.
    if typesAtTheLock {
      ownerTypes(agent, at: Date().addingTimeInterval(-0.01))
      _ = pump(agent)
    }
  }
  func unlockInput(_ agent: AgentRef) async { _ = lock.withLock { inputLocked.remove(agent) } }
  func unsentInput(_ agent: AgentRef) async -> UnsentInput? {
    lock.withLock {
      if bannerChangesAtNextLook.remove(agent) != nil || _wrapsItsBanner { lastResize[agent] = Date() }
      guard let pane = panes[agent] else { return nil }
      let box = look(of: pane, agent: agent)
      // As `AgentSignalsService.unsentInput`: the look is noted, then the machine reads it.
      let signals = pane.signals.notingBoxLook(box)
      panes[agent]?.signals = signals
      return signals.machine.unsentInput(now: Date(), seen: box, terminal: signals.terminal)
    }
  }
  func isTypingOff(_ agent: AgentRef) async -> Bool { !isTypingOn }
  func isLookAcrossResize(_ agent: AgentRef) async -> Bool {
    let isAcross = lock.withLock { _sizeKeepsChanging || lastResize[agent].map { Date().timeIntervalSince($0) < _redrawWindow } ?? false }
    if isAcross, lock.withLock({ defer { _typesDuringTheWait = false }; return _typesDuringTheWait }) { ownerTypes(agent, at: Date()) }
    return isAcross
  }
  func backgroundProcesses(of agent: AgentRef) async -> [ProtectedOperation] { [] }
  func helpersInFlight(of agent: AgentRef) async -> [ProtectedOperation] { [] }
  func stopPhaseProcesses(of agent: AgentRef) async -> [ProtectedOperation] { [] }
  func turnSettle(of agent: AgentRef, since handoff: HandoffMark) async -> TurnSettle {
    _ = pump(agent)
    return lock.withLock { panes[agent]?.signals.turnSettle(now: Date(), since: handoff) ?? .settled }
  }
  func dependents(of agent: AgentRef) async -> SessionDependents {
    _ = pump(agent)
    return lock.withLock { panes[agent]?.signals.machine.dependents ?? .none }
  }
  func end(_ agent: AgentRef) async -> Bool {
    lock.withLock { _ended.append(agent) }
    return true
  }
  func end(process: AgentProcessIdentity) async -> Bool { true }

  // MARK: SuccessorLauncher

  func launch(_ request: SuccessorLaunchRequest) async throws -> SuccessorHandle {
    lock.withLock { _launches.append(request) }
    if refusesLaunches { throw CodexPlayError.launchRefused }
    try open(request.successor)
    _ = lock.withLock { stagedPanes.insert(request.successor) }
    let word = ReplyCapture.readyWord
    let start = try XCTUnwrap(request.kickoff.range(of: "reply with exactly \(word) "))
    let nonce = String(request.kickoff[start.upperBound...].prefix { $0 != " " })
    try turn(request.successor, prompt: request.kickoff, tokens: 20_000, reply: RotationTemplates.readyLine(nonce))
    let generation = request.successor.generation.rawValue
    return SuccessorHandle(
      agent: request.successor, paneID: UUID(), process: AgentProcessIdentity(pid: Int32(4_240 + generation), startMicroseconds: generation),
      conversation: ConversationID("rollout-\(generation)"))
  }

  func boundConversation(of successor: SuccessorHandle) async -> ConversationID? { successor.conversation }
  func adopt(_ successor: SuccessorHandle, replacing predecessor: AgentRef) async -> AdoptOutcome {
    lock.withLock {
      if stagedPanes.contains(successor.agent) { adoptedFromStaging.insert(successor.agent) }
      if _makesViewAtAdopt { stagedPanes.remove(successor.agent) }
    }
    return .adopted(warning: nil)
  }

  /// The successor has no view yet: launched, and not adopted (or adopted with no view made).
  func isStaged(_ agent: AgentRef) -> Bool { lock.withLock { stagedPanes.contains(agent) } }
  /// It had no view up to its adopt.
  func wasStagedAtAdopt(_ agent: AgentRef) -> Bool { lock.withLock { adoptedFromStaging.contains(agent) } }
  func discard(_ paneID: UUID) async -> Bool { true }
  func launchRefusal(for target: RotationTarget, replacing predecessor: AgentRef) async -> String? { nil }
  func launchesWithMessageTools(for target: RotationTarget, replacing predecessor: AgentRef) async -> Bool { false }
  func launchFolder(replacing predecessor: AgentRef) async -> String? { nil }

  /// One drain for the real runner's wait: what the screen reads now.
  fileprivate func drainedState(of agent: AgentRef) -> InjectionPaneState {
    lock.withLock {
      let signals = panes[agent]!.signals
      let reading = CodexScreenReader.read(screen(of: agent), hasHadSubAgent: false, threadName: nil)
      let context = VerdictContext(writeGate: .allowed, terminal: signals.terminal, codexScreen: reading)
      return InjectionPaneState(now: Date(), signals: signals, context: context)
    }
  }
}

/// `CodexPlay` as the runner's wait sees it. Nothing is written through it.
private struct PlayLook: InjectionPane {
  let play: CodexPlay
  let agent: AgentRef
  let kind: WriteKind

  func drain() async -> InjectionPaneState { play.drainedState(of: agent) }
  func write(_ bytes: Data) async throws {}
  func writeEnter(_ bytes: Data, decidedAt: Date) async throws -> Bool { false }
  func noteAutomationWrite(at time: Date) async {}
  func noteBytesWentIn() async {}
  func openBreaker(at time: Date, reason: String) async {}
  func watchRecord(_ id: UUID, markers: [String], since: Date) async {}
  func endWatch(_ id: UUID) async {}
}
