import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// Core-three F5 #1, #3 (A15, I12, I23): moves one at a time per target after a fresh check, a started move
/// read from its rotation's statuses, and one notification per batch naming every change.
final class FailoverMoveBookTests: XCTestCase {
  private typealias F = FailoverFixtures
  private let codex = F.target(.codexPersonal, name: "Codex", model: "gpt-6-sol")

  // MARK: The queue

  /// ⟲ Two sessions moving to one target: the second waits while the first runs, then waits again for a
  /// reading newer than the first move's end (its load must show), then starts. One notification names
  /// both changes (I23).
  func testMovesToOneTargetRunOneAtATimeAndEndInOneNotification() {
    let first = F.move(to: codex, name: "claude·personal·opus 1")
    let second = F.move(to: codex, name: "claude·personal·opus 2")
    var book = FailoverMoveBook().asking(first).asking(second)
    XCTAssertEqual(book.nextInLine, [first.agent])

    var answer: MoveStart<AgentID>
    (book, answer) = book.starting(first.agent, refusal: nil, usageObservedAt: F.now, at: F.now, uptime: F.uptime)
    XCTAssertEqual(answer, .start)
    (book, answer) = book.starting(second.agent, refusal: nil, usageObservedAt: F.now, at: F.now, uptime: F.uptime)
    XCTAssertEqual(answer, .waitBehind(first.agent))
    XCTAssertTrue(book.nextInLine.isEmpty, "nothing starts while a move to the target runs")

    let ended = F.now.addingTimeInterval(60)
    book = book.finishing(first.agent, end: .moved, successorName: "codex·personal·sol 1", at: ended, timeText: F.timeText)
    XCTAssertTrue(book.drainingNotices(targetNames: [:]).notices.isEmpty, "the batch is still open")
    (book, answer) = book.starting(second.agent, refusal: nil, usageObservedAt: F.now, at: ended, uptime: F.uptime)
    XCTAssertEqual(answer, .waitForFreshUsage, "a reading from before the first move's end can't show its load")
    (book, answer) = book.starting(second.agent, refusal: nil, usageObservedAt: ended.addingTimeInterval(1), at: ended, uptime: F.uptime)
    XCTAssertEqual(answer, .start)
    book = book.finishing(second.agent, end: .moved, successorName: "codex·personal·sol 2", at: ended.addingTimeInterval(90), timeText: F.timeText)

    let (drained, notices) = book.drainingNotices(targetNames: [.codexPersonal: "Codex"])
    XCTAssertEqual(
      notices,
      [
        FailoverNotice(
          title: "2 sessions moved to Codex",
          body: "claude·personal·opus 1 → codex·personal·sol 1 at 8:01 AM (Claude 5-hour limit)\n"
            + "claude·personal·opus 2 → codex·personal·sol 2 at 8:02 AM (Claude 5-hour limit)")
      ])
    XCTAssertTrue(drained.drainingNotices(targetNames: [:]).notices.isEmpty, "each batch notifies once")
    XCTAssertFalse(drained.isAsked(first.agent))
  }

  /// ⟲ review-rq delta L5: a move whose fresh session did not keep something (bypass permissions on another
  /// account) says so in the batch's line.
  func testAMovesLineSaysWhatTheFreshSessionDidNotKeep() {
    let move = F.move(to: codex, name: "claude·personal·opus 1")
    var book = FailoverMoveBook().asking(move)
    (book, _) = book.starting(move.agent, refusal: nil, usageObservedAt: F.now, at: F.now, uptime: F.uptime)
    let note = "Bypass permissions didn't carry over to the other account: the fresh session started in your default permission mode."
    book = book.finishing(
      move.agent, end: .moved, successorName: "codex·personal·sol 1", at: F.now.addingTimeInterval(60), timeText: F.timeText,
      note: note)
    let body = book.drainingNotices(targetNames: [.codexPersonal: "Codex"]).notices.first?.body
    XCTAssertEqual(body, "claude·personal·opus 1 → codex·personal·sol 1 at 8:01 AM (Claude 5-hour limit) \(note)")
  }

  /// ⟲ headed-1107d F3, F4: a Codex → Claude hand-off at the limit rolled back (the fresh session didn't start), and its
  /// batch said so once. The rotation's Try Again then ran it: that run is the same move again. Its identity banner names
  /// the move's own reason, not "Rotate To", and its batch posts exactly one notification for the move.
  func testATryAgainOfAHandOffThatDidntFinishIsThatMoveAgain() {
    let claude = F.target(.claudePersonal, name: "Claude", model: "haiku")
    let move = F.move(to: claude, cause: .limit(subject: "Codex", window: .unknown), name: "codex·personal·gpt-6-luna")
    var book = FailoverMoveBook().asking(move)
    (book, _) = book.starting(move.agent, refusal: nil, usageObservedAt: F.now, at: F.now, uptime: F.uptime)
    let running = RotationStatus(phase: .spinningUp, reason: .usageLimit)
    var end: FailoverRun.End?
    (book, end) = book.noting(running, previous: .nominal, of: move.agent, at: F.now, uptime: F.uptime)
    XCTAssertNil(end)
    let refused = RotationStatus(phase: .rolledBack, lastRollback: .successorDidNotStart("Open this folder once with Claude first."))
    (book, end) = book.noting(refused, previous: running, of: move.agent, at: F.now, uptime: F.uptime)
    XCTAssertEqual(end, .stayed("the fresh session didn't start (Open this folder once with Claude first)"))
    book = book.finishing(move.agent, end: end!, successorName: nil, at: F.now, timeText: F.timeText)
    let names: [Subscription: String] = [.claudePersonal: "Claude"]
    var notices: [FailoverNotice]
    (book, notices) = book.drainingNotices(targetNames: names)
    XCTAssertEqual(notices.map(\.title), ["1 session could not move to Claude"], "the refusal's own notice, once")

    // Try Again: the coordinator runs the stopped plan, with its reason.
    let later = F.now.addingTimeInterval(270)
    book = book.retrying(move.agent, status: running, at: later, uptime: F.uptime + 270)
    XCTAssertEqual(book.moves[move.agent], move)
    (book, end) = book.noting(running, previous: refused, of: move.agent, at: later, uptime: F.uptime + 270)
    XCTAssertNil(end)
    (book, end) = book.noting(RotationStatus(phase: .rotated), previous: running, of: move.agent, at: later, uptime: F.uptime + 273)
    XCTAssertEqual(end, .moved)
    // The App's identity banner: `move?.cause.text ?? FailoverCause.owner.text`.
    let cause = book.moves[move.agent]?.cause.text
    XCTAssertEqual(
      FailoverText.identityBanner(nowOn: "Claude", was: move.predecessorName, reason: cause ?? FailoverCause.owner.text),
      "Now on Claude · was codex·personal·gpt-6-luna · reason: Codex usage limit.")
    book = book.finishing(move.agent, end: .moved, successorName: "claude·personal·haiku", at: later, timeText: F.timeText)
    (book, notices) = book.drainingNotices(targetNames: names)
    XCTAssertEqual(
      notices,
      [FailoverNotice(title: "1 session moved to Claude", body: "codex·personal·gpt-6-luna → claude·personal·haiku at 8:04 AM (Codex usage limit)")])
    XCTAssertTrue(book.drainingNotices(targetNames: names).notices.isEmpty, "one notification for the move")
    XCTAssertEqual(book.retrying(move.agent, status: running, at: later, uptime: F.uptime + 280), book, "moved: nothing to run again")
  }

