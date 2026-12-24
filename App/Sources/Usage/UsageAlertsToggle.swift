import SwiftUI
import UsageCore

/// "Notify at 75% and 90%" — the one toggle for the opt-in usage notifications, shown in the sidebar's
/// Usage options and in Settings ▸ Notifications & Usage (A4). Both read the stored opt-in and write
/// through `UsageAlertNotifier`, which asks for permission when it is turned on, so the two can never
/// disagree.
struct UsageAlertsToggle: View {
  @AppStorage(UsageAlertOptIn.defaultsKey) private var isAlertsOn = false

  var body: some View {
    Toggle(
      "Notify at 75% and 90%",
      isOn: Binding(get: { isAlertsOn }, set: { UsageAlertNotifier.shared.setAlertsEnabled($0) }))
  }
}
