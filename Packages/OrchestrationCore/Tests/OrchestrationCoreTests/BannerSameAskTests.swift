import AgentSignalsCore
import Foundation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// Step 6 A0 fix round (review-a0 MUST-1, LOW-1): which re-publish is the same ask. The board keeps a slot's
/// occurrence while the banner in it stays the same ask (`PaneAutomationBannerKind.isSameAsk`), so a Later or an
/// answer in Corc's bubble holds on it — and the slot takes the next occurrence once it asks something new.
final class BannerSameAskTests: XCTestCase {
  private typealias C = BannerCatalog
  private let pane = UUID()
  private let now = BannerCatalog.t0

  private func banner(_ status: RotationStatus) throws -> PaneAutomationBanner {
    try XCTUnwrap(RotationBanners.display(status, facts: C.facts(), time: C.clock).banner)
  }

  private func occurrence(_ board: PaneAutomationBoardState, _ source: PaneAutomationSource = .rotation) -> Int? {
    board.entries(for: pane, at: now).first { $0.banner.source == source }?.occurrence
  }

  /// What the coordinator publishes around a rollback (`RotationCoordinator.makeStatus`, as review-a0's coordinator
  /// probe saw it): the rollback's own status with no reason (neither a run nor a wait), the next observation's with
  /// the plan's reason, and no reason again once the episode closes on a live reading.
  private static let rollbackSequences: [(name: String, statuses: [RotationStatus])] = {
    let typed: [(String, RotationRollback)] = [("youTyped", .youTyped), ("draft", .unsentDraft), ("enter", .unseenEnter)]
    return typed.map { name, rollback in
      (
        name,
        [
          RotationStatus(phase: .rolledBack, lastRollback: rollback),
          RotationStatus(phase: .pending, reason: .context, wait: .stoppedByYourInput, lastRollback: rollback),
          RotationStatus(phase: .nominal, lastRollback: rollback),
        ]
      )
    } + [
      (
        "secondFailure",
        [
          RotationStatus(phase: .rolledBack, lastRollback: .noHandoff),
          RotationStatus(phase: .pending, reason: .context, wait: .pausedAfterFailures, lastRollback: .noHandoff),
          RotationStatus(phase: .nominal, lastRollback: .noHandoff),
        ]
      ),
      (
        "contextFull",
        [
          RotationStatus(phase: .rolledBack, lastRollback: .contextFull),
          RotationStatus(
            phase: .pending, reason: .contextFull, wait: .askFirst, isContextFull: true, lastRollback: .contextFull),
          RotationStatus(phase: .nominal, isContextFull: true, lastRollback: .contextFull),
        ]
      ),
    ]
  }()

  /// ⟲ F1: a rollback's status carries no reason and the next observation's does; the words and buttons stay. The
  /// same ask each way — also back, when the episode closes and leaves the banner at no reason.
  func testTheReasonARollbackDropsKeepsTheOccurrence() throws {
    for (name, statuses) in Self.rollbackSequences {
      let banners = try statuses.map(banner)
      XCTAssertEqual(Set(banners.map(\.text)).count, 1, "\(name): one ask's words")
      XCTAssertEqual(Set(banners.map { $0.buttons.map(\.title) }).count, 1, "\(name): one ask's buttons")
      XCTAssertNotEqual(banners[0].detail.kind, banners[1].detail.kind, "\(name): only the reason differs")
      var board = PaneAutomationBoardState()
      for shown in banners { board.publish(shown, pane: pane) }

      XCTAssertEqual(occurrence(board), 1, name)
    }
  }

  /// ⟲ F1: on a state whose words name the reason, a new reason is a new ask — "Context 72%" is not "This session
  /// has run for a long time".
  func testANewReasonOnAStateThatNamesItIsANewAsk() throws {
    let states: [(String, (RotationReason) -> RotationStatus)] = [
      ("due", { RotationStatus(phase: .pending, reason: $0) }),
      ("rotatingAtNextPause", { RotationStatus(phase: .pending, reason: $0, isForced: true) }),
      ("askFirst", { RotationStatus(phase: .pending, reason: $0, wait: .askFirst) }),
    ]
    for (name, status) in states {
      let context = try banner(status(.context))
      let budget = try banner(status(.budget))
      XCTAssertNotEqual(context.text, budget.text, name)
      var board = PaneAutomationBoardState()
      board.publish(context, pane: pane)
      board.publish(budget, pane: pane)

      XCTAssertEqual(occurrence(board), 2, name)
    }
  }

