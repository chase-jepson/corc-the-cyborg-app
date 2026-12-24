import Foundation

/// A wall-clock time in the Mac's current time zone (plan §3.2).
public struct TimeOfDay: Equatable, Hashable, Sendable {
  public let hour: Int
  public let minute: Int

  public init(hour: Int, minute: Int) {
    self.hour = hour
    self.minute = minute
  }

  /// `HH:MM`, two digits each.
  public var headerValue: String { String(format: "%02d:%02d", hour, minute) }

  /// Strict `HH:MM`: two digits each, 00–23 and 00–59.
  static func parse(_ text: Substring) -> TimeOfDay? {
    let parts = text.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2, parts.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
      let hour = Int(parts[0]), let minute = Int(parts[1]), (0...23).contains(hour), (0...59).contains(minute)
    else { return nil }
    return TimeOfDay(hour: hour, minute: minute)
  }
}

/// A day of the week as the header writes it.
public enum Weekday: String, CaseIterable, Sendable {
  case mon, tue, wed, thu, fri, sat, sun

  /// `Calendar`'s weekday number: Sunday 1 … Saturday 7.
  public var calendarWeekday: Int {
    switch self {
    case .sun: 1
    case .mon: 2
    case .tue: 3
    case .wed: 4
    case .thu: 5
    case .fri: 6
    case .sat: 7
    }
  }
}

/// When a playbook runs on its own (plan §3.2): `manual` · `daily HH:MM` · `weekdays HH:MM` ·
/// `weekly <mon…sun> HH:MM`.
public enum PlaybookSchedule: Equatable, Sendable {
  /// Never on a schedule; Run Now only.
  case manual
  case daily(TimeOfDay)
  /// Monday to Friday.
  case weekdays(TimeOfDay)
  case weekly(Weekday, TimeOfDay)

  /// The header text, e.g. `weekly mon 08:00`.
  public var headerValue: String {
    switch self {
    case .manual: "manual"
    case .daily(let time): "daily \(time.headerValue)"
    case .weekdays(let time): "weekdays \(time.headerValue)"
    case .weekly(let day, let time): "weekly \(day.rawValue) \(time.headerValue)"
    }
  }

  static let allowedForms = "manual, daily HH:MM, weekdays HH:MM or weekly <mon…sun> HH:MM"

  /// Strict: lowercase words, one of the four forms, nothing extra.
  static func parse(_ value: String) -> PlaybookSchedule? {
    let words = value.split(whereSeparator: \.isWhitespace)
    switch (words.first.map(String.init) ?? "", words.count) {
    case ("manual", 1): return .manual
    case ("daily", 2): return TimeOfDay.parse(words[1]).map(PlaybookSchedule.daily)
    case ("weekdays", 2): return TimeOfDay.parse(words[1]).map(PlaybookSchedule.weekdays)
    case ("weekly", 3):
      guard let day = Weekday(rawValue: String(words[1])), let time = TimeOfDay.parse(words[2]) else { return nil }
      return .weekly(day, time)
    default: return nil
    }
  }
}
