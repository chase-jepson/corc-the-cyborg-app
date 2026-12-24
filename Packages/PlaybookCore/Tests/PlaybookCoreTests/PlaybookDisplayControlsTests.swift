import PlaybookCore
import XCTest

/// Plan §3.9, §3.11, D9, D11, D12, A15 — PB4 issue 2: which of the detail pane's controls show, and
/// which are usable. An Invalid, Missing or Codex-off playbook never runs; a read-only copy's rows have
/// every control off; an unreadable `state.json` blocks everything until it is moved aside.
final class PlaybookDisplayControlsTests: XCTestCase {
  private let weekly = PlaybookSchedule.weekly(.mon, TimeOfDay(hour: 8, minute: 0))

  private func controls(
    _ chip: PlaybookChip, mode: PlaybookMode, isQueued: Bool = false, schedule: PlaybookSchedule? = nil,
    block: PlaybookControlBlock? = nil, hold: PlaybookScheduleHold? = nil
  ) -> PlaybookControlState {
    PlaybookControlState(
      chip: chip, mode: mode, isQueued: isQueued, schedule: schedule ?? weekly, block: block, scheduleHold: hold)
  }

  /// ⟲ A new playbook is Off: Run Now and Turn On work, Pause does not.
  func testAnOffPlaybookCanRunNowAndTurnOn() {
    let state = controls(.off, mode: .off)
    XCTAssertEqual(state.run, .init(.runNow, isEnabled: true))
    XCTAssertEqual(state.pause, .init(.pause, isEnabled: false))
    XCTAssertEqual(state.power, .init(.turnOn, isEnabled: true))
    XCTAssertNil(state.approve)
    XCTAssertNil(state.blockReason)
  }

  func testAnOnPlaybookCanPauseAndTurnOff() {
    let state = controls(.on, mode: .on)
    XCTAssertEqual(state.pause, .init(.pause, isEnabled: true))
    XCTAssertEqual(state.power, .init(.turnOff, isEnabled: true))
  }

  /// ⟲ Paused, whatever paused it, offers Resume (D9).
  func testAPausedPlaybookOffersResume() {
    for reason in [PauseReason.byOwner, .failures, .fenceBreach] {
      let state = controls(.paused(reason), mode: .paused(reason))
      XCTAssertEqual(state.pause, .init(.resume, isEnabled: true), "\(reason)")
      XCTAssertEqual(state.power, .init(.turnOff, isEnabled: true), "\(reason)")
    }
  }

  /// ⟲ Needs review offers Approve Changes (D9).
  func testNeedsReviewOffersApprove() {
    let state = controls(.needsReview, mode: .needsReview)
    XCTAssertEqual(state.approve, .init(.approveChanges, isEnabled: true))
    XCTAssertEqual(state.pause, .init(.pause, isEnabled: false))
    XCTAssertEqual(state.power, .init(.turnOff, isEnabled: true))
  }

  /// ⟲ A running or queued playbook offers Stop instead of Run Now (PB3 #2: Stop drops a queued run).
  func testRunningOrQueuedOffersStop() {
    XCTAssertEqual(controls(.running, mode: .on).run, .init(.stop, isEnabled: true))
    XCTAssertEqual(controls(.off, mode: .off, isQueued: true).run, .init(.stop, isEnabled: true))
  }

  /// ⟲ §3.9: an Invalid, Missing or Codex-off playbook never runs, not even with Run Now, and cannot
  /// be turned on; one that is On can still be turned off.
  func testAPlaybookThatCannotRunHasRunNowAndTurnOnOff() {
    let cases: [(PlaybookChip, String)] = [
      (.invalid, "An invalid playbook never runs. Fix its PLAYBOOK.md first."),
      (.missing, "Its folder is gone, so it cannot run."),
      (.codexOff, "Codex playbooks are off: Corc runs only Claude playbooks for now."),
    ]
    for (chip, reason) in cases {
      let off = controls(chip, mode: .off)
      XCTAssertEqual(off.run, .init(.runNow, isEnabled: false), "\(chip)")
      XCTAssertEqual(off.power, .init(.turnOn, isEnabled: false), "\(chip)")
      XCTAssertEqual(off.blockReason, reason, "\(chip)")
      let on = controls(chip, mode: .on)
      XCTAssertEqual(on.power, .init(.turnOff, isEnabled: true), "\(chip)")
      let paused = controls(chip, mode: .paused(.byOwner))
      XCTAssertEqual(paused.pause, .init(.resume, isEnabled: false), "\(chip)")
      let review = controls(chip, mode: .needsReview)
      XCTAssertEqual(review.approve, .init(.approveChanges, isEnabled: false), "\(chip)")
    }
  }

  /// A manual playbook has no schedule to turn on; Run Now still works.
  func testAManualPlaybookCannotTurnOn() {
    let state = controls(.off, mode: .off, schedule: .manual)
    XCTAssertEqual(state.run, .init(.runNow, isEnabled: true))
    XCTAssertEqual(state.power, .init(.turnOn, isEnabled: false))
    XCTAssertEqual(state.powerHelp, "Its schedule is manual: it runs only when you choose Run Now.")
  }

