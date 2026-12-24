import AppKit
import Foundation
import SessionPaneCore
import SwiftUI
import UserNotifications

/// Whether macOS will show Corc's notifications. Asks once while the question is unanswered, and
/// re-checks each time Corc comes to the front, so turning notifications on in System Settings
/// hides the notice at once. When to show the notice is `NotificationsOffNotice` (pure, tested). One
/// app-wide instance, started by `WaitingAlertMonitor`. With Settings ▸ "Notify when an agent is
/// waiting" off, the notice hides and nothing asks (A8); the status is still checked for Settings.
@MainActor
@Observable
final class NotificationPermission {
  static let shared = NotificationPermission()

  private static let dismissedKey = "NotificationsOffNoticeDismissed"

  private var notice: NotificationsOffNotice
  private var isAsking = false
  /// Settings ▸ "Notify when an agent is waiting".
  private var isWaitingAlertsEnabled = true
  /// A reset turned waiting alerts back on: asking waits for the next launch, or for the toggle to be
  /// turned on by hand (N6).
  @ObservationIgnored private var isAskDeferred = false
  @ObservationIgnored private var activationObserver: NSObjectProtocol?
  /// Whether Corc's notifications show on screen, as of the last check; nil until macOS answers.
  @ObservationIgnored private(set) var bannerSettings: NotificationBannerSettings?
  /// Runs after every check, so agents launched right after Chase changes System Settings see it —
  /// not a poll later (`WaitingAlertMonitor` keeps the launcher in step).
  @ObservationIgnored var onSettingsChecked: (() -> Void)?

  private init() {
    notice = NotificationsOffNotice(isDismissed: AppDefaults.store.bool(forKey: Self.dismissedKey))
  }

  var isNoticeVisible: Bool { notice.isVisible(waitingAlertsEnabled: isWaitingAlertsEnabled) }

  /// What macOS said at the last check; nil until it has answered.
  var authorization: NotificationAuthorization? { notice.status }

  func start(waitingAlertsEnabled: Bool) {
    isWaitingAlertsEnabled = waitingAlertsEnabled
    guard activationObserver == nil else { return }
    activationObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.refresh() }
    }
    refresh()
  }

  /// Waiting alerts turned on or off in Settings. Turning them on asks macOS then, if it never has —
  /// unless `mayAsk` is false (a reset turned them on), when asking waits (N6).
  func setWaitingAlertsEnabled(_ enabled: Bool, mayAsk: Bool) {
    guard enabled != isWaitingAlertsEnabled else { return }
    isWaitingAlertsEnabled = enabled
    isAskDeferred = enabled && !mayAsk
    if enabled { refresh() }
  }

  /// Asks macOS for the current status again (Settings shows it).
  func recheck() {
    refresh()
  }

  /// Hide the notice until notifications are next turned on.
  func dismiss() {
    update(notice.dismissed())
  }

  /// System Settings › Notifications, at Corc's entry.
  func openSettings() {
    let bundleID = Bundle.main.bundleIdentifier ?? "dev.commandos.app"
    let target = "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(bundleID)"
    guard let url = URL(string: target) else { return }
    NSWorkspace.shared.open(url)
  }

  /// Keeps the stored dismissal in step with the notice.
  private func update(_ next: NotificationsOffNotice) {
    if next.isDismissed != notice.isDismissed {
      AppDefaults.store.set(next.isDismissed, forKey: Self.dismissedKey)
    }
    notice = next
  }

  private func refresh() {
    // A snapshot run never asks macOS, so it can never prompt; the status stays unknown.
    guard !SnapshotMode.isActive else { return }
    AppNotificationCenter.current.getNotificationSettings { [weak self] settings in
      let status = NotificationAuthorization(settings.authorizationStatus)
      let banners = NotificationBannerSettings(
        authorization: settings.authorizationStatus, alertSetting: settings.alertSetting,
        alertStyle: settings.alertStyle)
      Task { @MainActor [weak self] in self?.apply(status, banners: banners) }
    }
  }

  private func apply(_ status: NotificationAuthorization, banners: NotificationBannerSettings) {
    bannerSettings = banners
    onSettingsChecked?()
    update(notice.updated(status: status))
    let mayAsk = isWaitingAlertsEnabled && !isAskDeferred
    guard notice.shouldRequestAuthorization(waitingAlertsEnabled: mayAsk), !isAsking else { return }
    isAsking = true
    AppNotificationCenter.current.requestAuthorization(options: [.alert]) { [weak self] _, error in
      if let error { NSLog("Corc: notification permission request failed: \(error)") }
      Task { @MainActor [weak self] in
        guard let self else { return }
        isAsking = false
        update(notice.asked())
        refresh()
      }
    }
  }
}

/// "Notifications are off for Corc", above the Sessions grid while agents cannot alert you.
struct NotificationsOffBanner: View {
  let permission: NotificationPermission

  var body: some View {
    if permission.isNoticeVisible {
      HStack(spacing: 6) {
        Image(systemName: "bell.slash")
        Text("Notifications are off for Corc")
          .lineLimit(1)
          .truncationMode(.tail)
        Button("Open Settings", action: permission.openSettings)
          .buttonStyle(.link)
          .fixedSize()
        Spacer(minLength: 4)
        Button(action: permission.dismiss) {
          Image(systemName: "xmark")
        }
        .buttonStyle(.borderless)
        .help("Dismiss")
        .accessibilityLabel("Dismiss")
      }
      .font(CockpitStyle.metadata)
      .foregroundStyle(.secondary)
      .padding(.horizontal, 8)
      .padding(.top, Self.topPadding)
    }
  }

  /// The banner takes its height from the terminals below it. Its row is 14 pt at `metadata`, so 3 pt
  /// keeps it at the 17 pt it measured at `.caption` with 4 pt: no terminal changes size.
  private static let topPadding: CGFloat = 3
}
