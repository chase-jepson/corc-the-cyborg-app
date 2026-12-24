import AgentStateCore
import Foundation
import SessionPaneCore
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// Chase's Q118 (2026-10-12): CommandOS notifies when a rotation becomes pending, and after it, whenever that pane
/// is not on screen — another project, hidden behind a maximized pane, the window hidden, minimized or covered, or
/// CommandOS not frontmost. Before, the "Rotated" notice was skipped whenever CommandOS was the front app, and a
/// pending rotation sent none.
final class RotationNotifyTests: XCTestCase {
  private static let second: UInt64 = 1_000_000_000
  private let a = UUID()
  private let b = UUID()
  private let shown = "/private/tmp/shown"
  private let other = "/private/tmp/other"
  private let generation = Generation.first
  /// A time an hour after the last: no cooldown between asks that don't test it.
  private let clock = HourClock()

  /// A grid of `a` and `b`, as `arrange` leaves it, reported at second 10.
  private func report(_ arrange: (inout SessionGridLayout) -> Void = { _ in }, isScrolling: Bool = false) -> GridReport {
    var layout = SessionGridLayout()
    layout.append(a)
    layout.append(b)
    arrange(&layout)
    return GridReport(drawn: DrawnPanes(layout: layout, isScrolling: isScrolling), atNanos: 10 * Self.second)
  }

  private func screen(
    report: GridReport?, projects: [UUID: String]? = nil, isWindowOnScreen: Bool = true, appIsFrontmost: Bool = true,
    at seconds: UInt64 = 11
  ) -> PanesOnScreen {
    PanesOnScreen.now(
      projectIDs: projects ?? [a: shown, b: shown], shownProjectID: shown, report: report,
      isWindowOnScreen: isWindowOnScreen, appIsFrontmost: appIsFrontmost, nowNanos: seconds * Self.second)
  }

  // MARK: On screen

  /// ⟲ On screen: CommandOS in front, its window on screen, the pane's project shown, and the grid draws it.
  /// Each case Chase named takes it off screen: another project, behind a maximized pane (or Single mode), the
  /// window hidden, minimized or covered, CommandOS not in front — and a scrolling grid, a stale report or none.
  func testOnScreenIsTheDrawnPaneOfTheShownProjectInTheFrontWindow() {
    XCTAssertTrue(screen(report: report()).showsAny(of: [a]))
    XCTAssertFalse(screen(report: report(), projects: [a: other, b: shown]).showsAny(of: [a]), "another project")
    let maximized = report { layout in
      layout.focus(b)
      layout.toggleMaximize()
    }
    XCTAssertFalse(screen(report: maximized).showsAny(of: [a]), "behind a maximized pane")
    XCTAssertTrue(screen(report: maximized).showsAny(of: [b]), "the maximized pane itself")
    let single = report { layout in
      layout.focus(b)
      layout.mode = .single
    }
    XCTAssertFalse(screen(report: single).showsAny(of: [a]), "behind the Single layout")
    XCTAssertFalse(screen(report: report(), isWindowOnScreen: false).showsAny(of: [a]), "window hidden, minimized or covered")
    XCTAssertFalse(screen(report: report(), appIsFrontmost: false).showsAny(of: [a]), "CommandOS not in front")
    XCTAssertFalse(screen(report: report(isScrolling: true)).showsAny(of: [a]), "a scrolling grid")
    XCTAssertFalse(screen(report: report(), at: 13).showsAny(of: [a]), "a report the grid stopped sending")
    XCTAssertFalse(screen(report: nil).showsAny(of: [a]), "no grid at all")
    XCTAssertFalse(PanesOnScreen.nothingVisible.showsAny(of: [a, b]))
  }

  /// ⟲ A cell is on screen when any of its panes is: the fresh session sits in its predecessor's cell, and the
  /// grid's last report may name either.
  func testACellIsOnScreenWhenAnyOfItsPanesIs() {
    let only = PanesOnScreen(visible: [a])
    XCTAssertTrue(only.showsAny(of: [b, a]))
    XCTAssertFalse(only.showsAny(of: [b]))
    XCTAssertFalse(only.showsAny(of: []))
  }

  // MARK: Rotated

  /// ⟲ "Rotated" goes whenever the pane is off screen — also while CommandOS is in front — and never while on it.
  func testRotatedGoesOnlyWhileThePaneIsOffScreen() throws {
    let notice = try XCTUnwrap(RotationNotices.done(agentName: "claude·personal·opus", isOnScreen: false))
    XCTAssertEqual(notice.title, "Rotated — claude·personal·opus")
    XCTAssertEqual(notice.body, "A fresh session took over from the handoff.")
    XCTAssertNil(RotationNotices.done(agentName: "claude·personal·opus", isOnScreen: true))
  }

