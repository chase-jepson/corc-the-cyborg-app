@testable import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import OrchestrationCore
@testable import SessionRotation

/// CX8g, finding 3 of the second on-screen run (docs/evidence/codex-live-cx8f-2026-11-05.md), through `CodexPlay`: after a withheld Enter or any key since the last clean turn end, on an idle pane, no run started and none stopped,
/// under "Rotating when the agent pauses": 96 s, 84 s and 44 s watched. A settled look at the idle main box frees it, a real draft holds in true words, and nothing goes on top of Corc's own text. No real turn.
final class CodexIdlePaneRotationTests: CodexPlayTestCase {
  /// 90 %: past the forced mark.
  private let tokensPastTheMarks = 232_560
  /// 40 %: under every mark.
  private let tokensUnderTheMarks = 103_360
  private let requestWords = "Corc's handoff request is in this session's box. Erase it, and the rotation goes on."
  /// Longer than the strictest settle.
  private let pastTheSettle: UInt64 = 3_300_000_000

  /// An idle pane at a real count, its last turn long over.
  private func idle(tokens: Int) throws {
    try play.turn(first, tokens: tokens, reply: "M0-DONE", at: Date().addingTimeInterval(-30))
    _ = play.pump(first)
  }

  private func rotateNow() async {
    await coordinator.observe(play.observation(of: first, owner: .rotateNow))
  }

  private func banner() async -> String? {
    let status = await coordinator.status
    return RotationBanners.display(status, facts: RotationBannerFacts(percent: 40, mode: .automatic, provider: .codex), time: { _ in "" }).banner?.text
  }

  /// ⟲ The live stall: a key since the last turn end, the box empty by now, Rotate Now. It goes with no prompt, on a settled look.
  func testAnErasedDraftFreesRotateNow() async throws {
    try idle(tokens: tokensUnderTheMarks)
    play.ownerTypes(first, at: Date())
    play.ownerErases(first, at: Date())
    await rotateNow()
    let waiting = await coordinator.status
    XCTAssertEqual(waiting.phase, .awaitingSafePoint, "\(waiting)")
    await tick(until: isRotated)
    XCTAssertEqual(play.typed(into: first).count, 1)
  }

  /// ⟲ Mutant: the draft's words gone. A real draft, Rotate Now: the banner says what it waits for, nothing is typed over it, and it stands past any settle. The look can't read here at all: "can't read" is never empty.
  func testARealDraftHoldsInTrueWords() async throws {
    try idle(tokens: tokensUnderTheMarks)
    play.ownerTypes(first, at: Date().addingTimeInterval(-30))
    await rotateNow()
    let words = await banner()
    XCTAssertEqual(words, RotationObservationMaker.draftInTheBox)
    try await Task.sleep(nanoseconds: pastTheSettle)
    await tick(first)
    let later = await banner()
    XCTAssertEqual(later, RotationObservationMaker.draftInTheBox)
    XCTAssertTrue(play.typed(into: first).isEmpty)
    XCTAssertTrue(play.launches.isEmpty)
    // The owner erases it, and the click goes on its own.
    play.ownerErases(first, at: Date())
    await tick(until: isRotated)
  }

  /// ⟲ The same with the settled look unable to read, and no text in it as far as the play knows: it holds.
  func testALookThatCantReadNeverFreesIt() async throws {
    try idle(tokens: tokensUnderTheMarks)
    play.ownerTypes(first, at: Date().addingTimeInterval(-30))
    play.ownerErases(first, at: Date().addingTimeInterval(-30))
    play.stopsReading(first)
    await rotateNow()
    try await Task.sleep(nanoseconds: pastTheSettle)
    await tick(first)
    let words = await banner()
    XCTAssertEqual(words, RotationObservationMaker.draftInTheBox)
    XCTAssertTrue(play.typed(into: first).isEmpty)
  }

