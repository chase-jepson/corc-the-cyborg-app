import Foundation

/// Times as the Playbooks window writes them: wall-clock `HH:mm` like the `PLAYBOOK.md` header, in one
/// injected time zone (plan §3.2), English month and day names.
public struct PlaybookTimeText: Sendable {
  public let calendar: Calendar

  public init(timeZone: TimeZone = .current) {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    calendar.locale = Locale(identifier: "en_US_POSIX")
    self.calendar = calendar
  }

  /// A running audit's elapsed time: `3:12`, `1:02:03`. Never negative (a clock moved back).
  public static func elapsed(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds.rounded(.down)))
    let (hours, minutes, rest) = (total / 3_600, total % 3_600 / 60, total % 60)
    return hours > 0
      ? String(format: "%d:%02d:%02d", hours, minutes, rest)
      : String(format: "%d:%02d", minutes, rest)
  }

  /// A finished run's length: `45 s`, `4 min`, `1 h 5 min`.
  public static func duration(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds.rounded(.down)))
    guard total >= 60 else { return "\(total) s" }
    let (hours, minutes) = (total / 3_600, total % 3_600 / 60)
    guard hours > 0 else { return "\(minutes) min" }
    return minutes > 0 ? "\(hours) h \(minutes) min" : "\(hours) h"
  }

  /// The sidebar row's next run: "Next run today at 18:00", "… tomorrow at 08:00", "… Monday at 08:00"
  /// within the week, else "… Oct 12 at 08:00".
  public func nextRun(_ date: Date, now: Date) -> String {
    let day: String
    switch daysBetween(now, date) {
    case 0: day = "today"
    case 1: day = "tomorrow"
    case 2...6: day = calendar.weekdaySymbols[calendar.component(.weekday, from: date) - 1]
    default: day = monthDay(date, now: now)
    }
    return "Next run \(day) at \(clock(date))"
  }

  /// A run's start in the history: "Today 08:02", "Yesterday 23:59", "Sep 21, 08:00", "Dec 1, 2025, 08:00".
  public func runTime(_ date: Date, now: Date) -> String {
    switch daysBetween(now, date) {
    case 0: "Today \(clock(date))"
    case -1: "Yesterday \(clock(date))"
    default: "\(monthDay(date, now: now)), \(clock(date))"
    }
  }

  private func clock(_ date: Date) -> String {
    let parts = calendar.dateComponents([.hour, .minute], from: date)
    return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
  }

  /// "Oct 12", or "Dec 1, 2025" in another year.
  private func monthDay(_ date: Date, now: Date) -> String {
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    let text = "\(calendar.shortMonthSymbols[(parts.month ?? 1) - 1]) \(parts.day ?? 1)"
    return parts.year == calendar.component(.year, from: now) ? text : "\(text), \(parts.year ?? 0)"
  }

  /// Calendar days from `start` to `end` (negative when `end` is earlier).
  private func daysBetween(_ start: Date, _ end: Date) -> Int {
    calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: end)).day ?? 0
  }
}

extension Weekday {
  /// "Monday".
  public var displayName: String {
    switch self {
    case .mon: "Monday"
    case .tue: "Tuesday"
    case .wed: "Wednesday"
    case .thu: "Thursday"
    case .fri: "Friday"
    case .sat: "Saturday"
    case .sun: "Sunday"
    }
  }
}

extension PlaybookSchedule {
  /// The detail pane's schedule: "Every Monday at 08:00", "Weekdays at 09:30", "Manual: Run Now only".
  public var displayText: String {
    switch self {
    case .manual: "Manual: Run Now only"
    case .daily(let time): "Every day at \(time.headerValue)"
    case .weekdays(let time): "Weekdays at \(time.headerValue)"
    case .weekly(let day, let time): "Every \(day.displayName) at \(time.headerValue)"
    }
  }
}
