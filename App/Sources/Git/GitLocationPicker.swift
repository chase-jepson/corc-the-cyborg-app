import GitPanelCore
import SwiftUI
import WorktreeCore

/// "Showing: Your folder ▾" — which folder the Git panel works in: yours, or one agent's copy
/// (listed by its `cos/…` branch). Shown only when this project has at least one copy. A
/// `GitLocationRow`, so a long copy name middle-truncates inside the Git rail.
struct GitLocationPicker: View {
  let locations: [GitPanelLocation]
  let shown: GitPanelLocation
  let onShow: (GitPanelLocation) -> Void

  var body: some View {
    GitLocationRow(shown.label) {
      ForEach(locations) { location in
        // Checked, not a checkmark icon: macOS 27 hides symbol images in menus.
        Toggle(isOn: Binding(get: { location == shown }, set: { isOn in
          if isOn { onShow(location) }
        })) {
          Text(location.label)
        }
      }
    }
    .font(CockpitStyle.metadata)
    .help(shown.isYourFolder ? "Your project folder" : shown.directory)
  }
}
