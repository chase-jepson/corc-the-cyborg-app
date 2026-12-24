import Foundation
import OrchestrationCore
import SessionRotation
import XCTest
@testable import CorcAsksCore

/// Step 6 U2 #2, #3, #4, #7: the ONE dispatcher of the cell and the bubble. Every ask kind is driven through it from
/// both surfaces; every click goes through `AskAnswer.perform` with a fresh snapshot.
final class AskDispatchTests: XCTestCase {
  private let available: (AutomationBannerAction, UUID) -> String? = { _, _ in nil }

  private func plan(
    _ click: AskClick, from surface: AskSurface = .bubble, live: AskSources, book: CorcAskBook = CorcAskBook(),
    sheetUp: Bool = false, confirmUp: Bool = false, refusal: ((AutomationBannerAction, UUID) -> String?)? = nil
  ) -> AskDispatchPlan {
    AskDispatch.plan(
      click, from: surface, live: live, book: book, isWorkspaceSheetUp: sheetUp, isConfirmUp: confirmUp,
      refusal: refusal ?? available)
  }

  // MARK: Every banner ask, both surfaces

  /// ⟲ Every button of every banner ask, from the bubble and from the cell, reaches the handler the cell has always
  /// used (`PaneBannerClick.of`): a perform, a sheet, a focus-and-perform or a dismiss — never nothing.
  func testEveryBannerButtonReachesItsHandlerFromBothSurfaces() throws {
    for fixture in PaneAutomationBannerFixture.all {
      let sources = Ask.showing(fixture.banner)
      let ask = try XCTUnwrap(Ask.only(sources), fixture.name)
      for button in ask.buttons {
        guard case .banner(let pane, let source, let action) = button.route else { continue }
        let expected = Self.steps(PaneBannerClick.of(action, on: source), pane: pane, surface: .bubble, ask: ask.id)
        XCTAssertEqual(plan(.bubble(ask.id, button.route), live: sources).steps, expected, "\(fixture.name) \(action) bubble")
        guard case .banner(_, _, let occurrence) = ask.id else { return XCTFail(fixture.name) }
        let cell = AskClick.banner(pane: pane, source: source, occurrence: occurrence, action: action)
        XCTAssertEqual(
          plan(cell, from: .cell, live: sources).steps,
          Self.steps(PaneBannerClick.of(action, on: source), pane: pane, surface: .cell, ask: ask.id),
          "\(fixture.name) \(action) cell")
      }
    }
  }

  /// What the dispatcher must run for a banner click.
  private static func steps(_ click: PaneBannerClick, pane: UUID, surface: AskSurface, ask: CorcAskID) -> [AskDispatchStep] {
    let resign: [AskDispatchStep] = surface == .bubble ? [.resignKey] : []
    switch click {
    case .perform(.handOffNow): return resign + [.performConfirmed(.handOffNow, pane: pane, ask: ask)]
    case .perform(let action): return [.perform(action, pane: pane)]
    case .openSheet(let kind): return resign + (surface == .bubble ? [.showPane(pane)] : []) + [.openSheet(kind, pane: pane)]
    case .focusAndPerform(let action): return resign + [.showPane(pane), .perform(action, pane: pane)]
    case .dismiss(let source): return [.dismissBanner(source, pane: pane)]
    }
  }

  /// ⟲ NO COORDINATOR COMMAND DROPPED: Not Now, Rotate Anyway, Cancel and Try Again are never asked for an
  /// availability (they have none: `RotationService.swift:163-166`), and always perform — from the bubble and the cell,
  /// even while every other action would be refused. A dropped one would leave the banner latched.
  func testCoordinatorCommandsAlwaysReachTheCoordinator() throws {
    let commands: Set<AutomationBannerAction> = [.notNow, .rotateAnyway, .cancelRotation, .tryAgain]
    var reached: Set<AutomationBannerAction> = []
    for fixture in PaneAutomationBannerFixture.all {
      let sources = Ask.showing(fixture.banner)
      let ask = try XCTUnwrap(Ask.only(sources), fixture.name)
      for button in ask.buttons {
        guard case .banner(let pane, let source, let action) = button.route, commands.contains(action) else { continue }
        guard case .banner(_, _, let occurrence) = ask.id else { return XCTFail(fixture.name) }
        for click in [AskClick.bubble(ask.id, button.route), .banner(pane: pane, source: source, occurrence: occurrence, action: action)] {
          var asked: [AutomationBannerAction] = []
          let result = plan(click, from: click == .bubble(ask.id, button.route) ? .bubble : .cell, live: sources) { action, _ in
            asked.append(action)
            return "Refused."
          }
          XCTAssertEqual(asked, [], "\(fixture.name): \(action) was checked")
          XCTAssertEqual(result.steps, [.perform(action, pane: pane)], "\(fixture.name): \(action) was dropped")
          XCTAssertTrue(result.cuesAnswered)
          XCTAssertEqual(result.book.answered, [], "never latched: the coordinator takes it again (R2-MUST-1)")
          reached.insert(action)
        }
      }
    }
    XCTAssertEqual(reached, commands, "every coordinator command is on some banner")
  }