  /// ⟲ Mutant: `wasStoppedAtTheBox`. Try Again with a draft still in the box, on an automatic plan under its marks: live, the banner went and nothing started. It says what it waits for, and goes once the box is empty.
  func testTryAgainWithADraftSaysWhatItWaitsFor() async throws {
    try idle(tokens: tokensPastTheMarks)
    try await Task.sleep(nanoseconds: 700_000_000)
    let atItsPrompt = play.observation(of: first)
    play.ownerTypes(first, at: Date().addingTimeInterval(-10))
    await coordinator.observe(atItsPrompt)
    _ = await coordinator.waitForRun()
    let stopped = await coordinator.status
    XCTAssertEqual(stopped.lastRollback, .unsentDraft)
    // The count is under the marks by now, as a live /compact or a low flag left it: nothing is due on its own.
    try play.turn(first, tokens: tokensUnderTheMarks, reply: "M1-DONE", at: Date().addingTimeInterval(-5))
    _ = play.pump(first)
    play.ownerTypes(first, at: Date().addingTimeInterval(-4))
    await coordinator.observe(play.observation(of: first, owner: .tryAgain))
    let words = await banner()
    XCTAssertEqual(words, RotationObservationMaker.draftInTheBox)
    XCTAssertTrue(play.launches.isEmpty)
    play.ownerErases(first, at: Date())
    await tick(until: isRotated)
  }

  /// ⟲ Item 1's first finding, overnight: Corc's own request left in the box. No click starts a second one on top, the words say what to do, and the owner's erase frees it.
  func testCorcsRequestInTheBoxWaitsInItsOwnWordsAndNothingGoesOnTop() async throws {
    try idle(tokens: tokensPastTheMarks)
    play.leavesTheRequestInTheBox = true
    await tick(until: hasStopped)
    let stopped = await coordinator.status
    XCTAssertEqual(stopped.lastRollback, .inputNotConfirmed)
    XCTAssertEqual(play.typed(into: first).count, 1)
    await tick(first)
    let words = await banner()
    XCTAssertEqual(words, requestWords)
    await rotateNow()
    let clicked = await banner()
    XCTAssertEqual(clicked, requestWords, "Rotate Now says the same")
    try await Task.sleep(nanoseconds: pastTheSettle)
    await tick(first)
    _ = await coordinator.waitForRun()
    XCTAssertEqual(play.typed(into: first).count, 1, "nothing on top, however long it stands")
    let still = await banner()
    XCTAssertEqual(still, requestWords)
    // Erased, with a settled look: the same click goes.
    play.leavesTheRequestInTheBox = false
    play.ownerErases(first, at: Date())
    await tick(until: isRotated)
    XCTAssertEqual(play.typed(into: first).count, 2)
  }

  /// After a failed request, the owner's Cancel command closes the episode without erasing the request.
  func testCancelLeavesTheRequestInTheBoxWithRotationsOriginalWords() async throws {
    try idle(tokens: tokensUnderTheMarks)
    play.leavesTheRequestInTheBox = true
    await rotateNow()
    await tick(until: hasStopped)
    let before = await banner()
    XCTAssertEqual(before, requestWords)

    await coordinator.observe(play.observation(of: first, owner: .cancel))
    let cancelled = await coordinator.status
    let after = await banner()
    XCTAssertEqual(cancelled.phase, .rolledBack)
    XCTAssertEqual(cancelled.closedEpisodes, 1)
    XCTAssertEqual(after, "Rotation didn't finish: Corc couldn't confirm its input. This session keeps working.")
    let messageHolds = play.holds(.message, of: first)
    XCTAssertTrue(messageHolds.contains(.ownWriteInBox(.handoffRequest)), "\(messageHolds)")
    XCTAssertEqual(MessageReadiness.hold(for: messageHolds), .inputUnconfirmed, "the open breaker still ranks ahead of the request")
    XCTAssertEqual(InjectionHold.ownWriteInBox(.handoffRequest).text, requestWords)
  }

