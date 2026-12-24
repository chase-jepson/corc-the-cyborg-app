import AppKit
import SwiftUI

/// The find-in-file bar's controls: the search field (`FocusRequestField`), the match summary, Previous
/// and Next, and Close. The app's `FindBarView` gives it the model's values and the strip behind it.
///
/// Esc is never a window-wide key here: a window-wide Esc on Close took the key before a focused
/// terminal saw it, so Esc could not reach an agent while the bar was open (review INFO, 2026-10-02).
/// The bar closes on Esc from its search field (the field's own Esc) or one of its buttons (Full
/// Keyboard Access); the editor's text closes it on Esc too (`EditorEscapeKey`, from the text view's
/// delegate). ⌘G and ⇧⌘G live in the menu bar's Find menu, so Previous and Next are click-only.
public struct FindBar: View {
  @Binding private var query: String
  private let focus: FocusRequest
  private let summary: String
  private let hasMatches: Bool
  private let summaryFont: Font
  private let textColor: NSColor?
  private let caretColor: NSColor?
  private let onNext: () -> Void
  private let onPrevious: () -> Void
  private let onClose: () -> Void

  /// `summary`: "2 of 5", "No results", or empty. `textColor` and `caretColor`: a named theme's, nil
  /// for the system's (`FocusRequestField`).
  public init(
    query: Binding<String>, focus: FocusRequest, summary: String, hasMatches: Bool, summaryFont: Font,
    textColor: NSColor? = nil, caretColor: NSColor? = nil, onNext: @escaping () -> Void,
    onPrevious: @escaping () -> Void, onClose: @escaping () -> Void
  ) {
    _query = query
    self.focus = focus
    self.summary = summary
    self.hasMatches = hasMatches
    self.summaryFont = summaryFont
    self.textColor = textColor
    self.caretColor = caretColor
    self.onNext = onNext
    self.onPrevious = onPrevious
    self.onClose = onClose
  }

  public var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.secondary)

      FocusRequestField(
        "Find", text: $query, focus: focus, textColor: textColor, caretColor: caretColor, onSubmit: onNext,
        onCancel: onClose
      )
      .frame(maxWidth: 240)

      Text(summary)
        .font(summaryFont)
        .foregroundStyle(.secondary)

      Button(action: onPrevious) {
        Image(systemName: "chevron.up")
      }
      .disabled(!hasMatches)
      .help("Previous match (⇧⌘G)")

      Button(action: onNext) {
        Image(systemName: "chevron.down")
      }
      .disabled(!hasMatches)
      .help("Next match (⌘G)")

      Spacer()

      Button(action: onClose) {
        Image(systemName: "xmark")
      }
      .help("Close find (Esc)")
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    // Esc on one of the bar's buttons; the field handles its own.
    .onExitCommand(perform: onClose)
    .background(FocusRequestBarArea(focus: focus))
  }
}

/// Tells `focus` where the bar is, so closing it can hand on focus that sits on one of its controls.
private struct FocusRequestBarArea: NSViewRepresentable {
  let focus: FocusRequest

  func makeNSView(context: Context) -> NSView {
    let area = NSView()
    focus.attachBar(area)
    return area
  }

  func updateNSView(_ area: NSView, context: Context) {
    focus.attachBar(area)
  }
}