  // MARK: Refusals

  /// ⟲ A refused action runs nothing, releases the latch on the book it returns, and the bubble says why; the cell
  /// says nothing (its button is already off with the reason).
  func testARefusalRunsNothingReleasesAndSaysWhyInTheBubble() throws {
    let sources = Ask.showing(Ask.rotation(Ask.pending(.context)))
    let ask = try XCTUnwrap(Ask.only(sources))
    let rotate = try XCTUnwrap(ask.yes)
    let refused = { (_: AutomationBannerAction, _: UUID) -> String? in "Automation is off." }
    let bubble = plan(.bubble(ask.id, rotate.route), live: sources, refusal: refused)
    XCTAssertEqual(bubble.steps, [])
    XCTAssertEqual(bubble.note, "Automation is off.")
    XCTAssertEqual(bubble.book.answered, [], "released: the ask can be answered again")
    XCTAssertFalse(bubble.cuesAnswered)
    let cell = plan(
      .banner(pane: Ask.api, source: .rotation, occurrence: 1, action: .rotateNow), from: .cell, live: sources,
      refusal: refused)
    XCTAssertEqual(cell.steps, [])
    XCTAssertNil(cell.note)
    XCTAssertEqual(cell.book.answered, [])
  }

  /// Show Pane is checked too (its seam is `.resume`): a refusal runs neither the focus nor the perform.
  func testARefusedShowPaneRunsNothing() throws {
    let sources = Ask.showing(Ask.limit(path: .stale))
    let ask = try XCTUnwrap(Ask.only(sources))
    let show = try XCTUnwrap(ask.buttons.first { $0.route == Ask.onBanner(.showPane, source: .limit) })
    let result = plan(.bubble(ask.id, show.route), live: sources) { action, _ in action == .showPane ? "Gone." : nil }
    XCTAssertEqual(result.steps, [])
    XCTAssertEqual(result.note, "Gone.")
  }

  // MARK: Hand Off and the latch

  /// ⟲ Hand Off opens ONE confirm: the bubble's panel gives key back first, and a second click — from the bubble or
  /// the cell — is refused by the latch while the first is answered and the state has not caught up.
  func testHandOffOpensOneConfirmFromEitherSurface() throws {
    let sources = Ask.showing(Ask.nearLimit())
    let ask = try XCTUnwrap(Ask.only(sources))
    let handOff = try XCTUnwrap(ask.yes)
    let first = plan(.bubble(ask.id, handOff.route), live: sources)
    XCTAssertEqual(first.steps, [.resignKey, .performConfirmed(.handOffNow, pane: Ask.api, ask: ask.id)])
    XCTAssertFalse(first.cuesAnswered, "the cue waits for Chase's yes")
    let again = plan(.bubble(ask.id, handOff.route), live: sources, book: first.book)
    XCTAssertEqual(again.steps, [], "a second confirm never opens")
    let fromCell = plan(
      .banner(pane: Ask.api, source: .limit, occurrence: 1, action: .handOffNow), from: .cell, live: sources, book: first.book)
    XCTAssertEqual(fromCell.steps, [])
    XCTAssertEqual(first.book.released(ask.id).answered, [], "Chase's no releases it")
  }

  // MARK: Places and the workspace window

