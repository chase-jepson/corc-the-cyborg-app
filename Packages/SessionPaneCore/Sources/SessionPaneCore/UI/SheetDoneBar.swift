import SwiftUI
import ThemeCoreSwiftUI

/// A sheet's bottom bar with Done at the standard trailing place, for a sheet whose content keeps
/// keyboard focus for itself, like the Agents sheet's terminal (QA F9, 2026-09-30). The terminal owns
/// Return and Esc (an agent's prompt reads both), so Done has no key equivalent and a click is the way
/// out; while focus is elsewhere in the sheet, Esc still closes it the usual way. Always built, so the
/// content above keeps one height: a bar that came and went would resize the terminal. It draws in the
/// theme's content colors itself (A14.2: sheet content is themed): a sheet applies them inside each kept
/// tab, not at its root, so the bar would otherwise draw macOS's own button in a named theme (review L3).
/// A theme switch rebuilds only the bar's stateless views.
public struct SheetDoneBar: View {
  private let help: String
  private let action: () -> Void

  public init(help: String, action: @escaping () -> Void) {
    self.help = help
    self.action = action
  }

  public var body: some View {
    VStack(spacing: 0) {
      Divider()
      HStack {
        Spacer()
        Button("Done", action: action)
          .help(help)
      }
      .padding(12)
    }
    .cockpitContentForeground()
  }
}