  /// ⟲ Mutant: the stuck request's first words as they were. CX8j, live: "Rotation didn't finish: Corc couldn't confirm its input." stood until a click on Try Again, and only then came the clear words. An owner's Rotate Now, under every mark: the first words say what to do, and the erase alone goes on, as they say.
  func testAStuckRequestsFirstWordsSayWhatToDo() async throws {
    try idle(tokens: tokensUnderTheMarks)
    play.leavesTheRequestInTheBox = true
    await rotateNow()
    await tick(until: hasStopped)
    let words = await banner()
    XCTAssertEqual(words, requestWords)
    let stopped = await coordinator.status
    XCTAssertEqual(stopped.lastRollback, .inputNotConfirmed, "the journal and the count keep their reason")
    XCTAssertEqual(play.typed(into: first).count, 1)
    await tick(first)
    let later = await banner()
    XCTAssertEqual(later, requestWords)
    XCTAssertEqual(play.typed(into: first).count, 1, "nothing on top")
    play.leavesTheRequestInTheBox = false
    play.ownerErases(first, at: Date())
    await tick(until: isRotated)
    XCTAssertEqual(play.typed(into: first).count, 2)
  }

  /// ⟲ Mutant: no bound on the owner's request. It stuck twice on one click, with the box read empty between: the failure's words show, and only a click goes on. The box's words would say the rotation goes on, and it doesn't.
  func testAStuckRequestStopsAtItsBoundInTheFailuresWords() async throws {
    try idle(tokens: tokensUnderTheMarks)
    play.leavesTheRequestInTheBox = true
    await rotateNow()
    await tick(until: hasStopped)
    play.ownerErases(first, at: Date())
    let (play, agent) = (play!, first)
    await tick(until: { play.typed(into: agent).count == 2 })
    _ = await coordinator.waitForRun()
    let words = await banner()
    XCTAssertEqual(words, "Rotation didn't finish: Corc couldn't confirm its input. This session keeps working.")
    play.ownerErases(first, at: Date())
    try await Task.sleep(nanoseconds: pastTheSettle)
    await tick(first)
    _ = await coordinator.waitForRun()
    XCTAssertEqual(play.typed(into: first).count, 2, "no third try with no click")
  }

  /// ⟲ Mutant: `Rotating when the agent pauses` in the idle path. Only a turn really running keeps those words.
  func testTheOldWordsStayOnlyForATurnReallyRunning() async throws {
    try idle(tokens: tokensUnderTheMarks)
    play.ownerPressesEnter(first, at: Date().addingTimeInterval(-10))
    play.stopsReading(first)
    let reading = play.observation(of: first, owner: .rotateNow)
    XCTAssertNotEqual(reading.input, .atPrompt)
    await coordinator.observe(reading)
    let idleWords = await banner()
    XCTAssertEqual(idleWords, InjectionHold.unseenEnter.text)
    let busy = RotationStatus(phase: .awaitingSafePoint, reason: .owner, wait: .notAtPrompt(InjectionHold.agentWorking.text))
    let running = RotationBanners.display(busy, facts: RotationBannerFacts(percent: 40, mode: .automatic, provider: .codex), time: { _ in "" }).banner?.text
    XCTAssertEqual(running, "Rotating when the agent pauses.")
  }

  // MARK: The maker

  private func paneReading(_ holds: [InjectionHold], provider: Provider = .codex, isTurnOpen: Bool = false) -> RotationPaneReading {
    RotationPaneReading(
      agent: first, provider: provider, state: .atPrompt(since: Date()), holds: holds, reading: .unavailable(provider, reason: "none"), lastCleanTurnEndAt: Date(), isTurnOpen: isTurnOpen, dependents: .none)
  }

  private func input(_ holds: [InjectionHold], provider: Provider = .codex, isTurnOpen: Bool = false) -> RotationInputState {
    RotationObservationMaker.input(of: paneReading(holds, provider: provider, isTurnOpen: isTurnOpen))
  }

  /// What the App's poll hands the coordinator for these holds, with the owner's Rotate Now standing.
  private func observe(_ holds: [InjectionHold], owner: OwnerCommand? = nil) async {
    await coordinator.observe(
      RotationObservationMaker.observation(
        paneReading(holds), work: .none, protectedOperations: [], owner: owner, settings: RotationTrigger(minimumNotice: 0), isOptedOut: false))
  }

  private let settling = InjectionHold.codexScreenUnclear(.sizeSettling)

