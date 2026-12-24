import SwiftUI
import ThemeCoreSwiftUI

/// The empty-slot view the shell renders wherever a feature lane's conformer is not yet injected. It
/// names the slot and what it is for, so the running window reads as a real cockpit with clearly
/// reserved regions rather than blank space.
struct PlaceholderPane: View {
  let title: String
  let subtitle: String

  var body: some View {
    VStack(spacing: 8) {
      Image(systemName: "square.dashed")
        .font(.system(size: 30))
        .foregroundStyle(ThemeRoleStyle(.tertiaryText))
      Text(title)
        .font(.headline)
      Text(subtitle)
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(CockpitStyle.surface)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(title) pane placeholder. \(subtitle)")
  }
}
