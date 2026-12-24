import SwiftUI
import ThemeCoreSwiftUI

/// A one-line message above the Sessions grid (a failed launch or relaunch, or a warning) with a
/// close button. Long text wraps rather than widening the pane.
struct SessionBanner: View {
  let text: String
  let tint: ThemeRoleStyle
  let onDismiss: () -> Void

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Text(text)
        .foregroundStyle(tint)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button(action: onDismiss) {
        Image(systemName: "xmark")
      }
      .buttonStyle(.borderless)
      .help("Dismiss")
      .accessibilityLabel("Dismiss")
    }
    .padding(.horizontal, 8)
    .padding(.bottom, 6)
  }
}