  /// `move` asked, started, and rolled back by its rotation (the fresh session didn't start), its batch drained.
  private func rolledBack(_ move: FailoverMove, in book: FailoverMoveBook = FailoverMoveBook()) -> FailoverMoveBook {
    var next = book.asking(move)
    // A reading newer than any earlier move's end, so the move starts.
    (next, _) = next.starting(move.agent, refusal: nil, usageObservedAt: F.now.addingTimeInterval(30), at: F.now, uptime: F.uptime)
    let running = RotationStatus(phase: .spinningUp, reason: move.rotationReason)
    (next, _) = next.noting(running, previous: .nominal, of: move.agent, at: F.now, uptime: F.uptime)
    let end: FailoverRun.End?
    (next, end) = next.noting(
      RotationStatus(phase: .rolledBack, lastRollback: .successorDidNotStart("it exited")), previous: running, of: move.agent, at: F.now,
      uptime: F.uptime)
    XCTAssertEqual(end, .stayed("the fresh session didn't start (it exited)"))
    next = next.finishing(move.agent, end: end ?? .moved, successorName: nil, at: F.now)
    return next.drainingNotices(targetNames: [:]).book
  }

  /// A Try Again's run is the refused move only by its usage reason; any other run of the agent ends the chance.
  func testOnlyAUsageMovesOwnReasonIsItsTryAgain() {
    let claude = F.target(.claudePersonal, name: "Claude", model: "haiku")
    let move = F.move(to: claude, cause: .limit(subject: "Codex", window: .unknown))
    var book = rolledBack(move)
    let context = RotationStatus(phase: .spinningUp, reason: .context)
    book = book.retrying(move.agent, status: context, at: F.now.addingTimeInterval(60), uptime: F.uptime + 60)
    XCTAssertFalse(book.isAsked(move.agent), "a context rotation is not the move")
    book = book.retrying(move.agent, status: RotationStatus(phase: .spinningUp, reason: .usageLimit), at: F.now.addingTimeInterval(90), uptime: F.uptime + 90)
    XCTAssertFalse(book.isAsked(move.agent), "the chance ended with that other run")

    let rotateTo = F.move(to: claude, checksRoom: false, cause: .owner)
    var owner = rolledBack(rotateTo)
    owner = owner.retrying(rotateTo.agent, status: RotationStatus(phase: .spinningUp, reason: .owner), at: F.now.addingTimeInterval(60), uptime: F.uptime + 60)
    XCTAssertFalse(owner.isAsked(rotateTo.agent), "a Rotate Now has the same reason as Rotate To")
  }

  /// ⟲ review-handoff F1: Corc stopped the owner's near-limit Hand Off waiting at its safe point (its 10-min deadline,
  /// or a lapse): the withdraw goes down the pipeline and the move ends at once, with its one notice. A status the
  /// coordinator published for that same request before it read the withdraw lands after: it is no Try Again, and no
  /// second "stayed" notice follows.
  func testAStatusOfAMoveCorcStoppedIsNotATryAgain() {
    let codex = F.target(.codexPersonal, name: "Codex", model: "gpt-6-sol")
    let move = F.move(to: codex, cause: .nearLimit("Claude 5-hour usage 91%"))
    var book = FailoverMoveBook().asking(move)
    (book, _) = book.starting(move.agent, refusal: nil, usageObservedAt: F.now, at: F.now, uptime: F.uptime)
    let waiting = RotationStatus(phase: .awaitingSafePoint, reason: .usageNear)
    var end: FailoverRun.End?
    (book, end) = book.noting(waiting, previous: .nominal, of: move.agent, at: F.now, uptime: F.uptime)
    XCTAssertNil(end)
    book = book.finishing(move.agent, end: .stayed(FailoverRun.didNotPause), successorName: nil, at: F.now)
    let names: [Subscription: String] = [.codexPersonal: "Codex"]
    var notices: [FailoverNotice]
    (book, notices) = book.drainingNotices(targetNames: names)
    XCTAssertEqual(notices.count, 1, "the stop's own notice")

    let late = F.now.addingTimeInterval(1)
    book = book.retrying(move.agent, status: waiting, at: late, uptime: F.uptime + 1)
    XCTAssertFalse(book.isAsked(move.agent), "a stale status of the withdrawn request was taken as a Try Again")
    (book, end) = book.noting(.nominal, previous: waiting, of: move.agent, at: late, uptime: F.uptime + 2)
    XCTAssertNil(end)
    XCTAssertEqual(book.drainingNotices(targetNames: names).notices, [], "a second notice for the same move")
  }