  // MARK: Pending

  private func banner(_ text: String) -> PaneAutomationBanner {
    PaneAutomationBanner(
      source: .rotation, text: text, detail: PaneAutomationBannerDetail(.rotation(.dueAtNextPause, reason: .context)))
  }

  private let due = RotationStatus(phase: .pending, reason: .context, wait: .notice(until: Date(timeIntervalSince1970: 0)))
  private let dueText = "Context 72% — a fresh session takes over at the next pause (not before 3:12 PM)."

  /// ⟲ A rotation that becomes pending while its pane is off screen sends one notice: the pane's own banner.
  func testAPendingRotationOffScreenSendsThePanesBanner() throws {
    var notices = RotationPendingNotices()
    let notice = try XCTUnwrap(
      notices.notice(
        for: due, banner: banner(dueText), generation: generation, agentName: "claude·personal·opus", isOnScreen: false,
        isFailovers: false, now: clock.next()))
    XCTAssertEqual(notice.title, "Rotation pending — claude·personal·opus")
    XCTAssertEqual(notice.body, dueText)
  }

  /// ⟲ Once per generation and reason, decided at its first status: on screen then, it never comes later; a
  /// reading that drops away and comes back tells nothing again; a new reason (the context turned full) is news;
  /// the next generation starts over.
  func testOncePerGenerationAndReason() {
    var notices = RotationPendingNotices()
    func ask(_ status: RotationStatus, onScreen: Bool, generation: Generation = .first) -> RotationNotices.Notice? {
      notices.notice(
        for: status, banner: banner("text"), generation: generation, agentName: "x", isOnScreen: onScreen, isFailovers: false, now: clock.next())
    }
    XCTAssertNil(ask(due, onScreen: true), "on screen: the banner says it")
    XCTAssertNil(ask(due, onScreen: false), "seen when it became pending")
    XCTAssertNil(ask(RotationStatus(phase: .nominal), onScreen: false))
    XCTAssertNil(ask(due, onScreen: false), "the same rotation again after the reading dropped away")
    let safePoint = RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .notAtPrompt("x"))
    XCTAssertNil(ask(safePoint, onScreen: false), "its safe point is the same rotation")
    let full = RotationStatus(phase: .pending, reason: .contextFull, isForced: true, wait: .askFirst, isContextFull: true)
    XCTAssertNotNil(ask(full, onScreen: false), "a full context is news")
    XCTAssertNotNil(ask(due, onScreen: false, generation: try! Generation.first.next()), "the next generation")
  }

  /// ⟲ Never: the owner's own Rotate Now or Rotate To, a move failover notifies itself, a hold that shows only the
  /// badge (no banner), a status that is not pending, or a banner of another source.
  func testWhatNeverNotifies() {
    var notices = RotationPendingNotices()
    func ask(_ status: RotationStatus, banner: PaneAutomationBanner?, failovers: Bool = false) -> RotationNotices.Notice? {
      notices.notice(for: status, banner: banner, generation: generation, agentName: "x", isOnScreen: false, isFailovers: failovers, now: clock.next())
    }
    XCTAssertNil(ask(RotationStatus(phase: .awaitingSafePoint, reason: .owner), banner: banner("Rotating when the agent pauses.")))
    XCTAssertNil(ask(RotationStatus(phase: .pending, reason: .usageNear), banner: banner("near"), failovers: true))
    XCTAssertNil(ask(RotationStatus(phase: .pending, reason: .tokens, wait: .heldByOwner), banner: nil), "a badge only")
    XCTAssertNil(ask(RotationStatus(phase: .requestingHandoff, reason: .budget), banner: banner("Writing a handoff…")))
    XCTAssertNil(
      ask(
        RotationStatus(phase: .pending, reason: .compaction),
        banner: PaneAutomationBanner(
          source: .limit, text: "This account hit its usage limit.", detail: PaneAutomationBannerDetail(.lastTurnFailed))))
    XCTAssertNotNil(ask(RotationStatus(phase: .pending, reason: .compaction), banner: banner("compacted")), "the control")
  }

  /// ⟲ The App's banner drives the words: a due rotation's banner, as the pane shows it.
  func testTheNoticeCarriesTheBannerTheDisplayDraws() throws {
    let status = RotationStatus(phase: .pending, reason: .context, wait: .notice(until: Date(timeIntervalSince1970: 0)))
    let shown = try XCTUnwrap(
      RotationBanners.display(status, facts: RotationBannerFacts(percent: 72, mode: .automatic)) { _ in "3:12 PM" }.banner)
    var notices = RotationPendingNotices()
    let notice = try XCTUnwrap(
      notices.notice(for: status, banner: shown, generation: generation, agentName: "x", isOnScreen: false, isFailovers: false, now: clock.next()))
    XCTAssertEqual(notice.body, shown.text)
    XCTAssertTrue(notice.body.hasPrefix("Context 72% — a fresh session takes over at the next pause (not before 3:12 PM)."))
  }

  // MARK: review-rq SHOULD-2, L4, L5

  /// ⟲ A second real pending in the same generation — after the episode closed on a live reading (the owner's
  /// `/compact`, say) — is news again; within one episode it is not.
  func testARotationAfterAClosedEpisodeIsNewsAgain() {
    var notices = RotationPendingNotices()
    func ask(closed: Int) -> RotationNotices.Notice? {
      let status = RotationStatus(
        phase: .pending, reason: .context, wait: .notice(until: Date(timeIntervalSince1970: 0)), closedEpisodes: closed)
      return notices.notice(
        for: status, banner: banner("due"), generation: generation, agentName: "x", isOnScreen: false, isFailovers: false, now: clock.next())
    }
    XCTAssertNotNil(ask(closed: 0))
    XCTAssertNil(ask(closed: 0), "the same episode")
    XCTAssertNotNil(ask(closed: 1), "the episode closed on a live reading, and a new one is pending")
    XCTAssertNil(ask(closed: 1))
  }

  /// ⟲ A session whose rotation is off — Rotation Off, "Don't Rotate This Session" — sends no "Rotation pending":
  /// its full-context banner still shows, but nothing is pending.
  func testNoPendingNoticeWhileRotationIsOff() {
    var notices = RotationPendingNotices()
    let off = RotationStatus(phase: .pending, reason: .contextFull, isForced: true, wait: .rotationOff, isContextFull: true)
    XCTAssertNil(
      notices.notice(for: off, banner: banner("Context is full."), generation: generation, agentName: "x", isOnScreen: false, isFailovers: false, now: clock.next()))
  }

  /// ⟲ One notification id per agent: "Rotated" or a failure replaces that agent's "Rotation pending".
  func testOneNotificationIDPerAgent() {
    XCTAssertEqual(RotationNotices.identifier(agent: "A1"), RotationNotices.identifier(agent: "A1"))
    XCTAssertNotEqual(RotationNotices.identifier(agent: "A1"), RotationNotices.identifier(agent: "A2"))
    XCTAssertEqual(RotationNotices.identifier(agent: "A1"), "rotation-A1")
  }

  // MARK: review-rq delta L4, L5

  /// ⟲ At most one "Rotation pending" per agent per minute: a re-notify after a live dip waits out the cooldown, and
  /// goes at the first status after it while still pending and off screen; seen meanwhile, it counts as told.
  func testAReNotifyWaitsOutTheCooldown() {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func status(closed: Int) -> RotationStatus {
      RotationStatus(phase: .pending, reason: .context, wait: .notice(until: t0), closedEpisodes: closed)
    }
    var notices = RotationPendingNotices()
    func ask(_ closed: Int, at seconds: TimeInterval, onScreen: Bool = false) -> RotationNotices.Notice? {
      notices.notice(
        for: status(closed: closed), banner: banner("due"), generation: generation, agentName: "x", isOnScreen: onScreen,
        isFailovers: false, now: t0.addingTimeInterval(seconds))
    }
    XCTAssertNotNil(ask(0, at: 0))
    XCTAssertNil(ask(1, at: 10), "the reading dipped and came back within the minute")
    XCTAssertNil(ask(1, at: 59))
    XCTAssertNotNil(ask(1, at: 61), "still pending and off screen after the cooldown")
    XCTAssertNil(ask(1, at: 200), "told once")
    XCTAssertNil(ask(2, at: 210, onScreen: true), "seen during the cooldown")
    XCTAssertNil(ask(2, at: 400), "counted as told")
  }

  /// ⟲ "Rotated" carries what the fresh session did not keep.
  func testRotatedSaysWhatDidNotCarryOver() throws {
    let note = "Bypass permissions didn't carry over to the other account: the fresh session started in your default permission mode."
    let notice = try XCTUnwrap(RotationNotices.done(agentName: "x", isOnScreen: false, note: note))
    XCTAssertEqual(notice.body, "A fresh session took over from the handoff. \(note)")
  }
}

/// Each call an hour after the last.
final class HourClock: @unchecked Sendable {
  private var hours = 0.0
  func next() -> Date {
    hours += 1
    return Date(timeIntervalSince1970: 1_700_000_000 + hours * 3600)
  }
}