  /// ⟲ §3.1: a copy of a listed repository is listed read-only: every control is off, Stop included.
  func testAReadOnlyCopyHasEveryControlOff() {
    for (chip, mode) in [(PlaybookChip.on, PlaybookMode.on), (.running, .on), (.needsReview, .needsReview), (.off, .off)] {
      let state = controls(chip, mode: mode, block: .readOnlyCopy)
      XCTAssertFalse(state.run.isEnabled, "\(chip)")
      XCTAssertFalse(state.pause.isEnabled, "\(chip)")
      XCTAssertFalse(state.power.isEnabled, "\(chip)")
      XCTAssertFalse(state.approve?.isEnabled ?? false, "\(chip)")
      XCTAssertEqual(state.blockReason, "This folder is a copy of a repository listed above. Use the playbook there.")
    }
  }

  /// ⟲ A15: an unreadable `state.json` blocks every control until Move Aside and Start Fresh.
  func testUnreadableStateBlocksEveryControl() {
    for (chip, mode) in [(PlaybookChip.on, PlaybookMode.on), (.running, .on), (.off, .off)] {
      let state = controls(chip, mode: mode, block: .stateUnreadable)
      XCTAssertFalse(state.run.isEnabled, "\(chip)")
      XCTAssertFalse(state.pause.isEnabled, "\(chip)")
      XCTAssertFalse(state.power.isEnabled, "\(chip)")
      XCTAssertEqual(state.blockReason, "Playbook state can't be read. Move it aside first.")
    }
  }

  /// ⟲ §3.3 step 5: a project outside Git cannot run, and so cannot be turned on; Turn Off still works.
  func testAProjectOutsideGitCannotRun() {
    let off = controls(.off, mode: .off, block: .notInGitRepository)
    XCTAssertFalse(off.run.isEnabled)
    XCTAssertFalse(off.power.isEnabled)
    XCTAssertEqual(off.blockReason, "This project is not in a Git repository, so its playbooks cannot run.")
    XCTAssertEqual(controls(.on, mode: .on, block: .notInGitRepository).power, .init(.turnOff, isEnabled: true))
  }

  /// ⟲ A run in flight puts Running first on the chip; a file that went invalid or missing meanwhile
  /// (no schedule to read) still never runs again: Stop works, Turn On / Resume / Approve do not.
  func testARunningPlaybookWhoseFileBrokeCannotRunAgain() {
    let off = PlaybookControlState(
      chip: .running, mode: .off, isQueued: false, schedule: nil, block: nil, scheduleHold: nil)
    XCTAssertEqual(off.run, .init(.stop, isEnabled: true))
    XCTAssertEqual(off.power, .init(.turnOn, isEnabled: false))
    XCTAssertEqual(off.blockReason, "Its PLAYBOOK.md is invalid or gone, so it cannot run.")
    let paused = PlaybookControlState(
      chip: .running, mode: .paused(.byOwner), isQueued: false, schedule: nil, block: nil, scheduleHold: nil)
    XCTAssertEqual(paused.pause, .init(.resume, isEnabled: false))
    let review = PlaybookControlState(
      chip: .running, mode: .needsReview, isQueued: false, schedule: nil, block: nil, scheduleHold: nil)
    XCTAssertEqual(review.approve, .init(.approveChanges, isEnabled: false))
  }

  /// ⟲ lane-nits N1: a repository CommandOS can't copy (bare, a submodule) cannot run, and so cannot be
  /// turned on; Pause and Turn Off still work. The reason never says the folder can't be read.
  func testARepositoryCommandOSCantCopyCannotRun() {
    let off = controls(.off, mode: .off, block: .unsupportedRepository)
    XCTAssertFalse(off.run.isEnabled)
    XCTAssertFalse(off.power.isEnabled)
    XCTAssertEqual(off.blockReason, "Corc can't copy this repository, so its playbooks cannot run.")
    let on = controls(.on, mode: .on, block: .unsupportedRepository)
    XCTAssertEqual(on.power, .init(.turnOff, isEnabled: true))
    XCTAssertEqual(on.pause, .init(.pause, isEnabled: true))
  }

  /// The project's playbooks folder can't be read: no run, no Turn On.
  func testAnUnreadableFolderCannotRun() {
    let state = controls(.off, mode: .off, block: .folderUnreadable)
    XCTAssertFalse(state.run.isEnabled)
    XCTAssertFalse(state.power.isEnabled)
    XCTAssertEqual(state.blockReason, "The project's playbooks folder can't be read.")
  }

  // MARK: Before the first run

