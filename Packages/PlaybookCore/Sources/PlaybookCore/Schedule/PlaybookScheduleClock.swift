import Foundation

/// What the scheduler does with one playbook's schedule right now (plan §3.10, A8, D7).
public enum SlotDecision: Equatable, Sendable {
  /// Nothing to run. `next` is the next slot this playbook can use; nil for `manual`.
  case idle(next: Date?)
  /// Run `slot` now, through the spend guard. Run or skip, the slot is then used: watermark = slot.
  case due(slot: Date)
  /// `slot` was missed while Corc was closed or asleep; it goes through the guard at `at`,
  /// 10 minutes after the launch or wake.
  case catchUp(slot: Date, at: Date)
  /// `slot` was missed and the next slot is less than half a period away: record it as missed
  /// (watermark = slot) and run nothing; only the next slot runs.
  case missed(slot: Date)
  /// The watermark is more than one period ahead of the clock — a clock error. Set it to `to` (now).
  case resetWatermark(to: Date)
}

/// Schedule and watermark math in one injected time zone (plan §3.10). Times are wall-clock: a
/// `daily 08:00` slot is 08:00 local on each day, whatever the UTC offset. A time that does not exist
/// (the spring-forward gap) runs at the first moment after the gap; a time that happens twice (the
/// fall-back hour) runs at its first occurrence only.
///
/// The watermark is the last slot used (run or skipped). Due = the latest slot after the watermark
/// and at or before now, so several missed slots collapse to one. Turn On, Resume, Pause All off and
/// approving a Needs-review playbook set the watermark to now (`PlaybookRecord`), so a past slot
/// never runs at once.
public struct PlaybookScheduleClock: Sendable {
  public let calendar: Calendar

  public init(timeZone: TimeZone) {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    calendar.locale = Locale(identifier: "en_US_POSIX")
    self.calendar = calendar
  }

  /// `watchingSince` is the last launch or wake: the scheduler has ticked every 60 s since then, so
  /// a slot before it was missed and a slot after it is on time.
  public func decide(schedule: PlaybookSchedule, watermark: Date, now: Date, watchingSince: Date) -> SlotDecision {
    guard let period = Self.longestGapInDays(schedule) else { return .idle(next: nil) }
    if let limit = calendar.date(byAdding: .day, value: period, to: now), watermark > limit {
      return .resetWatermark(to: now)
    }
    guard let slot = latestSlot(of: schedule, atOrBefore: now), slot > watermark else {
      // A clock moved back leaves the watermark ahead of now: a used slot never comes due again.
      return .idle(next: nextSlot(of: schedule, after: max(now, watermark)))
    }
    guard slot < watchingSince else { return .due(slot: slot) }
    // Missed while closed or asleep. Too close to the next slot → that one runs instead.
    if let next = nextSlot(of: schedule, after: now), next.timeIntervalSince(now) < next.timeIntervalSince(slot) / 2 {
      return .missed(slot: slot)
    }
    let catchUpAt = watchingSince.addingTimeInterval(PlaybookTunables.catchUpDelay)
    return now < catchUpAt ? .catchUp(slot: slot, at: catchUpAt) : .due(slot: slot)
  }

  /// The latest slot at or before `date`; nil for `manual`.
  public func latestSlot(of schedule: PlaybookSchedule, atOrBefore date: Date) -> Date? {
    Self.searchedDays.lazy.compactMap { slot(of: schedule, onDay: -$0, from: date) }.first { $0 <= date }
  }

  /// The first slot after `date`; nil for `manual`.
  public func nextSlot(of schedule: PlaybookSchedule, after date: Date) -> Date? {
    Self.searchedDays.lazy.compactMap { slot(of: schedule, onDay: $0, from: date) }.first { $0 > date }
  }

  /// The local calendar day of `date`, `yyyy-MM-dd`: the key of the daily run caps (D8).
  public func dayKey(for date: Date) -> String {
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }

  // MARK: Slots

  /// A weekly slot is at most 7 days away; one more day covers a slot pushed past midnight.
  private static let searchedDays = 0...8

  /// The longest gap between two slots, in days: the "one period" of the clock-error rule. Weekdays
  /// use Friday → Monday, so a clock set back over a weekend never re-runs a used slot. nil for
  /// `manual`.
  static func longestGapInDays(_ schedule: PlaybookSchedule) -> Int? {
    switch schedule {
    case .manual: nil
    case .daily: 1
    case .weekdays: 3
    case .weekly: 7
    }
  }

  /// The slot on the local day `offset` days from `date`'s day, or nil when the schedule has none then.
  private func slot(of schedule: PlaybookSchedule, onDay offset: Int, from date: Date) -> Date? {
    guard let shifted = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: date)) else {
      return nil
    }
    let dayStart = calendar.startOfDay(for: shifted)
    let weekday = calendar.component(.weekday, from: dayStart)
    let time: TimeOfDay
    switch schedule {
    case .manual: return nil
    case .daily(let at): time = at
    case .weekdays(let at):
      guard (2...6).contains(weekday) else { return nil }
      time = at
    case .weekly(let day, let at):
      guard day.calendarWeekday == weekday else { return nil }
      time = at
    }
    let slot = calendar.nextDate(
      after: dayStart.addingTimeInterval(-1), matching: DateComponents(hour: time.hour, minute: time.minute, second: 0),
      matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
    return slot.flatMap { calendar.isDate($0, inSameDayAs: dayStart) ? $0 : nil }
  }
}
