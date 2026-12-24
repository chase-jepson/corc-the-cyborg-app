import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// Chase's ruling, 2026-11-04: "Add a waiting status". Live (CX8b), a session told "do not start step 2 until I say so" handed off with `STATUS: working`, and Continue made the fresh session start
/// step 2, in 2 of 3. `waiting` gets no Continue, and its Done banner stands until the owner's key. It goes on Plan's wait path, but holds no message: an agent told to wait keeps that rule from its
/// handoff, and a sender's message is a real input it should see. The same on Claude and Codex.
final class WaitingStatusRotationTests: XCTestCase {
  private let waitingNote = "This session is waiting for you, so Corc didn't start the work. Tell it what to do."
  private let planNote = "Plan mode didn't carry over, so Corc didn't start the work. Set it again with /plan, or tell this session what to do."
  private let planNoteNoWork = "Plan mode didn't carry over. Set it again with /plan, or tell this session what to do."

  private func continues(in fixture: RotationFixture) async -> Int {
    await fixture.control.writtenLines.filter { $0.hasSuffix("Continue with the next step from the handoff.") }.count
  }

  private func rotated(_ account: Subscription, status word: String, carried: CarriedSession = CarriedSession()) async throws -> (RotationFixture, RotationStatus?) {
    let fixture = try await RotationFixture.make(account: account)
    fixture.turnEnds.setHandoff(.handoff(status: word))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, carried: carried))
    return (fixture, await fixture.runEnd())
  }

  private func third(_ fixture: RotationFixture) -> AgentRef {
    AgentRef(agentID: fixture.agent, generation: try! fixture.second.generation.next())
  }

  // MARK: The word

  /// ⟲ The capture reads it, with what a real reply may add after it.
  func testTheCaptureReadsWaiting() {
    XCTAssertEqual(HandoffCapture.status(of: "Goal: x\nSTATUS: waiting"), .waiting)
    XCTAssertEqual(HandoffCapture.status(of: "Goal: x\n**STATUS: waiting (you were told to wait)**"), .waiting)
    XCTAssertEqual(HandoffCapture.status(of: "Goal: x\nSTATUS: Waiting for the user"), .waiting)
    XCTAssertEqual(HandoffCapture.status(of: "Goal: x\nSTATUS: maybe"), .unknown)
  }

  // MARK: Both providers

  /// ⟲ Mutant: `waiting` getting a Continue. None, on either provider. The session waits, says so, and holds no message.
  func testWaitingGetsNoContinueOnEitherProvider() async throws {
    for account in [Subscription.claudePersonal, .codexPersonal] {
      let (fixture, ended) = try await rotated(account, status: "waiting")
      XCTAssertEqual(ended?.phase, .rotated, "\(account)")
      let continued = await continues(in: fixture)
      XCTAssertEqual(continued, 0, "\(account)")
      let pending = await fixture.coordinator.pendingContinue
      XCTAssertNil(pending, "\(account)")
      XCTAssertEqual(ended?.isWaitingForOwner, true, "\(account)")
      XCTAssertEqual(ended?.isWaitingAfterPlanMode, false, "\(account)")
      XCTAssertEqual(ended?.launchNote, waitingNote, "\(account)")
      let entries = await fixture.log.entries
      XCTAssertFalse(entries.contains { $0.hasPrefix("planWait") }, "\(account): no hold on its messages: \(entries)")
    }
  }

  /// ⟲ `working` still gets its Continue, and no wait, on either provider.
  func testWorkingStillGetsContinueOnEitherProvider() async throws {
    for account in [Subscription.claudePersonal, .codexPersonal] {
      let (fixture, ended) = try await rotated(account, status: "working")
      let continued = await continues(in: fixture)
      XCTAssertEqual(continued, 1, "\(account)")
      XCTAssertEqual(ended?.isWaitingForOwner, false, "\(account)")
      XCTAssertNil(ended?.launchNote, "\(account)")
    }
  }

  /// ⟲ `done` behaves as it did: no Continue, no wait, no word on the banner. (`blocked` kept its banner from 2026-11-12, CT-266: `BlockedStatusRotationTests`.)
  func testDoneBehavesAsItDid() async throws {
    for account in [Subscription.claudePersonal, .codexPersonal] {
      for word in ["done"] {
        let (fixture, ended) = try await rotated(account, status: word)
        let continued = await continues(in: fixture)
        XCTAssertEqual(continued, 0, "\(word) \(account)")
        XCTAssertEqual(ended?.isWaitingForOwner, false, "\(word) \(account)")
        XCTAssertNil(ended?.launchNote, "\(word) \(account)")
      }
    }
  }

  // MARK: A status nobody can read (round 2, N3)

  private let notRead = "Corc couldn't read this handoff's status, so it didn't start the work. Tell this session what to do."

  /// ⟲ Mutant: `.unknown` with no note. A word Corc can't read, or no STATUS line at all: no Continue, since nobody can say work should start, and it says so in a banner that stands. Before, the plain Rotated banner for 10 s, then an idle pane, a stop no one explains.
  func testAStatusNobodyCanReadSaysSoOnEitherProvider() async throws {
    for account in [Subscription.claudePersonal, .codexPersonal] {
      for (label, reply) in [("a word", "Goal: x\nSTATUS: maybe"), ("no line", "Goal: x")] {
        let fixture = try await RotationFixture.make(account: account)
        let nonce = NonceSequence().next()
        fixture.turnEnds.setHandoff(.reply("CORC-HANDOFF-BEGIN \(nonce)\n\(reply)\nCORC-HANDOFF-END \(nonce)"))
        await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
        let ended = await fixture.runEnd()
        XCTAssertEqual(ended?.phase, .rotated, "\(label) \(account)")
        let continued = await continues(in: fixture)
        XCTAssertEqual(continued, 0, "\(label) \(account)")
        XCTAssertEqual(ended?.isWaitingForOwner, true, "\(label) \(account)")
        XCTAssertEqual(ended?.launchNote, notRead, "\(label) \(account)")
        // The fresh session's own key ends it, as a wait's does.
        await fixture.coordinator.activity(.userInput, of: fixture.second)
        let typed = await fixture.coordinator.status
        XCTAssertFalse(typed.isWaitingForOwner, "\(label) \(account)")
      }
    }
  }

  /// ⟲ Mutant: the body alone. A STATUS line outside the markers, in the same reply, is the agent's word: `working` gets its Continue, `waiting` its wait, on either provider. The last one wins.
  func testAStatusOutsideTheMarkersCounts() async throws {
    for account in [Subscription.claudePersonal, .codexPersonal] {
      let nonce = NonceSequence().next()
      let wrap = { (before: String, after: String) in "\(before)CORC-HANDOFF-BEGIN \(nonce)\nGoal: x\nCORC-HANDOFF-END \(nonce)\(after)" }
      let works = try await RotationFixture.make(account: account)
      works.turnEnds.setHandoff(.reply(wrap("", "\nSTATUS: working")))
      await works.coordinator.observe(works.observation(fraction: 0.95))
      let worked = await works.runEnd()
      XCTAssertEqual(worked?.phase, .rotated, "\(account)")
      let continued = await continues(in: works)
      XCTAssertEqual(continued, 1, "\(account): a working session gets its Continue")
      XCTAssertEqual(worked?.isWaitingForOwner, false, "\(account)")
      let waits = try await RotationFixture.make(account: account)
      waits.turnEnds.setHandoff(.reply(wrap("STATUS: working\n", "\nThat's all.\n- STATUS: waiting")))
      await waits.coordinator.observe(waits.observation(fraction: 0.95))
      let waited = await waits.runEnd()
      let none = await continues(in: waits)
      XCTAssertEqual(none, 0, "\(account)")
      XCTAssertEqual(waited?.launchNote, waitingNote, "\(account): the last one wins, as a bullet")
    }
  }

  /// ⟲ Mutant: outside over inside. The body's own line decides, a word it can't read too: nothing outside overrules what the handoff itself said.
  func testTheBodysOwnLineDecides() {
    let n = "0f1e2d3c4b5a6978"
    let reply = { (body: String, after: String) in "CORC-HANDOFF-BEGIN \(n)\nGoal: x\n\(body)\nCORC-HANDOFF-END \(n)\n\(after)" }
    XCTAssertEqual(HandoffCapture.extract(from: reply("STATUS: waiting", "STATUS: working"), nonce: n)?.status, .waiting)
    XCTAssertEqual(HandoffCapture.extract(from: reply("STATUS: maybe", "STATUS: working"), nonce: n)?.status, .unknown)
    // The kickoff's text stays what stood between the markers.
    XCTAssertEqual(HandoffCapture.extract(from: reply("Done: y", "STATUS: working"), nonce: n)?.text, "Goal: x\nDone: y")
  }

  /// ⟲ Mutant: no bullet. A list bullet before the line, dressed or not, inside the markers or out. A hyphen with no space, or words before the line, is no status line.
  func testAListBulletCounts() {
    for bullet in ["- ", "+ ", "• ", "* ", "  - "] {
      XCTAssertEqual(HandoffCapture.status(of: "Goal: x\n\(bullet)STATUS: waiting"), .waiting, bullet)
      XCTAssertEqual(HandoffCapture.status(of: "Goal: x\n\(bullet)**STATUS:** waiting"), .waiting, bullet)
    }
    XCTAssertEqual(HandoffCapture.status(of: "Goal: x\n-STATUS: waiting"), .unknown)
    XCTAssertEqual(HandoffCapture.status(of: "Goal: x\nThe words: STATUS: waiting"), .unknown)
  }

  // MARK: Punctuation on a marker line (round 2, N4)

  /// ⟲ Mutant: the marker read whole. A stop or a colon after a marker lost a good handoff and failed the rotation. The nonce is unique, so tolerate them, dressed or not. Another nonce, or more words, is still no marker.
  func testTrailingPunctuationOnAMarkerLineKeepsTheHandoff() {
    let n = "0f1e2d3c4b5a6978"
    let begin = "CORC-HANDOFF-BEGIN \(n)"
    let end = "CORC-HANDOFF-END \(n)"
    for (first, last) in [
      (begin, end + "."), (begin + ".", end), (begin + ":", end), (begin + ":", end + "."), ("**\(begin)**:", "**\(end).**"), ("`\(begin)`.", "`\(end)`."),
    ] {
      let captured = HandoffCapture.extract(from: "\(first)\nGoal: x\nSTATUS: working\n\(last)", nonce: n)
      XCTAssertEqual(captured?.status, .working, "\(first) \(last)")
      XCTAssertEqual(captured?.text, "Goal: x\nSTATUS: working", "\(first) \(last)")
    }
    XCTAssertNil(HandoffCapture.extract(from: "\(begin)\nGoal: x\n\(end) now.", nonce: n), "more words")
    XCTAssertNil(HandoffCapture.extract(from: "\(begin)\nGoal: x\nCORC-HANDOFF-END 1111222233334444.", nonce: n), "another nonce")
    XCTAssertTrue(HandoffCapture.confirmsReadiness("CORC-READY \(n).", nonce: n))
    XCTAssertFalse(HandoffCapture.confirmsReadiness("CORC-READY \(n) soon.", nonce: n))
  }

  /// ⟲ The whole way, on either provider: a stop after END rotates, and Continue goes.
  func testAStopAfterTheEndLineRotates() async throws {
    for account in [Subscription.claudePersonal, .codexPersonal] {
      let fixture = try await RotationFixture.make(account: account)
      let nonce = NonceSequence().next()
      fixture.turnEnds.setHandoff(.reply("CORC-HANDOFF-BEGIN \(nonce)\nGoal: x\nSTATUS: working\nCORC-HANDOFF-END \(nonce)."))
      await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
      let ended = await fixture.runEnd()
      XCTAssertEqual(ended?.phase, .rotated, "\(account)")
      let continued = await continues(in: fixture)
      XCTAssertEqual(continued, 1, "\(account)")
    }
  }

  // MARK: The owner's key

  /// ⟲ Mutant: the wait not ending. The owner's own key ends it, in the fresh session only. A prompt record alone may be a message Corc typed: it stands through that.
  func testOnlyTheOwnersKeyEndsTheWait() async throws {
    let (fixture, _) = try await rotated(.codexPersonal, status: "waiting")
    await fixture.coordinator.activity(.userInput, of: fixture.first)
    let oldKey = await fixture.coordinator.status
    XCTAssertTrue(oldKey.isWaitingForOwner, "a key read late in the old session is no answer")
    await fixture.coordinator.activity(.recorded(.turnStarted(prompt: "A message."), at: Date()), of: fixture.second)
    let aMessage = await fixture.coordinator.status
    XCTAssertTrue(aMessage.isWaitingForOwner, "a message's turn is no answer")
    await fixture.coordinator.activity(.userInput, of: fixture.second)
    let typed = await fixture.coordinator.status
    XCTAssertFalse(typed.isWaitingForOwner)
  }

  /// ⟲ Nothing later types Continue: not the next observations at the prompt, not the owner's key.
  func testNothingLaterTypesContinue() async throws {
    let (fixture, _) = try await rotated(.claudePersonal, status: "waiting")
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05))
    await fixture.coordinator.activity(.userInput, of: fixture.second)
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05))
    let continued = await continues(in: fixture)
    XCTAssertEqual(continued, 0)
  }

  // MARK: With Plan mode

  /// ⟲ Plan's hold wins: its messages hold, in its words.
  func testPlanWinsOverWaiting() async throws {
    let (fixture, ended) = try await rotated(.codexPersonal, status: "waiting", carried: CarriedSession(isPlanMode: true))
    XCTAssertEqual(ended?.isWaitingAfterPlanMode, true)
    XCTAssertEqual(ended?.launchNote, planNote)
    let entries = await fixture.log.entries
    XCTAssertTrue(entries.contains("planWait+#\(fixture.second.generation)"), "\(entries)")
  }

  /// ⟲ Plan's words on a handoff that said `done`: no work was left to start. On `working` they stay.
  func testPlansWordsOnADoneHandoff() async throws {
    let (_, done) = try await rotated(.codexPersonal, status: "done", carried: CarriedSession(isPlanMode: true))
    XCTAssertEqual(done?.launchNote, planNoteNoWork)
    XCTAssertEqual(done?.isWaitingAfterPlanMode, true, "the hold stays as it is")
    let (_, working) = try await rotated(.codexPersonal, status: "working", carried: CarriedSession(isPlanMode: true))
    XCTAssertEqual(working?.launchNote, planNote)
  }

  /// ⟲ Those words stay with the wait through a rollback of the next rotation.
  func testPlansWordsOnADoneHandoffSurviveARollback() async throws {
    let (fixture, _) = try await rotated(.codexPersonal, status: "done", carried: CarriedSession(isPlanMode: true))
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05))
    fixture.turnEnds.setHandoff(.reply("No markers."))
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05, owner: .rotateNow))
    let back = await fixture.runEnd()
    XCTAssertEqual(back?.isWaitingAfterPlanMode, true)
    XCTAssertEqual(back?.launchNote, planNoteNoWork)
  }

  /// ⟲ And through a Relaunch, on the same coordinator and on the one that replaces it.
  func testPlansWordsOnADoneHandoffSurviveARelaunch() async throws {
    let (fixture, _) = try await rotated(.codexPersonal, status: "done", carried: CarriedSession(isPlanMode: true))
    await fixture.coordinator.waitAfterPlanMode(in: third(fixture))
    let kept = await fixture.coordinator.status
    XCTAssertEqual(kept.launchNote, planNoteNoWork)
    let carried = await fixture.coordinator.planWaitNote
    XCTAssertEqual(carried, planNoteNoWork)
    let other = try await RotationFixture.make(account: .codexPersonal)
    await other.coordinator.waitAfterPlanMode(in: other.first, note: carried)
    let replaced = await other.coordinator.status
    XCTAssertEqual(replaced.launchNote, planNoteNoWork)
    let waitingOnly = try await rotated(.codexPersonal, status: "waiting")
    let none = await waitingOnly.0.coordinator.planWaitNote
    XCTAssertNil(none, "a Relaunch moves only Plan's wait")
  }

  // MARK: The next rotation

  /// ⟲ Each handoff's own word decides. A session that waited and rotates with `working` gets its Continue, and the old wait is gone.
  func testTheNextHandoffsWordDecides() async throws {
    let (fixture, _) = try await rotated(.codexPersonal, status: "waiting")
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05))
    fixture.turnEnds.setHandoff(.handoff(status: "working"))
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05, owner: .rotateNow))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated)
    XCTAssertEqual(ended?.isWaitingForOwner, false)
    let continued = await continues(in: fixture)
    XCTAssertEqual(continued, 1)
  }

  /// ⟲ `waiting` again: the wait moves to the next fresh session, and only that session's key ends it.
  func testWaitingAgainMovesTheWait() async throws {
    let (fixture, _) = try await rotated(.codexPersonal, status: "waiting")
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05))
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05, owner: .rotateNow))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.isWaitingForOwner, true)
    let wait = await fixture.coordinator.ownerWait
    XCTAssertEqual(wait?.agent, third(fixture))
    let continued = await continues(in: fixture)
    XCTAssertEqual(continued, 0)
  }

  /// ⟲ A next rotation that rolls back leaves the wait where it was, with its words.
  func testARollbackLeavesTheWait() async throws {
    let (fixture, _) = try await rotated(.codexPersonal, status: "waiting")
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05))
    fixture.turnEnds.setHandoff(.reply("No markers."))
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05, owner: .rotateNow))
    let back = await fixture.runEnd()
    XCTAssertEqual(back?.isWaitingForOwner, true)
    XCTAssertEqual(back?.launchNote, waitingNote)
    let wait = await fixture.coordinator.ownerWait
    XCTAssertEqual(wait?.agent, fixture.second)
  }

  /// ⟲ A wait's session no longer the active one (a Relaunch that kept this coordinator): nothing could ever end it, so it goes with the next observation of the new one.
  func testAWaitOnASessionNoLongerActiveGoes() async throws {
    let (fixture, _) = try await rotated(.codexPersonal, status: "waiting")
    await fixture.coordinator.setOwnerWait(OwnerWait(agent: fixture.first, isPlanMode: false, note: waitingNote))
    let status = await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05))
    XCTAssertFalse(status.isWaitingForOwner)
  }
}

