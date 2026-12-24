import Foundation

/// What Corc does when a running session hits its usage limit (plan §6, §7 P3-Q1). Settings ▸
/// Automation ▸ Usage limits: "When a session hits its limit".
public enum LimitPolicy: String, Codable, Sendable, Equatable, CaseIterable {
  /// Hand the session off to an account with room on its own, visibly; wait when there is none.
  case keepWorking
  /// Wait for the reset and resume. A target with room is offered as a button, never taken alone.
  case waitAndResume
  /// Do nothing on its own: show the choices and wait for the owner. Ask me only adds buttons: Claude's
  /// own auto-continue setting still decides whether Claude continues (fold A).
  case ask
}

/// Whether Corc hands a session off before it runs out (plan §6, §7 P3-Q2, gate PF2).
public enum PreemptiveHandoffMode: String, Codable, Sendable, Equatable, CaseIterable {
  case off
  /// A banner with Hand Off Now · Not Now; nothing moves until the owner clicks.
  case offer
  /// Rotation pending with reason usage: the session moves at its next pause unless the owner says
  /// Not Now.
  case automatic
}

/// The provisional product defaults for limit handling, one line each (plan §7 P3, gate PF1/PF2/PF8).
/// All pending Chase. corc3 picked the cautious value of each while Chase is away (2026-10-07); every
/// one sits behind a setting or a parameter, so another answer is a default change, not a rebuild.
public enum LimitDefaults {
  /// PF1: the plan proposed `keepWorking` (automatic move to the other vendor). Cautious: wait, with a
  /// Hand Off button.
  public static let policy = LimitPolicy.waitAndResume
  /// PF2: the plan proposed `automatic`. Cautious: a button only.
  public static let preemptiveMode = PreemptiveHandoffMode.offer

  /// Plan §6: hand off early at 90 % of the 5-hour window ("Hand off early at").
  public static let preemptFiveHour = 0.90
  /// Plan §6: or at 95 % of the weekly window.
  public static let preemptWeekly = 0.95
  /// Plan S4 #3: or at 95 % of the session model's own bucket.
  public static let preemptModelBucket = 0.95

  /// Plan §6: a target has room below 75 % of its 5-hour window …
  public static let targetFiveHourBelow = 0.75
  /// … and below 90 % of its weekly window.
  public static let targetWeeklyBelow = 0.90
  /// Not in the plan (lane-s4 choice): the target model's own bucket must be below 90 % too, so the
  /// moved session is not at once past the 95 % early-handoff line again.
  public static let targetModelBucketBelow = 0.90

  /// PF8: usage moves per agent in any 24 hours (A15). Two allows Claude → Codex and back; a third is
  /// a bounce. Counts every move; only automatic ones are refused at the bound.
  public static let dailyUsageMoves = 2
  /// Plan I16: automatic rotations per agent per hour; usage moves count toward it (A15).
  public static let hourlyAutomaticRotations = 3

  /// Plan S4 #4: a typed Codex "continue" waits this long past the reset (a random point in it), so
  /// sessions on one account do not all start in the same second.
  public static let resumeJitter: ClosedRange<TimeInterval> = 60...120
  /// CX5 (lane default): a typed Codex "continue" that is due waits this long for a pane that can take it: a key a
  /// moment ago, an approval the owner is answering. Then the owner resumes.
  public static let continuePaneWait: TimeInterval = 10 * 60
  /// Plan §3.10 (#12): Claude owns the resume (A2); no fired notice and no turn this long after the
  /// reset → the stale path ("Claude didn't continue on its own").
  public static let claudeContinueGrace: TimeInterval = 5 * 60
  /// Wall time ran this much further than awake time between two ticks: the Mac slept (memory
  /// sleep-detection-awake-clock; the Playbooks scheduler's `sleepGap`).
  public static let sleepGap: TimeInterval = 60
}
