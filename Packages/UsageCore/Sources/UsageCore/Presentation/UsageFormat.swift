import Foundation
import SessionAllocation

/// How full a window is, for its bar colour (plan §3): amber at 75 %, red at 90 % — the same lines
/// as the threshold alerts.
public enum UsageLevel: Sendable, Equatable {
  case normal
  case warning
  case critical

  public static let warningPercent: Double = 75
  public static let criticalPercent: Double = 90

  public init(usedPercent: Double) {
    if usedPercent >= Self.criticalPercent {
      self = .critical
    } else if usedPercent >= Self.warningPercent {
      self = .warning
    } else {
      self = .normal
    }
  }
}

/// The text the usage sidebar shows. Pure, so the views stay thin and every format is tested.
public enum UsageFormat {
  /// "42%". Floored, so the text reaches "75%" exactly when the bar turns amber.
  public static func percent(_ usedPercent: Double) -> String {
    guard usedPercent.isFinite else { return "–" }
    return "\(Int(min(max(usedPercent, 0), 999).rounded(.down)))%"
  }

  /// The bar's fill: the consumed fraction, 0…1.
  public static func fraction(_ usedPercent: Double) -> Double {
    guard usedPercent.isFinite else { return 0 }
    return min(max(usedPercent / 100, 0), 1)
  }

  /// Time left until a window resets: "45m", "2h10m", "1d23h", "3d". Past a day it keeps the hours
  /// ("1d23h", no wider than "23h59m"), so a weekly reset never reads up to a day sooner than it is.
  /// "now" once the reset time has passed but the provider has not rolled the window over yet. nil
  /// when the provider gave no reset time.
  public static func countdown(to reset: Date?, now: Date) -> String? {
    guard let reset else { return nil }
    let seconds = reset.timeIntervalSince(now)
    guard seconds > 0 else { return "now" }
    let minutes = Int(seconds / 60)
    if minutes < 1 { return "<1m" }
    if minutes < 60 { return "\(minutes)m" }
    let hours = minutes / 60
    if hours < 24 { return String(format: "%dh%02dm", hours, minutes % 60) }
    let days = hours / 24
    return hours % 24 == 0 ? "\(days)d" : "\(days)d\(hours % 24)h"
  }

  /// "12:56" — the 24-hour clock time in `timeZone`, for "as of" and "updated".
  public static func clockTime(_ date: Date, timeZone: TimeZone = .current) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = "HH:mm"
    return formatter.string(from: date)
  }

  /// A provider plan id as a title: "max" → "Max", "max_20x" → "Max 20x". nil when there is none.
  public static func planName(_ plan: String?) -> String? {
    guard let plan, !plan.isEmpty else { return nil }
    return plan.split(separator: "_").map { modelName(String($0)) }.joined(separator: " ")
  }

  /// A lowercased model bucket name as a title: "fable" → "Fable".
  public static func modelName(_ name: String) -> String {
    name.prefix(1).uppercased() + name.dropFirst()
  }

  /// A model bucket's window by its length: "weekly", or shorter ones as hours (Codex has "5h"). An
  /// unknown length is the neutral "limit" — never a guessed "weekly". The hover and the notification
  /// both name buckets with it.
  public static func bucketWindowName(minutes: Int?) -> String {
    guard let minutes else { return "limit" }
    guard minutes < 7 * 24 * 60 else { return "weekly" }
    return "\(max(minutes / 60, 1))h"
  }

  /// Each model bucket's window name, for launch advice (`LaunchQuota.modelBucketWindows`). Only
  /// buckets whose length the provider reported: advice names no window rather than a neutral one.
  public static func bucketWindowNames(_ perModel: [String: UsageWindow]) -> [String: String] {
    perModel.compactMapValues { window in window.windowMinutes.map { bucketWindowName(minutes: $0) } }
  }

  /// "Claude · Personal".
  public static func accountTitle(_ subscription: Subscription) -> String {
    "\(subscription.provider.rawValue.capitalized) · \(subscription.workspace.rawValue.capitalized)"
  }
}
