import Foundation
import SessionAllocation

/// Which window of an account a threshold alert is about.
public enum UsageWindowKind: Sendable, Hashable {
  case fiveHour
  case weekly
  /// A model bucket's window. Its placement keeps a bucket's 5-hour and weekly windows apart, even
  /// when neither reports a length (a bucket shows its fuller window, which can switch). nil only for
  /// a window no parser placed.
  case model(String, UsageWindowPlacement?)
}

/// One threshold crossing to notify about.
public struct ThresholdAlert: Sendable, Equatable {
  public let subscription: Subscription
  public let window: UsageWindowKind
  public let threshold: Int
  public let usedPercent: Double
  /// The window's length in minutes, when the provider reports it — names a model bucket's window.
  public let windowMinutes: Int?

  public init(
    subscription: Subscription, window: UsageWindowKind, threshold: Int, usedPercent: Double, windowMinutes: Int? = nil
  ) {
    self.subscription = subscription
    self.window = window
    self.threshold = threshold
    self.usedPercent = usedPercent
    self.windowMinutes = windowMinutes
  }
}

/// Fires each threshold at most once per window (plan §3 Alerts, Q3). A window is identified by its
/// reset time (within `ResetTime.sameWindowTolerance`), so the next window re-arms every threshold;
/// a dip below the line inside a known window does not. Only `fresh` readings count — a stale or
/// unavailable account never alerts.
public struct ThresholdTracker: Sendable, Equatable {
  public let thresholds: [Int]
  /// For each fired (account, window, threshold): the reset time of the window it fired in.
  private var fired: [FiredKey: Date?] = [:]

  public init(thresholds: [Int] = [75, 90]) {
    self.thresholds = thresholds.sorted()
  }

  /// New alerts for this state. When one reading crosses several thresholds at once, only the
  /// highest is returned; the lower ones are marked fired so they do not follow later.
  public mutating func alerts(for state: UsageState, subscription: Subscription) -> [ThresholdAlert] {
    guard case .fresh(let reading) = state else { return [] }
    var windows: [(UsageWindowKind, UsageWindow)] = []
    if let fiveHour = reading.fiveHour { windows.append((.fiveHour, fiveHour)) }
    if let weekly = reading.weekly { windows.append((.weekly, weekly)) }
    for (name, window) in reading.perModel.sorted(by: { $0.key < $1.key }) {
      windows.append((.model(name, window.placement), window))
    }
    return windows.compactMap { kind, window in
      alert(subscription: subscription, kind: kind, window: window, observedAt: reading.observedAt)
    }
  }

  private mutating func alert(
    subscription: Subscription, kind: UsageWindowKind, window: UsageWindow, observedAt: Date
  ) -> ThresholdAlert? {
    var newlyCrossed: Int?
    for threshold in thresholds {
      let key = FiredKey(subscription: subscription, window: kind, threshold: threshold)
      guard window.usedPercent >= Double(threshold) else {
        // Below the line with no reset time of its own: the only sign of a new window — re-arm.
        // With a known reset, a dip inside that window does not re-arm.
        if window.resetsAt == nil { fired[key] = nil }
        continue
      }
      // Claude sends `resets_at: null` on real buckets. A null reset keeps the anchored window
      // until that window's reset has passed; after it, a null reset is a new, unknown window.
      let anchor = fired[key] ?? nil
      let isAnchorLive = anchor.map { observedAt < $0.addingTimeInterval(ResetTime.anchorGrace) } ?? false
      let windowID = window.resetsAt ?? (isAnchorLive ? anchor : nil)
      if let firedIn = fired[key], ResetTime.isSameWindow(firedIn, windowID) { continue }
      fired[key] = windowID
      newlyCrossed = threshold
    }
    return newlyCrossed.map {
      ThresholdAlert(
        subscription: subscription, window: kind, threshold: $0, usedPercent: window.usedPercent,
        windowMinutes: window.windowMinutes)
    }
  }

  private struct FiredKey: Sendable, Hashable {
    let subscription: Subscription
    /// A model bucket's kind carries its window's placement, so each window keeps its own record.
    let window: UsageWindowKind
    let threshold: Int
  }
}
