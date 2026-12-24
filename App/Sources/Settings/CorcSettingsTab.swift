import SettingsCore
import SwiftUI
import ThemeCoreSwiftUI

/// Settings ▸ Corc (step 6 plan §4.8): the seven Corc settings, each a `SettingsStore` property, so a change applies
/// at once. The panel reads them through `SettingsStore.onChange` (U1) and the asks and sounds read them when they
/// run (U2, U4). Reset Settings covers them: every key sits under `commandos.settings.corc.`.
struct CorcSettingsTab: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    @Bindable var settings = model.settings
    // Two sections and one footer: the tab fits the default Settings window (360 pt), so every row shows
    // without scrolling.
    Form {
      Section {
        Toggle("Show Corc", isOn: $settings.showsCorc)
        Picker("Corc size", selection: $settings.corcSize) {
          ForEach(CorcSize.allCases) { size in
            Text(size.label).tag(size)
          }
        }
        Toggle("Animate Corc", isOn: $settings.corcAnimates)
      }

      Section {
        Toggle("Float when the main window is minimized", isOn: $settings.corcFloatsWhenMinimized)
        Toggle("Always on top while floating", isOn: $settings.corcStaysOnTopWhileFloating)
          .disabled(!settings.corcFloatsWhenMinimized)
        Toggle("Show asks in Corc's bubble", isOn: $settings.corcShowsAsksInBubble)
        Toggle("Sounds", isOn: $settings.corcSoundsEnabled)
      } footer: {
        Text(
          "Show Corc off hides Corc. The banners and notifications stay. Animate Corc off, or Reduce Motion on, "
            + "gives stills and blinks only. Sounds are off by default.")
      }
    }
    .formStyle(.grouped)
    .cockpitFormBackground()
  }
}