  /// ⟲ F1: the states whose reason counts are the ones whose words name it — found from the words, not listed: every
  /// catalog rotation banner is shown again with each reason. A state whose words, buttons or tone change with the
  /// reason alone must count it; a state that counts it must have words that change with it. Where the banner stands
  /// (before the limit banner, for a limit's own move) is no part of the ask.
  func testOnlyTheStatesWhoseWordsNameTheReasonCountIt() throws {
    var seen: [(state: RotationBannerState, isNamed: Bool)] = []
    for entry in C.rotation {
      guard let (status, facts) = entry.rotation else { continue }
      XCTAssertEqual(Self.status(status, reason: status.reason), status, "\(entry.name): the copy keeps every field")
      var asks: [(state: RotationBannerState, asks: Set<String>)] = []
      for reason in RotationReason.allCases + [nil] {
        let shown = RotationBanners.display(Self.status(status, reason: reason), facts: facts, time: C.clock).banner
        guard let shown, case .rotation(let state, _) = shown.detail.kind else { continue }
        let ask = "\(shown.tone) \(shown.buttons.map(\.title)) \(shown.text)"
        if let index = asks.firstIndex(where: { $0.state == state }) {
          asks[index].asks.insert(ask)
        } else {
          asks.append((state, [ask]))
        }
      }
      for (state, stateAsks) in asks {
        if let index = seen.firstIndex(where: { $0.state == state }) {
          seen[index].isNamed = seen[index].isNamed || stateAsks.count > 1
        } else {
          seen.append((state, stateAsks.count > 1))
        }
      }
    }
    XCTAssertGreaterThan(seen.count, 30)
    for (state, isNamed) in seen {
      XCTAssertEqual(state.wordsNameTheReason, isNamed, "\(state)")
    }
  }

  /// `status` with another reason, all else kept.
  private static func status(_ status: RotationStatus, reason: RotationReason?) -> RotationStatus {
    RotationStatus(
      phase: status.phase, reason: reason, isForced: status.isForced, wait: status.wait, isContextFull: status.isContextFull,
      isLimitBlocked: status.isLimitBlocked, lastRollback: status.lastRollback, automationOff: status.automationOff,
      handoffFile: status.handoffFile, adoptWarning: status.adoptWarning, launchNote: status.launchNote,
      closedEpisodes: status.closedEpisodes, isGoalCompacting: status.isGoalCompacting, isWaitingAfterPlanMode: status.isWaitingAfterPlanMode, isWaitingForOwner: status.isWaitingForOwner,
      stoppedNote: status.stoppedNote, runWait: status.runWait, continueHeldBy: status.continueHeldBy)
  }

  // MARK: The actions (F3)

  /// ⟲ F3 (review-a0 LOW-1): a banner's actions come with its ask. Any two catalog banners of one source that are the
  /// same ask offer the same actions — Show Handoff aside: it opens the saved handoff, a look and no answer, and
  /// comes with the saved file, not with the ask.
  func testTheSameAskOffersTheSameActions() {
    let shown = C.all.compactMap(\.banner)
    func actions(_ banner: PaneAutomationBanner) -> [AutomationBannerAction] {
      banner.buttons.map(\.action).filter { $0 != .showHandoff }
    }
    for first in shown {
      for second in shown where first.source == second.source && first.detail.kind.isSameAsk(as: second.detail.kind) {
        XCTAssertEqual(actions(first), actions(second), "\(first.text) | \(second.text)")
      }
    }
  }

  /// ⟲ F3: git's index lock joining the processes takes Rotate Anyway away: a new ask.
  func testANewActionSetIsANewAsk() throws {
    var board = PaneAutomationBoardState()
    let wait = { (operations: [ProtectedOperation]) in
      RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .backgroundProcesses(operations))
    }
    board.publish(try banner(wait([C.npm])), pane: pane)
    board.publish(try banner(wait([C.npm, C.node])), pane: pane)
    XCTAssertEqual(occurrence(board), 1, "another process is a number")
    board.publish(try banner(wait([C.npm, C.lockFile])), pane: pane)
    XCTAssertEqual(occurrence(board), 2, "no Rotate Anyway with git busy")
  }
}