  /// ⟲ review-handoff2 M1: the owner's near-limit Hand Off, and Claude starts a turn on its own during the handoff, twice.
  /// The rotation goes back to waiting the first time and to its retry hold the second (`pending` with the hold's wait,
  /// whose banner offers Try Again). The move ends there with its one notice. Try Again then runs the same request with
  /// its reason: that run is the move again, so it keeps its reason and its notification.
  func testATryAgainOnTheRetryHoldAfterAnOwnersHandOffIsThatMove() {
    let move = F.move(to: codex, cause: .nearLimit("Claude 5-hour usage 91%"))
    var book = FailoverMoveBook().asking(move)
    (book, _) = book.starting(move.agent, refusal: nil, usageObservedAt: F.now, at: F.now, uptime: F.uptime)
    let waiting = RotationStatus(phase: .awaitingSafePoint, reason: .usageNear)
    let running = RotationStatus(phase: .spinningUp, reason: .usageNear)
    let backToWaiting = RotationStatus(phase: .awaitingSafePoint, reason: .usageNear, wait: .notAtPrompt("Claude started a turn on its own"))
    let hold = RotationStatus(phase: .pending, reason: .usageNear, wait: .backgroundTasksKeepWorking)
    var end: FailoverRun.End?
    var previous = RotationStatus.nominal
    for status in [waiting, running, backToWaiting, running] {
      (book, end) = book.noting(status, previous: previous, of: move.agent, at: F.now, uptime: F.uptime)
      XCTAssertNil(end)
      previous = status
    }
    (book, end) = book.noting(hold, previous: running, of: move.agent, at: F.now, uptime: F.uptime + 5)
    XCTAssertEqual(end, .stayed(FailoverRun.reason(RotationWait.backgroundTasksKeepWorking.description)))
    book = book.finishing(move.agent, end: end ?? .moved, successorName: nil, at: F.now)
    let names: [Subscription: String] = [.codexPersonal: "Codex"]
    var notices: [FailoverNotice]
    (book, notices) = book.drainingNotices(targetNames: names)
    XCTAssertEqual(notices.map(\.title), ["1 session could not move to Codex"])

    // Try Again on the hold's banner: the kept request goes on with its reason.
    let later = F.now.addingTimeInterval(120)
    book = book.retrying(move.agent, status: waiting, at: later, uptime: F.uptime + 120)
    XCTAssertTrue(book.isAsked(move.agent), "the hold's Try Again ran the owner's Hand Off untracked")
    XCTAssertEqual(book.moves[move.agent], move)
  }

  /// ⟲ review-handoff2 L2: the owner's Cancel at the safe point ends the move rolled back with no rollback shown ("you
  /// cancelled it"). No Try Again follows it, so a later run with the same usage reason is not this move.
  func testACancelAtTheSafePointLeavesNoTryAgain() {
    let move = F.move(to: codex, cause: .nearLimit("Claude 5-hour usage 91%"))
    var book = FailoverMoveBook().asking(move)
    (book, _) = book.starting(move.agent, refusal: nil, usageObservedAt: F.now, at: F.now, uptime: F.uptime)
    let waiting = RotationStatus(phase: .awaitingSafePoint, reason: .usageNear)
    var end: FailoverRun.End?
    (book, end) = book.noting(waiting, previous: .nominal, of: move.agent, at: F.now, uptime: F.uptime)
    XCTAssertNil(end)
    (book, end) = book.noting(RotationStatus(phase: .rolledBack), previous: waiting, of: move.agent, at: F.now, uptime: F.uptime + 1)
    XCTAssertEqual(end, .stayed("you cancelled it"))
    book = book.finishing(move.agent, end: end ?? .moved, successorName: nil, at: F.now)
    (book, _) = book.drainingNotices(targetNames: [:])
    book = book.retrying(move.agent, status: waiting, at: F.now.addingTimeInterval(60), uptime: F.uptime + 60)
    XCTAssertFalse(book.isAsked(move.agent), "a Cancel left a Try Again")
  }

  /// ⟲ review-handoff F3: two panes' hand-offs to one Claude account both rolled back, and both got Try Again. The
  /// second run starts while the first runs: the rotation runs it all the same, so it is still that move — it ends in
  /// the same batch, and one notification names both.
  func testASecondTryAgainToTheSameTargetIsStillThatMove() {
    let claude = F.target(.claudePersonal, name: "Claude", model: "haiku")
    let one = F.move(to: claude, cause: .limit(subject: "Codex", window: .unknown), name: "codex 1")
    let two = F.move(to: claude, cause: .limit(subject: "Codex", window: .unknown), name: "codex 2")
    var book = rolledBack(two, in: rolledBack(one))
    let running = RotationStatus(phase: .spinningUp, reason: .usageLimit)
    let later = F.now.addingTimeInterval(60)
    book = book.retrying(one.agent, status: running, at: later, uptime: F.uptime + 60)
    book = book.retrying(two.agent, status: running, at: later, uptime: F.uptime + 61)
    XCTAssertTrue(book.isAsked(one.agent))
    XCTAssertTrue(book.isAsked(two.agent), "the second Try Again's run went untracked")
    XCTAssertTrue(book.nextInLine.isEmpty, "nothing else starts to Claude while both run")
    for (move, name) in [(one, "claude·personal·haiku"), (two, "claude·personal·haiku 2")] {
      var end: FailoverRun.End?
      (book, end) = book.noting(running, previous: .nominal, of: move.agent, at: later, uptime: F.uptime + 62)
      (book, end) = book.noting(RotationStatus(phase: .rotated), previous: running, of: move.agent, at: later, uptime: F.uptime + 63)
      XCTAssertEqual(end, .moved)
      book = book.finishing(move.agent, end: .moved, successorName: name, at: later, timeText: F.timeText)
    }
    XCTAssertEqual(
      book.drainingNotices(targetNames: [.claudePersonal: "Claude"]).notices,
      [
        FailoverNotice(
          title: "2 sessions moved to Claude",
          body: "codex 1 → claude·personal·haiku at 8:01 AM (Codex usage limit)\ncodex 2 → claude·personal·haiku 2 at 8:01 AM (Codex usage limit)")
      ])
  }

  /// The fresh check refused the target: the session leaves the line, and the notification says why.
  func testARefusedTargetLeavesTheLineAndSaysWhy() {
    let move = F.move(to: codex)
    var book = FailoverMoveBook().asking(move)
    let answer: MoveStart<AgentID>
    (book, answer) = book.starting(
      move.agent, refusal: .fiveHourBusy(percent: 80, needsBelow: 75), usageObservedAt: F.now, at: F.now, uptime: F.uptime)
    XCTAssertEqual(answer, .targetRefused(.fiveHourBusy(percent: 80, needsBelow: 75)))
    XCTAssertFalse(book.isAsked(move.agent))
    XCTAssertEqual(
      book.drainingNotices(targetNames: [.codexPersonal: "Codex"]).notices,
      [
        FailoverNotice(
          title: "1 session could not move to Codex",
          body: "claude·personal·opus 1 stayed: Codex: 5-hour usage 80% — needs below 75%")
      ])
  }