  /// ⟲ Mutants: the settling look speaks; the maker never says it settles. The live loop: a doubt stands on an idle pane, its words are longer than the short ones, and each flip changed the banner's height and so reopened the window, about every 3 s, for as long as the doubt stood. Across the window the words don't change.
  func testABannerKeepsItsWordsAcrossASizeChange() async throws {
    let doubt = InjectionHold.codexScreenUnclear(.statusLineCut)
    await observe([settling], owner: .rotateNow)
    let before = await banner()
    XCTAssertEqual(before, RotationObservationMaker.rotatingInAMoment, "no words yet: the short ones")
    await observe([doubt])
    let doubts = await banner()
    XCTAssertEqual(doubts, doubt.text)
    for _ in 0..<3 {
      await observe([settling])
      let inside = await banner()
      XCTAssertEqual(inside, doubt.text)
      await observe([.recentOutput, .turnSettling, settling])
      let redrawing = await banner()
      XCTAssertEqual(redrawing, doubt.text, "the redraw's own output says nothing new either")
      await observe([doubt])
      let outside = await banner()
      XCTAssertEqual(outside, doubt.text)
    }
  }

  /// ⟲ Mutant: any hold with a settling size keeps the words. What stands speaks over a settling size, and a hold that passes by itself with no size on its way keeps its short words.
  func testOnlyASizeAloneKeepsTheWords() async throws {
    let doubt = InjectionHold.codexScreenUnclear(.statusLineCut)
    await observe([doubt], owner: .rotateNow)
    await observe([settling, .userDraft])
    let draft = await banner()
    XCTAssertEqual(draft, RotationObservationMaker.draftInTheBox, "the owner's draft speaks")
    await observe([doubt])
    await observe([.recentOutput])
    let passing = await banner()
    XCTAssertEqual(passing, RotationObservationMaker.rotatingInAMoment)
    XCTAssertFalse(RotationObservationMaker.isSizeSettling(paneReading([settling], provider: .claude)), "Claude's panes never say so")
    XCTAssertFalse(RotationObservationMaker.isSizeSettling(paneReading([.recentOutput])))
    XCTAssertTrue(RotationObservationMaker.isSizeSettling(paneReading([.recentOutput, settling])))
  }

  /// ⟲ Each idle hold's words, on Codex. Corc's own text first, then the owner's. What passes by itself gets short words, and an open turn keeps the old ones.
  func testTheIdleWordsOnCodex() {
    XCTAssertEqual(input([.recentOutput, .ownWriteInBox(.handoffRequest), .breakerOpen("x")]), .idleHold(requestWords))
    XCTAssertEqual(input([.recentOutput, .userTyping]), .idleHold(RotationObservationMaker.draftInTheBox))
    XCTAssertEqual(input([.userDraft]), .idleHold(RotationObservationMaker.draftInTheBox))
    XCTAssertEqual(input([.unseenEnter]), .idleHold(InjectionHold.unseenEnter.text))
    XCTAssertEqual(input([.recentOutput, .turnSettling, .codexScreenUnclear(.sizeSettling)]), .idleHold(RotationObservationMaker.rotatingInAMoment))
    XCTAssertEqual(input([.recentOutput, .codexScreenUnclear(.inputBoxHidden)]), .idleHold(InjectionHold.codexScreenUnclear(.inputBoxHidden).text))
    XCTAssertEqual(input([.userTyping], isTurnOpen: true), .busy(InjectionHold.agentWorking.text))
    XCTAssertEqual(input([.agentWorking, .userTyping]), .busy(InjectionHold.agentWorking.text))
  }

  /// ⟲ Claude has the same fault with a draft or an unseen Enter on an idle pane, and its verdict's own words are true there. Only the words move: it waits as it did, and every other hold reads as before.
  func testClaudesWordsOnlyAndOnlyForTheOwnersInput() {
    XCTAssertEqual(input([.userTyping], provider: .claude), .idleHold(InjectionHold.userTyping.text))
    XCTAssertEqual(input([.recentOutput, .userDraft], provider: .claude), .idleHold(InjectionHold.userDraft.text))
    XCTAssertEqual(input([.unseenEnter], provider: .claude), .idleHold(InjectionHold.unseenEnter.text))
    XCTAssertEqual(input([.recentOutput], provider: .claude), .busy(InjectionHold.recentOutput.text))
    XCTAssertEqual(input([.breakerOpen("x")], provider: .claude), .busy(InjectionHold.breakerOpen("x").text))
  }
}