  /// ⟲ A route that needs the workspace window brings it back (and selects the pane's project) first; the bubble's
  /// panel gives key back before any window opens.
  func testPlacesBringTheirWindowFirst() throws {
    let message = UUID()
    let tab = Ask.mainSwift
    var sources = Ask.sources([Ask.pane(Ask.web, "web", waiting: true)])
    sources.failedMessages = [
      AskFailedMessage(id: message, recipientName: "api", state: .failed, closedThisRun: true, sendAgain: .unavailable)
    ]
    sources.playbooksNeedingReview = [AskPlaybook(key: Ask.securitySweep, displayName: "Security sweep")]
    sources.playbookUnreadableState = "unreadable"
    sources.isNotificationsOffNoticeVisible = true
    sources.fileConflicts = [AskFileConflict(tab: tab)]
    let expected: [CorcAskID: [AskDispatchStep]] = [
      .waiting(pane: Ask.web): [.resignKey, .showPane(Ask.web)],
      .failedMessage(message): [.resignKey, .showWorkspace, .open(.messages, .openMessages(message: message))],
      .playbookReview(Ask.securitySweep): [.resignKey, .open(.playbook, .openPlaybook(Ask.securitySweep))],
      .playbookState: [.resignKey, .open(.playbooksStatusBanner, .openPlaybooksBanner)],
      .notificationsOff: [.resignKey, .open(.notificationSettings, .openNotificationSettings)],
      .fileConflict(tab): [.resignKey, .showWorkspace, .open(.fileTab, .showFile(tab))],
    ]
    let asks = CorcAskFeed.asks(from: sources)
    XCTAssertEqual(Set(asks.map(\.id)), Set(expected.keys))
    for ask in asks {
      let yes = try XCTUnwrap(ask.yes)
      let result = plan(.bubble(ask.id, yes.route), live: sources)
      XCTAssertEqual(result.steps, expected[ask.id], "\(ask.id)")
      XCTAssertEqual(result.book.answered, [], "a look never latches")
      XCTAssertFalse(result.cuesAnswered)
    }
  }

  /// Later and Dismiss only hide the ask in the bubble: nothing runs, no cue.
  func testLaterAndDismissRunNothing() throws {
    let sources = Ask.sources([Ask.pane(Ask.web, "web", waiting: true)])
    let ask = try XCTUnwrap(Ask.only(sources))
    for route in [CorcAskRoute.later, .dismiss] {
      let result = plan(.bubble(ask.id, route), live: sources)
      XCTAssertEqual(result.steps, [])
      XCTAssertFalse(result.cuesAnswered)
      XCTAssertEqual(result.book.visible([ask]), [], "\(route) hides it")
    }
  }

  // MARK: Messages

  /// ⟲ Send Again: ONE service step for one click, owned by the ask, and the latch refuses a second click before the
  /// ledger catches up, so one click never sends twice.
  func testSendAgainRunsOnceForOneClick() throws {
    let message = UUID()
    var sources = Ask.sources()
    sources.failedMessages = [
      AskFailedMessage(id: message, recipientName: "api", state: .expired, closedThisRun: true, sendAgain: .offered)
    ]
    let ask = try XCTUnwrap(Ask.only(sources))
    let first = plan(.bubble(ask.id, .resendMessage(message: message)), live: sources)
    XCTAssertEqual(first.steps, [.runService(.messageResend, message: message, ask: ask.id)])
    XCTAssertEqual(plan(.bubble(ask.id, .resendMessage(message: message)), live: sources, book: first.book).steps, [])
    let show = plan(.bubble(ask.id, .openMessages(message: message)), live: sources)
    XCTAssertEqual(show.steps, [.resignKey, .showWorkspace, .open(.messages, .openMessages(message: message))])
    XCTAssertEqual(show.book.visible([ask]), [ask], "Show keeps the Send Again ask (review-msg1 SHOULD-2)")
  }

  func testRetryRunsTheServiceOnce() throws {
    let message = UUID()
    var sources = Ask.sources()
    sources.uncertainMessages = [AskUncertainMessage(id: message, recipientName: "api")]
    let ask = try XCTUnwrap(Ask.only(sources))
    let result = plan(.bubble(ask.id, .retryMessage(message: message)), live: sources)
    XCTAssertEqual(result.steps, [.runService(.messageRetry, message: message, ask: ask.id)])
  }

  // MARK: Changed asks