  /// Rotate To another account is the owner's pick: no room check holds it.
  func testRotateToAnotherAccountSkipsTheRoomCheck() {
    let move = F.move(to: codex, checksRoom: false, cause: .owner)
    let (book, answer) = FailoverMoveBook().asking(move).starting(
      move.agent, refusal: .usageOff, usageObservedAt: nil, at: F.now, uptime: F.uptime)
    XCTAssertEqual(answer, .start)
    XCTAssertNotNil(book.runs[move.agent])
  }

  func testWithdrawingLeavesARunningMoveAlone() {
    let move = F.move(to: codex)
    let asked = FailoverMoveBook().asking(move)
    XCTAssertFalse(asked.withdrawing(move.agent).isAsked(move.agent))
    let started = asked.starting(move.agent, refusal: nil, usageObservedAt: F.now, at: F.now, uptime: F.uptime).book
    XCTAssertTrue(started.withdrawing(move.agent).isAsked(move.agent), "a started move ends with finishing")
  }

  // MARK: A started move, read from its statuses

  private func run(automatic: Bool = false, reason: RotationReason = .usageLimit) -> FailoverRun {
    FailoverRun(startedAt: F.now, uptime: F.uptime, isAutomatic: automatic, reason: reason)
  }

  private func ends(_ statuses: [RotationStatus], _ run: FailoverRun) -> FailoverRun.End? {
    var current = run
    var previous = RotationStatus.nominal
    for status in statuses {
      let step = current.noting(status, previous: previous, at: F.now, uptime: F.uptime)
      if let end = step.end { return end }
      current = step.run
      previous = status
    }
    return nil
  }

  /// ⟲ B3: the limit hit's rollback of an older rotation can land after the move started. Before any status
  /// of this move came, a rollback or a Done is not this move's end.
  func testAnOlderRotationsRollbackIsNotTheMovesEnd() {
    let olderRollback = RotationStatus(phase: .rolledBack, lastRollback: .usageLimit)
    XCTAssertNil(ends([olderRollback], run()))
    let olderDone = RotationStatus(phase: .rotated)
    XCTAssertNil(ends([RotationStatus(phase: .cutover, reason: .context), olderDone], run()), "another reason's run")
    XCTAssertEqual(
      ends([olderRollback, RotationStatus(phase: .spinningUp, reason: .usageLimit), RotationStatus(phase: .rotated)], run()),
      .moved)
  }

  func testAStartedMoveEndsMovedOrSaysWhyNot() {
    let running = RotationStatus(phase: .spinningUp, reason: .usageLimit)
    XCTAssertEqual(
      ends([running, RotationStatus(phase: .rolledBack, lastRollback: .successorDidNotStart("it exited"))], run()),
      .stayed("the fresh session didn't start (it exited)"))
    XCTAssertEqual(ends([RotationStatus(phase: .nominal, automationOff: "The journal can't be read.")], run()),
      .stayed("The journal can't be read"))
    XCTAssertEqual(
      ends([RotationStatus(phase: .awaitingSafePoint, reason: .usageLimit, wait: .backgroundProcesses([])), .nominal], run()),
      .stayed("you cancelled it"), "Cancel at the safe point leaves no rollback")
    XCTAssertEqual(
      ends([RotationStatus(phase: .awaitingSafePoint, reason: .usageLimit, wait: .sessionEnded)], run()),
      .stayed("This session has ended"))
  }

  /// An automatic move held by the rotation's own guard ends with the hold's reason; the minimum notice
  /// before an early handoff only waits.
  func testAnAutomaticMoveHeldByTheLoopGuardSaysWhy() {
    XCTAssertEqual(
      ends([RotationStatus(phase: .pending, reason: .usageLimit, isForced: true, wait: .hourlyLimit)], run(automatic: true)),
      .stayed("This session tried to rotate too often in the last hour; rotation is held"))
    let notice = RotationStatus(phase: .pending, reason: .usageNear, wait: .notice(until: F.now.addingTimeInterval(120)))
    XCTAssertNil(ends([notice], run(automatic: true, reason: .usageNear)))
    XCTAssertEqual(
      ends([notice, RotationStatus(phase: .pending, reason: .usageNear, wait: .heldByOwner)], run(automatic: true, reason: .usageNear)),
      .stayed("Rotation held"), "Not Now on the pending banner")
  }

  // MARK: review-f5d M1, M2, L1 — a held write, and the wait's clock

  /// A near-limit move whose handoff request the injector held once, as the coordinator publishes it
  /// (SessionRotation's `testARequestHeldThreeTimesInARowBecomesAFailure`; lane-f5m probed the same
  /// statuses on the real coordinator): waiting, the run granted, the request typed, then waiting again
  /// with no rollback — the last status at `F.uptime + 180`.
  private func heldOnce(_ move: FailoverMove) -> (book: FailoverMoveBook, last: RotationStatus) {
    var book = FailoverMoveBook().asking(move)
      .starting(move.agent, refusal: nil, usageObservedAt: F.now, at: F.now, uptime: F.uptime).book
    let statuses: [(status: RotationStatus, at: TimeInterval)] = [
      (RotationStatus(phase: .awaitingSafePoint, reason: .usageNear, wait: .notAtPrompt("agent is working")), 0),
      (RotationStatus(phase: .awaitingSafePoint, reason: .usageNear), 60),
      (RotationStatus(phase: .requestingHandoff, reason: .usageNear), 61),
      (RotationStatus(phase: .awaitingSafePoint, reason: .usageNear, wait: .notAtPrompt("you are typing in this session")), 180),
    ]
    var previous = RotationStatus.nominal
    for (status, at) in statuses {
      let step = book.noting(status, previous: previous, of: move.agent, at: F.now.addingTimeInterval(at), uptime: F.uptime + at)
      XCTAssertNil(step.end, "no end on \(status.phase)")
      book = step.book
      previous = status
    }
    return (book, previous)
  }

  private func nearMove(isAutomatic: Bool = false) -> FailoverMove {
    FailoverMove(
      agent: AgentID(), pane: UUID(), from: .claudePersonal, target: codex, handoff: .agentWritten,
      cause: .nearLimit("Claude 5-hour usage 91%"), isAutomatic: isAutomatic, predecessorName: "claude·personal·opus 1")
  }

