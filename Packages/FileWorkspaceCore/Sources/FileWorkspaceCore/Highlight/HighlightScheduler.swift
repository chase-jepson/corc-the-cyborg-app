import Foundation

/// Debounces + backgrounds syntax highlighting (locked constraints from the WS-C design review):
/// never call the highlighter synchronously on every keystroke. `scheduleHighlight` cancels any
/// still-pending request, waits `debounceInterval`, then highlights on its `HighlightQueue` — a
/// serial dispatch queue, never the caller's executor or the cooperative pool, satisfying "off the
/// main thread" when called from a `@MainActor` editor — and delivers the result on `MainActor` via
/// `onResult`. A `nil`/failed highlight is resolved to plain styled text before delivery — `onResult`
/// NEVER receives `nil`, so a caller cannot forget the fallback the way it could if this were left to
/// every call site to remember.
///
/// Cancellation is checked before a highlight starts and after it ends, not during: a cancelled
/// highlight that is already computing finishes (its result is dropped). One still waiting in the
/// queue is skipped.
///
/// The request's `style` picks the theme (from its appearance) and the font size; a highlighted
/// result is fitted to the editor by `HighlightNormalizer` before delivery. Plain-text files and text
/// over `HighlightBudget` are delivered plain without calling the highlighter.
public actor HighlightScheduler {
  private let highlighter: any SyntaxHighlighting
  private let debounceInterval: Duration
  private let queue: HighlightQueue
  private var pendingTask: Task<Void, Never>?

  public init(highlighter: any SyntaxHighlighting, debounceInterval: Duration = .milliseconds(200)) {
    self.init(highlighter: highlighter, debounceInterval: debounceInterval, queue: HighlightQueue())
  }

  init(highlighter: any SyntaxHighlighting, debounceInterval: Duration, queue: HighlightQueue) {
    self.highlighter = highlighter
    self.debounceInterval = debounceInterval
    self.queue = queue
  }

  public func scheduleHighlight(
    of text: String, language: SyntaxLanguage, style: EditorStyle,
    onResult: @escaping @MainActor @Sendable (NSAttributedString) -> Void
  ) {
    pendingTask?.cancel()
    let highlighter = highlighter
    let interval = debounceInterval
    let queue = queue
    pendingTask = Task {
      try? await Task.sleep(for: interval)
      guard !Task.isCancelled else { return }
      let styled = await queue.run {
        Self.styled(text, language: language, style: style, using: highlighter)
      }
      guard let styled, !Task.isCancelled else { return }
      await onResult(styled)
    }
  }

  /// `text` highlighted in `style`'s theme and fitted to the editor, or plain text when the file is
  /// plain text, too big to highlight, or the highlighter can't style it.
  private static func styled(
    _ text: String, language: SyntaxLanguage, style: EditorStyle,
    using highlighter: any SyntaxHighlighting
  ) -> NSAttributedString {
    let plain = { PlainTextStyler.attributedString(for: text, style: style) }
    guard HighlightBudget.allowsHighlighting(text, as: language) else { return plain() }
    let name: String? = if case .named(let name) = language { name } else { nil }
    let theme = style.appearance.syntaxTheme
    guard let highlighted = highlighter.highlight(text, as: name, theme: theme) else {
      return plain()
    }
    return HighlightNormalizer.normalized(highlighted, style: style)
  }
}