  /// ⟲ A click on an ask that changed runs nothing; the bubble says so, the cell does not.
  func testAChangedAskRunsNothingAndOnlyTheBubbleSaysSo() {
    let gone = CorcAskID.banner(pane: Ask.api, source: .rotation, occurrence: 1)
    let empty = Ask.sources([Ask.pane()])
    let bubble = plan(.bubble(gone, Ask.onBanner(.rotateNow)), live: empty)
    XCTAssertEqual(bubble.steps, [])
    XCTAssertEqual(bubble.note, "That ask changed.")
    let cell = plan(.banner(pane: Ask.api, source: .rotation, occurrence: 1, action: .rotateNow), from: .cell, live: empty)
    XCTAssertEqual(cell.steps, [])
    XCTAssertNil(cell.note)
  }

  // MARK: The cell's showing

  /// ⟲ The cell's click takes the live showing while the live banner is the same ask (only its numbers changed), and
  /// none once it is another ask, so `AskAnswer` runs nothing for a banner that changed under the click.
  func testTheCellsClickResolvesItsShowing() throws {
    let drawn = try XCTUnwrap(Ask.rotation(Ask.pending(.context), percent: 72))
    let board = Ask.board([try XCTUnwrap(Ask.rotation(Ask.pending(.context), percent: 75))])
    let live = board.entries(for: Ask.api, at: Ask.t0)
    XCTAssertEqual(
      AskClick.cell(.rotateNow, drawn: drawn, pane: Ask.api, live: live),
      .banner(pane: Ask.api, source: .rotation, occurrence: 1, action: .rotateNow))
    let changed = Ask.board([try XCTUnwrap(Ask.rotation(Ask.pending(.context, wait: .subAgentsRunning(Ask.deps))))])
    let click = AskClick.cell(.rotateNow, drawn: drawn, pane: Ask.api, live: changed.entries(for: Ask.api, at: Ask.t0))
    XCTAssertEqual(click, .banner(pane: Ask.api, source: .rotation, occurrence: 0, action: .rotateNow))
    XCTAssertEqual(AskClick.cell(.rotateNow, drawn: drawn, pane: Ask.api, live: []).askID,
      .banner(pane: Ask.api, source: .rotation, occurrence: 0))
  }

  // MARK: The answered cue

  func testOnlyARealAnswerThatRunsCuesAnswered() throws {
    let sources = Ask.showing(Ask.limit(isUsageOn: false))
    let ask = try XCTUnwrap(Ask.only(sources))
    let cues = Dictionary(
      uniqueKeysWithValues: ask.buttons.compactMap { button -> (AutomationBannerAction, Bool)? in
        guard case .banner(_, _, let action) = button.route else { return nil }
        return (action, plan(.bubble(ask.id, button.route), live: sources).cuesAnswered)
      })
    XCTAssertEqual(cues[.dismiss], true, "Do Nothing answers")
    XCTAssertEqual(cues[.turnOnUsage], false, "a setup step")
    XCTAssertEqual(cues[.handOffNow], false, "waits for the confirm's yes")
  }

  // MARK: After a messaging action

  /// ⟲ Retry or Send Again report later: a run plays the answered cue; anything else releases the ask on the CURRENT
  /// book and the bubble says why; Send Again that found its message offers only Show from then on.
  func testAMessagingOutcomeReleasesOrCues() throws {
    let message = UUID()
    let ask = CorcAskID.failedMessage(message)
    var sources = Ask.sources()
    sources.failedMessages = [
      AskFailedMessage(id: message, recipientName: "api", state: .failed, closedThisRun: true, sendAgain: .offered)
    ]
    let latched = plan(.bubble(ask, .resendMessage(message: message)), live: sources).book
    XCTAssertEqual(latched.answered, [ask])
    let ran = AskDispatch.finished(.ran, ask: ask, book: latched)
    XCTAssertEqual(ran.book.answered, [ask], "stays latched until the ledger's state shows the new message")
    XCTAssertTrue(ran.cuesAnswered)
    XCTAssertNil(ran.note)
    let refused = AskDispatch.finished(.notRun("Pane \"api\" is gone."), ask: ask, book: latched)
    XCTAssertEqual(refused.book.answered, [])
    XCTAssertEqual(refused.note, "Pane \"api\" is gone.")
    XCTAssertFalse(refused.cuesAnswered)
    XCTAssertNil(refused.showOnly)
    let reached = AskDispatch.finished(.reachedAfterAll("That message reached pane \"api\" after all."), ask: ask, book: latched)
    XCTAssertEqual(reached.book.answered, [])
    XCTAssertEqual(reached.showOnly, message)
    sources.failedMessages[0].sendAgain = .unavailable
    XCTAssertEqual(try XCTUnwrap(Ask.only(sources)).yes?.label, "Show", "Show only, for the rest of the run")
  }