  /// ⟲ M1: a held write sends the rotation back to waiting for its pause. The move is not running any more:
  /// a cause that ended (the pane left) stops it, like any waiting move.
  func testAMoveBackToWaitingAfterAHeldWriteCanLapse() {
    let move = nearMove()
    let book = heldOnce(move).book
    XCTAssertEqual(book.runs[move.agent]?.isRunning, false)
    XCTAssertEqual(book.lapsed { _ in "the session isn't running here any more" }.started.map(\.agent), [move.agent])
  }

  /// ⟲ M1: back to waiting, it goes with a CommandOS-built handoff once its pane hits the limit (MF2).
  func testAMoveBackToWaitingAfterAHeldWriteGoesBuiltAtALimit() {
    let move = nearMove()
    let hit = UsageLimitHit(subscription: .claudePersonal, window: .fiveHour, resetsAt: nil, observedAt: F.now)
    XCTAssertEqual(heldOnce(move).book.needingBuiltHandoff { _ in .limitBlocked(hit) }, [move.agent])
  }

  /// ⟲ M1: back to waiting, it gives its target's line up after 10 minutes — counted again from the return
  /// to waiting.
  func testAMoveBackToWaitingAfterAHeldWriteHasADeadline() {
    let book = heldOnce(nearMove()).book
    XCTAssertTrue(book.overdue(atUptime: F.uptime + 180 + 599).isEmpty, "the wait starts over")
    XCTAssertEqual(book.overdue(atUptime: F.uptime + 180 + 600).map(\.end), [.stayed(FailoverRun.didNotPause)])
  }

  /// ⟲ L1: a held write is no end, and nothing asks the move again: the coordinator keeps the owner's
  /// request. Cancel after it shows `rolledBack` with no rollback (the held write is not shown): the owner's
  /// move ends as cancelled — never sent again over the owner's Cancel — and an automatic one held by
  /// Rotation Off says so.
  func testTheWaitAfterAHeldWriteEndsWhenItIsCancelled() {
    let cancelled = RotationStatus(phase: .rolledBack)
    let owner = nearMove()
    let (ownerBook, ownerLast) = heldOnce(owner)
    XCTAssertEqual(
      ownerBook.noting(cancelled, previous: ownerLast, of: owner.agent, at: F.now.addingTimeInterval(200), uptime: F.uptime + 200).end,
      .stayed("you cancelled it"))
    let automatic = nearMove(isAutomatic: true)
    let (automaticBook, automaticLast) = heldOnce(automatic)
    XCTAssertEqual(
      automaticBook.noting(cancelled, previous: automaticLast, of: automatic.agent, at: F.now.addingTimeInterval(200), uptime: F.uptime + 200).end,
      .stayed("Rotation is off for this session"))
  }

  /// ⟲ M2: the 10 minutes count from the end of the minimum notice (PQ1), not from the move's start: with a
  /// 15-minute notice, the move is not overdue while the notice runs.
  func testTheWaitDeadlineCountsFromTheEndOfTheNotice() {
    let move = nearMove(isAutomatic: true)
    let notice = RotationStatus(phase: .pending, reason: .usageNear, wait: .notice(until: F.now.addingTimeInterval(900)))
    var book = started(move, showing: [notice])
    XCTAssertTrue(book.overdue(atUptime: F.uptime + 600).isEmpty, "the notice is not the wait")
    XCTAssertTrue(book.overdue(atUptime: F.uptime + 899).isEmpty)
    let waiting = RotationStatus(phase: .awaitingSafePoint, reason: .usageNear, wait: .notAtPrompt("agent is working"))
    book = book.noting(waiting, previous: notice, of: move.agent, at: F.now.addingTimeInterval(900), uptime: F.uptime + 900).book
    XCTAssertTrue(book.overdue(atUptime: F.uptime + 1_499).isEmpty)
    XCTAssertEqual(book.overdue(atUptime: F.uptime + 1_500).map(\.end), [.stayed(FailoverRun.didNotPause)])
  }

  /// ⟲ review-f5d SF-2: a move in its minimum notice whose rotation then shows nothing more (its pane is no
  /// longer observed) gives its target's line up: a status of it must come within `startDeadline` of the
  /// notice's end. A notice's end read off a wall clock that jumped is held to the longest notice, and one
  /// already past (the clock jumped forward between publish and noting) still gets the grace (review-f5d
  /// LOW-1).
  func testAMoveStuckInItsNoticeEndsAfterTheNotice() {
    let move = nearMove(isAutomatic: true)
    let notice = RotationStatus(phase: .pending, reason: .usageNear, wait: .notice(until: F.now.addingTimeInterval(120)))
    let book = started(move, showing: [notice])
    XCTAssertTrue(book.overdue(atUptime: F.uptime + 120 + 29).isEmpty, "the notice, then a grace")
    XCTAssertEqual(book.overdue(atUptime: F.uptime + 120 + 30).map(\.end), [.stayed(FailoverRun.didNotStart)])
    XCTAssertEqual(book.overdue(atUptime: F.uptime + 86_400).map(\.agent), [move.agent], "never held for days")

    let jumped = nearMove(isAutomatic: true)
    let far = RotationStatus(phase: .pending, reason: .usageNear, wait: .notice(until: F.now.addingTimeInterval(86_400)))
    let held = started(jumped, showing: [far])
    XCTAssertTrue(held.overdue(atUptime: F.uptime + FailoverRun.longestNotice + 29).isEmpty)
    XCTAssertEqual(held.overdue(atUptime: F.uptime + FailoverRun.longestNotice + 30).map(\.agent), [jumped.agent])

    let late = nearMove(isAutomatic: true)
    let past = RotationStatus(phase: .pending, reason: .usageNear, wait: .notice(until: F.now.addingTimeInterval(-60)))
    let graced = started(late, showing: [past])
    XCTAssertTrue(graced.overdue(atUptime: F.uptime + 29).isEmpty, "a notice already over still waits for the next status")
    XCTAssertEqual(graced.overdue(atUptime: F.uptime + 30).map(\.agent), [late.agent])
  }

