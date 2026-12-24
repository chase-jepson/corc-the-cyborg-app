import AppKit

/// The editor's own colors, so a switch from a named theme back to a system look restores today's
/// editor exactly: the dynamic text and background colors `CodeEditorView` gives a new text view, and
/// the caret and selection colors it had before any theme.
///
/// The text color is never read from the view: `NSTextView.textColor` reports the FIRST CHARACTER's
/// color once a file is in, so a look captured then brought back a syntax color (a pink keyword) as the
/// typing color (review L2). Setting `textColor` also sets the typing color, so what is typed next is in
/// the system text color even before the file is styled again.
@MainActor
public struct SystemEditorLook {
  private let insertionPoint: NSColor
  private let selectedTextAttributes: [NSAttributedString.Key: Any]

  public init(_ textView: NSTextView) {
    insertionPoint = textView.insertionPointColor
    selectedTextAttributes = textView.selectedTextAttributes
  }

  public func restore(_ textView: NSTextView) {
    textView.backgroundColor = .textBackgroundColor
    textView.textColor = .textColor
    textView.insertionPointColor = insertionPoint
    textView.selectedTextAttributes = selectedTextAttributes
  }
}