  // MARK: A sheet up in the workspace window (review-u2 SHOULD-1)

  /// ⟲ With a sheet up, a bubble route that would switch the project, open a sheet or a place there only brings the
  /// window forward and says why; nothing is answered or hidden. Routes that need no project switch still run.
  func testASheetUpStopsEveryProjectSwitchAndSaysWhy() throws {
    let message = UUID()
    var sources = Ask.sources([Ask.pane(Ask.web, "web", waiting: true)])
    sources.failedMessages = [
      AskFailedMessage(id: message, recipientName: "api", state: .failed, closedThisRun: true, sendAgain: .unavailable)
    ]
    sources.fileConflicts = [AskFileConflict(tab: Ask.mainSwift)]
    let words = "Finish what's open in the main window first, then try again."
    for ask in CorcAskFeed.asks(from: sources) {
      let yes = try XCTUnwrap(ask.yes)
      let blocked = plan(.bubble(ask.id, yes.route), live: sources, sheetUp: true)
      XCTAssertEqual(blocked.steps, [.resignKey, .showWorkspace], "\(ask.id)")
      XCTAssertEqual(blocked.note, words)
      XCTAssertEqual(blocked.book, CorcAskBook(), "nothing answered or hidden")
    }
    let full = Ask.showing(Ask.rotation(Ask.pending(.contextFull, isContextFull: true), hasHandoff: true))
    let ask = try XCTUnwrap(Ask.only(full))
    let handoff = try XCTUnwrap(ask.buttons.first { $0.route == Ask.onBanner(.showHandoff) })
    XCTAssertEqual(plan(.bubble(ask.id, handoff.route), live: full, sheetUp: true).note, words, "a sheet over a sheet")
    let start = try XCTUnwrap(ask.yes)
    XCTAssertEqual(
      plan(.bubble(ask.id, start.route), live: full, sheetUp: true).steps, [.perform(.startFreshSession, pane: Ask.api)],
      "an answer that needs no window still runs")
    XCTAssertEqual(
      plan(.banner(pane: Ask.api, source: .rotation, occurrence: 1, action: .showHandoff), from: .cell, live: full, sheetUp: true)
        .steps, [.openSheet(.handoff, pane: Ask.api)], "the cell's own window")
  }

  // MARK: Hand Off's confirm answered (review-u2 MUST-1, the residual)

  /// ⟲ A no releases; a yes refused at that moment (its handler would run and publish nothing) releases and says why; a
  /// yes that runs cues and stays latched until the board catches up.
  func testAConfirmAnswerThatRunsNothingReleases() throws {
    let sources = Ask.showing(Ask.nearLimit())
    let ask = try XCTUnwrap(Ask.only(sources))
    let latched = plan(.bubble(ask.id, try XCTUnwrap(ask.yes).route), live: sources).book
    XCTAssertEqual(latched.answered, [ask.id])
    let no = AskDispatch.confirmed(isYes: false, refusal: nil, ask: ask.id, book: latched)
    XCTAssertEqual(no.book.answered, [])
    XCTAssertNil(no.note)
    let gone = AskDispatch.confirmed(isYes: true, refusal: "Claude has no room.", ask: ask.id, book: latched)
    XCTAssertEqual(gone.book.answered, [])
    XCTAssertEqual(gone.note, "Claude has no room.")
    XCTAssertFalse(gone.cuesAnswered)
    let yes = AskDispatch.confirmed(isYes: true, refusal: nil, ask: ask.id, book: latched)
    XCTAssertEqual(yes.book.answered, [ask.id])
    XCTAssertTrue(yes.cuesAnswered)
  }