  /// ⟲ review-f5d SF-1: Keep working takes over an early handoff that already waited 590 s for its pause, or
  /// it is rebuilt at a limit (MF2). Either is a new plan — built, here held only by a background process —
  /// with its own 10 minutes, not the rest of the old wait; and a new plan whose rotation shows nothing of
  /// it does not start.
  func testATakenOverOrRebuiltMoveGetsItsOwnWait() throws {
    let move = nearMove(isAutomatic: true)
    let waiting = RotationStatus(phase: .awaitingSafePoint, reason: .usageNear, wait: .notAtPrompt("agent is working"))
    let book = started(move, showing: [waiting])
    let limitMove = FailoverMove(
      agent: move.agent, pane: move.pane, from: .claudePersonal, target: codex, handoff: .commandOSBuilt,
      cause: .limit(subject: "Claude", window: .fiveHour), isAutomatic: true, predecessorName: move.predecessorName)
    let held = RotationStatus(phase: .awaitingSafePoint, reason: .usageLimit, isForced: true, wait: .backgroundProcesses([]))
    let takenOver = try XCTUnwrap(book.upgrading(to: limitMove, uptime: F.uptime + 590))
    for next in [takenOver, book.rebuilding(move.agent, uptime: F.uptime + 590)] {
      XCTAssertEqual(next.overdue(atUptime: F.uptime + 600).map(\.end), [], "the old wait's clock stopped")
      XCTAssertEqual(next.overdue(atUptime: F.uptime + 620).map(\.end), [.stayed(FailoverRun.didNotStart)], "no status of the new plan")
      let waits = next.noting(held, previous: waiting, of: move.agent, at: F.now.addingTimeInterval(591), uptime: F.uptime + 591).book
      XCTAssertEqual(waits.overdue(atUptime: F.uptime + 591 + 599).map(\.end), [])
      XCTAssertEqual(waits.overdue(atUptime: F.uptime + 591 + 600).map(\.end), [.stayed(FailoverRun.didNotPause)])
    }
  }

  /// ⟲ S8: the deadlines count on the monotonic clock: a move started while the wall clock read a day
  /// ahead (then set back) still hits its 30 s deadline.
  func testTheDeadlinesCountOnTheMonotonicClock() {
    let run = FailoverRun(startedAt: F.now.addingTimeInterval(86_400), uptime: 100, isAutomatic: false, reason: .usageLimit)
    XCTAssertNil(run.checking(atUptime: 129))
    XCTAssertEqual(run.checking(atUptime: 130), .stayed(FailoverRun.didNotStart))
  }

  /// S2: an automatic move that went nominal after it began was held by Rotation Off or the opt-out, not
  /// cancelled.
  func testAnAutomaticMoveThatWentNominalSaysRotationIsOff() {
    let waiting = RotationStatus(phase: .awaitingSafePoint, reason: .usageLimit)
    XCTAssertEqual(ends([waiting, .nominal], run(automatic: true)), .stayed("Rotation is off for this session"))
    XCTAssertEqual(ends([waiting, .nominal], run()), .stayed("you cancelled it"))
  }

  /// ⟲ S9: a Done whose journal read failed is still a move; only another account named active is not.
  func testADoneIsAMoveUnlessAnotherAccountIsActive() {
    XCTAssertEqual(FailoverRun.confirmedEnd(activeAccount: .codexPersonal, target: .codexPersonal), .moved)
    XCTAssertEqual(FailoverRun.confirmedEnd(activeAccount: nil, target: .codexPersonal), .moved)
    XCTAssertEqual(
      FailoverRun.confirmedEnd(activeAccount: .claudePersonal, target: .codexPersonal), .stayed(FailoverRun.anotherTookOver))
  }

  func testAMoveWithNoStatusByItsDeadlineDidNotStart() {
    let book = FailoverMoveBook().asking(F.move(to: codex))
    let agent = book.nextInLine[0]
    let started = book.starting(agent, refusal: nil, usageObservedAt: F.now, at: F.now, uptime: F.uptime).book
    XCTAssertTrue(started.overdue(atUptime: F.uptime + 29).isEmpty)
    XCTAssertEqual(started.overdue(atUptime: F.uptime + 30).map(\.end), [.stayed(FailoverRun.didNotStart)])
    let begun = started.noting(
      RotationStatus(phase: .spinningUp, reason: .usageLimit), previous: .nominal, of: agent, at: F.now, uptime: F.uptime).book
    XCTAssertTrue(begun.overdue(atUptime: F.uptime + 300).isEmpty)
  }

  // MARK: review-f5 MF1–MF4

  /// A book with `move` started, its rotation showing `statuses`.
  private func started(_ move: FailoverMove, showing statuses: [RotationStatus]) -> FailoverMoveBook {
    var book = FailoverMoveBook().asking(move).starting(move.agent, refusal: nil, usageObservedAt: F.now, at: F.now, uptime: F.uptime).book
    var previous = RotationStatus.nominal
    for status in statuses {
      book = book.noting(status, previous: previous, of: move.agent, at: F.now, uptime: F.uptime).book
      previous = status
    }
    return book
  }

  /// ⟲ MF1 (a), MF3: a started move that only waits for its pause lapses when its cause is over (the
  /// limit cleared, the pane left) — the caller stops it; an asked one leaves the line; one whose rotation
  /// runs is never stopped from outside.
  func testAWaitingMoveLapsesWhenItsCauseEndsAndARunningOneNever() {
    let waiting = F.move(to: codex)
    let waitingBook = started(waiting, showing: [RotationStatus(phase: .awaitingSafePoint, reason: .usageLimit)])
    let (afterWaiting, stopped) = waitingBook.lapsed { _ in "the session continued" }
    XCTAssertEqual(stopped.map(\.agent), [waiting.agent])
    XCTAssertEqual(stopped.map(\.reason), ["the session continued"])
    XCTAssertTrue(afterWaiting.isAsked(waiting.agent), "the caller stops it, then ends it")

    let running = F.move(to: codex)
    let runningBook = started(running, showing: [RotationStatus(phase: .spinningUp, reason: .usageLimit)])
    XCTAssertTrue(runningBook.lapsed { _ in "the session continued" }.started.isEmpty)

    let asked = F.move(to: codex)
    let askedBook = FailoverMoveBook().asking(F.move(to: codex)).asking(asked)
    XCTAssertFalse(askedBook.lapsed { $0.agent == asked.agent ? "gone" : nil }.book.isAsked(asked.agent))
    XCTAssertTrue(waitingBook.lapsed { _ in nil }.started.isEmpty, "a move whose cause holds stays")
  }

