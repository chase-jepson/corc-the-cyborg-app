import Foundation
import PlaybookCore

/// A playbook the scheduler may run: listed (not a copy of a listed repository), in a Git repository,
/// readable and valid.
public struct SchedulablePlaybook: Equatable, Sendable {
  public let key: PlaybookKey
  public let schedule: PlaybookSchedule
  /// When this Corc started watching it, if later than the launch or wake (its project came
  /// back into the scan): a slot before then was missed, not on time (D7).
  public let watchedSince: Date?

  public init(key: PlaybookKey, schedule: PlaybookSchedule, watchedSince: Date? = nil) {
    self.key = key
    self.schedule = schedule
    self.watchedSince = watchedSince
  }

  func watched(since date: Date?) -> SchedulablePlaybook {
    SchedulablePlaybook(key: key, schedule: schedule, watchedSince: date)
  }
}

/// What one scheduler tick does (plan §3.10, A8, D7).
public enum ScheduledAction: Equatable, Sendable {
  /// The slot is due: queue a scheduled run that takes it (through the guard; run or skip, it is used).
  case run(PlaybookKey, slot: Date)
  /// Missed while Corc was closed or asleep, and the next slot is close: record it as missed.
  case markMissed(PlaybookKey, slot: Date)
  /// A watermark more than one period ahead of the clock (a clock error): set it to now.
  case resetWatermark(PlaybookKey, to: Date)
}

public struct PlaybookSchedulePlan: Equatable, Sendable {
  /// In slot order.
  public let actions: [ScheduledAction]
  /// When each schedulable On playbook runs next: the catch-up time, the next slot, or now when due.
  public let nextRuns: [PlaybookKey: Date]
}

/// The scheduler's decisions for one tick. Pure: no lock, no file. Only an On playbook with Pause All
/// off is ever planned — an Off, Paused, Needs-review, Missing or Invalid one is never handed to a run
/// (its skip would use the slot for nothing) and has no next run.
public enum PlaybookSchedulePlanner {
  /// `watchingSince`: the last launch or wake. A slot before it — or before the playbook's own
  /// `watchedSince` — was missed (catch-up, D7).
  public static func plan(
    _ playbooks: [SchedulablePlaybook], states: PlaybookStates, now: Date, watchingSince: Date,
    clock: PlaybookScheduleClock
  ) -> PlaybookSchedulePlan {
    guard !states.isPauseAll else { return PlaybookSchedulePlan(actions: [], nextRuns: [:]) }
    var actions: [(Date, ScheduledAction)] = []
    var nextRuns: [PlaybookKey: Date] = [:]
    for playbook in playbooks {
      guard let record = states.record(for: playbook.key), record.mode == .on, !record.isMissing, !record.isInvalid,
        let watermark = record.watermark
      else { continue }
      guard record.runningRunID == nil else {
        // In flight: its slot is taken; the next one is after it.
        nextRuns[playbook.key] = clock.nextSlot(of: playbook.schedule, after: max(now, watermark))
        continue
      }
      let since = max(watchingSince, playbook.watchedSince ?? watchingSince)
      switch clock.decide(schedule: playbook.schedule, watermark: watermark, now: now, watchingSince: since) {
      case .idle(let next):
        nextRuns[playbook.key] = next
      case .due(let slot):
        actions.append((slot, .run(playbook.key, slot: slot)))
        nextRuns[playbook.key] = now
      case .catchUp(_, let at):
        nextRuns[playbook.key] = at
      case .missed(let slot):
        actions.append((slot, .markMissed(playbook.key, slot: slot)))
        nextRuns[playbook.key] = clock.nextSlot(of: playbook.schedule, after: now)
      case .resetWatermark(let to):
        actions.append((to, .resetWatermark(playbook.key, to: to)))
        nextRuns[playbook.key] = clock.nextSlot(of: playbook.schedule, after: to)
      }
    }
    let ordered = actions.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }
    return PlaybookSchedulePlan(actions: ordered.map(\.element.1), nextRuns: nextRuns)
  }
}
