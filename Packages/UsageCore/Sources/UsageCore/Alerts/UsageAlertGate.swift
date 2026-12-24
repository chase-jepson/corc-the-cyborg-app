import Foundation
import SessionAllocation

/// The opt-in for macOS usage notifications at 75/90 %, kept in `UserDefaults`. OFF until Chase
/// turns it on (Q3): the sidebar's colours are the default alert.
public struct UsageAlertOptIn {
  public static let defaultsKey = "commandos.usage.alertsEnabled"
  private let defaults: UserDefaults

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  /// A missing key reads as false.
  public var isEnabled: Bool {
    get { defaults.bool(forKey: Self.defaultsKey) }
    nonmutating set { defaults.set(newValue, forKey: Self.defaultsKey) }
  }
}

/// One usage notification to post. `identifier` is stable per (account, window, threshold), so a
/// repeat replaces the delivered one instead of stacking.
public struct UsageAlertNotification: Sendable, Equatable {
  /// Every usage alert is posted in this category, so the app's notification delegate can tell it apart.
  public static let categoryIdentifier = "commandos.usage-alert"

  /// Usage alerts show as a banner even while Corc is frontmost (team-lead ruling 2026-09-29:
  /// Chase lives in Corc; the alerts are opt-in and rate-limited). Other categories — waiting
  /// alerts carry none — are not this rule's to decide.
  public static func showsWhileFrontmost(_ categoryIdentifier: String) -> Bool {
    categoryIdentifier == Self.categoryIdentifier
  }

  public let identifier: String
  public let title: String
  public let body: String
}

/// Decides which threshold alerts become notifications (S3.3): none while Chase has not opted in,
/// and at most one per (account, window, threshold) per `cooldown`. `ThresholdTracker` already fires
/// once per window, but odd data (a reset time that flips between null and known) can make it fire
/// again; the cooldown keeps that from reaching Chase. Pure: the app's notifier only posts.
public struct UsageAlertGate: Sendable {
  public static let defaultCooldown: TimeInterval = 30 * 60

  public let cooldown: TimeInterval
  /// When each (account, window, threshold) last posted.
  private var lastPosted: [Key: Date] = [:]

  public init(cooldown: TimeInterval = Self.defaultCooldown) {
    self.cooldown = cooldown
  }

  /// The notification to post for `alert`, or nil to drop it. A dropped alert starts no cooldown.
  public mutating func admit(_ alert: ThresholdAlert, isOptedIn: Bool, now: Date) -> UsageAlertNotification? {
    guard isOptedIn else { return nil }
    let key = Key(subscription: alert.subscription, window: alert.window, threshold: alert.threshold)
    if let last = lastPosted[key], now.timeIntervalSince(last) < cooldown { return nil }
    lastPosted[key] = now
    return Self.notification(for: alert)
  }

  static func notification(for alert: ThresholdAlert) -> UsageAlertNotification {
    let windowID: String
    let windowText: String
    switch alert.window {
    case .fiveHour:
      windowID = "5h"
      windowText = "5-hour window"
    case .weekly:
      windowID = "week"
      windowText = "Weekly window"
    case .model(let name, let placement):
      // One bucket's 5h and weekly windows get their own identifiers: neither replaces the other.
      windowID = "model-\(name)" + (placement.map { "-\(Self.placementID($0))" } ?? "")
      windowText = "\(UsageFormat.modelName(name)) \(UsageFormat.bucketWindowName(minutes: alert.windowMinutes))"
    }
    return UsageAlertNotification(
      identifier: "usage-\(alert.subscription.label)-\(windowID)-\(alert.threshold)",
      title: "\(UsageFormat.accountTitle(alert.subscription)) usage at \(alert.threshold)%",
      body: "\(windowText): \(UsageFormat.percent(alert.usedPercent)) used")
  }

  /// The identifier part for a model window's placement, the same as the plan windows' ("5h", "week").
  private static func placementID(_ placement: UsageWindowPlacement) -> String {
    switch placement {
    case .fiveHour: "5h"
    case .weekly: "week"
    }
  }

  /// A model bucket's kind carries its window's placement, so its 5h and weekly windows cool down apart.
  private struct Key: Sendable, Hashable {
    let subscription: Subscription
    let window: UsageWindowKind
    let threshold: Int
  }
}