  /// ⟲ MF1 (b): a move waiting for its pause holds its target's line for at most 10 minutes; a running move
  /// has no such deadline.
  func testAWaitingMoveGivesUpItsLineAfterTenMinutes() {
    let waiting = started(F.move(to: codex), showing: [RotationStatus(phase: .awaitingSafePoint, reason: .usageLimit)])
    XCTAssertTrue(waiting.overdue(atUptime: F.uptime + 599).isEmpty)
    XCTAssertEqual(waiting.overdue(atUptime: F.uptime + 600).map(\.end), [.stayed(FailoverRun.didNotPause)])
    let running = started(F.move(to: codex), showing: [RotationStatus(phase: .awaitingReady, reason: .usageLimit)])
    XCTAssertTrue(running.overdue(atUptime: F.uptime + 3_600).isEmpty)
  }

  /// ⟲ MF2: an agent-written move whose pane hits its limit while it waits goes with a CommandOS-built
  /// handoff. An automatic early handoff becomes the limit trigger, and its run follows that reason.
  func testAnAgentWrittenMoveWaitingAtALimitGoesWithABuiltHandoff() {
    let hit = UsageLimitHit(subscription: .claudePersonal, window: .fiveHour, resetsAt: nil, observedAt: F.now)
    let near = FailoverCause.nearLimit("Claude 5-hour usage 91%")
    let automatic = FailoverMove(
      agent: AgentID(), pane: UUID(), from: .claudePersonal, target: codex, handoff: .agentWritten, cause: near,
      isAutomatic: true, predecessorName: "claude·personal·opus 1")
    XCTAssertEqual(automatic.pressure, .near(automatic.rotationTarget))
    var book = started(automatic, showing: [RotationStatus(phase: .pending, reason: .usageNear, wait: .notice(until: F.now))])
    XCTAssertTrue(book.needingBuiltHandoff { _ in .atPrompt(since: F.now) }.isEmpty)
    XCTAssertEqual(book.needingBuiltHandoff { _ in .limitBlocked(hit) }, [automatic.agent])

    book = book.rebuilding(automatic.agent, uptime: F.uptime)
    let rebuilt = book.moves[automatic.agent]
    XCTAssertEqual(rebuilt?.handoff, .commandOSBuilt)
    XCTAssertEqual(rebuilt?.pressure, .limit(automatic.rotationTarget))
    XCTAssertEqual(rebuilt?.rotationReason, .usageLimit)
    XCTAssertTrue(book.needingBuiltHandoff { _ in .limitBlocked(hit) }.isEmpty, "once")
    let step = book.noting(
      RotationStatus(phase: .spinningUp, reason: .usageLimit), previous: .nominal, of: automatic.agent, at: F.now, uptime: F.uptime)
    XCTAssertTrue(step.book.runs[automatic.agent]?.isRunning ?? false, "the run follows the limit trigger's reason")

    let owner = F.move(to: codex, cause: near)
    let ownerMove = FailoverMove(
      agent: owner.agent, pane: owner.pane, from: owner.from, target: owner.target, handoff: .agentWritten, cause: near,
      isAutomatic: false, predecessorName: owner.predecessorName)
    let ownerBook = started(ownerMove, showing: [RotationStatus(phase: .awaitingSafePoint, reason: .usageNear)])
      .rebuilding(ownerMove.agent, uptime: F.uptime)
    XCTAssertEqual(ownerBook.moves[ownerMove.agent]?.handoff, .commandOSBuilt)
    XCTAssertEqual(ownerBook.moves[ownerMove.agent]?.rotationReason, .usageNear, "the owner's request keeps its reason")
    let running = started(ownerMove, showing: [RotationStatus(phase: .requestingHandoff, reason: .usageNear)])
    XCTAssertTrue(running.needingBuiltHandoff { _ in .limitBlocked(hit) }.isEmpty, "a running move is the rotation's")
  }

  /// ⟲ review-f5d S-a: the turn hits the limit while the session's own early handoff waits for its pause,
  /// and Keep working decides. The waiting move goes on as Keep working's limit move — the limit's cause,
  /// so its end reaches the limit banner, a CommandOS-built handoff and the limit trigger — keeping its
  /// target and its owner, and it is not rebuilt a second time. An asked one goes the same way when it
  /// starts. A running move, another pane's, or none is not taken over: the caller says why.
  func testKeepWorkingTakesOverTheSessionsOwnWaitingMove() throws {
    let limit = FailoverCause.limit(subject: "Claude", window: .fiveHour)
    let hit = UsageLimitHit(subscription: .claudePersonal, window: .fiveHour, resetsAt: nil, observedAt: F.now)
    func keepWorking(_ move: FailoverMove, pane: UUID? = nil) -> FailoverMove {
      FailoverMove(
        agent: move.agent, pane: pane ?? move.pane, from: .claudePersonal, target: F.target(.claudeWork, name: "Claude Work"),
        handoff: .commandOSBuilt, cause: limit, isAutomatic: true, predecessorName: move.predecessorName)
    }
    let early = nearMove(isAutomatic: true)
    let waiting = RotationStatus(phase: .awaitingSafePoint, reason: .usageNear, wait: .notAtPrompt("agent is working"))
    let book = started(early, showing: [waiting])

    let upgraded = try XCTUnwrap(book.upgrading(to: keepWorking(early), uptime: F.uptime))
    let move = try XCTUnwrap(upgraded.moves[early.agent])
    XCTAssertEqual(move.cause, limit, "its end reaches the limit banner")
    XCTAssertEqual(move.handoff, .commandOSBuilt)
    XCTAssertEqual(move.pressure, .limit(early.rotationTarget), "the limit trigger, to its own target")
    XCTAssertTrue(move.isAutomatic)
    XCTAssertTrue(upgraded.needingBuiltHandoff { _ in .limitBlocked(hit) }.isEmpty, "not rebuilt a second time")
    let running = upgraded.noting(
      RotationStatus(phase: .spinningUp, reason: .usageLimit), previous: waiting, of: early.agent, at: F.now, uptime: F.uptime).book
    XCTAssertEqual(running.runs[early.agent]?.isRunning, true, "the run follows the limit trigger")
    XCTAssertNil(running.upgrading(to: keepWorking(early), uptime: F.uptime), "a running move is the rotation's")

    let owner = nearMove()
    let ownerUpgraded = try XCTUnwrap(
      started(owner, showing: [waiting]).upgrading(to: keepWorking(owner), uptime: F.uptime)).moves[owner.agent]
    XCTAssertEqual(ownerUpgraded?.isAutomatic, false, "the owner's move stays the owner's")
    XCTAssertEqual(ownerUpgraded?.rotationReason, .usageLimit)

    let asked = FailoverMoveBook().asking(F.move(to: codex)).asking(early)
    XCTAssertEqual(try XCTUnwrap(asked.upgrading(to: keepWorking(early), uptime: F.uptime)).moves[early.agent]?.cause, limit)
    XCTAssertNil(book.upgrading(to: keepWorking(early, pane: UUID()), uptime: F.uptime), "another pane's")
    XCTAssertNil(FailoverMoveBook().upgrading(to: keepWorking(early), uptime: F.uptime), "none asked")
  }

