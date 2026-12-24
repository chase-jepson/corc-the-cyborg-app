import Foundation

/// Why none of a row's controls, or none that run it, can be used right now.
public enum PlaybookControlBlock: Equatable, Sendable {
  /// `state.json` can't be read: nothing runs or changes until Move Aside and Start Fresh (A15).
  case stateUnreadable
  /// The row belongs to a linked worktree of a listed repository: read-only (plan §3.1).
  case readOnlyCopy
  /// The project is not in a Git repository, so a run has no copy to run in (§3.3 step 5).
  case notInGitRepository
  /// The project's `.commandos/playbooks/` folder can't be read.
  case folderUnreadable
  /// A repository Corc can't copy (bare, a submodule), so a run has no copy to run in.
  case unsupportedRepository

  var reason: String {
    switch self {
    case .stateUnreadable: "Playbook state can't be read. Move it aside first."
    case .readOnlyCopy: "This folder is a copy of a repository listed above. Use the playbook there."
    case .notInGitRepository: "This project is not in a Git repository, so its playbooks cannot run."
    case .folderUnreadable: "The project's playbooks folder can't be read."
    case .unsupportedRepository: "Corc can't copy this repository, so its playbooks cannot run."
    }
  }

  /// Blocks even the controls that only change state (Pause, Turn Off, Stop).
  var freezesEverything: Bool {
    self == .stateUnreadable || self == .readOnlyCopy
  }
}

/// What keeps every scheduled run from starting, whatever the playbook. Run Now still works.
public enum PlaybookScheduleHold: Equatable, Sendable {
  /// Pause All Schedules: no scheduled run starts, and none is recorded.
  case pauseAll
  /// Usage is off: each scheduled run is recorded Skipped (D8).
  case usageOff

  /// Pause All first: under it the schedule does nothing at all, usage on or off.
  public static func current(isPauseAll: Bool, isUsageOn: Bool) -> PlaybookScheduleHold? {
    if isPauseAll { return .pauseAll }
    return isUsageOn ? nil : .usageOff
  }
}

public enum PlaybookRunAction: Equatable, Sendable { case runNow, stop }
public enum PlaybookPauseAction: Equatable, Sendable { case pause, resume }
public enum PlaybookPowerAction: Equatable, Sendable { case turnOn, turnOff }
public enum PlaybookApproveAction: Equatable, Sendable { case approveChanges }

/// One button of the detail pane: what it does and whether it can be used.
public struct PlaybookControl<Action: Equatable & Sendable>: Equatable, Sendable {
  public let action: Action
  public let isEnabled: Bool

  public init(_ action: Action, isEnabled: Bool) {
    self.action = action
    self.isEnabled = isEnabled
  }
}

/// The detail pane's controls for one playbook (plan §3.9–§3.11): Run Now / Stop, Pause / Resume,
/// Turn On / Turn Off, and Approve Changes for Needs review. An Invalid, Missing or Codex-off playbook
/// never runs, so it can't Run Now, Turn On, Resume or be approved; turning it off always works unless
/// the row is frozen (A15, read-only copy).
public struct PlaybookControlState: Equatable, Sendable {
  public let run: PlaybookControl<PlaybookRunAction>
  public let pause: PlaybookControl<PlaybookPauseAction>
  public let power: PlaybookControl<PlaybookPowerAction>
  /// Shown only for Needs review.
  public let approve: PlaybookControl<PlaybookApproveAction>?
  /// Why the playbook cannot run; nil when it can. The disabled controls' tooltip.
  public let blockReason: String?
  /// Why Turn On is off; nil when it is usable or shows Turn Off.
  public let powerHelp: String?
  /// The Runs section before the first run: only what can start one (QA pass 4 LOW-4).
  public let noRunsLine: String

  /// `schedule` is nil when the file has none to read (Invalid, Missing). `scheduleHold` is what keeps
  /// every scheduled run from starting now, if anything.
  public init(
    chip: PlaybookChip, mode: PlaybookMode, isQueued: Bool, schedule: PlaybookSchedule?, block: PlaybookControlBlock?,
    scheduleHold: PlaybookScheduleHold?
  ) {
    let isFrozen = block?.freezesEverything ?? false
    // A run in flight shows Running on the chip, hiding Invalid or Missing: no schedule to read means
    // the file is one of those, and it must not run again.
    let reason = block?.reason ?? Self.reason(chip)
      ?? (schedule == nil ? "Its PLAYBOOK.md is invalid or gone, so it cannot run." : nil)
    let canRun = reason == nil
    blockReason = reason

    run = chip == .running || isQueued
      ? PlaybookControl(.stop, isEnabled: !isFrozen)
      : PlaybookControl(.runNow, isEnabled: canRun)

    switch mode {
    case .paused: pause = PlaybookControl(.resume, isEnabled: canRun)
    case .on: pause = PlaybookControl(.pause, isEnabled: !isFrozen)
    case .off, .needsReview: pause = PlaybookControl(.pause, isEnabled: false)
    }

    if mode == .off {
      let isManual = schedule == .manual
      power = PlaybookControl(.turnOn, isEnabled: canRun && !isManual)
      powerHelp = reason ?? (isManual ? "Its schedule is manual: it runs only when you choose Run Now." : nil)
    } else {
      power = PlaybookControl(.turnOff, isEnabled: !isFrozen)
      powerHelp = isFrozen ? reason : nil
    }

    approve = mode == .needsReview ? PlaybookControl(.approveChanges, isEnabled: canRun) : nil
    noRunsLine = Self.noRunsLine(run: run, chip: chip, mode: mode, schedule: schedule, hold: scheduleHold)
  }

  /// A first run waiting or getting ready; else Run Now when it works, and the schedule where it runs
  /// or will once the playbook is On. Never the schedule while a hold keeps it from starting runs. A
  /// playbook that can't run says nothing more: the notes above say why.
  private static func noRunsLine(
    run: PlaybookControl<PlaybookRunAction>, chip: PlaybookChip, mode: PlaybookMode, schedule: PlaybookSchedule?,
    hold: PlaybookScheduleHold?
  ) -> String {
    let none = "No runs yet."
    if run.action == .stop {
      return chip == .running ? "\(none) Its first run is starting." : "\(none) Its first run is waiting to start."
    }
    guard run.isEnabled else { return none }
    let runNow = "\(none) Run Now starts one"
    guard mode == .off || mode == .on else { return "\(runNow)." }
    if schedule == .manual { return "\(runNow); its schedule is manual." }
    // An Off playbook is never scheduled (`PlaybookSchedulePlanner`): its line speaks of once it is On.
    let once = mode == .off ? "once the playbook is On, " : ""
    switch hold {
    case .pauseAll where mode == .off:
      return "\(runNow); \(once)its schedule starts none while Pause All Schedules is on."
    case .pauseAll: return "\(runNow); Pause All Schedules is on, so its schedule starts none."
    case .usageOff: return "\(runNow); \(once)its scheduled runs skip while usage is off."
    case nil where mode == .off: return "\(runNow); \(once)its schedule does too."
    case nil: return "\(runNow), or its schedule will."
    }
  }

  private static func reason(_ chip: PlaybookChip) -> String? {
    switch chip {
    case .invalid: "An invalid playbook never runs. Fix its PLAYBOOK.md first."
    case .missing: "Its folder is gone, so it cannot run."
    case .codexOff: "Codex playbooks are off: Corc runs only Claude playbooks for now."
    // Unknown: the `.stateUnreadable` block gives the reason and freezes every control.
    case .running, .needsReview, .paused, .on, .off, .unknown: nil
    }
  }
}