  /// ⟲ review-u2 R2-N1: while Hand Off's confirm is up, a second ✓ Hand off from the bubble runs nothing and says why.
  func testASecondHandOffWhileTheConfirmIsUpSaysWhy() throws {
    let sources = Ask.showing(Ask.nearLimit())
    let ask = try XCTUnwrap(Ask.only(sources))
    let handOff = try XCTUnwrap(ask.yes)
    let first = plan(.bubble(ask.id, handOff.route), live: sources)
    let again = plan(.bubble(ask.id, handOff.route), live: sources, book: first.book, confirmUp: true)
    XCTAssertEqual(again.steps, [])
    XCTAssertEqual(again.note, "Answer the open Hand Off question first.")
    XCTAssertNil(plan(.bubble(ask.id, handOff.route), live: sources, book: first.book).note, "no confirm up: as before")
    let later = plan(.bubble(ask.id, .later), live: sources, book: first.book, confirmUp: true)
    XCTAssertNil(later.note, "only a Hand Off")
  }

  /// ⟲ review-u2 final LOW (R2-N1, the reachable cases): while a confirm is up, a Hand Off runs nothing, answers nothing
  /// and says so, whatever the click would do otherwise — a latch a numbers re-publish dropped (near-limit 91 % → ✓ Hand
  /// off → 92 %), or a Hand Off on another pane.
  func testAnyHandOffWhileAConfirmIsUpSaysWhyAndRunsNothing() throws {
    var board = Ask.board([Ask.nearLimit(percent: 91)])
    let first = Ask.sources([Ask.pane(board: board)])
    let ask = try XCTUnwrap(Ask.only(first))
    let handOff = try XCTUnwrap(ask.yes)
    let latched = plan(.bubble(ask.id, handOff.route), live: first).book
    board.publish(Ask.nearLimit(percent: 92), pane: Ask.api)
    let republished = Ask.sources([Ask.pane(board: board)])
    let dropped = latched.updated(with: republished)
    XCTAssertEqual(dropped.answered, [], "the numbers re-publish dropped the latch")
    let again = plan(.bubble(ask.id, handOff.route), live: republished, book: dropped, confirmUp: true)
    XCTAssertEqual(again.steps, [])
    XCTAssertEqual(again.note, "Answer the open Hand Off question first.")
    XCTAssertEqual(again.book, dropped, "nothing answered or hidden")
    let web = Ask.board([Ask.nearLimit()], pane: Ask.web)
    let both = Ask.sources([Ask.pane(board: board), Ask.pane(Ask.web, "web", board: web)])
    let other = try XCTUnwrap(CorcAskFeed.asks(from: both).first { if case .banner(Ask.web, _, _) = $0.id { true } else { false } })
    let otherPlan = plan(.bubble(other.id, try XCTUnwrap(other.yes).route), live: both, book: dropped, confirmUp: true)
    XCTAssertEqual(otherPlan.steps, [])
    XCTAssertEqual(otherPlan.note, "Answer the open Hand Off question first.")
    XCTAssertEqual(otherPlan.book, dropped)
    let cell = plan(
      .banner(pane: Ask.web, source: .limit, occurrence: 1, action: .handOffNow), from: .cell, live: both, book: dropped,
      confirmUp: true)
    XCTAssertEqual(cell.steps, [])
    XCTAssertNil(cell.note)
  }

  /// ⟲ Chase, 2026-11-05: a Done banner that keeps a note has a plain Dismiss. It is no ask in the bubble, and still a finished rotation there. Its Dismiss from the cell reaches the dismiss step, which
  /// the App sends to the rotation's coordinator (`PaneAutomationPresenter.dismiss`).
  func testAKeptDonesDismissReachesTheDismissStep() throws {
    let status = RotationStatus(phase: .rotated, reason: .context, stoppedNote: "Rotated at 90%. Corc stopped npm.")
    let banner = try XCTUnwrap(Ask.rotation(status, hasHandoff: true))
    let sources = Ask.showing(banner)
    XCTAssertTrue(CorcAskFeed.asks(from: sources).isEmpty)
    XCTAssertEqual(CorcAskFold.finishedRotations(in: sources).count, 1)
    let entries = try XCTUnwrap(sources.panes.first).entries
    let click = AskClick.cell(.dismiss, drawn: banner, pane: Ask.api, live: entries)
    XCTAssertEqual(plan(click, from: .cell, live: sources).steps, [.dismissBanner(.rotation, pane: Ask.api)])
  }
}
