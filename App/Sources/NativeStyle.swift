import SwiftUI
import ThemeCoreSwiftUI

/// The macOS 26/27 system looks the app adopts, each with its pre-26 fallback: the app still deploys
/// to macOS 14, so every newer API here sits behind its own `#available(macOS …)` check.
extension View {
  /// A picker that switches between panes (Files / Search, Changes / History): tabs on macOS 27,
  /// which VoiceOver reads as tabs. A picker that picks a value (Grid / Single) stays segmented.
  @ViewBuilder
  func paneSwitcherStyle() -> some View {
    if #available(macOS 27, *) {
      pickerStyle(.tabs)
    } else {
      pickerStyle(.segmented)
    }
  }

  /// The macOS 27 text field look; `.roundedBorder` is soft-deprecated there.
  @ViewBuilder
  func borderedTextFieldStyle() -> some View {
    if #available(macOS 27, *) {
      textFieldStyle(.bordered)
    } else {
      textFieldStyle(.roundedBorder)
    }
  }

  /// The window's one tinted primary action (a toolbar button): prominent glass on macOS 26+. Its label
  /// is dark wherever white would not reach 4.5:1 on the tint (`ProminentLabelStyle`, QA F1).
  @ViewBuilder
  func primaryActionStyle() -> some View {
    if #available(macOS 26, *) {
      buttonStyle(ProminentLabelButtonStyle(.glassProminent))
    } else {
      buttonStyle(ProminentLabelButtonStyle(.borderedProminent))
    }
  }
}
