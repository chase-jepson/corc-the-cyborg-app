import SwiftUI
import ThemeCoreSwiftUI

/// Every Corc window's root — the three scenes and the snapshot harness's windows alike (A7a) —
/// so a window opened after a theme switch starts in the theme (A8). Reads the controller's resolution
/// here, so a switch redraws each window from its root.
struct ThemedWindowRoot<Content: View>: View {
  let theme: ThemeController
  @ViewBuilder let content: Content

  var body: some View {
    content.themedRoot(theme.resolution)
  }
}
