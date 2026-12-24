import SessionPaneCore
import SwiftUI
import ThemeCoreSwiftUI

/// Settings ▸ Notifications & Usage. "Show usage" and the 75/90 % alerts are the sidebar's own stored
/// values, not copies (A4): turning usage on here starts polling, exactly as the sidebar does.
struct NotificationsSettingsTab: View {
  @Environment(AppModel.self) private var model
  private let permission = NotificationPermission.shared

  var body: some View {
    @Bindable var settings = model.settings
    Form {
      Section {
        Toggle("Notify when an agent is waiting", isOn: $settings.waitingAlertsEnabled)
        LabeledContent("macOS notifications") {
          HStack(spacing: 8) {
            Text(permissionText)
              .foregroundStyle(.secondary)
            Button("Open System Settings", action: permission.openSettings)
          }
        }
      } header: {
        Text("Agents")
      } footer: {
        Text(WaitingAlertText.settingsFooter)
      }

      Section {
        Toggle("Show usage", isOn: Binding(get: { model.usage.isEnabled }, set: { model.usage.setEnabled($0) }))
        UsageAlertsToggle()
          .disabled(!model.usage.isEnabled)
      } header: {
        Text("Usage")
      } footer: {
        Text("Checks each account's plan limits every few minutes. The toolbar's Usage popover has the same switches.")
      }
    }
    .formStyle(.grouped)
    .cockpitFormBackground()
    .onAppear { permission.recheck() }
  }

  private var permissionText: String {
    switch permission.authorization {
    case nil: "Checking…"
    case .allowed: "Allowed"
    case .denied: "Off"
    case .notDetermined: "Not asked yet"
    }
  }
}