  /// ⟲ MF1, review-f5d S-b: an early handoff's cause ends only when an exact reading shows the account below
  /// every line — its window reset (PQ3), read through the rule the App asks. A stale reading (a missed
  /// poll, a 429 backoff, a wake), no reading, or usage turned off says nothing about the window: the
  /// owner's confirmed move goes on, bounded by its wait deadline. At the limit it is not over either.
  func testOnlyAResetEndsTheNearLimitCause() {
    func isOver(_ quota: LaunchQuota?, isUsageOn: Bool = true) -> Bool {
      let evaluation = PreemptiveHandoffRule(mode: .automatic).evaluate(
        session: .claudePersonal, sessionModel: "opus", quota: quota, isUsageOn: isUsageOn, isLimitBlocked: false,
        target: FailoverTargetChoice(target: codex, assessments: []), automaticMove: .allowed,
        accounts: [.claudePersonal, .codexPersonal], history: PreemptiveHistory(), now: F.now)
      return FailoverCause.isNearLimitOver(evaluation.verdict)
    }
    func reading(fiveHour: Double, freshness: QuotaFreshness = .exact, resetsAt: Date? = nil) -> LaunchQuota {
      LaunchQuota(
        facts: QuotaFacts(
          subscription: .claudePersonal, fiveHourFraction: fiveHour, weeklyFraction: 0.2,
          resets: QuotaResets(fiveHourReset: resetsAt), freshness: freshness, observedAt: F.now.addingTimeInterval(-120)),
        hasFiveHourWindow: true, hasWeeklyWindow: true)
    }
    XCTAssertFalse(isOver(reading(fiveHour: 0.92)), "still near")
    XCTAssertTrue(isOver(reading(fiveHour: 0.3)), "below every line")
    XCTAssertTrue(isOver(reading(fiveHour: 0.92, resetsAt: F.now.addingTimeInterval(-60))), "the window reset")
    XCTAssertFalse(isOver(reading(fiveHour: 0.92, freshness: .stale)), "a stale reading")
    XCTAssertFalse(isOver(reading(fiveHour: 0.3, freshness: .unknown)), "no usable reading")
    XCTAssertFalse(isOver(nil), "no reading")
    XCTAssertFalse(isOver(reading(fiveHour: 0.92), isUsageOn: false), "usage turned off")
    XCTAssertFalse(FailoverCause.isNearLimitOver(.quiet(.limitBlocked)))
    XCTAssertFalse(FailoverCause.isNearLimitOver(.handled))
  }

  /// ⟲ MF4: failover's moves — usage moves, and any move it runs — are notified once per batch, so the
  /// rotation's own Done and failed notices stay quiet; a context rotation keeps them.
  func testTheRotationsOwnNoticesStayQuietForFailoversMoves() {
    XCTAssertTrue(RotationNotices.isFailovers(reason: .usageLimit, isFailoverMove: false))
    XCTAssertTrue(RotationNotices.isFailovers(reason: .usageNear, isFailoverMove: false))
    XCTAssertTrue(RotationNotices.isFailovers(reason: .owner, isFailoverMove: true), "Rotate To another account")
    XCTAssertFalse(RotationNotices.isFailovers(reason: .owner, isFailoverMove: false))
    XCTAssertFalse(RotationNotices.isFailovers(reason: .context, isFailoverMove: false))
    XCTAssertFalse(RotationNotices.isFailovers(reason: nil, isFailoverMove: false))
  }

  // MARK: Words

  func testTheCauseNamesTheLimitOrTheTrigger() {
    XCTAssertEqual(FailoverCause.limit(subject: "Claude", window: .fiveHour).text, "Claude 5-hour limit")
    XCTAssertEqual(FailoverCause.limit(subject: "Codex Work", window: .weekly).rotationReason, .usageLimit)
    XCTAssertEqual(FailoverCause.nearLimit("Claude 5-hour usage 91%").rotationReason, .usageNear)
    XCTAssertEqual(FailoverCause.owner.rotationReason, .owner)
    XCTAssertEqual(
      FailoverText.identityBanner(nowOn: "Codex", was: "claude·personal·opus 2", reason: "Claude 5-hour limit"),
      "Now on Codex · was claude·personal·opus 2 · reason: Claude 5-hour limit.")
    XCTAssertEqual(
      FailoverText.otherVendorConfirm(to: .codex),
      "This sends this session's handoff — prompts, last replies and the change summary — to Codex, which runs under its own permission settings.")
  }

  /// ⟲ A1, fold B: a session that can't run a turn gets a CommandOS-built handoff; any other writes its own.
  func testWhoWritesTheHandoff() {
    let hit = UsageLimitHit(subscription: .claudePersonal, window: .fiveHour, resetsAt: nil, observedAt: F.now)
    XCTAssertEqual(FailoverHandoff.origin(for: .limitBlocked(hit)), .commandOSBuilt)
    XCTAssertEqual(FailoverHandoff.origin(for: .contextExhausted(ContextExhaustion(source: .failedTurn))), .commandOSBuilt)
    XCTAssertEqual(FailoverHandoff.origin(for: .atPrompt(since: F.now)), .agentWritten)
    XCTAssertEqual(FailoverHandoff.origin(for: nil), .agentWritten)
  }
}
