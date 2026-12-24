import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
@testable import SessionRotation
import XCTest
@testable import OrchestrationCore

/// review-f3 must-fixes in OrchestrationCore, from its probes (each revert-checked).
final class ReviewF3FixTests: XCTestCase {
  private let automatic = RotationBannerFacts(percent: 100, mode: .automatic)

  private func display(_ status: RotationStatus, _ facts: RotationBannerFacts? = nil) -> RotationPaneDisplay {
    RotationBanners.display(status, facts: facts ?? automatic) { _ in "3:12 PM" }
  }

  // MARK: M1

  /// ⟲ A won cutover whose adopt was refused keeps the predecessor locked: the pane says why and to
  /// restart, and its lock banner says the lock lasts until then.
  func testAutomationOffAfterARefusedAdoptIsShown() throws {
    let reason = "The fresh session couldn't take this session's place (x) — restart Corc to finish the handoff."
    let status = RotationStatus(phase: .nominal, automationOff: reason)

    let banner = try XCTUnwrap(display(status).banner, "nothing on the pane says why its input stays locked")
    XCTAssertEqual(banner.text, reason)
    XCTAssertEqual(banner.tone, .problem)
    let lock = try XCTUnwrap(RotationBanners.lockBanner(status, isInputLocked: true))
    XCTAssertEqual(lock.source, .inputLock)
    XCTAssertTrue(lock.text.contains("Restart Corc"))
    XCTAssertNil(RotationBanners.lockBanner(status, isInputLocked: false))
  }

  /// ⟲ RotationBanners picks its branch by the words "restart Corc" in the reason, and SessionRotation
  /// writes those reasons. The REAL producer text must take the restart branch (shown as written), so
  /// rewording a producer fails here.
  func testTheCoordinatorsRealRestartReasonsTakeTheRestartBranch() throws {
    for reason in [RotationCoordinator.lostTrackReason, RotationCoordinator.notAdoptedReason("x")] {
      let banner = try XCTUnwrap(display(RotationStatus(phase: .nominal, automationOff: reason)).banner, reason)
      XCTAssertEqual(banner.text, reason, "the restart branch shows the reason as written")
    }
  }

  func testAnotherReasonForAutomationOffIsShownAndAnEmptyJournalIsNot() {
    let journal = display(RotationStatus(phase: .nominal, automationOff: "The journal was changed outside Corc."))
    XCTAssertEqual(journal.banner?.text, "Rotation is off for this session: The journal was changed outside Corc.")
    XCTAssertEqual(display(RotationStatus(phase: .nominal, automationOff: RotationBanners.noHistoryYet)), .none)
    XCTAssertNil(RotationBanners.lockBanner(RotationStatus(phase: .nominal, automationOff: RotationBanners.noHistoryYet), isInputLocked: true))
  }

  // MARK: M2

  /// ⟲ A held context-full rotation in Automatic never says it is starting; it offers Start Fresh
  /// Session and says why it is held.
  func testAHeldContextFullOffersStartFresh() {
    let holds: [(RotationWait, RotationRollback?)] = [
      (.stoppedByYourInput, .youTyped), (.hourlyLimit, nil), (.largeHandoff, nil), (.heldByOwner, nil),
    ]
    for (wait, rollback) in holds {
      let status = RotationStatus(
        phase: .pending, reason: .contextFull, isForced: true, wait: wait, isContextFull: true, lastRollback: rollback)
      let banner = display(status).banner
      XCTAssertTrue((banner?.buttons.map(\.action) ?? []).contains(.startFreshSession), "\(wait): \(banner?.text ?? "none")")
      XCTAssertNotEqual(banner?.text, RotationBanners.builtFromTranscript, "\(wait) claims it is starting")
      XCTAssertTrue(banner?.text.hasSuffix(wait.description) == true, "\(wait): \(banner?.text ?? "none")")
    }
  }

  /// ⟲ Q115 (Chase, 2026-10-12): a full context always asks, on every setting — a pending one never says it is
  /// starting, whatever its wait; only the safe point after Start Fresh Session does.
  func testAPendingContextFullAsksOnEverySetting() {
    for mode in SessionRotation.RotationMode.allCases {
      for wait in [RotationWait?.none, .notice(until: Date()), .askFirst, .rotationOff] {
        let status = RotationStatus(phase: .pending, reason: .contextFull, isForced: true, wait: wait, isContextFull: true)
        let banner = display(status, RotationBannerFacts(percent: 100, mode: mode)).banner
        XCTAssertEqual(banner?.text, RotationBanners.contextFullAsk, "\(mode) \(String(describing: wait))")
        XCTAssertEqual(banner?.buttons.map(\.action), [.startFreshSession], "\(mode) \(String(describing: wait))")
      }
      let started = RotationStatus(phase: .awaitingSafePoint, reason: .contextFull, isForced: true, isContextFull: true)
      XCTAssertEqual(display(started, RotationBannerFacts(percent: 100, mode: mode)).banner?.text, RotationBanners.builtFromTranscript)
    }
  }

  // MARK: P4, P5

  /// ⟲ The status-line chain (Claude's sh → helper exec → the user's command) is no background process.
  func testAStatusLineRunIsNotABackgroundProcess() {
    let second: UInt64 = 1_000_000
    let snapshot = [
      ProcessSnapshotEntry(pid: 10, parent: 1, startMicroseconds: 0, name: "node"),
      ProcessSnapshotEntry(pid: 11, parent: 10, startMicroseconds: 1 * second, name: "node"),
      ProcessSnapshotEntry(pid: 20, parent: 10, startMicroseconds: 300 * second, name: "sh"),
      ProcessSnapshotEntry(pid: 21, parent: 20, startMicroseconds: 300 * second, name: "node"),
      ProcessSnapshotEntry(pid: 30, parent: 10, startMicroseconds: 400 * second, name: "zsh"),
    ]
    // Inside a turn: the sh chain is never work, and the Bash tool's zsh is (lane-mark6 item 1).
    let turns = AgentTurnWindows([AgentTurnWindows.Window(start: Date(timeIntervalSince1970: 200), end: nil)])
    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 10, turns: turns).map(\.pid), [30])
  }

  /// ⟲ B9: an empty read made before the first write never replaces a loaded lineage.
  func testAnOlderEmptyLoadNeverReplacesALoadedOne() async throws {
    let store = LineageStore(journal: InMemoryEventJournal())
    let start = GenerationStart(generation: .first, reason: .launch, account: .claudePersonal, model: "opus", conversation: nil)
    let loaded = try await store.append([LineageEvent(at: Date(), change: .generationStarted(start))], onto: .empty, commandID: UUID())

    XCTAssertFalse(LineageCache.keeps(.empty, over: .loaded(loaded)))
    XCTAssertTrue(LineageCache.keeps(.empty, over: nil))
  }
}
