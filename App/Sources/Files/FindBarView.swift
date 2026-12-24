import AppKit
import CommandOSShell
import SwiftUI
import ThemeCore
import ThemeCoreAppKit
import ThemeCoreSwiftUI

/// The find-in-file bar (⌘F) shown above the editor: `FindBar`'s controls over the model. Binds to the
/// model's `findQuery`, shows how many matches were found and which is current, and steps through them.
/// Closing it (Esc in the bar or the text, or ×) hands typing back to the text and clears the find
/// selection.
///
/// The field takes typing on each ⌘F from AppKit (`FocusRequestField`), not through `@FocusState`: with
/// Full Keyboard Access on, typing went to a button instead (QA pass 7 BUG-A).
struct FindBarView: View {
  var model: FileWorkspaceViewModel
  @Environment(\.cockpitTheme) private var theme

  var body: some View {
    FindBar(
      query: findQueryBinding, focus: model.findFieldFocus, summary: matchSummary, hasMatches: hasMatches,
      summaryFont: CockpitStyle.finePrint.monospacedDigit(), textColor: themeColor(.text),
      caretColor: themeColor(.controlTint), onNext: { model.findNext() }, onPrevious: { model.findPrevious() },
      onClose: { model.closeFind() }
    )
    .cockpitStrip()
  }

  /// A named theme's color for `role`, as a SwiftUI text field gets it — the content's foreground style
  /// (`CockpitContentForeground`) for its text, the window's tint (`ThemedRoot`) for its caret; nil, the
  /// system's, under System.
  private func themeColor(_ role: ThemeRole) -> NSColor? {
    guard theme.theme != .system, case .color(let color) = theme.roles.ink(role) else { return nil }
    return color.nsColor
  }

  private var findQueryBinding: Binding<String> {
    Binding(get: { model.findQuery }, set: { model.findQuery = $0 })
  }

  private var hasMatches: Bool { !(model.findState?.matches.isEmpty ?? true) }

  private var matchSummary: String {
    guard let state = model.findState, !state.matches.isEmpty else {
      return model.findQuery.isEmpty ? "" : "No results"
    }
    let count = state.matches.count
    // No current match: the caret stayed off them (a tab shown again, or text typed).
    guard let current = state.current else { return count == 1 ? "1 match" : "\(count) matches" }
    return "\(current + 1) of \(count)"
  }
}