  /// ⟲ QA4 LOW-4: before the first run, the Runs section says only what can start one. A playbook
  /// that can't run (a submodule, a project outside Git, Invalid …) never says "Run Now starts one".
  func testTheNoRunsLineNeverOffersWhatCannotRun() {
    for block in [PlaybookControlBlock.unsupportedRepository, .notInGitRepository, .folderUnreadable, .stateUnreadable,
      .readOnlyCopy]
    {
      XCTAssertEqual(controls(.off, mode: .off, block: block).noRunsLine, "No runs yet.", "\(block)")
      XCTAssertEqual(controls(.on, mode: .on, block: block).noRunsLine, "No runs yet.", "\(block)")
    }
    for chip in [PlaybookChip.invalid, .missing, .codexOff] {
      XCTAssertEqual(controls(chip, mode: .off).noRunsLine, "No runs yet.", "\(chip)")
    }
  }

  /// ⟲ QA4 LOW-4: a playbook that can run says how: Run Now, and its schedule where it has one that
  /// runs or will once it is On.
  func testTheNoRunsLineSaysWhatStartsARun() {
    XCTAssertEqual(
      controls(.off, mode: .off).noRunsLine,
      "No runs yet. Run Now starts one; once the playbook is On, its schedule does too.")
    XCTAssertEqual(controls(.on, mode: .on).noRunsLine, "No runs yet. Run Now starts one, or its schedule will.")
    XCTAssertEqual(
      controls(.off, mode: .off, schedule: .manual).noRunsLine, "No runs yet. Run Now starts one; its schedule is manual.")
    XCTAssertEqual(controls(.paused(.byOwner), mode: .paused(.byOwner)).noRunsLine, "No runs yet. Run Now starts one.")
    XCTAssertEqual(controls(.needsReview, mode: .needsReview).noRunsLine, "No runs yet. Run Now starts one.")
  }

  /// ⟲ The schedule is never promised while it starts nothing: under Pause All Schedules no scheduled
  /// run starts, and with usage off each one is recorded Skipped. Pause All is said first. A manual
  /// schedule, a paused playbook and one in Needs review say what they said before.
  func testTheNoRunsLineSaysWhatHoldsTheSchedule() {
    XCTAssertEqual(
      controls(.on, mode: .on, hold: .pauseAll).noRunsLine,
      "No runs yet. Run Now starts one; Pause All Schedules is on, so its schedule starts none.")
    XCTAssertEqual(
      controls(.on, mode: .on, hold: .usageOff).noRunsLine,
      "No runs yet. Run Now starts one; its scheduled runs skip while usage is off.")
    // review-nits2 LOW: an Off playbook is never scheduled, so its line speaks of once it is On.
    XCTAssertEqual(
      controls(.off, mode: .off, hold: .pauseAll).noRunsLine,
      "No runs yet. Run Now starts one; once the playbook is On, its schedule starts none while Pause All "
        + "Schedules is on.")
    XCTAssertEqual(
      controls(.off, mode: .off, hold: .usageOff).noRunsLine,
      "No runs yet. Run Now starts one; once the playbook is On, its scheduled runs skip while usage is off.")
    for mode in [PlaybookMode.on, .off] {
      let chip: PlaybookChip = mode == .on ? .on : .off
      XCTAssertEqual(
        controls(chip, mode: mode, schedule: .manual, hold: .usageOff).noRunsLine,
        "No runs yet. Run Now starts one; its schedule is manual.", "\(mode)")
    }
    let paused = controls(.paused(.byOwner), mode: .paused(.byOwner), hold: .pauseAll)
    XCTAssertEqual(paused.noRunsLine, "No runs yet. Run Now starts one.")
    XCTAssertEqual(PlaybookScheduleHold.current(isPauseAll: true, isUsageOn: false), .pauseAll)
    XCTAssertEqual(PlaybookScheduleHold.current(isPauseAll: false, isUsageOn: false), .usageOff)
    XCTAssertNil(PlaybookScheduleHold.current(isPauseAll: false, isUsageOn: true))
  }

  /// ⟲ QA4 LOW-4: a first run that waits behind another, or is getting ready, is said as such.
  func testTheNoRunsLineSaysAFirstRunIsWaitingOrStarting() {
    XCTAssertEqual(controls(.off, mode: .off, isQueued: true).noRunsLine, "No runs yet. Its first run is waiting to start.")
    XCTAssertEqual(controls(.running, mode: .off).noRunsLine, "No runs yet. Its first run is starting.")
  }

  /// ⟲ The run the detail shows stays put once shown: a newer run arrives at the top of the history
  /// but replaces the report being read only on a click. A pinned run that is gone falls back to the
  /// newest.
  func testTheShownRunStaysPinned() {
    XCTAssertEqual(PlaybookRunPick.shown(in: ["r2", "r1"], pinned: nil), "r2")
    XCTAssertEqual(PlaybookRunPick.shown(in: ["r3", "r2", "r1"], pinned: "r2"), "r2")
    XCTAssertEqual(PlaybookRunPick.shown(in: ["r3", "r1"], pinned: "r2"), "r3")
    XCTAssertNil(PlaybookRunPick.shown(in: [String](), pinned: "r2"))
  }
}