/// Review cx8d, Chase's "Add a waiting status": a built handoff asks the agent for nothing, so it can't answer a wait that stands. It says `waiting`, the wait moves to the fresh session, and no Continue goes, at the owner's Start Fresh Session and at the automatic move at a usage limit.
final class BuiltHandoffWaitTests: XCTestCase {
  private let waitingNote = "This session is waiting for you, so Corc didn't start the work. Tell it what to do."
  private enum Trigger: CaseIterable { case startFresh, limitMove }

  private func continues(in fixture: RotationFixture) async -> Int {
    await fixture.control.writtenLines.filter { $0.hasSuffix("Continue with the next step from the handoff.") }.count
  }

  /// A rotated session whose handoff said `waiting`, read once at a low count.
  private func waiting(_ account: Subscription) async throws -> RotationFixture {
    let fixture = try await RotationFixture.make(account: account)
    fixture.turnEnds.setHandoff(.handoff(status: "waiting"))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.isWaitingForOwner, true)
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05))
    return fixture
  }

  private func fire(_ trigger: Trigger, on fixture: RotationFixture, account: Subscription) async -> RotationStatus? {
    switch trigger {
    case .startFresh:
      await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05, owner: .startFreshSession))
    case .limitMove:
      let target = RotationTarget(account: account, model: "other-model")
      await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05, usage: .limit(target)))
    }
    return await fixture.runEnd()
  }

  /// ⟲ Mutant: a built handoff that ignores the wait. Each way, on each provider: rotated, no Continue, the banner says so, the wait stands on the fresh session, and the handoff says `waiting`.
  func testABuiltHandoffFromAWaitingSessionStartsNoWork() async throws {
    for account in [Subscription.claudePersonal, .codexPersonal] {
      for trigger in Trigger.allCases {
        let label = "\(account) \(trigger)"
        let fixture = try await waiting(account)
        let ended = await fire(trigger, on: fixture, account: account)
        XCTAssertEqual(ended?.phase, .rotated, label)
        let continued = await continues(in: fixture)
        XCTAssertEqual(continued, 0, label)
        let pending = await fixture.coordinator.pendingContinue
        XCTAssertNil(pending, label)
        XCTAssertEqual(ended?.isWaitingForOwner, true, label)
        XCTAssertEqual(ended?.launchNote, waitingNote, label)
        let wait = await fixture.coordinator.ownerWait
        XCTAssertEqual(wait?.agent, AgentRef(agentID: fixture.agent, generation: try fixture.second.generation.next()), label)
        let kickoff = await fixture.launcher.requests.last?.kickoff
        XCTAssertEqual(kickoff?.contains("STATUS: waiting"), true, label)
        XCTAssertEqual(kickoff?.contains("STATUS: working"), false, label)
      }
    }
  }

  /// ⟲ The owner's key ended the wait: nothing stands, so the built handoff says `working` and Continue goes, once. The control.
  func testAKeyThatEndedTheWaitLeavesABuiltHandoffWorking() async throws {
    for account in [Subscription.claudePersonal, .codexPersonal] {
      let fixture = try await waiting(account)
      await fixture.coordinator.activity(.userInput, of: fixture.second)
      let ended = await fire(.startFresh, on: fixture, account: account)
      XCTAssertEqual(ended?.phase, .rotated, "\(account)")
      XCTAssertEqual(ended?.isWaitingForOwner, false, "\(account)")
      let continued = await continues(in: fixture)
      XCTAssertEqual(continued, 1, "\(account)")
    }
  }

  /// ⟲ A built run that stops gives the wait back, with its words, where it stood.
  func testABuiltRunThatStopsLeavesTheWait() async throws {
    let fixture = try await waiting(.codexPersonal)
    await fixture.launcher.setFailure("No launch.")
    let ended = await fire(.startFresh, on: fixture, account: .codexPersonal)
    XCTAssertNotEqual(ended?.phase, .rotated)
    XCTAssertEqual(ended?.isWaitingForOwner, true)
    let wait = await fixture.coordinator.ownerWait
    XCTAssertEqual(wait?.agent, fixture.second)
  }

  /// ⟲ The builder's own text, at the cut too: the last line is what the capture reads.
  func testTheBuilderEndsWithTheWord() {
    let wide = String(repeating: "🚀", count: 4_000)
    let cases: [(entries: [TranscriptEntry], git: String?, diff: String?)] = [
      ([TranscriptEntry(kind: .userPrompt, text: "Goal")], nil, nil),
      ([TranscriptEntry(kind: .userPrompt, text: wide), TranscriptEntry(kind: .assistantReply, text: wide)], wide, wide),
    ]
    for (entries, git, diff) in cases {
      let waiting = CommandOSHandoffBuilder.build(HandoffBuilderInput(entries: entries, gitStatus: git, diffStat: diff, isWaitingForOwner: true))
      XCTAssertEqual(HandoffCapture.status(of: waiting), .waiting)
      XCTAssertLessThanOrEqual(waiting.utf8.count, CommandOSHandoffBuilder.capBytes)
      let working = CommandOSHandoffBuilder.build(HandoffBuilderInput(entries: entries, gitStatus: git, diffStat: diff))
      XCTAssertEqual(HandoffCapture.status(of: working), .working)
    }
  }
}
